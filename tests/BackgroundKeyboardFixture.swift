import AppKit

private let arguments = CommandLine.arguments

private final class KeyView: NSView {
    let name: String
    let log: (String) -> Void

    init(name: String, frame: CGRect, log: @escaping (String) -> Void) {
        self.name = name
        self.log = log
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        receive("down", event)
        if event.keyCode == 11 { Thread.sleep(forTimeInterval: 0.30) }
    }
    override func keyUp(with event: NSEvent) { receive("up", event) }

    private func receive(_ phase: String, _ event: NSEvent) {
        log("\(name):\(phase):\(event.keyCode):\(event.modifierFlags.contains(.shift))")
    }
}

private final class Fixture: NSObject, NSApplicationDelegate {
    private var windows: [NSWindow] = []
    private let path = URL(fileURLWithPath: arguments[2], isDirectory: true)

    private func log(_ message: String) {
        guard let file = try? FileHandle(forWritingTo: path.appendingPathComponent("events")) else { return }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: Data("\(message)\n".utf8))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let screen = NSScreen.main!.visibleFrame
        for (index, title) in ["Primary", "Secondary"].enumerated() {
            let bounds = CGRect(x: screen.midX - 170 + CGFloat(index * 30), y: screen.midY - 80,
                                width: 340, height: 160)
            let window = NSWindow(contentRect: bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = title
            let responder = KeyView(name: title, frame: CGRect(origin: .zero, size: bounds.size), log: log)
            window.contentView = responder
            window.makeFirstResponder(responder)
            window.orderBack(nil)
            windows.append(window)
        }
        NSApp.setAccessibilityWindows(windows)
        if arguments[1] == "foreground" {
            NSApp.activate()
            windows[0].makeKeyAndOrderFront(nil)
        } else {
            windows[0].makeMain()
        }
        try! String(getpid()).write(to: path.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
    }

    func applicationDidBecomeActive(_ notification: Notification) { log("activated") }
    func applicationDidResignActive(_ notification: Notification) { log("deactivated") }
}

switch arguments[1] {
case "front-pid":
    print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
case "restore":
    if let previous = pid_t(arguments[2]), let fixture = pid_t(arguments[3]),
       NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture {
        _ = NSRunningApplication(processIdentifier: previous)?.activate()
    }
default:
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let fixture = Fixture()
    app.delegate = fixture
    withExtendedLifetime(fixture) { app.run() }
}
