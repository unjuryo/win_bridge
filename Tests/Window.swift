import AppKit

@main struct WindowTests {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let live=CommandLine.arguments.contains("--live")
        let profile = live ? Settings.localProfile()! : Settings()
        UserDefaults.standard.register(defaults:["profile":try JSONEncoder().encode(profile)])
        let c = Controller()
        defer {try? FileManager.default.removeItem(at:c.scratch)}
        app.delegate = c
        c.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
        precondition(!c.changed && c.phase == .idle)
        let panel = app.windows.first { $0.title == "wingames" }!
        precondition(panel.isVisible)
        for phase in [Phase.idle, .streaming, .failed] {
            c.phase = phase
            for visible in [true,false] {
                if !visible { panel.orderOut(nil) }
                precondition(!c.applicationShouldHandleReopen(app,hasVisibleWindows:visible))
                precondition(panel.isVisible && c.phase == phase)
            }
        }
        precondition(c.applicationDockMenu(app)?.items.first?.title == "性能监控…")
        c.phase = .streaming
        let menu = NSMenu()
        c.menuNeedsUpdate(menu)
        precondition(menu.items.contains(where: { $0.title == "性能监控…" && $0.tag == 8 }))
        precondition(app.mainMenu?.items.first?.title == "wingames")
        c.phase = .streaming
        c.showHUD()
        precondition(c.showingHUD && c.phase == .streaming)
        RunLoop.main.run(until:Date().addingTimeInterval(live ? 3.0 : 0.8))
        guard let sheet = panel.attachedSheet, let content = sheet.contentView else { fatalError("HUD sheet not shown") }
        precondition(sheet.isVisible && content.bounds.width > 420)
        if CommandLine.arguments.contains("--snapshot") {
            let bounds=content.bounds
            let bitmap=content.bitmapImageRepForCachingDisplay(in:bounds)!
            content.cacheDisplay(in:bounds,to:bitmap)
            try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/hud-sheet.png"))
        }
        c.showingHUD = false
        RunLoop.main.run(until:Date().addingTimeInterval(0.5))
        precondition(c.phase == .streaming && panel.attachedSheet == nil)
        if !live {
            try FileManager.default.createDirectory(at:c.scratch,withIntermediateDirectories:true)
            let fake=c.scratch.appendingPathComponent("test-player")
            let log="/tmp/Moonlight-\(Int.random(in:100000000000...999999999999)).log"
            try Data().write(to:URL(fileURLWithPath:log),options:.withoutOverwriting)
            defer {try? FileManager.default.removeItem(atPath:log)}
            let source="""
            #!/bin/sh
            set -eu
            echo 'Video stream is 3840x2160x120 (format 0x100)' >> '\(log)'
            echo "Renderer 'Metal' chosen" >> '\(log)'
            echo 'Session log \(log)' >&2
            sleep 1.4
            echo '00:00:02 - SDL Error (0): VK_ERROR_DEVICE_LOST' >> '\(log)'
            exec sleep 6
            """
            try source.write(to:fake,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:fake.path)
            c.phase = .launching
            try c.launch(profile,false)
            RunLoop.main.run(until:Date().addingTimeInterval(1))
            precondition(c.phase == .streaming && c.note.contains("Metal"), "Unexpected player state \(c.phase.rawValue) · \(c.note)")
            precondition(!FileManager.default.fileExists(atPath:c.scratch.appendingPathComponent("renderer-lease.json").path))
            RunLoop.main.run(until:Date().addingTimeInterval(1.6))
            precondition(c.phase == .failed && c.note.contains("设备丢失"))
            precondition(c.archive.load().count==1 && c.archive.load().first?.failed == true)
            print("Offline client launch, renderer restoration and device loss handling passed")
        }
        print("Window launch, reopen and HUD tests passed")
    }
}
