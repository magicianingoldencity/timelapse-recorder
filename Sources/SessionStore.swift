import Foundation

/// Where frames live while recording, and where finished videos go.
///
/// Layout: Sessions/<start stamp>/<n>/0000000.jpg …  plus <n>/name.txt (display name),
/// one numbered sub-folder per display.
enum SessionStore {
    static let root: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TimelapseRecorder/Sessions", isDirectory: true)

    static let desktop: URL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    static let movies: URL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]

    private static let nameFile = "name.txt"

    private static let stampFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()

    static func stamp(_ date: Date) -> String { stampFormat.string(from: date) }

    static func newSessionDir(start: Date) throws -> URL {
        let dir = root.appendingPathComponent(stamp(start), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func newDisplayDir(in session: URL, index: Int, name: String) throws -> URL {
        let dir = session.appendingPathComponent(String(index), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? name.write(to: dir.appendingPathComponent(nameFile), atomically: true, encoding: .utf8)
        return dir
    }

    /// Folders holding frames in a session, in display order. A session written by the
    /// first (single-display) version keeps its frames directly in the session folder.
    static func frameDirs(in session: URL) -> [URL] {
        let subs = ((try? FileManager.default.contentsOfDirectory(
            at: session, includingPropertiesForKeys: nil)) ?? [])
            .filter { !Encoder.frameFiles(in: $0).isEmpty }
            .sorted { (Int($0.lastPathComponent) ?? .max) < (Int($1.lastPathComponent) ?? .max) }
        return Encoder.frameFiles(in: session).isEmpty ? subs : [session] + subs
    }

    /// How many displays this session recorded (name.txt survives after a display's frames
    /// are encoded, so this stays right when only a failed display is retried later).
    static func displayCount(in session: URL) -> Int {
        let subs = (try? FileManager.default.contentsOfDirectory(
            at: session, includingPropertiesForKeys: nil)) ?? []
        return subs.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(nameFile).path) }.count
    }

    static func displayName(of frameDir: URL) -> String? {
        let name = try? String(contentsOf: frameDir.appendingPathComponent(nameFile), encoding: .utf8)
        return name?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Session folders that still hold frames: left behind by a crash, force-quit or logout.
    static func leftoverSessions() -> [(dir: URL, start: Date)] {
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs
            .filter { !frameDirs(in: $0).isEmpty }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0, stampFormat.date(from: $0.lastPathComponent) ?? Date()) }
    }

    /// Encodes one video per recorded display and moves each to the first writable folder in
    /// `destinations`. Displays that fail keep their frames for a retry on next launch.
    /// Returns the saved videos (display order) and the first error, if any.
    static func encodeSession(_ session: URL, start: Date, fps: Int32,
                              destinations: [URL] = [desktop, movies]) -> ([URL], Error?) {
        let multi = displayCount(in: session) > 1
        var outputs: [URL] = []
        var firstError: Error?
        for frameDir in frameDirs(in: session) {
            do {
                let video = frameDir.appendingPathComponent("output.mp4")
                try Encoder.encode(framesIn: frameDir, to: video, fps: fps)
                let label = multi ? displayName(of: frameDir) : nil
                outputs.append(finalize(video: video, frameDir: frameDir, start: start, label: label,
                                        destinations: destinations))
            } catch EncoderError.noFrames {
                for frame in Encoder.frameFiles(in: frameDir) { try? FileManager.default.removeItem(at: frame) }
            } catch {
                firstError = firstError ?? error
            }
        }
        cleanUp(session: session, keepingOutputs: outputs)
        return (outputs, firstError)
    }

    /// Moves an encoded video to the Desktop (falling back to ~/Movies if Desktop access was
    /// denied) and deletes its frames. `label` names the display when several were recorded.
    /// Returns the video's final location.
    private static func finalize(video: URL, frameDir: URL, start: Date, label: String?,
                                 destinations: [URL]) -> URL {
        let fm = FileManager.default
        var name = "Timelapse \(stamp(start))"
        if let label, !label.isEmpty {
            name += " - " + label.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        }
        for folder in destinations {
            let dest = uniqueURL(in: folder, name: name)
            if (try? fm.moveItem(at: video, to: dest)) != nil {
                for frame in Encoder.frameFiles(in: frameDir) { try? fm.removeItem(at: frame) }
                return dest
            }
        }
        // Both moves failed: keep the video next to the frames, drop the frames so the
        // session isn't re-encoded on next launch.
        for frame in Encoder.frameFiles(in: frameDir) { try? fm.removeItem(at: frame) }
        return video
    }

    /// Deletes the session folder unless something worth keeping (a video that couldn't be
    /// moved out, or frames awaiting a retry) is still inside.
    private static func cleanUp(session: URL, keepingOutputs outputs: [URL]) {
        let insideSession = outputs.contains { $0.path.hasPrefix(session.path + "/") }
        if !insideSession && frameDirs(in: session).isEmpty {
            try? FileManager.default.removeItem(at: session)
        }
    }

    private static func uniqueURL(in folder: URL, name: String) -> URL {
        var url = folder.appendingPathComponent("\(name).mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(n).mp4")
            n += 1
        }
        return url
    }
}
