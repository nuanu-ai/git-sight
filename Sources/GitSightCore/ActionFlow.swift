import Foundation

/// The confirmation's life, apart from the views: what waits for the user's go-ahead, whether it runs, and why it
/// failed. The app keeps one and drives it; the rules for when a confirmation opens, closes and may run live here.
public struct ActionFlow<Action> {
    public private(set) var pending: Action?
    public private(set) var isRunning = false
    /// Why the last run failed; the confirmation stays open to show it.
    public private(set) var error: String?
    /// Which click a confirmation being prepared belongs to.
    private var request = 0

    public init() {}

    /// A click that asks for a confirmation, which may take a moment to prepare: the token says which click it was.
    /// Nil while an action runs.
    public mutating func ask() -> Int? {
        guard !isRunning else { return nil }
        request += 1
        return request
    }

    /// Shows an action prepared for the click `token`; false when a later click, a cancel or a run came first.
    @discardableResult
    public mutating func present(_ action: Action, for token: Int) -> Bool {
        guard token == request, !isRunning else { return false }
        pending = action
        error = nil
        return true
    }

    /// Changes the waiting action, as its toggle does; not while it runs.
    public mutating func update(_ action: Action) {
        guard pending != nil, !isRunning else { return }
        pending = action
    }

    /// Closes the confirmation, as Cancel, Escape, or leaving the repository or folder do; not while it runs, since a
    /// worktree half removed is worse than a wait. A confirmation still being prepared won't open.
    public mutating func cancel() {
        guard !isRunning else { return }
        request += 1
        pending = nil
        error = nil
    }

    /// Whether Run may run: something waits, nothing runs, and it hasn't failed.
    public var canRun: Bool { pending != nil && !isRunning && error == nil }

    /// Starts the waiting action; nil when it may not run.
    public mutating func start() -> Action? {
        guard canRun else { return nil }
        isRunning = true
        return pending
    }

    /// Ends a run: success closes the confirmation, a failure keeps it open with the reason.
    public mutating func finish(failure: String?) {
        isRunning = false
        if let failure {
            error = failure
        } else {
            pending = nil
        }
    }
}

extension ActionPlan {
    /// Whether the workspace sync script runs after this plan: only if the confirmation showed it, and only once a
    /// worktree is gone, after success or after a failure that came after the removal, a plan's first step.
    public func runsSync(shown: Bool, completed: Bool, stepsDone: [String]) -> Bool {
        shown && changesWorktrees && (completed || !stepsDone.isEmpty)
    }
}

/// Which read of each key is the latest, so an older read finishing later can't overwrite a newer answer: a full
/// refresh of every repository's pull requests started before an action, and the action's own read of one.
public struct LatestReads<Key: Hashable> {
    private var counter = 0
    private var latest: [Key: Int] = [:]

    public init() {}

    /// Starts a read of `keys`; the number tells this read apart.
    public mutating func begin(_ keys: [Key]) -> Int {
        counter += 1
        for key in keys { latest[key] = counter }
        return counter
    }

    /// Whether `read` is still the latest read of `key`.
    public func isLatest(_ key: Key, _ read: Int) -> Bool {
        latest[key] == read
    }

    /// Forgets every read under way, as choosing another folder does.
    public mutating func forget() {
        latest = [:]
    }
}
