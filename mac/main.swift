import AppKit
import SwiftUI

/// FileConverter --to png [--out folder] [--quality 90] files...   Exit code = number of failures.
func commandLine(_ args: [String]) -> Int32 {
    let converter = Converter()
    let target = args.count > 1 ? args[1].lowercased() : ""
    var folder: URL?, quality = 90, failed: Int32 = 0, i = 2
    while i < args.count {
        if args[i] == "--out", i + 1 < args.count { folder = URL(fileURLWithPath: args[i + 1]); i += 2; continue }
        if args[i] == "--quality", i + 1 < args.count { quality = max(1, min(100, Int(args[i + 1]) ?? 90)); i += 2; continue }
        do { print(try converter.convert(URL(fileURLWithPath: args[i]), to: target, folder: folder, quality: quality).path) }
        catch {
            failed += 1
            FileHandle.standardError.write(Data("\(args[i]): \(error.localizedDescription)\n".utf8))
        }
        i += 1
    }
    return failed
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "File Converter"
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let i = CommandLine.arguments.firstIndex(of: "--tour"), i + 1 < CommandLine.arguments.count {
            tour(URL(fileURLWithPath: CommandLine.arguments[i + 1]), CommandLine.arguments[(i + 2)...].map { URL(fileURLWithPath: $0) })
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) { if !model.busy { model.add(urls) } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // Let a running job stop and tidy up before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !model.busy { return .terminateNow }
        model.finished = { NSApp.reply(toApplicationShouldTerminate: true) }
        model.converter.cancel()
        return .terminateLater
    }

    /// Used by the automatic Mac test: walks through the window and takes a screenshot of each step.
    private func tour(_ folder: URL, _ files: [URL]) {
        func shot(_ name: String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", folder.appendingPathComponent(name + ".png").path]
            try? p.run()
            p.waitUntilExit()
        }
        func after(_ seconds: Double, _ step: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: step) }
        after(2) {
            shot("1-empty")
            self.model.add(files)
            self.model.openPicker()
            after(1.5) {
                shot("2-formats")
                self.model.search = "mp"
                after(1) {
                    shot("3-search")
                    self.model.choose("png")
                    self.model.folder = folder.appendingPathComponent("converted")
                    self.model.finished = { after(1) { shot("4-converted"); print(self.model.summary); NSApp.terminate(nil) } }
                    after(1) { self.model.start() }
                }
            }
        }
    }
}

func makeMenu() -> NSMenu {
    let bar = NSMenu(), app = NSMenu(), edit = NSMenu(title: "Edit"), window = NSMenu(title: "Window")
    app.addItem(withTitle: "Hide File Converter", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(withTitle: "Quit File Converter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    for menu in [app, edit, window] {
        let item = NSMenuItem()
        item.submenu = menu
        bar.addItem(item)
    }
    return bar
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--to" { exit(commandLine(arguments)) }

let delegate = AppDelegate()
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.mainMenu = makeMenu()
application.delegate = delegate
application.run()
