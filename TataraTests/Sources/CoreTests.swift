// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import TataraCore
import Testing

struct CoreTests {
  @Test
  func `repository validation`() throws {
    #expect(throws: TataraError.self) { try RepositoryID("../repository") }
    #expect(throws: TataraError.self) { try RepositoryID("owner/repo;uname") }
    #expect(try RepositoryID("PangMo5/Tatara").slug == "PangMo5/Tatara")
  }

  @Test
  func `pull request URLs identify a repository and PR independently of the checkout`() throws {
    let target = try PullRequestTarget(url: "https://GitHub.Example.com/owner/my-repo/pull/123/files?diff=split#diff-a")
    #expect(target.repository.description == "github.example.com/owner/my-repo")
    #expect(target.number == 123)
  }

  @Test(arguments: [
    "http://github.com/owner/repo/pull/1",
    "https://user@github.com/owner/repo/pull/1",
    "https://github.com/owner/repo/issues/1",
    "https://github.com/owner/repo/pull/0",
    "https://github.com/owner/repo/pull/1a",
  ])
  func `invalid pull request URLs are rejected`(url: String) {
    #expect(throws: TataraError.self) { try PullRequestTarget(url: url) }
  }

  @Test
  func `source text never executes terminal controls`() {
    let safe = TerminalText.sanitize("\u{1B}]52;c;secret\u{7}safe\u{1B}[2J")
    #expect(!safe.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
  }

  @Test
  func `locale uses taiwan traditional chinese`() {
    #expect(Language.resolve("zh_TW.UTF-8") == .traditionalChinese)
    #expect(Language.resolve("ko_KR.UTF-8") == .korean)
  }
}
