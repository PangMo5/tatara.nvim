// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import TataraCore
import TataraKit
import TataraSystem

// MARK: - GitHubAdapter

public struct GitHubAdapter: Sendable {

  // MARK: Lifecycle

  public init(runner: CommandRunner = .live, cache: CacheClient = .disabled, localGit: LocalGitReader = .disabled) {
    self.runner = runner
    self.cache = cache
    self.localGit = localGit
  }

  // MARK: Public

  public let runner: CommandRunner
  public let cache: CacheClient
  public let localGit: LocalGitReader

  public var capabilities: ForgeCapabilities {
    .init(reviews: true, inlineComments: true, issues: true)
  }

  public var client: ForgeClient {
    ForgeClient(
      invalidate: { try await cache.invalidate(Self.metadataNamespace($0)) },
      cachedPage: cachedPage,
      listPreview: listPreview,
      list: list,
      search: search,
      labels: labels,
      cachedDetail: cachedDetail,
      detail: detail,
      content: content,
      submit: submit,
      commentContext: commentContext,
      mutateComment: mutateComment,
    )
  }

  @concurrent
  public func accountIdentifier(host: String) async throws -> String {
    let value = try await runner.checked("gh", ["api", "--hostname", host, "user", "--jq", ".id"]).text
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, value.allSatisfy(\.isNumber) else { throw TataraError(
      .invalidResponse,
      detail: "Missing GitHub account identity.",
    ) }
    return value
  }

  @concurrent
  public func detectRepository(host: String? = nil) async throws -> RepositoryID {
    struct Repository: Decodable { var nameWithOwner: String
      var url: URL
    }
    let output = try await runner.checked("gh", ["repo", "view", "--json", "nameWithOwner,url"])
    let value = try decode(Repository.self, output.output)
    guard let resolvedHost = value.url.host, host == nil || host?.lowercased() == resolvedHost.lowercased() else {
      throw TataraError(.invalidRepository, detail: "The current repository does not match --host. Pass --repo explicitly.")
    }
    return try RepositoryID(value.nameWithOwner, host: resolvedHost)
  }

  /// Let gh resolve the current checkout, including fork tracking; verify its identity.
  @concurrent
  public func currentPullRequest(_ repository: RepositoryID) async throws -> ForgeItem {
    struct Current: Decodable {
      let number: Int
      let title: String
      let url: URL
      let author: Author
      let state: String
      let isDraft: Bool
      struct Author: Decodable { let login: String }
    }
    let output: CommandResult
    do {
      output = try await runner.checked("gh", ["pr", "view", "--json", "number,title,url,author,state,isDraft"])
    } catch let error as TataraError where error.code == .commandFailed
      && error.detail.trimmingCharacters(in: .whitespacesAndNewlines)
      .wholeMatch(of: /gh: no pull requests found for branch "[^\n]+"/) != nil
    {
      // gh's branch finder reports a missing PR on stderr with the generic failure exit status.
      throw TataraError(.noCurrentPullRequest)
    }
    let value = try decode(Current.self, output.output)
    guard
      value.number > 0,
      let state = ItemState(rawValue: value.state.lowercased()),
      value.url.scheme == "https",
      value.url.host?.lowercased() == repository.host.lowercased(),
      value.url.path.lowercased() == "/\(repository.owner)/\(repository.name)/pull/\(value.number)".lowercased()
    else {
      throw TataraError(.invalidResponse, detail: "The current branch PR does not belong to the detected repository.")
    }
    return ForgeItem(
      id: .init(repository: repository, number: value.number),
      kind: .pullRequest,
      title: value.title,
      author: value.author.login,
      url: value.url,
      state: state,
      isDraft: value.isDraft,
    )
  }

  @concurrent
  public func cachedPage(
    _ repository: RepositoryID,
    _ kind: ItemKind,
    _ query: String,
    _ page: Int,
    maximumAge: Double,
  ) async throws -> ItemPage? {
    let key = Self.pageKey(kind, query, page)
    guard let data = try await cache.read(Self.metadataNamespace(repository), key, maximumAge) else { return nil }
    let result = try decode(ItemPage.self, data)
    guard result.items.allSatisfy({ $0.kind == kind && $0.id.repository == repository }) else {
      throw TataraError(.invalidResponse, detail: "The cached page does not match the requested repository and item kind.")
    }
    return result
  }

  @concurrent
  public func listPreview(_ repository: RepositoryID) async throws -> ItemPage? {
    let values = try await openItems(repository, kind: .pullRequest, page: 1)
    return ItemPage(
      items: values.map { $0.model(repository, .pullRequest) },
      nextPage: values.count == Self.listPageSize ? 2 : nil,
    )
  }

  @concurrent
  public func list(_ repository: RepositoryID, _ kind: ItemKind, _ page: Int) async throws -> ItemPage {
    let key = Self.pageKey(kind, "", page)
    if kind == .pullRequest, page == 1 {
      let result = try await firstPullPage(repository)
      try Task.checkCancellation()
      try await cache.write(Self.metadataNamespace(repository), key, JSONEncoder().encode(result))
      return result
    }
    let values = try await openItems(repository, kind: kind, page: page)
    let items = try await enrich(
      values.filter { kind != .issue || $0.pullRequest == nil }.map { $0.model(repository, kind) },
      repository: repository,
    )
    let result = ItemPage(items: items, nextPage: values.count == Self.listPageSize ? page + 1 : nil)
    try Task.checkCancellation()
    try await cache.write(Self.metadataNamespace(repository), key, JSONEncoder().encode(result))
    return result
  }

  @concurrent
  public func search(_ repository: RepositoryID, _ kind: ItemKind, _ query: String, _ page: Int) async throws -> ItemPage {
    struct Results: Decodable {
      let total_count: Int
      let incomplete_results: Bool
      let items: [ItemDTO]
    }
    let key = Self.pageKey(kind, query, page)
    let q = "repo:\(repository.slug) is:\(kind == .pullRequest ? "pr" : "issue") \(query)"
    let output = try await runner.checked("gh", [
      "api",
      "--hostname",
      repository.host,
      "--method",
      "GET",
      "search/issues",
      "-f",
      "q=\(q)",
      "-f",
      "sort=updated",
      "-f",
      "order=desc",
      "-f",
      "per_page=100",
      "-f",
      "page=\(page)",
    ])
    let result = try decode(Results.self, output.output)
    guard !result.incomplete_results, result.total_count <= 1000 else {
      throw TataraError(.incompleteResponse, detail: "Refine the search to at most 1,000 complete results.")
    }
    for item in result.items {
      let path = item.htmlURL.path.split(separator: "/")
      guard
        item.htmlURL.host?.lowercased() == repository.host.lowercased(),
        path.count >= 4,
        "\(path[0])/\(path[1])".lowercased() == repository.slug.lowercased(),
        path[2] == (kind == .pullRequest ? "pull" : "issues"),
        Int(path[3]) == item.number
      else {
        throw TataraError(.invalidResponse, detail: "The search escaped the selected repository or item kind.")
      }
    }
    let value = try await ItemPage(
      items: enrich(result.items.map { $0.model(repository, kind) }, repository: repository),
      nextPage: page * 100 < result.total_count ? page + 1 : nil,
    )
    try Task.checkCancellation()
    try await cache.write(Self.metadataNamespace(repository), key, JSONEncoder().encode(value))
    return value
  }

  @concurrent
  public func labels(_ repository: RepositoryID) async throws -> [String] {
    if let data = try await cache.read(Self.metadataNamespace(repository), "labels", 300) {
      return try decode([String].self, data)
    }
    let values: [LabelDTO] = try await pages(repository, "labels")
    let result = values.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    try Task.checkCancellation()
    try await cache.write(Self.metadataNamespace(repository), "labels", JSONEncoder().encode(result))
    return result
  }

  @concurrent
  public func cachedDetail(_ item: ForgeItem, maximumAge: Double) async throws -> ItemDetail? {
    let repository = item.id.repository
    guard let data = try await cache.read(Self.metadataNamespace(repository), "detail:\(item.id.number)", maximumAge)
    else { return nil }
    let cached = try decode(ItemDetail.self, data)
    guard cached.item.id == item.id, cached.item.kind == item.kind else {
      throw TataraError(.invalidResponse, detail: "The cached review does not match the requested item.")
    }
    return cached
  }

  @concurrent
  public func detail(_ item: ForgeItem) async throws -> ItemDetail {
    let repository = item.id.repository
    let number = item.id.number
    let key = "detail:\(number)"
    async let comments: [CommentDTO] = pages(repository, "issues/\(number)/comments")
    if item.kind == .issue {
      let value: ItemDTO = try await get(repository, "issues/\(number)")
      let result = try await ItemDetail(item: value.model(repository, .issue), comments: comments.map(\.model))
      try Task.checkCancellation()
      try await cache.write(Self.metadataNamespace(repository), key, JSONEncoder().encode(result))
      return result
    }
    let value: PullRequestDTO = try await get(repository, "pulls/\(number)")
    async let summary = enrich([value.model(repository)], repository: repository)
    async let files: [FileDTO] = pages(repository, "pulls/\(number)/files")
    async let comparison: CompareDTO = get(repository, "compare/\(value.base.sha)...\(value.head.sha)")
    async let reviews: [ReviewDTO] = pages(repository, "pulls/\(number)/reviews")
    async let inline: [CommentDTO] = pages(repository, "pulls/\(number)/comments")
    async let checks: [ChecksDTO] = pageObjects(repository, "commits/\(value.head.sha)/check-runs")
    async let status: StatusDTO = get(repository, "commits/\(value.head.sha)/status")
    let (changed, compared, reviewed, discussions, checkPages, commitStatus, conversation) = try await (
      files,
      comparison,
      reviews,
      inline,
      checks,
      status,
      comments,
    )
    guard changed.count == value.changedFiles else {
      throw TataraError(.incompleteResponse, detail: "GitHub returned \(changed.count) of \(value.changedFiles) changed files.")
    }
    let metadata = GitHubMetadata(
      baseBranch: value.base.ref,
      headBranch: value.head.label,
      mergeableState: value.mergeableState ?? "unknown",
      checks: checkPages.flatMap(\.checkRuns).map { "\($0.name): \($0.conclusion ?? $0.status)" }
        + commitStatus.statuses.map { "\($0.context): \($0.state)" },
      reviews: reviewed.map { "@\($0.user?.login ?? "ghost"): \($0.state)" },
    )
    let enriched = try await summary
    guard let current = enriched.first, current.github?.headOID == value.head.sha else {
      throw TataraError(
        .revisionChanged,
        detail: "The pull request head changed while loading metadata. Refresh to load its current head.",
      )
    }
    let result = ItemDetail(
      item: current,
      revision: .init(mergeBase: compared.mergeBaseCommit.sha, head: value.head.sha),
      files: changed.map(\.model),
      comments: (conversation + discussions).map(\.model),
      metadata: .github(metadata),
    )
    try Task.checkCancellation()
    try await cache.write(Self.metadataNamespace(repository), key, JSONEncoder().encode(result))
    return result
  }

  @concurrent
  public func content(_ repository: RepositoryID, _ revision: String, _ path: String) async throws -> Data {
    guard revision.range(of: "^[a-fA-F0-9]{40,64}$", options: .regularExpression) != nil else {
      throw TataraError(.invalidResponse, detail: "Invalid Git object ID.")
    }
    let namespace = "snapshot-v1:\(repository):\(revision)"
    if let data = try await cache.read(namespace, path, nil) {
      return data
    }
    if let data = try await localGit.read(repository, revision, path) {
      try Task.checkCancellation()
      try await cache.write(namespace, path, data)
      return data
    }
    let escaped = path.split(separator: "/", omittingEmptySubsequences: false)
      .lazy.map { String($0).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }.joined(separator: "/")
    let result = try await runner.checked("gh", [
      "api",
      "--hostname",
      repository.host,
      "--method",
      "GET",
      "-H",
      "Accept: application/vnd.github.raw+json",
      "repos/\(repository.slug)/contents/\(escaped)?ref=\(revision)",
    ]).output
    try Task.checkCancellation()
    try await cache.write(namespace, path, result)
    return result
  }

  @concurrent
  public func submit(_ submission: ReviewSubmission) async throws {
    guard
      !submission.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !submission.comments.isEmpty || submission
        .fileComment != nil || submission
        .event == .approve
    else {
      throw TataraError(.emptyReview)
    }
    let repository = submission.item.id.repository
    let number = submission.item.id.number
    let endpoint: String
    let payload: Data
    if submission.item.kind == .pullRequest {
      let current: PullRequestDTO = try await get(repository, "pulls/\(number)")
      guard current.head.sha == submission.expectedHead else { throw TataraError(
        .revisionChanged,
        detail: "Reviewed head: \(submission.expectedHead ?? "unknown"). Current head: \(current.head.sha).",
      ) }
      if let expectedBase = submission.expectedMergeBase {
        let comparison: CompareDTO = try await get(repository, "compare/\(current.base.sha)...\(current.head.sha)")
        guard comparison.mergeBaseCommit.sha == expectedBase else { throw TataraError(
          .revisionChanged,
          detail: "Reviewed merge base: \(expectedBase). Current merge base: \(comparison.mergeBaseCommit.sha).",
        ) }
      }
      guard current.state == "open" else { throw TataraError(
        .unavailable,
        detail: "The pull request is closed.",
      ) }
      if let comment = submission.fileComment {
        guard
          submission.singleComment,
          submission.event == .comment,
          submission.body.isEmpty,
          submission.comments.isEmpty,
          comment.body.utf8.count <= 65536,
          !comment.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw TataraError(.invalidResponse) }
        endpoint = "pulls/\(number)/comments"
        payload = try JSONSerialization.data(withJSONObject: [
          "body": comment.body,
          "path": comment.path,
          "subject_type": "file",
          "commit_id": current.head.sha,
        ])
      } else if submission.singleComment {
        guard submission.event == .comment, submission.body.isEmpty, submission.comments.count == 1 else {
          throw TataraError(
            .invalidResponse,
            detail: "A single comment must contain exactly one inline comment and no review summary.",
          )
        }
        let encoded = try JSONEncoder().encode(submission.comments[0])
        guard var comment = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
          throw TataraError(.invalidResponse, detail: "Could not encode the inline comment.")
        }
        comment["commit_id"] = current.head.sha
        endpoint = "pulls/\(number)/comments"
        payload = try JSONSerialization.data(withJSONObject: comment)
      } else {
        endpoint = "pulls/\(number)/reviews"
        payload = try JSONEncoder().encode(ReviewPayload(
          body: submission.body,
          event: submission.event.rawValue,
          commitID: current.head.sha,
          comments: submission.comments,
        ))
      }
    } else {
      guard submission.event == .comment, submission.comments.isEmpty, submission.fileComment == nil else { throw TataraError(
        .unavailable,
        detail: "Issues support comments, not pull request reviews.",
      ) }
      endpoint = "issues/\(number)/comments"
      payload = try JSONEncoder().encode(CommentPayload(body: submission.body))
    }
    try await cache.invalidate(Self.metadataNamespace(repository))
    // The reviewed commit is part of the write itself. Never retry writes automatically.
    _ = try await runner.checked(
      "gh",
      [
        "api",
        "--hostname",
        repository.host,
        "--method",
        "POST",
        "repos/\(repository.slug)/\(endpoint)",
        "--input",
        "-",
      ],
      input: String(decoding: payload, as: UTF8.self),
    )
  }

  // MARK: Private

  private static let listPageSize = 30

  private static func metadataNamespace(_ repository: RepositoryID) -> String {
    "metadata-v3:\(repository)"
  }

  private static func pageKey(_ kind: ItemKind, _ query: String, _ page: Int) -> String {
    query.isEmpty ? "list-\(listPageSize):\(kind):\(page)" : "search:\(kind):\(query):\(page)"
  }

  private func openItems(_ repository: RepositoryID, kind: ItemKind, page: Int) async throws -> [ItemDTO] {
    let collection = kind == .pullRequest ? "pulls" : "issues"
    return try await get(
      repository,
      "\(collection)?state=open&sort=updated&direction=desc&per_page=\(Self.listPageSize)&page=\(page)",
    )
  }

  /// The initial rich selection page is one snapshot, rather than REST followed by GraphQL.
  private func firstPullPage(_ repository: RepositoryID) async throws -> ItemPage {
    let query = """
      query($owner: String!, $name: String!) {
        repository(owner: $owner, name: $name) {
          pullRequests(first: \(Self.listPageSize), states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
            nodes {
              number title body url state isDraft author { login }
              createdAt updatedAt closedAt mergedAt headRefOid headRefName baseRefName
              reviewDecision totalCommentsCount statusCheckRollup { state }
              additions deletions changedFiles commits { totalCount }
              milestone { title }
              labels(first: 100) { nodes { name } pageInfo { hasNextPage } }
              assignees(first: 100) { nodes { login } pageInfo { hasNextPage } }
              reviewRequests(first: 100) {
                nodes { requestedReviewer { __typename ... on User { login } ... on Team { slug } ... on Mannequin { login } } }
                pageInfo { hasNextPage }
              }
            }
            pageInfo { hasNextPage }
          }
        }
      }
      """
    let payload = try JSONSerialization.data(withJSONObject: [
      "query": query,
      "variables": ["owner": repository.owner, "name": repository.name],
    ])
    let output = try await runner.checked(
      "gh",
      ["api", "--hostname", repository.host, "graphql", "--input", "-"],
      input: String(decoding: payload, as: UTF8.self),
    )
    let response = try decode(PullListResponse.self, output.output)
    if let errors = response.errors, !errors.isEmpty {
      throw TataraError(.invalidResponse, detail: errors.map(\.message).joined(separator: "\n"))
    }
    guard let page = response.data?.repository?.pullRequests else {
      throw TataraError(.incompleteResponse, detail: "GitHub did not return the pull request page.")
    }
    var items = [ForgeItem]()
    for value in page.nodes {
      var item = try value.model(repository)
      // Overflowing nested connections are completed from the full native REST record.
      if value.labels.pageInfo.hasNextPage || value.assignees.pageInfo.hasNextPage || value.reviewRequests.pageInfo.hasNextPage {
        let full: ItemDTO = try await get(repository, "pulls/\(value.number)")
        let complete = full.model(repository, .pullRequest)
        guard
          complete.id == item.id,
          complete.url == item.url,
          complete.github?.updatedAt == item.github?.updatedAt
        else {
          throw TataraError(.revisionChanged, detail: "Pull request metadata changed while completing its connections.")
        }
        item.labels = complete.labels
        item.github?.assignees = complete.github?.assignees ?? []
        item.github?.requestedReviewers = complete.github?.requestedReviewers ?? []
        item.github?.requestedTeams = complete.github?.requestedTeams ?? []
      }
      items.append(item)
    }
    return ItemPage(items: items, nextPage: page.pageInfo.hasNextPage ? 2 : nil)
  }

  /// One bounded GraphQL request enriches a REST page; no per-row subprocesses or inferred decisions.
  private func enrich(_ items: [ForgeItem], repository: RepositoryID) async throws -> [ForgeItem] {
    let pulls = items.filter { $0.kind == .pullRequest }
    guard !pulls.isEmpty else { return items }
    let fields = pulls.lazy.map { "p\($0.id.number): pullRequest(number: \($0.id.number)) { ...Summary }" }
      .joined(separator: "\n")
    let query = """
      query($owner: String!, $name: String!) {
        repository(owner: $owner, name: $name) { \(fields) }
      }
      fragment Summary on PullRequest {
        number url state isDraft
        createdAt updatedAt closedAt mergedAt headRefOid headRefName baseRefName
        reviewDecision totalCommentsCount statusCheckRollup { state }
        additions deletions changedFiles commits { totalCount }
      }
      """
    let payload = try JSONSerialization.data(withJSONObject: [
      "query": query,
      "variables": ["owner": repository.owner, "name": repository.name],
    ])
    let output = try await runner.checked(
      "gh",
      ["api", "--hostname", repository.host, "graphql", "--input", "-"],
      input: String(decoding: payload, as: UTF8.self),
    )
    let response = try decode(SummaryResponse.self, output.output)
    if let errors = response.errors, !errors.isEmpty {
      throw TataraError(.invalidResponse, detail: errors.map(\.message).joined(separator: "\n"))
    }
    guard let values = response.data?.repository else {
      throw TataraError(.incompleteResponse, detail: "GitHub did not return pull request metadata.")
    }
    return try items.map { item in
      guard item.kind == .pullRequest else { return item }
      guard
        let optional = values["p\(item.id.number)"],
        let summary = optional,
        summary.number == item.id.number,
        summary.url == item.url
      else {
        throw TataraError(.incompleteResponse, detail: "GitHub metadata does not match pull request #\(item.id.number).")
      }
      // REST owns labels, assignees and requested reviewers; reject mixed update snapshots.
      if let updated = item.github?.updatedAt, updated != summary.updatedAt {
        throw TataraError(
          .revisionChanged,
          detail: "Pull request #\(item.id.number) changed while loading. Refresh to load current metadata.",
        )
      }
      var result = item
      result.state = summary.state == "MERGED" ? .merged : summary.state == "OPEN" ? .open : .closed
      result.isDraft = summary.isDraft
      var info = item.github ?? .init()
      info.createdAt = summary.createdAt
      info.updatedAt = summary.updatedAt
      info.closedAt = summary.closedAt
      info.mergedAt = summary.mergedAt
      info.headOID = summary.headRefOid
      info.headBranch = summary.headRefName
      info.baseBranch = summary.baseRefName
      info.reviewDecision = summary.reviewDecision
      info.checksState = summary.statusCheckRollup?.state
      info.commentCount = summary.totalCommentsCount
      info.additions = summary.additions
      info.deletions = summary.deletions
      info.changedFiles = summary.changedFiles
      info.commits = summary.commits.totalCount
      result.github = info
      return result
    }
  }

  private func get<Value: Decodable>(_ repository: RepositoryID, _ endpoint: String) async throws -> Value {
    let result = try await runner.checked(
      "gh",
      ["api", "--hostname", repository.host, "--method", "GET", "repos/\(repository.slug)/\(endpoint)"],
    )
    return try decode(Value.self, result.output)
  }

  private func pages<Value: Decodable>(_ repository: RepositoryID, _ endpoint: String) async throws -> [Value] {
    let values: [[Value]] = try await pageObjects(repository, endpoint)
    return values.flatMap(\.self)
  }

  private func pageObjects<Value: Decodable>(_ repository: RepositoryID, _ endpoint: String) async throws -> [Value] {
    let result = try await runner.checked(
      "gh",
      [
        "api",
        "--hostname",
        repository.host,
        "--method",
        "GET",
        "--paginate",
        "--slurp",
        "repos/\(repository.slug)/\(endpoint)?per_page=100",
      ],
    )
    return try decode([Value].self, result.output)
  }

  private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
    try Task.checkCancellation()
    let value: Value
    do { value = try JSONDecoder().decode(type, from: data) }
    catch { throw TataraError(.invalidResponse, detail: String(describing: error)) }
    try Task.checkCancellation()
    return value
  }

}

// MARK: - UserDTO

private struct UserDTO: Decodable { var login: String }

// MARK: - LabelDTO

private struct LabelDTO: Decodable { var name: String }

// MARK: - MilestoneDTO

private struct MilestoneDTO: Decodable { var title: String }

// MARK: - TeamDTO

private struct TeamDTO: Decodable { var slug: String }

// MARK: - PullListResponse

private struct PullListResponse: Decodable {
  struct PageInfo: Decodable { var hasNextPage: Bool }
  struct Page: Decodable { var nodes: [ListedPullDTO]
    var pageInfo: PageInfo
  }

  struct Repository: Decodable { var pullRequests: Page }
  struct Payload: Decodable { var repository: Repository? }

  var data: Payload?
  var errors: [SummaryResponse.Failure]?
}

// MARK: - ListConnection

private struct ListConnection<Value: Decodable>: Decodable {
  var nodes: [Value]
  var pageInfo: PullListResponse.PageInfo
}

// MARK: - ListedPullDTO

private struct ListedPullDTO: Decodable {

  // MARK: Lifecycle

  init(from decoder: any Decoder) throws {
    summary = try PullSummaryDTO(from: decoder)
    let values = try decoder.container(keyedBy: CodingKeys.self)
    title = try values.decode(String.self, forKey: .title)
    body = try values.decode(String.self, forKey: .body)
    author = try values.decodeIfPresent(UserDTO.self, forKey: .author)
    milestone = try values.decodeIfPresent(MilestoneDTO.self, forKey: .milestone)
    labels = try values.decode(ListConnection<LabelDTO>.self, forKey: .labels)
    assignees = try values.decode(ListConnection<UserDTO>.self, forKey: .assignees)
    reviewRequests = try values.decode(ListConnection<Reviewer>.self, forKey: .reviewRequests)
  }

  // MARK: Internal

  struct Reviewer: Decodable {
    struct Identity: Decodable { var login: String?
      var slug: String?
    }

    var requestedReviewer: Identity?
  }

  enum CodingKeys: String, CodingKey { case title, body, author, milestone, labels, assignees, reviewRequests }

  let summary: PullSummaryDTO
  let title: String
  let body: String
  let author: UserDTO?
  let milestone: MilestoneDTO?
  let labels: ListConnection<LabelDTO>
  let assignees: ListConnection<UserDTO>
  let reviewRequests: ListConnection<Reviewer>

  var number: Int {
    summary.number
  }

  func model(_ repository: RepositoryID) throws -> ForgeItem {
    let path = summary.url.path.split(separator: "/")
    guard
      summary.url.host?.lowercased() == repository.host.lowercased(),
      path.count == 4,
      "\(path[0])/\(path[1])".lowercased() == repository.slug.lowercased(),
      path[2] == "pull",
      Int(path[3]) == number
    else {
      throw TataraError(.invalidResponse, detail: "The pull request page escaped its repository.")
    }
    return ForgeItem(
      id: .init(repository: repository, number: number),
      kind: .pullRequest,
      title: title,
      author: author?.login ?? "ghost",
      body: body,
      url: summary.url,
      state: summary.state == "MERGED" ? .merged : summary.state == "OPEN" ? .open : .closed,
      labels: labels.nodes.map(\.name),
      isDraft: summary.isDraft,
      github: .init(
        createdAt: summary.createdAt,
        updatedAt: summary.updatedAt,
        closedAt: summary.closedAt,
        mergedAt: summary.mergedAt,
        assignees: assignees.nodes.map(\.login),
        milestone: milestone?.title,
        requestedReviewers: reviewRequests.nodes.compactMap { $0.requestedReviewer?.login },
        requestedTeams: reviewRequests.nodes.compactMap { $0.requestedReviewer?.slug },
        commentCount: summary.totalCommentsCount,
        reviewDecision: summary.reviewDecision,
        checksState: summary.statusCheckRollup?.state,
        headOID: summary.headRefOid,
        headBranch: summary.headRefName,
        baseBranch: summary.baseRefName,
        additions: summary.additions,
        deletions: summary.deletions,
        changedFiles: summary.changedFiles,
        commits: summary.commits.totalCount,
      ),
    )
  }

}

// MARK: - SummaryResponse

private struct SummaryResponse: Decodable {
  struct Payload: Decodable { var repository: [String: PullSummaryDTO?]? }
  struct Failure: Decodable { var message: String }

  var data: Payload?
  var errors: [Failure]?
}

// MARK: - PullSummaryDTO

private struct PullSummaryDTO: Decodable {
  struct Rollup: Decodable { var state: GitHubItemSummary.ChecksState }
  struct Count: Decodable { var totalCount: Int }

  var number: Int
  var url: URL
  var state: String
  var isDraft: Bool
  var createdAt: String
  var updatedAt: String
  var closedAt: String?
  var mergedAt: String?
  var headRefOid: String
  var headRefName: String
  var baseRefName: String
  var reviewDecision: GitHubItemSummary.ReviewDecision?
  var totalCommentsCount: Int?
  var statusCheckRollup: Rollup?
  var additions: Int
  var deletions: Int
  var changedFiles: Int
  var commits: Count
}

// MARK: - ItemDTO

private struct ItemDTO: Decodable {
  struct PullMarker: Decodable {
    enum CodingKeys: String, CodingKey { case mergedAt = "merged_at" }

    var mergedAt: String?
  }

  enum CodingKeys: String, CodingKey {
    case createdAt = "created_at"
    case updatedAt = "updated_at"
    case closedAt = "closed_at"
    case requestedReviewers = "requested_reviewers"
    case requestedTeams = "requested_teams"
    case assignees
    case milestone
    case comments
    case number
    case title
    case user
    case body
    case state
    case labels
    case draft
    case base
    case head
    case htmlURL = "html_url"
    case pullRequest = "pull_request"
  }

  var createdAt: String?
  var updatedAt: String?
  var closedAt: String?
  var assignees: [UserDTO]?
  var milestone: MilestoneDTO?
  var requestedReviewers: [UserDTO]?
  var requestedTeams: [TeamDTO]?
  var comments: Int?
  var number: Int
  var title: String
  var user: UserDTO?
  var body: String?
  var htmlURL: URL
  var state: String
  var labels: [LabelDTO]
  var draft: Bool?
  var base: PullRequestDTO.Ref?
  var head: PullRequestDTO.Ref?
  var pullRequest: PullMarker?

  func model(_ repository: RepositoryID, _ kind: ItemKind) -> ForgeItem {
    ForgeItem(
      id: .init(repository: repository, number: number),
      kind: kind,
      title: title,
      author: user?.login ?? "ghost",
      body: body ?? "",
      url: htmlURL,
      state: pullRequest?.mergedAt != nil ? .merged : state == "open" ? .open : .closed,
      labels: labels.map(\.name),
      isDraft: draft ?? false,
      github: .init(
        createdAt: createdAt,
        updatedAt: updatedAt,
        closedAt: closedAt,
        assignees: assignees?.map(\.login) ?? [],
        milestone: milestone?.title,
        requestedReviewers: requestedReviewers?.map(\.login) ?? [],
        requestedTeams: requestedTeams?.map(\.slug) ?? [],
        commentCount: kind == .issue ? comments : nil,
        headOID: head?.sha,
        headBranch: head?.label,
        baseBranch: base?.ref,
      ),
    )
  }
}

// MARK: - PullRequestDTO

private struct PullRequestDTO: Decodable {
  struct Ref: Decodable { var sha: String
    var ref: String
    var label: String
  }

  enum CodingKeys: String, CodingKey {
    case createdAt = "created_at"
    case updatedAt = "updated_at"
    case closedAt = "closed_at"
    case requestedReviewers = "requested_reviewers"
    case requestedTeams = "requested_teams"
    case assignees
    case milestone
    case comments
    case number
    case title
    case user
    case body
    case state
    case labels
    case draft
    case merged
    case base
    case head
    case htmlURL = "html_url"
    case changedFiles = "changed_files"
    case mergeableState = "mergeable_state"
  }

  var createdAt: String?
  var updatedAt: String?
  var closedAt: String?
  var assignees: [UserDTO]?
  var milestone: MilestoneDTO?
  var requestedReviewers: [UserDTO]?
  var requestedTeams: [TeamDTO]?
  var comments: Int?
  var number: Int
  var title: String
  var user: UserDTO?
  var body: String?
  var htmlURL: URL
  var state: String
  var labels: [LabelDTO]
  var draft: Bool
  var merged: Bool
  var base: Ref
  var head: Ref
  var changedFiles: Int
  var mergeableState: String?

  func model(_ repository: RepositoryID) -> ForgeItem {
    ForgeItem(
      id: .init(repository: repository, number: number),
      kind: .pullRequest,
      title: title,
      author: user?.login ?? "ghost",
      body: body ?? "",
      url: htmlURL,
      state: merged ? .merged : state == "open" ? .open : .closed,
      labels: labels.map(\.name),
      isDraft: draft,
      github: .init(
        createdAt: createdAt,
        updatedAt: updatedAt,
        closedAt: closedAt,
        assignees: assignees?.map(\.login) ?? [],
        milestone: milestone?.title,
        requestedReviewers: requestedReviewers?.map(\.login) ?? [],
        requestedTeams: requestedTeams?.map(\.slug) ?? [],
        commentCount: nil,
      ),
    )
  }
}

// MARK: - FileDTO

private struct FileDTO: Decodable {
  enum CodingKeys: String, CodingKey { case filename, status, additions, deletions, patch
    case previousFilename = "previous_filename"
  }

  var filename: String
  var previousFilename: String?
  var status: String
  var additions: Int
  var deletions: Int
  var patch: String?

  var model: ChangedFile {
    .init(
      path: filename,
      previousPath: previousFilename,
      status: status,
      additions: additions,
      deletions: deletions,
      patch: patch,
    )
  }
}

// MARK: - CompareDTO

private struct CompareDTO: Decodable {
  struct Commit: Decodable { var sha: String }
  enum CodingKeys: String, CodingKey { case mergeBaseCommit = "merge_base_commit" }

  var mergeBaseCommit: Commit
}

// MARK: - CommentDTO

private struct CommentDTO: Decodable {
  var id: Int
  var node_id: String?
  var html_url: URL?
  var updated_at: String?
  var in_reply_to_id: Int?
  var user: UserDTO?
  var body: String
  var path: String?
  var line: Int?
  var side: InlineComment.Side?
  var start_line: Int?
  var subject_type: String?
  var original_line: Int?
  var commit_id: String?

  var model: DiscussionComment {
    .init(
      id: id,
      author: user?.login ?? "ghost",
      body: body,
      context: path.map { "\($0):\(line.map(String.init) ?? "–")" },
      anchor: path.map { path in
        DiscussionAnchor(
          path: path,
          line: line,
          side: side,
          startLine: start_line,
          originalLine: original_line,
          commitID: commit_id,
          subjectType: subject_type,
        )
      },
      nodeID: node_id,
      url: html_url,
      updatedAt: updated_at,
      replyToID: in_reply_to_id,
    )
  }
}

// MARK: - ReviewDTO

private struct ReviewDTO: Decodable { var user: UserDTO?
  var state: String
}

// MARK: - ChecksDTO

private struct ChecksDTO: Decodable {
  struct Check: Decodable { var name: String
    var status: String
    var conclusion: String?
  }

  enum CodingKeys: String, CodingKey { case checkRuns = "check_runs" }

  var checkRuns: [Check]
}

// MARK: - StatusDTO

private struct StatusDTO: Decodable {
  struct Status: Decodable { var context: String
    var state: String
  }

  var statuses: [Status]
}

// MARK: - ReviewPayload

private struct ReviewPayload: Encodable {
  enum CodingKeys: String, CodingKey { case body, event, comments
    case commitID = "commit_id"
  }

  var body: String
  var event: String
  var commitID: String
  var comments: [InlineComment]
}

// MARK: - CommentPayload

private struct CommentPayload: Encodable { var body: String }

// MARK: - CommentGraphQL

private struct CommentGraphQL<Value: Decodable>: Decodable {
  struct Failure: Decodable { var message: String }

  var data: Value?
  var errors: [Failure]?
}

// MARK: - CommentNodePayload

private struct CommentNodePayload: Decodable {
  struct Parent: Decodable {
    struct Repository: Decodable { var nameWithOwner: String }

    var number: Int
    var locked: Bool
    var viewerCanUpdate: Bool
    var repository: Repository
  }

  struct Node: Decodable {
    struct Ref: Decodable { var id: String }
    struct Group: Decodable {
      struct Users: Decodable { var totalCount: Int }

      var content: ReactionContent
      var viewerHasReacted: Bool
      var users: Users
    }

    var id: String
    var body: String
    var updatedAt: String
    var url: URL
    var viewerCanUpdate: Bool
    var viewerDidAuthor: Bool
    var viewerCanDelete: Bool
    var viewerCanReact: Bool
    var parent: Parent
    var replyTo: Ref?
    var reactionGroups: [Group]
  }

  var node: Node?
  var viewer: UserDTO
}

// MARK: - ThreadPayload

private struct ThreadPayload: Decodable {
  struct PageInfo: Decodable { var hasNextPage: Bool
    var endCursor: String?
  }

  struct Thread: Decodable {
    struct Comments: Decodable { struct Node: Decodable { var id: String }

      var nodes: [Node]
    }

    var id: String
    var isResolved: Bool
    var viewerCanResolve: Bool
    var viewerCanUnresolve: Bool
    var viewerCanReply: Bool
    var comments: Comments
  }

  struct Connection: Decodable { var nodes: [Thread]
    var pageInfo: PageInfo
  }

  struct Pull: Decodable { var reviewThreads: Connection }
  struct Repository: Decodable { var pullRequest: Pull? }

  var repository: Repository?
}

extension GitHubAdapter {

  // MARK: Public

  @concurrent
  public func commentContext(_ item: ForgeItem, _ target: DiscussionComment) async throws -> CommentContext {
    let repository = item.id.repository
    let category = target.anchor == nil ? "issues" : "pulls"
    let response: CommentDTO = try await get(repository, "\(category)/comments/\(target.id)")
    var comment = response.model
    guard comment.key == target.key, let nodeID = comment.nodeID else {
      throw TataraError(.invalidResponse, detail: "GitHub did not return the selected comment identity.")
    }
    let common = "id body updatedAt url viewerCanUpdate viewerDidAuthor viewerCanDelete viewerCanReact reactionGroups { content viewerHasReacted users { totalCount } }"
    let query = """
      query($id: ID!) {
        viewer { login }
        node(id: $id) {
          ... on IssueComment { \(common) parent: issue { number locked viewerCanUpdate repository { nameWithOwner } } }
          ... on PullRequestReviewComment { \(common) replyTo { id } parent: pullRequest { number locked viewerCanUpdate repository { nameWithOwner } } }
        }
      }
      """
    let payload: CommentNodePayload = try await commentQuery(repository, query, variables: ["id": nodeID])
    guard
      let node = payload.node,
      node.id == nodeID,
      node.parent.number == item.id.number,
      node.parent.repository.nameWithOwner.lowercased() == repository.slug.lowercased(),
      node.url.scheme == "https",
      node.url.host == repository.host
    else {
      throw TataraError(.invalidResponse, detail: "Comment ownership does not match the selected repository and item.")
    }
    comment.body = node.body
    comment.updatedAt = node.updatedAt
    comment.url = node.url
    let thread = target.anchor == nil ? nil : try await commentThread(item, root: node.replyTo?.id ?? node.id)
    return .init(
      comment: comment,
      canReply: thread?.canReply ?? (!node.parent.locked || node.parent.viewerCanUpdate),
      canEdit: node.viewerDidAuthor && node.viewerCanUpdate,
      canDelete: node.viewerDidAuthor && node.viewerCanDelete,
      canReact: node.viewerCanReact,
      thread: thread,
      reactions: node.reactionGroups.map { .init(
        content: $0.content,
        count: $0.users.totalCount,
        viewerHasReacted: $0.viewerHasReacted,
      ) },
      viewer: payload.viewer.login,
    )
  }

  @concurrent
  public func mutateComment(_ mutation: CommentMutation) async throws {
    let repository = mutation.item.id.repository
    let current = try await commentContext(mutation.item, mutation.context.comment)
    guard current.viewer == mutation.context.viewer else { throw TataraError(
      .authentication,
      detail: "The active GitHub account changed. Reopen the comment before submitting.",
    ) }
    guard
      current.comment.body == mutation.context.comment.body,
      current.comment.updatedAt == mutation.context.comment.updatedAt
    else {
      throw TataraError(.invalidResponse, detail: "The comment changed after the preview. Reopen it before submitting.")
    }
    guard current.allows(mutation.operation) else { throw TataraError(
      .unavailable,
      detail: "This comment action is no longer permitted.",
    ) }
    if mutation.item.kind == .pullRequest {
      let pull: PullRequestDTO = try await get(repository, "pulls/\(mutation.item.id.number)")
      guard let expected = mutation.expectedHead, pull.head.sha == expected else { throw TataraError(.revisionChanged) }
    }
    try Task.checkCancellation()
    let comment = current.comment
    let category = comment.anchor == nil ? "issues" : "pulls"
    var endpoint = "\(category)/comments/\(comment.id)"
    var method = "POST"
    var payload = [String: String]()
    switch mutation.operation {
    case .reply,
         .edit:
      guard !mutation.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TataraError(.emptyReview) }
      payload["body"] = mutation.body
      if mutation.operation == .edit {
        method = "PATCH"
      } else if comment.anchor == nil {
        endpoint = "issues/\(mutation.item.id.number)/comments"
      } else {
        endpoint = "pulls/\(mutation.item.id.number)/comments/\(comment.replyToID ?? comment.id)/replies"
      }

    case .delete: method = "DELETE"

    case .react:
      guard let node = comment.nodeID else { throw TataraError(.invalidResponse, detail: "Missing comment node ID.") }
      let wasSelected = mutation.context.reactions.first { $0.content == mutation.reaction }?.viewerHasReacted ?? false
      let isSelected = current.reactions.first { $0.content == mutation.reaction }?.viewerHasReacted ?? false
      guard wasSelected == isSelected else { throw TataraError(
        .invalidResponse,
        detail: "The reaction changed after the preview. Reopen the comment.",
      ) }
      let operation = isSelected ? "removeReaction" : "addReaction"
      let query = "mutation($id: ID!, $content: ReactionContent!) { \(operation)(input: {subjectId: $id, content: $content}) { subject { id } } }"
      try await cache.invalidate(Self.metadataNamespace(repository))
      let response: [String: MutationAcknowledgement] = try await commentQuery(
        repository,
        query,
        variables: ["id": node, "content": mutation.reaction.rawValue],
      )
      guard response[operation]?.subject?.id == node else { throw TataraError(
        .invalidResponse,
        detail: "GitHub did not acknowledge the reaction target. Refresh before attempting another write.",
      ) }
      return

    case .resolve,
         .unresolve:
      guard let thread = current.thread, thread.id == mutation.context.thread?.id else { throw TataraError(
        .invalidResponse,
        detail: "The review thread changed after the preview.",
      ) }
      let operation = mutation.operation == .resolve ? "resolveReviewThread" : "unresolveReviewThread"
      let query = "mutation($id: ID!) { \(operation)(input: {threadId: $id}) { thread { id } } }"
      try await cache.invalidate(Self.metadataNamespace(repository))
      let response: [String: MutationAcknowledgement] = try await commentQuery(repository, query, variables: ["id": thread.id])
      guard response[operation]?.thread?.id == thread.id else { throw TataraError(
        .invalidResponse,
        detail: "GitHub did not acknowledge the review thread. Refresh before attempting another write.",
      ) }
      return
    }
    try await cache.invalidate(Self.metadataNamespace(repository))
    let data = try JSONEncoder().encode(payload)
    _ = try await runner.checked("gh", [
      "api",
      "--hostname",
      repository.host,
      "--method",
      method,
      "repos/\(repository.slug)/\(endpoint)",
      "--input",
      "-",
    ], input: String(
      decoding: data,
      as: UTF8.self,
    ))
  }

  // MARK: Private

  @concurrent
  private func commentThread(_ item: ForgeItem, root: String) async throws -> ReviewThread {
    let repository = item.id.repository
    let query = """
      query($owner: String!, $name: String!, $after: String) {
        repository(owner: $owner, name: $name) {
          pullRequest(number: \(item.id.number)) {
            reviewThreads(first: 100, after: $after) {
              nodes { id isResolved viewerCanResolve viewerCanUnresolve viewerCanReply comments(first: 1) { nodes { id } } }
              pageInfo { hasNextPage endCursor }
            }
          }
        }
      }
      """
    var cursor: String?
    var seen = Set<String>()
    for _ in 0 ..< 100 {
      try Task.checkCancellation()
      var variables = ["owner": repository.owner, "name": repository.name]
      variables["after"] = cursor
      let payload: ThreadPayload = try await commentQuery(repository, query, variables: variables)
      guard let page = payload.repository?.pullRequest?.reviewThreads else { throw TataraError(
        .invalidResponse,
        detail: "Missing review threads.",
      ) }
      if let thread = page.nodes.first(where: { $0.comments.nodes.first?.id == root }) {
        return .init(
          id: thread.id,
          isResolved: thread.isResolved,
          canResolve: thread.viewerCanResolve,
          canUnresolve: thread.viewerCanUnresolve,
          canReply: thread.viewerCanReply,
        )
      }
      guard page.pageInfo.hasNextPage else { throw TataraError(
        .invalidResponse,
        detail: "The selected comment no longer belongs to a review thread.",
      ) }
      guard let next = page.pageInfo.endCursor, seen.insert(next).inserted else { throw TataraError(
        .incompleteResponse,
        detail: "Invalid review thread pagination.",
      ) }
      cursor = next
    }
    throw TataraError(.incompleteResponse, detail: "Review thread lookup exceeds 10,000 threads.")
  }

  @concurrent
  private func commentQuery<Value: Decodable>(
    _ repository: RepositoryID,
    _ query: String,
    variables: [String: String],
  ) async throws -> Value {
    let input = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
    let output = try await runner.checked(
      "gh",
      ["api", "--hostname", repository.host, "graphql", "--input", "-"],
      input: String(decoding: input, as: UTF8.self),
    )
    let response = try decode(CommentGraphQL<Value>.self, output.output)
    guard response.errors?.isEmpty != false, let value = response.data else {
      throw TataraError(
        .invalidResponse,
        detail: response.errors?.map(\.message).joined(separator: "; ") ?? "Missing GitHub GraphQL response.",
      )
    }
    return value
  }

}

// MARK: - MutationAcknowledgement

private struct MutationAcknowledgement: Decodable {
  struct Node: Decodable { var id: String }

  var subject: Node?
  var thread: Node?
}
