import AppKit
import SwiftUI

@main
struct TokenTrackerTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("fixture.py")
        let json = #"{"generated_at":1800000000,"sources":[{"id":"codex","name":"Codex","windows":[{"id":"24h","start":1799913600,"total":3000,"cached":1000,"rows":[{"name":"小林","tokens":2100,"share":0.7,"cached":600,"input":1700,"output":400},{"name":"小夏","tokens":900,"share":0.3,"cached":400,"input":700,"output":200}],"note":""},{"id":"reset","start":1799900000,"total":3000,"cached":1000,"rows":[{"name":"小林","tokens":2100,"share":0.7,"cached":600,"input":1700,"output":400},{"name":"小夏","tokens":900,"share":0.3,"cached":400,"input":700,"output":200}],"note":""},{"id":"weekly","start":1799900000,"total":3000,"cached":1000,"rows":[],"note":""},{"id":"1h","start":1799996400,"total":600,"cached":200,"rows":[{"name":"小夏","tokens":600,"share":1,"cached":200,"input":500,"output":100}],"note":""}],"note":""},{"id":"claude","name":"Claude","windows":[],"note":"未记录"}],"note":""}"#
        try Data(("print(" + String(reflecting: json) + ")").utf8).write(to: script)
        let store = TokenTrackerStore(script: script)
        let host = NSHostingView(rootView: TokenTrackerView(tracker: store))
        host.frame = NSRect(x: 0, y: 0, width: 418, height: 500)
        host.layoutSubtreeIfNeeded()
        store.start()
        for _ in 0..<3000 {
            if !store.loading { break }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        precondition(store.report?.sources.count == 2 && !store.failed)
        precondition(store.report?.sources[0].windows[0].rows[0].tokens == 2100)
        precondition(store.report?.sources[0].windows[1].start == 1799900000)
        if let preview = ProcessInfo.processInfo.environment["TOKEN_PREVIEW"] {
            let panel = NSPanel(contentRect: NSRect(x: -12000, y: -12000, width: 418, height: 500),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let previewHost = NSHostingView(rootView: TokenTrackerView(tracker: store)
                .frame(width: 418, height: 500).background(Color.white).environment(\.colorScheme, .light))
            panel.contentView = previewHost
            panel.orderBack(nil)
            try? await Task.sleep(nanoseconds: 700_000_000)
            previewHost.layoutSubtreeIfNeeded()
            previewHost.displayIfNeeded()
            if let bitmap = previewHost.bitmapImageRepForCachingDisplay(in: previewHost.bounds) {
                previewHost.cacheDisplay(in: previewHost.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: preview))
            }
            panel.orderOut(nil)
        }
        store.stop()
        let bad = TokenTrackerStore(script: dir.appendingPathComponent("missing.py"))
        bad.refresh()
        for _ in 0..<3000 {
            if !bad.loading { break }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        precondition(bad.failed)
        print("PASS hosted tracker, async subprocess, multiple sources, unknown reset, failure")
    }
}
