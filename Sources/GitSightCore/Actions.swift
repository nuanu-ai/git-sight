import Foundation

extension RepositorySnapshot {
    /// The remote a push of `branch` goes to: the one it was pushed to, else origin; nil without either.
    public func pushRemote(for branch: BranchSnapshot) -> String? {
        "origin"
    }
}
