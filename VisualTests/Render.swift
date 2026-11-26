import AppKit
import GitSightCore
import SwiftUI

/// Renders the main window offscreen to a PNG, for checking layout by eye without a screen recording permission.
/// The sidebar and toolbar glass do not draw offscreen; they come out blank.
@main
@MainActor
enum VisualRenderer {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 8, let width = Int(arguments[5]), let height = Int(arguments[6]) else {
            print("Usage: render <out.png> <folder> <repository|-> <uncommitted|unpushed|detached|stash|unmerged|leftover|-> <width> <height> <light|dark> [diff] [prs] [sheet]")
            exit(2)
        }
        let output = URL(fileURLWithPath: arguments[1])
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.appearance = NSAppearance(named: arguments[7] == "dark" ? .darkAqua : .aqua)
        // The renderer has its own defaults domain, so this does not move the app's folder.
        UserDefaults.standard.set(arguments[2], forKey: "rootPath")

        let model = WorkspaceModel()
        model.scan()
        while model.isScanning { try await Task.sleep(for: .milliseconds(50)) }
        // "-" leaves the overview on screen; a repository opens on its heaviest place, or on a piece of the given kind.
        if arguments[3] != "-", let repository = model.repositories.first(where: { $0.name == arguments[3] }) {
            model.open(repository)
            if arguments[4] != "-",
               let (place, piece) = repository.places.lazy.compactMap({ place in
                   place.pieces.first { "\($0.kind)" == arguments[4] }.map { (place, $0) }
               }).first {
                model.select(place, piece: piece)
            }
            for _ in 0..<100 where model.history == nil { try await Task.sleep(for: .milliseconds(50)) }
            for _ in 0..<60 where model.openRow != nil && model.rowFiles == nil { try await Task.sleep(for: .milliseconds(50)) }
            // "diff" also opens the first file's diff under the graph.
            if arguments.dropFirst(8).contains("diff"), let file = model.rowFiles?.first {
                model.toggleDiff(of: file)
                for _ in 0..<60 where model.fileDiff == nil { try await Task.sleep(for: .milliseconds(50)) }
            }
        }

        // "sheet" shows the confirmation of the selection's removal, its branch too where offered, else of its push.
        // It is drawn alone: a sheet is a window of its own, which the capture of the main window leaves out.
        var sheet: PendingAction?
        if arguments.dropFirst(8).contains("sheet"), let repository = model.selectedRepository, let place = model.selectedPlace {
            if case .success = repository.removalPlan(for: place) {
                model.confirmRemoval(place, in: repository)
            } else {
                model.confirmPush(place, in: repository)
            }
            for _ in 0..<60 where model.pendingAction == nil { try await Task.sleep(for: .milliseconds(50)) }
            if model.pendingAction?.withBranch != nil { model.pendingAction?.deletesBranch = true }
            sheet = model.pendingAction
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        if let sheet {
            let controller = NSHostingController(rootView: AnyView(ActionSheet(model: model, presented: sheet).textRole(.primary).background(.background)))
            window.contentViewController = controller
            window.setContentSize(controller.view.fittingSize)
        } else {
            window.contentViewController = NSHostingController(rootView: content(model, pullRequests: arguments.dropFirst(8).contains("prs")))
            window.setContentSize(NSSize(width: width, height: height))
        }
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(1500))

        // Live vibrancy samples the screen, which an offscreen capture does not have.
        func flatten(_ view: NSView) {
            if let effect = view as? NSVisualEffectView {
                effect.blendingMode = .withinWindow
                effect.state = .inactive
                effect.material = .windowBackground
            }
            view.subviews.forEach(flatten)
        }
        let frameView = window.contentView!.superview!
        flatten(frameView)
        try await Task.sleep(for: .milliseconds(300))
        let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)!
        frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output)
        print(output.path)
        exit(0)
    }

    /// The window, or with `pullRequests` only the open repository, its branches given pull requests in every
    /// state: the demo's remotes are folders, not GitHub, so this stands in for gh's answer.
    private static func content(_ model: WorkspaceModel, pullRequests: Bool) -> AnyView {
        guard pullRequests, let repository = model.selectedRepository else { return AnyView(MainWindowView(model: model)) }
        let samples: [(PullRequestInfo.State, PullRequestInfo.Checks, PullRequestInfo.Review)] = [
            (.open, .failing, .changesRequested), (.open, .passing, .approved), (.draft, .running, .none),
            (.merged, .passing, .approved), (.closed, .none, .none), (.open, .running, .none)
        ]
        let branches = repository.places.compactMap { $0.branch != nil ? $0.branchName : nil }
        let stand = branches.enumerated().map { index, name in
            let (state, checks, review) = samples[index % samples.count]
            return (name, PullRequestInfo(
                number: 40 + index, title: "Change on \(name)", state: state, checks: checks, review: review,
                url: URL(string: "https://github.com/demo/\(repository.name)/pull/\(40 + index)")!, updatedAt: Date()
            ))
        }
        let view = RepositoryView(model: model, repository: repository, pullRequests: Dictionary(stand) { first, _ in first })
        return AnyView(view.textRole(.primary))
    }
}
