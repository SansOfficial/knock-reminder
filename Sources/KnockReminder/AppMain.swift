import AppKit
import SwiftUI

/// 应用主代理：负责单实例检测、菜单栏常驻、设置窗口与浮层生命周期管理
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var store: ConfigStore!
    private var scheduler: ReminderScheduler!
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var activeOverlay: OverlayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例保护：若已有实例在运行则直接退出
        let bundleID = Bundle.main.bundleIdentifier ?? "com.jsp.knockreminder"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if running.count > 1 {
            NSApp.terminate(nil)
            return
        }

        // 默认作为菜单栏常驻应用（关闭设置窗口后隐藏 Dock 图标）
        NSApp.setActivationPolicy(.accessory)
        applyAppIcon()

        store = ConfigStore()
        scheduler = ReminderScheduler(store: store)

        store.onDidSave = { [weak self] beforeReminders, wasPaused in
            self?.scheduler.handleConfigChanged(beforeReminders: beforeReminders, wasPaused: wasPaused)
            self?.rebuildStatusMenu()
        }
        scheduler.onShowReminder = { [weak self] reminder in
            self?.showOverlay(for: reminder)
        }
        scheduler.onMenuNeedsUpdate = { [weak self] in
            self?.rebuildStatusMenu()
        }

        setupStatusItem()
        rebuildStatusMenu()

        // 后台预热 Metal 着色器管线、默认精灵图解码与音频引擎，确保首次敲屏 0ms 卡顿
        GlassMetalView.warmUpPipeline()
        SoundEngine.shared.warmUp()
        if let defaultChar = store.builtinCharacters.first {
            ImageAssetCache.shared.preload(url: defaultChar.sheetURL)
        }

        let hidden = CommandLine.arguments.contains("--hidden")
        if !hidden {
            openSettingsWindow()
        }

        // 支持 --demo 启动参数立即试敲一次
        if CommandLine.arguments.contains("--demo"), let first = store.reminders.first {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.scheduler.triggerTest(first)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭设置窗口后保持菜单栏常驻
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return true
    }

    // MARK: - 菜单栏图标与菜单

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = makeTrayIcon()
        item.button?.image?.isTemplate = false
        self.statusItem = item
    }

    /// 使用内置鲸鱼娘头像作为顶部菜单栏图标（找不到时降级为橙色圆点）
    private func makeTrayIcon() -> NSImage {
        let size = NSSize(width: 20, height: 20)
        if let thumbURL = store.builtinCharacters.first?.thumbURL,
           let src = NSImage(contentsOf: thumbURL) {
            let img = NSImage(size: size, flipped: false) { rect in
                NSGraphicsContext.current?.imageInterpolation = .high
                src.draw(in: rect.insetBy(dx: 0.5, dy: 0.5))
                return true
            }
            img.isTemplate = false
            return img
        }
        return NSImage(size: size, flipped: false) { rect in
            let inset = rect.insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(ovalIn: inset)
            let grad = NSGradient(
                starting: NSColor(red: 1.0, green: 0.72, blue: 0.36, alpha: 1.0),
                ending: NSColor(red: 1.0, green: 0.45, blue: 0.16, alpha: 1.0)
            )
            grad?.draw(in: path, relativeCenterPosition: NSPoint(x: 0, y: 0.25))
            return true
        }
    }

    private func rebuildStatusMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()

        let statusTitle: String
        if store.settings.paused {
            statusTitle = "已暂停"
        } else if let next = scheduler.upcomingText() {
            statusTitle = "下一次：\(next)"
        } else {
            statusTitle = "暂无待提醒"
        }
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开设置", action: #selector(menuOpenSettings), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let pauseItem = NSMenuItem(title: "暂停所有提醒", action: #selector(menuTogglePause), keyEquivalent: "")
        pauseItem.target = self
        pauseItem.state = store.settings.paused ? .on : .off
        menu.addItem(pauseItem)

        let testMenuItem = NSMenuItem(title: "立即试一下", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if store.reminders.isEmpty {
            let empty = NSMenuItem(title: "(无)", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
        } else {
            for (idx, r) in store.reminders.enumerated() {
                let it = NSMenuItem(title: r.title, action: #selector(menuTriggerTest(_:)), keyEquivalent: "")
                it.target = self
                it.tag = idx
                sub.addItem(it)
            }
        }
        testMenuItem.submenu = sub
        menu.addItem(testMenuItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.toolTip = store.settings.paused ? "敲屏提醒（已暂停）" : "敲屏提醒"
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func menuTogglePause() {
        let old = store.settings.paused
        store.settings.paused.toggle()
        store.save(previousPaused: old)
    }

    @objc private func menuTriggerTest(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0 && idx < store.reminders.count else { return }
        scheduler.triggerTest(store.reminders[idx])
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - 设置窗口

    /// 显式加载 AppIcon.icns 到运行态图标，确保 Dock 与 Command+Tab 切换器立即显示新图标
    private func applyAppIcon() {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            ?? ResourceLocator.url(forRelativePath: "AppIcon.icns"),
           let img = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = img
        }
    }

    private func openSettingsWindow() {
        NSApp.setActivationPolicy(.regular)
        applyAppIcon()
        if let win = settingsWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = SettingsView(store: store) { [weak self] item in
            self?.scheduler.triggerTest(item)
        }
        let host = NSHostingController(rootView: contentView)
        let win = NSWindow(contentViewController: host)
        win.title = "敲屏提醒"
        win.setContentSize(NSSize(width: 760, height: 680))
        win.minSize = NSSize(width: 640, height: 560)
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.center()
        win.delegate = self
        win.isReleasedWhenClosed = false
        self.settingsWindow = win

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === settingsWindow {
            settingsWindow = nil
            // 关闭设置窗口后隐藏 Dock 图标，保持纯菜单栏常驻
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - 提醒浮层

    private func showOverlay(for reminder: ReminderItem) {
        let resolved = store.resolveCharacter(reminder.character)
        let ctrl = OverlayController(reminder: reminder, settings: store.settings, character: resolved) { [weak self] snooze in
            self?.activeOverlay = nil
            self?.scheduler.notifyOverlayClosed(snooze: snooze)
        }
        self.activeOverlay = ctrl
        ctrl.start()
    }
}

/// 程序入口
@main
struct KnockReminderApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
