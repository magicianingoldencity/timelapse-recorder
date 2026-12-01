import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Every `interval` seconds, captures one JPEG of every connected display. Each display gets
/// its own sub-folder of the session (see `SessionStore`). All mutable state is confined to
/// `queue`, so a capture in flight always finishes before `stop` hands the folder to the encoder.
final class Recorder {
    /// Main thread: (ticks that produced at least one frame, number of displays seen so far).
    var onFrame: ((Int, Int) -> Void)?
    /// Main thread, once per session after several consecutive capture failures.
    var onCaptureProblem: (() -> Void)?

    private let queue = DispatchQueue(label: "timelapse.recorder", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var sessionDir: URL?
    private var ticks = 0
    private var displays: [CGDirectDisplayID: (dir: URL, frames: Int)] = [:]
    private var consecutiveFailures = 0
    private var reportedProblem = false
    private var paused = false
    private var activity: NSObjectProtocol?

    func start(in dir: URL, interval: TimeInterval) {
        queue.async { [self] in
            sessionDir = dir
            ticks = 0
            displays = [:]
            consecutiveFailures = 0
            reportedProblem = false
            // Without this, App Nap throttles timers of a background menu bar app.
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Timelapse recording")
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(100))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    /// Stops capturing. `completion` runs on the main thread after any in-flight capture
    /// has been written, with the session folder.
    func stop(completion: @escaping (URL?) -> Void) {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            if let a = activity { ProcessInfo.processInfo.endActivity(a) }
            activity = nil
            let dir = sessionDir
            sessionDir = nil
            DispatchQueue.main.async { completion(dir) }
        }
    }

    /// While paused (screen locked / asleep / screensaver) ticks are skipped instead of
    /// recording black or lock-screen frames.
    func setPaused(_ value: Bool) {
        queue.async { self.paused = value }
    }

    private func tick() {
        guard let session = sessionDir, !paused else { return }
        let shots = Self.captureAllDisplays(timeout: 10)
        guard !shots.isEmpty else {
            consecutiveFailures += 1
            if consecutiveFailures >= 3 && !reportedProblem {
                reportedProblem = true
                DispatchQueue.main.async { self.onCaptureProblem?() }
            }
            return
        }
        consecutiveFailures = 0
        var wroteAny = false
        for (id, image) in shots {
            guard let entry = displayEntry(for: id, in: session) else { continue }
            let url = entry.dir.appendingPathComponent(String(format: "%07d.jpg", entry.frames))
            if Self.writeJPEG(image, to: url) {
                displays[id]?.frames += 1
                wroteAny = true
            }
        }
        guard wroteAny else { return }
        ticks += 1
        let n = ticks, count = displays.count
        DispatchQueue.main.async { self.onFrame?(n, count) }
    }

    /// Folder for a display, created on its first frame. A display plugged in mid-session
    /// simply starts its own folder at that point.
    private func displayEntry(for id: CGDirectDisplayID, in session: URL) -> (dir: URL, frames: Int)? {
        if let entry = displays[id] { return entry }
        guard let dir = try? SessionStore.newDisplayDir(in: session, index: displays.count + 1,
                                                        name: Self.displayName(id)) else { return nil }
        displays[id] = (dir, 0)
        return displays[id]
    }

    /// Human-readable name as macOS shows it ("Built-in Retina Display", "DELL U2720Q", …).
    private static func displayName(_ id: CGDirectDisplayID) -> String {
        let lookup = {
            NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }?.localizedName
        }
        // NSScreen is main-thread API; the main thread never waits on `queue`, so this can't deadlock.
        let name = Thread.isMainThread ? lookup() : DispatchQueue.main.sync(execute: lookup)
        return name ?? (CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(id)")
    }

    private final class ShotBox: @unchecked Sendable {
        private let lock = NSLock()
        private var shots: [Int: (CGDirectDisplayID, CGImage)] = [:]
        func set(_ i: Int, _ shot: (CGDirectDisplayID, CGImage)) { lock.lock(); shots[i] = shot; lock.unlock() }
        func sorted() -> [(CGDirectDisplayID, CGImage)] {
            lock.lock(); defer { lock.unlock() }
            return shots.keys.sorted().compactMap { shots[$0] }
        }
    }

    /// Full-resolution screenshot of every display, cursor included, taken in parallel so the
    /// displays' frames line up in time. Main display first, then left to right. A display
    /// that fails or doesn't answer within `timeout` is just missing from this tick.
    private static func captureAllDisplays(timeout: TimeInterval) -> [(CGDirectDisplayID, CGImage)] {
        let box = ShotBox()
        let done = DispatchSemaphore(value: 0)
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            let mainID = CGMainDisplayID()
            let ordered = (content?.displays ?? []).sorted {
                ($0.displayID == mainID ? 0 : 1, $0.frame.minX) < ($1.displayID == mainID ? 0 : 1, $1.frame.minX)
            }
            let group = DispatchGroup()
            for (i, display) in ordered.enumerated() {
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                let scale = CGFloat(filter.pointPixelScale)
                config.width = Int(filter.contentRect.width * scale)
                config.height = Int(filter.contentRect.height * scale)
                config.showsCursor = true
                group.enter()
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                    if let image { box.set(i, (display.displayID, image)) }
                    group.leave()
                }
            }
            group.notify(queue: .global()) { done.signal() }
        }
        _ = done.wait(timeout: .now() + timeout)
        return box.sorted()
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(
            dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}
