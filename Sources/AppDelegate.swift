import AppKit
import Carbon.HIToolbox
import ServiceManagement
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem!
    private let recorder = Recorder()
    private let encodeQueue = DispatchQueue(label: "timelapse.encode", qos: .utility)

    private var recordingStart: Date?
    private var sessionFPS: Int32 = 30
    private var frames = 0
    private var displayCount = 0
    private var encodingJobs = 0
    private var lastOutputs: [URL] = []
    private var terminating = false
    private var clockTimer: Timer?
    private var hotKey: HotKey?
    private static let hotKeyLabel = "⌃⌥⌘T"

    private var screensAsleep = false
    private var screenLocked = false
    private var screensaverOn = false
    private var paused: Bool { screensAsleep || screenLocked || screensaverOn }

    // Overridable: defaults write com.local.TimelapseRecorder interval -float 5 / fps -int 30
    private var interval: TimeInterval {
        let v = UserDefaults.standard.double(forKey: "interval")
        return v > 0 ? v : 5
    }
    private var fps: Int32 {
        let v = UserDefaults.standard.integer(forKey: "fps")
        return v > 0 ? Int32(v) : 30
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }

        recorder.onFrame = { [weak self] n, displays in
            self?.frames = n
            self?.displayCount = displays
            self?.refreshUI()
        }
        recorder.onCaptureProblem = { [weak self] in
            self?.notify(title: "Screen capture failed",
                         body: "Several captures in a row failed. Check System Settings → Privacy & Security → Screen & System Audio Recording.")
        }

        // ⌃⌥⌘T toggles recording even when the icon is hidden behind the notch.
        hotKey = HotKey(keyCode: kVK_ANSI_T, modifiers: controlKey | optionKey | cmdKey) { [weak self] in
            self?.hotKeyPressed()
        }

        observeScreenState()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        refreshUI()
        recoverLeftoverSessions()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quitting mid-recording still produces the video.
        if recordingStart != nil { stopRecording() }
        if encodingJobs > 0 {
            terminating = true
            return .terminateLater
        }
        return .terminateNow
    }

    // MARK: - Status item

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            statusItem.menu = buildMenu()
            statusItem.button?.performClick(nil)  // pops the menu up
            statusItem.menu = nil                 // so the next left click toggles again
        } else {
            toggleRecording()
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let info = NSMenuItem(title: statusDescription(), action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())

        let toggle = NSMenuItem(title: recordingStart == nil ? "Start Recording" : "Stop and Save to Desktop",
                                action: #selector(toggleRecording), keyEquivalent: hotKey == nil ? "" : "t")
        toggle.keyEquivalentModifierMask = [.control, .option, .command]
        toggle.target = self
        menu.addItem(toggle)

        let reveal = NSMenuItem(title: "Show Latest Video in Finder", action: #selector(revealLast), keyEquivalent: "")
        reveal.target = self
        reveal.isEnabled = lastOutputs.contains { FileManager.default.fileExists(atPath: $0.path) }
        menu.addItem(reveal)
        menu.addItem(.separator())

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit TimelapseRecorder", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    private func refreshUI() {
        guard let button = statusItem?.button else { return }
        let symbol: String
        var tint: NSColor?
        // Icon only, no elapsed-time text: a wider item is the first one macOS hides behind
        // the notch when the menu bar is crowded. Elapsed time is in the tooltip and menu.
        if recordingStart != nil {
            symbol = paused ? "pause.circle.fill" : "record.circle.fill"
            tint = paused ? .systemOrange : .systemRed
        } else if encodingJobs > 0 {
            symbol = "hourglass"
        } else {
            symbol = "record.circle"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "TimelapseRecorder")
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = tint
        button.title = ""
        button.toolTip = statusDescription()
    }

    private func statusDescription() -> String {
        if let start = recordingStart {
            let seconds = Double(frames) / Double(sessionFPS)
            var s = "Recording \(Self.formatElapsed(Date().timeIntervalSince(start)))"
            if displayCount > 1 { s += " · \(displayCount) displays" }
            s += " · \(frames) frames → \(String(format: "%.1f", seconds)) s of video"
            if paused { s += " (paused: screen locked or asleep)" }
            return s
        }
        if encodingJobs > 0 { return "Creating video…" }
        let key = hotKey == nil ? "" : " or press \(Self.hotKeyLabel)"
        return "Idle · 1 frame every \(Self.formatNumber(interval)) s · \(fps) fps · click\(key) to start"
    }

    // MARK: - Recording

    /// The icon may be hidden, so confirm a hotkey start with a notification
    /// (stopping already notifies when the video is saved).
    private func hotKeyPressed() {
        let wasRecording = recordingStart != nil
        toggleRecording()
        if !wasRecording && recordingStart != nil {
            notify(title: "Timelapse recording started", body: "Press \(Self.hotKeyLabel) again to stop and save to the Desktop.")
        }
    }

    @objc private func toggleRecording() {
        if recordingStart == nil { startRecording() } else { stopRecording() }
    }

    private func startRecording() {
        guard CGPreflightScreenCaptureAccess() else {
            requestScreenPermission()
            return
        }
        // Touch the Desktop now so the one-time "access Desktop folder" prompt shows up
        // at the start, not when the video is being saved.
        DispatchQueue.global(qos: .utility).async {
            _ = try? FileManager.default.contentsOfDirectory(atPath: SessionStore.desktop.path)
        }

        let start = Date()
        let dir: URL
        do {
            dir = try SessionStore.newSessionDir(start: start)
        } catch {
            notify(title: "Couldn't start recording", body: error.localizedDescription)
            return
        }
        recordingStart = start
        sessionFPS = fps
        frames = 0
        displayCount = 0
        recorder.setPaused(paused)
        recorder.start(in: dir, interval: interval)
        clockTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshUI()
        }
        refreshUI()
    }

    private func stopRecording() {
        guard let start = recordingStart else { return }
        recordingStart = nil
        clockTimer?.invalidate()
        clockTimer = nil
        encodingJobs += 1
        refreshUI()
        let fps = sessionFPS
        recorder.stop { [weak self] dir in
            guard let self else { return }
            guard let dir else {
                self.encodeFinished(outputs: [], error: nil, recovered: false)
                return
            }
            self.encode(sessionDir: dir, start: start, fps: fps, recovered: false)
        }
    }

    /// Encodes one video per recorded display. Caller must already have incremented `encodingJobs`.
    private func encode(sessionDir: URL, start: Date, fps: Int32, recovered: Bool) {
        encodeQueue.async {
            let (outputs, firstError) = SessionStore.encodeSession(sessionDir, start: start, fps: fps)
            DispatchQueue.main.async {
                self.encodeFinished(outputs: outputs, error: firstError, recovered: recovered)
            }
        }
    }

    private func encodeFinished(outputs: [URL], error: Error?, recovered: Bool) {
        encodingJobs -= 1
        if !outputs.isEmpty {
            lastOutputs = outputs
            let lines = outputs.map { url -> String in
                let onDesktop = url.deletingLastPathComponent().standardizedFileURL == SessionStore.desktop.standardizedFileURL
                return onDesktop ? "Desktop/\(url.lastPathComponent)" : "Couldn't write to the Desktop, saved to \(url.path)"
            }
            let title = recovered ? "Recovered an unfinished recording"
                : outputs.count > 1 ? "Saved timelapses of \(outputs.count) displays" : "Timelapse saved"
            notify(title: title, body: lines.joined(separator: "\n"), files: outputs)
        }
        if let error {
            notify(title: "Couldn't create video", body: "\(error.localizedDescription)\nThe frames were kept and will be retried on next launch.")
        } else if outputs.isEmpty && !recovered {
            notify(title: "Nothing was recorded", body: "Screen capture failed, so no video was created.")
        }
        refreshUI()
        if terminating && encodingJobs == 0 {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    private func recoverLeftoverSessions() {
        for session in SessionStore.leftoverSessions() {
            encodingJobs += 1
            encode(sessionDir: session.dir, start: session.start, fps: fps, recovered: true)
        }
        refreshUI()
    }

    // MARK: - Screen state (skip frames while locked / asleep / screensaver)

    private func observeScreenState() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = true; self?.pauseChanged()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = false; self?.pauseChanged()
        }
        let dnc = DistributedNotificationCenter.default()
        let pairs: [(String, ReferenceWritableKeyPath<AppDelegate, Bool>, Bool)] = [
            ("com.apple.screenIsLocked", \.screenLocked, true),
            ("com.apple.screenIsUnlocked", \.screenLocked, false),
            ("com.apple.screensaver.didstart", \.screensaverOn, true),
            ("com.apple.screensaver.didstop", \.screensaverOn, false),
        ]
        for (name, keyPath, value) in pairs {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?[keyPath: keyPath] = value
                self?.pauseChanged()
            }
        }
    }

    private func pauseChanged() {
        recorder.setPaused(paused)
        refreshUI()
    }

    // MARK: - Menu actions

    @objc private func revealLast() {
        let existing = lastOutputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(existing) }
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            notify(title: "Couldn't change Launch at Login", body: error.localizedDescription)
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Permission

    private func requestScreenPermission() {
        let defaults = UserDefaults.standard
        let askedBefore = defaults.bool(forKey: "askedScreenPermission")
        defaults.set(true, forKey: "askedScreenPermission")
        // First time: the system dialog is enough. Afterwards it no longer appears, so explain.
        CGRequestScreenCaptureAccess()
        guard askedBefore else { return }

        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Screen Recording permission needed"
        alert.informativeText = "Turn on TimelapseRecorder in System Settings → Privacy & Security → Screen & System Audio Recording, choose \"Quit & Reopen\", then click the menu bar icon again.\n\nIf it is already on (an update invalidates the old permission), turn it off and on again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Notifications

    private func notify(title: String, body: String, files: [URL] = []) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                Self.scriptNotify(title: title, body: body)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            if !files.isEmpty { content.userInfo = ["paths": files.map(\.path)] }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// Fallback when notification permission is off: no click action, but still visible.
    private static func scriptNotify(title: String, body: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                       "-e", "end run", title, body]
        try? p.run()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let paths = response.notification.request.content.userInfo["paths"] as? [String] {
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
            }
        }
        completionHandler()
    }

    // MARK: - Formatting

    private static func formatElapsed(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private static func formatNumber(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(v)
    }
}
