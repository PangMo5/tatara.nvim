// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON
import TataraBridge
import TataraSystem
import Testing
@testable import TataraCore
@testable import TataraGitHub

struct SerializationTests {

  // MARK: Internal

  @Test
  func `previous cache and editor models`() throws {
    let repo = try RepositoryID("owner/demo")
    let item = ForgeItem(
      id: .init(repository: repo, number: 159),
      kind: .pullRequest,
      title: "권한 · 履歴",
      author: "example",
      url: try #require(URL(string: "https://github.com/owner/demo/pull/159")),
      github: .init(requestedReviewers: ["x"], reviewDecision: .approved, checksState: .success),
    )

    let file = ChangedFile(path: "Source/😀.swift", previousPath: "Old.swift", patch: "@@ -1 +1 @@\n-a\n+b")
    let anchor = DiscussionAnchor(path: file.path, line: 1, side: .right)
    let comment = DiscussionComment(id: 42, author: "u", body: "one\ntwo", anchor: anchor)
    let detail = ItemDetail(
      item: item,
      revision: .init(mergeBase: "base", head: "head"),
      files: [file],
      comments: [comment],
      metadata: .github(.init(baseBranch: "main", headBranch: "branch", mergeableState: "clean")),
    )

    try verify(detail)
    let roundTrip = try TataraJSON.decode(ItemDetail.self, from: TataraJSON.data(detail))
    #expect(roundTrip.file(at: file.path)?.anchors.contains(range: 1...1, side: .right) == true)
    #expect(roundTrip.comment(for: comment.key) == comment)
    #expect(roundTrip.commentCount(at: file.path) == 1)
    #expect(try RPCValue.encode(detail)["fileTree"] == nil)
    #expect(try RPCValue.encode(detail)["comments"]?.array?.first?["url"] == nil)
    try verify(ItemPage(items: [item]))
    try verify(ReviewSessionIdentity(account: "sample", detail: detail))
    try verify(ForgeMetadata.localComparison(.init(base: "main", head: "next", worktreeParent: "parent")))
  }

  @Test
  func `revision state and anchors preserve existing draft files`() throws {
    let comment = InlineComment(path: "Sources/X.swift", line: 8, side: .left, body: "이 변경을 확인해 주세요", startLine: 4)
    let state = ReviewSessionState(
      drafts: [.init(id: "stable", comment: comment)],
      reviewedFiles: ["Sources/X.swift"],
      reviewedHunks: ["stable"],
      summary: "Summary",
      event: .requestChanges,
    )

    try verify(state)
    let submitted = try TataraJSON.data(SubmittedComment(comment: comment, commit: "head"))
    let wire = try JSONDecoder().decode(AnalysisValue.self, from: submitted)
    #expect(wire["commit_id"]?.string == "head")
    #expect(wire["start_line"]?.integer == 4)
    #expect(wire["start_side"]?.string == "LEFT")
    #expect(wire["startLine"] == nil)
    let single = InlineComment(path: "Sources/X.swift", line: 8, side: .right, body: "hello")
    let singleWire = try JSONDecoder().decode(AnalysisValue.self, from: TataraJSON.data(single))
    #expect(singleWire["start_line"] == nil && singleWire["start_side"] == nil)
  }

  @Test
  func `alignment nulls do not become missing coordinates`() throws {
    let span = DiffSpan(text: "한글😀", role: .added)
    let row = ReviewDiffRow(left: nil, right: ReviewDiffLine(number: 2, spans: [span]))
    let value = ReviewDiff(path: "a", language: "Swift", status: "changed", rows: [row], alignment: [[1, 1], [nil, 2], [2, nil]])
    try verify(value)
    let wire = try RPCValue.encode(value)
    #expect(wire["rows"]?.array?.first?["left"] == nil)
    #expect(wire["alignment"]?.array?[1].array == [.null, .number(2)])
    #expect(try wire.decode(ReviewDiff.self) == value)
    let ranges = try RPCValue.encode(FilePathMatch(path: "😀", score: 81, ranges: [0..<2]))
    #expect(ranges["ranges"]?.array == [.array([.number(0), .number(2)])])
  }

  @Test
  func `rpc primitive types and malformed parameters`() throws {
    let value = try TataraJSON.decode(AnalysisValue.self, from: #"{"n":-2,"p":[null,true,"안녕",1.5]}"#)
    #expect(value["n"]?.integer == -2)
    #expect(value["p"]?.array == [.null, .bool(true), .string("안녕"), .number(1.5)])
    #expect(value["p"]?.array?.last?.integer == nil)
    #expect(try TataraJSON.decode(AnalysisValue.self, from: TataraJSON.text(value)) == value)

    for invalid in [
      #"{"id":0,"id":1}"#,
      #"{"id":0,"\u0069d":1}"#,
      "9007199254740993",
      "1e999",
      "00",
      "-01",
      "1.",
      "1.e3",
      "{} extra",
    ] {
      #expect(throws: DeserializationError.self) { try TataraJSON.decode(AnalysisValue.self, from: invalid) }
    }

    for line in ["true", "null", "1.5", #""not a number""#, "9223372036854775808"] {
      let input = #"{"path":"p","line":\#(line),"side":"RIGHT","body":"x"}"#
      #expect(throws: DeserializationError.self) { try TataraJSON.decode(InlineComment.self, from: input) }
    }

    #expect(throws: DeserializationError.self) {
      try TataraJSON.decode(
        InlineComment.self,
        from: #"{"path":"p","line":5,"start_line":4,"start_side":"LEFT","side":"RIGHT","body":"x"}"#,
      )
    }
  }

  @Test
  func `strict plans and retention policy`() throws {
    let plan = try TataraJSON.decode(
      AnalysisPreparation.Plan.self,
      from: #"{"projects":{"owner/project":{"commands":[{"argv":["test"],"environment":{"KEY":null}}]}}}"#,
    )

    #expect(plan.projects["owner/project"]?.commands.first?.environment?.keys.contains("KEY") == true)

    for invalid in [
      #"{"projects":{},"extra":true}"#,
      #"{"projects":{},"projects":{}}"#,
      #"{"projects":{"a":{"commands":[{"argv":["test"],"shell":true}]}}}"#,
    ] {
      #expect(throws: DeserializationError.self) { try TataraJSON.decode(AnalysisPreparation.Plan.self, from: invalid) }
    }

    let policy = try TataraJSON.decode(AnalysisWorktreePolicy.self, from: JSONEncoder().encode(AnalysisWorktreePolicy()))
    #expect(policy.minFreeBytes == 10 * 1024 * 1024 * 1024)
    #expect(policy.pruneOnStart)
  }

  @Test
  func `cache key string array encoding matches previous version`() throws {
    for key in ["Source/File #1.swift", "a\"b", "한글/😀", "first\nsecond", "a\\b", "\u{01}", "\u{1f}"] {
      let value = ["user/project", key]
      #expect(try TataraJSON.data(value) == JSONEncoder().encode(value))
    }
  }

  // MARK: Private

  private func verify<T: Codable & Equatable & JSONSerializable & JSONDeserializable>(_ value: T) throws {
    let old = try JSONEncoder().encode(value)
    let current = try TataraJSON.data(value)
    #expect(try TataraJSON.decode(T.self, from: old) == value)
    #expect(try JSONDecoder().decode(T.self, from: current) == value)
    #expect(try RPCValue.encode(value) == JSONDecoder().decode(RPCValue.self, from: old))
  }

}
