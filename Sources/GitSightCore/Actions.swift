import Foundation

/// Why an action doesn't apply to a place, as its button's tooltip says it.
public struct ActionUnavailable: Error, Equatable {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }
}

extension RepositorySnapshot {
    /// The remote a push of `branch` goes to: the one it was pushed to, else origin; nil without either.
    /// A remote's name may hold "/", so the longest that starts the branch it was pushed to is the one.
    public func pushRemote(for branch: BranchSnapshot) -> String? {
        if let pushedTo = branch.pushedTo, let remote = remotes.filter({ pushedTo.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
            return remote
        }
        return remotes.contains("origin") ? "origin" : nil
    }

    /// Pushing the place's branch, or why that doesn't apply.
    public func pushPlan(for place: WorkPlace) -> Result<ActionPlan, ActionUnavailable> {
        .failure(ActionUnavailable("Not yet."))
    }

    /// Removing the place's linked worktree, or why that doesn't apply.
    public func removalPlan(for place: WorkPlace) -> Result<ActionPlan, ActionUnavailable> {
        .failure(ActionUnavailable("Not yet."))
    }

    /// The same removal, deleting the worktree's branch too; nil unless the branch is a leftover.
    public func removalPlanDeletingBranch(for place: WorkPlace) throws -> ActionPlan? {
        nil
    }

    /// The GitHub page that opens a pull request of the place's branch into the base, or why that doesn't apply.
    public func newPullRequestPage(for place: WorkPlace, pullRequest: PullRequestInfo?) -> Result<URL, ActionUnavailable> {
        .failure(ActionUnavailable("Not yet."))
    }
}
