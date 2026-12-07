import AppKit
import GitSightCore
import SwiftUI

/// An action waiting for the user's go-ahead in the confirmation sheet.
struct PendingAction: Identifiable {
    let id = UUID()
    /// The repository read again once the commands ran; a push runs in the branch's worktree.
    let repositoryURL: URL
    let plan: ActionPlan
    /// The same, deleting the worktree's branch too; offered only for a leftover.
    let withBranch: ActionPlan?
    /// What git ignores in the worktree a removal deletes; nil when it couldn't be read.
    var ignoredFiles: [String]? = nil
    /// The user's workspace sync script, run after a removal; nil without one. Shown with the commands, and run only
    /// if it was shown.
    var syncCommand: String? = nil
    var deletesBranch = false

    /// What Run runs.
    var chosen: ActionPlan { deletesBranch ? withBranch ?? plan : plan }

    /// Every command Run runs, in order: the plan's, then the sync script.
    var commandLines: [String] { chosen.commandLines + [syncCommand].compactMap { $0 } }

    /// What the commands alone don't say: the plan's notes, and for a removal what goes with the folder unasked.
    var notes: [String] {
        guard chosen.changesWorktrees else { return chosen.notes }
        guard let ignoredFiles else { return chosen.notes + ["Files git ignores in it are deleted with it."] }
        guard !ignoredFiles.isEmpty else { return chosen.notes }
        let named = ignoredFiles.prefix(6).joined(separator: ", ")
        let more = ignoredFiles.count > 6 ? ", and \(ignoredFiles.count - 6) more" : ""
        return chosen.notes + ["Deleted with it, as git ignores them: \(named)\(more)."]
    }

    /// The branch the toggle deletes.
    var branchName: String? {
        withBranch?.steps.lazy.compactMap { step -> String? in
            if case .deleteBranch(let name, _, _) = step { return name }
            return nil
        }.first
    }
}

/// What can be done with a place, and why not where it can't: one answer for the header's buttons and the row's menu.
struct PlaceActions {
    let repository: RepositorySnapshot
    let place: WorkPlace
    let pullRequest: PullRequestInfo?

    /// A deleted branch's stashes have no branch or folder to act on.
    var applies: Bool { place.worktree != nil || place.branch != nil }

    var push: Result<ActionPlan, ActionUnavailable> { repository.pushPlan(for: place) }
    var removal: Result<ActionPlan, ActionUnavailable> { repository.removalPlan(for: place) }
    var newPullRequest: Result<URL, ActionUnavailable> { repository.newPullRequestPage(for: place, pullRequest: pullRequest) }

    var openPullRequest: Result<URL, ActionUnavailable> {
        guard let pullRequest else { return .failure(ActionUnavailable("The branch has no pull request.")) }
        return pullRequest.link.map { .success($0) } ?? .failure(ActionUnavailable("The pull request isn't on github.com."))
    }

    var vsCode: Result<URL, ActionUnavailable> {
        guard let worktree = place.worktree else { return .failure(ActionUnavailable("The branch isn't checked out in a worktree.")) }
        guard Workspace.vsCode != nil else { return .failure(ActionUnavailable("VS Code isn't installed.")) }
        return .success(worktree.path)
    }
}

extension Result where Failure == ActionUnavailable {
    var value: Success? {
        if case .success(let value) = self { return value }
        return nil
    }

    /// Why the action doesn't apply; nil when it does.
    var reason: String? {
        if case .failure(let unavailable) = self { return unavailable.reason }
        return nil
    }
}

extension View {
    /// Disables a control that doesn't apply and says why in its tooltip; otherwise the tooltip says what it does.
    /// A disabled control shows no tooltip of its own, so the reason sits on a clear layer over it.
    func unavailable(_ reason: String?, help: String) -> some View {
        disabled(reason != nil)
            .help(reason ?? help)
            .overlay {
                if let reason {
                    Color.clear
                        .contentShape(Rectangle())
                        .help(reason)
                }
            }
            .accessibilityHint(reason ?? "")
    }
}

/// The selection's writes and the page it opens on GitHub, in a row under its facts. A write asks first: its label
/// ends in an ellipsis. Each button stays where it is and only greys out, with the reason in its tooltip.
struct ActionRow: View {
    let model: WorkspaceModel
    let actions: PlaceActions

    var body: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            Button {
                model.confirmPush(actions.place, in: actions.repository)
            } label: {
                label("Push…", systemImage: "arrow.up")
            }
            .unavailable(actions.push.reason, help: "Push this branch. Shows the command first")
            Button {
                if let page = actions.newPullRequest.value { NSWorkspace.shared.open(page) }
            } label: {
                label("Create PR", systemImage: "arrow.triangle.pull")
            }
            .unavailable(actions.newPullRequest.reason, help: "Open GitHub's form for a pull request of this branch")
            if actions.place.worktree != nil {
                Button {
                    model.confirmRemoval(actions.place, in: actions.repository)
                } label: {
                    label("Remove Worktree…", systemImage: "trash")
                }
                .unavailable(actions.removal.reason, help: "Remove this worktree's folder. Shows the command first")
            }
        }
        .buttonStyle(.bordered)
        .disabled(model.isRunningAction)
    }

    private func label(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .frame(width: 16)
            Text(title)
        }
    }
}

/// The same actions in a row's context menu, with the pages it opens.
struct PlaceMenu: View {
    let model: WorkspaceModel
    let actions: PlaceActions

    var body: some View {
        if actions.applies {
            if actions.place.worktree != nil {
                Button("Open in VS Code") {
                    if let folder = actions.vsCode.value { Workspace.openInVSCode(folder) }
                }
                .unavailable(actions.vsCode.reason, help: "Open this worktree's folder in VS Code")
            }
            Button("Open Pull Request") {
                if let page = actions.openPullRequest.value { NSWorkspace.shared.open(page) }
            }
            .unavailable(actions.openPullRequest.reason, help: "Open the branch's pull request on GitHub")
            Button("Create Pull Request") {
                if let page = actions.newPullRequest.value { NSWorkspace.shared.open(page) }
            }
            .unavailable(actions.newPullRequest.reason, help: "Open GitHub's form for a pull request of this branch")
            Divider()
            Button("Push…") {
                model.confirmPush(actions.place, in: actions.repository)
            }
            .unavailable(actions.push.reason ?? (model.isRunningAction ? "Another action is running." : nil), help: "Push this branch. Shows the command first")
            if actions.place.worktree != nil {
                Button("Remove Worktree…") {
                    model.confirmRemoval(actions.place, in: actions.repository)
                }
                .unavailable(actions.removal.reason ?? (model.isRunningAction ? "Another action is running." : nil), help: "Remove this worktree's folder. Shows the command first")
            }
        }
    }
}

/// The confirmation before a write: the exact commands, the folder they run in, and what they alone don't say.
/// Cancel is the default, so Return never runs anything; Run is marked destructive where something goes.
/// The sheet stays open while the commands run, and shows git's words if they fail.
struct ActionSheet: View {
    let model: WorkspaceModel
    let presented: PendingAction

    var body: some View {
        // The toggle changes the model's copy; the one the sheet was presented with is only a fallback.
        let action = model.pendingAction ?? presented
        let plan = action.chosen
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                // The title stays as the sheet opened, so the toggle under it never moves.
                Text(action.plan.title)
                    .textRole(.title)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Runs in \(RepositoryText.path(plan.repositoryURL))")
                    .textRole(.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let name = action.branchName {
                Toggle("Also delete branch \(name)", isOn: Binding {
                    model.pendingAction?.deletesBranch ?? false
                } set: { deletes in
                    model.pendingAction?.deletesBranch = deletes
                })
                .disabled(model.isRunningAction || model.actionError != nil)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(action.commandLines, id: \.self) { line in
                    Text(verbatim: line)
                        .monospaced()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            .accessibilityLabel("Commands: \(action.commandLines.joined(separator: ", then "))")
            if !action.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(action.notes, id: \.self) { note in
                        Text(note)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .textRole(.secondary)
                .foregroundStyle(.secondary)
            }
            // It pushes the buttons down, but only once Run is done: Run is then disabled, and Cancel moves with it.
            if let error = model.actionError {
                ScrollView {
                    Text(verbatim: error)
                        .textRole(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.08)))
                .foregroundStyle(.red)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                // In the empty space, so neither button moves while it spins.
                if model.isRunningAction {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Cancel", action: model.cancelAction)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isRunningAction)
                // A destructive role alone doesn't color a button outside an alert.
                Button(role: plan.isDestructive ? .destructive : nil, action: model.runAction) {
                    Text("Run")
                        .foregroundStyle(plan.isDestructive ? Color.red : Color.primary)
                }
                .disabled(model.isRunningAction || model.actionError != nil)
            }
        }
        .padding(16)
        .frame(width: 560)
        .interactiveDismissDisabled(model.isRunningAction)
        .onExitCommand(perform: model.cancelAction)
    }
}
