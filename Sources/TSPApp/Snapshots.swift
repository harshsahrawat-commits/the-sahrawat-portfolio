#if DEBUG
import SwiftUI
import AppKit

/// Debug builds only: with TSP_SNAPSHOT_DIR set, the app photographs each of its own screens and quits.
/// The app captures only its own window, so no screen-recording permission is involved.
@MainActor
enum Snapshots {
    static func runIfRequested(_ app: AppState) {
        // Only ever photographs a throwaway folder of made-up data, never the real data.
        guard let dir = ProcessInfo.processInfo.environment["TSP_SNAPSHOT_DIR"], AppState.throwaway != nil else { return }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if let w = NSApp.windows.first(where: { $0.isVisible }) {
                w.setContentSize(NSSize(width: 1440, height: 900))
                w.center()
            }
            if ProcessInfo.processInfo.environment["TSP_SNAPSHOT_SWITCH"] == "1" {
                // Settings → "Show the sample family", then "Remove sample data", as Harsh would.
                app.locked = false
                await app.showSample()
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("switch-1-sample.png"))
                await app.removeSample()
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("switch-2-real.png"))
                NSApp.terminate(nil)
                return
            }
            for screen in Screen.allCases {
                app.screen = screen
                app.openProperty = nil
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("\(screen.rawValue).png"))
            }
            app.screen = .properties
            if let first = try? await app.store.properties().first { app.openProperty = first.id }
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("property-detail.png"))
            app.openProperty = nil
            app.screen = .home
            // The folded menu and the hidden "Needs you" tile.
            let defaults = UserDefaults.standard
            let navWide = defaults.object(forKey: "tsp.navWide"), needsOpen = defaults.object(forKey: "tsp.needsOpen")
            defaults.set(false, forKey: "tsp.navWide"); defaults.set(false, forKey: "tsp.needsOpen")
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("home-folded.png"))
            // Folded menu with "Needs you" open, on a page of cards (where a card once lost its left edge).
            defaults.set(true, forKey: "tsp.needsOpen")
            app.screen = .loans
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("loans-folded.png"))
            app.screen = .home
            defaults.set(navWide ?? true, forKey: "tsp.navWide"); defaults.set(needsOpen ?? true, forKey: "tsp.needsOpen")
            app.sheet = .settings
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            captureSheet(to: out.appendingPathComponent("settings.png"))
            app.sheet = .history
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            captureSheet(to: out.appendingPathComponent("history.png"))
            app.sheet = nil
            // The weekly reading's waiting list: two made-up files marked as waiting (throwaway data only).
            try? await app.engine.db.execute("""
            update documents set status = 'waiting', status_note = 'Waiting for Sunday''s reading'
            where id in (select id from documents where source = 'upload' order by id limit 2)
            """)
            app.screen = .upload
            await app.afterChange()
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("upload-waiting.png"))
            app.locked = true
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            capture(to: out.appendingPathComponent("lock.png"))
            NSApp.terminate(nil)
        }
    }

    static func capture(to url: URL) {
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }), let view = w.contentView else { return }
        save(view, url)
    }

    static func captureSheet(to url: URL) {
        guard let sheet = NSApp.windows.first(where: { $0.sheetParent != nil })?.contentView else { return }
        save(sheet, url)
    }

    static func save(_ view: NSView, _ url: URL) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
