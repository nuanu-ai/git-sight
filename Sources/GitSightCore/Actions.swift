import Foundation

extension RepositorySnapshot {
    /// The remote a push of `branch` goes to: the one it was pushed to, else origin; nil without either.
    /// A remote's name may hold "/", so the longest that starts the branch it was pushed to is the one.
    public func pushRemote(for branch: BranchSnapshot) -> String? {
        if let pushedTo = branch.pushedTo, let remote = remotes.filter({ pushedTo.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
            return remote
        }
        return remotes.contains("origin") ? "origin" : nil
    }
}
