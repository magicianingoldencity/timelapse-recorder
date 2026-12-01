import AppKit

// Headless modes for testing without screen-recording permission.
// Single folder of frames → one video:
//   TimelapseRecorder --encode <framesDir> <output.mp4> [fps]
let arguments = CommandLine.arguments
if arguments.count >= 4, arguments[1] == "--encode" {
    let fps = arguments.count >= 5 ? Int32(arguments[4]) ?? 30 : 30
    do {
        let n = try Encoder.encode(framesIn: URL(fileURLWithPath: arguments[2]),
                                   to: URL(fileURLWithPath: arguments[3]), fps: fps)
        print("encoded \(n) frames")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

// Headless session mode (multi-display layout, naming, cleanup), writing into <outFolder>:
//   TimelapseRecorder --encode-session <sessionDir> <outFolder> [fps]
if arguments.count >= 4, arguments[1] == "--encode-session" {
    let fps = arguments.count >= 5 ? Int32(arguments[4]) ?? 30 : 30
    let session = URL(fileURLWithPath: arguments[2])
    let (outputs, error) = SessionStore.encodeSession(
        session, start: Date(timeIntervalSince1970: 0), fps: fps,
        destinations: [URL(fileURLWithPath: arguments[3])])
    outputs.forEach { print($0.lastPathComponent) }
    if let error { FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8)) }
    exit(error == nil ? 0 : 1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
