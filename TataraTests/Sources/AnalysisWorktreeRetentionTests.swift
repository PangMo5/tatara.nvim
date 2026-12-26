// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import TataraCore
import TataraSystem
import Testing

struct AnalysisWorktreeRetentionTests {

  // MARK: Internal

  @Test
  func `admission evicts the oldest unleased checkout but preserves the live checkout`() async throws {
    let fixture = try await Fixture.create()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let policy = AnalysisWorktreePolicy(idleSeconds: 86400, maxCount: 2, minFreeBytes: 0)
    var first: AnalysisWorkspace? = try await fixture.prepare(0, policy: policy)
    let firstPath = try #require(first?.directory)
    let second = try await fixture.prepare(1, policy: policy)
    defer { withExtendedLifetime(second) { } }
    await #expect(throws: TataraError.self) { _ = try await fixture.prepare(2, policy: policy) }
    #expect(FileManager.default.fileExists(atPath: firstPath.path))
    first = nil
    let third = try await fixture.prepare(2, policy: policy)
    #expect(!FileManager.default.fileExists(atPath: firstPath.path))
    #expect(FileManager.default.fileExists(atPath: second.directory.path))
    #expect(FileManager.default.fileExists(atPath: third.directory.path))
    #expect(try await fixture.git(["worktree", "list", "--porcelain"]).contains(firstPath.path) == false)
  }

  @Test
  func `cleanup preserves pins, edits, and ignored files by default`() async throws {
    let fixture = try await Fixture.create()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let disabled = AnalysisWorktreePolicy(enabled: false, idleSeconds: 0, minFreeBytes: 0)
    let pinned = try await fixture.prepare(0, policy: disabled).directory
    let dirty = try await fixture.prepare(1, policy: disabled).directory
    let generated = try await fixture.prepare(2, policy: disabled).directory
    let clean = try await fixture.prepare(3, policy: disabled).directory
    _ = try await fixture.git(["worktree", "lock", pinned.path])
    try Data("unsaved work".utf8).write(to: dirty.appendingPathComponent("draft.swift"))
    try Data("generated".utf8).write(to: generated.appendingPathComponent("fixture.cache"))

    try await fixture.prune(disabled)
    #expect(FileManager.default.fileExists(atPath: clean.path))

    try await fixture.prune(.init(idleSeconds: 0, minFreeBytes: 0))
    #expect(!FileManager.default.fileExists(atPath: clean.path))
    #expect(FileManager.default.fileExists(atPath: generated.path))

    try await fixture.prune(.init(idleSeconds: 0, minFreeBytes: 0, removeIgnored: true))
    #expect(!FileManager.default.fileExists(atPath: generated.path))
    #expect(FileManager.default.fileExists(atPath: dirty.appendingPathComponent("draft.swift").path))
    #expect(FileManager.default.fileExists(atPath: pinned.path))
  }

  @Test
  func `a missing checkout loses its exact stale Git registration`() async throws {
    let fixture = try await Fixture.create()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let missing = try await fixture.prepare(0, policy: .init(enabled: false)).directory
    try FileManager.default.removeItem(at: missing)
    #expect(try await fixture.git(["worktree", "list", "--porcelain"]).contains(missing.path))
    try await fixture.prune(.init(idleSeconds: 0, minFreeBytes: 0))
    #expect(try await fixture.git(["worktree", "list", "--porcelain"]).contains(missing.path) == false)
    #expect(!FileManager.default.fileExists(atPath: missing.deletingLastPathComponent().path))
  }

  @Test
  func `disk pressure makes a recently used checkout eligible`() async throws {
    let fixture = try await Fixture.create()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let checkout = try await fixture.prepare(0, policy: .init(enabled: false)).directory
    try await fixture.prune(.init(idleSeconds: 86400, minFreeBytes: 0))
    #expect(FileManager.default.fileExists(atPath: checkout.path))
    try await fixture.prune(.init(idleSeconds: 86400, minFreeBytes: .max))
    #expect(!FileManager.default.fileExists(atPath: checkout.path))
  }

  @Test
  func `a terminal working directory protects an otherwise expired worktree`() async throws {
    let fixture = try await Fixture.create()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let checkout = try await fixture.prepare(0, policy: .init(enabled: false)).directory
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["15"]
    process.currentDirectoryURL = checkout
    try process.run()
    defer {
      if process.isRunning {
        process.terminate()
      }
    }
    try await fixture.prune(.init(idleSeconds: 0, minFreeBytes: 0))
    #expect(FileManager.default.fileExists(atPath: checkout.path))
  }

  @Test
  func `an open nested file protects an expired checkout until it closes`() async throws {
    let fixture = try await Fixture.create()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let checkout = try await fixture.prepare(0, policy: .init(enabled: false)).directory
    let handle = try FileHandle(forReadingFrom: checkout.appendingPathComponent("Sources/Foo.swift"))
    try await fixture.prune(.init(idleSeconds: 0, minFreeBytes: 0))
    #expect(FileManager.default.fileExists(atPath: checkout.path))
    try handle.close()
    try await fixture.prune(.init(idleSeconds: 0, minFreeBytes: 0))
    #expect(!FileManager.default.fileExists(atPath: checkout.path))
  }

  // MARK: Private

  private struct Fixture: Sendable {
    let root: URL
    let repository: RepositoryID
    let commits: [String]

    var source: URL {
      root.appendingPathComponent("source")
    }

    var cache: URL {
      root.appendingPathComponent("data")
    }

    static func create() async throws -> Self {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent("tatara-worktree-test-\(UUID())")
      let source = root.appendingPathComponent("source")
      try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
      do {
        let repository = try RepositoryID("owner/retention-fixture")
        let runner = CommandRunner.live
        var commits = [String]()
        _ = try await runner.checked("git", ["-C", source.path, "init", "-q"])
        _ = try await runner.checked("git", [
          "-C",
          source.path,
          "remote",
          "add",
          "origin",
          "https://github.com/owner/retention-fixture.git",
        ])
        try Data("*.cache\n".utf8).write(to: source.appendingPathComponent(".gitignore"))
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try Data("struct Foo {}".utf8).write(to: source.appendingPathComponent("Sources/Foo.swift"))
        _ = try await runner.checked("git", ["-C", source.path, "add", ".gitignore", "Sources/Foo.swift"])
        for index in 0 ..< 4 {
          _ = try await runner.checked("git", [
            "-C",
            source.path,
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.test",
            "-c",
            "commit.gpgsign=false",
            "-c",
            "core.hooksPath=/dev/null",
            "commit",
            "--allow-empty",
            "-qm",
            "Fixture \(index)",
          ])
          let commit = try await runner.checked("git", ["-C", source.path, "rev-parse", "HEAD"])
          commits.append(commit.text.trimmingCharacters(in: .newlines))
        }
        return .init(root: root, repository: repository, commits: commits)
      } catch {
        try? FileManager.default.removeItem(at: root)
        throw error
      }
    }

    func git(_ arguments: [String]) async throws -> String {
      try await CommandRunner.live.checked("git", ["-C", source.path] + arguments).text
    }

    func prepare(_ index: Int, policy: AnalysisWorktreePolicy) async throws -> AnalysisWorkspace {
      let commit = commits[index]
      return try await AnalysisWorkspace.prepare(
        context: .init(
          item: .init(repository: repository, number: 1),
          revision: .init(mergeBase: commit, head: commit),
          path: ".gitignore",
          side: .right,
          line: 1,
          column: 0,
        ),
        configuration: .init(repositoryDirectory: source.path),
        profile: .init(id: "test", requiresBuildSettings: false),
        scope: "test",
        cacheDirectory: cache,
        configureBuildSettings: false,
        retention: policy,
      )
    }

    func prune(_ policy: AnalysisWorktreePolicy) async throws {
      try await AnalysisWorkspace.pruneCache(
        source: source.path,
        repository: repository,
        scope: "test",
        policy: policy,
        cacheDirectory: cache,
      )
    }
  }

}
