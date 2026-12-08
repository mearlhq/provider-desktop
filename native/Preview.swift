import AppKit
import ScreenCaptureKit

@MainActor
final class DesktopPreview: NSObject, NSWindowDelegate {
    struct Source {
        let filter: SCContentFilter
        let isAvailable: () -> Bool
    }

    private struct Target {
        let pid: pid_t
        let tabId: Int?
        let title: String
        let makeSource: () async throws -> Source
    }

    private var target: Target?
    private var statusItem: NSStatusItem?
    private var panel: NSPanel?
    private var imageView: NSImageView?
    private var message: NSTextField?
    private var capture: Task<Void, Never>?
    private var paused = false
    private let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true

    var isPaused: Bool { paused }
    var targetPID: pid_t? { target?.pid }
    var targetTabID: Int? { target?.tabId }

    private func local(_ cn: String, _ en: String) -> String { chinese ? cn : en }

    func follow(pid: pid_t, tabId: Int?, title: String,
                makeSource: @escaping () async throws -> Source) {
        let changed = target?.pid != pid || target?.tabId != tabId
        let titleChanged = target?.title != title
        target = Target(pid: pid, tabId: tabId, title: title, makeSource: makeSource)
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        }
        if changed || titleChanged {
            updateMenu()
            panel?.title = "Mearl — \(title)"
        }
        if changed && panel?.isVisible == true { startCapture() }
    }

    func clear() {
        hidePanel()
        panel = nil
        imageView = nil
        message = nil
        target = nil
        paused = false
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
    }

    private func updateMenu() {
        guard let target, let item = statusItem else { return }
        let state = paused ? local("已暂停", "Paused") : local("已接入", "Attached")
        item.button?.image = NSImage(systemSymbolName: paused ? "pause.circle" : "rectangle.on.rectangle",
                                     accessibilityDescription: "Mearl — \(state)")
        item.button?.toolTip = "Mearl — \(state) · \(target.title)"
        let menu = NSMenu()
        let status = NSMenuItem(title: "\(target.title) · \(state)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        let showing = panel?.isVisible == true
        let preview = NSMenuItem(title: showing ? local("关闭窗口预览", "Close Window Preview")
                                               : local("显示窗口预览", "Show Window Preview"),
                                 action: #selector(togglePanel), keyEquivalent: "")
        preview.target = self
        menu.addItem(preview)
        let pause = NSMenuItem(title: paused ? local("恢复操作", "Resume Actions") : local("暂停操作", "Pause Actions"),
                               action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        item.menu = menu
    }

    @objc private func togglePause() {
        paused.toggle()
        updateMenu()
    }

    @objc private func togglePanel() {
        if panel?.isVisible == true { hidePanel(); return }
        guard let target else { return }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.title = "Mearl — \(target.title)"
        panel.orderFrontRegardless()
        updateMenu()
        startCapture()
    }

    private func makePanel() -> NSPanel {
        let size = NSSize(width: 330, height: 220)
        let visible = statusItem?.button?.window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let origin = visible.map { NSPoint(x: $0.maxX - size.width - 16, y: $0.maxY - size.height - 36) } ?? .zero
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 200, height: 145)
        panel.delegate = self

        let content = NSView(frame: NSRect(origin: .zero, size: size))
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        let label = NSTextField(wrappingLabelWithString: "")
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        for view in [image, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            image.topAnchor.constraint(equalTo: content.topAnchor),
            image.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            image.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            image.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        ])
        panel.contentView = content
        imageView = image
        message = label
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        stopCapture()
        Task { @MainActor in updateMenu() }
    }

    private func hidePanel() {
        stopCapture()
        panel?.orderOut(nil)
        updateMenu()
    }

    private func stopCapture() {
        capture?.cancel()
        capture = nil
        imageView?.image = nil
    }

    private func startCapture() {
        stopCapture()
        guard let target else { return }
        message?.isHidden = false
        message?.stringValue = local("正在读取目标窗口…", "Loading the target window…")
        capture = Task {
            do {
                let sourceCapture = try await target.makeSource()
                let filter = sourceCapture.filter
                let source = filter.contentRect.size
                let scale = min(640 / max(source.width, 1), 480 / max(source.height, 1), 1)
                let config = SCStreamConfiguration()
                config.width = max(1, Int((source.width * scale).rounded()))
                config.height = max(1, Int((source.height * scale).rounded()))
                config.ignoreShadowsSingleWindow = true
                while !Task.isCancelled && panel?.isVisible == true {
                    guard sourceCapture.isAvailable() else { throw CocoaError(.fileNoSuchFile) }
                    let frame = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    guard !Task.isCancelled, panel?.isVisible == true else { return }
                    imageView?.image = NSImage(cgImage: frame, size: .zero)
                    message?.isHidden = true
                    try await Task.sleep(for: .milliseconds(650))
                }
            } catch {
                guard !Task.isCancelled, panel?.isVisible == true else { return }
                imageView?.image = nil
                message?.isHidden = false
                message?.stringValue = CGPreflightScreenCaptureAccess()
                    ? local("窗口预览暂不可用。关闭后重开可重试。", "Window preview unavailable. Reopen the preview to try again.")
                    : local("请在系统设置中授予屏幕录制权限。", "Allow Screen Recording in System Settings to see the window.")
            }
        }
    }
}
