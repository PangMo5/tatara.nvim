// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON

// MARK: - InlineComment

public struct InlineComment: Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(path: String, line: Int, side: Side, body: String, startLine: Int? = nil) {
    self.path = path
    self.line = line
    self.side = side
    self.body = body
    self.startLine = startLine
    startSide = startLine == nil ? nil : side
  }

  // MARK: Public

  public enum Side: String, JSONSerializable, JSONDeserializable, Codable, CaseIterable,
    Sendable { case left = "LEFT", right = "RIGHT" }

  public var path: String
  public var line: Int
  public var side: Side
  public var body: String
  public var startLine: Int?
  public var startSide: Side?

  // MARK: Internal

  enum CodingKeys: String, CodingKey { case path, line, side, body
    case startLine = "start_line"
    case startSide = "start_side"
  }

}

// MARK: - ReviewAnchor

/// GitHub anchors are source coordinates from its patch, never difftastic screen coordinates.
public enum ReviewAnchor {
  public static func contains(line: Int, side: InlineComment.Side, patch: String?) -> Bool {
    guard line > 0 else { return false }
    return contains(range: line ... line, side: side, patch: patch)
  }

  public static func contains(range: ClosedRange<Int>, side: InlineComment.Side, patch: String?) -> Bool {
    ReviewAnchorIndex(patch: patch).contains(range: range, side: side)
  }
}

// MARK: - ReviewAnchorIndex

/// Build once with a changed-file snapshot; querying a review range is logarithmic.
public struct ReviewAnchorIndex: Equatable, Sendable {

  // MARK: Lifecycle

  public init(patch: String?) {
    var old = 0
    var new = 0
    var active = false
    var oldLower: Int?
    var oldUpper: Int?
    var newLower: Int?
    var newUpper: Int?
    var left = [ClosedRange<Int>]()
    var right = [ClosedRange<Int>]()
    func finish() {
      if let oldLower, let oldUpper {
        left.append(oldLower ... oldUpper)
      }

      if let newLower, let newUpper {
        right.append(newLower ... newUpper)
      }
    }

    for row in (patch ?? "").split(separator: "\n", omittingEmptySubsequences: false) {
      if row.hasPrefix("@@ ") {
        finish()
        oldLower = nil
        oldUpper = nil
        newLower = nil
        newUpper = nil
        active = false
        let parts = row.split(separator: " ")
        guard
          parts.count >= 4,
          parts[1].hasPrefix("-"),
          parts[2].hasPrefix("+"),
          let beforeToken = parts[1].dropFirst().split(separator: ",").first,
          let afterToken = parts[2].dropFirst().split(separator: ",").first,
          let before = Int(beforeToken),
          let after = Int(afterToken),
          before >= 0,
          after >= 0
        else { continue }

        old = before
        new = after
        active = true
        continue
      }

      guard active else { continue }

      if row.first == " " || row.first == "-" {
        if old > 0 {
          oldLower = oldLower ?? old
          oldUpper = old
        }

        if old < Int.max {
          old += 1
        } else {
          active = false
        }
      }

      if row.first == " " || row.first == "+" {
        if new > 0 {
          newLower = newLower ?? new
          newUpper = new
        }

        if new < Int.max {
          new += 1
        } else {
          active = false
        }
      }
    }

    finish()

    /// Prefix maxima preserve containment even for overlapping or unordered hunks.
    func indexed(_ ranges: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
      var maximum = 0
      return ranges.sorted { $0.lowerBound < $1.lowerBound }.map {
        maximum = max(maximum, $0.upperBound)
        return $0.lowerBound ... maximum
      }
    }

    self.left = indexed(left)
    self.right = indexed(right)
  }

  // MARK: Public

  public func ranges(on side: InlineComment.Side) -> [ClosedRange<Int>] {
    side == .left ? left : right
  }

  public func contains(range: ClosedRange<Int>, side: InlineComment.Side) -> Bool {
    guard range.lowerBound > 0 else { return false }
    let hunks = ranges(on: side)
    var lower = 0
    var upper = hunks.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if hunks[middle].lowerBound <= range.lowerBound {
        lower = middle + 1
      } else {
        upper = middle
      }
    }

    return lower > 0 && hunks[lower - 1].upperBound >= range.upperBound
  }

  // MARK: Private

  private let left: [ClosedRange<Int>]
  private let right: [ClosedRange<Int>]

}

// MARK: - InlineComment + JSONSerializable, JSONDeserializable

extension InlineComment: JSONSerializable, JSONDeserializable {

  // MARK: Public

  public static func deserialize(
    from decoder: consuming some JSONDeserializerProtocol & ~Copyable &
      ~Escapable
  ) throws(DeserializationError) -> Self {
    let value = try decoder.deserialize(Record.self)
    guard value.startSide == nil || (value.startLine != nil && value.startSide == value.side) else {
      throw .dataCorrupted(message: "An inline comment cannot span both sides")
    }

    return Self(path: value.path, line: value.line, side: value.side, body: value.body, startLine: value.startLine)
  }

  public func serialize(
    to serializer: consuming some JSONSerializerProtocol & ~Copyable &
      ~Escapable
  ) throws(SerializationError) {
    try serialize(to: serializer, commit: nil)
  }

  // MARK: Package

  package func serialize(
    to serializer: consuming some JSONSerializerProtocol & ~Copyable & ~Escapable,
    commit: String?,
  ) throws(SerializationError) {
    var fields = try serializer.beginDictionary()
    try fields.serialize(key: "path", value: path)
    try fields.serialize(key: "line", value: line)
    try fields.serialize(key: "side", value: side)
    try fields.serialize(key: "body", value: body)

    if let startLine {
      guard startSide == side else { throw .invalidValue("An inline comment cannot span both sides") }
      try fields.serialize(key: "start_line", value: startLine)
      try fields.serialize(key: "start_side", value: side)
    }

    if let commit {
      try fields.serialize(key: "commit_id", value: commit)
    }

    try fields.finish()
  }

  // MARK: Internal

  @JSONDeserializable
  struct Record {
    let path: String
    let line: Int
    let side: InlineComment.Side
    let body: String
    @SerializedName("start_line") let startLine: Int?
    @SerializedName("start_side") let startSide: InlineComment.Side?
  }

}
