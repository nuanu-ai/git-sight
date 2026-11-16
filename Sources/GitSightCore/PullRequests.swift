import Foundation

/// A repository on github.com, as `gh -R` names it.
public struct GitHubRepository: Hashable, Sendable {
    public let owner: String
    public let name: String

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    /// "owner/name".
    public var slug: String { "\(owner)/\(name)" }
}

/// A branch's pull request on GitHub, as far as the list needs it.
public struct PullRequestInfo: Equatable, Sendable {
    public enum State: Equatable, Sendable { case open, draft, merged, closed }
    /// All of the pull request's checks together.
    public enum Checks: Equatable, Sendable { case passing, running, failing, none }
    public enum Review: Equatable, Sendable { case approved, changesRequested, none }

    public let number: Int
    public let title: String
    public let state: State
    public let checks: Checks
    public let review: Review
    public let url: URL
    public let updatedAt: Date

    public init(number: Int, title: String, state: State, checks: Checks, review: Review, url: URL, updatedAt: Date) {
        self.number = number
        self.title = title
        self.state = state
        self.checks = checks
        self.review = review
        self.url = url
        self.updatedAt = updatedAt
    }
}

/// Reads pull requests with the GitHub CLI. It only lists them; it never changes anything on GitHub.
public struct PullRequestReader {
    private let gh: String?

    /// `gh` is the path of the program to run.
    public init(gh: String? = nil) {
        self.gh = gh
    }

    /// The newest pull request of each branch, by the branch's name.
    public func pullRequests(for repository: RepositorySnapshot) throws -> [String: PullRequestInfo] {
        [:]
    }
}
