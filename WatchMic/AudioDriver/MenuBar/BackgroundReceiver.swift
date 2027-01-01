import AppKit
import SwiftUI
import Combine

/// The receiver is owned by the application, not by the status window.
@MainActor private final class MenuDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let model = DeskMic()
    private var status: NSStatusItem?
    private var window: NSWindow?
    private var state: AnyCancellable?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status = item
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        state = Publishers.CombineLatest3(model.$live, model.$ready, model.$waiting)
            .sink { [weak self] live, ready, waiting in
                let image = live ? "waveform" : ready ? "applewatch" : "mic.slash"
                let title = live ? "手表正在收音" : ready ? "蓝牙待命" : waiting ? "等待蓝牙" : "接收已停止"
                let description = "屏渡麦克风 · " + title
                let icon = NSImage(systemSymbolName: image, accessibilityDescription: description)
                icon?.isTemplate = true
                self?.status?.button?.image = icon
                self?.status?.button?.toolTip = description
                self?.status?.button?.setAccessibilityLabel(description)
            }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        model.startInBackground()
        if !CommandLine.arguments.contains("--standby") { show() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let text = model.ready || model.waiting ? model.bluetoothDetail : (model.problem ?? "接收已停止")
        let label = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        label.isEnabled = false
        menu.addItem(label)
        menu.addItem(.separator())
        menu.addItem(withTitle: "显示屏渡麦克风…", action: #selector(show), keyEquivalent: "").target = self
        menu.addItem(withTitle: model.ready || model.waiting ? "停止接收" : "开启蓝牙接收",
                     action: #selector(toggle), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出屏渡麦克风", action: #selector(quit), keyEquivalent: "q").target = self
    }

    @objc private func sleeping() { model.sleep() }
    @objc private func waking() { if !quitting { model.wake() } }
    @objc private func toggle() {
        if model.ready || model.waiting { model.finish() }
        else { model.startInBackground() }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func show() {
        guard !quitting else { return }
        if window == nil {
            let host = NSHostingController(rootView: ReceiverView(model: model))
            let panel = NSWindow(contentViewController: host)
            panel.title = "屏渡麦克风"
            panel.styleMask = [.titled, .closable, .miniaturizable]
            panel.isReleasedWhenClosed = false
            panel.isRestorable = false
            panel.delegate = self
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { window = nil }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting = true
        model.finish()
        guard model.restoring else { return .terminateNow }
        Task { @MainActor [weak self] in
            for _ in 0..<45 {
                guard self?.model.restoring == true else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model.finish()
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }
}

@main @MainActor struct BackgroundReceiver {
    static func main() {
        let app = NSApplication.shared
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
               $0.processIdentifier != getpid() && !$0.isTerminated
           }) { return }
        let delegate = MenuDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
