import Foundation

/// Why an action doesn't apply to a place, as its button's tooltip says it.
public struct ActionUnavailable: Error, Equatable {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }
}

/// What the app may do with a place, each only where nothing is lost: it pushes what the server lacks and never the
/// base branch, removes only a clean linked worktree, and deletes a branch only with that worktree, when the branch
/// is a leftover, merged into the base and on the server.
extension RepositorySnapshot {
    /// The remote a push of `branch` goes to; nil without one. Where the user's config sends `git push`: the branch's
    /// pushRemote, else remote.pushDefault. Else the remote it was pushed to: a push sends the branch to its own name,
    /// so that is the remote holding that name, and a branch started from upstream/main, which git makes its upstream,
    /// goes to origin, not to the repository a fork proposes to. Else origin. A remote's name may hold "/".
    public func pushRemote(for branch: BranchSnapshot) -> String? {
        if let configured = [branchPushRemotes[branch.name], pushDefault].compactMap({ $0 }).first(where: remotes.contains) {
            return configured
        }
        if let pushedTo = branch.pushedTo, let remote = remotes.first(where: { pushedTo == "\($0)/\(branch.name)" }) {
            return remote
        }
        return remotes.contains("origin") ? "origin" : nil
    }

    /// The remote a remote-tracking branch such as "team/fork/feature/x" is on: the longest remote that starts it,
    /// since both names may hold "/". A remote with a page on the web is one too, for a snapshot made without names.
    func remote(holding remoteBranch: String) -> String? {
        Set(remotes).union(remoteWebURLs.keys).filter { remoteBranch.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    /// What a push of `branch` runs, and where: in the worktree that has the branch checked out, so a pre-push hook
    /// checks the code being pushed, else in the repository.
    func pushCommand(for branch: BranchSnapshot) -> (folder: URL, write: GitWrite)? {
        guard let remote = pushRemote(for: branch) else { return nil }
        return (worktrees.first { $0.branch == branch.name }?.path ?? path, .push(remote: remote, branch: branch.name))
    }

    /// Pushing the place's branch, or why that doesn't apply.
    public func pushPlan(for place: WorkPlace) -> Result<ActionPlan, ActionUnavailable> {
        guard let branch = place.branch else {
            return .failure(ActionUnavailable(place.worktree == nil ? "There is no branch to push." : "HEAD is detached: there is no branch to push."))
        }
        if branch.isBase || branch.name == baseBranch {
            return .failure(ActionUnavailable("\(branch.name) is the base branch. Git Sight doesn't push it."))
        }
        guard let push = pushCommand(for: branch), case .push(let remote, _) = push.write else {
            return .failure(ActionUnavailable("The repository has no remote to push to."))
        }
        // Measured against where the push goes. A branch not yet there, as one started from origin/main is, is a first
        // push, whatever git counts against its upstream; one there by another way git checks as it pushes.
        let target = "\(remote)/\(branch.name)"
        if branch.pushedTo == target {
            if branch.upstreamGone, branch.upstream == target {
                return .failure(ActionUnavailable("\(target) was deleted, most likely after a merge."))
            }
            if branch.pushedBehind > 0 {
                return .failure(ActionUnavailable("\(target) has \(Self.counted(branch.pushedBehind, "commit")) this branch doesn't. Pull or rebase first."))
            }
            if branch.pushedAhead == 0 {
                return .failure(ActionUnavailable("Nothing to push: \(target) has every commit."))
            }
        }
        // -u points the upstream at the branch of the same name, which an upstream of another name stops being.
        let moved = branch.upstream.flatMap { $0 == "\(remote)/\(branch.name)" ? nil : $0 }
        return .success(ActionPlan(
            title: "Push \(branch.name) to \(remote)",
            repositoryURL: push.folder,
            steps: [push.write],
            isDestructive: false,
            notes: moved.map { ["Its upstream becomes \(remote)/\(branch.name) instead of \($0)."] } ?? []
        ))
    }

    /// Removing the place's linked worktree, or why that doesn't apply.
    public func removalPlan(for place: WorkPlace) -> Result<ActionPlan, ActionUnavailable> {
        guard let worktree = place.worktree else {
            return .failure(ActionUnavailable("This branch has no worktree."))
        }
        if worktree.isMain || worktree.path.standardizedFileURL.path == path.standardizedFileURL.path {
            return .failure(ActionUnavailable("This is the main worktree, which holds the repository."))
        }
        if worktree.dirtyFileCount > 0 {
            return .failure(ActionUnavailable("\(Self.counted(worktree.dirtyFileCount, "file")) uncommitted. Commit or discard them first."))
        }
        if worktree.unpushedCommits > 0 {
            return .failure(ActionUnavailable("\(Self.counted(worktree.unpushedCommits, "commit")) on no branch would be lost."))
        }
        return .success(ActionPlan(
            title: "Remove worktree \(worktree.name)",
            repositoryURL: path,
            steps: [.removeWorktree(worktree.path, expectedHead: worktree.head)],
            isDestructive: true
        ))
    }

    /// The same removal, deleting the worktree's branch too; nil unless the branch is a leftover. That takes -d, or -D
    /// where git can't see the merge, as after a squash merge, which git is asked. Either deletes the branch only while
    /// it is still at the commit found merged. inspect lists the worktrees after it judged the branches, so a worktree
    /// whose HEAD is past that commit has one nobody checked: then nothing is offered.
    public func removalPlanDeletingBranch(for place: WorkPlace) throws -> ActionPlan? {
        guard case .success(let removal) = removalPlan(for: place), let worktree = place.worktree,
              let branch = place.branch, let tip = branch.tip, worktree.head == tip, let base = baseBranch, hasRemote,
              RepositoryScore.mergeWork(branches: branches, worktrees: worktrees).contains(where: { $0.branch.name == branch.name && $0.kind == .leftover })
        else { return nil }
        let seen = try gitSeesMerge(of: branch.name)
        return ActionPlan(
            title: "Remove worktree \(worktree.name) and branch \(branch.name)",
            repositoryURL: path,
            steps: removal.steps + [.deleteBranch(branch.name, force: !seen, expectedTip: tip)],
            isDestructive: true,
            notes: removal.notes + (seen ? [] : [
                "Every change of \(branch.name) is in \(base), as after a squash merge, but git branch -d can't see it merged, so -D deletes it."
            ])
        )
    }

    /// What git ignores in a worktree, which `git worktree remove` deletes with it: files, and a folder ignored whole
    /// as "folder/". Read from the index and the folder, without writing either.
    public func ignoredFiles(in worktree: WorktreeSnapshot) throws -> [String] {
        try GitRunner().output(in: worktree.path, ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"])
            .split(separator: "\0").map(String.init)
    }

    /// Whether `git branch -d` would take the branch here, as git decides it: its tip is in its upstream while that
    /// exists, else in HEAD.
    private func gitSeesMerge(of name: String) throws -> Bool {
        let git = GitRunner()
        let ref = "refs/heads/\(name)"
        let line = try git.output(in: path, ["for-each-ref", "--format=%(refname)%1F%(upstream)%1F%(upstream:track)", ref])
            .split(separator: "\n").map { $0.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init) }
            .first { $0.first == ref }
        let upstream = line.flatMap { $0.count == 3 && !$0[1].isEmpty && $0[2] != "[gone]" ? $0[1] : nil }
        return try git.optionalOutput(in: path, ["merge-base", "--is-ancestor", ref, upstream ?? "HEAD"]) != nil
    }

    /// The GitHub page that opens a pull request of the place's branch into the base, or why that doesn't apply.
    /// From a fork, the branch is named with its owner.
    public func newPullRequestPage(for place: WorkPlace, pullRequest: PullRequestInfo?) -> Result<URL, ActionUnavailable> {
        guard let branch = place.branch else {
            return .failure(ActionUnavailable(place.worktree == nil ? "There is no branch to propose." : "HEAD is detached: there is no branch to propose."))
        }
        guard let target = pullRequestRepository else {
            return .failure(ActionUnavailable("The repository isn't on GitHub."))
        }
        guard let base = baseBranch else {
            return .failure(ActionUnavailable("The repository has no base branch to propose it to."))
        }
        if branch.isBase || branch.name == base {
            return .failure(ActionUnavailable("\(branch.name) is the base branch."))
        }
        if let pullRequest, pullRequest.state == .open || pullRequest.state == .draft {
            return .failure(ActionUnavailable("Pull request #\(pullRequest.number) is already open."))
        }
        guard let pushedTo = branch.pushedTo, !branch.upstreamGone, let remote = remote(holding: pushedTo) else {
            return .failure(ActionUnavailable("Push the branch first."))
        }
        let unpushed = branch.pushedAhead
        if unpushed > 0 {
            return .failure(ActionUnavailable("Push the branch first: \(Self.counted(unpushed, "commit")) \(unpushed == 1 ? "isn't" : "aren't") on the server."))
        }
        guard let head = remoteWebURLs[remote].flatMap(GitHubRepository.init(webURL:)) else {
            return .failure(ActionUnavailable("\(remote) isn't on GitHub."))
        }
        let headBranch = String(pushedTo.dropFirst(remote.count + 1))
        if head.slug.lowercased() == target.slug.lowercased(), headBranch == base {
            return .failure(ActionUnavailable("It tracks \(remote)/\(base) itself. Push it under its own name first."))
        }
        var page = URLComponents()
        page.scheme = "https"
        page.host = "github.com"
        // The path setter escapes what a path can't hold, such as "#" or "%" in a branch's name.
        page.path = "/\(target.owner)/\(target.name)/compare/\(base)..."
            + (head.owner.lowercased() == target.owner.lowercased() ? headBranch : "\(head.owner):\(headBranch)")
        page.queryItems = [URLQueryItem(name: "expand", value: "1")]
        return page.url.map { .success($0) } ?? .failure(ActionUnavailable("The branch's name doesn't fit in a link."))
    }

    private static func counted(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }
}
