import Foundation

public struct RepositoryInspector {
    private let git = GitRunner()

    public init() {}

    public func inspect(repositoryAt repositoryURL: URL) throws -> RepositorySnapshot {
        let config = try config(in: repositoryURL)
        let refs = try refs(in: repositoryURL)
        let worktreeEntries = try worktreeEntries(in: repositoryURL, head: refs.head, config: config)
        // The first entry is the repository itself: its main worktree, or a bare repository.
        let isBare = worktreeEntries.first?.isBare ?? false
        // git remote also finds remotes in the files of git's first years; only an empty config needs it to look.
        let hasRemote = try config.hasRemote
            || !git.output(in: repositoryURL, ["remote"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let (branches, base) = try branches(
            refs.branches, in: repositoryURL, hasRemote: hasRemote,
            checkedOut: Set(worktreeEntries.compactMap { $0.branch.map(GitName.init) }), lines: refs.lines, serverDefault: refs.serverDefault
        )
        let worktrees = try worktrees(worktreeEntries, in: repositoryURL, branches: branches, filtersOff: config.filtersOff)
        // A bare repository has no worktree of its own; its HEAD still names a branch.
        let currentBranch = isBare ? refs.head?.name : worktreeEntries.first?.branch
        let currentBranchSnapshot = currentBranch.flatMap { branches.named($0) }
        let divergence = (ahead: currentBranchSnapshot?.ahead ?? 0, behind: currentBranchSnapshot?.behind ?? 0)
        // Stashes are shared by all worktrees, but `git stash` refuses to run in a bare repository.
        let stashes = refs.hasStash ? try (isBare ? worktrees.first?.path : repositoryURL).map { try self.stashes(in: $0) } ?? [] : []
        let lastActivity = worktrees.compactMap(\.lastActivity).max()
        let assessment = RepositoryScore.evaluate(
            hasRemote: hasRemote,
            hasBase: base != nil,
            worktrees: worktrees,
            branches: branches,
            stashes: stashes
        )

        return RepositorySnapshot(
            dirtyFileCount: worktrees.first { $0.isMain }?.dirtyFileCount ?? 0,
            path: repositoryURL,
            name: repositoryURL.lastPathComponent,
            currentBranch: currentBranch,
            ahead: divergence.ahead,
            behind: divergence.behind,
            worktrees: worktrees,
            branches: branches,
            stashes: stashes,
            remoteWebURL: config.origin.flatMap(webURL(from:)),
            lastActivity: lastActivity,
            hasRemote: hasRemote,
            baseBranch: base?.name,
            baseRef: base?.ref,
            oldestUnsavedWork: assessment.oldestUnsavedWork,
            severity: assessment.severity
        )
    }

    public func changedFiles(in repositoryURL: URL, commit: CommitSnapshot) throws -> [CommitFileSnapshot] {
        try nameStatus(in: repositoryURL, [
            "diff-tree", "--no-commit-id", "--name-status", "-r", "--root", "--no-renames", "--diff-merges=first-parent",
            "--format=", "-z", Self.revision(commit.fullHash), "--"
        ])
    }

    /// A diff longer than this is cut; nobody reads past it in a side pane.
    public static let diffLineLimit = 5000
    /// Nor past this many bytes, a thousand to a line: a minified file or a database dump has few lines, each huge.
    private static let diffByteLimit = 5_000_000
    /// Diffs show the file as stored: no external diff tools or text converters from the repository's config.
    /// They run on plumbing, which ignores diff.submodule and so never diffs inside a submodule under its config.
    private static let diffOptions = ["--no-color", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty"]

    /// How one file changed in a commit, against its first parent, as its file list counts it.
    public func diff(of path: String, in commit: CommitSnapshot, repositoryURL: URL) throws -> FileDiff {
        try shownDiff(of: path, in: Self.revision(commit.fullHash), parent: commit.parents.first.map(Self.revision), repositoryURL: repositoryURL)
    }

    /// How one uncommitted file differs from HEAD; an untracked file is all new.
    public func uncommittedDiff(of file: CommitFileSnapshot, in worktreeURL: URL) throws -> FileDiff {
        // Before the first commit there is no HEAD to diff against, so every file is new.
        let hasHead = try git.optionalOutput(in: worktreeURL, ["rev-parse", "--verify", "--quiet", "HEAD"]) != nil
        guard file.status != "?", hasHead else {
            // Read once: a pointer to a picture is shown as one and as its lines, and both are of the same file.
            let isPicture = ImageVersion.isNamedLikeOne(file.path)
            let content = try WorktreeFile.content(of: file.path, in: worktreeURL, limit: isPicture ? ImageVersion.byteLimit : Self.diffByteLimit, orStart: !isPicture)
            return try fileDiff(of: file.path, before: nil, after: content, lines: Self.newFileDiff(content))
        }
        return try fileDiff(
            of: file.path,
            before: content(of: file.path, in: "HEAD", repositoryURL: worktreeURL),
            // A file deleted from git may still be in the folder, listed once more as untracked.
            after: file.status == "D" ? nil : WorktreeFile.content(of: file.path, in: worktreeURL, limit: ImageVersion.byteLimit),
            // Plumbing: porcelain git diff rewrites the index to note a touched file, --no-optional-locks or not.
            lines: diffLines(in: worktreeURL, ["diff-index", "-p"] + Self.diffOptions + ["HEAD", "--", Self.literal(file.path)], config: Self.namesAsGiven + filtersOff(in: worktreeURL))
        )
    }

    private func diffLines(in repositoryURL: URL, _ arguments: [String], config: GitConfig = []) throws -> FileDiff {
        let result = try git.run(in: repositoryURL, arguments, config: config, outputLimit: Self.diffByteLimit)
        return Self.fileDiff(try git.checked(result, in: repositoryURL, arguments), isCut: result.isCut)
    }

    /// How one file in a stash differs from the commit it was stashed on.
    /// Untracked files live in the stash's third parent, a commit of their own.
    public func stashDiff(of file: CommitFileSnapshot, stash: String, in repositoryURL: URL) throws -> FileDiff {
        let stash = try Self.revision(stash)
        let untracked = try git.optionalOutput(in: repositoryURL, ["rev-parse", "--verify", "--quiet", "\(stash)^3:\(file.path)"], config: Self.namesAsGiven) != nil
        return try shownDiff(of: file.path, in: untracked ? "\(stash)^3" : stash, parent: untracked ? nil : "\(stash)^1", repositoryURL: repositoryURL)
    }

    /// One path of a commit, as diff-tree lists its files: a root commit all new, a merge against its first parent.
    private func shownDiff(of path: String, in revision: String, parent: String?, repositoryURL: URL) throws -> FileDiff {
        try fileDiff(
            of: path,
            before: parent.flatMap { try content(of: path, in: $0, repositoryURL: repositoryURL) },
            after: content(of: path, in: revision, repositoryURL: repositoryURL),
            lines: diffLines(in: repositoryURL, [
                "diff-tree", "-p", "--root", "--no-commit-id", "--diff-merges=first-parent", "--no-renames"
            ] + Self.diffOptions + [revision, "--", Self.literal(path)], config: Self.namesAsGiven)
        )
    }

    /// How a file changed: the pictures on both sides of it, else its lines. Only a file named like a picture is read
    /// for one, and first: comparing the lines of a huge file takes git seconds, and a picture has none.
    private func fileDiff(
        of path: String, before: @autoclosure () throws -> FileContent?, after: @autoclosure () throws -> FileContent?, lines: @autoclosure () throws -> FileDiff
    ) throws -> FileDiff {
        guard ImageVersion.isNamedLikeOne(path) else { return try lines() }
        let contents = (before: try before(), after: try after())
        // The same bytes on both sides are a change of permissions alone.
        if case .data(let old) = contents.before, case .data(let new) = contents.after, old == new { return try lines() }
        let images = try ImageDiff(before: contents.before.map(ImageVersion.init), after: contents.after.map(ImageVersion.init))
        if images.isShown {
            var diff = FileDiff(lines: [], isBinary: true)
            diff.images = images
            return diff
        }
        var diff = try lines()
        // A pointer is text, and its lines are shown under a note of what it is.
        if [images.before, images.after].contains(.lfsPointer) { diff.images = images }
        return diff
    }

    /// What a commit holds at `path`; nil where it holds nothing. cat-file prints a blob as stored:
    /// no filter, text converter or Git LFS runs.
    private func content(of path: String, in revision: String, repositoryURL: URL) throws -> FileContent? {
        // "<mode> <type> <hash> <size>\t<path>", with "-" for the size of anything but a file.
        let entry = try git.output(in: repositoryURL, ["ls-tree", "--long", "-z", revision, "--", Self.literal(path)], config: Self.namesAsGiven)
        guard !entry.isEmpty else { return nil }
        let fields = entry.prefix { $0 != "\t" }.split(separator: " ")
        // A submodule has no size; a symbolic link's blob is a path, which reads as no picture.
        guard fields.count == 4, let size = Int(fields[3]) else { return .notAFile }
        guard size <= ImageVersion.byteLimit else { return .tooManyBytes(size) }
        return .data(try git.data(in: repositoryURL, ["cat-file", "blob", String(fields[2])]))
    }

    /// For calls that find a path in a commit or in the index. git on a Mac otherwise rewrites the names given to it,
    /// an accented letter into one character, and answers for another file or for none. Calls that read a worktree keep
    /// that: it is how git matches names there with the disk's.
    private static let namesAsGiven: GitConfig = [(key: Data("core.precomposeunicode".utf8), value: "false")]

    /// A path as a name, never a glob: "a*.txt" means only that file.
    private static func literal(_ path: String) -> String {
        ":(literal)\(path)"
    }

    /// Reads a unified diff of one file into numbered lines. Headers before the first hunk are skipped.
    /// Of a diff that was cut, the last line is only a part of one and is left out. A hunk with no room for a line of it is too.
    private static func fileDiff(_ output: Data, isCut: Bool) -> FileDiff {
        // Split on "\n" itself: Swift reads "\r\n" as one Character, which a Character split never breaks.
        var rawLines = String(decoding: output, as: UTF8.self).components(separatedBy: "\n")
        if isCut || rawLines.last == "" { rawLines.removeLast() }
        var lines: [DiffLine] = []
        var isBinary = false
        var inHunk = false
        var old = 0
        var new = 0
        var isTruncated = isCut
        for raw in rawLines {
            // "\ No newline at end of file" is git's note, and no line of the file.
            if inHunk, raw.unicodeScalars.first == "\\" { continue }
            if lines.count >= diffLineLimit {
                isTruncated = true
                break
            }
            if raw.hasPrefix("@@ ") {
                // "@@ -12,3 +12,4 @@ heading": where each side's run starts.
                let ranges = raw.split(separator: " ")
                old = ranges.count > 1 ? Int(ranges[1].dropFirst().prefix { $0 != "," }) ?? 0 : 0
                new = ranges.count > 2 ? Int(ranges[2].dropFirst().prefix { $0 != "," }) ?? 0 : 0
                inHunk = true
                lines.append(DiffLine(kind: .hunk, oldLine: nil, newLine: nil, text: String(raw)))
                continue
            }
            guard inHunk else {
                if raw.hasPrefix("Binary files ") { isBinary = true }
                continue
            }
            // The marker is the first scalar; a combining mark after it would fold both into one Character.
            var scalars = raw.unicodeScalars.dropFirst()
            // A Windows line ending is not part of the line.
            if scalars.last == "\r" { scalars.removeLast() }
            let text = String(String.UnicodeScalarView(scalars))
            switch raw.unicodeScalars.first {
            case "+":
                lines.append(DiffLine(kind: .added, oldLine: nil, newLine: new, text: text))
                new += 1
            case "-":
                lines.append(DiffLine(kind: .removed, oldLine: old, newLine: nil, text: text))
                old += 1
            default:
                // A context line; diff.suppressBlankEmpty writes an empty one without its leading space.
                lines.append(DiffLine(kind: .context, oldLine: old, newLine: new, text: text))
                old += 1
                new += 1
            }
        }
        if isTruncated, lines.last?.kind == .hunk { lines.removeLast() }
        return FileDiff(lines: lines, isBinary: isBinary, isTruncated: isTruncated)
    }

    /// The diff of a file git does not have yet, as git prints it: every line added. git is not asked, since it would
    /// open the path again, and take some names for something else: "-" for its input, "/dev/null" beside a folder for a file in it.
    private static func newFileDiff(_ content: FileContent?) throws -> FileDiff {
        switch content {
        case .data(let data), .start(let data), .link(let data): return newFileDiff(data)
        case .tooManyBytes, .notAFile, nil:
            throw NSError(domain: "GitSight.RepositoryInspector", code: Int(ENOENT), userInfo: [
                NSLocalizedDescriptionKey: content == nil ? "The file is no longer in this worktree." : "This is a folder or a special file, so it has no lines to show."
            ])
        }
    }

    private static func newFileDiff(_ data: Data) -> FileDiff {
        // git takes a file for binary by a NUL in its first 8000 bytes.
        if data.prefix(8000).contains(0) { return FileDiff(lines: [], isBinary: true) }
        func header(_ count: Int) -> Data { Data("@@ -0,0 +1\(count == 1 ? "" : ",\(count)") @@\n".utf8) }
        var added = Data()
        var count = 0
        var rest = data
        // No further than the pane shows: a file of millions of empty lines is as small as any other. The header is a line too.
        while !rest.isEmpty, count < diffLineLimit - 1 {
            let end = rest.firstIndex(of: UInt8(ascii: "\n"))
            let line = rest[..<(end ?? rest.endIndex)]
            // The start of a longer file is as long as the limit, so the part of a line it ends with never fits.
            guard header(count + 1).count + added.count + line.count + 2 <= diffByteLimit else { break }
            added += Data("+".utf8) + line + Data("\n".utf8)
            count += 1
            rest = rest[(end.map { $0 + 1 } ?? rest.endIndex)...]
        }
        let lines = count == 0 ? [] : fileDiff(header(count) + added, isCut: false).lines
        return FileDiff(lines: lines, isTruncated: !rest.isEmpty)
    }

    /// Files a stash holds, including the untracked ones it saved.
    public func stashFiles(in repositoryURL: URL, stash: String) throws -> [CommitFileSnapshot] {
        try nameStatus(in: repositoryURL, [
            "stash", "show", "--include-untracked", "--name-status", "--no-renames", "-z", Self.revision(stash)
        ])
    }

    /// Config that turns off every filter the repository's own config defines. git runs a filter's clean
    /// command when it compares a changed file with the index, so status and diff would otherwise run it.
    /// Filters from the user's global and system config, such as Git LFS, are the user's and stay on.
    private func filtersOff(in worktreeURL: URL) throws -> GitConfig {
        try config(in: worktreeURL).filtersOff
    }

    /// What inspect reads from config, in one call: the filters to turn off, whether there is a remote, origin's URL as
    /// git remote get-url gives it, and whether core.bare may make the repository bare.
    private func config(in worktreeURL: URL) throws -> (filtersOff: GitConfig, hasRemote: Bool, origin: String?, mayBeBare: Bool) {
        // "<scope>\0<key>\n<value>\0" for each entry; a key set with no value has no newline.
        let result = try git.run(in: worktreeURL, [
            "config", "-z", "--show-scope", "--get-regexp", #"^(filter\..*\.(clean|smudge|process|required)|remote\..+\..+|url\..+\.insteadof|core\.bare)$"#
        ])
        // Status 1 says that nothing matched.
        let output = result.status == 1 ? Data() : try git.checked(result, in: worktreeURL, ["config"])
        let tokens = output.split(separator: 0, omittingEmptySubsequences: false)
        // All in bytes, as git compares them: a name may start with an accent, which Swift would join to the dot before it.
        var drivers: Set<Data> = []
        var hasRemote = false
        var origin: Data?
        var rewrites: [(base: Data, prefix: Data)] = []
        var mayBeBare = false
        for index in stride(from: 0, to: tokens.count - 1, by: 2) {
            let entry = tokens[index + 1].split(separator: UInt8(ascii: "\n"), maxSplits: 1, omittingEmptySubsequences: false).map { Data($0) }
            let (key, value) = (entry[0], entry.count > 1 ? entry[1] : nil)
            if key.starts(with: Data("filter.".utf8)) {
                // "filter.<name>.<setting>", up to its last dot.
                let isTheUsers = [Data("global".utf8), Data("system".utf8)].contains(Data(tokens[index]))
                if !isTheUsers, let dot = key.lastIndex(of: UInt8(ascii: ".")) { drivers.insert(key[...dot]) }
            } else if key.starts(with: Data("remote.".utf8)) {
                hasRemote = true
                if key == Data("remote.origin.url".utf8), origin == nil { origin = value }
            } else if key.starts(with: Data("url.".utf8)) {
                // "url.<base>.insteadof", where the base has dots of its own.
                rewrites.append((key.dropFirst("url.".utf8.count).dropLast(".insteadof".utf8.count), value ?? Data()))
            } else {
                mayBeBare = mayBeBare || !["false", "no", "off", "0"].contains(value.map { String(decoding: $0, as: UTF8.self).lowercased() } ?? "true")
            }
        }
        // url.<base>.insteadOf: the longest prefix that matches is replaced by its base; the first of equals wins.
        if let url = origin, let rewrite = rewrites.filter({ url.starts(with: $0.prefix) }).max(by: { $0.prefix.count < $1.prefix.count }) {
            origin = rewrite.base + url.dropFirst(rewrite.prefix.count)
        }
        let filtersOff = drivers.flatMap { driver in
            ["clean", "smudge", "process"].map { (key: driver + Data($0.utf8), value: "") }
                + [(key: driver + Data("required".utf8), value: "false")]
        }
        return (filtersOff, hasRemote, origin.map { String(decoding: $0, as: UTF8.self) }, mayBeBare)
    }

    /// Uncommitted files of one worktree; untracked files have status "?".
    public func uncommittedFiles(in worktreeURL: URL) throws -> [CommitFileSnapshot] {
        try uncommittedFiles(in: worktreeURL, filtersOff: filtersOff(in: worktreeURL))
    }

    private func uncommittedFiles(in worktreeURL: URL, filtersOff: GitConfig) throws -> [CommitFileSnapshot] {
        // A submodule's own worktree is not looked into: its config and filters are its own.
        let result = try git.run(in: worktreeURL, [
            "status", "--porcelain=v1", "--untracked-files=all", "--ignore-submodules=dirty", "-z"
        ], config: filtersOff)
        guard result.status == 0 else {
            throw NSError(
                domain: "GitSight.RepositoryInspector",
                code: Int(result.status),
                userInfo: [NSLocalizedDescriptionKey: result.standardError]
            )
        }
        var files: [CommitFileSnapshot] = []
        var skipOriginalPath = false
        for record in result.standardOutput.split(separator: 0) {
            if skipOriginalPath {
                skipOriginalPath = false
                continue
            }
            let code = String(decoding: record.prefix(2), as: UTF8.self)
            skipOriginalPath = code.contains("R") || code.contains("C")
            files.append(CommitFileSnapshot(
                status: code == "??" ? "?" : String(code.first { $0 != " " } ?? "M"),
                path: String(decoding: record.dropFirst(3), as: UTF8.self)
            ))
        }
        return files
    }

    /// How many commits a history reads at first and adds each time the user scrolls to its end.
    public static let historyPage = 300

    /// Commits `git log` reaches from `revisions`, newest first by commit date and children before parents, at most
    /// `limit` of them. By date, a branch that merged main stays beside it; listed whole, it left a line open for each merge.
    /// Boundary commits mark where the range starts, e.g. what the server already has.
    public func history(in repositoryURL: URL, revisions: [String], limit: Int = historyPage) throws -> [CommitSnapshot] {
        let format = "%m%x00%H%x00%h%x00%s%x00%an%x00%cI%x00%P%x00%D%x00"
        // "--" keeps a file named like a revision, e.g. HEAD, from making git log ambiguous.
        let output = try git.output(in: repositoryURL, [
            "log", "--date-order", "--boundary", "--decorate=full", "-n", String(limit), "--date=iso-strict", "--pretty=format:\(format)"
        ] + revisions.map { Self.revisionOptions.contains($0) ? $0 : try Self.revision($0) } + ["--"])
        var commits = try Self.records(output, fields: 8).map { fields in
            let parents = fields[6].split(separator: " ").map(String.init)
            guard ([fields[1]] + parents).allSatisfy(Self.isHash), let date = Self.date(from: fields[5]) else {
                throw Self.parseError(fields.joined(separator: " "))
            }
            return CommitSnapshot(
                fullHash: fields[1],
                shortHash: fields[2],
                subject: fields[3],
                author: fields[4],
                date: date,
                parents: parents,
                refs: Self.refs(fields[7]),
                isBoundary: fields[0] == "-"
            )
        }
        // At the limit git marks the cut-off parents as boundary too, so a boundary no longer means "the server has it".
        if commits.count(where: { !$0.isBoundary }) >= limit {
            commits.removeAll(where: \.isBoundary)
        }
        return commits
    }

    /// A commit's whole message; the history has only its first line.
    public func message(of commit: CommitSnapshot, in repositoryURL: URL) throws -> String {
        try git.output(in: repositoryURL, ["log", "-1", "--format=%B", Self.revision(commit.fullHash), "--"]).trimmingCharacters(in: .newlines)
    }

    /// The whole history behind `tips`, with commits that no remote branch holds marked.
    public func history(of tips: [String], in repositoryURL: URL, limit: Int = historyPage) throws -> [CommitSnapshot] {
        try marked(history(in: repositoryURL, revisions: tips, limit: limit), tips: tips, in: repositoryURL)
    }

    /// Marks the commits reachable from `tips` that no remote branch holds.
    private func marked(_ history: [CommitSnapshot], tips: [String], in repositoryURL: URL) throws -> [CommitSnapshot] {
        // Without a remote nothing could be pushed, so marking every commit would say nothing.
        guard try !git.output(in: repositoryURL, ["remote"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return history
        }
        let unpushed = Set(try git.output(in: repositoryURL, ["rev-list"] + tips + ["--not", "--remotes", "--"]).split(separator: "\n").map(String.init))
        var commits = history
        for index in commits.indices where unpushed.contains(commits[index].fullHash) {
            commits[index].isUnpushed = true
        }
        return commits
    }

    /// Every branch, remote branch and tag, and linked worktrees on no branch, as one graph. Without `everyBranch`,
    /// only the branches checked out in worktrees, their copies on the server and `base`, as VS Code's graph shows a repository.
    public func repositoryHistory(in repositoryURL: URL, everyBranch: Bool = true, base: String? = nil, limit: Int = historyPage) throws -> [CommitSnapshot] {
        // Linked worktrees on no branch hold commits no ref reaches, often an agent's.
        // The first entry is the main worktree, whose HEAD the history reads anyway, or a bare repository.
        // A worktree folder deleted or emptied by hand is skipped, as inspect skips it.
        let entries = try worktreeEntries(in: repositoryURL)
        let detached = entries.dropFirst().compactMap { entry in
            entry.branch == nil && Self.isCheckedOut(entry.path)
                ? entry.head.map { (name: entry.path.lastPathComponent, head: $0) } : nil
        }
        // An orphan branch with no commits yet leaves HEAD pointing nowhere, and naming it would fail the log.
        let head = try git.optionalOutput(in: repositoryURL, ["rev-parse", "--verify", "--quiet", "HEAD"]) == nil ? [] : ["HEAD"]
        // The commit each stash was made on, its first parent, stays in the graph after its branch is deleted.
        // git log reads the stash list in a bare repository too, where git stash refuses; no stash prints nothing.
        let stashBases = try git.output(in: repositoryURL, ["log", "--walk-reflogs", "--ignore-missing", "--format=%P", "refs/stash", "--"])
            .split(separator: "\n").compactMap { $0.split(separator: " ").first.map(String.init) }
        let tips: [String]
        let others: [String]
        if everyBranch {
            tips = ["--branches"] + head + detached.map(\.head) + stashBases
            others = ["--remotes", "--tags"]
        } else {
            // The main worktree's branch, or a bare repository's HEAD, and the branches linked worktrees have checked out.
            let checkedOut = entries.enumerated().compactMap { index, entry in
                index == 0 || Self.isCheckedOut(entry.path) ? entry.branch.map { "refs/heads/\($0)" } : nil
            }
            // for-each-ref lists only branches that exist: one started with --orphan has no commits yet.
            let listed = checkedOut.isEmpty ? "" : try git.output(in: repositoryURL, ["for-each-ref", "--format=%(refname)%00%(upstream)%00"] + checkedOut)
            let branches = try Self.records(listed, fields: 2)
            // The fetch rule in the config names an upstream, and may give it any name, an expression too.
            let lines = branches.map { $0[1] }.filter(Self.isRefName) + (base.map { [$0] } ?? [])
            // An upstream deleted on the server names nothing; git skips it rather than fail. A line on this Mac,
            // a local base or upstream, is a tip too, so its commits the server lacks are marked.
            tips = head + branches.map { $0[0] } + detached.map(\.head) + stashBases
                + ["--ignore-missing"] + lines.filter { $0.after("refs/heads/") != nil }
            others = lines.filter { $0.after("refs/heads/") == nil }
        }
        var commits = try marked(history(in: repositoryURL, revisions: tips + others, limit: limit), tips: tips, in: repositoryURL)
        for (name, head) in detached {
            if let index = commits.firstIndex(where: { $0.fullHash == head }) {
                commits[index].refs.append(CommitRef(kind: .worktree, name: name))
            }
        }
        return commits
    }

    /// Reads %D written with --decorate=full, e.g. "HEAD -> refs/heads/main, refs/remotes/origin/main, tag: refs/tags/v1".
    static func refs(_ decoration: String) -> [CommitRef] {
        // Entries are separated by ", "; a ref name may contain a comma but never a space.
        decoration.components(separatedBy: ", ").compactMap { part in
            let current = part.after("HEAD -> ")
            let name = current ?? part.after("tag: ") ?? part
            if name == "HEAD" { return CommitRef(kind: .head, name: name, isHead: true) }
            for (prefix, kind) in [("refs/heads/", CommitRef.Kind.branch), ("refs/remotes/", .remoteBranch), ("refs/tags/", .tag)] {
                guard let short = name.after(prefix) else { continue }
                // origin/HEAD only repeats which branch the server calls default.
                if kind == .remoteBranch, short.before("/HEAD") != nil { return nil }
                return CommitRef(kind: kind, name: short, isHead: current != nil)
            }
            // Other refs, such as refs/stash, are not branches.
            return nil
        }
    }

    private func nameStatus(in repositoryURL: URL, _ arguments: [String]) throws -> [CommitFileSnapshot] {
        let result = try git.run(in: repositoryURL, arguments)
        guard result.status == 0 else {
            throw NSError(
                domain: "GitSight.RepositoryInspector",
                code: Int(result.status),
                userInfo: [NSLocalizedDescriptionKey: result.standardError]
            )
        }
        let fields = result.standardOutput.split(separator: 0)
        var files: [CommitFileSnapshot] = []
        var index = 0
        while index + 1 < fields.count {
            files.append(CommitFileSnapshot(
                status: String(decoding: fields[index], as: UTF8.self),
                path: String(decoding: fields[index + 1], as: UTF8.self)
            ))
            index += 2
        }
        return files
    }

    /// At most three of a scan's status calls run at once. Each reads every file of a worktree, and more at a
    /// time only fight over the disk: a full scan took a sixth longer and twice the system's CPU. A status
    /// that waits over a second runs anyway, so one stuck on a network drive does not hold up the rest.
    /// The files of a worktree the user opens are read at once, without a turn.
    private static let statusTurns = DispatchSemaphore(value: 3)

    private func dirtyFiles(in repositoryURL: URL, filtersOff: GitConfig) throws -> (count: Int, modifiedAt: Date?) {
        let files: [CommitFileSnapshot]
        do {
            let turn = Self.statusTurns.wait(timeout: .now() + 1) == .success
            defer { if turn { Self.statusTurns.signal() } }
            files = try uncommittedFiles(in: repositoryURL, filtersOff: filtersOff)
        }
        var modifiedAt: Date?
        for file in files {
            // A deleted file has no date of its own; deleting it updated its directory.
            let fileURL = repositoryURL.appendingPathComponent(file.path)
            let attributes = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))
                ?? (try? FileManager.default.attributesOfItem(atPath: fileURL.deletingLastPathComponent().path))
            if let date = attributes?[.modificationDate] as? Date {
                modifiedAt = max(modifiedAt ?? date, date)
            }
        }
        return (files.count, modifiedAt)
    }

    /// The main worktree on a branch with no linked worktrees is all `worktree list` would print, so it is
    /// put together here, as git does: the real path of .git, less "/.git". Anything else asks git.
    private func worktreeEntries(
        in repositoryURL: URL, head: (name: String, commit: String)?, config: (filtersOff: GitConfig, hasRemote: Bool, origin: String?, mayBeBare: Bool)
    ) throws -> [(path: URL, head: String?, branch: String?, isBare: Bool)] {
        let gitURL = repositoryURL.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        if let head, !config.mayBeBare,
           FileManager.default.fileExists(atPath: gitURL.path, isDirectory: &isDirectory), isDirectory.boolValue,
           (try? FileManager.default.contentsOfDirectory(atPath: gitURL.appendingPathComponent("worktrees").path))?.isEmpty ?? true,
           let real = realpath(gitURL.path, nil) {
            defer { free(real) }
            let path = String(cString: real)
            return [(URL(fileURLWithPath: path.before("/.git") ?? path, isDirectory: true), head.commit, head.name, false)]
        }
        return try worktreeEntries(in: repositoryURL)
    }

    private func worktreeEntries(in repositoryURL: URL) throws -> [(path: URL, head: String?, branch: String?, isBare: Bool)] {
        // With -z each line ends in NUL, so a path with a newline is read whole. -z came in git 2.36, and macOS 14's
        // Command Line Tools ship 2.39 or newer; where it fails, the inspection fails rather than guess at lines.
        let lines = try git.output(in: repositoryURL, ["worktree", "list", "--porcelain", "-z"])
            .split(separator: "\0", omittingEmptySubsequences: false)
        var entries: [(path: URL, head: String?, branch: String?, isBare: Bool)] = []
        var path: String?
        var head: String?
        var branch: String?
        var isBare = false
        // An empty line ends each worktree.
        for line in lines + [""] {
            if line.isEmpty {
                if let path { entries.append((URL(fileURLWithPath: path, isDirectory: true), head, branch, isBare)) }
                (path, head, branch, isBare) = (nil, nil, nil, false)
            } else if let listed = line.after("worktree ") {
                path = listed
            } else if let hash = line.after("HEAD ") {
                guard Self.isHash(hash) else { throw Self.parseError(String(line)) }
                head = hash
            } else if let name = line.after("branch refs/heads/") {
                branch = name
            } else if line == "bare" {
                isBare = true
            }
        }
        return entries
    }

    /// Whether a worktree git still lists is a checkout: its folder holds its .git. A folder deleted or emptied
    /// by hand is not; git status there fails, or worse, reads whatever repository encloses the folder.
    private static func isCheckedOut(_ path: URL) -> Bool {
        FileManager.default.fileExists(atPath: path.appendingPathComponent(".git").path)
    }

    private func worktrees(
        _ entries: [(path: URL, head: String?, branch: String?, isBare: Bool)],
        in repositoryURL: URL,
        branches: [BranchSnapshot],
        filtersOff: GitConfig
    ) throws -> [WorktreeSnapshot] {
        // A bare repository is listed first but has no files; its linked worktrees are not main.
        let present = entries.enumerated().filter { _, entry in !entry.isBare && Self.isCheckedOut(entry.path) }
        let branchDates = Dictionary(branches.map { (GitName($0.name), $0.lastCommitDate) }) { first, _ in first }
        // A worktree on a branch was last active at the branch's last commit; one call dates every other HEAD.
        let undated = present.compactMap { _, entry -> String? in
            guard let head = entry.head, head.contains(where: { $0 != "0" }), entry.branch.flatMap({ branchDates[GitName($0)] ?? nil }) == nil else { return nil }
            return head
        }
        var headDates: [String: Date] = [:]
        if !undated.isEmpty {
            for line in try git.output(in: repositoryURL, ["show", "-s", "--format=%H%x1F%cI"] + undated + ["--"]).split(separator: "\n") {
                let fields = line.split(separator: "\u{1F}")
                if fields.count == 2 { headDates[String(fields[0])] = Self.date(from: String(fields[1])) }
            }
        }
        let readPath = GitName(repositoryURL.resolvingSymlinksInPath().path)
        return try present.map { index, entry in
            var detachedCommits = 0
            if entry.branch == nil, let head = entry.head, head.contains(where: { $0 != "0" }) {
                detachedCommits = try Self.count(git.output(in: repositoryURL, [
                    "rev-list", "--count", head, "--not", "--remotes", "--branches", "--tags", "--"
                ]))
            }
            // Each worktree may have config of its own; only that of the folder the repository was read from is known.
            let isRead = GitName(entry.path.resolvingSymlinksInPath().path) == readPath
            let dirty = try dirtyFiles(in: entry.path, filtersOff: isRead ? filtersOff : self.filtersOff(in: entry.path))
            return WorktreeSnapshot(
                path: entry.path,
                name: entry.path.lastPathComponent,
                branch: entry.branch,
                isMain: index == 0,
                dirtyFileCount: dirty.count,
                dirtyModifiedAt: dirty.modifiedAt,
                lastActivity: entry.branch.flatMap { branchDates[GitName($0)] ?? nil } ?? entry.head.flatMap { headDates[$0] },
                behind: entry.branch.flatMap { branches.named($0) }?.behind ?? 0,
                unpushedCommits: detachedCommits,
                // A branch with no commits yet is listed at a hash of zeros.
                head: entry.head.flatMap { $0.contains { $0 != "0" } ? $0 : nil }
            )
        }
    }

    /// Local branches, the branch work is merged into, whether there is a stash, and the branch HEAD names,
    /// from one for-each-ref. Each branch reads: name, commit, symref, HEAD mark, upstream, date, track,
    /// upstream's full name.
    private func refs(in repositoryURL: URL) throws -> (branches: [[String]], lines: [Base], hasStash: Bool, head: (name: String, commit: String)?, serverDefault: String?) {
        // Of remote branches only those a base can be: a repository may hold thousands.
        let remoteRefs = ["upstream", "origin"].flatMap { remote in
            (["HEAD", "main", "master"] + Self.integrationNames).map { "refs/remotes/\(remote)/\($0)" }
        }
        let format = "%(refname)%00%(objectname)%00%(symref)%00%(HEAD)%00%(upstream:short)%00%(committerdate:iso-strict)%00%(upstream:track)%00%(upstream)%00"
        let output = try git.output(in: repositoryURL, ["for-each-ref", "--sort=refname", "--format=\(format)", "refs/heads", "refs/stash"] + remoteRefs)
        let records = try Self.records(output, fields: 8)
        let listed = Dictionary(records.map { ($0[0], $0) }) { first, _ in first }
        // The server's default branch as the clone recorded it, else its main or master, else a local main
        // or master. A fork's work lands in the repository it was forked from, so upstream goes before origin.
        var bases: [(ref: String, commit: String)] = []
        for remote in ["upstream", "origin"] {
            // for-each-ref leaves out a HEAD that points at no ref. One written by hand may point anywhere.
            if let head = listed["refs/remotes/\(remote)/HEAD"], Self.isRefName(head[2]) { bases.append((head[2], head[1])) }
            bases += ["main", "master"].compactMap { listed["refs/remotes/\(remote)/\($0)"].map { ($0[0], $0[1]) } }
        }
        bases += ["main", "master"].compactMap { listed["refs/heads/\($0)"].map { ($0[0], $0[1]) } }
        // Pull requests may land in an integration branch on the same server, which the default branch takes at a release.
        if let first = bases.first, let remote = ["upstream", "origin"].first(where: { first.ref.after("refs/remotes/\($0)/") != nil }) {
            // A server whose HEAD is develop, as git-flow sets it, still releases from main; develop stays a candidate.
            let onLine = Self.integrationNames.contains { first.ref == "refs/remotes/\(remote)/\($0)" }
            let release = onLine ? ["main", "master"].compactMap({ listed["refs/remotes/\(remote)/\($0)"].map { ($0[0], $0[1]) } }).first : nil
            bases = [release ?? first] + Self.integrationNames.compactMap { listed["refs/remotes/\(remote)/\($0)"].map { ($0[0], $0[1]) } }
        } else {
            bases = Array(bases.prefix(1))
        }
        let lines = bases.map { base in
            // refs/heads/<name> or refs/remotes/<remote>/<name>; the name may have slashes of its own.
            let steps = base.ref.steps
            let name = steps.dropFirst(min(base.ref.after("refs/heads/") == nil ? 3 : 2, steps.count - 1)).joined(separator: "/")
            return Base(ref: base.ref, name: name, commit: base.commit)
        }
        let branches = records.filter { $0[0].after("refs/heads/") != nil }
        let head = branches.first { $0[3] == "*" }.flatMap { record in record[0].after("refs/heads/").map { (name: $0, commit: record[1]) } }
        // The branch the server's HEAD names, by its name on the server.
        let serverDefault = ["upstream", "origin"].lazy.compactMap { remote in
            listed["refs/remotes/\(remote)/HEAD"].flatMap { $0[2].after("refs/remotes/\(remote)/") }
        }.first
        return (branches, lines, listed["refs/stash"] != nil, head, serverDefault)
    }

    private static let integrationNames = ["develop", "dev", "staging"]

    /// The line work lands in. Pull requests may land in another line than the default branch, which takes them
    /// at a release. A branch was started from a line when it holds the line's own first-parent commits, those
    /// the other line lacks; a line that only tries work out takes features in as second parents and started none.
    /// The base is the line more of the pushed branches were started from than from the default branch.
    private func base(of lines: [Base], voters: [GitName], in repositoryURL: URL) throws -> Base? {
        guard let first = lines.first, !voters.isEmpty else { return lines.first }
        func started(from line: Base, not other: Base) throws -> Int {
            // Holding any commit of the line's own first-parent chain means holding the oldest one.
            let chain = try git.output(in: repositoryURL, ["rev-list", "--first-parent", "--reverse", line.ref, "--not", other.ref, "--"])
            guard let oldest = chain.split(separator: "\n").first else { return 0 }
            let holders = try branches("--contains=\(oldest)", in: repositoryURL)
            return voters.count(where: holders.contains)
        }
        var base = first
        var most = 0
        var seen: Set<String> = [first.commit]
        for line in lines.dropFirst() where seen.insert(line.commit).inserted {
            let votes = try started(from: line, not: first)
            if votes > most, try votes > started(from: first, not: line) { (base, most) = (line, votes) }
        }
        return base
    }

    /// The full names of the local branches that `condition` holds for.
    private func branches(_ condition: String, in repositoryURL: URL) throws -> Set<GitName> {
        Set(try git.output(in: repositoryURL, ["for-each-ref", condition, "--format=%(refname)", "refs/heads"]).split(separator: "\n").map { GitName($0) })
    }

    private struct Base {
        let ref: String
        let name: String
        let commit: String
    }

    private func branches(
        _ records: [[String]], in repositoryURL: URL, hasRemote: Bool, checkedOut: Set<GitName>, lines: [Base], serverDefault: String?
    ) throws -> (branches: [BranchSnapshot], base: Base?) {
        // A branch level with or behind its upstream on a remote has no commits only here.
        let synced = records.map { $0[7].after("refs/remotes/") != nil && $0[6] != "[gone]" && !$0[6].contains("ahead") }
        let unpushed = hasRemote && synced.contains(false) ? try unpushedCounts(in: repositoryURL) : nil
        let unpushedCounts = try zip(records, synced).map { fields, synced in
            synced ? 0 : try unpushed?(fields[1]) ?? Self.count(git.output(in: repositoryURL, ["rev-list", "--count", fields[0], "--not", "--remotes", "--"]))
        }
        // Branches named like a line take no part in choosing the base: one of them may be that line.
        let named = records.map { fields in lines.contains { GitName(fields[0]) == GitName("refs/heads/\($0.name)") } }
        let voters = records.indices.filter { !named[$0] && unpushedCounts[$0] == 0 }.map { GitName(records[$0][0]) }
        let base = try self.base(of: lines, voters: voters, in: repositoryURL)
        // The local branch of the base's name is the base itself, and the default branch's is the release line.
        // Not every branch tracking them is: one started from origin/main tracks origin/main too.
        // The local branch of the server's default is the repository's own line too, whichever line is the base.
        let isBase = records.map { fields in
            [lines.first?.name, base?.name, serverDefault].contains { $0.map { GitName(fields[0]) == GitName("refs/heads/\($0)") } ?? false }
        }
        // Work on no remote is counted as such; only work the server has is checked against the base.
        let checked = records.indices.map { !isBase[$0] && unpushedCounts[$0] == 0 }
        let candidates = checked.contains(true) ? base : nil
        let ahead = try candidates.flatMap { try commitsAhead(of: $0.commit, in: repositoryURL) }
        // Work the default branch took is done, though the base may not have it yet: a hotfix before develop takes it in.
        let landed = try candidates.flatMap { base in
            try lines.first.flatMap { first in
                first.ref == base.ref ? nil : try branches("--merged=\(first.ref)", in: repositoryURL)
            }
        } ?? []
        // An older git lists the branches the base lacks anything of, and those get their commits counted one by one.
        let notMerged = try candidates.flatMap { base in
            ahead != nil ? nil : try branches("--no-merged=\(base.ref)", in: repositoryURL)
        } ?? []
        let counted = try records.indices.map { index in
            let fields = records[index]
            let (ref, name) = (fields[0], GitName(fields[0]))
            var unmerged = 0
            var merged: BranchSnapshot.Merged?
            if let base, checked[index] {
                // Commits the base lacks; a branch the first line took has none left to merge either way.
                let lacking = try ahead.map { $0[name] ?? 0 }
                    ?? (notMerged.contains(name) ? Self.count(git.output(in: repositoryURL, ["rev-list", "--count", ref, "--not", base.ref, "--"])) : 0)
                if lacking == 0 {
                    merged = .inBase
                } else if landed.contains(name), let first = lines.first {
                    merged = .inLine(first.name)
                } else {
                    unmerged = lacking
                }
            }
            return (fields: fields, name: ref.after("refs/heads/") ?? ref, unpushed: unpushedCounts[index], isBase: isBase[index], unmerged: unmerged, merged: merged)
        }
        let merges = try base.map { base in
            try self.merges(of: counted.filter { $0.unmerged > 0 }.map { (ref: $0.fields[0], commit: $0.fields[1]) }, into: base, in: repositoryURL)
        } ?? [:]
        return (counted.map { branch in
            let fields = branch.fields
            let merge = merges[GitName(fields[0])]
            return BranchSnapshot(
                name: branch.name,
                upstream: fields[4].isEmpty ? nil : fields[4],
                ahead: Self.trackCount("ahead", in: fields[6]),
                behind: Self.trackCount("behind", in: fields[6]),
                lastCommitDate: Self.date(from: fields[5]),
                hasWorktree: checkedOut.contains(GitName(branch.name)),
                unpushedCommits: branch.unpushed,
                upstreamGone: fields[6] == "[gone]",
                isBase: branch.isBase,
                unmergedCommits: merge == .squashed ? 0 : branch.unmerged,
                isUnrelated: merge == .unrelated,
                tip: fields[1],
                merged: merge == .squashed ? .sameChanges : branch.merged
            )
        }, base)
    }

    /// For each branch, the commits it holds that no remote branch does: one list of every such commit with
    /// its parents, walked from each branch's commit, instead of a rev-list per branch.
    private func unpushedCounts(in repositoryURL: URL) throws -> (String) -> Int {
        let graph = Self.graph(try git.data(in: repositoryURL, ["rev-list", "--parents", "--branches", "--not", "--remotes"]))
        return { Self.reachable(from: $0, in: graph).count }
    }

    /// The lines of rev-list --parents, "<commit> <parent>…", as each commit's parents.
    private static func graph(_ output: Data) -> [String: [String]] {
        output.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [String: [String]] in
            var graph: [String: [String]] = [:]
            // Split by byte: by Character, the lines of a long history take tens of milliseconds.
            for line in bytes.split(separator: UInt8(ascii: "\n")) {
                let commits = line.split(separator: UInt8(ascii: " ")).map { String(decoding: $0, as: UTF8.self) }
                graph[commits[0]] = Array(commits.dropFirst())
            }
            return graph
        }
    }

    /// The commits of `graph` that `tip` reaches, itself included; the walk stops at commits outside it.
    private static func reachable(from tip: String, in graph: [String: [String]]) -> Set<String> {
        var seen: Set<String> = []
        var pending = [tip]
        while let commit = pending.popLast() {
            guard let parents = graph[commit], seen.insert(commit).inserted else { continue }
            pending += parents
        }
        return seen
    }

    /// The commits each branch has that `base` lacks, which git 2.41 counts for all branches in one pass;
    /// nil from an older git, which fails the format. `base` is a commit's hash: a ref's name may hold ")%(" and
    /// more of a format, and git runs a program for some of those.
    private func commitsAhead(of base: String, in repositoryURL: URL) throws -> [GitName: Int]? {
        let result = try git.run(in: repositoryURL, ["for-each-ref", "--format=%(refname)%1F%(ahead-behind:\(base))", "refs/heads"])
        guard result.status == 0 else { return nil }
        var counts: [GitName: Int] = [:]
        for line in String(decoding: result.standardOutput, as: UTF8.self).split(separator: "\n") {
            // "<ahead> <behind>", empty for a ref that names no commit, as one written by hand may.
            let fields = line.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            guard fields.count == 2 else { throw Self.parseError(String(line)) }
            if fields[1].isEmpty { continue }
            guard let count = Int(fields[1].prefix { $0 != " " }) else { throw Self.parseError(String(line)) }
            counts[GitName(fields[0])] = count
        }
        return counts
    }

    private enum Merge { case open, squashed, unrelated }

    /// Merge checks already made, by repository, branch commit and base commit. What one commit holds of
    /// another never changes, so an answer stands until either branch moves.
    private final class KnownMerges: @unchecked Sendable {
        private let lock = NSLock()
        private var merges: [String: Merge] = [:]

        subscript(key: String) -> Merge? {
            get {
                lock.lock()
                defer { lock.unlock() }
                return merges[key]
            }
            set {
                lock.lock()
                defer { lock.unlock() }
                // Answers for commits long gone would pile up over weeks; starting over costs one scan's checks.
                if merges.count > 10_000 { merges.removeAll() }
                merges[key] = newValue
            }
        }
    }

    private static let knownMerges = KnownMerges()

    /// For branches with commits the base lacks: whether each is in the base after all, as after a squash
    /// merge, or has no history in common with it. Merged means every file the branch changed or deleted
    /// since it left the base read, after some commit of the base's own line since, as the branch left it.
    /// Only reads, unlike a trial merge, which writes objects. A branch that touched over a thousand files,
    /// or one git cannot compare, as in a partial clone missing the trees, is left as not merged.
    private func merges(of candidates: [(ref: String, commit: String)], into base: Base, in repositoryURL: URL) throws -> [GitName: Merge] {
        var merges: [GitName: Merge] = [:]
        var pending: [(ref: String, key: String, commit: String, mergeBase: String, held: [GitName: String], wanted: [GitName: String], paths: Set<GitName>)] = []
        func settle(_ ref: String, _ key: String, _ merge: Merge) {
            merges[GitName(ref)] = merge
            Self.knownMerges[key] = merge
        }
        for (ref, commit) in candidates {
            let key = "\(repositoryURL.path)\0\(commit)\0\(base.commit)"
            if let known = Self.knownMerges[key] {
                merges[GitName(ref)] = known
                continue
            }
            guard let output = try git.optionalOutput(in: repositoryURL, ["merge-base", base.commit, commit]) else {
                // Not kept: a shallow clone, once deepened, may find the history in common with no commit moved.
                merges[GitName(ref)] = .unrelated
                continue
            }
            let mergeBase = output.trimmingCharacters(in: .whitespacesAndNewlines)
            // Each file as the branch found it and as it left it: a deleted file is in held only, a new one in wanted only.
            let changed = try git.run(in: repositoryURL, ["diff-tree", "-r", "--raw", "--no-abbrev", "--no-renames", "-z", mergeBase, commit, "--"])
            guard changed.status == 0 else { continue }
            let changes = Self.rawCommits(changed.standardOutput)[0].changes
            var held: [GitName: String] = [:]
            var wanted: [GitName: String] = [:]
            for change in changes {
                held[change.path] = change.before
                wanted[change.path] = change.after
            }
            let paths = Set(changes.map(\.path))
            if paths.isEmpty {
                settle(ref, key, .squashed)
            } else if mergeBase == base.commit || paths.count > 1000 {
                // Nothing reached the base since the branch left it, or the branch is too big to compare.
                settle(ref, key, .open)
            } else {
                pending.append((ref, key, commit, mergeBase, held, wanted, paths))
            }
        }
        guard !pending.isEmpty else { return merges }

        // One walk of the base's own line serves every branch, from the oldest point any of them left it.
        // git log lists every change faster than it matches a thousand paths.
        let mergeBases = Array(Set(pending.map(\.mergeBase)))
        let oldest = mergeBases.count == 1
            ? mergeBases[0]
            : try git.optionalOutput(in: repositoryURL, ["merge-base", "--octopus"] + mergeBases)?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Every commit since, side branches too: a branch that left a side branch merged in later holds part of the line.
        let graph = try oldest.map { Self.graph(try git.data(in: repositoryURL, ["rev-list", "--parents", "-n", "100000", base.commit, "--not", $0, "--"])) }
        var length = 0
        var next = graph.map { _ in base.commit }
        while let commit = next, let parents = graph?[commit] {
            length += 1
            next = parents.first
        }
        var line: [(commit: String, parent: String?, changes: [Change])]?
        // A line too long to list whole is read per branch, for its files only.
        if let oldest, let graph, graph.count < 100_000, length <= 5000 {
            let walk = try git.run(in: repositoryURL, [
                "log", "--first-parent", "--diff-merges=first-parent", "--reverse", "--raw", "--no-abbrev", "--no-renames", "-z",
                "--format=%x01%H %P", base.commit, "--not", oldest, "--"
            ])
            if walk.status == 0 {
                // Only the files some branch changed are kept.
                let kept = pending.reduce(into: Set<GitName>()) { $0.formUnion($1.paths) }
                line = Self.rawCommits(walk.standardOutput, keeping: kept).dropFirst().compactMap { commit in
                    commit.header.first.map { ($0, commit.header.dropFirst().first, commit.changes) }
                }
            }
        }
        for branch in pending {
            let merged: Bool?
            if let line, let graph {
                // The part of the line the branch's start holds comes first; the base's work since is the rest.
                let left = Self.reachable(from: branch.mergeBase, in: graph)
                let start = line.prefix { left.contains($0.commit) }.count
                // The walk ends at the base's tip only for a branch that left from the line itself; another is
                // checked at the tip as well.
                let fromLine = (start == 0 ? line.first?.parent : line[start - 1].commit) == branch.mergeBase
                let reached = Self.reaches(branch.wanted, from: branch.held, through: line[start...].map(\.changes), paths: branch.paths)
                merged = reached || fromLine ? reached : try holdsAtTip(branch.commit, paths: branch.paths, base: base.commit, in: repositoryURL)
            } else {
                merged = try isSquashed(branch.commit, held: branch.held, wanted: branch.wanted, paths: branch.paths, since: branch.mergeBase, into: base.commit, in: repositoryURL)
            }
            if let merged { settle(branch.ref, branch.key, merged ? .squashed : .open) }
        }
        return merges
    }

    /// Whether the base's tip reads every one of `paths` as `branch` does; nil when git cannot compare.
    /// A failed or cancelled call throws, so no answer is kept from it.
    private func holdsAtTip(_ branch: String, paths: Set<GitName>, base: String, in repositoryURL: URL) throws -> Bool? {
        let result = try git.run(in: repositoryURL, ["diff-tree", "--quiet", "-r", base, branch, "--"] + paths.map { Self.literal($0.text) }, config: Self.namesAsGiven)
        return result.status == 0 ? true : result.status == 1 ? false : nil
    }

    /// The check for one branch alone: the base's tip, then the base's line since the branch left it, read
    /// for the branch's files only. nil when git cannot compare.
    private func isSquashed(
        _ branch: String, held: [GitName: String], wanted: [GitName: String], paths: Set<GitName>,
        since mergeBase: String, into base: String, in repositoryURL: URL
    ) throws -> Bool? {
        guard let atTip = try holdsAtTip(branch, paths: paths, base: base, in: repositoryURL) else { return nil }
        if atTip { return true }
        // The base may have edited those files again since.
        let walk = try git.run(in: repositoryURL, [
            "log", "--first-parent", "--diff-merges=first-parent", "--reverse", "--raw", "--no-abbrev", "--no-renames", "-z",
            "--format=%x01", base, "--not", mergeBase, "--"
        ] + paths.map { Self.literal($0.text) }, config: Self.namesAsGiven)
        guard walk.status == 0 else { return nil }
        let line = Self.rawCommits(walk.standardOutput).dropFirst().map(\.changes)
        return Self.reaches(wanted, from: held, through: line, paths: paths)
    }

    /// Whether files that start as `held` read as `wanted` after one of `commits`, applied in order.
    private static func reaches(
        _ wanted: [GitName: String], from held: [GitName: String], through commits: [[Change]], paths: Set<GitName>
    ) -> Bool {
        var held = held
        var differing = paths.filter { held[$0] != wanted[$0] }
        for changes in commits {
            for change in changes where paths.contains(change.path) {
                held[change.path] = change.after
                if held[change.path] == wanted[change.path] {
                    differing.remove(change.path)
                } else {
                    differing.insert(change.path)
                }
            }
            if differing.isEmpty { return true }
        }
        return false
    }

    /// A file before and after a change, as its mode and blob: making a script executable changes it too.
    private typealias Change = (before: String?, after: String?, path: GitName)

    /// `--raw -z` output in commits, where the format starts each with \u{1}, then its hash and parents;
    /// changes before any such start come first, under no header. A change is ":<old mode> <new mode>
    /// <old blob> <new blob> <status>", then the path. A blob of zeros, as on the missing side of an added
    /// or deleted file, reads as nil. With `kept`, changes to other paths are left out.
    private static func rawCommits(_ output: Data, keeping kept: Set<GitName>? = nil) -> [(header: [String], changes: [Change])] {
        output.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [(header: [String], changes: [Change])] in
            var commits: [(header: [String], changes: [Change])] = [([], [])]
            func text(_ field: Slice<UnsafeRawBufferPointer>) -> String { String(decoding: field, as: UTF8.self) }
            var change: Slice<UnsafeRawBufferPointer>?
            // Split by byte: by Character, the megabytes a long walk prints take a tenth of a second.
            for token in bytes.split(separator: 0, omittingEmptySubsequences: false) {
                if let fields = change.map({ $0.split(separator: UInt8(ascii: " ")) }) {
                    change = nil
                    let path = GitName(text(token))
                    guard fields.count == 5, kept?.contains(path) ?? true else { continue }
                    let file = { (mode: Slice<UnsafeRawBufferPointer>, blob: Slice<UnsafeRawBufferPointer>) in
                        blob.allSatisfy { $0 == UInt8(ascii: "0") } ? nil : text(mode) + " " + text(blob)
                    }
                    commits[commits.count - 1].changes.append((file(fields[0].dropFirst(), fields[2]), file(fields[1], fields[3]), path))
                    continue
                }
                let token = token.drop { $0 == UInt8(ascii: "\n") }
                if token.first == 1 {
                    commits.append((token.dropFirst().split(separator: UInt8(ascii: " ")).map(text), []))
                } else if token.first == UInt8(ascii: ":") {
                    // Its path is the next field, whatever it holds.
                    change = token
                }
            }
            return commits
        }
    }

    private static func count(_ output: String) throws -> Int {
        guard let value = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw parseError(output) }
        return value
    }

    /// Reads one count from `%(upstream:track)`, e.g. "[ahead 2, behind 3]".
    private static func trackCount(_ word: String, in track: String) -> Int {
        guard let range = track.range(of: "\(word) ") else { return 0 }
        return Int(track[range.upperBound...].prefix { $0.isNumber }) ?? 0
    }

    private func stashes(in repositoryURL: URL) throws -> [StashSnapshot] {
        // Each stash comes with the tracked files it holds against the commit it was made on, as `git stash show` lists them.
        let output = try git.output(in: repositoryURL, [
            "stash", "list", "--diff-merges=first-parent", "--no-renames", "--name-only", "-z",
            "--pretty=format:%gd%x00%H%x00%gs%x00%cI%x00%P%x00"
        ])
        // `git stash store` can list one stash twice; the newest entry stands for it.
        var seen: Set<String> = []
        let listed = try Self.nameOnlyRecords(output, fields: 5).filter { seen.insert($0.fields[1]).inserted }.map { record in
            let fields = record.fields
            guard let date = Self.date(from: fields[3]) else { throw Self.parseError(fields.joined(separator: " ")) }
            // The first parent is the commit the stash was made on.
            return (fields: fields, date: date, parents: fields[4].split(separator: " ").map(String.init), paths: record.paths)
        }
        // The untracked files a `git stash -u` saved are a commit of their own, its third parent. One read covers
        // a thousand of them, so the arguments stay far below the system's limit however many stashes there are.
        let untrackedCommits = listed.compactMap { $0.parents.count > 2 ? $0.parents[2] : nil }
        var untracked: [String: Int] = [:]
        for start in stride(from: 0, to: untrackedCommits.count, by: 1000) {
            let output = try git.output(in: repositoryURL, [
                "log", "--no-walk=unsorted", "--root", "--no-renames", "--name-only", "-z", "--pretty=format:%H%x00"
            ] + untrackedCommits[start..<min(start + 1000, untrackedCommits.count)] + ["--"])
            for record in try Self.nameOnlyRecords(output, fields: 1) {
                untracked[record.fields[0]] = record.paths
            }
        }
        return listed.map { stash in
            let (fields, parents) = (stash.fields, stash.parents)
            let files = stash.paths + (parents.count > 2 ? untracked[parents[2]] ?? 0 : 0)
            return StashSnapshot(name: fields[0], hash: fields[1], message: fields[2], date: stash.date, base: parents.first, fileCount: files)
        }
    }

    /// Reads `--name-only -z --pretty=format:` output whose header is `fields` values, each ending in NUL: then
    /// each path ends in NUL, and an empty field ends the commit. Split on NUL alone, which no path or message holds.
    private static func nameOnlyRecords(_ output: String, fields count: Int) throws -> [(fields: [String], paths: Int)] {
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false)[...]
        var records: [(fields: [String], paths: Int)] = []
        while let first = tokens.first, !(first.isEmpty && tokens.count == 1) {
            guard tokens.count >= count else { throw parseError(tokens.joined(separator: " ")) }
            let fields = tokens.prefix(count).map(String.init)
            tokens = tokens.dropFirst(count)
            var paths = 0
            while let token = tokens.popFirst(), !token.isEmpty { paths += 1 }
            records.append((fields, paths))
        }
        return records
    }

    /// The page of a remote: its host and path, as git reads them. nil for a folder or anything else with no server.
    private func webURL(from remote: String) -> URL? {
        let remote = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        var page = URLComponents()
        // Marks are found by byte: Swift joins an accent to the one before it.
        if remote.range(of: "://", options: .literal) != nil {
            guard let components = URLComponents(string: remote), let scheme = components.scheme?.lowercased(), components.host?.isEmpty == false else { return nil }
            switch scheme {
            case "http", "https":
                page = components
                page.user = nil
                page.password = nil
            case "ssh":
                page.scheme = "https"
                page.host = components.host
            default: return nil
            }
            // Kept as written: an escaped "?" is a part of the path, and a plain one would end it.
            page.percentEncodedPath = Self.removingGitSuffix(components.percentEncodedPath)
            return page.url
        }
        // "[user@]host:path". With a slash before the colon it is a folder, and one letter there is a Windows drive.
        guard let colon = remote.utf8.firstIndex(of: UInt8(ascii: ":")) else { return nil }
        let server = remote.utf8[..<colon]
        let host = server.lastIndex(of: UInt8(ascii: "@")).map { server[server.index(after: $0)...] } ?? server
        let path = remote.utf8[colon...].dropFirst().drop { $0 == UInt8(ascii: "/") }
        guard !server.contains(UInt8(ascii: "/")), host.count > 1, !path.isEmpty else { return nil }
        page.scheme = "https"
        page.host = String(decoding: host, as: UTF8.self)
        page.path = "/" + Self.removingGitSuffix(String(decoding: path, as: UTF8.self))
        return page.url
    }

    private static func removingGitSuffix(_ path: String) -> String {
        path.before(".git") ?? path
    }

    /// Reads output printed as `count` values to a record, each ending in NUL, and a newline between records.
    /// Commit text and config values may hold any other byte, so nothing else separates them.
    private static func records(_ output: String, fields count: Int) throws -> [[String]] {
        let values = output.split(separator: "\0", omittingEmptySubsequences: false).dropLast()
        guard values.count.isMultiple(of: count) else { throw parseError(output) }
        return stride(from: values.startIndex, to: values.endIndex, by: count).map { start in
            var fields = values[start..<(start + count)].map(String.init)
            if fields[0].hasPrefix("\n") { fields[0].removeFirst() }
            return fields
        }
    }

    /// What `history` takes besides revisions.
    private static let revisionOptions: Set = ["--all", "--branches", "--remotes", "--tags", "--not", "--ignore-missing"]

    /// A hash, ref or stash as an argument of git. git reads one that starts with a dash as an option, and
    /// `--output=<path>` writes a file, so such a name goes no further. Nor does a ref with an expression in it.
    private static func revision(_ name: String) throws -> String {
        guard let first = name.utf8.first, first != UInt8(ascii: "-"), name.after("refs/") == nil || isRefName(name) else { throw parseError(name) }
        return name
    }

    /// Whether git allows a ref of this name, by the rules of git check-ref-format. What it forbids is what gives a
    /// revision another meaning, as in `refs/heads/main~1`.
    private static func isRefName(_ name: String) -> Bool {
        let steps = name.steps
        return steps.count > 1 && steps[0] == "refs"
            && steps.allSatisfy { !$0.isEmpty && $0.after(".") == nil && $0.before(".lock") == nil }
            // Literally, or an accent after the dots would hide them.
            && name.before(".") == nil && ["..", "@{"].allSatisfy { name.range(of: $0, options: .literal) == nil }
            && name.unicodeScalars.allSatisfy { $0.value > 32 && $0.value != 127 && !"~^:?*[\\".unicodeScalars.contains($0) }
    }

    /// Whether `text` is a commit's full hash, SHA-1 or SHA-256.
    private static func isHash(_ text: String) -> Bool {
        [40, 64].contains(text.utf8.count) && text.utf8.allSatisfy { $0 < 128 && Character(UnicodeScalar($0)).isHexDigit }
    }

    private static func date(from string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func parseError(_ record: String) -> NSError {
        NSError(domain: "GitSight.RepositoryInspector", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Unexpected git output: \(record)"
        ])
    }
}
