import AppKit
import ApplicationServices
import Foundation
import ScreenCaptureKit

private struct Failure: Error {
    var message: String
    var precondition = true
}

private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return result == .success ? value : nil
}

private func string(_ element: AXUIElement, _ name: String) -> String? {
    attribute(element, name) as? String
}

private func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

private func roleName(_ role: String) -> String {
    switch role {
    case "AXButton", "AXMenuButton", "AXPopUpButton": return "button"
    case "AXTextField", "AXTextArea", "AXSearchField": return "textbox"
    case "AXStaticText": return "text"
    case "AXCheckBox": return "checkbox"
    case "AXRadioButton": return "radio"
    case "AXLink": return "link"
    default:
        let value = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        return value.isEmpty ? "group" : value.prefix(1).lowercased() + value.dropFirst()
    }
}

private func processStart(_ pid: pid_t) -> String? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return "\(info.pbi_start_tvsec):\(info.pbi_start_tvusec)"
}

private final class Window {
    let id: Int
    let element: AXUIElement
    var refs: [String: AXUIElement] = [:]
    var capture: (frame: CGRect, width: Int, height: Int)?

    init(id: Int, element: AXUIElement) {
        self.id = id
        self.element = element
    }
}

@MainActor
private final class Desktop {
    private var windows: [pid_t: [Window]] = [:]
    private var nextTab = 0
    private var nextRef = 0

    private func running(_ params: [String: Any]) -> NSRunningApplication? {
        guard let pid = params["pid"] as? pid_t, let started = params["started"] as? String,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier == params["appId"] as? String,
              processStart(pid) == started else { return nil }
        return app
    }

    private func requireApp(_ params: [String: Any]) throws -> NSRunningApplication {
        guard let app = running(params) else { throw Failure(message: "This macOS App has exited. Reconnect it.") }
        return app
    }

    private func requireAX() throws {
        guard AXIsProcessTrusted() else {
            throw Failure(message: "Allow the Mearl host in System Settings → Privacy & Security → Accessibility.")
        }
    }

    private func describe(_ app: NSRunningApplication, appId: String, owned: Bool) throws -> [String: Any] {
        let pid = app.processIdentifier
        guard app.bundleIdentifier == appId, let started = processStart(pid) else {
            throw Failure(message: "macOS did not provide a stable identity for this App.", precondition: !owned)
        }
        return ["appId": appId, "pid": pid, "started": started,
                "title": app.localizedName ?? appId, "owned": owned, "screenshot": CGPreflightScreenCaptureAccess()]
    }

    private func open(_ params: [String: Any]) async throws -> [String: Any] {
        try requireAX()
        guard let appId = params["appId"] as? String, !appId.isEmpty else { throw Failure(message: "Supply appId.") }
        func runningApps() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: appId).filter { !$0.isTerminated }
        }
        let existing = runningApps()
        if existing.count > 1 { throw Failure(message: "Multiple running processes use this bundle ID.") }
        if let app = existing.first { return try describe(app, appId: appId, owned: false) }
        if params["attachExisting"] as? Bool == true { throw Failure(message: "The requested App is not running.") }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appId) else {
            throw Failure(message: "No installed macOS App matches this bundle ID.")
        }
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launch.arguments = ["-n", url.path]
        let startedAt = Date()
        try launch.run()
        launch.waitUntilExit()
        guard launch.terminationStatus == 0 else { throw Failure(message: "macOS rejected the App launch.") }
        for _ in 0..<40 {
            let matches = runningApps()
            if matches.count > 1 { throw Failure(message: "Multiple App processes appeared during launch.", precondition: false) }
            if let app = matches.first, let launchDate = app.launchDate {
                return try describe(app, appId: appId, owned: launchDate >= startedAt)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Failure(message: "The App opened without a stable macOS process identity.", precondition: false)
    }

    private func refreshWindows(_ app: NSRunningApplication) throws -> [Window] {
        try requireAX()
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
        if error != .success && error != .noValue && error != .attributeUnsupported {
            throw Failure(message: "macOS could not read the App's windows (AX error \(error.rawValue)).")
        }
        let elements = value as? [AXUIElement] ?? []
        let known = windows[pid] ?? []
        let current = elements.map { element in
            if let window = known.first(where: { CFEqual($0.element, element) }) { return window }
            nextTab += 1
            return Window(id: nextTab, element: element)
        }
        windows[pid] = current
        return current
    }

    private func requireWindow(_ app: NSRunningApplication, _ params: [String: Any]) throws -> Window {
        guard let tabId = params["tabId"] as? Int,
              let window = try refreshWindows(app).first(where: { $0.id == tabId }) else {
            throw Failure(message: "This macOS window is no longer available. Run tab_list again.")
        }
        return window
    }

    private func snapshot(_ window: Window, maxNodes: Int, maxDepth: Int) -> [String: Any] {
        var refs: [String: AXUIElement] = [:]
        var truncated = false
        func walk(_ target: AXUIElement, depth: Int) -> [String: Any]? {
            guard depth <= maxDepth, refs.count < maxNodes else { truncated = true; return nil }
            let axRole = string(target, kAXRoleAttribute) ?? "AXGroup"
            let name = string(target, kAXTitleAttribute) ?? string(target, kAXDescriptionAttribute) ?? ""
            nextRef += 1
            let ref = "@e\(nextRef)"
            refs[ref] = target
            var node: [String: Any] = ["role": roleName(axRole), "name": String(name.prefix(1000)), "ref": ref]
            let secure = string(target, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            if !secure, let value = string(target, kAXValueAttribute), !value.isEmpty {
                node["value"] = String(value.prefix(1000))
            }
            if let enabled = attribute(target, kAXEnabledAttribute) as? Bool, !enabled { node["disabled"] = true }
            if attribute(target, kAXFocusedAttribute) as? Bool == true { node["focused"] = true }
            let children = attribute(target, kAXChildrenAttribute) as? [AXUIElement] ?? []
            var nodes: [[String: Any]] = []
            for child in children {
                guard let result = walk(child, depth: depth + 1) else { break }
                nodes.append(result)
            }
            if !nodes.isEmpty { node["children"] = nodes }
            return node
        }
        let tree = walk(window.element, depth: 1) ?? ["role": "window", "name": ""]
        window.refs = refs
        return ["tree": tree, "truncated": truncated]
    }

    private func referencedElement(_ window: Window, _ params: [String: Any]) throws -> AXUIElement {
        guard let ref = params["ref"] as? String, let element = window.refs[ref], string(element, kAXRoleAttribute) != nil else {
            throw Failure(message: "The control reference is stale. Run page_snapshot again.")
        }
        if !CFEqual(element, window.element) {
            guard let currentWindow = elementAttribute(element, kAXWindowAttribute), CFEqual(currentWindow, window.element) else {
                throw Failure(message: "The control moved or its window closed. Run page_snapshot again.")
            }
        }
        return element
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private func screenshot(_ app: NSRunningApplication, _ window: Window) async throws -> [String: Any] {
        guard CGPreflightScreenCaptureAccess() else {
            throw Failure(message: "Allow the Mearl host in System Settings → Privacy & Security → Screen Recording.")
        }
        guard let bounds = frame(window.element) else { throw Failure(message: "The window has no capture bounds.") }
        _ = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        func sameBounds(_ first: CGRect, _ second: CGRect) -> Bool {
            abs(first.minX - second.minX) < 2 && abs(first.minY - second.minY) < 2 &&
            abs(first.width - second.width) < 2 && abs(first.height - second.height) < 2
        }
        let candidates = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier }
        let matching = candidates.filter { sameBounds($0.frame, bounds) }
        let title = string(window.element, kAXTitleAttribute) ?? ""
        let exact = matching.filter { $0.title == title }
        let named = title.isEmpty ? [] : candidates.filter { $0.title == title }
        guard let target = exact.count == 1 ? exact.first : matching.count == 1 ? matching.first : named.count == 1 ? named.first : nil else {
            throw Failure(message: "The window could not be identified uniquely for capture.")
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
        config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure(message: "Could not encode the window screenshot as PNG.")
        }
        let current = frame(window.element)
        window.capture = current.flatMap { sameBounds($0, target.frame) ? ($0, image.width, image.height) : nil }
        return ["meta": ["format": "png", "width": image.width, "height": image.height, "size": png.count, "title": title],
                "data": png.base64EncodedString()]
    }

    private func clickPoint(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any]) throws -> [String: Any] {
        guard let capture = window.capture, let bounds = frame(window.element), bounds == capture.frame,
              let point = params["point"] as? [String: Any], let x = point["x"] as? Double, let y = point["y"] as? Double,
              x.isFinite, y.isFinite, x >= 0, y >= 0, x < Double(capture.width), y < Double(capture.height) else {
            throw Failure(message: "Take a fresh page_screenshot and supply a point inside the unchanged macOS window.")
        }
        let location = CGPoint(x: bounds.minX + x * bounds.width / CGFloat(capture.width),
                               y: bounds.minY + y * bounds.height / CGFloat(capture.height))
        let appRoot = AXUIElementCreateApplication(app.processIdentifier)
        var hit: AXUIElement?
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let focused = elementAttribute(appRoot, kAXFocusedWindowAttribute), CFEqual(focused, window.element),
              AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(location.x), Float(location.y), &hit) == .success,
              let hit, CFEqual(hit, window.element) || (elementAttribute(hit, kAXWindowAttribute).map { CFEqual($0, window.element) } ?? false) else {
            throw Failure(message: "Bring the target window to the foreground and ensure the click point is unobstructed.")
        }
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: location, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: location, mouseButton: .left) else {
            throw Failure(message: "macOS could not create the mouse events.")
        }
        window.capture = nil
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return ["clicked": true]
    }

    func run(_ command: String, _ params: [String: Any]) async throws -> Any {
        switch command {
        case "open": return try await open(params)
        case "alive": return (params["apps"] as? [[String: Any]] ?? []).compactMap { running($0)?.processIdentifier }
        case "detach":
            if let pid = params["pid"] as? pid_t { windows.removeValue(forKey: pid) }
            return true
        default: break
        }
        let app = try requireApp(params)
        switch command {
        case "close":
            if !app.terminate() { throw Failure(message: "macOS declined the App's quit request.") }
            for _ in 0..<40 {
                if app.isTerminated { windows.removeValue(forKey: app.processIdentifier); return true }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw Failure(message: "The App has not exited. Check for a confirmation dialog.", precondition: false)
        case "release":
            windows[app.processIdentifier]?.forEach { window in window.refs.removeAll(); window.capture = nil }
            return true
        case "windows":
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            let focused = elementAttribute(axApp, kAXFocusedWindowAttribute)
            let tabs: [[String: Any]] = try refreshWindows(app).map { window in
                ["tabId": window.id, "id": window.id, "kind": "window",
                 "title": string(window.element, kAXTitleAttribute) ?? app.localizedName ?? "",
                 "url": "", "appId": app.bundleIdentifier ?? "",
                 "active": focused.map { CFEqual($0, window.element) } ?? false]
            }
            return ["tabs": tabs]
        default: break
        }
        let window = try requireWindow(app, params)
        switch command {
        case "snapshot":
            return snapshot(window, maxNodes: params["maxNodes"] as? Int ?? 200, maxDepth: params["depth"] as? Int ?? 15)
        case "clickPoint": return try clickPoint(app, window, params)
        case "click":
            let element = try referencedElement(window, params)
            var available: CFArray?
            guard AXUIElementCopyActionNames(element, &available) == .success,
                  (available as? [String])?.contains(kAXPressAction) == true,
                  attribute(element, kAXEnabledAttribute) as? Bool != false else {
                throw Failure(message: "This control does not expose an enabled press action.")
            }
            let status = AXUIElementPerformAction(element, kAXPressAction as CFString)
            guard status == .success else {
                throw Failure(message: "macOS did not confirm the press (AX error \(status.rawValue)).", precondition: false)
            }
            return ["clicked": true, "target": params["ref"] as? String ?? ""] as [String: Any]
        case "type":
            let element = try referencedElement(window, params)
            var settable: DarwinBoolean = false
            guard let text = params["text"] as? String, attribute(element, kAXEnabledAttribute) as? Bool != false,
                  AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
                  settable.boolValue else { throw Failure(message: "macOS does not expose a writable value for this control.") }
            let clear = params["clearFirst"] as? Bool == true
            let previous = string(element, kAXValueAttribute)
            guard clear || previous != nil else { throw Failure(message: "Set clearFirst to replace the text field's unreadable value.") }
            let status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, ((clear ? "" : previous ?? "") + text) as CFString)
            guard status == .success else {
                throw Failure(message: "macOS did not confirm the text entry (AX error \(status.rawValue)).", precondition: false)
            }
            return ["typed": true, "textLength": text.utf16.count] as [String: Any]
        case "screenshot": return try await screenshot(app, window)
        default: throw Failure(message: "Unknown macOS helper command.")
        }
    }
}

@main
@MainActor
private struct Main {
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let desktop = Desktop()
        while let line = readLine() {
            guard let input = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let id = input["id"] as? Int, let command = input["command"] as? String else { continue }
            let response: [String: Any]
            do {
                if let deadline = input["deadline"] as? Double, Date().timeIntervalSince1970 * 1000 >= deadline {
                    throw Failure(message: "The action deadline passed before dispatch.")
                }
                let result = try await desktop.run(command, input["params"] as? [String: Any] ?? [:])
                response = ["id": id, "result": result]
            } catch let failure as Failure {
                response = ["id": id, "error": failure.message, "precondition": failure.precondition]
            } catch {
                response = ["id": id, "error": error.localizedDescription]
            }
            if let json = try? JSONSerialization.data(withJSONObject: response) {
                FileHandle.standardOutput.write(json + Data([10]))
            }
        }
    }
}
