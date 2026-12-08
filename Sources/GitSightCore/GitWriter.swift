import Foundation

/// One command an action runs. These are the only commands git-sight writes with, and none of them forces: a push
/// git would refuse as non-fast-forward fails, a worktree with changes stays, and an unmerged branch goes only with
/// `deleteBranch(force: true)`, which the app plans only for a branch it found merged by its changes.
public enum GitWrite: Equatable, Sendable {
    /// `git push -u --no-follow-tags --recurse-submodules=check <remote> refs/heads/<branch>:refs/heads/<branch>`.
    /// Both sides named in full: a branch may be called "+x", which as a bare refspec forces the push, and a refspec
    /// naming only its source takes its destination, and a "+", from the remote's push config. No tags go along, and
    /// no submodule is pushed, whatever push.followTags and push.recurseSubmodules say; a submodule commit missing
    /// on its server stops the push instead.
    case push(remote: String, branch: String)
    /// `git worktree remove <path>`. git refuses a worktree with changes or untracked files; git-sight also refuses
    /// one on a detached HEAD whose commits no branch, tag or remote holds, and, with `expectedHead`, one whose HEAD
    /// moved since it was checked: git would delete both, and the commits with them. With `ignoredFiles`, what git
    /// ignores there as the confirmation named it, one where git ignores anything more by then stays too.
    case removeWorktree(URL, expectedHead: String? = nil, ignoredFiles: [String]? = nil)
    /// `git branch -d <name>`, or -D with `force`. With `expectedTip`, a branch no longer at that commit is kept:
    /// it got commits after it was found merged.
    case deleteBranch(String, force: Bool, expectedTip: String? = nil)

    /// The arguments after `git`, exactly as they run.
    public var arguments: [String] {
        switch self {
        case .push(let remote, let branch):
            return ["push", "-u", "--no-follow-tags", "--recurse-submodules=check", remote, "refs/heads/\(branch):refs/heads/\(branch)"]
        case .removeWorktree(let path, _, _): return ["worktree", "remove", path.path]
        case .deleteBranch(let name, let force, _): return ["branch", force ? "-D" : "-d", name]
        }
    }

    /// How long git may take. A removal deletes a folder that may hold a million files, and stopped halfway it leaves
    /// half of them: it gets half an hour, only so a hung git ends at all.
    var timeoutSeconds: Int {
        if case .removeWorktree = self { return 1800 }
        return 120
    }

    /// The command as a terminal takes it, quoted where the shell would split or expand it.
    public var commandLine: String {
        (["git"] + arguments).map(Self.quoted).joined(separator: " ")
    }

    private static func quoted(_ argument: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")
        if !argument.isEmpty, argument.unicodeScalars.allSatisfy(plain.contains) { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}

/// What an action will run, shown in full before it runs.
public struct ActionPlan: Equatable, Sendable {
    public let title: String
    /// The folder the commands run in.
    public let repositoryURL: URL
    public let steps: [GitWrite]
    /// It removes or deletes something.
    public let isDestructive: Bool
    /// What the commands alone don't say, such as why a branch is deleted with -D.
    public let notes: [String]

    public init(title: String, repositoryURL: URL, steps: [GitWrite], isDestructive: Bool, notes: [String] = []) {
        self.title = title
        self.repositoryURL = repositoryURL
        self.steps = steps
        self.isDestructive = isDestructive
        self.notes = notes
    }

    /// The exact commands, in the order they run.
    public var commandLines: [String] { steps.map(\.commandLine) }

    /// The same plan, with what git ignores in each worktree it removes listed in the step and named in a note.
    public func listingIgnoredFiles() throws -> ActionPlan {
        var named: [String] = []
        let steps = try steps.map { step -> GitWrite in
            guard case .removeWorktree(let path, let head, _) = step else { return step }
            let ignored = try GitWriter.ignoredFiles(at: path)
            named += ignored
            return .removeWorktree(path, expectedHead: head, ignoredFiles: ignored)
        }
        let more = named.count > 6 ? ", and \(named.count - 6) more" : ""
        let note = named.isEmpty ? [] : ["Deleted with it, as git ignores them: \(named.prefix(6).joined(separator: ", "))\(more)."]
        return ActionPlan(title: title, repositoryURL: repositoryURL, steps: steps, isDestructive: isDestructive, notes: note + notes)
    }

    /// It removes a worktree, which the user's VS Code workspaces follow.
    public var changesWorktrees: Bool {
        steps.contains { if case .removeWorktree = $0 { true } else { false } }
    }
}

/// A command that failed, and what ran before it, which stays done.
public struct GitWriteError: Error, Equatable, LocalizedError {
    /// The command as the confirmation showed it.
    public let command: String
    /// Why, in git's own words: its first lines that say something, with any token hidden.
    public let message: String
    /// The plan's commands that ran before this one.
    public internal(set) var completed: [String] = []

    public var errorDescription: String? {
        let done = completed.isEmpty ? "" : "\n\nAlready done:\n" + completed.joined(separator: "\n")
        return "\(command) failed.\n\(message)\(done)"
    }
}

/// Changes repositories, only when the user asked for it and confirmed the exact commands. Unlike `GitRunner`,
/// which only reads, it runs git as a terminal would: the user's hooks run, pre-push included, and their config
/// and SSH agent apply. The scanner and the inspector never use it.
public struct GitWriter {
    public init() {}

    /// Pushes a branch to the remote `pushRemote` names and makes that its upstream, in the worktree that has the branch
    /// checked out. Never forced: git refuses a push that would drop commits on the server.
    public func push(branch: BranchSnapshot, in repository: RepositorySnapshot) throws {
        guard let push = repository.pushCommand(for: branch) else {
            throw GitWriteError(command: "git push", message: "\(repository.name) has no remote to push \(branch.name) to.")
        }
        try run(push.write, in: push.folder)
    }

    /// Removes a linked worktree's folder and git's record of it. git refuses one with changes or untracked files.
    public func removeWorktree(at path: URL, in repositoryURL: URL) throws {
        try run(.removeWorktree(path), in: repositoryURL)
    }

    /// Deletes a branch, which git refuses while its commits are in neither its upstream nor HEAD. `force` deletes it
    /// anyway; the app sets it only for a branch it found merged by its changes, as after a squash merge.
    public func deleteBranch(_ name: String, in repositoryURL: URL, force: Bool = false) throws {
        try run(.deleteBranch(name, force: force), in: repositoryURL)
    }

    /// Runs a plan's commands in order, and stops at the first that fails.
    public func run(_ plan: ActionPlan) throws {
        var completed: [String] = []
        for step in plan.steps {
            do {
                try run(step, in: plan.repositoryURL)
            } catch var error as GitWriteError {
                error.completed = completed
                throw error
            }
            completed.append(step.commandLine)
        }
    }

    func run(_ write: GitWrite, in repositoryURL: URL) throws {
        let fail = { (message: String) in GitWriteError(command: write.commandLine, message: message) }
        switch write {
        case .push(let remote, let branch):
            guard !remote.isEmpty, !remote.hasPrefix("-"), !branch.isEmpty else { throw fail("git would read \"\(remote)\" or \"\(branch)\" as something else.") }
        case .removeWorktree(let path, let expectedHead, let named):
            guard path.path.hasPrefix("/") else { throw fail("\(path.path) is not a full path.") }
            // Read just before the removal, in the worktree: an agent may have gone on working there.
            let git = GitRunner()
            let head = try? git.output(in: path, ["rev-parse", "--verify", "--quiet", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let expectedHead, head != expectedHead {
                throw fail("\(path.lastPathComponent) has new commits since Git Sight checked it, so it is kept.")
            }
            // symbolic-ref names HEAD's branch, and has none on a detached HEAD; an error counts as detached.
            if head != nil, (try? git.optionalOutput(in: path, ["symbolic-ref", "-q", "HEAD"])) == nil {
                let lost = try? git.output(in: path, ["rev-list", "--count", "HEAD", "--not", "--branches", "--remotes", "--tags"])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard lost == "0" else {
                    throw fail("\(path.lastPathComponent) is on commits no branch holds, which would be lost with it, so it is kept.")
                }
            }
            if let named {
                let added = Set(try Self.ignoredFiles(at: path)).subtracting(named).sorted()
                guard added.isEmpty else {
                    throw fail("git ignores more in \(path.lastPathComponent) than the confirmation named (\(added.prefix(6).joined(separator: ", "))), so it is kept.")
                }
            }
        case .deleteBranch(let name, _, let expectedTip):
            guard !name.isEmpty, !name.hasPrefix("-") else { throw fail("git would read \"\(name)\" as an option.") }
            if let expectedTip {
                // Read just before the delete: commits made since the branch was found merged must not go with it.
                let tip = try? GitRunner().output(in: repositoryURL, ["rev-parse", "--verify", "--quiet", "refs/heads/\(name)^{commit}"])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard tip == expectedTip else { throw fail("\(name) has new commits since Git Sight found it merged, so it is kept.") }
            }
        }
        let result: ProcessResult
        do {
            result = try ProcessRunner(
                executable: GitRunner.executable,
                arguments: write.arguments,
                environment: Self.environment(),
                workingDirectory: repositoryURL,
                timeoutSeconds: write.timeoutSeconds,
                label: "\(write.commandLine) in \(repositoryURL.path)",
                errorDomain: "GitSight.GitWriter"
            ).run()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw fail(error.localizedDescription)
        }
        guard result.status == 0 else { throw fail(Self.reason(in: result.standardError, status: result.status)) }
    }

    /// What git ignores in a worktree, which `git worktree remove` deletes with it: files, and a folder ignored whole as
    /// "folder/". Read from the index and the folder, without writing either.
    static func ignoredFiles(at worktreeURL: URL) throws -> [String] {
        try GitRunner().output(in: worktreeURL, ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"])
            .split(separator: "\0").map(String.init)
    }

    /// The user's environment, as a terminal gives it to git: their SSH agent, GIT_SSH_COMMAND, HOME and settings.
    /// Left out are only the variables that point git at another repository, so a command changes the repository it
    /// runs in and no other. git may not stop to ask for a password: nobody could type it. An app opened from the
    /// Finder gets a PATH without Homebrew's folders, where hooks find git-lfs, node and the like; they go last.
    static func environment(_ inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = inherited.filter { !repositoryVariables.contains($0.key) }
        let path = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        environment["PATH"] = (path + ["/opt/homebrew/bin", "/usr/local/bin"].filter { !path.contains($0) }).joined(separator: ":")
        environment["GIT_TERMINAL_PROMPT"] = "0"
        return environment
    }

    /// `git rev-parse --local-env-vars`, less the ones that carry settings.
    private static let repositoryVariables: Set = [
        "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_IMPLICIT_WORK_TREE", "GIT_GRAFT_FILE", "GIT_NO_REPLACE_OBJECTS", "GIT_REPLACE_REF_BASE", "GIT_PREFIX", "GIT_SHALLOW_FILE",
        "GIT_NAMESPACE"
    ]

    /// The lines of a program's error output that say why it failed: errors, fatals and rejections, then the first
    /// other lines, twelve at most, in their order. Hints, blank lines and colors go; so do a URL's user and password,
    /// a token passed in a URL's query, and anything shaped like a GitHub, GitLab, npm, Anthropic, Slack or AWS key:
    /// a hook prints what it likes.
    static func reason(in output: String, status: Int32) -> String {
        let lines = output
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("hint:") }
        let limit = 12
        let important = lines.indices.filter { index in ["fatal:", "error:", "!"].contains { lines[index].hasPrefix($0) } }.prefix(limit)
        let rest = lines.indices.filter { !important.contains($0) }.prefix(limit - important.count)
        let kept = (Array(important) + rest).sorted().map { lines[$0] }
        guard !kept.isEmpty else { return "It gave no reason (exit status \(status))." }
        return kept.joined(separator: "\n")
            // Up to the last "@" before the host: a password may hold one.
            .replacingOccurrences(of: "://[^/\\s]*@", with: "://", options: .regularExpression)
            .replacingOccurrences(of: "(?i)([?&](access_token|token|private_token|password|key|secret)=)[^&\\s'\"]+", with: "$1[hidden]", options: .regularExpression)
            .replacingOccurrences(
                of: "(gh[oprsu]_|github_pat_|gl[a-z]{2,6}-|npm_|sk-ant-|xox[abposr]-)[A-Za-z0-9_-]+|AKIA[0-9A-Z]{16}",
                with: "[token]", options: .regularExpression
            )
    }
}
