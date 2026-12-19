import AppKit
import SwiftUI

// Only compiled by scripts/screenshots.sh. No settings, live services or desktop capture.
@main
enum Screenshots {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.applicationIconImage = NSImage(contentsOfFile: "Artwork/Portside.icns")
        let services = [
            Service(name: "Storefront", project: "Orchard", folder: "/Projects/orchard/web", command: "pnpm run dev", port: 5173),
            Service(name: "Catalog API", project: "Orchard", folder: "/Projects/orchard/api", command: "flask run --port 4100", port: 4100),
            Service(name: "Search", project: "Orchard", folder: "/Projects/orchard/search", command: "node index.js", port: 4101),
            Service(name: "Dashboard", project: "Beacon", folder: "/Projects/beacon/app", command: "vite --port 3000", port: 3000),
            Service(name: "Events API", project: "Beacon", folder: "/Projects/beacon/events", command: "npm start", port: 3100)
        ]
        var processes = [Int32: LocalProcess]()
        var listeners = [LocalListener]()
        func process(_ pid: Int32, _ parent: Int32, _ name: String, _ folder: String, _ memory: UInt64,
                     _ cpu: Double, _ port: Int? = nil) {
            processes[pid] = LocalProcess(pid: pid, parent: parent, group: pid, uid: getuid(),
                name: name, cwd: folder, started: 1000000, memory: memory * 1048576, cpu: cpu)
            if let port { listeners.append(LocalListener(pid: pid, port: port, address: "127.0.0.1")) }
        }
        process(3201, 1, "Portside", "/", 76, 0.4)
        process(3243, 3201, "node", services[0].folder, 436, 2.6, 5173)
        process(3244, 3201, "Python", services[1].folder, 228, 1.8, 4100)
        process(3257, 3201, "node", services[2].folder, 117, 0.5, 4101)
        process(3264, 3201, "node", services[3].folder, 365, 3.2, 3000)
        process(3774, 1, "postgres", "/Projects/data", 162, 0.3, 5432)
        process(3920, 1, "redis-server", "/Projects/data", 34, 0.2, 6379)
        process(4071, 1, "zsh", "/Projects", 16, 0.0)
        process(4108, 4071, "python3", "/Projects/docs", 95, 1.2, 9000)
        let snapshot = SystemSnapshot(processes: processes, listeners: listeners,
            pressure: "Normal", swapBytes: 128 * 1048576, error: nil)
        let logs = [
            services[0].id: "Local  http://localhost:5173\nGET /products  200  12ms\nUpdated src/Storefront.tsx\n",
            services[1].id: "GET /products  200  18ms\nGET /categories  200  7ms\nGET /products/42  200  4ms\n",
            services[2].id: "Ready on port 4101\nIndexed 248 products\nGET /search?q=plum  200  3ms\n",
            services[3].id: "Ready on port 3000\n"
        ]
        let store = Store.preview(services: services, sample: snapshot, logs: logs)
        for (page, name, dark) in [(Section.services, "services", false), (.project("Orchard"), "project", true),
                                    (.ports, "ports", false), (.processes, "activity", true), (.startup, "startup", false)] {
            store.page = page
            if page == .services { store.selected = services[3].id }
            if page == .project("Orchard") { store.showProjectLogs = true }
            try render(Dashboard(store: store), name, size: NSSize(width: 1110, height: 792), dark: dark)
        }
        let guide = GuideView(topic: .folders, step: 2) {}
        let fit = NSHostingView(rootView: guide).fittingSize
        try render(guide, "guide", size: NSSize(width: 332, height: ceil(fit.height)), dark: true)
    }

    @MainActor static func render<V: View>(_ content: V, _ name: String, size: NSSize, dark: Bool) throws {
        let rect = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = appearance
        let view = NSHostingView(rootView: content.environment(\.colorScheme, dark ? .dark : .light))
        window.contentView = view
        view.frame = rect
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        view.layoutSubtreeIfNeeded()
        let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2 * Int(size.width), pixelsHigh: 2 * Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        pixels.size = size
        appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: pixels) }
        let path = URL(fileURLWithPath: "Docs/\(name).png")
        let png = pixels.representation(using: .png, properties: [:])!
        // Publish only rendering chunks. Ignore optional EXIF, comments and text
        // that encoders may add on different macOS versions.
        var clean = Data(png.prefix(8))
        var offset = 8
        while offset + 12 <= png.count {
            let size = png[offset..<(offset + 4)].reduce(0) { ($0 << 8) + Int($1) }
            let tag = String(decoding: png[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let end = offset + size + 12
            guard end <= png.count else { throw PortsideError("Invalid PNG chunk.") }
            if ["IHDR", "PLTE", "IDAT", "IEND", "sRGB", "tRNS", "gAMA", "cHRM", "pHYs"].contains(tag) {
                clean.append(png[offset..<end])
            }
            offset = end
        }
        try clean.write(to: path)
        print("Rendered", path.lastPathComponent)
    }
}
