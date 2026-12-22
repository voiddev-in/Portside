import AppKit
import SwiftUI

enum LogOutput: Equatable {
    case service(UUID, String)
    case project([Service], [ProjectLine], UUID?, String)

    var isEmpty: Bool {
        switch self {
        case .service(_, let text): return text.isEmpty
        case .project(_, let lines, _, _): return lines.isEmpty
        }
    }

    func sameSource(as other: LogOutput?) -> Bool {
        switch (self, other) {
        case let (.service(id, _), .service(old, _)): return id == old
        case let (.project(items, _, source, query), .project(previous, _, oldSource, oldQuery)):
            return items == previous && source == oldSource && query == oldQuery
        default: return false
        }
    }
}

struct LogConsole: View {
    let buffer: LogBuffer
    let output: LogOutput
    let follow: Bool
    let placeholder: String

    var body: some View {
        NativeLogView(buffer: buffer, output: output, follow: follow)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in buffer.scrollIfFollowing() }
            .overlay(alignment: .topLeading) {
                if output.isEmpty {
                    Text(placeholder).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary).padding(12).allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct NativeLogView: NSViewRepresentable {
    let buffer: LogBuffer
    let output: LogOutput
    let follow: Bool

    func makeNSView(context: Context) -> NSScrollView { buffer.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        buffer.update(output, follow: follow)
    }
}

struct CopyLogsButton: View {
    let buffer: LogBuffer
    @State private var copied = false

    var body: some View {
        Button {
            copied = buffer.copy(to: .general)
            if !copied { NSSound.beep() }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                .frame(minWidth: 64)
        }
        .controlSize(.small)
        .help("Copy selected text, or all matching logs if nothing is selected")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copied = false }
        }
    }
}

// Keep a single native document so mouse selections, the context menu and
// the Edit menu's Copy and Select All actions work across wrapped lines.
@MainActor
final class LogBuffer: NSObject, ObservableObject, NSTextViewDelegate {
    private weak var textView: NSTextView?
    private var rendered: LogOutput?
    private var pending: LogOutput?
    private var follow = true
    private var rowLengths: [Int] = []
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        #if SCREENSHOTS
        f.timeZone = TimeZone(secondsFromGMT: 0)
        #endif
        return f
    }()

    func makeView() -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isHorizontallyResizable = false
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 8, height: 11)
        text.setAccessibilityLabel("Log output")
        text.delegate = self
        textView = text
        rendered = nil
        pending = nil
        return scroll
    }

    func copy(to pasteboard: NSPasteboard) -> Bool {
        guard let textView, !textView.string.isEmpty else { return false }
        let selection = textView.selectedRange()
        let value = selection.length > 0 ? (textView.string as NSString).substring(with: selection) : textView.string
        pasteboard.clearContents()
        return pasteboard.setString(value, forType: .string)
    }

    func scrollIfFollowing() {
        guard follow, let textView, textView.selectedRange().length == 0 else { return }
        textView.scrollToEndOfDocument(nil)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard pending != nil, textView?.selectedRange().length == 0 else { return }
        // Finish the mouse event before changing the document underneath it.
        DispatchQueue.main.async { [weak self] in
            guard let self, let pending = self.pending else { return }
            self.update(pending, follow: self.follow)
        }
    }

    func update(_ output: LogOutput, follow: Bool) {
        guard let textView, let storage = textView.textStorage else { return }
        let resumed = follow && !self.follow
        self.follow = follow
        let sameSource = output.sameSource(as: rendered)
        // Retain only the newest snapshot while the user is selecting text.
        // The bounded log may drop its first rows while a drag is in progress.
        if sameSource && !output.isEmpty && textView.selectedRange().length > 0 {
            pending = output
            return
        }
        pending = nil
        guard output != rendered else {
            if resumed { scrollIfFollowing() }
            return
        }
        if !sameSource || output.isEmpty { textView.setSelectedRange(NSRange(location: 0, length: 0)) }
        storage.beginEditing()
        switch output {
        case .service(_, let value):
            let old = storage.string
            let append = sameSource && value.hasPrefix(old)
            if !append { storage.deleteCharacters(in: NSRange(location: 0, length: storage.length)) }
            let suffix = append ? (value as NSString).substring(from: storage.length) : value
            storage.append(NSAttributedString(string: suffix, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.labelColor
            ]))
        case .project(let services, let lines, _, _):
            var previous: [ProjectLine] = []
            if sameSource, case .project(_, let old, _, _) = rendered { previous = old }
            updateRows(lines, previous: previous, services: services, storage: storage)
        }
        storage.endEditing()
        rendered = output
        scrollIfFollowing()
    }

    private func updateRows(_ lines: [ProjectLine], previous: [ProjectLine],
                            services: [Service], storage: NSTextStorage) {
        // Trim expired entries and keep the common prefix, including its styling.
        // A partial line may be updated in place before the end of the stream.
        let dropped = previous.firstIndex { $0.id == lines.first?.id } ?? previous.count
        if dropped > 0 {
            storage.deleteCharacters(in: NSRange(location: 0, length: rowLengths.prefix(dropped).reduce(0, +)))
            rowLengths.removeFirst(dropped)
        }
        let keep = zip(previous.dropFirst(dropped), lines).prefix { $0 == $1 }.count
        let offset = rowLengths.prefix(keep).reduce(0, +)
        storage.deleteCharacters(in: NSRange(location: offset, length: storage.length - offset))
        rowLengths = Array(rowLengths.prefix(keep))
        let colors: [NSColor] = [.systemTeal, .systemBlue, .systemOrange, .systemPurple, .systemPink]
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacing = 4
        paragraph.headIndent = 184
        paragraph.tabStops = [72, 184].map { NSTextTab(textAlignment: .left, location: $0) }
        for (index, line) in lines.enumerated().dropFirst(keep) {
            guard let source = services.firstIndex(where: { $0.id == line.serviceID }) else { continue }
            let start = storage.length
            let stamp = Self.clock.string(from: line.time)
            let name = services[source].name
            let row = NSMutableAttributedString(string: (index == 0 ? "" : "\n") + stamp + "\t" + name + "\t" + line.text,
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                             .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
            let timeStart = index == 0 ? 0 : 1
            row.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                             range: NSRange(location: timeStart, length: stamp.utf16.count))
            row.addAttributes([.foregroundColor: colors[source % colors.count],
                               .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)],
                              range: NSRange(location: timeStart + stamp.utf16.count + 1, length: name.utf16.count))
            storage.append(row)
            rowLengths.append(storage.length - start)
        }
        if dropped > 0 && keep > 0 {
            storage.deleteCharacters(in: NSRange(location: 0, length: 1))
            rowLengths[0] -= 1
        }
    }
}
