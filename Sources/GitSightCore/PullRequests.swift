import Foundation

/// A repository on github.com, as `gh -R` names it.
public struct GitHubRepository: Hashable, Sendable {
    public let owner: String
    public let name: String

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    /// The repository a page on github.com belongs to, e.g. https://github.com/owner/name; nil for any other site or page.
    public init?(webURL: URL) {
        let parts = webURL.path.split(separator: "/").map(String.init)
        guard webURL.host?.lowercased() == "github.com", parts.count == 2 else { return nil }
        self.init(owner: parts[0], name: parts[1])
    }

    /// "owner/name".
    public var slug: String { "\(owner)/\(name)" }
}

extension RepositorySnapshot {
    /// Where this repository's branches are proposed: upstream when it is on GitHub, since a fork's pull requests
    /// are opened there, else origin when it is on GitHub. Nil for a repository on any other server.
    public var pullRequestRepository: GitHubRepository? {
        remoteWebURLs["upstream"].flatMap(GitHubRepository.init(webURL:)) ?? remoteWebURLs["origin"].flatMap(GitHubRepository.init(webURL:))
    }
}

/// A branch's pull request on GitHub, as far as the list needs it.
public struct PullRequestInfo: Equatable, Sendable {
    public enum State: Equatable, Sendable { case open, draft, merged, closed }
    /// All of the pull request's checks together.
    public enum Checks: Equatable, Sendable { case passing, running, failing, none }
    public enum Review: Equatable, Sendable { case approved, changesRequested, none }

    public let number: Int
    public let title: String
    public let state: State
    public let checks: Checks
    public let review: Review
    public let url: URL
    public let updatedAt: Date

    /// The page a click opens: the pull request's URL when it is an https page on github.com, where pull requests
    /// are read from; nil for any other link gh's answer might hold, which is then not opened.
    public var link: URL? {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "github.com" ? url : nil
    }

    public init(number: Int, title: String, state: State, checks: Checks, review: Review, url: URL, updatedAt: Date) {
        self.number = number
        self.title = title
        self.state = state
        self.checks = checks
        self.review = review
        self.url = url
        self.updatedAt = updatedAt
    }
}

/// Why pull requests couldn't be read.
public enum PullRequestError: Error, Equatable, LocalizedError {
    /// gh is neither at the path given nor where it is looked for.
    case ghNotFound
    /// gh ended with an error, for example because it isn't logged in. `message` is the first line it printed.
    case ghFailed(repository: String, status: Int32, message: String)
    /// gh printed something other than the list of pull requests asked for.
    case malformedOutput(repository: String)

    public var errorDescription: String? {
        switch self {
        case .ghNotFound:
            return "The GitHub CLI isn't in /opt/homebrew/bin, /usr/local/bin or PATH. Install it with `brew install gh`, then run `gh auth login`."
        case .ghFailed(_, let status, let message):
            // Without the repository: a logged-out gh fails every repository alike, and the window says that once.
            // gh's own message names the repository when only that one fails.
            return "gh failed with exit status \(status): \(message)"
        case .malformedOutput(let repository):
            return "gh's list of the pull requests of \(repository) isn't the JSON Git Sight asked for."
        }
    }
}

/// Reads pull requests with the GitHub CLI. It only lists them; it never changes anything on GitHub.
public struct PullRequestReader {
    private let gh: String?

    /// `gh` is the path of the program to run; nil looks where Homebrew installs it, then in PATH.
    public init(gh: String? = nil) {
        self.gh = gh
    }

    /// Where gh is: Homebrew's folders first, since an app opened from the Finder gets a PATH without them.
    static func locateGH(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        // Only absolute folders: an empty or relative PATH entry would run whatever gh is in the current folder.
        let path = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/gh" }
        return (["/opt/homebrew/bin/gh", "/usr/local/bin/gh"] + path).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Each pushed branch's pull request, by the local branch's name. A pull request belongs to a branch when its
    /// head is the branch the local one tracks: the same name on the remote, in the repository of that remote's
    /// GitHub owner. So a branch never pushed has none, though a colleague's branch may share its name, and a
    /// fork's main, tracking upstream's, does not take a pull request opened from the fork's own main.
    /// A repository that isn't on GitHub has none.
    public func pullRequests(for repository: RepositorySnapshot) throws -> [String: PullRequestInfo] {
        guard let target = repository.pullRequestRepository else { return [:] }
        guard let executable = gh ?? Self.locateGH(), FileManager.default.isExecutableFile(atPath: executable) else {
            throw PullRequestError.ghNotFound
        }
        // gh must not wait for an answer nobody can give, nor color its output or check for updates,
        // whatever the shell that started the app set.
        let environment = ProcessInfo.processInfo.environment.filter { !["GH_FORCE_TTY", "CLICOLOR_FORCE"].contains($0.key) }.merging([
            "GH_PROMPT_DISABLED": "1", "NO_COLOR": "1", "GH_NO_UPDATE_NOTIFIER": "1"
        ]) { _, new in new }
        func list(state: String, limit: Int, checks: Bool) throws -> [Entry] {
            let fields = "number,title,state,isDraft,url,headRefName,headRepositoryOwner,updatedAt,reviewDecision" + (checks ? ",statusCheckRollup" : "")
            let arguments = [
                // With a host: a bare owner/name goes to GH_HOST, or to the only host gh is logged in to.
                "pr", "list", "-R", "github.com/\(target.slug)", "--state", state, "--limit", String(limit), "--json", fields
            ]
            let runner = ProcessRunner(
                executable: executable,
                arguments: arguments,
                environment: environment,
                timeoutSeconds: 30,
                label: "gh pr list -R \(target.slug) --state \(state)",
                errorDomain: "GitSight.PullRequestReader"
            )
            var result = try runner.run()
            // GitHub's GraphQL gateway gives up on a heavy list now and then, and the same call passes a moment later.
            if result.status != 0, Self.isGatewayFailure(result.standardError) {
                result = try runner.run()
            }
            guard result.status == 0 else {
                throw PullRequestError.ghFailed(repository: target.slug, status: result.status, message: Self.firstLine(of: result.standardError))
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            do {
                return try decoder.decode([Entry].self, from: result.standardOutput)
            } catch {
                throw PullRequestError.malformedOutput(repository: target.slug)
            }
        }
        // gh lists the newest first and stops at its limit, so in a busy repository an open pull request opened long
        // ago falls out of a list of every state. Hence two lists: every open one with its checks, and the latest
        // hundred of any state, without checks, for the merged and closed ones. GitHub's gateway gives up on a
        // hundred pull requests with their checks (502, 504), and checks only matter while a pull request is open;
        // the open list comes first, so an open pull request keeps its checks. Each list is a GraphQL query;
        // GitHub allows 5,000 points an hour and a page of up to a hundred costs a few, so a repository costs
        // about 2 to 6 points a refresh: 30 repositories read every four minutes take about 1,000 to 2,500 points
        // an hour, more where hundreds of pull requests are open.
        var seen = Set<Int>()
        let entries = try (list(state: "open", limit: 1000, checks: true) + list(state: "all", limit: 100, checks: false))
            .filter { seen.insert($0.number).inserted }

        var pullRequests: [String: PullRequestInfo] = [:]
        for branch in repository.branches {
            // "<remote>/<branch>": a remote's name holds no "/", a branch's may. Its upstream, else the branch of
            // its name on origin, as a push without -u leaves it; a branch on no remote has no pull request.
            guard let upstream = branch.pushedTo, let slash = upstream.firstIndex(of: "/"),
                  let owner = repository.remoteWebURLs[String(upstream[..<slash])].flatMap(GitHubRepository.init(webURL:))?.owner.lowercased()
            else { continue }
            let head = upstream[upstream.index(after: slash)...]
            let candidates = entries.filter { $0.headRefName == head && $0.headRepositoryOwner?.login.lowercased() == owner }
            if let best = candidates.max(by: { $0.rank < $1.rank }) {
                pullRequests[branch.name] = best.info
            }
        }
        return pullRequests
    }

    /// The first line gh printed that says anything. gh doesn't print tokens, but should a message quote one,
    /// it must not reach a tooltip: GitHub's token prefixes are hidden.
    private static func firstLine(of output: String) -> String {
        let line = output.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? "no message"
        return line.replacingOccurrences(of: "(gh[oprsu]_|github_pat_)[A-Za-z0-9_]+", with: "[token]", options: .regularExpression)
    }

    /// gh reports a failed API call as "HTTP <code>: …"; 502, 503 and 504 are the gateway giving up, not an answer.
    private static func isGatewayFailure(_ output: String) -> Bool {
        firstLine(of: output).range(of: "^HTTP 50[234]\\b", options: .regularExpression) != nil
    }

    /// One pull request as `gh pr list --json` prints it.
    private struct Entry: Decodable {
        struct Owner: Decodable {
            let login: String
        }

        /// A check run has a status and, once it completes, a conclusion; a commit status has only a state.
        /// A check run is named by its workflow and job, a commit status by its context.
        struct Check: Decodable {
            let status: String?
            let conclusion: String?
            let state: String?
            let workflowName: String?
            let name: String?
            let context: String?
            let startedAt: String?
        }

        let number: Int
        let title: String
        let state: String
        let isDraft: Bool
        let url: URL
        let headRefName: String
        /// Missing when the fork the pull request came from was deleted.
        let headRepositoryOwner: Owner?
        let updatedAt: Date
        let statusCheckRollup: [Check]?
        let reviewDecision: String?

        /// Open, a draft too, before merged or closed: a bot's comment can make an old merged one the last updated.
        /// Then the last updated, then the later one.
        var rank: (Int, Date, Int) {
            (state == "OPEN" ? 1 : 0, updatedAt, number)
        }

        var info: PullRequestInfo {
            PullRequestInfo(
                number: number,
                title: title,
                state: state == "MERGED" ? .merged : state == "OPEN" ? (isDraft ? .draft : .open) : .closed,
                checks: Self.checks(statusCheckRollup ?? []),
                review: reviewDecision == "APPROVED" ? .approved : reviewDecision == "CHANGES_REQUESTED" ? .changesRequested : .none,
                url: url,
                updatedAt: updatedAt
            )
        }

        private static let failed: Set = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]
        private static let waiting: Set = ["PENDING", "EXPECTED", "QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED"]

        /// One failure fails them all, whatever is still running; then one still running keeps them running.
        private static func checks(_ rollup: [Check]) -> PullRequestInfo.Checks {
            // The rollup keeps the runs a re-run replaced; only each job's latest counts, as gh pr checks does.
            // Times all come in one ISO 8601 form, so they sort as text.
            let latest = Dictionary(rollup.map { ("\($0.workflowName ?? "")\u{1F}\($0.name ?? $0.context ?? "")", $0) }) { old, new in
                (new.startedAt ?? "") >= (old.startedAt ?? "") ? new : old
            }
            let results = latest.values.map { check -> PullRequestInfo.Checks in
                let outcome = (check.conclusion ?? "").isEmpty ? check.state ?? "" : check.conclusion ?? ""
                if failed.contains(outcome) { return .failing }
                // A check run that hasn't completed has no conclusion yet.
                if let status = check.status, !status.isEmpty, status != "COMPLETED" { return .running }
                return waiting.contains(outcome) ? .running : .passing
            }
            if results.contains(.failing) { return .failing }
            if results.contains(.running) { return .running }
            return results.isEmpty ? .none : .passing
        }
    }
}
