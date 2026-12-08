import Darwin
import Foundation
import GitSightCore

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ behavior: String) throws {
    guard actual == expected else {
        throw TestFailure(description: "\(behavior): expected \(expected), got \(actual)")
    }
}

/// The environment fixture git runs in: the caller's, with commit and tag signing switched off. A user whose global
/// config signs every commit with a key that needs a touch or a passphrase would otherwise see every fixture fail.
func fixtureGitEnvironment(_ environment: [String: String] = [:]) -> [String: String] {
    ProcessInfo.processInfo.environment.merging([
        "GIT_CONFIG_COUNT": "2",
        "GIT_CONFIG_KEY_0": "commit.gpgsign", "GIT_CONFIG_VALUE_0": "false",
        "GIT_CONFIG_KEY_1": "tag.gpgsign", "GIT_CONFIG_VALUE_1": "false"
    ]) { _, new in new }.merging(environment) { _, new in new }
}

func runGit(in repositoryURL: URL, _ arguments: [String], environment: [String: String] = [:]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = repositoryURL
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    process.environment = fixtureGitEnvironment(environment)
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw TestFailure(description: "git \(arguments.joined(separator: " ")) failed")
    }
}

@main
enum RepositoryInspectorIntegrationTests {
    static func main() async {
        var failures = 0
        await run(
            name: "inspection never runs repository hooks",
            GitSafetyIntegrationTests.testInspectionNeverRunsRepositoryHooks,
            failures: &failures
        )
        await run(
            name: "gone upstream does not hide repository",
            GitSafetyIntegrationTests.testGoneUpstreamDoesNotHideRepository,
            failures: &failures
        )
        await run(
            name: "each branch is compared with its own upstream",
            RepositorySnapshotIntegrationTests.testEachBranchIsComparedWithItsOwnUpstream,
            failures: &failures
        )
        await run(name: "inspector reports untracked files", testInspectorReportsUntrackedFilesInRepository, failures: &failures)
        await run(
            name: "linked worktrees report through their main repository",
            RepositoryDiscoveryIntegrationTests.testLinkedWorktreesReportThroughTheirMainRepository,
            failures: &failures
        )
        await run(
            name: "folder deleted during the walk is not a problem",
            RepositoryDiscoveryIntegrationTests.testFolderDeletedDuringTheWalkIsNotAProblem,
            failures: &failures
        )
        await run(
            name: "archive at the top of the folder is skipped",
            RepositoryDiscoveryIntegrationTests.testArchiveAtTheTopOfTheFolderIsSkipped,
            failures: &failures
        )
        await run(
            name: "broken repository does not cancel scan",
            RepositoryScannerIntegrationTests.testBrokenRepositoryDoesNotCancelScan,
            failures: &failures
        )
        await run(
            name: "cancellation stops blocked repository inspection",
            RepositoryScannerIntegrationTests.testCancellationStopsBlockedRepositoryInspection,
            failures: &failures
        )
        await run(
            name: "inspector reports repository objects without changing filesystem",
            RepositorySnapshotIntegrationTests.testReportsRepositoryObjectsWithoutChangingFilesystem,
            failures: &failures
        )
        await run(
            name: "missing linked worktree does not hide repository",
            RepositorySnapshotIntegrationTests.testMissingLinkedWorktreeDoesNotHideRepository,
            failures: &failures
        )
        await run(
            name: "emptied linked worktree does not hide repository",
            RepositorySnapshotIntegrationTests.testEmptiedLinkedWorktreeDoesNotHideRepository,
            failures: &failures
        )
        await run(
            name: "inherited Git environment cannot redirect inspection",
            RepositorySnapshotIntegrationTests.testGitEnvironmentCannotRedirectInspection,
            failures: &failures
        )
        await run(
            name: "commit topology has stable parent edges and distinct rails",
            CommitTopologyIntegrationTests.testMergeCommitHasStableParentEdgesAndDistinctRails,
            failures: &failures
        )
        await run(
            name: "independent lane survives interleaved merge parents",
            CommitTopologyIntegrationTests.testIndependentLaneSurvivesInterleavedMergeParents,
            failures: &failures
        )
        await run(
            name: "inspector reports files changed by selected commit",
            ChangedFilesIntegrationTests.testReportsFilesChangedBySelectedCommit,
            failures: &failures
        )
        for (name, test) in [
            ("each piece of work has its own verdict", RepositoryScoringIntegrationTests.testEachPieceOfWorkHasItsOwnVerdict),
            ("old branches on the server are stale, not lost", RepositoryScoringIntegrationTests.testOldBranchesOnTheServerAreStaleNotLost),
            ("unpushed work ages from in progress to critical", RepositoryScoringIntegrationTests.testUnpushedWorkAgesFromInProgressToCritical),
            ("old uncommitted work is risk while origin is still", RepositoryScoringIntegrationTests.testOldUncommittedWorkIsRiskWhileOriginIsStill),
            ("worktrees matter only for work they hold", RepositoryScoringIntegrationTests.testWorktreesMatterOnlyForWorkTheyHold),
            ("repository without remote is flagged once", RepositoryScoringIntegrationTests.testRepositoryWithoutRemoteIsFlaggedOnce),
            ("branch deleted on the server is a notice", RepositoryScoringIntegrationTests.testBranchDeletedOnServerIsANotice),
            ("bare repository with worktrees is one repository", RepositoryScannerIntegrationTests.testBareRepositoryWithWorktreesIsOneRepository),
            ("scan inspects more repositories than cores", RepositoryScannerIntegrationTests.testScanInspectsMoreRepositoriesThanCores),
            ("history ends where work left the server", CommitTopologyIntegrationTests.testHistoryEndsWhereWorkLeftTheServer),
            ("cut-off history does not claim the server has it", CommitTopologyIntegrationTests.testCutOffHistoryDoesNotClaimTheServerHasIt),
            ("history reads revisions shadowed by file names", CommitTopologyIntegrationTests.testHistoryReadsRevisionsShadowedByFileNames),
            ("parent lines cross no other commit", CommitTopologyIntegrationTests.testParentLinesCrossNoOtherCommit),
            ("commits name their branches and tags", CommitTopologyIntegrationTests.testCommitsNameTheirBranchesAndTags),
            ("repository history shows every branch and what is not on the server", CommitTopologyIntegrationTests.testRepositoryHistoryShowsEveryBranchAndWhatIsNotOnTheServer),
            ("branch history keeps what the server has below local work", CommitTopologyIntegrationTests.testBranchHistoryKeepsWhatTheServerHasBelowLocalWork),
            ("the checked-out graph leaves other branches out", CommitTopologyIntegrationTests.testCheckedOutHistoryLeavesOtherBranchesOut),
            ("history reads further when asked for more", CommitTopologyIntegrationTests.testHistoryReadsFurtherWhenAskedForMore),
            ("reading never runs programs from repository config", GitSafetyIntegrationTests.testReadingNeverRunsProgramsFromRepositoryConfig),
            ("filters the user set up still apply", GitSafetyIntegrationTests.testFiltersTheUserSetUpStillApply),
            ("diffs read any file as git stores it", FileDiffIntegrationTests.testDiffsReadAnyFileAsGitStoresIt),
            ("work not in the base branch is unfinished", UnfinishedWorkIntegrationTests.testWorkNotInTheBaseBranchIsUnfinished),
            ("fork merges into the repository it forked", UnfinishedWorkIntegrationTests.testForkMergesIntoTheRepositoryItForked),
            ("fresh leftovers give no age", UnfinishedWorkIntegrationTests.testFreshLeftoversGiveNoAge),
            ("partial clones fetch nothing", UnfinishedWorkIntegrationTests.testPartialClonesFetchNothing),
            ("branches in use are not leftovers", UnfinishedWorkIntegrationTests.testBranchesInUseAreNotLeftovers),
            ("merge is read again when the base moves", UnfinishedWorkIntegrationTests.testMergeIsReadAgainWhenTheBaseMoves),
            ("a clone deepened later is read again", UnfinishedWorkIntegrationTests.testDeepenedCloneIsReadAgain),
            ("a branch naming no commit leaves the rest readable", UnfinishedWorkIntegrationTests.testBranchNamingNoCommitLeavesTheRestReadable),
            ("work lands in the integration branch", UnfinishedWorkIntegrationTests.testWorkLandsInTheIntegrationBranch),
            ("a stale integration branch is not the base", UnfinishedWorkIntegrationTests.testStaleIntegrationBranchIsNotTheBase),
            ("a branch named like a line still holds work", UnfinishedWorkIntegrationTests.testBranchNamedLikeALineStillHoldsWork),
            ("staging for QA is not the base", UnfinishedWorkIntegrationTests.testStagingForQAIsNotTheBase),
            ("branches merged into the integration branch are done", UnfinishedWorkIntegrationTests.testBranchesMergedIntoTheIntegrationBranchAreDone),
            ("one branch on a far line does not move the base", UnfinishedWorkIntegrationTests.testOneBranchOnAFarLineDoesNotMoveTheBase),
            ("a hotfix merged into the default branch is done", UnfinishedWorkIntegrationTests.testHotfixMergedIntoTheDefaultBranchIsDone),
            ("a default on develop keeps main as the release line", UnfinishedWorkIntegrationTests.testDefaultOnDevelopKeepsMainAsTheReleaseLine),
            ("diffs show what changed line by line", FileDiffIntegrationTests.testDiffsShowWhatChangedLineByLine),
            ("random histories draw without crossings", CommitTopologyIntegrationTests.testRandomHistoriesDrawWithoutCrossings),
            ("a line that ends lets the lines right of it move left", CommitTopologyIntegrationTests.testEndedLineLetsTheOthersMoveLeft),
            ("lines keep the color of the commit that started them", CommitTopologyIntegrationTests.testLinesKeepTheColorOfTheCommitThatStartedThem),
            ("uncommitted and stashed files are listed", ChangedFilesIntegrationTests.testReportsUncommittedAndStashedFiles),
            ("stash keeps its files when another is pushed", ChangedFilesIntegrationTests.testStashKeepsItsFilesWhenAnotherIsPushed),
            ("watcher reports only the repository that changed", RepositoryWatcherIntegrationTests.testReportsOnlyTheRepositoryThatChanged),
            ("watcher reports a worktree outside the folder as its repository", RepositoryWatcherIntegrationTests.testReportsAWorktreeOutsideTheFolderAsItsRepository),
            ("latest change follows the newest work", RecentChangeIntegrationTests.testLatestChangeFollowsTheNewestWork),
            ("watcher ignores files git ignores", RepositoryWatcherIntegrationTests.testIgnoredFilesAreNotChanges),
            ("watcher reports a repository in the temporary folder", RepositoryWatcherIntegrationTests.testReportsARepositoryInTheTemporaryFolder),
            ("a dropped watcher stops reporting", RepositoryWatcherIntegrationTests.testDroppedWatcherStopsReporting),
            ("stashes know their branch and commit", WorkPlaceIntegrationTests.testStashesKnowTheirBranchAndCommit),
            ("work is listed where it sits", WorkPlaceIntegrationTests.testWorkIsListedWhereItSits),
            ("weight and lead say how bad it is", WorkPlaceIntegrationTests.testWeightAndLeadSayHowBadItIs),
            ("each branch gets its open, else newest, pull request", PullRequestIntegrationTests.testEachBranchGetsItsOpenElseNewestPullRequest),
            ("a branch gets the pull request of the branch it pushes to", PullRequestIntegrationTests.testABranchGetsThePullRequestOfTheBranchItPushesTo),
            ("a branch pushed without upstream gets its pull request", PullRequestIntegrationTests.testABranchPushedWithoutUpstreamGetsItsPullRequest),
            ("a bad gateway is tried once more", PullRequestIntegrationTests.testABadGatewayIsTriedOnceMore),
            ("pull requests show where GitHub cannot list every state with checks", PullRequestIntegrationTests.testPullRequestsShowWhereGitHubCannotListEveryStateWithChecks),
            ("checks roll up failing over running over passing", PullRequestIntegrationTests.testChecksRollUpFailingOverRunningOverPassing),
            ("pull request state and review are reported", PullRequestIntegrationTests.testStateAndReviewAreReported),
            ("an open pull request older than the recent ones keeps its badge", PullRequestIntegrationTests.testAnOpenPullRequestOlderThanTheRecentOnesKeepsItsBadge),
            ("only GitHub pages are opened", PullRequestIntegrationTests.testOnlyGitHubPagesAreOpened),
            ("pull requests are asked of upstream, else origin, on GitHub only", PullRequestIntegrationTests.testPullRequestsAreAskedOfUpstreamElseOrigin),
            ("the shell cannot redirect or color gh", PullRequestIntegrationTests.testTheShellCannotRedirectOrColorGH),
            ("a missing or failing gh is a clear error", PullRequestIntegrationTests.testMissingOrFailingGHIsAClearError),
            ("a malformed pull request list is an error", PullRequestIntegrationTests.testMalformedAnswerIsAnError),
            ("a push publishes the branch and runs the user's hooks", GitWriterIntegrationTests.testPushPublishesTheBranchAndRunsTheUsersHooks),
            ("a push never forces over work on the server", GitWriterIntegrationTests.testPushNeverForcesOverWorkOnTheServer),
            ("a push goes where the user's config sends it", GitWriterIntegrationTests.testAPushGoesWhereTheUsersConfigSendsIt),
            ("worktree removal keeps any changes", GitWriterIntegrationTests.testWorktreeRemovalKeepsAnyChanges),
            ("branch deletion keeps unmerged work", GitWriterIntegrationTests.testBranchDeletionKeepsUnmergedWork),
            ("writes stay in the repository they name", GitWriterIntegrationTests.testWritesStayInTheRepositoryTheyName),
            ("names git would read as options are refused", GitWriterIntegrationTests.testNamesGitWouldReadAsOptionsAreRefused),
            ("a stale removal keeps commits", ActionPlanIntegrationTests.testAStaleRemovalKeepsCommits),
            ("a branch started from main is pushed under its own name", ActionPlanIntegrationTests.testABranchStartedFromMainIsPushedUnderItsOwnName),
            ("a removal names what git ignores", ActionPlanIntegrationTests.testARemovalNamesWhatGitIgnores),
            ("actions apply only where nothing is lost", ActionPlanIntegrationTests.testActionsApplyOnlyWhereNothingIsLost),
            ("a leftover worktree goes with its branch", ActionPlanIntegrationTests.testALeftoverWorktreeGoesWithItsBranch),
            ("workspace sync runs the user's script", WorkspaceSyncIntegrationTests.testWorkspaceSyncRunsTheUsersScript),
            ("a sync script inside a repository is skipped", WorkspaceSyncIntegrationTests.testASyncScriptInsideARepositoryIsSkipped),
            ("the confirmation opens, closes and runs by its rules", ActionFlowTests.testTheConfirmationOpensClosesAndRunsByItsRules),
            ("the sync script runs only once a worktree is gone", ActionFlowTests.testTheSyncScriptRunsOnlyOnceAWorktreeIsGone),
            ("a later pull request read wins", ActionFlowTests.testALaterPullRequestReadWins)
        ] {
            await run(name: name, test, failures: &failures)
        }
        if failures > 0 { exit(1) }
    }

    private static func run(name: String, _ test: () async throws -> Void, failures: inout Int) async {
        do {
            try await test()
            print("PASS: \(name)")
        } catch {
            failures += 1
            FileHandle.standardError.write(Data("FAIL: \(name): \(error)\n".utf8))
        }
    }

    private static func testInspectorReportsUntrackedFilesInRepository() throws {
        let fileManager = FileManager.default
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let repositoryURL = projectRoot
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("GitSightTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        try fileManager.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: repositoryURL) }
        try runGit(in: repositoryURL, ["init"])
        try "uncommitted work\n".write(
            to: repositoryURL.appendingPathComponent("untracked.txt"),
            atomically: true,
            encoding: .utf8
        )

        let nestedURL = repositoryURL.appendingPathComponent("nested", isDirectory: true)
        try fileManager.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try "one\n".write(to: nestedURL.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try "two\n".write(to: nestedURL.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)

        let snapshot = try RepositoryInspector().inspect(repositoryAt: repositoryURL)
        try expectEqual(snapshot.dirtyFileCount, 3, "untracked files are counted individually inside new directories")
    }
}
