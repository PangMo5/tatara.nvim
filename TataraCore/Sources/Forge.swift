// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import Serialization
import SerializationJSON

// MARK: - ForgeKind

public enum ForgeKind: String, JSONSerializable, JSONDeserializable, Codable, Sendable { case github, local }

// MARK: - RepositoryID

@JSONSerializable
public struct RepositoryID: Hashable, Codable, Sendable, CustomStringConvertible {

  // MARK: Lifecycle

  public init(_ slug: String, host: String = "github.com", forge: ForgeKind = .github) throws {
    let parts = slug.split(separator: "/", omittingEmptySubsequences: false)
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
    guard
      parts.count == 2,
      parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(allowed.contains) }),
      !host.isEmpty,
      host.unicodeScalars.allSatisfy(allowed.contains),
      !host.hasPrefix("-")
    else { throw TataraError(.invalidRepository, detail: "Expected OWNER/REPO and a hostname.") }

    self.forge = forge
    self.host = host.lowercased()
    owner = String(parts[0])
    name = String(parts[1])
  }

  // MARK: Public

  public var forge: ForgeKind
  public var host: String
  public var owner: String
  public var name: String

  public var slug: String {
    "\(owner)/\(name)"
  }

  public var description: String {
    "\(host)/\(slug)"
  }

}

// MARK: - PullRequestTarget

public struct PullRequestTarget: Sendable {

  // MARK: Lifecycle

  public init(url: String) throws {
    let components = URLComponents(string: url)
    let path = components?.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false) ?? []
    guard
      components?.scheme?.lowercased() == "https",
      let host = components?.host,
      components?.user == nil,
      components?.password == nil,
      components?.port == nil,
      path.count >= 5,
      path[0].isEmpty,
      path[3] == "pull",
      path[4].utf8.allSatisfy({ (48 ... 57).contains($0) }),
      let number = Int(path[4]),
      (1 ... 9_007_199_254_740_991).contains(number)
    else { throw TataraError(.configuration, detail: "Expected an HTTPS pull request URL: https://HOST/OWNER/REPO/pull/NUMBER.") }

    repository = try RepositoryID("\(path[1])/\(path[2])", host: host)
    self.number = number
  }

  // MARK: Public

  public let repository: RepositoryID
  public let number: Int

}

// MARK: - ItemKind

public enum ItemKind: String, JSONSerializable, JSONDeserializable, Codable, CaseIterable,
  Sendable { case pullRequest, issue, localComparison }

// MARK: - ItemState

public enum ItemState: String, JSONSerializable, JSONDeserializable, Codable, Sendable { case open, closed, merged }

// MARK: - ItemID

@JSONSerializable
@JSONDeserializable
public struct ItemID: Hashable, Codable, Sendable {
  public init(repository: RepositoryID, number: Int) {
    self.repository = repository
    self.number = number
  }

  public var repository: RepositoryID
  public var number: Int
}

// MARK: - ForgeItem

@JSONSerializable
@JSONDeserializable
public struct ForgeItem: Identifiable, Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    id: ItemID,
    kind: ItemKind,
    title: String,
    author: String,
    body: String = "",
    url: URL,
    state: ItemState = .open,
    labels: [String] = [],
    isDraft: Bool = false,
    github: GitHubItemSummary? = nil,
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.author = author
    self.body = body
    self.url = url
    self.state = state
    self.labels = labels
    self.isDraft = isDraft
    self.github = github
  }

  // MARK: Public

  public var id: ItemID
  public var kind: ItemKind
  public var title: String
  public var author: String
  public var body: String
  @SerializeBy(URLString()) public var url: URL
  public var state: ItemState
  public var labels: [String]
  public var isDraft: Bool
  public var github: GitHubItemSummary?

}

// MARK: - GitHubItemSummary

/// Nullable GitHub fields retain absence; review decisions are never inferred from review counts.
@JSONSerializable
@JSONDeserializable
public struct GitHubItemSummary: Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    createdAt: String? = nil,
    updatedAt: String? = nil,
    closedAt: String? = nil,
    mergedAt: String? = nil,
    assignees: [String] = [],
    milestone: String? = nil,
    requestedReviewers: [String] = [],
    requestedTeams: [String] = [],
    commentCount: Int? = nil,
    reviewDecision: ReviewDecision? = nil,
    checksState: ChecksState? = nil,
    headOID: String? = nil,
    headBranch: String? = nil,
    baseBranch: String? = nil,
    additions: Int? = nil,
    deletions: Int? = nil,
    changedFiles: Int? = nil,
    commits: Int? = nil,
  ) {
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.closedAt = closedAt
    self.mergedAt = mergedAt
    self.assignees = assignees
    self.milestone = milestone
    self.requestedReviewers = requestedReviewers
    self.requestedTeams = requestedTeams
    self.commentCount = commentCount
    self.reviewDecision = reviewDecision
    self.checksState = checksState
    self.headOID = headOID
    self.headBranch = headBranch
    self.baseBranch = baseBranch
    self.additions = additions
    self.deletions = deletions
    self.changedFiles = changedFiles
    self.commits = commits
  }

  // MARK: Public

  public enum ReviewDecision: String, JSONSerializable, JSONDeserializable, Codable, Sendable {
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case reviewRequired = "REVIEW_REQUIRED"
  }

  public enum ChecksState: String, JSONSerializable, JSONDeserializable, Codable, Sendable {
    case success = "SUCCESS"
    case failure = "FAILURE"
    case error = "ERROR"
    case pending = "PENDING"
    case expected = "EXPECTED"
  }

  public var createdAt: String?
  public var updatedAt: String?
  public var closedAt: String?
  public var mergedAt: String?
  public var assignees: [String]
  public var milestone: String?
  public var requestedReviewers: [String]
  public var requestedTeams: [String]
  public var commentCount: Int?
  public var reviewDecision: ReviewDecision?
  public var checksState: ChecksState?
  public var headOID: String?
  public var headBranch: String?
  public var baseBranch: String?
  public var additions: Int?
  public var deletions: Int?
  public var changedFiles: Int?
  public var commits: Int?

  public var reviewTitleKey: String {
    switch reviewDecision {
    case .approved: "Approved"
    case .changesRequested: "Changes requested"
    case .reviewRequired: "Review required"
    case nil: "Not reported"
    }
  }

  public var checksTitleKey: String {
    switch checksState {
    case .success: "Passed"
    case .failure: "Failed"
    case .error: "Error"
    case .pending: "Pending"
    case .expected: "Expected"
    case nil: "Not reported"
    }
  }

  public var estimatedByteCount: Int {
    (assignees + requestedReviewers + requestedTeams +
      [createdAt, updatedAt, closedAt, mergedAt, milestone, headOID, headBranch, baseBranch].compactMap(\.self))
      .reduce(512) { $0 + $1.utf8.count + 32 }
  }

}

// MARK: - ItemPage

@JSONSerializable
@JSONDeserializable
public struct ItemPage: Equatable, Codable, Sendable {
  public init(items: [ForgeItem], nextPage: Int? = nil) {
    self.items = items
    self.nextPage = nextPage
  }

  public var items: [ForgeItem]
  public var nextPage: Int?
}

// MARK: - ForgeCapabilities

public struct ForgeCapabilities: Equatable, Sendable {
  public init(reviews: Bool, inlineComments: Bool, issues: Bool) {
    self.reviews = reviews
    self.inlineComments = inlineComments
    self.issues = issues
  }

  public var reviews: Bool
  public var inlineComments: Bool
  public var issues: Bool
}

// MARK: - DiscussionComment

@JSONSerializable
@JSONDeserializable
public struct DiscussionComment: Identifiable, Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    id: Int,
    author: String,
    body: String,
    context: String? = nil,
    anchor: DiscussionAnchor? = nil,
    nodeID: String? = nil,
    url: URL? = nil,
    updatedAt: String? = nil,
    replyToID: Int? = nil,
  ) {
    self.id = id
    self.author = author
    self.body = body
    self.context = context
    self.anchor = anchor
    self.nodeID = nodeID
    self.url = url
    self.updatedAt = updatedAt
    self.replyToID = replyToID
  }

  // MARK: Public

  public var id: Int
  public var author: String
  public var body: String
  public var context: String?
  public var anchor: DiscussionAnchor?
  public var nodeID: String?
  @SerializeBy(OptionalURLString()) public var url: URL?
  public var updatedAt: String?
  public var replyToID: Int?

  public var key: String {
    (anchor == nil ? "issue:" : "review:") + String(id)
  }

}

// MARK: - DiscussionAnchor

/// GitHub's current diff coordinates are distinct from the original, potentially outdated line.
@JSONSerializable
@JSONDeserializable
public struct DiscussionAnchor: Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    path: String,
    line: Int?,
    side: InlineComment.Side?,
    startLine: Int? = nil,
    originalLine: Int? = nil,
    commitID: String? = nil,
    subjectType: String? = nil,
  ) {
    self.path = path
    self.line = line
    self.side = side
    self.startLine = startLine
    self.subjectType = subjectType
    self.originalLine = originalLine
    self.commitID = commitID
  }

  // MARK: Public

  public var path: String
  public var line: Int?
  public var side: InlineComment.Side?
  public var startLine: Int?
  public var originalLine: Int?
  public var commitID: String?
  public var subjectType: String?

}

// MARK: - ForgeMetadata

/// GitHub semantics remain typed; a future GitLab adapter adds its own case.
public enum ForgeMetadata: Equatable, Codable, Sendable {
  case github(GitHubMetadata)
  case localComparison(LocalComparisonMetadata)
}

// MARK: - LocalComparisonMetadata

@JSONSerializable
@JSONDeserializable
public struct LocalComparisonMetadata: Equatable, Codable, Sendable {
  public init(base: String, head: String, worktreeParent: String? = nil) {
    self.base = base
    self.head = head
    self.worktreeParent = worktreeParent
  }

  public let base: String
  public let head: String
  public let worktreeParent: String?
}

// MARK: - GitHubMetadata

@JSONSerializable
@JSONDeserializable
public struct GitHubMetadata: Equatable, Codable, Sendable {
  public init(
    baseBranch: String,
    headBranch: String,
    mergeableState: String,
    checks: [String] = [],
    reviews: [String] = [],
  ) {
    self.baseBranch = baseBranch
    self.headBranch = headBranch
    self.mergeableState = mergeableState
    self.checks = checks
    self.reviews = reviews
  }

  public var baseBranch: String
  public var headBranch: String
  public var mergeableState: String
  public var checks: [String]
  public var reviews: [String]
}

// MARK: - ItemDetail

public struct ItemDetail: Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    item: ForgeItem,
    revision: PullRequestRevision? = nil,
    files: [ChangedFile] = [],
    comments: [DiscussionComment] = [],
    metadata: ForgeMetadata? = nil,
  ) {
    self.item = item
    self.revision = revision
    self.files = files
    fileTree = FileTree(paths: files.map(\.path))
    fileIndices = Dictionary(files.enumerated().map { ($0.element.path, $0.offset) }, uniquingKeysWith: { first, _ in first })
    self.comments = comments

    commentIndices = Dictionary(
      comments.enumerated().map { ($0.element.key, $0.offset) },
      uniquingKeysWith: { first, _ in first },
    )

    fileCommentCounts = comments.reduce(into: [:]) { counts, comment in
      if let path = comment.anchor?.path {
        counts[path, default: 0] += 1
      }
    }

    self.metadata = metadata

    let itemBytes = [item.title, item.author, item.body, item.url.absoluteString].reduce(512) { $0 + $1.utf8.count }
      + item.labels.reduce(0) { $0 + $1.utf8.count + 32 }

    let fileBytes = files.reduce(0) { $0 + $1.path.utf8.count * 3 + ($1.previousPath?.utf8.count ?? 0)
      + ($1.patch?.utf8.count ?? 0) + 512
    }

    let commentBytes = comments.reduce(0) { $0 + $1.body.utf8.count + $1.author.utf8.count
      + ($1.context?.utf8.count ?? 0) + 128
    }

    let metadataBytes: Int =
      switch metadata {
      case .github(let value):
        (value.checks + value.reviews + [value.baseBranch, value.headBranch, value.mergeableState])
          .reduce(0) { $0 + $1.utf8.count + 32 }

      default:
        0
      }

    let commentIndexBytes = fileCommentCounts.keys.reduce(0) { $0 + $1.utf8.count + 64 }
    estimatedByteCount = itemBytes + fileBytes + commentBytes + commentIndexBytes + metadataBytes
      + (item.github?.estimatedByteCount ?? 0)
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      item: values.decode(ForgeItem.self, forKey: .item),
      revision: values.decodeIfPresent(PullRequestRevision.self, forKey: .revision),
      files: values.decode([ChangedFile].self, forKey: .files),
      comments: values.decode([DiscussionComment].self, forKey: .comments),
      metadata: values.decodeIfPresent(ForgeMetadata.self, forKey: .metadata),
    )
  }

  // MARK: Public

  public let item: ForgeItem
  public let revision: PullRequestRevision?
  public let files: [ChangedFile]
  public let fileTree: FileTree
  public let comments: [DiscussionComment]
  public let metadata: ForgeMetadata?
  public let estimatedByteCount: Int

  public func file(at path: String) -> ChangedFile? {
    fileIndices[path].map { files[$0] }
  }

  public func comment(for key: String) -> DiscussionComment? {
    commentIndices[key].map { comments[$0] }
  }

  /// Published file comments, including replies and outdated anchors; excludes PR-level discussion.
  public func commentCount(at path: String) -> Int {
    fileCommentCounts[path, default: 0]
  }

  // MARK: Private

  private enum CodingKeys: String, CodingKey { case item, revision, files, comments, metadata }

  private let fileIndices: [String: Int]
  private let commentIndices: [String: Int]
  private let fileCommentCounts: [String: Int]

}

// MARK: - PullRequestRevision

@JSONSerializable
@JSONDeserializable
public struct PullRequestRevision: Hashable, Codable, Sendable {
  public init(mergeBase: String, head: String) {
    self.mergeBase = mergeBase
    self.head = head
  }

  public var mergeBase: String
  public var head: String
}

// MARK: - ChangedFile

public struct ChangedFile: Identifiable, Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    path: String,
    previousPath: String? = nil,
    status: String = "modified",
    additions: Int = 0,
    deletions: Int = 0,
    patch: String? = nil,
    isNonSource: Bool? = nil,
  ) {
    self.path = path
    self.previousPath = previousPath
    self.status = status
    self.additions = additions
    self.deletions = deletions
    self.patch = patch
    self.isNonSource = isNonSource
    anchors = ReviewAnchorIndex(patch: patch)
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      path: values.decode(String.self, forKey: .path),
      previousPath: values.decodeIfPresent(String.self, forKey: .previousPath),
      status: values.decode(String.self, forKey: .status),
      additions: values.decode(Int.self, forKey: .additions),
      deletions: values.decode(Int.self, forKey: .deletions),
      patch: values.decodeIfPresent(String.self, forKey: .patch),
      isNonSource: values.decodeIfPresent(Bool.self, forKey: .isNonSource),
    )
  }

  // MARK: Public

  public var path: String
  public var previousPath: String?
  public var status: String
  public var additions: Int
  public var deletions: Int
  public let patch: String?
  public let isNonSource: Bool?
  public let anchors: ReviewAnchorIndex

  public var id: String {
    path
  }

  // MARK: Private

  private enum CodingKeys: String, CodingKey { case path, previousPath, status, additions, deletions, patch, isNonSource }

}

// MARK: - ReviewEvent

public enum ReviewEvent: String, JSONSerializable, JSONDeserializable, CaseIterable, Codable, Sendable {
  case comment = "COMMENT"
  case approve = "APPROVE"
  case requestChanges = "REQUEST_CHANGES"
}

// MARK: - ReviewSubmission

public struct ReviewSubmission: Equatable, Sendable {

  // MARK: Lifecycle

  public init(
    item: ForgeItem,
    expectedHead: String?,
    event: ReviewEvent,
    body: String,
    comments: [InlineComment] = [],
    expectedMergeBase: String? = nil,
    singleComment: Bool = false,
    fileComment: ReviewFileComment? = nil,
  ) {
    self.item = item
    self.expectedHead = expectedHead
    self.event = event
    self.body = body
    self.comments = comments
    self.expectedMergeBase = expectedMergeBase
    self.singleComment = singleComment
    self.fileComment = fileComment
  }

  // MARK: Public

  public var item: ForgeItem
  public var expectedHead: String?
  public var event: ReviewEvent
  public var body: String
  public var comments: [InlineComment]
  public var expectedMergeBase: String?

  /// Publish one inline comment without creating or submitting a pending review.
  public var singleComment: Bool
  public var fileComment: ReviewFileComment?

}

// MARK: - TataraError

public struct TataraError: Error, Equatable, Sendable, CustomStringConvertible {

  // MARK: Lifecycle

  public init(_ code: Code, detail: String = "") {
    self.code = code
    self.detail = detail
  }

  // MARK: Public

  public enum Code: String, Sendable {
    case invalidRepository
    case noCurrentPullRequest
    case configuration
    case authentication
    case commandFailed
    case timedOut
    case incompleteResponse
    case revisionChanged
    case unavailable
    case invalidResponse
    case emptyReview
    case invalidLine
  }

  public var code: Code
  public var detail: String

  public var messageKey: String {
    switch code {
    case .authentication: "Sign in with gh auth login, then refresh."
    case .revisionChanged: "This pull request changed. Refresh before submitting your review."
    case .emptyReview: "Write a comment before continuing."
    case .invalidLine: "Choose a source line included in this file's patch."
    case .timedOut: "The request timed out. Try again."
    case .incompleteResponse: "The response is incomplete. Open the original on GitHub."
    case .configuration: "Check your configuration."
    case .invalidRepository: "Use a repository in OWNER/REPO format."
    case .noCurrentPullRequest: "No pull request for this branch."
    case .unavailable: "This action is unavailable for this item."
    case .commandFailed,
         .invalidResponse: "Could not load the data. Check the details and try again."
    }
  }

  public var description: String {
    "\(code.rawValue): \(detail)"
  }

  public static func wrapping(_ error: any Error) -> Self {
    error as? Self ?? Self(.commandFailed, detail: String(describing: error))
  }

}

// MARK: - CommentOperation

public enum CommentOperation: String, Equatable, CaseIterable, Codable, Sendable {
  case reply
  case edit
  case delete
  case react
  case resolve
  case unresolve

  public var titleKey: String {
    switch self {
    case .reply: "Reply"
    case .edit: "Edit comment"
    case .delete: "Delete comment"
    case .react: "React to comment"
    case .resolve: "Resolve thread"
    case .unresolve: "Reopen thread"
    }
  }
}

// MARK: - ReactionContent

public enum ReactionContent: String, JSONSerializable, JSONDeserializable, CaseIterable, Codable, Sendable {
  case thumbsUp = "THUMBS_UP"
  case thumbsDown = "THUMBS_DOWN"
  case laugh = "LAUGH"
  case hooray = "HOORAY"
  case confused = "CONFUSED"
  case heart = "HEART"
  case rocket = "ROCKET"
  case eyes = "EYES"

  // MARK: Public

  public var symbol: String {
    switch self {
    case .thumbsUp: "+1"
    case .thumbsDown: "-1"
    case .laugh: "Laugh"
    case .hooray: "Hooray"
    case .confused: "Confused"
    case .heart: "Heart"
    case .rocket: "Rocket"
    case .eyes: "Eyes"
    }
  }
}

// MARK: - CommentReaction

@JSONSerializable
public struct CommentReaction: Equatable, Codable, Sendable {
  public init(content: ReactionContent, count: Int, viewerHasReacted: Bool) {
    self.content = content
    self.count = count
    self.viewerHasReacted = viewerHasReacted
  }

  public var content: ReactionContent
  public var count: Int
  public var viewerHasReacted: Bool
}

// MARK: - ReviewThread

@JSONSerializable
public struct ReviewThread: Equatable, Codable, Sendable {
  public init(id: String, isResolved: Bool, canResolve: Bool, canUnresolve: Bool, canReply: Bool) {
    self.id = id
    self.isResolved = isResolved
    self.canResolve = canResolve
    self.canUnresolve = canUnresolve
    self.canReply = canReply
  }

  public var id: String
  public var isResolved: Bool
  public var canResolve: Bool
  public var canUnresolve: Bool
  public var canReply: Bool
}

// MARK: - CommentContext

@JSONSerializable
public struct CommentContext: Equatable, Codable, Sendable {

  // MARK: Lifecycle

  public init(
    comment: DiscussionComment,
    canReply: Bool,
    canEdit: Bool,
    canDelete: Bool,
    canReact: Bool,
    thread: ReviewThread? = nil,
    reactions: [CommentReaction] = [],
    viewer: String = "",
  ) {
    self.viewer = viewer
    self.comment = comment
    self.canReply = canReply
    self.canEdit = canEdit
    self.canDelete = canDelete
    self.canReact = canReact
    self.thread = thread
    self.reactions = reactions
  }

  // MARK: Public

  public var viewer: String
  public var comment: DiscussionComment
  public var canReply: Bool
  public var canEdit: Bool
  public var canDelete: Bool
  public var canReact: Bool
  public var thread: ReviewThread?
  public var reactions: [CommentReaction]

  public func allows(_ operation: CommentOperation) -> Bool {
    switch operation {
    case .reply: canReply
    case .edit: canEdit
    case .delete: canDelete
    case .react: canReact
    case .resolve: thread?.canResolve == true && thread?.isResolved == false
    case .unresolve: thread?.canUnresolve == true && thread?.isResolved == true
    }
  }

}

// MARK: - CommentMutation

public struct CommentMutation: Equatable, Sendable {

  // MARK: Lifecycle

  public init(
    item: ForgeItem,
    expectedHead: String?,
    context: CommentContext,
    operation: CommentOperation,
    body: String = "",
    reaction: ReactionContent = .thumbsUp,
  ) {
    self.item = item
    self.expectedHead = expectedHead
    self.context = context
    self.operation = operation
    self.body = body
    self.reaction = reaction
  }

  // MARK: Public

  public var item: ForgeItem
  public var expectedHead: String?
  public var context: CommentContext
  public var operation: CommentOperation
  public var body: String
  public var reaction: ReactionContent

}

// MARK: - RepositoryID + JSONDeserializable

extension RepositoryID: JSONDeserializable {

  // MARK: Public

  public static func deserialize(
    from decoder: consuming some JSONDeserializerProtocol & ~Copyable &
      ~Escapable
  ) throws(DeserializationError) -> Self {
    let value = try decoder.deserialize(Components.self)
    do {
      return try Self(value.owner + "/" + value.name, host: value.host, forge: value.forge)
    } catch {
      throw .dataCorrupted(message: "Invalid repository identity")
    }
  }

  // MARK: Internal

  @JSONDeserializable
  struct Components {
    let forge: ForgeKind
    let host: String
    let owner: String
    let name: String
  }

}

// MARK: - ForgeMetadata + JSONSerializable, JSONDeserializable

extension ForgeMetadata: JSONSerializable, JSONDeserializable {

  // MARK: Public

  public static func deserialize(
    from decoder: consuming some JSONDeserializerProtocol & ~Copyable &
      ~Escapable
  ) throws(DeserializationError) -> Self {
    var fields = try decoder.beginStruct()
    let value: Self
    switch try fields.nextKey() {
    case "github": value = .github(try fields.nextValue().deserialize(GitHubValue.self)._0)
    case "localComparison": value = .localComparison(try fields.nextValue().deserialize(LocalValue.self)._0)
    default: throw .dataCorrupted(message: "Unknown forge metadata")
    }

    guard try fields.nextKey() == nil else { throw .dataCorrupted(message: "Ambiguous forge metadata") }
    try fields.finish()
    return value
  }

  public func serialize(
    to serializer: consuming some JSONSerializerProtocol & ~Copyable &
      ~Escapable
  ) throws(SerializationError) {
    var fields = try serializer.beginDictionary(pairCount: 1)
    switch self {
    case .github(let value):
      try fields.serialize(key: "github", value: GitHubValue(_0: value))
    case .localComparison(let value):
      try fields.serialize(key: "localComparison", value: LocalValue(_0: value))
    }

    try fields.finish()
  }

  // MARK: Internal

  /// The existing enum representation uses one case key and an unlabeled payload.
  @JSONSerializable
  @JSONDeserializable
  struct GitHubValue { let _0: GitHubMetadata }

  @JSONSerializable
  @JSONDeserializable
  struct LocalValue { let _0: LocalComparisonMetadata }

}

// MARK: - ItemDetail + JSONSerializable, JSONDeserializable

extension ItemDetail: JSONSerializable, JSONDeserializable {

  // MARK: Public

  public static func deserialize(
    from decoder: consuming some JSONDeserializerProtocol & ~Copyable &
      ~Escapable
  ) throws(DeserializationError) -> Self {
    let value = try decoder.deserialize(Record.self)
    return Self(
      item: value.item,
      revision: value.revision,
      files: value.files,
      comments: value.comments,
      metadata: value.metadata,
    )
  }

  public func serialize(
    to serializer: consuming some JSONSerializerProtocol & ~Copyable &
      ~Escapable
  ) throws(SerializationError) {
    try serializer.serialize(Record(item: item, revision: revision, files: files, comments: comments, metadata: metadata))
  }

  // MARK: Internal

  /// Construct derived tree and lookup tables once. They never belong in a cache or RPC payload.
  @JSONSerializable
  @JSONDeserializable
  struct Record {
    let item: ForgeItem
    let revision: PullRequestRevision?
    let files: [ChangedFile]
    let comments: [DiscussionComment]
    let metadata: ForgeMetadata?
  }

}

// MARK: - ChangedFile + JSONSerializable, JSONDeserializable

extension ChangedFile: JSONSerializable, JSONDeserializable {

  // MARK: Public

  public static func deserialize(
    from decoder: consuming some JSONDeserializerProtocol & ~Copyable &
      ~Escapable
  ) throws(DeserializationError) -> Self {
    let record = try decoder.deserialize(Record.self)
    return Self(
      path: record.path,
      previousPath: record.previousPath,
      status: record.status,
      additions: record.additions,
      deletions: record.deletions,
      patch: record.patch,
      isNonSource: record.isNonSource,
    )
  }

  public func serialize(
    to serializer: consuming some JSONSerializerProtocol & ~Copyable &
      ~Escapable
  ) throws(SerializationError) {
    try serializer.serialize(Record(
      path: path,
      previousPath: previousPath,
      status: status,
      additions: additions,
      deletions: deletions,
      patch: patch,
      isNonSource: isNonSource,
    ))
  }

  // MARK: Internal

  @JSONSerializable
  @JSONDeserializable
  struct Record {
    let path: String
    let previousPath: String?
    let status: String
    let additions: Int
    let deletions: Int
    let patch: String?
    let isNonSource: Bool?
  }

}
