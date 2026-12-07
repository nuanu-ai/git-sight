import Foundation
import GitSightCore

/// Pull requests come from the GitHub CLI. These tests put a stand-in for gh in its place: a script that
/// writes down the arguments it was given and prints an answer in gh's own JSON.
enum PullRequestIntegrationTests {
    /// Each branch shows its open pull request, a draft included, before any merged or closed one, even one a bot
    /// touched later; then the last updated, and of two updated together, the later one. Only pull requests from
    /// the owner of the remote the branch tracks count: a stranger's fork may have a branch with the same name.
    /// GitHub logins ignore case.
    static func testEachBranchGetsItsOpenElseNewestPullRequest() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let gh = try fakeGH(in: root, answer: list([
            entry(12, branch: "feature/a", state: "MERGED", updated: "2026-11-05T09:00:00Z"),
            entry(10, branch: "feature/a", updated: "2026-11-01T09:00:00Z"),
            entry(16, branch: "wip", state: "CLOSED", updated: "2026-11-06T09:00:00Z"),
            entry(17, branch: "wip", draft: true, updated: "2026-11-02T09:00:00Z"),
            entry(15, branch: "old-work", state: "MERGED", updated: "2026-11-04T09:00:00Z"),
            entry(14, branch: "old-work", state: "CLOSED", updated: "2026-11-01T09:00:00Z"),
            entry(11, branch: "feature/b", updated: "2026-11-03T09:00:00Z"),
            entry(13, branch: "feature/b", updated: "2026-11-03T09:00:00Z"),
            entry(20, branch: "main", owner: "stranger", updated: "2026-11-06T09:00:00Z"),
            entry(21, branch: "fix/c", owner: "me", updated: "2026-11-02T09:00:00Z", title: "Fix the lookup")
        ]))

        let repository = fork(at: root, tracking: tracking(["feature/a", "wip", "old-work", "feature/b", "main"]).merging(tracking(["fix/c"], on: "origin")) { $1 })
        let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: repository)

        try expectEqual(
            pulls.mapValues(\.number),
            ["feature/a": 10, "wip": 17, "old-work": 15, "feature/b": 13, "fix/c": 21],
            "each branch maps to its open, else newest, pull request from its own remote"
        )
        try expectEqual(pulls["fix/c"], PullRequestInfo(
            number: 21,
            title: "Fix the lookup",
            state: .open,
            checks: .none,
            review: .none,
            url: URL(string: "https://github.com/acme/widgets/pull/21")!,
            updatedAt: date("2026-11-02T09:00:00Z")
        ), "a pull request keeps its title, link and last update")
    }

    /// A branch shows the pull request of the branch it pushes to: the head must be the GitHub owner of the remote
    /// it tracks, and its name there, which may differ from the local one. A branch never pushed has none,
    /// whatever is named like it, and neither has one tracking a remote off GitHub. A fork's main, tracking
    /// upstream's, does not take the pull request the fork once opened from its own main.
    static func testABranchGetsThePullRequestOfTheBranchItPushesTo() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repositoryURL = root.appendingPathComponent("widgets", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        for (name, url) in [
            ("origin", "git@github.com:Me/widgets.git"), ("upstream", "https://github.com/acme/widgets.git"), ("gitlab", "git@gitlab.com:me/widgets.git"),
            ("team/fork", "git@github.com:Team/widgets.git")
        ] {
            try runGit(in: repositoryURL, ["remote", "add", name, url])
        }
        for name in ["local-only", "feature/x", "fx", "direct", "elsewhere", "teamwork"] {
            try runGit(in: repositoryURL, ["branch", name])
        }
        for (branch, remote, head) in [
            ("main", "upstream", "main"), ("feature/x", "origin", "feature/x"), ("fx", "origin", "feature/y"),
            ("direct", "upstream", "direct"), ("elsewhere", "gitlab", "elsewhere"), ("teamwork", "team/fork", "teamwork")
        ] {
            try runGit(in: repositoryURL, ["config", "branch.\(branch).remote", remote])
            try runGit(in: repositoryURL, ["config", "branch.\(branch).merge", "refs/heads/\(head)"])
        }
        let gh = try fakeGH(in: root, answer: list([
            entry(1, branch: "local-only", owner: "acme"),
            entry(2, branch: "main", owner: "me"),
            entry(3, branch: "feature/x", owner: "me"),
            entry(7, branch: "feature/x", owner: "stranger", updated: "2026-11-09T09:00:00Z"),
            entry(4, branch: "feature/y", owner: "me"),
            entry(5, branch: "direct", owner: "acme"),
            entry(6, branch: "elsewhere", owner: "me"),
            entry(8, branch: "teamwork", owner: "team")
        ]))

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: snapshot)

        try expectEqual(pulls.mapValues(\.number), ["feature/x": 3, "fx": 4, "direct": 5, "teamwork": 8], "each pushed branch gets the pull request of its own head, on a remote whose name holds a slash too")
    }

    /// A branch pushed without -u has no upstream, but origin holds a branch of its name: that is where it was
    /// pushed, so it gets that branch's pull request. A branch origin does not hold gets none, even when a pull
    /// request of its name exists.
    static func testABranchPushedWithoutUpstreamGetsItsPullRequest() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repositoryURL = root.appendingPathComponent("widgets", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        try runGit(in: repositoryURL, ["init", "-b", "main"])
        try runGit(in: repositoryURL, ["config", "user.name", "Test User"])
        try runGit(in: repositoryURL, ["config", "user.email", "test@example.com"])
        try "initial\n".write(to: repositoryURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(in: repositoryURL, ["add", "tracked.txt"])
        try runGit(in: repositoryURL, ["commit", "-m", "Initial"])
        try runGit(in: repositoryURL, ["remote", "add", "origin", "git@github.com:acme/widgets.git"])
        for name in ["pushed-plain", "never-pushed", "feature/deep"] {
            try runGit(in: repositoryURL, ["branch", name])
        }
        // What `git push origin pushed-plain` leaves behind: the remote-tracking ref, and no upstream.
        for name in ["pushed-plain", "feature/deep"] {
            try runGit(in: repositoryURL, ["update-ref", "refs/remotes/origin/\(name)", "HEAD"])
        }
        let gh = try fakeGH(in: root, answer: list([
            entry(10, branch: "pushed-plain", owner: "acme"),
            entry(11, branch: "never-pushed", owner: "acme"),
            entry(12, branch: "feature/deep", owner: "acme")
        ]))

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: snapshot)

        try expectEqual(pulls.mapValues(\.number), ["pushed-plain": 10, "feature/deep": 12], "a branch pushed without -u gets the pull request of the branch of its name on origin")
    }

    /// One failed check fails the pull request, whatever else is still running; one still running keeps it running.
    /// Check runs report a status and a conclusion, commit statuses a state. A job run again counts by its latest
    /// run, as GitHub shows it: the list keeps the runs it replaced. Jobs of the same name in two workflows are two jobs.
    static func testChecksRollUpFailingOverRunningOverPassing() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let rollups: [(String, [String], PullRequestInfo.Checks)] = [
            ("green", [checkRun("COMPLETED", "SUCCESS"), checkRun("COMPLETED", "SKIPPED"), status("SUCCESS")], .passing),
            ("building", [checkRun("COMPLETED", "SUCCESS"), checkRun("IN_PROGRESS")], .running),
            ("queued", [checkRun("QUEUED")], .running),
            ("waiting-on-status", [checkRun("COMPLETED", "SUCCESS"), status("PENDING")], .running),
            ("expected", [status("EXPECTED")], .running),
            ("broken-while-building", [checkRun("IN_PROGRESS"), checkRun("COMPLETED", "FAILURE"), checkRun("COMPLETED", "SUCCESS")], .failing),
            ("status-error", [status("PENDING"), status("ERROR")], .failing),
            ("timed-out", [checkRun("COMPLETED", "TIMED_OUT")], .failing),
            ("cancelled", [checkRun("COMPLETED", "CANCELLED")], .failing),
            ("needs-action", [checkRun("QUEUED"), checkRun("COMPLETED", "ACTION_REQUIRED")], .failing),
            ("rerun-passed", [
                checkRun("COMPLETED", "SUCCESS", name: "test", started: "2026-11-01T10:00:00Z"),
                checkRun("COMPLETED", "FAILURE", name: "test", started: "2026-11-01T09:00:00Z")
            ], .passing),
            ("rerun-running", [
                checkRun("COMPLETED", "FAILURE", name: "test", started: "2026-11-01T09:00:00Z"),
                checkRun("IN_PROGRESS", name: "test", started: "2026-11-01T10:00:00Z")
            ], .running),
            ("status-recovered", [
                status("FAILURE", context: "ci/legacy", started: "2026-11-01T09:00:00Z"),
                status("SUCCESS", context: "ci/legacy", started: "2026-11-01T10:00:00Z")
            ], .passing),
            ("same-job-two-workflows", [
                checkRun("COMPLETED", "FAILURE", name: "test", workflow: "CI", started: "2026-11-01T09:00:00Z"),
                checkRun("COMPLETED", "SUCCESS", name: "test", workflow: "Nightly", started: "2026-11-01T10:00:00Z")
            ], .failing),
            ("no-checks", [], .none)
        ]
        let gh = try fakeGH(in: root, answer: list(rollups.enumerated().map { index, rollup in
            entry(index + 1, branch: rollup.0, checks: rollup.1)
        }))

        let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: fork(at: root, tracking: tracking(rollups.map(\.0))))

        try expectEqual(
            pulls.mapValues(\.checks),
            Dictionary(uniqueKeysWithValues: rollups.map { ($0.0, $0.2) }),
            "failing beats running beats passing, a job counts by its latest run, and no checks is none"
        )
    }

    /// Open, draft, merged and closed pull requests all show, with the review's decision. gh lists only
    /// open ones unless asked for all, so the stand-in answers like that too.
    static func testStateAndReviewAreReported() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ready = entry(1, branch: "ready", review: "APPROVED")
        let draft = entry(2, branch: "wip", draft: true)
        let shipped = entry(3, branch: "shipped", state: "MERGED", review: "APPROVED")
        let rejected = entry(4, branch: "rejected", state: "CLOSED", review: "CHANGES_REQUESTED")
        let waiting = entry(5, branch: "waiting", review: "REVIEW_REQUIRED")
        let reworking = entry(6, branch: "reworking", review: "CHANGES_REQUESTED")
        let gh = try fakeGH(
            in: root,
            answer: list([ready, draft, shipped, rejected, waiting, reworking]),
            openAnswer: list([ready, draft, waiting, reworking])
        )

        let repository = fork(at: root, tracking: tracking(["ready", "wip", "shipped", "rejected", "waiting", "reworking"]))
        let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: repository)

        try expectEqual(pulls.mapValues(\.state), [
            "ready": .open, "wip": .draft, "shipped": .merged, "rejected": .closed, "waiting": .open, "reworking": .open
        ], "every state is read, merged and closed included")
        try expectEqual(pulls.mapValues(\.review), [
            "ready": .approved, "wip": .none, "shipped": .approved, "rejected": .changesRequested, "waiting": .none, "reworking": .changesRequested
        ], "the review decision is read")
    }

    /// Every open pull request shows, however long ago it was opened, and so do merged and closed ones among the
    /// latest of any state. gh lists the latest first and stops at its limit, so one open since long ago falls out
    /// of the latest hundred in a busy repository; the stand-in leaves it out of its answer for every state.
    static func testAnOpenPullRequestOlderThanTheRecentOnesKeepsItsBadge() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = entry(5, branch: "old-open", updated: "2025-01-10T09:00:00Z")
        let fresh = entry(951, branch: "fresh", updated: "2026-11-11T09:00:00Z")
        let merged = entry(950, branch: "recent", state: "MERGED", updated: "2026-11-10T09:00:00Z")
        let gh = try fakeGH(in: root, answer: list([fresh, merged]), openAnswer: list([fresh, old]))

        let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: fork(at: root, tracking: tracking(["old-open", "fresh", "recent"])))

        try expectEqual(pulls.mapValues(\.number), ["old-open": 5, "fresh": 951, "recent": 950], "old open, fresh open and recently merged pull requests all show")
    }

    /// A click opens a pull request's page only when it is an https page on github.com, where pull requests are read
    /// from; any other link in gh's answer is not opened.
    static func testOnlyGitHubPagesAreOpened() throws {
        let cases: [(String, Bool)] = [
            ("https://github.com/acme/widgets/pull/1", true),
            ("HTTPS://GitHub.com/acme/widgets/pull/2", true),
            ("http://github.com/acme/widgets/pull/3", false),
            ("https://github.com.evil.example/acme/widgets/pull/4", false),
            ("https://notgithub.com/acme/widgets/pull/5", false),
            ("https://github.com@evil.example/acme/widgets/pull/6", false),
            ("file:///Applications/Calculator.app", false),
            ("javascript:alert(1)", false)
        ]
        for (text, opens) in cases {
            let url = URL(string: text)!
            let pull = PullRequestInfo(number: 1, title: "Change", state: .open, checks: .none, review: .none, url: url, updatedAt: Date())
            try expectEqual(pull.link, opens ? url : nil, "\(text) is \(opens ? "" : "not ")opened")
        }
    }

    /// gh is asked about the repository branches are proposed to: upstream when it is on GitHub, as in a fork,
    /// else origin. Remote URLs count as git reads them, url.<base>.insteadOf rewrites included. A repository
    /// on any other server has no pull requests, and gh is not started for it.
    static func testPullRequestsAreAskedOfUpstreamElseOrigin() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let gh = try fakeGH(in: root, answer: "[]")
        let cases: [(name: String, remotes: [(String, String)], config: [(String, String)], asked: String?)] = [
            ("fork", [("origin", "git@github.com:me/widgets.git"), ("upstream", "https://github.com/acme/widgets.git")], [], "github.com/acme/widgets"),
            ("over-ssh", [("origin", "ssh://git@github.com/me/tool.git")], [], "github.com/me/tool"),
            ("with-credentials", [("origin", "https://me:secret@github.com/me/site")], [], "github.com/me/site"),
            ("rewritten", [("origin", "git@github.com:me/dots.git"), ("upstream", "gh:acme/dots")], [("url.git@github.com:.insteadOf", "gh:")], "github.com/acme/dots"),
            ("upstream-elsewhere", [("origin", "https://github.com/me/lib"), ("upstream", "git@gitlab.com:acme/lib.git")], [], "github.com/me/lib"),
            ("gitlab", [("origin", "git@gitlab.com:me/app.git")], [], nil),
            ("enterprise", [("origin", "https://github.example.com/me/app")], [], nil),
            ("no-remote", [], [], nil)
        ]
        for example in cases {
            let repositoryURL = root.appendingPathComponent(example.name, isDirectory: true)
            try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
            try runGit(in: repositoryURL, ["init", "-b", "main"])
            for (name, url) in example.remotes {
                try runGit(in: repositoryURL, ["remote", "add", name, url])
            }
            for (key, value) in example.config {
                try runGit(in: repositoryURL, ["config", key, value])
            }
            try? FileManager.default.removeItem(at: gh.argumentsURL)

            let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
            let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: snapshot)

            let arguments = gh.arguments()
            let asked = arguments.flatMap { list in list.firstIndex(of: "-R").map { list[$0 + 1] } }
            try expectEqual(asked, example.asked, "\(example.name): gh is asked about the repository pull requests go to")
            if example.asked == nil {
                try expectEqual(arguments == nil, true, "\(example.name): gh is not started for a repository that isn't on GitHub")
                try expectEqual(snapshot.pullRequestRepository, nil, "\(example.name): the repository has no place for pull requests")
            }
            try expectEqual(pulls.isEmpty, true, "\(example.name): an empty list is no pull requests")
        }
    }

    /// gh is asked about github.com and answers in plain JSON whatever the shell that started the app set: a host-less
    /// -R would follow GH_HOST to another server, and GH_FORCE_TTY or CLICOLOR_FORCE would color the JSON.
    static func testTheShellCannotRedirectOrColorGH() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let gh = try fakeGH(in: root, answer: list([entry(1, branch: "feature/a")]))
        let variables = ["GH_HOST": "ghe.example.com", "GH_FORCE_TTY": "1", "CLICOLOR_FORCE": "1"]
        for (name, value) in variables { setenv(name, value, 1) }
        defer { for name in variables.keys { unsetenv(name) } }

        let pulls = try PullRequestReader(gh: gh.path).pullRequests(for: fork(at: root, tracking: tracking(["feature/a"])))

        try expectEqual(pulls.mapValues(\.number), ["feature/a": 1], "gh reads github.com and prints plain JSON")
    }

    /// A gh that can't be found, or that fails, as it does when it isn't logged in, is an error that says why
    /// in gh's own words: the first line it printed, with anything that looks like a token hidden.
    /// GitHub's GraphQL endpoint answers a heavy list with 502, 503 or 504 now and then, and the same call goes
    /// through a moment later: such a call is made once more. A gateway that keeps failing is reported after that
    /// one retry, and any other failure, such as a login gh lacks, is reported at once.
    static func testABadGatewayIsTriedOnceMore() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = fork(at: root, tracking: tracking(["feature"]))
        let answer = root.appendingPathComponent("answer.json")
        try list([entry(7, branch: "feature")]).write(to: answer, atomically: true, encoding: .utf8)

        /// A gh that counts its calls and fails `failing` of them with `error`, then prints the answer.
        func gh(_ name: String, failing: Int, error: String) throws -> (path: String, calls: () -> Int) {
            let count = root.appendingPathComponent("\(name)-count")
            let script = root.appendingPathComponent(name)
            try """
            #!/bin/sh
            n=$(cat '\(count.path)' 2>/dev/null || echo 0)
            n=$((n + 1))
            echo "$n" > '\(count.path)'
            if [ "$n" -le \(failing) ]; then echo '\(error)' >&2; exit 1; fi
            cat '\(answer.path)'

            """.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return (script.path, { Int((try? String(contentsOf: count, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0 })
        }

        let flaky = try gh("flaky", failing: 1, error: "HTTP 502: 502 Bad Gateway (https://api.github.com/graphql)")
        let pulls = try PullRequestReader(gh: flaky.path).pullRequests(for: repository)
        try expectEqual(pulls.mapValues(\.number), ["feature": 7], "a list that failed with a bad gateway once is read on the retry")
        try expectEqual(flaky.calls(), 3, "the failed list is asked again once, then the other list once")

        let down = try gh("down", failing: 99, error: "HTTP 504: Gateway Timeout (https://api.github.com/graphql)")
        _ = try expectError(
            .ghFailed(repository: "acme/widgets", status: 1, message: "HTTP 504: Gateway Timeout (https://api.github.com/graphql)"),
            "a gateway that keeps failing is reported"
        ) {
            try PullRequestReader(gh: down.path).pullRequests(for: repository)
        }
        try expectEqual(down.calls(), 2, "a gateway that keeps failing is asked twice, not more")

        let refused = try gh("refused", failing: 99, error: "HTTP 401: Bad credentials (https://api.github.com/graphql)")
        _ = try expectError(
            .ghFailed(repository: "acme/widgets", status: 1, message: "HTTP 401: Bad credentials (https://api.github.com/graphql)"),
            "a refused login is reported"
        ) {
            try PullRequestReader(gh: refused.path).pullRequests(for: repository)
        }
        try expectEqual(refused.calls(), 1, "a refused login is not asked again")
    }

    /// GitHub's gateway gives up on a hundred pull requests of every state with their checks (seen on
    /// rebalancer-poc: 502, solana-defi-keeper-service: 504, every time), and answers the same list without
    /// checks. Checks matter for open pull requests only, and those come from the list of open ones: badges show,
    /// with the open pull request's checks.
    static func testPullRequestsShowWhereGitHubCannotListEveryStateWithChecks() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = fork(at: root, tracking: tracking(["feature", "shipped"]))
        let open = root.appendingPathComponent("open.json")
        let all = root.appendingPathComponent("all.json")
        let failing = entry(8, branch: "feature", checks: [checkRun("COMPLETED", "FAILURE")])
        try list([failing]).write(to: open, atomically: true, encoding: .utf8)
        try list([entry(8, branch: "feature"), entry(3, branch: "shipped", state: "MERGED")]).write(to: all, atomically: true, encoding: .utf8)
        let script = root.appendingPathComponent("gh")
        try """
        #!/bin/sh
        case " $* " in
            *" --state all "*statusCheckRollup*) echo 'HTTP 502: 502 Bad Gateway (https://api.github.com/graphql)' >&2; exit 1 ;;
            *" --state all "*) cat '\(all.path)' ;;
            *) cat '\(open.path)' ;;
        esac

        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let pulls = try PullRequestReader(gh: script.path).pullRequests(for: repository)

        try expectEqual(pulls.mapValues(\.number), ["feature": 8, "shipped": 3], "open and merged pull requests show")
        try expectEqual(pulls["feature"]?.checks, .failing, "the open pull request keeps its checks")
    }

    static func testMissingOrFailingGHIsAClearError() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = fork(at: root)

        let missing = root.appendingPathComponent("no-such-gh").path
        _ = try expectError(.ghNotFound, "a gh that isn't there is reported as missing") {
            try PullRequestReader(gh: missing).pullRequests(for: repository)
        }

        let loggedOut = try fakeGH(in: root, answer: "", errorOutput: """
            To get started with GitHub CLI, please run:  gh auth login
            Alternatively, populate the GH_TOKEN environment variable with a GitHub API authentication token.

            """, status: 4)
        let error = try expectError(
            .ghFailed(repository: "acme/widgets", status: 4, message: "To get started with GitHub CLI, please run:  gh auth login"),
            "gh's first line says why it failed"
        ) {
            try PullRequestReader(gh: loggedOut.path).pullRequests(for: repository)
        }
        try expectEqual(error.localizedDescription.contains("please run:  gh auth login"), true, "the message the app shows carries gh's words")

        let leaky = try fakeGH(in: root, answer: "", errorOutput: """

            HTTP 401: Bad credentials for gho_16C7e42F292c6912E7710c838347Ae178B4a and github_pat_11ABCDEFG0_abcdefXYZ (https://api.github.com/graphql)
            Try authenticating with:  gh auth login

            """, status: 1)
        _ = try expectError(
            .ghFailed(repository: "acme/widgets", status: 1, message: "HTTP 401: Bad credentials for [token] and [token] (https://api.github.com/graphql)"),
            "a token in gh's message is hidden"
        ) {
            try PullRequestReader(gh: leaky.path).pullRequests(for: repository)
        }
    }

    /// An answer that isn't the JSON asked for, such as an HTML error page or a changed format, is an error, not an empty list.
    static func testMalformedAnswerIsAnError() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        for answer in [
            "<!DOCTYPE html><html><body>Unicorn!</body></html>",
            #"{"message":"Not Found"}"#,
            #"[{"number":"forty","headRefName":"feature/a"}]"#
        ] {
            let gh = try fakeGH(in: root, answer: answer)
            _ = try expectError(.malformedOutput(repository: "acme/widgets"), "\(answer.prefix(15)) is not a list of pull requests") {
                try PullRequestReader(gh: gh.path).pullRequests(for: fork(at: root))
            }
        }
    }

    // MARK: - Helpers

    /// The error `body` throws, checked against `expected`.
    static func expectError(_ expected: PullRequestError, _ behavior: String, _ body: () throws -> Void) throws -> PullRequestError {
        do {
            try body()
        } catch let error as PullRequestError {
            try expectEqual(error, expected, behavior)
            return error
        } catch {
            throw TestFailure(description: "\(behavior): expected \(expected), got \(error)")
        }
        throw TestFailure(description: "\(behavior): expected \(expected), got no error")
    }

    static func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/GitSightTests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// A fork: origin is the user's copy, upstream the repository pull requests go to. `tracking` gives local
    /// branches their upstream, e.g. "origin/feature/x".
    static func fork(at root: URL, tracking: [String: String] = [:]) -> RepositorySnapshot {
        RepositorySnapshot(
            dirtyFileCount: 0,
            path: root,
            name: "widgets",
            branches: tracking.sorted { $0.key < $1.key }.map { name, upstream in
                BranchSnapshot(name: name, upstream: upstream, ahead: 0, behind: 0, lastCommitDate: nil, hasWorktree: false)
            },
            remoteWebURL: URL(string: "https://github.com/Me/widgets"),
            remoteWebURLs: ["origin": URL(string: "https://github.com/Me/widgets")!, "upstream": URL(string: "https://github.com/acme/widgets")!]
        )
    }

    /// Local branches that track the branch of the same name on `remote`.
    static func tracking(_ names: [String], on remote: String = "upstream") -> [String: String] {
        Dictionary(uniqueKeysWithValues: names.map { ($0, "\(remote)/\($0)") })
    }

    struct FakeGH {
        let path: String
        let argumentsURL: URL

        /// What gh was called with, or nil if it was never called.
        func arguments() -> [String]? {
            (try? String(contentsOf: argumentsURL, encoding: .utf8)).map { $0.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init) }
        }
    }

    /// A gh that writes its arguments down, prints `answer` when asked for every state and `openAnswer` otherwise,
    /// prints `errorOutput` to stderr, and exits with `status`. Like gh, it takes a -R without a host to GH_HOST,
    /// and colors its output when GH_FORCE_TTY or CLICOLOR_FORCE says so.
    static func fakeGH(in root: URL, answer: String, openAnswer: String? = nil, errorOutput: String = "", status: Int32 = 0) throws -> FakeGH {
        let all = root.appendingPathComponent("gh-all.json")
        let open = root.appendingPathComponent("gh-open.json")
        let stderr = root.appendingPathComponent("gh-stderr")
        let arguments = root.appendingPathComponent("gh-arguments")
        let script = root.appendingPathComponent("gh")
        try answer.write(to: all, atomically: true, encoding: .utf8)
        try (openAnswer ?? answer).write(to: open, atomically: true, encoding: .utf8)
        try errorOutput.write(to: stderr, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        printf '%s\\n' "$@" > '\(arguments.path)'
        repository=''
        previous=''
        for argument in "$@"; do
            if [ "$previous" = '-R' ]; then repository="$argument"; fi
            previous="$argument"
        done
        case "$repository" in
            */*/*) ;;
            *) if [ -n "$GH_HOST" ]; then echo "HTTP 404: Not Found (https://$GH_HOST/api/graphql)" >&2; exit 1; fi ;;
        esac
        if [ -n "$GH_FORCE_TTY" ] || { [ -n "$CLICOLOR_FORCE" ] && [ "$CLICOLOR_FORCE" != 0 ]; }; then printf '\\033[0;32m'; fi
        answer='\(open.path)'
        case " $* " in *" --state all "*) answer='\(all.path)' ;; esac
        cat "$answer"
        cat '\(stderr.path)' >&2
        exit \(status)

        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return FakeGH(path: script.path, argumentsURL: arguments)
    }

    static func list(_ entries: [String]) -> String {
        "[" + entries.joined(separator: ",\n") + "]"
    }

    /// One pull request as `gh pr list --json` prints it.
    static func entry(
        _ number: Int,
        branch: String,
        owner: String = "acme",
        state: String = "OPEN",
        draft: Bool = false,
        updated: String = "2026-11-01T09:00:00Z",
        checks: [String] = [],
        review: String = "",
        title: String = "Change"
    ) -> String {
        """
        {"headRefName":"\(branch)","headRepositoryOwner":{"id":"MDQ6VXNlcjE=","login":"\(owner)"},"isDraft":\(draft),\
        "number":\(number),"reviewDecision":"\(review)","state":"\(state)","statusCheckRollup":[\(checks.joined(separator: ","))],\
        "title":"\(title)","updatedAt":"\(updated)","url":"https://github.com/acme/widgets/pull/\(number)"}
        """
    }

    /// A GitHub Actions job. Its conclusion is empty until it completes. Without a name it is a job of its own.
    static func checkRun(_ status: String, _ conclusion: String = "", name: String? = nil, workflow: String = "CI", started: String = "2026-11-01T09:00:00Z") -> String {
        """
        {"__typename":"CheckRun","completedAt":"0001-01-01T00:00:00Z","conclusion":"\(conclusion)","detailsUrl":"https://github.com/acme/widgets/actions/runs/1/job/2",\
        "name":"\(name ?? UUID().uuidString)","startedAt":"\(started)","status":"\(status)","workflowName":"\(workflow)"}
        """
    }

    /// A commit status, as older CI services report it. Without a context it is a status of its own.
    static func status(_ state: String, context: String? = nil, started: String = "2026-11-01T09:00:00Z") -> String {
        """
        {"__typename":"StatusContext","context":"\(context ?? UUID().uuidString)","startedAt":"\(started)","state":"\(state)","targetUrl":"https://ci.example.com/1"}
        """
    }

    static func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }
}
