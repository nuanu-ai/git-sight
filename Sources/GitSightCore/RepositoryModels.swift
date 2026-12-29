import Foundation

public enum Severity: Int, Comparable {
    /// Nothing exists only on this machine.
    case clean
    /// Work in progress, or a repository with no remote at all.
    case attention
    /// Unsaved work untouched long enough to count as abandoned.
    case warning
    /// Abandoned for over a month.
    case critical

    public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct WorktreeSnapshot: Equatable {
    public let path: URL
    public let name: String
    public let branch: String?
    public let isMain: Bool
    public let dirtyFileCount: Int
    /// Latest modification among uncommitted files.
    public let dirtyModifiedAt: Date?
    public let lastActivity: Date?
    public let behind: Int
    /// Commits on a detached HEAD that no branch or remote contains.
    public let unpushedCommits: Int
    /// The full hash of the commit HEAD is at; nil on a branch with no commits yet.
    public let head: String?

    public init(
        path: URL,
        name: String,
        branch: String?,
        isMain: Bool,
        dirtyFileCount: Int,
        dirtyModifiedAt: Date? = nil,
        lastActivity: Date?,
        behind: Int = 0,
        unpushedCommits: Int = 0,
        head: String? = nil
    ) {
        self.path = path
        self.name = name
        self.branch = branch
        self.isMain = isMain
        self.dirtyFileCount = dirtyFileCount
        self.dirtyModifiedAt = dirtyModifiedAt
        self.lastActivity = lastActivity
        self.behind = behind
        self.unpushedCommits = unpushedCommits
        self.head = head
    }
}

public struct BranchSnapshot: Equatable {
    public let name: String
    public let upstream: String?
    public let ahead: Int
    public let behind: Int
    public let lastCommitDate: Date?
    public let hasWorktree: Bool
    /// Commits on this branch that no remote-tracking ref contains.
    public let unpushedCommits: Int
    /// The upstream was deleted on the server, usually after its pull request was merged.
    public let upstreamGone: Bool
    /// The branch work is merged into, the server's default branch or the local main without a server; or the
    /// local branch of another of the repository's own lines, the release line or the server's default.
    public let isBase: Bool
    /// Commits the base does not have, counted for branches whose commits are all on a remote; zero for the
    /// rest. A branch squash-merged into the base counts as merged: zero.
    public let unmergedCommits: Int
    /// No history in common with the base, like a gh-pages branch: neither merged nor unfinished.
    public let isUnrelated: Bool
    /// The full hash of the commit the branch is at.
    public let tip: String?
    /// How a branch with nothing left to merge is known to be done; nil while it has unmerged commits, for the
    /// base, and for a branch with commits only on this Mac, which is never checked.
    public let merged: Merged?

    public enum Merged: Equatable {
        /// Every commit of it is in the base.
        case inBase
        /// Every commit of it is in the named long-lived line, which the base has not taken in yet: the server's
        /// default branch, or the release line when the default is another branch.
        case inLine(String)
        /// Its commits are not in the base, but the base's history has the same changes to its files: a squash
        /// merge, as far as git-sight can tell. The same change made on the base alone, and reverted since, reads the same.
        case sameChanges
    }

    public init(
        name: String,
        upstream: String?,
        ahead: Int,
        behind: Int,
        lastCommitDate: Date?,
        hasWorktree: Bool,
        unpushedCommits: Int = 0,
        upstreamGone: Bool = false,
        isBase: Bool = false,
        unmergedCommits: Int = 0,
        isUnrelated: Bool = false,
        tip: String? = nil,
        merged: Merged? = nil
    ) {
        self.name = name
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.lastCommitDate = lastCommitDate
        self.hasWorktree = hasWorktree
        self.unpushedCommits = unpushedCommits
        self.upstreamGone = upstreamGone
        self.isBase = isBase
        self.unmergedCommits = unmergedCommits
        self.isUnrelated = isUnrelated
        self.tip = tip
        self.merged = merged
    }
}

public struct StashSnapshot: Equatable {
    public let name: String
    /// Unlike `name`, stays with this stash when another one is pushed.
    public let hash: String
    public let message: String
    public let date: Date
    /// The full hash of the commit the stash was made on.
    public let base: String?
    /// The files it holds, untracked ones included, as `RepositoryInspector.stashFiles` lists them.
    public let fileCount: Int

    public init(name: String, hash: String, message: String, date: Date, base: String? = nil, fileCount: Int = 0) {
        self.name = name
        self.hash = hash
        self.message = message
        self.date = date
        self.base = base
        self.fileCount = fileCount
    }

    /// The branch the stash was made on, as its message names it; nil when it was made on no branch.
    public var branch: String? { parsedMessage?.branch }

    /// The words the stash was saved with, without the branch git writes before them; nil for a plain
    /// `git stash`, whose message only repeats the commit it was made on.
    public var text: String? { message.after("WIP on ") != nil ? nil : parsedMessage?.text ?? message }

    /// git writes "On <branch>: <message>", or "WIP on <branch>: <hash> <subject>" without one.
    /// A branch name never holds ": ".
    private var parsedMessage: (branch: String?, text: String)? {
        // Literally, or an accent after the space would hide the colon.
        guard let rest = message.after("WIP on ") ?? message.after("On "), let colon = rest.range(of: ": ", options: .literal) else { return nil }
        let branch = String(rest[..<colon.lowerBound])
        return (branch == "(no branch)" ? nil : branch, String(rest[colon.upperBound...]))
    }
}

public struct CommitSnapshot: Equatable {
    public let fullHash: String
    public let shortHash: String
    public let subject: String
    public let author: String
    public let date: Date
    public let parents: [String]
    public internal(set) var refs: [CommitRef]
    /// The commit is outside the requested range and only marks where it starts, e.g. the fork point.
    public let isBoundary: Bool
    /// On no remote-tracking branch; set only in the history of a whole repository that has a remote.
    public internal(set) var isUnpushed = false

    public init(
        fullHash: String,
        shortHash: String,
        subject: String,
        author: String,
        date: Date,
        parents: [String],
        refs: [CommitRef],
        isBoundary: Bool = false
    ) {
        self.fullHash = fullHash
        self.shortHash = shortHash
        self.subject = subject
        self.author = author
        self.date = date
        self.parents = parents
        self.refs = refs
        self.isBoundary = isBoundary
    }
}

/// A branch or tag that points at a commit.
public struct CommitRef: Hashable {
    public enum Kind: Hashable {
        case branch
        case remoteBranch
        case tag
        /// A detached HEAD.
        case head
        /// A linked worktree on no branch, named by its folder.
        case worktree
    }

    public let kind: Kind
    /// Short name, e.g. "main", "origin/main", "v1.0".
    public let name: String
    /// The branch HEAD is on.
    public let isHead: Bool

    public init(kind: Kind, name: String, isHead: Bool = false) {
        self.kind = kind
        self.name = name
        self.isHead = isHead
    }
}

/// One line of a unified diff, numbered on the side or sides it exists on.
public struct DiffLine: Equatable {
    public enum Kind: Equatable {
        /// "@@ -1,3 +1,4 @@", where a run of changes starts.
        case hunk
        case context
        case added
        case removed
    }

    public let kind: Kind
    public let oldLine: Int?
    public let newLine: Int?
    public let text: String

    public init(kind: Kind, oldLine: Int?, newLine: Int?, text: String) {
        self.kind = kind
        self.oldLine = oldLine
        self.newLine = newLine
        self.text = text
    }
}

public struct FileDiff: Equatable {
    public let lines: [DiffLine]
    public let isBinary: Bool
    /// The file has more lines than these, or a line longer than was read.
    public let isTruncated: Bool
    /// The picture before and after, when the file is one git-sight can say something about.
    public internal(set) var images: ImageDiff?

    public init(lines: [DiffLine], isBinary: Bool = false, isTruncated: Bool = false) {
        self.lines = lines
        self.isBinary = isBinary
        self.isTruncated = isTruncated
    }
}

public struct CommitFileSnapshot: Equatable {
    public let status: String
    public let path: String

    public init(status: String, path: String) {
        self.status = status
        self.path = path
    }

    /// By the path's bytes: a commit made on Linux may hold two files whose names look the same.
    public static func == (one: Self, other: Self) -> Bool {
        one.status == other.status && GitName(one.path) == GitName(other.path)
    }
}

extension [BranchSnapshot] {
    /// The branch git knows by `name`, and by no other that looks like it.
    func named(_ name: String) -> BranchSnapshot? {
        first { GitName($0.name) == GitName(name) }
    }
}

public struct RepositorySnapshot: Equatable {
    public let path: URL
    public let name: String
    public let currentBranch: String?
    public let ahead: Int
    public let behind: Int
    public let dirtyFileCount: Int
    public let worktrees: [WorktreeSnapshot]
    public let branches: [BranchSnapshot]
    public let stashes: [StashSnapshot]
    public let remoteWebURL: URL?
    public let lastActivity: Date?
    public let hasRemote: Bool
    /// The branch work is merged into, e.g. "main"; nil when the repository has none to tell.
    public let baseBranch: String?
    /// The base's full ref, e.g. "refs/remotes/origin/staging", or "refs/heads/main" without a server.
    public let baseRef: String?
    /// Date of the oldest work that exists only on this machine.
    public internal(set) var oldestUnsavedWork: Date?
    public internal(set) var severity: Severity
    /// Branches the owner keeps on purpose, as `keeping` found them: their unmerged or merged work counts for nothing.
    public var keptBranches: Set<String> { Set(kept.map(\.text)) }
    var kept: Set<GitName> = []

    public init(
        dirtyFileCount: Int,
        path: URL = URL(fileURLWithPath: ""),
        name: String = "",
        currentBranch: String? = nil,
        ahead: Int = 0,
        behind: Int = 0,
        worktrees: [WorktreeSnapshot] = [],
        branches: [BranchSnapshot] = [],
        stashes: [StashSnapshot] = [],
        remoteWebURL: URL? = nil,
        lastActivity: Date? = nil,
        hasRemote: Bool = true,
        baseBranch: String? = nil,
        baseRef: String? = nil,
        oldestUnsavedWork: Date? = nil,
        severity: Severity = .clean
    ) {
        self.path = path
        self.name = name
        self.currentBranch = currentBranch
        self.ahead = ahead
        self.behind = behind
        self.dirtyFileCount = dirtyFileCount
        self.worktrees = worktrees
        self.branches = branches
        self.stashes = stashes
        self.remoteWebURL = remoteWebURL
        self.lastActivity = lastActivity
        self.hasRemote = hasRemote
        self.baseBranch = baseBranch
        self.baseRef = baseRef
        self.oldestUnsavedWork = oldestUnsavedWork
        self.severity = severity
    }

    /// A commit's page on GitHub, built from the remote's owner and repository and nothing else in its URL; nil
    /// when the remote names no such two there.
    public func gitHubURL(ofCommit hash: String) -> URL? {
        guard let remoteWebURL, remoteWebURL.host?.lowercased() == "github.com" else { return nil }
        var names = remoteWebURL.path.split(separator: "/").map(String.init)
        guard names.count == 2 else { return nil }
        // The suffix is still there when a slash follows it.
        if names[1].hasSuffix(".git") { names[1].removeLast(4) }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._".utf8)
        guard names.allSatisfy({ !["", ".", ".."].contains($0) && $0.utf8.allSatisfy(allowed.contains) }) else { return nil }
        return URL(string: "https://github.com/\(names[0])/\(names[1])/commit/\(hash)")
    }
}
