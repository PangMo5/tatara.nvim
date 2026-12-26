// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON

@JSONSerializable
@JSONDeserializable
public struct ReviewVisit: Codable, Equatable, Sendable {

  // MARK: Lifecycle

  public init(identity: ReviewSessionIdentity, title: String, position: Position, visitedAt: Double) {
    self.identity = identity
    self.title = title
    self.position = position
    self.visitedAt = visitedAt
  }

  // MARK: Public

  @JSONSerializable
  @JSONDeserializable
  public struct Position: Codable, Equatable, Sendable {
    public let view: String
    public let path: String?
    public let side: InlineComment.Side
    public let sourceLine: Bool?
    public let directory: String?
    public let sourceContext: String?
    public let line: Int
    public let column: Int
    public let topLine: Int
    public let leftColumn: Int
    public let paired: Bool

    public func validate() throws {
      guard
        ["overview", "discussion", "checks", "combined", "unified", "diff", "source"].contains(view),
        [path, directory, sourceContext].allSatisfy({ ($0?.utf8.count ?? 0) <= 4096 }),
        line > 0,
        column >= 0,
        topLine > 0,
        leftColumn >= 0
      else { throw TataraError(.invalidResponse) }
    }
  }

  public let identity: ReviewSessionIdentity
  public let title: String
  public let position: Position
  public let visitedAt: Double

}
