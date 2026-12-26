// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Synchronization
import TataraCore
import TataraKit
import TataraSystem
import Testing

struct StructuralDiffTests {
  @Test
  func `graph limits select separate cached comparisons without automatic escalation`() async throws {
    let limits = Mutex<[String]>([])
    let runner = CommandRunner { executable, args, _ in
      #expect(executable == "difft")

      if args == ["--version"] {
        return .init(output: Data("difft fixture".utf8))
      }

      let index = try #require(args.firstIndex(of: "--graph-limit"))
      let limit = args[index + 1]
      limits.withLock { $0.append(limit) }
      let language = limit == String(UInt64.max) ? "Swift" : "Text (exceeded DFT_GRAPH_LIMIT)"
      let result = """
        {"status":"changed","language":"\(language)","aligned_lines":[[0,0]],"chunks":[[{
          "rhs":{"line_number":0,"changes":[{"start":0,"end":4,"content":"UUID","highlight":"type"}]}
        }]]}
        """

      return .init(output: Data(result.utf8))
    }

    let old = String(repeating: "a", count: 40)
    let new = String(repeating: "b", count: 40)

    let forge = ForgeClient(content: { _, revision, _ in
      Data((revision == old ? "Result\n" : "UUID, Result\n").utf8)
    })

    let engine = Difftastic(forge: forge, runner: runner)

    var request = try DiffRequest(
      repository: RepositoryID("owner/repo"),
      revision: PullRequestRevision(mergeBase: old, head: new),
      file: ChangedFile(path: "Example.swift"),
    )

    let defaultDiff = try await engine.render(request)
    #expect(defaultDiff.language == "Text (exceeded DFT_GRAPH_LIMIT)")
    #expect(limits.withLock { $0 } == ["10000000"])
    request.graphLimit = 12_000_000
    let configuredDiff = try await engine.render(request)
    #expect(configuredDiff.cacheIdentity != defaultDiff.cacheIdentity)
    request.graphLimit = .max
    let maximumDiff = try await engine.render(request)
    #expect(maximumDiff.language == "Swift")
    #expect(maximumDiff.rows.first?.right?.spans.filter { $0.role == .added }.map(\.text) == ["UUID"])
    request.graphLimit = DiffRequest.defaultGraphLimit
    #expect(try await engine.render(request) == defaultDiff)
    #expect(limits.withLock { $0 } == ["10000000", "12000000", String(UInt64.max)])
  }

  @Test(arguments: ["created", "changed", "deleted"])
  func `binary results never acquire source anchors`(status: String) throws {
    let data = try JSONSerialization.data(withJSONObject: ["language": "Binary", "status": status])
    let value = try ReviewDiff.decode(data, before: "", after: "\u{0}text", path: "binary.dat")
    #expect(value.status == "binary")
    #expect(value.rows.isEmpty)
    #expect(try value.firstChange() == nil)
  }

  @Test
  func `overlapping chunks repeat a changed token without duplicating its span`() throws {
    let text = "// 이전"
    let token: [String: Any] = ["start": 0, "end": text.utf8.count, "content": text, "highlight": "comment"]
    let row = ["lhs": ["line_number": 0, "changes": [token]]]
    let duplicate = try JSONSerialization.data(withJSONObject: [
      "language": "Swift",
      "status": "changed",
      "aligned_lines": [[0, 0]],
      "chunks": [[row], [row]],
    ] as [String: Any])

    let diff = try ReviewDiff.decode(duplicate, before: text, after: "// 다음", path: "File.swift")
    let spans = try #require(diff.rows.first?.left?.spans)
    #expect(spans.map(\.text) == [text])
    #expect(spans.map(\.role) == [.removed])

    let overlap: [String: Any] = ["start": 1, "end": 2, "content": "/", "highlight": "comment"]
    let conflictingRow = ["lhs": ["line_number": 0, "changes": [overlap]]]
    let conflict = try JSONSerialization.data(withJSONObject: [
      "language": "Swift",
      "status": "changed",
      "aligned_lines": [[0, 0]],
      "chunks": [[row], [conflictingRow]],
    ] as [String: Any])

    #expect(throws: TataraError.self) {
      try ReviewDiff.decode(conflict, before: text, after: "// 다음", path: "File.swift")
    }
  }

  @Test
  func `incomplete alignment cannot hide a real source line`() throws {
    let data = try JSONSerialization.data(withJSONObject: [
      "language": "Text",
      "status": "changed",
      "aligned_lines": [[0, 0], [2, 1]],
      "chunks": [],
    ] as [String: Any])

    #expect(throws: TataraError.self) { try ReviewDiff.decode(data, before: "a\nb\nc", after: "a\nc", path: "text.txt") }
  }

  @Test
  func `complete alignment survives collapsed context and serialization`() throws {
    let source = (0..<20).map { "value\($0)" }
    var after = source
    after[10] = "changed"
    let alignment: [[Int?]] = (0..<20).map { [$0, $0] }
    let json: [String: Any] = [
      "language": "Text",
      "status": "changed",
      "aligned_lines": alignment,
      "chunks": [[[
        "lhs": [
          "line_number": 10,
          "changes": [["start": 0, "end": 7, "content": "value10", "highlight": "comment"]],
        ],
        "rhs": [
          "line_number": 10,
          "changes": [["start": 0, "end": 7, "content": "changed", "highlight": "keyword"]],
        ],
      ]]],
    ]

    let value = try ReviewDiff.decode(
      JSONSerialization.data(withJSONObject: json),
      before: source.joined(separator: "\n"),
      after: after.joined(separator: "\n"),
      path: "example.txt",
    )

    #expect(value.rows.count < 20)
    #expect(value.alignment?.count == 20)
    #expect(value.alignment?.first == [1, 1])
    #expect(try value.firstChange()?.line == 11)
    let roundtrip = try JSONDecoder().decode(ReviewDiff.self, from: JSONEncoder().encode(value))
    #expect(roundtrip == value)
  }

  @Test(arguments: [("created", InlineComment.Side.right), ("deleted", InlineComment.Side.left)])
  func `whole file changes select an actual first source line`(status: String, side: InlineComment.Side) throws {
    let data = try JSONSerialization.data(withJSONObject: ["status": status, "language": "Text"])
    let value = try ReviewDiff.decode(
      data,
      before: status == "deleted" ? "first\n" : "",
      after: status == "created"
        ? "first\n"
        : "",
      path: "new.txt",
    )

    #expect(try value.firstChange() == SourceLocation(path: "new.txt", line: 1, side: side))
  }
}
