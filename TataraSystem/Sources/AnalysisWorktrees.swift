// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Darwin
import Foundation
import Serialization
import SerializationJSON
import TataraCore

// MARK: - AnalysisWorktreePolicy

@JSONSerializable
@JSONDeserializable
public struct AnalysisWorktreePolicy: Codable, Sendable {

  // MARK: Lifecycle

  public init(
    enabled: Bool = true,
    pruneOnStart: Bool = true,
    idleSeconds: Int = 86400,
    maxCount: Int = 8,
    minFreeBytes: Int = 10 * 1024 * 1024 * 1024,
    removeIgnored: Bool = false,
  ) {
    self.enabled = enabled
    self.pruneOnStart = pruneOnStart
    self.idleSeconds = idleSeconds
    self.maxCount = maxCount
    self.minFreeBytes = minFreeBytes
    self.removeIgnored = removeIgnored
  }

  // MARK: Public

  public let enabled: Bool
  @SerializedName("prune_on_start") public let pruneOnStart: Bool
  @SerializedName("idle_seconds") public let idleSeconds: Int
  @SerializedName("max_count") public let maxCount: Int
  @SerializedName("min_free_bytes") public let minFreeBytes: Int
  @SerializedName("remove_ignored") public let removeIgnored: Bool

  public func validated() throws -> Self {
    guard idleSeconds >= 0, (2 ... 128).contains(maxCount), minFreeBytes >= 0 else {
      throw TataraError(
        .configuration,
        detail: "Worktree retention requires a count between 2 and 128 and nonnegative time and disk thresholds.",
      )
    }

    return self
  }

  // MARK: Internal

  enum CodingKeys: String, CodingKey {
    case enabled
    case pruneOnStart = "prune_on_start"
    case idleSeconds = "idle_seconds"
    case maxCount = "max_count"
    case minFreeBytes = "min_free_bytes"
    case removeIgnored = "remove_ignored"
  }

}

// MARK: - AnalysisWorktreeLock

/// An immutable handle owns one open descriptor. The OS also releases it on exit.
final class AnalysisWorktreeLock: Sendable {

  // MARK: Lifecycle

  init?(_ path: URL, operation: Int32, create: Bool = false, rememberUse: Bool = false) throws {
    let descriptor = Darwin.open(path.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | (create ? O_CREAT : 0), mode_t(0o600))
    guard descriptor >= 0 else {
      throw TataraError(.unavailable, detail: "Could not open an analysis worktree lock: " + String(cString: strerror(errno)))
    }

    var attributes = stat()
    guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else {
      Darwin.close(descriptor)
      throw TataraError(.configuration, detail: "Analysis worktree locks require regular files.")
    }

    guard flock(descriptor, operation | LOCK_NB) == 0 else {
      let code = errno
      Darwin.close(descriptor)

      if code == EWOULDBLOCK || code == EINTR {
        return nil
      }

      throw TataraError(.unavailable, detail: "Could not lock an analysis worktree: " + String(cString: strerror(code)))
    }

    self.descriptor = descriptor
    self.rememberUse = rememberUse

    if rememberUse {
      _ = futimes(descriptor, nil)
    }
  }

  deinit {
    if rememberUse {
      _ = futimes(descriptor, nil)
    }

    Darwin.close(descriptor)
  }

  // MARK: Private

  private let descriptor: Int32
  private let rememberUse: Bool

}

// MARK: - AnalysisWorktrees

struct AnalysisWorktrees: Sendable {

  // MARK: Internal

  @JSONSerializable
  @JSONDeserializable
  struct Entry: Equatable {
    let version: Int
    let key: String
    let scope: String
    let repository: String
    let gitDirectory: String
    let commit: String
  }

  let parent: URL
  let gitDirectory: String
  let scope: String
  let repository: String
  let policy: AnalysisWorktreePolicy
  let runner: CommandRunner

  static func root(in directory: URL?) -> URL {
    let base = directory ?? ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")

    return canonical(base.appendingPathComponent("tatara/analysis-workspaces"))
  }

  static func gitCommonDirectory(_ source: String, runner: CommandRunner) async throws -> String {
    let path = try await runner.checked("git", ["-C", source, "rev-parse", "--path-format=absolute", "--git-common-dir"])
      .text.trimmingCharacters(in: .newlines)

    guard path.hasPrefix("/") else {
      throw TataraError(.invalidResponse, detail: "Git did not return an absolute repository directory.")
    }

    return canonical(URL(fileURLWithPath: path)).path
  }

  @concurrent
  func checkout(legacyKey: String, key: String, commit: String) async throws -> (URL, AnalysisWorktreeLock) {
    let fm = FileManager.default
    try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let gate = try await acquireGate()
    defer { withExtendedLifetime(gate) { } }
    let registrations = try await registrations()
    let legacyCheckout = resource(for: legacyKey).appendingPathComponent("checkout")
    let reuseLegacy = fm.fileExists(atPath: legacyCheckout.path)
      && registrations[legacyCheckout.path]?.commit == commit
      && registrations[legacyCheckout.path]?.detached == true

    let resource = resource(for: reuseLegacy ? legacyKey : key)
    let directory = resource.appendingPathComponent("checkout")
    let expected = entry(key: resource.lastPathComponent, commit: commit)
    let manifest = resource.appendingPathComponent("entry.json")

    guard
      Self.canonical(resource).path == resource.path,
      Self.canonical(directory).path == directory.path
    else {
      throw TataraError(.configuration, detail: "The analysis worktree path contains an unexpected symbolic link.")
    }

    if fm.fileExists(atPath: manifest.path), try readEntry(at: resource) != expected {
      throw TataraError(.configuration, detail: "The analysis worktree belongs to another repository or revision.")
    }

    if !fm.fileExists(atPath: directory.path) {
      let remaining = try await collect(underGate: registrations, reserving: 1)
      guard remaining < policy.maxCount else {
        throw TataraError(
          .unavailable,
          detail: "The analysis worktree limit is reached. The remaining worktrees are protected or automatic cleanup is disabled.",
        )
      }

      try fm.createDirectory(at: resource, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try Task.checkCancellation()

      // Finish Git's registration transaction once started, even if the request is cancelled.
      let arguments = [
        "--git-dir",
        gitDirectory,
        "-c",
        "core.hooksPath=/dev/null",
        "worktree",
        "add",
        "--detach",
        directory.path,
        commit,
      ]

      let git = runner
      _ = try await Task { @concurrent in try await git.checked("git", arguments) }.value
    } else {
      guard let registered = registrations[directory.path], registered.commit == commit, registered.detached else {
        throw TataraError(.revisionChanged, detail: "The managed checkout does not match the requested detached Git worktree.")
      }
    }

    let leasePath = resource.appendingPathComponent("lease")
    guard let lease = try AnalysisWorktreeLock(leasePath, operation: LOCK_SH, create: true, rememberUse: true) else {
      throw TataraError(.unavailable, detail: "The managed worktree is being removed.")
    }

    try TataraJSON.data(expected).write(to: manifest, options: .atomic)
    return (directory, lease)
  }

  @concurrent
  func prune() async throws {
    guard
      policy.enabled,
      FileManager.default.fileExists(atPath: parent.path),
      let gate = try AnalysisWorktreeLock(gatePath, operation: LOCK_EX, create: true)
    else { return }

    defer { withExtendedLifetime(gate) { } }
    _ = try await collect(underGate: registrations(), reserving: 0)
  }

  // MARK: Private

  private struct Registration {
    let commit: String
    let detached: Bool
    let pinned: Bool
  }

  private static let sidecars: Set = ["checkout", "lease", "entry.json", "ready.json"]

  private var gatePath: URL {
    parent.deletingLastPathComponent().appendingPathComponent("analysis-workspaces.lock")
  }

  private static func canonical(_ url: URL) -> URL {
    if let path = realpath(url.path, nil) {
      defer { free(path) }
      return URL(fileURLWithPath: String(cString: path))
    }

    let parent = url.deletingLastPathComponent()
    guard parent.path != url.path else { return url }
    return canonical(parent).appendingPathComponent(url.lastPathComponent)
  }

  private func resource(for key: String) -> URL {
    parent.appendingPathComponent(key)
  }

  private func entry(key: String, commit: String) -> Entry {
    .init(version: 1, key: key, scope: scope, repository: repository, gitDirectory: gitDirectory, commit: commit)
  }

  @concurrent
  private func acquireGate() async throws -> AnalysisWorktreeLock {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(65)
    while clock.now < deadline {
      try Task.checkCancellation()

      if let gate = try AnalysisWorktreeLock(gatePath, operation: LOCK_EX, create: true) {
        return gate
      }

      try await Task.sleep(for: .milliseconds(50))
    }

    throw TataraError(.timedOut, detail: "Waiting for the analysis worktree cache.")
  }

  private func readEntry(at resource: URL) throws -> Entry? {
    let manifest = resource.appendingPathComponent("entry.json")
    guard
      FileManager.default.fileExists(atPath: manifest.path),
      Self.canonical(manifest).path == manifest.path
    else { return nil }

    let attributes = try manifest.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard attributes.isRegularFile == true, let size = attributes.fileSize, size < 16384 else { return nil }
    return try TataraJSON.decode(Entry.self, from: Data(contentsOf: manifest))
  }

  @concurrent
  private func registrations() async throws -> [String: Registration] {
    let output = try await runner.checked("git", ["--git-dir", gitDirectory, "worktree", "list", "--porcelain", "-z"])
    let fields = output.text.components(separatedBy: "\0")
    var byPath = [String: Registration]()
    var group = [String]()
    for field in fields {
      if !field.isEmpty {
        group.append(field)
      } else {
        if let path = group.first, path.hasPrefix("worktree "), let head = group.first(where: { $0.hasPrefix("HEAD ") }) {
          let detached = group.contains("detached")
          let pinned = group.contains { $0 == "locked" || $0.hasPrefix("locked ") }
          let path = Self.canonical(URL(fileURLWithPath: String(path.dropFirst(9)))).path
          byPath[path] = .init(commit: String(head.dropFirst(5)), detached: detached, pinned: pinned)
        }

        group.removeAll(keepingCapacity: true)
      }
    }

    return byPath
  }

  @concurrent
  private func collect(underGate registered: [String: Registration], reserving: Int) async throws -> Int {
    let fm = FileManager.default
    let resources = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
    let entries = resources.compactMap { resource -> (URL, Entry, Date)? in
      let key = resource.lastPathComponent
      guard
        key.count == 64,
        key.allSatisfy(\.isHexDigit),
        Self.canonical(resource).path == resource.path,
        let candidate = try? readEntry(at: resource),
        candidate == entry(key: key, commit: candidate.commit)
      else { return nil }

      let lease = resource.appendingPathComponent("lease")
      guard let timestamp = try? lease.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
        return nil
      }

      return (resource, candidate, timestamp)
    }.sorted { $0.2 == $1.2 ? $0.1.key < $1.1.key : $0.2 < $1.2 }

    var remaining = entries.count
    guard policy.enabled else { return remaining }
    let expireBefore = Date().addingTimeInterval(-Double(policy.idleSeconds))
    var diskPressure = try needsSpace()
    for (resource, candidate, savedTimestamp) in entries {
      try Task.checkCancellation()
      let atLimit = remaining + reserving > policy.maxCount
      guard diskPressure || atLimit || savedTimestamp <= expireBefore else { break }
      let directory = resource.appendingPathComponent("checkout")
      guard Self.canonical(directory).path == directory.path else { continue }
      let exists = fm.fileExists(atPath: directory.path)
      guard !exists || registered[directory.path] != nil else { continue }

      if
        let registration = registered[directory.path],
        !registration.detached || registration.pinned || registration.commit != candidate.commit
      {
        continue
      }

      let leasePath = resource.appendingPathComponent("lease")
      guard let exclusive = try AnalysisWorktreeLock(leasePath, operation: LOCK_EX) else { continue }
      defer { withExtendedLifetime(exclusive) { } }
      let freshTimestamp = try leasePath.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      guard diskPressure || atLimit || (freshTimestamp ?? .distantFuture) <= expireBefore else { continue }
      let files = try fm.contentsOfDirectory(atPath: resource.path)
      guard Set(files).isSubset(of: Self.sidecars) else { continue }

      if exists {
        var args = ["-C", directory.path, "status", "--porcelain=v1", "-z", "--untracked-files=normal"]
        if !policy.removeIgnored {
          args.append("--ignored=matching")
        }

        let status = try await runner.checked("git", args)
        guard status.output.isEmpty, try await isUnusedExternally(directory) else { continue }
      } else if files.contains("checkout") {
        // An inaccessible or dangling path is not evidence that a tree is gone.
        continue
      }

      let current = try await registrations()[directory.path]
      if let current {
        guard current.commit == candidate.commit, current.detached, !current.pinned else { continue }
        guard try await remove(directory) else { continue }
      } else if exists {
        continue
      }

      try clearSidecars(resource)
      remaining -= 1
      diskPressure = try needsSpace()
    }

    return remaining
  }

  @concurrent
  private func remove(_ directory: URL) async throws -> Bool {
    try Task.checkCancellation()
    let git = runner
    let gitDirectory = gitDirectory
    let result = try await Task { @concurrent in
      try await git.run("git", ["--git-dir", gitDirectory, "worktree", "remove", "--", directory.path], nil)
    }.value

    if result.status == 0 {
      return true
    }

    // Git's native pin, or a new edit, may have intervened.
    if result.error.contains("locked") || result.error.contains("modified or untracked") {
      return false
    }

    throw TataraError(.commandFailed, detail: "git: " + TerminalText.sanitize(result.error))
  }

  private func clearSidecars(_ resource: URL) throws {
    for name in ["ready.json", "entry.json", "lease"] {
      if unlink(resource.appendingPathComponent(name).path) != 0, errno != ENOENT {
        throw TataraError(.unavailable, detail: "Could not remove worktree metadata: " + String(cString: strerror(errno)))
      }
    }

    // Never recursively remove the container. Another tool could have added data.
    if rmdir(resource.path) != 0, errno != ENOTEMPTY, errno != ENOENT {
      throw TataraError(
        .unavailable,
        detail: "Could not remove the empty worktree container: " + String(cString: strerror(errno)),
      )
    }
  }

  private func needsSpace() throws -> Bool {
    guard policy.minFreeBytes > 0 else { return false }
    let free = try FileManager.default.attributesOfFileSystem(forPath: parent.path)[.systemFreeSize] as? NSNumber
    return if let free {
      free.int64Value < Int64(policy.minFreeBytes)
    } else {
      false
    }
  }

  @concurrent
  private func isUnusedExternally(_ directory: URL) async throws -> Bool {
    // Inspect only this checkout, including nested working directories and open
    // files. A global name dump can exceed the bounded subprocess output budget.
    let result = try await runner.run("/usr/sbin/lsof", ["-nP", "-a", "-u", String(geteuid()), "-Fp", "+D", directory.path], nil)
    try Task.checkCancellation()

    // macOS lsof 4.91 can return 1 even when a subset of +D entries match.
    // Only a clean no-match result is permission to evict the checkout.
    if !result.output.isEmpty {
      return false
    }

    guard result.status == 1, result.error.isEmpty else {
      throw TataraError(
        .commandFailed,
        detail: "Could not check for open analysis worktrees: " + TerminalText.sanitize(result.error),
      )
    }

    return true
  }

}
