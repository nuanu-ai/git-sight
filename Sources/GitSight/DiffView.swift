import AppKit
import GitSightCore
import SwiftUI

/// The pane under the graph or the file list: one file's diff, or its picture before and after,
/// opened by a click on the file.
struct DiffPane: View {
    let file: CommitFileSnapshot
    /// Nil while it loads.
    let diff: FileDiff?
    let error: String?
    /// The file's context menu, as its row has it.
    let actions: FileActions
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        let path = file.path as NSString
        return HStack(spacing: 6) {
            Text(path.lastPathComponent)
                .fontWeight(.semibold)
                .lineLimit(1)
                .layoutPriority(1)
            Text(path.deletingLastPathComponent)
                .textRole(.secondary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let diff, !diff.isBinary, diff.images?.isShown != true {
                // What changed at a glance; a side with nothing is left out.
                let added = diff.lines.count { $0.kind == .added }
                let removed = diff.lines.count { $0.kind == .removed }
                if added > 0 { Text("+\(added)").foregroundStyle(.green) }
                if removed > 0 { Text("−\(removed)").foregroundStyle(.red) }
            }
            Spacer(minLength: 8)
            Button(action: close) {
                Image(systemName: "xmark").accessibilityLabel("Close diff")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .help("Close (Esc)")
        }
        .textRole(.secondary)
        .monospacedDigit()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .contextMenu { actions }
        .help(file.path)
    }

    @ViewBuilder
    private var content: some View {
        if let error {
            ContentUnavailableView("Couldn't read the diff", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if let diff {
            if let images = diff.images, images.isShown {
                PictureDiff(images: images)
                    .contextMenu { actions }
            } else {
                VStack(spacing: 0) {
                    if diff.images != nil {
                        // The lines below are the pointer's own.
                        Text("This picture is stored in Git LFS. Only a pointer to it is here.")
                            .textRole(.secondary)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        Divider()
                    }
                    text(diff)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private func text(_ diff: FileDiff) -> some View {
        if diff.isBinary {
            ContentUnavailableView("Binary file", systemImage: "doc", description: Text("There are no lines to compare."))
        } else if diff.lines.isEmpty, diff.isTruncated {
            ContentUnavailableView("Too large to show", systemImage: "doc", description: Text("Even the first line is too long to show."))
        } else if diff.lines.isEmpty {
            ContentUnavailableView("The text is the same", systemImage: "doc", description: Text("Only the file's permissions or mode changed."))
        } else {
            DiffLines(diff: diff)
        }
    }
}

/// The picture before and after, side by side as VS Code shows them; one picture for a file added or deleted.
private struct PictureDiff: View {
    let images: ImageDiff

    var body: some View {
        HStack(spacing: 16) {
            if let before = images.before {
                side(before, name: images.after == nil ? "Deleted" : "Before")
            }
            if let after = images.after {
                side(after, name: images.before == nil ? "New" : "After")
            }
        }
        .padding(16)
        .contentShape(Rectangle())
    }

    private func side(_ version: ImageVersion, name: String) -> some View {
        VStack(spacing: 8) {
            switch version {
            case .picture(let image, let width, let height, let bytes):
                // One point for each pixel at most, as VS Code shows it, and less where the pane is smaller.
                Image(image, scale: 1, label: Text("Picture, \(name.lowercased())"))
                    .resizable()
                    .interpolation(.high)
                    .background { Checkerboard() }
                    .frame(maxWidth: CGFloat(width), maxHeight: CGFloat(height))
                    .aspectRatio(CGSize(width: width, height: height), contentMode: .fit)
                caption(name, "\(width) × \(height)", Self.size(bytes))
            case .tooManyBytes(let bytes):
                note("Too large to show", "Pictures over \(Self.size(ImageVersion.byteLimit)) are not loaded.")
                caption(name, Self.size(bytes))
            case .tooManyPixels(let width, let height):
                note("Too large to show", "Pictures over \(ImageVersion.pixelLimit / 1_000_000) megapixels are not loaded.")
                caption(name, "\(width) × \(height)")
            case .lfsPointer:
                note("Stored in Git LFS", "Only a pointer to the picture is here.")
                caption(name)
            case .notAPicture:
                note("Not a picture", "The file's contents don't match its name.")
                caption(name)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func note(_ title: String, _ text: String) -> some View {
        VStack(spacing: 4) {
            Text(title).fontWeight(.semibold)
            Text(text)
                .textRole(.secondary)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }

    /// On one line, or with the name over the sizes where the pane is narrow.
    private func caption(_ name: String, _ sizes: String...) -> some View {
        let sizes = sizes.joined(separator: " · ")
        return ViewThatFits(in: .horizontal) {
            Text(sizes.isEmpty ? name : "\(name) · \(sizes)")
            VStack(spacing: 2) {
                Text(name)
                Text(sizes)
            }
        }
        .textRole(.secondary)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private static func size(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file))
    }
}

/// Behind a picture, so what is transparent in it reads as such in light and dark.
private struct Checkerboard: View {
    var body: some View {
        Image(size: CGSize(width: 16, height: 16)) { context in
            context.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 16)), with: .color(.gray.opacity(0.12)))
            for origin in [CGPoint.zero, CGPoint(x: 8, y: 8)] {
                context.fill(Path(CGRect(origin: origin, size: CGSize(width: 8, height: 8))), with: .color(.gray.opacity(0.2)))
            }
        }
        .resizable(resizingMode: .tile)
        .accessibilityHidden(true)
    }
}

/// Unified diff lines with both sides' line numbers. Long lines wrap under their own text.
private struct DiffLines: View {
    let diff: FileDiff
    @AppStorage(TextRole.sizeKey) private var textSize = TextRole.standardSize

    var body: some View {
        let digits = String(diff.lines.compactMap { max($0.oldLine ?? 0, $0.newLine ?? 0) }.max() ?? 0).count
        // Monospaced digits are about 0.6 of the font size wide.
        let numberWidth = CGFloat(max(digits, 2)) * TextRole.secondary.size(base: textSize) * 0.62 + 12
        // A lazy stack sizes itself by the rows drawn so far, so a sideways scroll could never reach
        // a long line further down. Wrapping keeps every line inside the pane.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(diff.lines.enumerated()), id: \.offset) { _, line in
                    row(line, numberWidth: numberWidth)
                        .background(background(line.kind))
                }
                if diff.isTruncated {
                    // Fewer lines than the limit, or one less for a header left out, means that their size was what cut the diff.
                    Text(diff.lines.count < RepositoryInspector.diffLineLimit - 1 ? "The rest is too large to show" : "Showing the first \(diff.lines.count) lines")
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
            }
            .textRole(.secondary)
            .monospaced()
        }
    }

    private func row(_ line: DiffLine, numberWidth: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(line.oldLine, width: numberWidth)
            number(line.newLine, width: numberWidth)
            Text(marker(line.kind))
                .foregroundStyle(.secondary)
                .frame(width: numberWidth / 2)
            // Tabs as four spaces, so indentation lines up however the font measures a tab.
            Text(line.text.replacingOccurrences(of: "\t", with: "    "))
                .foregroundStyle(line.kind == .hunk ? Color.secondary : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 16)
        }
        .padding(.vertical, 1)
        .textSelection(.enabled)
    }

    private func number(_ value: Int?, width: CGFloat) -> some View {
        Text(value.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .frame(width: width, alignment: .trailing)
    }

    private func marker(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "−"
        case .hunk, .context: return ""
        }
    }

    private func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: return Color.green.opacity(0.16)
        case .removed: return Color.red.opacity(0.16)
        case .hunk: return Color.secondary.opacity(0.1)
        case .context: return .clear
        }
    }
}

/// A line between the content and the diff that drags to share the height between them.
struct PaneDivider: View {
    @Binding var fraction: Double
    let height: CGFloat

    var body: some View {
        Divider()
            .overlay {
                // A wider grip than the line itself, as macOS split views have.
                Color.clear
                    .frame(height: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(coordinateSpace: .named(PaneDivider.space)).onChanged { value in
                        guard height > 0 else { return }
                        fraction = min(0.85, max(0.2, 1 - value.location.y / height))
                    })
            }
    }

    static let space = "detail"
}
