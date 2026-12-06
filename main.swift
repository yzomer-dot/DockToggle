// DockToggle — Windows-style taskbar behaviour for the macOS Dock.
// Clicking the Dock icon of the app that is already in front hides it
// (or minimizes its windows). Clicking again brings it back (normal Dock behaviour).

import Cocoa
import ApplicationServices
import ServiceManagement

// MARK: - Debug log (~/Library/Logs/DockToggle.log)

func dlog(_ msg: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DockToggle.log")
    let line = "\(Date()) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - Settings

enum ToggleMode: String {
    case hide        // Cmd+H style — whole app hidden, restored with all windows
    case minimize    // Yellow-button style — windows go into the Dock
}

final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    var enabled: Bool {
        get { d.object(forKey: "enabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "enabled") }
    }
    var mode: ToggleMode {
        get { ToggleMode(rawValue: d.string(forKey: "mode") ?? "") ?? .minimize }
        set { d.set(newValue.rawValue, forKey: "mode") }
    }
}

// MARK: - Accessibility helpers

enum AX {
    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    static func pid(_ el: AXUIElement) -> pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(el, &p)
        return p
    }

    /// Standard windows of an app, filtered by minimized state.
    static func windows(of app: NSRunningApplication, minimized wanted: Bool) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        let windows: [AXUIElement] = attr(axApp, kAXWindowsAttribute) ?? []
        return windows.filter { w in
            let minimized: Bool = attr(w, kAXMinimizedAttribute) ?? false
            let subrole: String = attr(w, kAXSubroleAttribute) ?? ""
            return minimized == wanted && (subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole)
        }
    }
}

// MARK: - Dock click interception

final class DockWatcher {
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var swallowNextMouseUp = false
    private let systemWide = AXUIElementCreateSystemWide()

    func start() -> Bool {
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                let me = Unmanaged<DockWatcher>.fromOpaque(refcon!).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: refcon
        ) else { dlog("tapCreate FAILED"); return false }
        dlog("event tap created")

        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            if swallowNextMouseUp {
                swallowNextMouseUp = false
                return nil
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown:
            guard Settings.shared.enabled,
                  event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty,
                  let app = runningAppUnderDockClick(at: event.location)
            else { return Unmanaged.passUnretained(event) }

            let isFront = app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier
            let visible = AX.windows(of: app, minimized: false)

            if isFront && !visible.isEmpty {
                // Second click on the active app → send it away.
                swallowNextMouseUp = true
                DispatchQueue.main.async { Self.toggleAway(app, windows: visible) }
                return nil
            }

            if Settings.shared.mode == .minimize && visible.isEmpty && !app.isHidden {
                // Everything is minimized → bring all windows back (the Dock alone restores only one).
                let minimized = AX.windows(of: app, minimized: true)
                if !minimized.isEmpty {
                    swallowNextMouseUp = true
                    DispatchQueue.main.async { Self.restore(app, windows: minimized) }
                    return nil
                }
            }
            // Anything else: normal Dock behaviour.
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// The running app whose Dock icon is under the click, if any.
    private func runningAppUnderDockClick(at point: CGPoint) -> NSRunningApplication? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }

        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
              let element = hit,
              AX.pid(element) == dock.processIdentifier
        else { return nil }

        let subrole: String = AX.attr(element, kAXSubroleAttribute) ?? ""
        guard subrole == "AXApplicationDockItem" else { return nil }

        let apps = NSWorkspace.shared.runningApplications
        if let url: URL = AX.attr(element, kAXURLAttribute) {
            let path = url.standardizedFileURL.path
            if let app = apps.first(where: { $0.bundleURL?.standardizedFileURL.path == path }) { return app }
        }
        if let title: String = AX.attr(element, kAXTitleAttribute) {
            return apps.first { $0.localizedName == title && $0.activationPolicy == .regular }
        }
        return nil
    }

    private static func toggleAway(_ app: NSRunningApplication, windows: [AXUIElement]) {
        switch Settings.shared.mode {
        case .hide:
            app.hide()
        case .minimize:
            // Same as pressing the yellow button: the system plays the Genie/Scale animation.
            for w in windows {
                AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            }
        }
    }

    private static func restore(_ app: NSRunningApplication, windows: [AXUIElement]) {
        for w in windows.reversed() {
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        if let first = windows.first {
            AXUIElementPerformAction(first, kAXRaiseAction as CFString)
        }
        app.activate()
    }
}

// MARK: - Menu bar UI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let watcher = DockWatcher()
    private var started = false
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        dlog("launched, trusted=\(AXIsProcessTrusted())")
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(prompt) {
            startWatcher()
        } else {
            // Wait until the user grants Accessibility permission in System Settings.
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() {
                    dlog("permission granted")
                    t.invalidate()
                    self?.startWatcher()
                }
            }
        }
    }

    private func startWatcher() {
        started = watcher.start()
        updateIcon()
    }

    private func updateIcon() {
        let name = !started ? "exclamationmark.triangle"
                 : Settings.shared.enabled ? "dock.arrow.down.rectangle" : "dock.rectangle"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "DockToggle")
            ?? NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "DockToggle")
        img?.isTemplate = true
        statusItem.button?.image = img
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = Settings.shared

        if !started {
            let warn = NSMenuItem(title: "Needs Accessibility permission…", action: #selector(openAccessibility), keyEquivalent: "")
            warn.target = self
            menu.addItem(warn)
            menu.addItem(.separator())
        }

        let enabled = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabled.target = self
        enabled.state = s.enabled ? .on : .off
        menu.addItem(enabled)
        menu.addItem(.separator())

        let header = NSMenuItem(title: "Second click on Dock icon:", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for (title, mode) in [("Minimize windows (animated)", ToggleMode.minimize), ("Hide app", ToggleMode.hide)] {
            let item = NSMenuItem(title: title, action: #selector(setMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = s.mode == mode ? .on : .off
            item.indentationLevel = 1
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let uninstall = NSMenuItem(title: "Uninstall DockToggle…", action: #selector(uninstall), keyEquivalent: "")
        uninstall.target = self
        menu.addItem(uninstall)
        let quit = NSMenuItem(title: "Quit DockToggle", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func toggleEnabled() {
        Settings.shared.enabled.toggle()
        updateIcon()
    }

    @objc private func setMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let m = ToggleMode(rawValue: raw) {
            Settings.shared.mode = m
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change login item"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func uninstall() {
        let alert = NSAlert()
        alert.messageText = "Uninstall DockToggle?"
        alert.informativeText = "This will remove the Accessibility permission, disable Launch at Login, and move DockToggle to the Trash."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // Remove from Login Items
        try? SMAppService.mainApp.unregister()

        // Revoke Accessibility permission
        Process.launchedProcess(launchPath: "/usr/bin/tccutil",
                                arguments: ["reset", "Accessibility", "com.yaki.docktoggle"])

        // Move app bundle to Trash, then quit
        let appURL = Bundle.main.bundleURL
        NSWorkspace.shared.recycle([appURL]) { _, _ in
            NSApplication.shared.terminate(nil)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
