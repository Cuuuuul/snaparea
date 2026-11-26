//
//  SnapArea — 极简区域截图
//  菜单栏常驻 · 全局快捷键 · 截图自动进剪贴板 · 桌面暂存 7 天自动清理
//

import Cocoa
import Carbon.HIToolbox

// MARK: - 常量

private let kHotKeySignature: OSType = 0x534E4150          // 'SNAP'
private let kHotKeyID: UInt32 = 1
private let kRetentionDays = 7
private let kFilePrefix = "Snap_"
private let kLaunchAgentLabel = "local.snaparea"

private var gDelegate: SnapAreaDelegate?

// MARK: - 快捷键模型（可持久化、可在菜单里改）

struct HotKey {
    var keyCode: UInt16
    var modifiers: UInt32
    var text: String

    static let `default` = HotKey(
        keyCode: UInt16(kVK_ANSI_A),
        modifiers: UInt32(optionKey | cmdKey),
        text: "⌥⌘A"
    )

    static var current: HotKey {
        let defaults = UserDefaults.standard
        guard let code = defaults.object(forKey: "hotKeyCode") as? Int,
              let mods = defaults.object(forKey: "hotKeyMods") as? Int,
              let text = defaults.string(forKey: "hotKeyText") else {
            return .default
        }
        return HotKey(keyCode: UInt16(code), modifiers: UInt32(mods), text: text)
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(Int(keyCode), forKey: "hotKeyCode")
        defaults.set(Int(modifiers), forKey: "hotKeyMods")
        defaults.set(text, forKey: "hotKeyText")
    }
}

func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
    var modifiers: UInt32 = 0
    if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
    if flags.contains(.option) { modifiers |= UInt32(optionKey) }
    if flags.contains(.control) { modifiers |= UInt32(controlKey) }
    if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
    return modifiers
}

// MARK: - 轻量工具

/// 截图暂存目录：~/Desktop/截图（可用环境变量 SNAP_AREA_DIR 覆盖）
func storeDirectory() -> URL {
    if let custom = ProcessInfo.processInfo.environment["SNAP_AREA_DIR"], !custom.isEmpty {
        return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Desktop/截图", isDirectory: true)
}

/// 删除暂存目录中超过 N 天的截图（只碰 Snap_*.png，绝不动用户其它文件）
@discardableResult
func purgeExpiredScreenshots(days: Int = kRetentionDays) -> Int {
    let fm = FileManager.default
    let dir = storeDirectory()
    guard let urls = try? fm.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else { return 0 }

    let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
    var removed = 0
    for url in urls {
        guard url.lastPathComponent.hasPrefix(kFilePrefix),
              url.pathExtension.lowercased() == "png" else { continue }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
        guard values?.isRegularFile == true else { continue }
        if (values?.contentModificationDate ?? Date()) < cutoff {
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
    }
    return removed
}

/// 把 PNG 图片写进系统剪贴板（同时提供 PNG / TIFF 两种格式，兼容各类 App 粘贴）
func copyPNGToPasteboard(pngData: Data, image: NSImage) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.declareTypes([.png, .tiff], owner: nil)
    pasteboard.setData(pngData, forType: .png)
    if let tiff = image.tiffRepresentation {
        pasteboard.setData(tiff, forType: .tiff)
    }
}

// MARK: - 登录自启（LaunchAgent）

enum LaunchAgent {
    static let label = kLaunchAgentLabel

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static var executablePath: String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        } catch {
            return -1
        }
    }

    static func install() {
        let fm = FileManager.default
        try? fm.createDirectory(at: plistURL.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(executablePath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>LimitLoadToSessionType</key>
            <string>Aqua</string>
            <key>ProcessType</key>
            <string>Interactive</string>
        </dict>
        </plist>
        """
        try? plist.write(to: plistURL, atomically: true, encoding: .utf8)
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
    }

    static func uninstall() {
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// 程序被移动过位置时，把自启项里的可执行路径改成当前路径
    static func syncPathIfNeeded() {
        guard let data = try? Data(contentsOf: plistURL),
              let text = String(data: data, encoding: .utf8) else { return }
        guard !text.contains("<string>\(executablePath)</string>") else { return }
        install()
    }
}

// MARK: - App

final class SnapAreaDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {

    private let fm = FileManager.default
    private var statusItem: NSStatusItem!
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var statsItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var permissionItem: NSMenuItem!
    private var hintItem: NSMenuItem!
    private var cleanupTimer: Timer?
    private var isCapturing = false
    private var hudWindow: NSWindow?
    private var recorderWindow: NSWindow?
    private var recorderMonitor: Any?
    private var currentHotKey = HotKey.current

    // MARK: 启动

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例：走 launchd 自启时可能和手动打开的实例撞车，后到者退出
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        try? fm.createDirectory(at: storeDirectory(), withIntermediateDirectories: true)
        LaunchAgent.syncPathIfNeeded()
        purgeExpiredScreenshots()
        buildStatusItem()
        if !registerHotKey(currentHotKey) {
            DispatchQueue.main.async { [weak self] in
                self?.showHUD("快捷键 \(self?.currentHotKey.text ?? "") 被占用，请在菜单里重设")
            }
        }
        scheduleCleanup()
        requestScreenPermissionOnFirstRun()
    }

    // MARK: 菜单栏

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "camera.viewfinder",
                                accessibilityDescription: "SnapArea")
            image?.isTemplate = true
            button.image = image
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        rebuildMenu()
    }

    private func rebuildMenu() {
        guard let menu = statusItem.menu else { return }
        menu.removeAllItems()

        statusItem.button?.toolTip = "SnapArea 区域截图（\(currentHotKey.text)）"

        let capture = NSMenuItem(title: "截取区域　\(currentHotKey.text)",
                                 action: #selector(captureAction), keyEquivalent: "")
        capture.target = self
        menu.addItem(capture)

        hintItem = NSMenuItem(title: "设置快捷键…", action: #selector(changeHotKeyAction), keyEquivalent: "")
        hintItem.target = self
        menu.addItem(hintItem)

        menu.addItem(.separator())

        statsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statsItem.isEnabled = false
        menu.addItem(statsItem)

        let openFolder = NSMenuItem(title: "打开截图文件夹", action: #selector(openFolderAction), keyEquivalent: "")
        openFolder.target = self
        menu.addItem(openFolder)

        let clean = NSMenuItem(title: "立即清理 7 天前的截图", action: #selector(cleanupAction), keyEquivalent: "")
        clean.target = self
        menu.addItem(clean)

        menu.addItem(.separator())

        loginItem = NSMenuItem(title: "登录时自动启动", action: #selector(toggleLoginAction), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        permissionItem = NSMenuItem(title: "", action: #selector(openPermissionSettingsAction), keyEquivalent: "")
        permissionItem.target = self
        menu.addItem(permissionItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 SnapArea", action: #selector(quitAction), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        refreshStats()
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshStats()
    }

    private func refreshStats() {
        statsItem?.title = statsText()
        loginItem?.state = LaunchAgent.isEnabled ? .on : .off
        let permitted = CGPreflightScreenCaptureAccess()
        permissionItem?.title = permitted ? "屏幕录制权限：已允许" : "屏幕录制权限：未允许（点此设置）"
        permissionItem?.image = permitted
            ? nil
            : NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
    }

    private func statsText() -> String {
        let dir = storeDirectory()
        let urls = (try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var count = 0
        var bytes = 0
        for url in urls where url.lastPathComponent.hasPrefix(kFilePrefix) {
            count += 1
            bytes += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        if count == 0 { return "桌面暂无暂存截图" }
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "暂存 \(count) 张 · \(size)（7 天自动清理）"
    }

    // MARK: 全局快捷键

    private func installHotKeyHandler() {
        guard hotKeyHandlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { (_, event, _) -> OSStatus in
            guard let event = event else { return OSStatus(eventNotHandledErr) }
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            if status == noErr, hkID.signature == kHotKeySignature, hkID.id == kHotKeyID {
                DispatchQueue.main.async { gDelegate?.startCapture() }
                return noErr
            }
            return OSStatus(eventNotHandledErr)
        }, 1, &eventType, nil, &hotKeyHandlerRef)
    }

    @discardableResult
    private func registerHotKey(_ hotKey: HotKey) -> Bool {
        unregisterHotKey()
        installHotKeyHandler()
        let hotKeyID = EventHotKeyID(signature: kHotKeySignature, id: kHotKeyID)
        let status = RegisterEventHotKey(
            UInt32(hotKey.keyCode),
            hotKey.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        return status == noErr
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    @objc private func changeHotKeyAction() {
        guard recorderWindow == nil else { return }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 150),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        window.title = "设置截图快捷键"
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 150))
        let title = NSTextField(labelWithString: "请按下新的组合键")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.alignment = .center
        title.frame = NSRect(x: 20, y: 86, width: 360, height: 26)
        content.addSubview(title)

        let subtitle = NSTextField(labelWithString: "当前：\(currentHotKey.text)　需包含 ⌘ / ⌥ / ⌃ 之一")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.frame = NSRect(x: 20, y: 60, width: 360, height: 18)
        content.addSubview(subtitle)

        let hint = NSTextField(labelWithString: "按 Esc 取消")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .center
        hint.frame = NSRect(x: 20, y: 22, width: 360, height: 16)
        content.addSubview(hint)

        window.contentView = content
        window.makeKeyAndOrderFront(nil)
        bringToFront()

        // 录制期间先注销全局热键，否则按到旧组合键会被直接吃掉
        unregisterHotKey()
        recorderWindow = window
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self = self else { return event }
            return self.handleRecorderEvent(event)
        }
    }

    private func handleRecorderEvent(_ event: NSEvent) -> NSEvent? {
        if Int(event.keyCode) == Int(kVK_Escape) {
            closeRecorder()
            return nil
        }

        let modifiers = carbonModifiers(from: event.modifierFlags)
        let modifierOnlyCodes = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        if modifiers == 0 || modifierOnlyCodes.contains(Int(event.keyCode)) {
            NSSound.beep()
            return nil
        }

        let text = displayText(for: event)
        let candidate = HotKey(keyCode: event.keyCode, modifiers: modifiers, text: text)

        closeRecorder()
        if registerHotKey(candidate) {
            currentHotKey = candidate
            candidate.save()
            rebuildMenu()
            showHUD("快捷键已改为 \(text)")
        } else {
            _ = registerHotKey(currentHotKey)
            showHUD("\(text) 被其它软件占用，仍用 \(currentHotKey.text)")
        }
        return nil
    }

    private func closeRecorder() {
        if let monitor = recorderMonitor {
            NSEvent.removeMonitor(monitor)
            recorderMonitor = nil
        }
        if let window = recorderWindow {
            recorderWindow = nil
            window.delegate = nil
            window.orderOut(nil)
            window.close()
        }
        _ = registerHotKey(currentHotKey)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === recorderWindow else { return }
        if let monitor = recorderMonitor {
            NSEvent.removeMonitor(monitor)
            recorderMonitor = nil
        }
        recorderWindow = nil
        _ = registerHotKey(currentHotKey)
    }

    private func displayText(for event: NSEvent) -> String {
        var text = ""
        let flags = event.modifierFlags
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }

        var key = event.charactersIgnoringModifiers?.uppercased() ?? ""
        if key.isEmpty || key.unicodeScalars.first.map({ $0.value < 32 }) == true {
            switch Int(event.keyCode) {
            case Int(kVK_Space): key = "空格"
            case Int(kVK_Return): key = "↩"
            case Int(kVK_Tab): key = "⇥"
            case Int(kVK_Delete): key = "⌫"
            case 0x7B: key = "←"
            case 0x7C: key = "→"
            case 0x7D: key = "↓"
            case 0x7E: key = "↑"
            default: key = "键\(event.keyCode)"
            }
        }
        return text + key
    }

    // MARK: 截图

    @objc func startCapture() {
        guard !isCapturing else { return }
        hudWindow?.orderOut(nil)
        isCapturing = true

        let tempURL = fm.temporaryDirectory
            .appendingPathComponent("SnapArea-\(UUID().uuidString).png")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-t", "png", tempURL.path]

        let errorPipe = Pipe()
        task.standardError = errorPipe

        task.terminationHandler = { [weak self] _ in
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                self?.finishCapture(tempURL: tempURL, errorText: message)
            }
        }

        do {
            try task.run()
        } catch {
            isCapturing = false
            showAlert("无法启动截图", error.localizedDescription)
        }
    }

    private func finishCapture(tempURL: URL, errorText: String) {
        isCapturing = false
        defer { try? fm.removeItem(at: tempURL) }

        var fileSize = 0
        if let attrs = try? fm.attributesOfItem(atPath: tempURL.path),
           let size = attrs[.size] as? Int {
            fileSize = size
        }

        // 用户按 Esc 取消，或系统拦下了截图
        guard fileSize > 0 else {
            if !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess()
                showAlert(
                    "需要「屏幕录制」权限",
                    "系统设置 → 隐私与安全性 → 屏幕录制，勾选 SnapArea，然后重新打开本程序。\n\n系统提示：\(errorText.isEmpty ? "无法截取屏幕" : errorText)",
                    openSettings: true
                )
            }
            return
        }

        guard let data = try? Data(contentsOf: tempURL),
              let image = NSImage(data: data) else { return }

        copyPNGToPasteboard(pngData: data, image: image)

        var saved = true
        do {
            try fm.moveItem(at: tempURL, to: uniqueDestination())
        } catch {
            saved = false
        }

        purgeExpiredScreenshots()
        refreshStats()
        showHUD(saved ? "已复制 · 已存桌面" : "已复制到剪贴板")
    }

    private func uniqueDestination() -> URL {
        let dir = storeDirectory()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        let base = kFilePrefix + formatter.string(from: Date())
        var url = dir.appendingPathComponent(base + ".png")
        var index = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base)-\(index).png")
            index += 1
        }
        return url
    }

    // MARK: 清理

    private func scheduleCleanup() {
        cleanupTimer?.invalidate()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            purgeExpiredScreenshots()
        }
    }

    @objc private func cleanupAction() {
        let removed = purgeExpiredScreenshots()
        refreshStats()
        showHUD(removed > 0 ? "已清理 \(removed) 张旧截图" : "没有超过 7 天的截图")
    }

    // MARK: 菜单动作

    @objc private func captureAction() { startCapture() }

    @objc private func openFolderAction() {
        let dir = storeDirectory()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func toggleLoginAction() {
        if LaunchAgent.isEnabled {
            LaunchAgent.uninstall()
        } else {
            LaunchAgent.install()
        }
        refreshStats()
    }

    @objc private func openPermissionSettingsAction() {
        openScreenRecordingSettings()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    // MARK: 权限

    private func requestScreenPermissionOnFirstRun() {
        let key = "didRequestScreenPermission"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    private func openScreenRecordingSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    private func showAlert(_ title: String, _ message: String, openSettings: Bool = false) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        if openSettings { alert.addButton(withTitle: "打开系统设置") }
        alert.addButton(withTitle: "好")
        bringToFront()
        let response = alert.runModal()
        if openSettings, response == .alertFirstButtonReturn {
            openScreenRecordingSettings()
        }
    }

    private func bringToFront() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: 轻提示 HUD

    private func showHUD(_ text: String) {
        hudWindow?.orderOut(nil)

        let width = max(200, CGFloat(text.count) * 14 + 40)
        let height: CGFloat = 56
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: visible.midX - width / 2, y: visible.maxY - height - 16)

        let window = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .statusBar
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.82).cgColor
        container.layer?.cornerRadius = height / 2
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 12, y: (height - 18) / 2, width: width - 24, height: 18)
        container.addSubview(label)

        window.contentView = container
        window.alphaValue = 0
        window.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            window.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.35
                window.animator().alphaValue = 0
            }, completionHandler: {
                window.orderOut(nil)
            })
        }
        hudWindow = window
    }
}

// MARK: - 入口

let arguments = CommandLine.arguments

if arguments.contains("--cleanup") {
    let removed = purgeExpiredScreenshots()
    print("removed \(removed) expired screenshot(s) in \(storeDirectory().path)")
    exit(0)
}

if arguments.contains("--probe-capture") {
    let url = URL(fileURLWithPath: "/tmp/snaparea_capture_probe.png")
    try? FileManager.default.removeItem(at: url)
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    task.arguments = ["-x", "-t", "png", url.path]
    let errPipe = Pipe()
    task.standardError = errPipe
    do {
        try task.run()
        task.waitUntilExit()
    } catch {
        print("run failed:", error)
        exit(1)
    }
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    var size = 0
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
       let bytes = attrs[.size] as? Int {
        size = bytes
    }
    print("exit:", task.terminationStatus, "bytes:", size)
    print("stderr:", String(data: errData, encoding: .utf8) ?? "")
    exit(0)
}

if arguments.contains("--probe") {
    print("screen capture permission:", CGPreflightScreenCaptureAccess())
    exit(0)
}

if arguments.contains("--self-test") {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 200,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.systemTeal.setFill()
    NSRect(x: 0, y: 0, width: 320, height: 200).fill()
    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    copyPNGToPasteboard(pngData: png, image: NSImage(data: png)!)
    let types = NSPasteboard.general.types?.map { $0.rawValue } ?? []
    print("pasteboard types:", types.joined(separator: ","))
    print("png bytes on pasteboard:", NSPasteboard.general.data(forType: .png)?.count ?? 0)
    print("store dir:", storeDirectory().path)
    print("purged:", purgeExpiredScreenshots())
    print("screen capture permission:", CGPreflightScreenCaptureAccess())
    print("hotkey:", HotKey.current.text)
    exit(0)
}

let application = NSApplication.shared
let delegate = SnapAreaDelegate()
gDelegate = delegate
application.delegate = delegate
application.run()
