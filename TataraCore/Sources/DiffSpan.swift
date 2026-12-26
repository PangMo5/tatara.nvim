// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON

// MARK: - DiffRole

public enum DiffRole: String, JSONSerializable, JSONDeserializable, Codable, Sendable {
  case metadata
  case filePath
  case hunkHeader
  case diffHeader
  case comment
  case added
  case removed
  case commentBody
  case commentCode
  case commentEmphasis
  case commentLink
  case commentQuote
  case commentStrikethrough
  case commentGap

  // MARK: Public

  public var isComment: Bool {
    switch self {
    case .comment,
         .commentBody,
         .commentCode,
         .commentEmphasis,
         .commentLink,
         .commentQuote,
         .commentStrikethrough: true
    default: false
    }
  }
}

// MARK: - DiffSpan

@JSONSerializable
@JSONDeserializable
public struct DiffSpan: Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    text: String,
    color: Int? = nil,
    bold: Bool = false,
    side: InlineComment.Side? = nil,
    role: DiffRole? = nil,
    highlight: String? = nil,
    commentKey: String? = nil,
    commentSide: InlineComment.Side? = nil,
  ) {
    self.text = text
    self.color = color
    self.bold = bold
    self.side = side
    self.role = role
    self.highlight = highlight
    self.commentKey = commentKey
    self.commentSide = commentSide
  }

  // MARK: Public

  public var text: String
  public var color: Int?
  public var bold: Bool
  public var side: InlineComment.Side?
  public var role: DiffRole?

  /// Difftastic's syntax category for a changed token; retain unknown future categories verbatim.
  public var highlight: String?
  public var commentKey: String?
  public var commentSide: InlineComment.Side?

  public var isChanged: Bool {
    role == .added || role == .removed
  }

}
