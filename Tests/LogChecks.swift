import AppKit

extension Checks {
    @MainActor static func logChecks(_ service: Service) throws {
        let buffer = LogBuffer()
        let scroll = buffer.makeView()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard let view = scroll.documentView as? NSTextView, view.isSelectable, !view.isEditable else {
            throw PortsideError("Missing read-only text selection.")
        }
        func line(_ id: Int, _ message: String) -> ProjectLine {
            ProjectLine(id: id, serviceID: service.id, time: Date(timeIntervalSince1970: Double(id)),
                        text: message, complete: true)
        }
        func show(_ lines: [ProjectLine], search: String = "") {
            buffer.update(.project([service], lines, nil, search), follow: true)
        }
        let rows = [line(1, "first 🐦"), line(2, "second"), line(3, "third")]
        show(rows)
        let full = view.string as NSString
        let start = full.range(of: "first").location
        let end = NSMaxRange(full.range(of: "second"))
        guard start != NSNotFound, end > start else { throw PortsideError("Missing project output.") }
        let selection = NSRange(location: start, length: end - start)
        view.setSelectedRange(selection)
        let expected = full.substring(with: selection)
        let next = [rows[1], rows[2], line(4, "fourth")]
        show(next)
        guard view.selectedRange() == selection, buffer.copy(to: board), board.string(forType: .string) == expected else {
            throw PortsideError("Streaming logs changed the selection or copied the wrong rows.")
        }
        board.clearContents()
        guard view.writeSelection(to: board, types: view.writablePasteboardTypes), board.string(forType: .string) == expected else {
            throw PortsideError("The native text view could not copy a multiline selection.")
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard !view.string.hasPrefix("\n"), !view.string.contains("first"), view.string.hasSuffix("fourth"),
              view.string.split(separator: "\n").count == 3 else { throw PortsideError("Log rollover failed.") }
        show([rows[2], line(4, "fourth complete"), line(5, "fifth")])
        guard view.string.split(separator: "\n").count == 3, view.string.contains("fourth complete"),
              view.string.hasSuffix("fifth") else { throw PortsideError("Partial line refresh failed.") }
        show([rows[2]], search: "third")
        guard buffer.copy(to: board), board.string(forType: .string) == view.string,
              view.string.hasSuffix("third"), !view.string.contains("second") else {
            throw PortsideError("Filtered copy included hidden output.")
        }
        buffer.update(.service(service.id, "one\n"), follow: true)
        buffer.update(.service(service.id, "one\ntwo"), follow: true)
        view.selectAll(nil)
        guard buffer.copy(to: board), board.string(forType: .string) == "one\ntwo" else {
            throw PortsideError("Service select all or copy failed.")
        }
        buffer.update(.service(service.id, ""), follow: true)
        guard view.string.isEmpty, !buffer.copy(to: board) else { throw PortsideError("Clear left stale output.") }
        print("Passed native multiline copy, filtered copy, select all, streaming, rollover and clear.")
    }
}
