import AppKit
import ApplicationServices
import Foundation
import ScreenCaptureKit
import Vision

private struct Failure: Error {
    var message: String
    var precondition = true
}

private func checkActionDeadline(_ deadline: Double?) throws {
    if let deadline, Date().timeIntervalSince1970 * 1000 >= deadline {
        throw Failure(message: "The action deadline passed before dispatch.")
    }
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
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == geteuid() else { return nil }
    return "\(info.pbi_start_tvsec):\(info.pbi_start_tvusec)"
}

private struct OcrTarget {
    let windowID: CGWindowID
    let windowFrame: CGRect
    let normalizedCenter: CGPoint
    let text: String
}

private final class Window {
    let id: Int
    let element: AXUIElement
    var refs: [String: AXUIElement] = [:]
    var ocrRefs: [String: OcrTarget] = [:]
    var capture: (windowID: CGWindowID, frame: CGRect, width: Int, height: Int)?

    init(id: Int, element: AXUIElement) {
        self.id = id
        self.element = element
    }
}

@MainActor
private final class Desktop {
    private var windows: [pid_t: [Window]] = [:]
    private var attached: [pid_t: (app: NSRunningApplication, started: String, backgroundKeyboard: Bool)] = [:]
    private let preview = DesktopPreview()
    private var nextTab = 0
    private var nextRef = 0

    private func appIdentifier(_ app: NSRunningApplication) -> String {
        app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
    }

    private func running(_ params: [String: Any]) -> NSRunningApplication? {
        guard let pid = params["pid"] as? pid_t, let started = params["started"] as? String,
              let entry = attached[pid], entry.started == started, !entry.app.isTerminated,
              appIdentifier(entry.app) == params["appId"] as? String,
              processStart(pid) == started else { return nil }
        return entry.app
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

    private func open(_ params: [String: Any]) async throws -> [String: Any] {
        try requireAX()
        guard let appId = params["appId"] as? String, !appId.isEmpty else { throw Failure(message: "Supply appId.") }
        let background = params["background"] as? Bool != false
        let backgroundKeyboard = params["backgroundKeyboard"] as? Bool
        if !background { try requireActionsResumed() }
        if appId.hasPrefix("pid:") {
            let value = appId.dropFirst(4)
            guard let pid = pid_t(value), pid > 0, String(pid) == value else {
                throw Failure(message: "Use pid:<number> to select a running macOS App.")
            }
            guard let app = NSRunningApplication(processIdentifier: pid), processStart(pid) != nil, !app.isTerminated else {
                throw Failure(message: "No running macOS App in this user session matches that PID.")
            }
            return try attach(app, owned: false, activate: !background, backgroundKeyboard: backgroundKeyboard)
        }
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: appId)
            .filter { !$0.isTerminated && processStart($0.processIdentifier) != nil }
        if existing.count > 1 {
            let choices = existing.map(\.processIdentifier).sorted().map { "pid:\($0)" }.joined(separator: ", ")
            throw Failure(message: "Multiple macOS Apps use this bundle ID. Select one in the App picker or use \(choices).")
        }
        if let app = existing.first {
            return try attach(app, owned: false, activate: !background, backgroundKeyboard: backgroundKeyboard)
        }
        if params["operation"] as? String == "attach" { throw Failure(message: "The requested App is not running.") }
        try requireActionsResumed()
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appId) else {
            throw Failure(message: "No installed macOS App matches this bundle ID.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        configuration.addsToRecentItems = configuration.activates
        configuration.promptsUserIfNeeded = configuration.activates
        let startedAt = Date()
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        guard let date = app.launchDate else { throw Failure(message: "The App did not report a launch date.", precondition: false) }
        guard app.bundleIdentifier == appId else {
            throw Failure(message: "macOS opened a different App than requested.", precondition: false)
        }
        return try attach(app, owned: date >= startedAt, backgroundKeyboard: backgroundKeyboard)
    }

    private func attach(_ app: NSRunningApplication, owned: Bool, activate: Bool = false,
                        backgroundKeyboard: Bool? = nil) throws -> [String: Any] {
        let pid = app.processIdentifier
        guard !app.isTerminated, let started = processStart(pid) else {
            throw Failure(message: "macOS did not provide a stable identity for this App.", precondition: !owned)
        }
        if let entry = attached[pid], entry.started != started { forget(pid) }
        let previous = attached[pid]?.backgroundKeyboard
        let usesBackgroundKeyboard = backgroundKeyboard ?? previous ?? false
        if let previous, previous != usesBackgroundKeyboard {
            throw Failure(message: "Detach this Desktop app before changing backgroundKeyboard.")
        }
        attached[pid] = (app, started, usesBackgroundKeyboard)
        if activate && !app.isActive { _ = app.activate() }
        if preview.targetPID != pid { follow(app, tab: windows[pid]?.first) }
        let appId = appIdentifier(app)
        return ["appId": appId, "pid": pid, "started": started,
                "title": app.localizedName ?? appId, "owned": owned, "screenshot": CGPreflightScreenCaptureAccess(),
                "backgroundKeyboard": usesBackgroundKeyboard]
    }

    private func forget(_ pid: pid_t) {
        windows.removeValue(forKey: pid)
        attached.removeValue(forKey: pid)
        guard preview.targetPID == pid else { return }
        if let entry = attached.values.first(where: { !$0.app.isTerminated }) {
            follow(entry.app, tab: windows[entry.app.processIdentifier]?.first)
        } else {
            preview.clear()
        }
    }

    private func follow(_ app: NSRunningApplication, tab: Window? = nil) {
        let title = tab.flatMap { string($0.element, kAXTitleAttribute) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? app.localizedName ?? "App"
        preview.follow(pid: app.processIdentifier, tabId: tab?.id, title: title) { [weak self] in
            guard let self, !app.isTerminated else { throw Failure(message: "The preview App has exited.") }
            let window = try tab ?? self.refreshWindows(app).first
            guard let window else { throw Failure(message: "The App has no accessible window to preview.") }
            let capture = try await self.captureWindow(app, window)
            return DesktopPreview.Source(filter: capture.filter, isAvailable: {
                !app.isTerminated && string(window.element, kAXRoleAttribute) != nil
                    && (attribute(window.element, kAXMinimizedAttribute) as? Bool) != true
            })
        }
    }

    func shutdown() { preview.clear() }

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

    private func recognizeText(in image: CGImage) throws -> [(text: String, box: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        var items: [(text: String, box: CGRect)] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            items.append((text: text, box: observation.boundingBox))
        }
        return items
    }

    private func snapshot(_ app: NSRunningApplication, _ window: Window, maxNodes: Int, maxDepth: Int,
                          ocrMode: String = "auto") async -> [String: Any] {
        var refs: [String: AXUIElement] = [:]
        var ocrRefs: [String: OcrTarget] = [:]
        var truncated = false
        var visited = Set<AXUIElement>()
        let windowBounds = frame(window.element)
        let windowArea = windowBounds.map { max(1.0, $0.width * $0.height) } ?? 0
        var axTextRects: [CGRect] = []
        var axTextCount = 0
        var hasLargeOpaqueContainer = false
        func walk(_ target: AXUIElement, depth: Int) -> [String: Any]? {
            guard depth <= maxDepth, refs.count < maxNodes else { truncated = true; return nil }
            guard visited.insert(target).inserted else { return nil }
            let axRole = string(target, kAXRoleAttribute) ?? "AXGroup"
            let name = string(target, kAXTitleAttribute) ?? string(target, kAXDescriptionAttribute) ?? ""
            nextRef += 1
            let ref = "@e\(nextRef)"
            refs[ref] = target
            var node: [String: Any] = ["role": roleName(axRole), "name": String(name.prefix(1000)), "ref": ref]
            let secure = string(target, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            let valueText = secure ? nil : string(target, kAXValueAttribute)
            if let value = valueText, !value.isEmpty {
                node["value"] = String(value.prefix(1000))
            }
            if let enabled = attribute(target, kAXEnabledAttribute) as? Bool, !enabled { node["disabled"] = true }
            if attribute(target, kAXFocusedAttribute) as? Bool == true { node["focused"] = true }
            var children = attribute(target, kAXChildrenAttribute) as? [AXUIElement] ?? []
            if depth == 1 { children += windowExtras(app, window) }
            let hasText = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !(valueText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if depth > 1, let rect = frame(target), rect.width > 0, rect.height > 0 {
                if hasText {
                    axTextCount += 1
                    if let wb = windowBounds, rect.width < wb.width * 0.85 || rect.height < wb.height * 0.35 {
                        axTextRects.append(rect)
                    }
                }
                if children.isEmpty && windowArea > 10_000 && (rect.width * rect.height) / windowArea >= 0.35 &&
                    ["AXGroup", "AXScrollArea", "AXUnknown", "AXWebArea", "AXImage"].contains(axRole) {
                    hasLargeOpaqueContainer = true
                }
            }
            var nodes: [[String: Any]] = []
            for child in children {
                if let result = walk(child, depth: depth + 1) { nodes.append(result) }
                if truncated { break }
            }
            if !nodes.isEmpty { node["children"] = nodes }
            return node
        }
        var tree = walk(window.element, depth: 1) ?? ["role": "window", "name": ""]
        var warnings: [String] = []
        let shouldRunOcr: Bool
        switch ocrMode {
        case "off":
            shouldRunOcr = false
        case "always":
            shouldRunOcr = true
        default:
            let sparse = refs.count <= 12 || (axTextCount <= 3 && windowArea >= 10_000) || hasLargeOpaqueContainer
            shouldRunOcr = sparse && CGPreflightScreenCaptureAccess()
        }
        var ocrNodes: [[String: Any]] = []
        if shouldRunOcr && refs.count < maxNodes {
            if !CGPreflightScreenCaptureAccess() {
                warnings.append("OCR fallback requires Screen Recording permission.")
            } else if let bounds = windowBounds, bounds.width >= 20, bounds.height >= 20 {
                do {
                    let (filter, target, _) = try await captureWindow(app, window)
                    let config = SCStreamConfiguration()
                    config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
                    config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
                    config.ignoreShadowsSingleWindow = true
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    if let current = frame(window.element), sameBounds(current, target.frame) {
                        let rawItems = try recognizeText(in: image)
                        let sorted = rawItems.sorted { a, b in
                            let ay = 1.0 - a.box.midY
                            let by = 1.0 - b.box.midY
                            if abs(ay - by) > 0.015 { return ay < by }
                            return a.box.minX < b.box.minX
                        }
                        for item in sorted {
                            if refs.count + ocrRefs.count >= maxNodes {
                                truncated = true
                                break
                            }
                            let nx = item.box.midX
                            let ny = 1.0 - item.box.midY
                            let screenPoint = CGPoint(x: current.minX + nx * current.width,
                                                      y: current.minY + ny * current.height)
                            if axTextRects.contains(where: { $0.contains(screenPoint) }) { continue }
                            nextRef += 1
                            let ref = "@e\(nextRef)"
                            ocrRefs[ref] = OcrTarget(windowID: target.windowID, windowFrame: current,
                                                     normalizedCenter: CGPoint(x: nx, y: ny), text: item.text)
                            ocrNodes.append(["role": "ocr_text", "name": String(item.text.prefix(1000)), "ref": ref])
                        }
                    }
                } catch {
                    if ocrMode == "always" {
                        warnings.append("OCR fallback failed: \(error.localizedDescription)")
                    }
                }
            }
        }
        if !ocrNodes.isEmpty {
            var existingChildren = tree["children"] as? [[String: Any]] ?? []
            existingChildren.append(["role": "group", "name": "OCR fallback", "children": ocrNodes])
            tree["children"] = existingChildren
        }
        window.refs = refs
        window.ocrRefs = ocrRefs
        var result: [String: Any] = ["tree": tree, "truncated": truncated, "ocrCount": ocrNodes.count]
        if !warnings.isEmpty { result["warnings"] = warnings }
        return result
    }

    private func referencedElement(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any]) throws -> AXUIElement {
        guard let ref = params["ref"] as? String, let element = window.refs[ref], string(element, kAXRoleAttribute) != nil else {
            throw Failure(message: "The control reference is stale. Run page_snapshot again.")
        }
        if !CFEqual(element, window.element) {
            let inWindow = elementAttribute(element, kAXWindowAttribute).map { CFEqual($0, window.element) } == true
            guard inWindow || isWithin(element, roots: windowExtras(app, window)) else {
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

    private func captureWindow(_ app: NSRunningApplication, _ window: Window) async throws
        -> (filter: SCContentFilter, target: SCWindow, title: String) {
        guard CGPreflightScreenCaptureAccess() else {
            throw Failure(message: "Allow the Mearl host in System Settings → Privacy & Security → Screen Recording.")
        }
        guard let bounds = frame(window.element) else { throw Failure(message: "The window has no capture bounds.") }
        _ = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let candidates = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier }
        let matching = candidates.filter { sameBounds($0.frame, bounds) }
        let title = string(window.element, kAXTitleAttribute) ?? ""
        let exact = matching.filter { $0.title == title }
        let named = title.isEmpty ? [] : candidates.filter { $0.title == title }
        guard let target = exact.count == 1 ? exact.first : matching.count == 1 ? matching.first : named.count == 1 ? named.first : nil else {
            throw Failure(message: "The window could not be identified uniquely for capture.")
        }
        return (SCContentFilter(desktopIndependentWindow: target), target, title)
    }

    private func sameBounds(_ first: CGRect, _ second: CGRect) -> Bool {
        abs(first.minX - second.minX) < 2 && abs(first.minY - second.minY) < 2
            && abs(first.width - second.width) < 2 && abs(first.height - second.height) < 2
    }

    private func screenshot(_ app: NSRunningApplication, _ window: Window) async throws -> [String: Any] {
        let (filter, target, title) = try await captureWindow(app, window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
        config.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure(message: "Could not encode the window screenshot as PNG.")
        }
        let current = frame(window.element)
        window.capture = current.flatMap { sameBounds($0, target.frame) ? (target.windowID, $0, image.width, image.height) : nil }
        return ["meta": ["format": "png", "width": image.width, "height": image.height, "size": png.count, "title": title],
                "data": png.base64EncodedString()]
    }

    private func parseModifierFlags(_ modifiers: [String]) throws -> CGEventFlags {
        let flags: [String: CGEventFlags] = [
            "shift": .maskShift, "control": .maskControl, "ctrl": .maskControl,
            "alt": .maskAlternate, "option": .maskAlternate,
            "meta": .maskCommand, "command": .maskCommand, "cmd": .maskCommand,
        ]
        var combined = CGEventFlags()
        for modifier in modifiers {
            guard let flag = flags[modifier.lowercased()] else {
                throw Failure(message: "Unsupported macOS keyboard modifier.")
            }
            combined.insert(flag)
        }
        return combined
    }

    private func postMouseClick(at location: CGPoint, button: String, clickCount: Int, modifiers: [String]) throws {
        let flags = try parseModifierFlags(modifiers)
        let mouseButton: CGMouseButton
        let downType: CGEventType
        let upType: CGEventType
        switch button {
        case "right":
            mouseButton = .right; downType = .rightMouseDown; upType = .rightMouseUp
        case "middle":
            mouseButton = .center; downType = .otherMouseDown; upType = .otherMouseUp
        default:
            mouseButton = .left; downType = .leftMouseDown; upType = .leftMouseUp
        }
        for state in 1...Swift.max(1, clickCount) {
            guard let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: location, mouseButton: mouseButton),
                  let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: location, mouseButton: mouseButton) else {
                throw Failure(message: "macOS could not create the mouse events.")
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            if !flags.isEmpty {
                down.flags = flags
                up.flags = flags
            }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func clickPoint(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any],
                            deadline: Double?) async throws -> [String: Any] {
        guard let capture = window.capture, let bounds = frame(window.element), bounds == capture.frame,
              let point = params["point"] as? [String: Any], let x = point["x"] as? Double, let y = point["y"] as? Double,
              x.isFinite, y.isFinite, x >= 0, y >= 0, x < Double(capture.width), y < Double(capture.height) else {
            throw Failure(message: "Take a fresh page_screenshot and supply a point inside the unchanged macOS window.")
        }
        let button = params["button"] as? String ?? "left"
        let clickCount = params["clickCount"] as? Int ?? 1
        let modifiers = params["modifiers"] as? [String] ?? []
        let mouseOnly = params["mouseOnly"] as? Bool == true || button != "left" || clickCount > 1 || !modifiers.isEmpty
        let location = CGPoint(x: bounds.minX + x * bounds.width / CGFloat(capture.width),
                               y: bounds.minY + y * bounds.height / CGFloat(capture.height))
        let appRoot = AXUIElementCreateApplication(app.processIdentifier)
        if !mouseOnly {
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(appRoot, Float(location.x), Float(location.y), &hit) == .success, let hit {
                let ancestors = ancestry(hit)
                let candidates: [AXUIElement]
                if let index = ancestors.firstIndex(of: window.element) {
                    candidates = Array(ancestors[..<index])
                } else if elementAttribute(hit, kAXWindowAttribute).map({ CFEqual($0, window.element) }) == true {
                    candidates = [hit]
                } else {
                    candidates = []
                }
                for element in candidates {
                    guard attribute(element, kAXEnabledAttribute) as? Bool != false else {
                        throw Failure(message: "The macOS control at this point is disabled.")
                    }
                    if let action = clickAction(element) {
                        try checkActionDeadline(deadline)
                        window.capture = nil
                        try perform(action, on: element)
                        return ["clicked": true, "dispatchMode": "ax"] as [String: Any]
                    }
                }
            }
        }
        try await ensureForeground(app, window, deadline: deadline)
        guard frame(window.element) == bounds else {
            window.capture = nil
            throw Failure(message: "The macOS window moved or resized. Take a fresh page_screenshot.")
        }
        guard mouseTargetsWindow(at: location, window: window, captureID: capture.windowID) else {
            throw Failure(message: "The click point is obstructed or macOS could not verify its target window.")
        }
        guard isForeground(app, window) else {
            throw Failure(message: "The target window lost focus before the click.")
        }
        try checkActionDeadline(deadline)
        window.capture = nil
        try postMouseClick(at: location, button: button, clickCount: clickCount, modifiers: modifiers)
        return ["clicked": true, "dispatchMode": "mouse", "button": button, "clickCount": clickCount]
    }

    private func hover(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any],
                       deadline: Double?) async throws -> [String: Any] {
        guard let bounds = frame(window.element) else {
            throw Failure(message: "The target window has no bounds.")
        }
        let location: CGPoint
        let captureID: CGWindowID?
        if let ref = params["ref"] as? String {
            if let ocr = window.ocrRefs[ref] {
                guard sameBounds(bounds, ocr.windowFrame) else {
                    window.ocrRefs.removeAll()
                    throw Failure(message: "The macOS window moved or resized since the OCR snapshot. Run page_snapshot again.")
                }
                location = CGPoint(x: bounds.minX + ocr.normalizedCenter.x * bounds.width,
                                   y: bounds.minY + ocr.normalizedCenter.y * bounds.height)
                captureID = ocr.windowID
            } else {
                let element = try referencedElement(app, window, ["ref": ref])
                guard let elementBounds = frame(element), !elementBounds.isEmpty else {
                    throw Failure(message: "The referenced macOS control has no screen bounds.")
                }
                location = CGPoint(x: elementBounds.midX, y: elementBounds.midY)
                captureID = nil
            }
        } else if let point = params["point"] as? [String: Any], let x = point["x"] as? Double, let y = point["y"] as? Double,
                  let capture = window.capture, capture.frame == bounds, x.isFinite, y.isFinite,
                  x >= 0, y >= 0, x < Double(capture.width), y < Double(capture.height) {
            location = CGPoint(x: bounds.minX + x * bounds.width / CGFloat(capture.width),
                               y: bounds.minY + y * bounds.height / CGFloat(capture.height))
            captureID = capture.windowID
        } else {
            throw Failure(message: "Use a current @eN or take a fresh page_screenshot for page_hover.")
        }
        try await ensureForeground(app, window, deadline: deadline)
        guard mouseTargetsWindow(at: location, window: window, captureID: captureID) else {
            throw Failure(message: "The hover point is obstructed or macOS could not verify its target window.")
        }
        guard isForeground(app, window) else {
            throw Failure(message: "The target window lost focus before hover.")
        }
        try checkActionDeadline(deadline)
        guard let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: location, mouseButton: .left) else {
            throw Failure(message: "macOS could not create the mouse move event.")
        }
        move.post(tap: .cghidEventTap)
        return ["hovered": true, "dispatchMode": "mouse"]
    }

    private func mouseTargetsWindow(at point: CGPoint, window: Window, captureID: CGWindowID?) -> Bool {
        func accessibilityHitMatches() -> Bool {
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
                  let element else { return false }
            return elementAttribute(element, kAXWindowAttribute).map { CFEqual($0, window.element) } == true
                || isWithin(element, roots: [window.element])
        }
        guard let captureID else { return accessibilityHitMatches() }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return false }
        var display: CGDirectDisplayID = 0
        var displayCount: UInt32 = 0
        let displayBounds = CGGetDisplaysWithPoint(point, 1, &display, &displayCount) == .success && displayCount == 1
            ? CGDisplayBounds(display).insetBy(dx: 2, dy: 2) : CGRect.null
        var needsAccessibilityHit = false
        for info in windows {
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(point) else { continue }
            if (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value == captureID {
                return !needsAccessibilityHit || accessibilityHitMatches()
            }
            // The window list also includes transparent surfaces and full-display overlays, such as the Dock.
            // Let the system's hit test confirm the window beneath them. Keep ordinary window occlusion checks.
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.int32Value ?? 0
            guard alpha == 0 || (layer >= CGWindowLevelForKey(.dockWindow) && !displayBounds.isNull && rect.contains(displayBounds))
            else { return false }
            needsAccessibilityHit = true
        }
        return false
    }

    private func windowExtras(_ app: NSRunningApplication, _ window: Window) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let focused = elementAttribute(root, kAXFocusedWindowAttribute)
        var extras = attribute(window.element, "AXSheets") as? [AXUIElement] ?? []
        if focused.map({ CFEqual($0, window.element) }) == true || windows[app.processIdentifier]?.count == 1,
           let menu = elementAttribute(root, kAXMenuBarAttribute) {
            extras.append(menu)
        }
        return extras
    }

    private func ancestry(_ element: AXUIElement) -> [AXUIElement] {
        var elements = [element]
        while elements.count < 96, let current = elements.last,
              let parent = elementAttribute(current, kAXParentAttribute), !elements.contains(parent) {
            elements.append(parent)
        }
        return elements
    }

    private func isWithin(_ element: AXUIElement, roots: [AXUIElement]) -> Bool {
        ancestry(element).contains { candidate in roots.contains(candidate) }
    }

    private func availableActions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    private func perform(_ action: String, on element: AXUIElement) throws {
        let status = AXUIElementPerformAction(element, action as CFString)
        guard status == .success else {
            throw Failure(message: "macOS did not confirm \(action) (AX error \(status.rawValue)).", precondition: false)
        }
    }

    private func clickAction(_ element: AXUIElement) -> String? {
        guard attribute(element, kAXEnabledAttribute) as? Bool != false else { return nil }
        let available = availableActions(element)
        return [kAXPressAction, kAXPickAction, kAXShowMenuAction, "AXOpen"].first(where: available.contains)
    }

    private func press(_ element: AXUIElement) throws {
        guard let action = clickAction(element) else {
            throw Failure(message: "This control does not expose an enabled click or menu action.")
        }
        try perform(action, on: element)
    }

    private func appOptions(runningOnly: Bool) -> [[String: String]] {
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        var apps = [String: String]()
        for app in running where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier { apps[id] = app.localizedName ?? id }
        }
        let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        let directories = runningOnly ? [] : ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", local]
        for directory in directories {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: directory),
                                                                    includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            for url in urls where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, apps[id] == nil else { continue }
                apps[id] = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? url.deletingPathExtension().lastPathComponent
            }
        }
        let grouped = Dictionary(grouping: running, by: \.bundleIdentifier)
        let canReadWindows = AXIsProcessTrusted()
        for (key, instances) in grouped where instances.count > 1 {
            guard let bundleId = key else { continue }
            let options = instances.compactMap { app -> (id: String, label: String, hasWindow: Bool)? in
                let pid = app.processIdentifier
                guard processStart(pid) != nil else { return nil }
                let root = AXUIElementCreateApplication(pid)
                if canReadWindows { AXUIElementSetMessagingTimeout(root, 0.2) }
                let appWindows = canReadWindows ? attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] : []
                let window = appWindows.first.map { first in elementAttribute(root, kAXFocusedWindowAttribute) ?? first }
                let title = window.flatMap { string($0, kAXTitleAttribute) }?.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = app.localizedName ?? bundleId
                let label = title.flatMap { $0.isEmpty || $0 == name ? nil : "\(name) — \($0.prefix(80))" } ?? name
                return ("pid:\(pid)", "\(label) · PID \(pid)", !appWindows.isEmpty)
            }
            if options.count > 1 && (apps[bundleId] != nil || options.contains(where: { $0.hasWindow })) {
                apps.removeValue(forKey: bundleId)
                for (id, label, _) in options { apps[id] = label }
            }
        }
        return apps.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map { ["value": $0.key, "label": $0.value] }
    }

    private func scroll(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any]) throws -> [String: Any] {
        let selected = try params["ref"] == nil ? window.element : referencedElement(app, window, params)
        let candidates: [AXUIElement]
        if params["ref"] == nil {
            var pending = [window.element]
            var areas = [AXUIElement]()
            var seen = Set<AXUIElement>()
            while !pending.isEmpty, seen.count < 1000 {
                let current = pending.removeFirst()
                guard seen.insert(current).inserted else { continue }
                if string(current, kAXRoleAttribute) == kAXScrollAreaRole { areas.append(current); continue }
                pending.append(contentsOf: attribute(current, kAXChildrenAttribute) as? [AXUIElement] ?? [])
            }
            guard areas.count <= 1 else { throw Failure(message: "Multiple scroll areas are available. Use @eN to select one.") }
            candidates = areas
        } else {
            candidates = params["containerPolicy"] as? String == "self" ? [selected] :
                ancestry(selected).prefix { !CFEqual($0, window.element) }.map { $0 }
        }
        let direction = params["direction"] as? String ?? ""
        let horizontal = direction == "left" || direction == "right"
        for candidate in candidates {
            let barAttr = horizontal ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute
            let excludedOrientation = horizontal ? kAXVerticalOrientationValue : kAXHorizontalOrientationValue
            let bar = elementAttribute(candidate, barAttr) ??
                (string(candidate, kAXRoleAttribute) == kAXScrollBarRole ? candidate : nil)
            guard let bar, string(bar, kAXOrientationAttribute) != excludedOrientation else { continue }
            var writable: DarwinBoolean = false
            let min = (attribute(bar, kAXMinValueAttribute) as? NSNumber)?.doubleValue ?? 0
            let max = (attribute(bar, kAXMaxValueAttribute) as? NSNumber)?.doubleValue ?? 1
            if let value = (attribute(bar, kAXValueAttribute) as? NSNumber)?.doubleValue, max > min,
               AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &writable) == .success, writable.boolValue {
                let distance = params["distance"] as? Double ?? 400
                let step = (max - min) * Swift.min(1, 0.15 * distance / 400)
                let target: Double
                switch direction {
                case "top": target = min
                case "bottom": target = max
                case "up", "left": target = Swift.max(min, value - step)
                default: target = Swift.min(max, value + step)
                }
                let status = AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: target))
                guard status == .success else { throw Failure(message: "macOS did not confirm scrolling.", precondition: false) }
                window.capture = nil
                return ["scrolled": value != target, "direction": direction]
            }
            let action = (direction == "up" || direction == "left") ? kAXDecrementAction : kAXIncrementAction
            if ["up", "down", "left", "right"].contains(direction), availableActions(bar).contains(action), params["distance"] as? Int == 400 {
                try perform(action, on: bar)
                window.capture = nil
                return ["scrolled": true, "direction": direction]
            }
        }
        throw Failure(message: "No \(horizontal ? "horizontal" : "vertical") AX scrollbar supports this operation. Select an exposed scroll area by @eN.")
    }

    private func matches(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any]) -> Bool {
        let state = params["state"] as? String ?? "visible"
        let query = params["text"] as? String
        let exact = params["exact"] as? Bool == true
        func match(_ target: AXUIElement) -> Bool {
            guard string(target, kAXRoleAttribute) != nil else { return false }
            if let query {
                var values = [string(target, kAXTitleAttribute), string(target, kAXDescriptionAttribute)]
                if string(target, kAXSubroleAttribute) != kAXSecureTextFieldSubrole { values.append(string(target, kAXValueAttribute)) }
                guard values.compactMap({ $0 }).contains(where: { exact ? $0 == query : $0.localizedCaseInsensitiveContains(query) })
                else { return false }
            }
            if state == "attached" || state == "detached" { return true }
            return attribute(window.element, kAXMinimizedAttribute) as? Bool != true &&
                frame(target).map { !$0.isEmpty && (frame(window.element)?.intersects($0) == true
                    || (NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
                        && isWithin(target, roots: windowExtras(app, window)))) } == true
        }
        let found: Bool
        if params["ref"] != nil {
            found = (try? referencedElement(app, window, params)).map(match) ?? false
        } else {
            var queue = [window.element] + windowExtras(app, window)
            var seen = Set<AXUIElement>()
            var result = false
            while !queue.isEmpty, seen.count < 1500 {
                let current = queue.removeLast()
                guard seen.insert(current).inserted else { continue }
                if match(current) { result = true; break }
                queue.append(contentsOf: attribute(current, kAXChildrenAttribute) as? [AXUIElement] ?? [])
            }
            if !result && !queue.isEmpty { return false }
            found = result
        }
        return (state == "hidden" || state == "detached") ? !found : found
    }

    private func isForeground(_ app: NSRunningApplication, _ window: Window) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        let focused = elementAttribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute)
        return focused.map { CFEqual($0, window.element) } == true
    }

    private func requireActionsResumed() throws {
        guard !preview.isPaused else {
            throw Failure(message: "Desktop actions are paused. Use Resume Actions in the Mearl menu bar item.")
        }
    }

    private func ensureForeground(_ app: NSRunningApplication, _ window: Window, deadline: Double?) async throws {
        try checkActionDeadline(deadline)
        if isForeground(app, window) { return }
        guard !app.isTerminated, attribute(window.element, kAXMinimizedAttribute) as? Bool != true else {
            throw Failure(message: "Restore the target macOS window before sending physical input.")
        }
        if !app.isActive { _ = app.activate() }
        _ = AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var requestedFocus = false
        for _ in 0..<12 {
            try checkActionDeadline(deadline)
            try requireActionsResumed()
            if isForeground(app, window) { return }
            if !requestedFocus, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                requestedFocus = true
                _ = AXUIElementSetAttributeValue(root, kAXFocusedWindowAttribute as CFString, window.element)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure(message: "macOS could not focus the target window. Bring that window to the foreground and retry.")
    }

    private func keyboardFocusPID() -> pid_t? {
        guard let focused = elementAttribute(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute) else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(focused, &pid) == .success && pid > 0 ? pid : nil
    }

    private func canSetMainWindow(_ window: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(window, kAXMainAttribute as CFString, &settable) == .success && settable.boolValue
    }

    private func waitForKeyboardWindow(_ root: AXUIElement, _ window: AXUIElement, deadline: Double? = nil) async throws -> Bool {
        for _ in 0..<12 {
            try checkActionDeadline(deadline)
            if elementAttribute(root, kAXFocusedWindowAttribute).map({ CFEqual($0, window) }) == true { return true }
            try await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    private func restoreKeyboardWindow(_ app: NSRunningApplication, _ root: AXUIElement,
                                       from target: AXUIElement, to previous: AXUIElement) async -> Bool {
        if app.isTerminated { return true }
        guard let current = elementAttribute(root, kAXFocusedWindowAttribute) else { return false }
        if CFEqual(current, previous) { return true }
        guard CFEqual(current, target),
              let focusedPID = keyboardFocusPID(), focusedPID != app.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier, !app.isActive,
              AXUIElementSetAttributeValue(previous, kAXMainAttribute as CFString, kCFBooleanTrue) == .success else { return false }
        return (try? await waitForKeyboardWindow(root, previous)) == true
    }

    private func postBackgroundKey(_ app: NSRunningApplication, _ window: Window, down: CGEvent, up: CGEvent,
                                   deadline: Double?) async throws -> [String: Any] {
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        guard CGPreflightPostEventAccess() else { throw Failure(message: "Allow the Mearl host to post macOS input events.") }
        guard !app.isTerminated, attribute(window.element, kAXMinimizedAttribute) as? Bool != true,
              let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let focusedPID = keyboardFocusPID(),
              let previous = elementAttribute(root, kAXFocusedWindowAttribute) else {
            throw Failure(message: "Background keyboard input requires a non-minimized target and verifiable keyboard focus.")
        }
        let switchesWindow = !CFEqual(previous, window.element)
        if switchesWindow {
            guard foreground != pid, focusedPID != pid, !app.isActive else {
                throw Failure(message: "Background keyboard input cannot switch windows in the foreground app.")
            }
            guard canSetMainWindow(window.element), canSetMainWindow(previous) else {
                throw Failure(message: "This macOS app does not expose a reversible background window switch.")
            }
        }
        try checkActionDeadline(deadline)
        try requireActionsResumed()

        var dispatchError: Error?
        do {
            if switchesWindow {
                guard !app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,
                      keyboardFocusPID() == focusedPID else {
                    throw Failure(message: "Keyboard focus changed before the requested background window switch.")
                }
                guard AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue) == .success,
                      try await waitForKeyboardWindow(root, window.element, deadline: deadline) else {
                    throw Failure(message: "macOS could not switch keyboard focus to the requested background window.")
                }
            }
            let responderWindow = elementAttribute(root, kAXFocusedUIElementAttribute).flatMap { elementAttribute($0, kAXWindowAttribute) }
            guard !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,
                  keyboardFocusPID() == focusedPID,
                  elementAttribute(root, kAXFocusedWindowAttribute).map({ CFEqual($0, window.element) }) == true,
                  responderWindow.map({ CFEqual($0, window.element) }) != false else {
                throw Failure(message: "Keyboard focus changed before dispatch to the requested macOS window.")
            }
            try checkActionDeadline(deadline)
            try requireActionsResumed()
            window.capture = nil
            down.postToPid(pid)
            up.postToPid(pid)
        } catch {
            dispatchError = error
        }

        if dispatchError == nil {
            // Give the asynchronous key events time to reach the target before changing its focus again.
            // The AX round trip during restoration also waits on the app's UI thread.
            try? await Task.sleep(for: .milliseconds(100))
        }
        if switchesWindow {
            if !(await restoreKeyboardWindow(app, root, from: window.element, to: previous)) {
                let message = "The original keyboard window could not be restored. Check the app before retrying."
                if dispatchError != nil { throw Failure(message: "No background key was posted. \(message)") }
                throw Failure(message: "The background key was posted. \(message)", precondition: false)
            }
        }
        if let dispatchError { throw dispatchError }
        if (foreground != pid && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid) ||
           (focusedPID != pid && keyboardFocusPID() == pid) {
            throw Failure(message: "The background key was posted and the target app took focus. Check the app before retrying.", precondition: false)
        }
        return ["pressed": true, "dispatchMode": "backgroundKeyboard"]
    }

    private func pressKey(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any],
                          deadline: Double?) async throws -> [String: Any] {
        let key = (params["key"] as? String ?? "").lowercased()
        let modifiers = params["modifiers"] as? [String] ?? []
        let backgroundKeyboard = attached[app.processIdentifier]?.backgroundKeyboard == true
        if !backgroundKeyboard, modifiers.isEmpty, params["pressMode"] as? String != "keyboard",
           let action = ["enter": kAXConfirmAction, "return": kAXConfirmAction,
                         "escape": kAXCancelAction, "esc": kAXCancelAction][key] {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            let inside = [elementAttribute(root, kAXFocusedUIElementAttribute)].compactMap { $0 }.filter {
                isWithin($0, roots: [window.element] + windowExtras(app, window))
            }
            let targets = inside + windowExtras(app, window).filter { string($0, kAXRoleAttribute) == kAXSheetRole } + [window.element]
            if let target = targets.first(where: { availableActions($0).contains(action) }) {
                try checkActionDeadline(deadline)
                window.capture = nil
                try perform(action, on: target)
                return ["pressed": true, "dispatchMode": "ax"]
            }
        }
        let keys: [String: CGKeyCode] = [
            "enter": 36, "return": 36, "escape": 53, "esc": 53, "tab": 48, "space": 49, " ": 49,
            "backspace": 51, "delete": 117, "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
            "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4, "i": 34, "j": 38, "k": 40,
            "l": 37, "m": 46, "n": 45, "o": 31, "p": 35, "q": 12, "r": 15, "s": 1, "t": 17, "u": 32,
            "v": 9, "w": 13, "x": 7, "y": 16, "z": 6, "0": 29, "1": 18, "2": 19, "3": 20, "4": 21,
            "5": 23, "6": 22, "7": 26, "8": 28, "9": 25,
        ]
        let flags: [String: CGEventFlags] = ["shift": .maskShift, "control": .maskControl, "ctrl": .maskControl,
            "alt": .maskAlternate, "option": .maskAlternate, "meta": .maskCommand, "command": .maskCommand, "cmd": .maskCommand]
        var combined = CGEventFlags()
        for modifier in modifiers {
            guard let flag = flags[modifier.lowercased()] else { throw Failure(message: "Unsupported macOS keyboard modifier.") }
            combined.insert(flag)
        }
        guard let code = keys[key], let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw Failure(message: "Unsupported macOS key.")
        }
        down.flags = combined
        up.flags = combined
        if backgroundKeyboard { return try await postBackgroundKey(app, window, down: down, up: up, deadline: deadline) }
        try await ensureForeground(app, window, deadline: deadline)
        window.capture = nil
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return ["pressed": true, "dispatchMode": "keyboard"]
    }

    private func clickOcr(_ app: NSRunningApplication, _ window: Window, _ ref: String, _ ocr: OcrTarget,
                          mouseOnly: Bool, button: String, clickCount: Int, modifiers: [String],
                          deadline: Double?) async throws -> [String: Any] {
        guard let bounds = frame(window.element), sameBounds(bounds, ocr.windowFrame) else {
            window.ocrRefs.removeAll()
            throw Failure(message: "The macOS window moved or resized since the OCR snapshot. Run page_snapshot again.")
        }
        let location = CGPoint(x: bounds.minX + ocr.normalizedCenter.x * bounds.width,
                               y: bounds.minY + ocr.normalizedCenter.y * bounds.height)
        let appRoot = AXUIElementCreateApplication(app.processIdentifier)
        let forceMouse = mouseOnly || button != "left" || clickCount > 1 || !modifiers.isEmpty
        if !forceMouse {
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(appRoot, Float(location.x), Float(location.y), &hit) == .success, let hit {
                let ancestors = ancestry(hit)
                let candidates: [AXUIElement]
                if let index = ancestors.firstIndex(of: window.element) {
                    candidates = Array(ancestors[..<index])
                } else if elementAttribute(hit, kAXWindowAttribute).map({ CFEqual($0, window.element) }) == true {
                    candidates = [hit]
                } else {
                    candidates = []
                }
                for element in candidates {
                    guard attribute(element, kAXEnabledAttribute) as? Bool != false else {
                        throw Failure(message: "The macOS control under this OCR target is disabled.")
                    }
                    if let action = clickAction(element) {
                        try checkActionDeadline(deadline)
                        window.capture = nil
                        try perform(action, on: element)
                        return ["clicked": true, "target": ref, "dispatchMode": "ax", "via": "ocr"]
                    }
                }
            }
        }
        try await ensureForeground(app, window, deadline: deadline)
        guard let currentBounds = frame(window.element), sameBounds(currentBounds, ocr.windowFrame) else {
            window.ocrRefs.removeAll()
            throw Failure(message: "The macOS window moved or resized. Run page_snapshot again.")
        }
        guard mouseTargetsWindow(at: location, window: window, captureID: ocr.windowID) else {
            throw Failure(message: "The OCR target point is obstructed or macOS could not verify its target window.")
        }
        guard isForeground(app, window) else {
            throw Failure(message: "The target window lost focus before clicking the OCR target.")
        }
        try checkActionDeadline(deadline)
        window.capture = nil
        try postMouseClick(at: location, button: button, clickCount: clickCount, modifiers: modifiers)
        return ["clicked": true, "target": ref, "dispatchMode": "mouse", "via": "ocr", "button": button, "clickCount": clickCount]
    }

    private func drag(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any],
                      deadline: Double?) async throws -> [String: Any] {
        guard let bounds = frame(window.element) else { throw Failure(message: "The target window has no bounds.") }
        func position(_ input: Any?) throws -> (point: CGPoint, windowID: CGWindowID?) {
            if let ref = input as? String {
                if let ocr = window.ocrRefs[ref] {
                    guard sameBounds(bounds, ocr.windowFrame) else {
                        throw Failure(message: "The macOS window moved or resized since the OCR snapshot. Run page_snapshot again.")
                    }
                    return (CGPoint(x: bounds.minX + ocr.normalizedCenter.x * bounds.width,
                                    y: bounds.minY + ocr.normalizedCenter.y * bounds.height), ocr.windowID)
                }
                if let elementBounds = frame(try referencedElement(app, window, ["ref": ref])) {
                    return (CGPoint(x: elementBounds.midX, y: elementBounds.midY), nil)
                }
            }
            guard let raw = input as? [String: Any], let x = raw["x"] as? Double, let y = raw["y"] as? Double,
                  let capture = window.capture, capture.frame == bounds, x >= 0, y >= 0,
                  x < Double(capture.width), y < Double(capture.height) else {
                throw Failure(message: "Use a current @eN or take a fresh screenshot for drag endpoints.")
            }
            return (CGPoint(x: bounds.minX + x * bounds.width / Double(capture.width),
                            y: bounds.minY + y * bounds.height / Double(capture.height)), capture.windowID)
        }
        let start = try position(params["from"])
        let end = try position(params["to"])
        let from = start.point
        let to = end.point
        guard bounds.contains(from), bounds.contains(to) else {
            throw Failure(message: "Both drag endpoints must be within the target window.")
        }
        func event(_ type: CGEventType, _ location: CGPoint) -> CGEvent? {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .left)
        }
        guard let down = event(.leftMouseDown, from), let up = event(.leftMouseUp, from) else {
            throw Failure(message: "macOS could not create drag events.")
        }
        try await ensureForeground(app, window, deadline: deadline)
        guard frame(window.element) == bounds, try position(params["from"]).point == from,
              try position(params["to"]).point == to,
              mouseTargetsWindow(at: from, window: window, captureID: start.windowID),
              mouseTargetsWindow(at: to, window: window, captureID: end.windowID), isForeground(app, window) else {
            throw Failure(message: "The window moved, lost focus, or has an obstructed drag endpoint. Refresh its snapshot or screenshot.")
        }
        try checkActionDeadline(deadline)
        let duration = params["durationMs"] as? Int ?? 400
        let steps = Swift.max(1, duration / 16)
        var last = from
        down.post(tap: .cghidEventTap)
        defer { up.location = last; up.post(tap: .cghidEventTap); window.capture = nil }
        for step in 1...steps {
            try await Task.sleep(for: .milliseconds(duration / steps))
            guard isForeground(app, window), !preview.isPaused else {
                throw Failure(message: "The target lost focus or actions were paused during the drag.", precondition: false)
            }
            let ratio = Double(step) / Double(steps)
            last = CGPoint(x: from.x + (to.x - from.x) * ratio, y: from.y + (to.y - from.y) * ratio)
            event(.leftMouseDragged, last)?.post(tap: .cghidEventTap)
        }
        return ["dragged": true]
    }

    private func focusForPaste(_ app: NSRunningApplication, _ window: Window, _ element: AXUIElement,
                               deadline: Double?) async throws {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        func isElementFocused() -> Bool {
            guard let focused = elementAttribute(root, kAXFocusedUIElementAttribute) else { return false }
            return CFEqual(focused, element) || isWithin(focused, roots: [element])
        }
        if isElementFocused() { return }
        _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try await Task.sleep(for: .milliseconds(40))
        try checkActionDeadline(deadline)
        try requireActionsResumed()
        if isElementFocused() { return }
        if let rect = frame(element), let windowBounds = frame(window.element) {
            let clipped = windowBounds.intersection(rect)
            if !clipped.isNull, !clipped.isEmpty {
                let point = CGPoint(x: clipped.midX, y: clipped.midY)
                if mouseTargetsWindow(at: point, window: window, captureID: nil),
                   let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                   let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                    try await Task.sleep(for: .milliseconds(60))
                    try checkActionDeadline(deadline)
                    try requireActionsResumed()
                }
            }
        }
    }

    private func upload(_ app: NSRunningApplication, _ window: Window, _ params: [String: Any],
                        deadline: Double?) async throws -> [String: Any] {
        let element = try referencedElement(app, window, params)
        guard attribute(element, kAXEnabledAttribute) as? Bool != false else {
            throw Failure(message: "The target macOS control is disabled.")
        }
        guard let paths = params["filePaths"] as? [String], !paths.isEmpty else {
            throw Failure(message: "Supply at least one existing local file path for page_upload.")
        }
        var fileURLs: [NSURL] = []
        for path in paths {
            var isDirectory: ObjCBool = false
            guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                throw Failure(message: "Desktop upload file does not exist or is not a regular file: \(path)")
            }
            fileURLs.append(NSURL(fileURLWithPath: path))
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else {
            throw Failure(message: "macOS could not create paste keyboard events.")
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        try await ensureForeground(app, window, deadline: deadline)
        try await focusForPaste(app, window, element, deadline: deadline)
        guard isForeground(app, window) else {
            throw Failure(message: "The target window lost focus before pasting the files.")
        }
        try checkActionDeadline(deadline)
        try requireActionsResumed()

        let pasteboard = NSPasteboard.general
        let savedItems: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(fileURLs) else {
            throw Failure(message: "macOS could not stage the selected files on the clipboard.")
        }
        if fileURLs.count == 1, let fileURL = fileURLs.first as URL? {
            let ext = fileURL.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "gif", "webp", "tif", "tiff", "bmp", "heic"].contains(ext),
               let image = NSImage(contentsOf: fileURL) {
                if ext == "png", let rawPng = try? Data(contentsOf: fileURL) {
                    pasteboard.addTypes([.png], owner: nil)
                    pasteboard.setData(rawPng, forType: .png)
                }
                if let tiff = image.tiffRepresentation {
                    pasteboard.addTypes([.tiff], owner: nil)
                    pasteboard.setData(tiff, forType: .tiff)
                }
            }
        }
        let stagedChangeCount = pasteboard.changeCount
        defer {
            if pasteboard.changeCount == stagedChangeCount {
                pasteboard.clearContents()
                let restored: [NSPasteboardItem] = savedItems.compactMap { entries in
                    guard !entries.isEmpty else { return nil }
                    let item = NSPasteboardItem()
                    for (type, data) in entries { item.setData(data, forType: type) }
                    return item
                }
                if !restored.isEmpty { _ = pasteboard.writeObjects(restored) }
            }
        }
        window.capture = nil
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(250))
        return ["uploaded": true, "fileCount": paths.count, "dispatchMode": "clipboard"] as [String: Any]
    }

    private func typeFocused(_ app: NSRunningApplication, _ window: Window, text: String, clearFirst: Bool,
                             deadline: Double?) async throws -> [String: Any] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if let focused = elementAttribute(root, kAXFocusedUIElementAttribute),
           isWithin(focused, roots: [window.element] + windowExtras(app, window)) {
            var settable: DarwinBoolean = false
            if attribute(focused, kAXEnabledAttribute) as? Bool != false,
               AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &settable) == .success,
               settable.boolValue {
                let previous = string(focused, kAXValueAttribute)
                if clearFirst || previous != nil {
                    window.capture = nil
                    let status = AXUIElementSetAttributeValue(focused, kAXValueAttribute as CFString, ((clearFirst ? "" : previous ?? "") + text) as CFString)
                    if status == .success {
                        return ["typed": true, "textLength": text.utf16.count, "dispatchMode": "ax"] as [String: Any]
                    }
                }
            }
        }
        try await ensureForeground(app, window, deadline: deadline)
        guard isForeground(app, window) else {
            throw Failure(message: "The target window lost focus before typing.")
        }
        try checkActionDeadline(deadline)
        try requireActionsResumed()
        if clearFirst {
            if let downA = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let upA = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false),
               let downDel = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true),
               let upDel = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: false) {
                downA.flags = .maskCommand; upA.flags = .maskCommand
                downA.post(tap: .cghidEventTap); upA.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(40))
                downDel.post(tap: .cghidEventTap); upDel.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        if text.isEmpty {
            window.capture = nil
            return ["typed": true, "textLength": 0, "dispatchMode": "keyboard"] as [String: Any]
        }
        guard let downV = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let upV = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else {
            throw Failure(message: "macOS could not create the paste key events.")
        }
        downV.flags = .maskCommand
        upV.flags = .maskCommand
        let pasteboard = NSPasteboard.general
        let savedItems: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }
        pasteboard.clearContents()
        var stagedChangeCount = pasteboard.changeCount
        defer {
            if pasteboard.changeCount == stagedChangeCount {
                pasteboard.clearContents()
                let restored: [NSPasteboardItem] = savedItems.compactMap { entries in
                    guard !entries.isEmpty else { return nil }
                    let item = NSPasteboardItem()
                    for (type, data) in entries { item.setData(data, forType: type) }
                    return item
                }
                if !restored.isEmpty { _ = pasteboard.writeObjects(restored) }
            }
        }
        guard pasteboard.setString(text, forType: .string) else {
            throw Failure(message: "macOS could not stage the text on the clipboard.")
        }
        stagedChangeCount = pasteboard.changeCount
        window.capture = nil
        downV.post(tap: .cghidEventTap)
        upV.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(150))
        return ["typed": true, "textLength": text.utf16.count, "dispatchMode": "clipboard"] as [String: Any]
    }

    func run(_ command: String, _ params: [String: Any], deadline: Double?) async throws -> Any {
        switch command {
        case "apps": return appOptions(runningOnly: params["operation"] as? String == "attach")
        case "open": return try await open(params)
        case "alive":
            let alive = (params["apps"] as? [[String: Any]] ?? []).compactMap { running($0)?.processIdentifier }
            for pid in Array(attached.keys) where !alive.contains(pid) { forget(pid) }
            return alive
        case "detach":
            if let app = running(params) { forget(app.processIdentifier) }
            return true
        default: break
        }
        let app = try requireApp(params)
        switch command {
        case "close":
            try requireActionsResumed()
            if !app.terminate() { throw Failure(message: "macOS declined the App's quit request.") }
            for _ in 0..<40 {
                if app.isTerminated { forget(app.processIdentifier); return true }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw Failure(message: "The App has not exited. Check for a confirmation dialog.", precondition: false)
        case "release":
            windows[app.processIdentifier]?.forEach { window in window.refs.removeAll(); window.ocrRefs.removeAll(); window.capture = nil }
            return true
        case "windows":
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            let focused = elementAttribute(axApp, kAXFocusedWindowAttribute)
            let available = try refreshWindows(app)
            let active = available.first { window in focused.map { CFEqual($0, window.element) } ?? false }
            if preview.targetPID == app.processIdentifier, !available.contains(where: { $0.id == preview.targetTabID }) {
                follow(app, tab: active ?? available.first)
            }
            let tabs: [[String: Any]] = available.map { window in
                ["tabId": window.id, "id": window.id, "kind": "window",
                 "title": string(window.element, kAXTitleAttribute) ?? app.localizedName ?? "",
                 "url": "", "appId": appIdentifier(app),
                 "active": focused.map { CFEqual($0, window.element) } ?? false]
            }
            return ["tabs": tabs]
        default: break
        }
        let window = try requireWindow(app, params)
        follow(app, tab: window)
        if ["click", "clickPoint", "hover", "type", "scroll", "pressKey", "drag", "upload", "closeWindow"].contains(command) {
            try requireActionsResumed()
        }
        switch command {
        case "snapshot":
            return await snapshot(app, window, maxNodes: params["maxNodes"] as? Int ?? 200,
                                  maxDepth: params["depth"] as? Int ?? 15,
                                  ocrMode: params["ocr"] as? String ?? "auto")
        case "matches": return matches(app, window, params)
        case "scroll": return try scroll(app, window, params)
        case "pressKey": return try await pressKey(app, window, params, deadline: deadline)
        case "drag": return try await drag(app, window, params, deadline: deadline)
        case "upload": return try await upload(app, window, params, deadline: deadline)
        case "hover": return try await hover(app, window, params, deadline: deadline)
        case "closeWindow":
            guard let button = elementAttribute(window.element, kAXCloseButtonAttribute) else {
                throw Failure(message: "This window does not expose a close button.")
            }
            try press(button)
            for _ in 0..<20 {
                if app.isTerminated {
                    forget(app.processIdentifier)
                    return ["closed": true]
                }
                let available = try refreshWindows(app)
                if !available.contains(where: { $0.id == window.id }) {
                    follow(app, tab: available.first)
                    return ["closed": true]
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Failure(message: "The window is still open. Check for a confirmation dialog.", precondition: false)
        case "clickPoint": return try await clickPoint(app, window, params, deadline: deadline)
        case "click":
            let button = params["button"] as? String ?? "left"
            let clickCount = params["clickCount"] as? Int ?? 1
            let modifiers = params["modifiers"] as? [String] ?? []
            let mouseOnly = params["mouseOnly"] as? Bool == true || button != "left" || clickCount > 1 || !modifiers.isEmpty
            if let ref = params["ref"] as? String, let ocr = window.ocrRefs[ref] {
                return try await clickOcr(app, window, ref, ocr, mouseOnly: mouseOnly, button: button, clickCount: clickCount, modifiers: modifiers, deadline: deadline)
            }
            let element = try referencedElement(app, window, params)
            if mouseOnly {
                guard let elementBounds = frame(element), !elementBounds.isEmpty else {
                    throw Failure(message: "The referenced macOS control has no screen bounds for mouse clicking.")
                }
                let location = CGPoint(x: elementBounds.midX, y: elementBounds.midY)
                try await ensureForeground(app, window, deadline: deadline)
                guard mouseTargetsWindow(at: location, window: window, captureID: nil) else {
                    throw Failure(message: "The control click point is obstructed or macOS could not verify its target window.")
                }
                guard isForeground(app, window) else {
                    throw Failure(message: "The target window lost focus before the click.")
                }
                try checkActionDeadline(deadline)
                window.capture = nil
                try postMouseClick(at: location, button: button, clickCount: clickCount, modifiers: modifiers)
                return ["clicked": true, "target": params["ref"] as? String ?? "", "dispatchMode": "mouse", "button": button, "clickCount": clickCount] as [String: Any]
            }
            window.capture = nil
            try press(element)
            return ["clicked": true, "target": params["ref"] as? String ?? ""] as [String: Any]
        case "type":
            guard let text = params["text"] as? String else {
                throw Failure(message: "Supply text for page_type.")
            }
            let clear = params["clearFirst"] as? Bool == true
            if params["ref"] as? String == ":focus" {
                return try await typeFocused(app, window, text: text, clearFirst: clear, deadline: deadline)
            }
            if let ref = params["ref"] as? String, window.ocrRefs[ref] != nil {
                throw Failure(message: "OCR references support page_click, page_hover, and page_drag. Click the target to focus it, then call page_type with selector \":focus\".")
            }
            let element = try referencedElement(app, window, params)
            var settable: DarwinBoolean = false
            guard attribute(element, kAXEnabledAttribute) as? Bool != false,
                  AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
                  settable.boolValue else { throw Failure(message: "macOS does not expose a writable value for this control.") }
            let previous = string(element, kAXValueAttribute)
            guard clear || previous != nil else { throw Failure(message: "Set clearFirst to replace the text field's unreadable value.") }
            window.capture = nil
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
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let desktop = Desktop()
        let input = AsyncStream<String> { continuation in
            DispatchQueue(label: "mearl.desktop.stdin").async {
                while let line = readLine() { continuation.yield(line) }
                continuation.finish()
            }
        }
        Task { @MainActor in
            for await line in input { await handle(line, desktop: desktop) }
            desktop.shutdown()
            application.terminate(nil)
        }
        application.run()
    }

    private static func handle(_ line: String, desktop: Desktop) async {
        guard let input = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let id = input["id"] as? Int, let command = input["command"] as? String else { return }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                              reason: "Handle a Desktop Provider request")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let response: [String: Any]
        do {
            let deadline = input["deadline"] as? Double
            try checkActionDeadline(deadline)
            let result = try await desktop.run(command, input["params"] as? [String: Any] ?? [:], deadline: deadline)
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
