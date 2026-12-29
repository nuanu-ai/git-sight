import Foundation

/// How bad one piece of work is, as the list says it.
public enum Verdict: Int, Comparable {
    /// Merged and left behind: nothing is lost.
    case clutter
    case inProgress
    case abandoned
    case forgotten

    public static func < (lhs: Verdict, rhs: Verdict) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One piece of work in a place: files, commits, a stash, or a branch left behind.
public struct WorkPiece: Equatable {
    public enum Kind: Equatable { case uncommitted, unpushed, detached, stash, unmerged, leftover }

    public let kind: Kind
    /// Files for uncommitted work and a stash; commits for unpushed, detached and unmerged; 1 for a leftover.
    public let amount: Int
    /// When the work last changed.
    public let date: Date
    /// The stash, for .stash.
    public let stash: StashSnapshot?
    /// For .unpushed: the branch's upstream was deleted on the server (likely squash-merged).
    public let upstreamGone: Bool

    init(kind: Kind, amount: Int, date: Date, stash: StashSnapshot? = nil, upstreamGone: Bool = false) {
        self.kind = kind
        self.amount = amount
        self.date = date
        self.stash = stash
        self.upstreamGone = upstreamGone
    }

    public func verdict(now: Date = Date()) -> Verdict {
        let work: UnsavedWork
        switch kind {
        case .leftover: return .clutter
        case .uncommitted: work = .uncommitted
        case .detached: work = .commits(upstreamGone: false)
        case .unpushed: work = .commits(upstreamGone: upstreamGone)
        case .stash: work = .stash
        case .unmerged: work = .unmerged
        }
        switch Severity(of: work, lastChanged: date, now: now) {
        case .clean, .attention: return .inProgress
        case .warning: return .abandoned
        case .critical: return .forgotten
        }
    }

    /// How much this piece weighs: its size, growing slowly with age, by how much is at risk.
    /// Work that exists only here counts whole; work on the server a third; a merged leftover a fifth.
    public func weight(now: Date = Date()) -> Double {
        let days = max(0, now.timeIntervalSince(date)) / 86_400
        let risk = kind == .unmerged ? 0.3 : kind == .leftover ? 0.2 : 1
        return Double(amount) * (1 + log2(1 + days / 3)) * risk
    }
}

/// Where work sits: a worktree with the branch checked out in it, a branch not checked out, or what is left of a deleted branch.
public struct WorkPlace: Equatable {
    /// The worktree, for a place in the "Worktrees" section.
    public let worktree: WorktreeSnapshot?
    /// The local branch: the one checked out in the worktree, or a branch not checked out anywhere.
    public let branch: BranchSnapshot?
    /// The branch's name, or for a stash whose branch no longer exists, that deleted branch's name.
    /// Nil for a worktree on a detached HEAD and for stashes made on no branch.
    public let branchName: String?
    /// In this order: uncommitted, detached, unpushed, unmerged, stashes newest first, leftover.
    public let pieces: [WorkPiece]
    /// The owner keeps this place's branch on purpose, whether or not the mark sets any of its work aside.
    public let isKept: Bool
    /// The branch's unmerged or merged work while the owner keeps the branch on purpose. It is not among `pieces`,
    /// so it weighs nothing and has no verdict.
    public let kept: WorkPiece?

    public func weight(now: Date = Date()) -> Double {
        pieces.reduce(0) { $0 + $1.weight(now: now) }
    }

    public func lead(now: Date = Date()) -> WorkPiece? {
        Self.lead(of: pieces, now: now)
    }

    /// The worst piece; of equally bad ones, the oldest.
    static func lead(of pieces: [WorkPiece], now: Date) -> WorkPiece? {
        pieces.max { lhs, rhs in
            let (left, right) = (lhs.verdict(now: now), rhs.verdict(now: now))
            return left != right ? left < right : lhs.date > rhs.date
        }
    }
}

extension RepositorySnapshot {
    /// Every worktree first (the main worktree first, then linked ones in snapshot order), each with its branch's work;
    /// then branches not checked out anywhere that hold any piece or are kept, by name; then one place per deleted branch whose
    /// stashes remain (and one for stashes made on no branch), by name.
    public var places: [WorkPlace] {
        let now = Date()
        // Without a server or a base there is nothing to merge into; inspect gives the repository one notice instead.
        let merge = hasRemote && baseBranch != nil ? RepositoryScore.mergeWork(branches: branches, worktrees: worktrees) : []
        func pieces(worktree: WorktreeSnapshot?, branch: BranchSnapshot?, stashes: [StashSnapshot]) -> [WorkPiece] {
            var pieces: [WorkPiece] = []
            if let worktree, worktree.dirtyFileCount > 0 {
                pieces.append(WorkPiece(kind: .uncommitted, amount: worktree.dirtyFileCount, date: worktree.dirtyModifiedAt ?? worktree.lastActivity ?? now))
            }
            if let worktree, worktree.unpushedCommits > 0 {
                pieces.append(WorkPiece(kind: .detached, amount: worktree.unpushedCommits, date: worktree.lastActivity ?? now))
            }
            if let branch, hasRemote, branch.unpushedCommits > 0 {
                pieces.append(WorkPiece(kind: .unpushed, amount: branch.unpushedCommits, date: branch.lastCommitDate ?? now, upstreamGone: branch.upstreamGone))
            }
            let kind = branch.flatMap { branch in merge.first { GitName($0.branch.name) == GitName(branch.name) }?.kind }
            if let branch, kind == .unmerged {
                pieces.append(WorkPiece(kind: .unmerged, amount: branch.unmergedCommits, date: branch.lastCommitDate ?? now))
            }
            pieces += stashes.map { WorkPiece(kind: .stash, amount: $0.fileCount, date: $0.date, stash: $0) }
            // A merged branch within the usual cleanup lag is no work yet, as in leftoverBranches.
            if let branch, kind == .leftover, Severity(of: .leftover, lastChanged: branch.lastCommitDate ?? now, now: now) > .clean {
                pieces.append(WorkPiece(kind: .leftover, amount: 1, date: branch.lastCommitDate ?? now))
            }
            return pieces
        }

        func place(worktree: WorktreeSnapshot?, branch: BranchSnapshot?, named name: String?, counting counted: BranchSnapshot?, stashes: [StashSnapshot]) -> WorkPlace {
            let all = pieces(worktree: worktree, branch: counted, stashes: stashes)
            let isKept = branch.map { self.kept.contains(GitName($0.name)) } ?? false
            let kept = isKept ? all.first { $0.kind == .unmerged || $0.kind == .leftover } : nil
            return WorkPlace(worktree: worktree, branch: branch, branchName: name, pieces: all.filter { $0 != kept }, isKept: isKept, kept: kept)
        }

        // `git stash list` lists the newest first.
        let stashesByBranch = Dictionary(grouping: stashes) { $0.branch.map { GitName($0) } }
        var placed: Set<GitName> = []
        var places: [WorkPlace] = []
        for worktree in worktrees.filter(\.isMain) + worktrees.filter({ !$0.isMain }) {
            let name = worktree.branch.map { GitName($0) }
            let branch = worktree.branch.flatMap { branches.named($0) }
            // Two worktrees hold one branch only when forced to; its commits and stashes are counted under the first.
            let first = name.map { placed.insert($0).inserted } ?? false
            places.append(place(worktree: worktree, branch: branch, named: worktree.branch, counting: first ? branch : nil, stashes: first ? stashesByBranch[name] ?? [] : []))
        }
        for branch in branches.sorted(by: { $0.name < $1.name }) where placed.insert(GitName(branch.name)).inserted {
            let place = place(worktree: nil, branch: branch, named: branch.name, counting: branch, stashes: stashesByBranch[GitName(branch.name)] ?? [])
            // A kept branch stays listed, so the owner can find it and stop keeping it.
            if !place.pieces.isEmpty || place.isKept {
                places.append(place)
            }
        }
        let deleted = stashesByBranch.keys.compactMap { $0 }.filter { !placed.contains($0) }.sorted { $0.text < $1.text }
        for name in deleted {
            places.append(place(worktree: nil, branch: nil, named: name.text, counting: nil, stashes: stashesByBranch[name] ?? []))
        }
        if let stashes = stashesByBranch[nil] {
            places.append(place(worktree: nil, branch: nil, named: nil, counting: nil, stashes: stashes))
        }
        return places
    }

    public func weight(now: Date = Date()) -> Double {
        places.reduce(0) { $0 + $1.weight(now: now) }
    }

    public func lead(now: Date = Date()) -> WorkPiece? {
        WorkPlace.lead(of: places.flatMap(\.pieces), now: now)
    }

    /// Whether any place still shows a piece of work. Kept work is not one; a stash with no files is.
    public var hasFindings: Bool { places.contains { !$0.pieces.isEmpty } }

    /// The places whose whole work is a branch merged and left behind: past the cleanup lag, not kept, not in use,
    /// holding no stash or anything else, which is left for the place's own task. A linked worktree that holds
    /// such a branch is its place.
    public var leftovers: [WorkPlace] { places.filter { $0.pieces.map(\.kind) == [.leftover] } }
}

/// A branch the owner keeps on purpose, as it was when they marked it. The app stores marks; no repository does.
public struct KeptBranch: Hashable, Codable {
    /// The repository's real path, links resolved.
    public let repository: String
    public let branch: String
    /// The commit the branch was at when marked.
    public let tip: String

    public init(repository: URL, branch: String, tip: String) {
        self.repository = repository.resolvingSymlinksInPath().path
        self.branch = branch
        self.tip = tip
    }

    public static func == (one: Self, other: Self) -> Bool {
        one.repository == other.repository && GitName(one.branch) == GitName(other.branch) && one.tip == other.tip
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(repository)
        hasher.combine(GitName(branch))
        hasher.combine(tip)
    }

    /// Whether the repository read as `snapshot` has the branch at the marked commit. A mark applies only then.
    /// A branch deleted and made again at that commit, or moved and reset back, is the commit the owner decided about.
    public func holds(in snapshot: RepositorySnapshot) -> Bool {
        belongs(to: snapshot.path) && snapshot.branches.named(branch)?.tip == tip
    }

    /// Whether the read shows the branch at another commit, or with commits only on this Mac, so the owner's
    /// decision is about a state that is gone and the mark can go: such commits always count, and a mark that keeps
    /// nothing would show nowhere. A read without the branch says nothing: git skips a ref it cannot read, and a
    /// deleted branch may be made again at the marked commit.
    public func lapses(in snapshot: RepositorySnapshot) -> Bool {
        belongs(to: snapshot.path) && snapshot.branches.named(branch).map { $0.tip != tip || $0.unpushedCommits > 0 } ?? false
    }

    /// The marks stored as `data`, read one by one, so an entry that does not read loses no other. A value that is
    /// no list of entries reads as no marks.
    public static func stored(in data: Data) -> Set<KeptBranch> {
        Set(((try? JSONDecoder().decode([Entry].self, from: data)) ?? []).compactMap(\.mark))
    }

    private struct Entry: Decodable {
        let mark: KeptBranch?
        init(from decoder: Decoder) { mark = try? KeptBranch(from: decoder) }
    }

    /// Whether the mark is on the repository at `url`, whichever path, through links or not, reaches it.
    public func belongs(to url: URL) -> Bool {
        repository == url.resolvingSymlinksInPath().path
    }
}

extension RepositorySnapshot {
    /// The repository with these marks applied, and only these: the ones that hold in it, on branches with no
    /// commits only on this Mac. Those commits count whatever the owner decided about the branch.
    public func keeping(_ marks: Set<KeptBranch>) -> RepositorySnapshot {
        var snapshot = self
        let held = marks.filter { $0.holds(in: self) }.map(\.branch)
        snapshot.kept = Set(held.filter { branches.named($0)?.unpushedCommits == 0 }.map { GitName($0) })
        (snapshot.severity, snapshot.oldestUnsavedWork) = RepositoryScore.evaluate(
            hasRemote: hasRemote, hasBase: baseBranch != nil, worktrees: worktrees, branches: branches, stashes: stashes, kept: snapshot.kept
        )
        return snapshot
    }
}
