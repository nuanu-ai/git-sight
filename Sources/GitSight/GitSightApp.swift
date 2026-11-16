import AppKit
import SwiftUI

@main
@MainActor
struct GitSightApp: App {
    private let model = WorkspaceModel()

    var body: some Scene {
        Window("Git Sight", id: "main") {
            MainWindowView(model: model)
                .onAppear { model.refreshIfStale() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshIfStale()
                }
        }
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Git Sight", action: Self.showAbout)
            }
            CommandGroup(after: .newItem) {
                Button("Choose Folder…", action: model.chooseRoot)
                    .keyboardShortcut("o")
                Button("Refresh", action: model.scan)
                    .keyboardShortcut("r")
                    .disabled(model.rootURL == nil || model.isScanning)
                Button("Refresh Pull Requests", action: model.refreshPullRequests)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.repositories.isEmpty || model.isReadingPullRequests)
            }
            TextSizeCommands()
            CommandGroup(before: .toolbar) {
                // Checked by default: the graph shows what VS Code shows. Unchecked, it shows every branch.
                Toggle("Only Checked-Out Branches", isOn: Binding(get: { !model.showsEveryBranch }, set: { model.showsEveryBranch = !$0 }))
                Divider()
            }
        }
    }

    /// The standard About panel. This is a personal build, so it says so and credits the project it forks.
    private static func showAbout() {
        let link = "github.com/nuanu-ai/git-sight"
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let credits = NSMutableAttributedString(string: "Personal fork of ", attributes: [.font: font, .paragraphStyle: paragraph])
        credits.append(NSAttributedString(string: link, attributes: [
            .link: URL(string: "https://\(link)")!,
            .font: font,
            .paragraphStyle: paragraph
        ]))
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApplication.shared.activate()
    }
}
