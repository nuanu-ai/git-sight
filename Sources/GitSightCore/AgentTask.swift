import Foundation

public enum RepositoryText {
    public static let fullDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    /// How long ago, without "ago": "now", "5 min", "3 hours", "2 days", "3 weeks", "2 months", "1 year".
    /// Rounds down from calendar components, so a row and its header always agree.
    public static func age(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: date, to: now)
        let years = parts.year ?? 0, months = parts.month ?? 0, days = parts.day ?? 0
        let hours = parts.hour ?? 0, minutes = parts.minute ?? 0
        if years > 0 { return counted(years, "year", "years") }
        if months > 0 { return counted(months, "month", "months") }
        if days >= 7 { return counted(days / 7, "week", "weeks") }
        if days > 0 { return counted(days, "day", "days") }
        if hours > 0 { return counted(hours, "hour", "hours") }
        if minutes > 0 { return "\(minutes) min" }
        return "now"
    }

    /// "3 days ago", or "just now" within the first minute.
    public static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        return now.timeIntervalSince(date) < 60 ? "just now" : "\(age(date, now: now)) ago"
    }

    public static func fullDate(_ date: Date) -> String {
        fullDateFormatter.string(from: date)
    }

    public static func counted(_ value: Int, _ one: String, _ many: String) -> String {
        "\(value.formatted()) \(value == 1 ? one : many)"
    }

    public static func files(_ count: Int) -> String { counted(count, "file", "files") }
    public static func commits(_ count: Int) -> String { counted(count, "commit", "commits") }

    public static func weight(_ value: Double) -> String {
        Int(value.rounded()).formatted()
    }

    public static func path(_ url: URL) -> String {
        NSString(string: url.path).abbreviatingWithTildeInPath
    }
}

extension RepositorySnapshot {
    /// The branch work is merged into, as the tasks and the window name it.
    public var base: String { baseBranch ?? "main" }
}

extension WorkPlace {
    /// A stash whose branch is gone, the only kind of place with neither worktree nor branch.
    public var isDeletedBranch: Bool { worktree == nil && branch == nil }

    /// How a list row names the branch, or what HEAD is on.
    public var branchLabel: String { branchName ?? (isDeletedBranch ? "no branch" : "detached HEAD") }
}

/// The requests "Copy task" puts on the clipboard: each one self-contained, for an agent that never opens git-sight.
public enum AgentTask {
    /// A short phrase per piece, for the clean-up task.
    private static func brief(_ piece: WorkPiece, repository: RepositorySnapshot) -> String {
        switch piece.kind {
        case .uncommitted: return "\(RepositoryText.files(piece.amount)) uncommitted"
        case .unpushed: return "\(RepositoryText.commits(piece.amount)) not on the server"
        case .detached: return "\(RepositoryText.commits(piece.amount)) on no branch"
        case .unmerged: return "\(RepositoryText.commits(piece.amount)) not merged into \(repository.base)"
        case .stash: return (piece.stash?.text.map { "stash \"\($0)\"" } ?? "unnamed stash") + " with \(RepositoryText.files(piece.amount))"
        case .leftover: return "merged into \(repository.base)"
        }
    }

    private static func name(_ place: WorkPlace) -> String {
        if let worktree = place.worktree {
            return "worktree \(RepositoryText.path(worktree.path)) (\(place.branchLabel))"
        }
        return place.isDeletedBranch ? "deleted branch \(place.branchLabel)" : "branch \(place.branchLabel)"
    }

    /// A request an agent can act on without opening git-sight. `files` are the uncommitted files, when loaded.
    public static func place(_ place: WorkPlace, in repository: RepositorySnapshot, files: [CommitFileSnapshot]? = nil, now: Date = Date()) -> String {
        var lines = ["In \(RepositoryText.path(repository.path)), the \(name(place)) has work that may be abandoned:"]
        for piece in place.pieces {
            switch piece.kind {
            case .uncommitted:
                lines.append("- \(RepositoryText.files(piece.amount)) uncommitted, last edited \(RepositoryText.ago(piece.date, now: now)).")
                if let files, !files.isEmpty {
                    lines.append("  Files: " + files.prefix(30).map(\.path).joined(separator: ", ") + (files.count > 30 ? ", and \(files.count - 30) more." : "."))
                }
            case .unpushed:
                lines.append("- \(RepositoryText.commits(piece.amount)) that aren't on the server, the latest from \(RepositoryText.ago(piece.date, now: now)).")
                if piece.upstreamGone {
                    lines.append("  The branch was deleted on the server. Check whether this work was merged already, for example as a squash.")
                }
            case .detached:
                lines.append("- \(RepositoryText.commits(piece.amount)) on a detached HEAD that no branch holds, the latest from \(RepositoryText.ago(piece.date, now: now)).")
            case .unmerged:
                lines.append("- \(RepositoryText.commits(piece.amount)) on the server that \(repository.base) doesn't have, the latest from \(RepositoryText.ago(piece.date, now: now)).")
            case .stash:
                if let stash = piece.stash {
                    lines.append("- " + (stash.text.map { "The stash \"\($0)\"" } ?? "An unnamed stash") + " with \(RepositoryText.files(piece.amount)), from \(RepositoryText.ago(piece.date, now: now)). Its commit is \(stash.hash); `git stash show -p --include-untracked \(stash.hash)` shows it.")
                }
            case .leftover:
                lines.append("- The branch is already merged into \(repository.base)" + (place.worktree == nil ? "." : ", and the worktree holds nothing else."))
                lines.append("  " + squashNote)
            }
        }
        if place.isKept {
            lines.append("- I keep this branch on purpose. Leave it where it is and don't delete it, even if it looks done.")
        }
        lines.append("Find out what this is and what is worth keeping. Commit and push what's needed. For what can go, list the commands (`git worktree remove`, `git branch -d`, `git stash drop`) and wait for me to confirm before running them. Don't use -D or --force.")
        return lines.joined(separator: "\n")
    }

    /// Everything in one repository, heaviest first.
    public static func repository(_ repository: RepositorySnapshot, now: Date = Date()) -> String {
        let places = repository.places.filter { !$0.pieces.isEmpty }.sorted { $0.weight(now: now) > $1.weight(now: now) }
        var lines = ["Abandoned work in \(RepositoryText.path(repository.path)):"]
        for place in places {
            let idle = place.lead(now: now).map { "; idle for \(RepositoryText.age($0.date, now: now))" } ?? ""
            let kept = place.isKept ? " (I keep this branch on purpose, don't delete it)" : ""
            lines.append("- \(name(place))\(kept): " + place.pieces.map { brief($0, repository: repository) }.joined(separator: ", ") + idle)
        }
        lines.append("Go through it in this order and show me a plan first: what to keep, what to merge, what can go. Don't delete anything until I confirm.")
        return lines.joined(separator: "\n")
    }

    /// git reads a squash-merged branch as unmerged: its own commits never reached the base.
    private static let squashNote = "If it went in as a squash merge, `git branch -d` may refuse it as not fully merged. If it does, don't force it: tell me how you checked that its changes are in."

    /// Every leftover in `repositories`, for one pass over all of them.
    public static func leftovers(in repositories: [RepositorySnapshot]) -> String {
        let found = repositories.map { ($0, $0.leftovers) }.filter { !$0.1.isEmpty }
        var lines = ["Merged branches left behind in \(RepositoryText.counted(found.count, "repository", "repositories")):"]
        for (repository, places) in found {
            lines += ["", "In \(RepositoryText.path(repository.path)), merged into \(repository.base):"]
            lines += places.map { place in
                "- branch \(place.branchLabel)" + (place.worktree.map { ", checked out in the worktree \(RepositoryText.path($0.path))" } ?? "")
            }
        }
        lines += [
            "",
            "Each one is already merged, so removing it should lose nothing. Check each anyway: its changes are in the base branch, and its worktree has nothing uncommitted. Then list the commands, `git worktree remove` before `git branch -d` for a branch in a worktree, and wait for me to confirm before running them.",
            "`git branch -d` may refuse a branch that went in as a squash merge, calling it not fully merged. If it does, don't force it: tell me which branches, and how you checked that their changes are in. Leave every other branch where it is, and don't use -D or --force."
        ]
        return lines.joined(separator: "\n")
    }
}
