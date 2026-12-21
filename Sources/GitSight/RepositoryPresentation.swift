import Foundation
import GitSightCore
import SwiftUI

extension Verdict {
    var title: String {
        switch self {
        case .inProgress: return "In progress"
        case .abandoned: return "Abandoned"
        case .forgotten: return "Forgotten"
        case .clutter: return "Clutter"
        }
    }

    /// Color only where something is wrong: work in progress stays gray, clutter is an outline.
    var color: Color {
        switch self {
        case .inProgress, .clutter: return .secondary
        case .abandoned: return .orange
        case .forgotten: return .red
        }
    }
}

/// A verdict as a dot: filled for work at risk, an outline for clutter or nothing at all.
struct VerdictDot: View {
    @Environment(\.backgroundProminence) private var prominence
    let verdict: Verdict?
    var size: CGFloat = 8

    var body: some View {
        // On a selected row the dot turns white, as macOS colors marks in Mail and Finder.
        let selected = prominence == .increased
        Group {
            if let verdict, verdict != .clutter {
                Circle().fill(selected ? Color.white : verdict == .inProgress ? Color.gray.opacity(0.7) : verdict.color)
            } else {
                Circle().strokeBorder(selected ? Color.white : Color.gray.opacity(0.55), lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
        .help(verdict?.title ?? "Clean")
        .accessibilityLabel(verdict?.title ?? "Clean")
    }
}

/// A small accent dot after a name that changed within the last few minutes.
struct LiveDot: View {
    let date: Date

    var body: some View {
        Circle()
            .selectableTint(.accentColor)
            .frame(width: 6, height: 6)
            .help("Changed \(RepositoryText.ago(date))")
            .accessibilityLabel("Changed \(RepositoryText.ago(date))")
    }
}

/// A color that turns white on a selected row: orange or blue on the selection's blue is hard to read.
private struct SelectableTint: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    let color: Color

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? Color.white : color)
    }
}

extension View {
    func selectableTint(_ color: Color) -> some View {
        modifier(SelectableTint(color: color))
    }
}

/// The overview's columns: one per kind of work, as the window counts it.
enum WorkColumn: String, CaseIterable, Identifiable {
    case uncommitted, unpushed, stashes, unmerged, leftovers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .uncommitted: return "Uncommitted"
        case .unpushed: return "Unpushed"
        case .stashes: return "Stashes"
        case .unmerged: return "Unmerged"
        case .leftovers: return "Leftovers"
        }
    }

    var systemImage: String {
        switch self {
        case .uncommitted: return "pencil"
        case .unpushed: return "arrow.up"
        case .stashes: return "tray"
        case .unmerged: return "arrow.triangle.pull"
        case .leftovers: return "checkmark"
        }
    }

    var unit: (one: String, many: String) {
        switch self {
        case .uncommitted: return ("file", "files")
        case .unpushed: return ("commit", "commits")
        case .stashes: return ("stash", "stashes")
        case .unmerged: return ("branch", "branches")
        case .leftovers: return ("leftover", "leftovers")
        }
    }

    func contains(_ kind: WorkPiece.Kind) -> Bool {
        switch self {
        case .uncommitted: return kind == .uncommitted
        case .unpushed: return kind == .unpushed || kind == .detached
        case .stashes: return kind == .stash
        case .unmerged: return kind == .unmerged
        case .leftovers: return kind == .leftover
        }
    }

    /// Files for uncommitted work, commits for unpushed ones, one per branch or stash for the rest.
    func count(_ piece: WorkPiece) -> Int {
        self == .uncommitted || self == .unpushed ? piece.amount : 1
    }

    /// What a cell's tooltip says about its pieces.
    func describe(_ value: Int, base: String) -> String {
        switch self {
        case .uncommitted: return "\(RepositoryText.files(value)) uncommitted"
        case .unpushed: return "\(RepositoryText.commits(value)) only on this Mac"
        case .stashes: return RepositoryText.counted(value, "stash", "stashes")
        case .unmerged: return "\(RepositoryText.counted(value, "branch", "branches")) not merged into \(base)"
        case .leftovers: return "\(RepositoryText.counted(value, "branch", "branches")) merged and left behind"
        }
    }
}

extension WorkPiece.Kind {
    var systemImage: String {
        switch self {
        case .uncommitted: return "pencil"
        case .unpushed, .detached: return "arrow.up"
        case .stash: return "tray"
        case .unmerged: return "arrow.triangle.pull"
        case .leftover: return "checkmark"
        }
    }
}

extension StashSnapshot {
    /// `Stash "<its words>"`, or "Unnamed stash" for a plain `git stash`.
    var title: String { text.map { "Stash \"\($0)\"" } ?? "Unnamed stash" }

    /// The title, with the branch for an unnamed stash, where nothing else names it.
    var titleWithBranch: String { text == nil ? title + (branch.map { " on \($0)" } ?? "") : title }
}

/// What the weight is made of, for the popover next to it.
enum WeightScale {
    static let ages: [(String, Double)] = [("today", 0), ("a week", 7), ("a month", 30), ("three months", 90)].map { ($0.0, factor(days: $0.1)) }
    static let risks: [(String, Double)] = [("only on this Mac", 1), ("on the server, not merged", 0.3), ("merged leftovers", 0.2)]

    static func factor(days: Double) -> Double { 1 + log2(1 + days / 3) }
}

extension RepositorySnapshot {
    /// Changes newer than this count as live.
    static let liveWindow: TimeInterval = 15 * 60

    /// The newest change, if it happened within the live window.
    func liveChange(now: Date = Date()) -> RecentChange? {
        latestChange.flatMap { abs(now.timeIntervalSince($0.date)) < Self.liveWindow ? $0 : nil }
    }


    /// The pieces each column of the overview counts.
    func column(_ column: WorkColumn, now: Date = Date()) -> (value: Int, lead: WorkPiece?) {
        let pieces = places.flatMap(\.pieces).filter { column.contains($0.kind) }
        // The worst verdict, and within it the oldest piece.
        let lead = pieces.max { ($0.verdict(now: now), $1.date) < ($1.verdict(now: now), $0.date) }
        return (pieces.reduce(0) { $0 + column.count($1) }, lead)
    }
}

extension WorkPlace {
    /// Stable across rescans: the worktree's folder, or the branch's name.
    var id: String {
        if let worktree { return "worktree:\(worktree.path.path)" }
        if branch != nil { return "branch:\(branchName ?? "")" }
        return "deleted:\(branchName ?? "")"
    }

    var isMainWorktree: Bool { worktree?.isMain ?? false }

    /// A branch or deleted branch with nothing but stashes: the list shows it by its stashes alone.
    /// A kept branch has a row of its own, where it can be found and no longer kept.
    var isOnlyStashes: Bool { worktree == nil && !isKept && !pieces.isEmpty && pieces.allSatisfy { $0.kind == .stash } }

    /// A branch whose unmerged or merged work the owner can keep on purpose, or already keeps. Commits only on
    /// this Mac are never merge work, so such a branch is never offered.
    var canKeep: Bool {
        isKept || (branch?.tip != nil && pieces.contains { $0.kind == .unmerged || $0.kind == .leftover })
    }
}

// MARK: - Sentences about work

enum WorkText {
    /// One line per piece above the graph.
    static func fact(_ piece: WorkPiece, in place: WorkPlace, repository: RepositorySnapshot, now: Date = Date()) -> String {
        switch piece.kind {
        case .uncommitted:
            let live = now.timeIntervalSince(piece.date) < 5 * 60
            return "\(RepositoryText.files(piece.amount)) uncommitted, " + (live ? "changing right now" : "last edit \(RepositoryText.ago(piece.date, now: now))")
        case .unpushed:
            let commits = "\(RepositoryText.commits(piece.amount)) only on this Mac"
            return piece.upstreamGone ? "\(commits). The branch is gone from the server, so it may be merged already" : commits
        case .detached:
            return "\(RepositoryText.commits(piece.amount)) on no branch. Removing the worktree would lose them"
        case .unmerged:
            return "\(RepositoryText.commits(piece.amount)) on the server that \(repository.base) doesn't have"
        case .stash:
            return "\(piece.stash?.title ?? "Stash"), \(RepositoryText.stashSize(piece.amount)), \(RepositoryText.ago(piece.date, now: now))"
        case .leftover:
            // Only a branch whose commits the base holds, with no worktree, is called one that can be deleted.
            let worktree = "Nothing in the worktree is uncommitted, though it may hold ignored files"
            let rest: String? = switch place.branch?.merged {
            case .sameChanges?: "Check that \(repository.base) still has its changes before it goes"
            case .inLine?: place.worktree == nil ? nil : worktree
            default: place.worktree == nil ? "The branch can be deleted" : worktree
            }
            // git keeps no date of the merge; the branch's last commit is what is known.
            return "\(merged(place, base: repository.base)), last commit \(RepositoryText.ago(piece.date, now: now))" + (rest.map { ". \($0)" } ?? "")
        }
    }

    /// A kept branch and the work its mark sets aside, one line above the graph.
    static func kept(_ place: WorkPlace, repository: RepositorySnapshot, now: Date = Date()) -> String {
        guard let piece = place.kept else { return "Kept on purpose" }
        return piece.kind == .leftover
            ? "Kept on purpose. \(merged(place, base: repository.base)), last commit \(RepositoryText.ago(piece.date, now: now))"
            : "Kept on purpose, with \(RepositoryText.commits(piece.amount)) on the server that \(repository.base) doesn't have"
    }

    /// A piece's icon on its place. A branch that only looks squash-merged gets the merge arrow, not a checkmark,
    /// which would read as confirmed.
    static func systemImage(_ piece: WorkPiece, in place: WorkPlace) -> String {
        piece.kind == .leftover && place.branch?.merged == .sameChanges ? "arrow.triangle.merge" : piece.kind.systemImage
    }

    /// A leftover's word in its row: merged, or only looks it.
    static func badge(_ place: WorkPlace) -> String {
        place.branch?.merged == .sameChanges ? "looks merged" : "merged"
    }

    /// What is known of a merged branch: in the base, in another long-lived line only, or only the same changes.
    private static func merged(_ place: WorkPlace, base: String) -> String {
        switch place.branch?.merged {
        case .inLine(let name)?: return "Merged into \(name), not yet into \(base)"
        case .sameChanges?: return "Looks squash-merged into \(base)"
        default: return "Merged into \(base)"
        }
    }

    static func clean(_ place: WorkPlace) -> String {
        place.worktree == nil ? "Nothing here is at risk." : "Everything here is committed and pushed."
    }
}
