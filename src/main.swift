//
//  SnapArea — 极简区域截图
//  菜单栏常驻 · 全局快捷键 · 截图自动进剪贴板 · 桌面暂存 7 天自动清理
//

import Cocoa
import Carbon.HIToolbox
import CoreImage
import Darwin
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - 常量

private let kHotKeySignature: OSType = 0x534E4150          // 'SNAP'
private let kHotKeyID: UInt32 = 1
private let kRetentionDays = 7
private let kFilePrefix = "Snap_"
private let kLaunchAgentLabel = "local.snaparea"
private let kSecondLaunchNotification = Notification.Name("local.cuul.snaparea.second-launch")
private let kCaptureTimeout: TimeInterval = 120

private var gDelegate: SnapAreaDelegate?
private var gInstanceLockFD: Int32 = -1
/// 强持有当前剪贴板 data provider，避免被下一次写入替换前提前释放
private var gPasteboardProviders: [String: PNGPasteboardProvider] = [:]

// MARK: - 中英双语

/// 轻量本地化：跟随系统首选语言，在中文 / 英文之间自动切换
func L(_ zh: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
}

// MARK: - 轻量配置（UserDefaults，无独立设置窗口）

enum SaveFormat: String {
    case png
    case jpeg
    case heic

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        }
    }

    var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        }
    }
}

enum Prefs {
    private static var defaults: UserDefaults { UserDefaults.standard }

    /// 保存目录：SNAP_AREA_DIR > UserDefaults 自定义路径 > ~/Desktop/截图
    static var directory: URL {
        if let env = ProcessInfo.processInfo.environment["SNAP_AREA_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let custom = customDirectory {
            return custom
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/截图", isDirectory: true)
    }

    /// 用户自定义目录；nil 表示使用默认目录
    static var customDirectory: URL? {
        get {
            guard let value = defaults.string(forKey: "saveDirectory"), !value.isEmpty else { return nil }
            return URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
        }
        set {
            if let newValue = newValue {
                defaults.set(newValue.path, forKey: "saveDirectory")
            } else {
                defaults.removeObject(forKey: "saveDirectory")
            }
        }
    }

    static var directoryOverriddenByEnvironment: Bool {
        guard let env = ProcessInfo.processInfo.environment["SNAP_AREA_DIR"] else { return false }
        return !env.isEmpty
    }

    static var hasCustomDirectory: Bool {
        guard let value = defaults.string(forKey: "saveDirectory") else { return false }
        return !value.isEmpty
    }

    /// 保留天数：1 / 3 / 7 / 30 / 0（0 = 永不自动清理）
    static var retentionDays: Int {
        get { defaults.object(forKey: "retentionDays") as? Int ?? kRetentionDays }
        set { defaults.set(newValue, forKey: "retentionDays") }
    }

    static var saveFormat: SaveFormat {
        get { SaveFormat(rawValue: defaults.string(forKey: "saveFormat") ?? "") ?? .png }
        set { defaults.set(newValue.rawValue, forKey: "saveFormat") }
    }

    static var muteSound: Bool {
        get { defaults.bool(forKey: "muteSound") }
        set { defaults.set(newValue, forKey: "muteSound") }
    }

    static var clipboardOnly: Bool {
        get { defaults.bool(forKey: "clipboardOnly") }
        set { defaults.set(newValue, forKey: "clipboardOnly") }
    }

    static var downscale1x: Bool {
        get { defaults.bool(forKey: "downscale1x") }
        set { defaults.set(newValue, forKey: "downscale1x") }
    }

    static var copyFileURL: Bool {
        get { defaults.bool(forKey: "copyFileURL") }
        set { defaults.set(newValue, forKey: "copyFileURL") }
    }

    static var hotKeyPaused: Bool {
        get { defaults.bool(forKey: "hotKeyPaused") }
        set { defaults.set(newValue, forKey: "hotKeyPaused") }
    }

    /// 截图进行中是否显示屏幕边框 + 顶部模式胶囊（默认开启）
    static var showCaptureIndicator: Bool {
        get {
            if let value = defaults.object(forKey: "showCaptureIndicator") as? Bool { return value }
            return true
        }
        set { defaults.set(newValue, forKey: "showCaptureIndicator") }
    }
}

// MARK: - 快捷键模型（三个独立槽位，可持久化、可在菜单里改）

/// 三个全局快捷键槽位；rawValue 直接用作 Carbon 热键 id
enum HotKeySlot: Int, CaseIterable {
    case capture = 1
    case ocr = 2
    case pin = 3

    /// 截图槽位沿用旧版 UserDefaults 键名，升级不丢老用户配置
    var defaultsPrefix: String {
        switch self {
        case .capture: return "hotKey"
        case .ocr: return "ocrHotKey"
        case .pin: return "pinHotKey"
        }
    }

    /// 默认只绑定 ⌥⌘A 一个全局快捷键；OCR / 钉屏默认为 nil（不占用系统快捷键），
    /// 用户可在「偏好设置 ▸ 快捷键」里按需绑定。
    var defaultHotKey: HotKey? {
        switch self {
        case .capture:
            return HotKey(keyCode: UInt16(kVK_ANSI_A),
                          modifiers: UInt32(optionKey | cmdKey), text: "⌥⌘A")
        case .ocr, .pin:
            return nil
        }
    }

    /// 设置窗口 / 冲突提示里用的功能名
    var menuName: String {
        switch self {
        case .capture: return L("截取区域", "Capture Region")
        case .ocr: return L("识别文字 OCR", "Recognize Text (OCR)")
        case .pin: return L("贴图钉屏", "Pin to Screen")
        }
    }
}

struct HotKey {
    var keyCode: UInt16
    var modifiers: UInt32
    var text: String

    static let `default` = HotKey(keyCode: UInt16(kVK_ANSI_A),
                                  modifiers: UInt32(optionKey | cmdKey), text: "⌥⌘A")

    /// 读取某槽位的当前配置；未保存过时返回该槽位默认值（OCR / 钉屏为 nil = 未绑定）。
    /// 旧版本可能存下黑名单组合，读取时校验一次。
    static func current(for slot: HotKeySlot) -> HotKey? {
        let defaults = UserDefaults.standard
        let prefix = slot.defaultsPrefix
        guard let code = defaults.object(forKey: prefix + "Code") as? Int,
              let mods = defaults.object(forKey: prefix + "Mods") as? Int,
              let text = defaults.string(forKey: prefix + "Text") else {
            return slot.defaultHotKey
        }
        let saved = HotKey(keyCode: UInt16(code), modifiers: UInt32(mods), text: text)
        return validateHotKey(keyCode: saved.keyCode, modifiers: saved.modifiers) == nil
            ? saved : slot.defaultHotKey
    }

    /// 兼容旧调用：截图槽位
    static var current: HotKey { current(for: .capture) ?? HotKey.default }

    /// 只包含已绑定的槽位（OCR / 钉屏未设置时不在字典里）
    static var allCurrent: [HotKeySlot: HotKey] {
        var result: [HotKeySlot: HotKey] = [:]
        for slot in HotKeySlot.allCases {
            if let key = current(for: slot) { result[slot] = key }
        }
        return result
    }

    func save(for slot: HotKeySlot) {
        let defaults = UserDefaults.standard
        let prefix = slot.defaultsPrefix
        defaults.set(Int(keyCode), forKey: prefix + "Code")
        defaults.set(Int(modifiers), forKey: prefix + "Mods")
        defaults.set(text, forKey: prefix + "Text")
    }

    /// 清除可选槽位（仅 OCR / 钉屏）；截图槽位始终保留 ⌥⌘A
    static func clear(for slot: HotKeySlot) {
        guard slot != .capture else { return }
        let defaults = UserDefaults.standard
        let prefix = slot.defaultsPrefix
        defaults.removeObject(forKey: prefix + "Code")
        defaults.removeObject(forKey: prefix + "Mods")
        defaults.removeObject(forKey: prefix + "Text")
    }
}

/// 新快捷键是否与其它槽位重复；重复时返回被占用的槽位
func hotKeyConflict(keyCode: UInt16, modifiers: UInt32,
                    excluding slot: HotKeySlot,
                    among hotKeys: [HotKeySlot: HotKey]) -> HotKeySlot? {
    let mask = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey) | UInt32(shiftKey)
    for other in HotKeySlot.allCases where other != slot {
        guard let key = hotKeys[other] else { continue }
        if key.keyCode == keyCode && (key.modifiers & mask) == (modifiers & mask) {
            return other
        }
    }
    return nil
}

func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
    var modifiers: UInt32 = 0
    if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
    if flags.contains(.option) { modifiers |= UInt32(optionKey) }
    if flags.contains(.control) { modifiers |= UInt32(controlKey) }
    if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
    return modifiers
}

// MARK: - 快捷键键名与合法性

/// 纯修饰键（左右 Command / Shift / Option / Control、CapsLock、Fn）
private let kModifierOnlyKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

private let kLetterKeyCodes: Set<UInt16> = [
    UInt16(kVK_ANSI_A), UInt16(kVK_ANSI_B), UInt16(kVK_ANSI_C), UInt16(kVK_ANSI_D),
    UInt16(kVK_ANSI_E), UInt16(kVK_ANSI_F), UInt16(kVK_ANSI_G), UInt16(kVK_ANSI_H),
    UInt16(kVK_ANSI_I), UInt16(kVK_ANSI_J), UInt16(kVK_ANSI_K), UInt16(kVK_ANSI_L),
    UInt16(kVK_ANSI_M), UInt16(kVK_ANSI_N), UInt16(kVK_ANSI_O), UInt16(kVK_ANSI_P),
    UInt16(kVK_ANSI_Q), UInt16(kVK_ANSI_R), UInt16(kVK_ANSI_S), UInt16(kVK_ANSI_T),
    UInt16(kVK_ANSI_U), UInt16(kVK_ANSI_V), UInt16(kVK_ANSI_W), UInt16(kVK_ANSI_X),
    UInt16(kVK_ANSI_Y), UInt16(kVK_ANSI_Z),
]

/// 稳定的 keyCode -> 显示名映射：不受中文输入法、Shift 或键盘布局影响
private let kKeyNames: [UInt16: String] = [
    UInt16(kVK_ANSI_A): "A", UInt16(kVK_ANSI_B): "B", UInt16(kVK_ANSI_C): "C",
    UInt16(kVK_ANSI_D): "D", UInt16(kVK_ANSI_E): "E", UInt16(kVK_ANSI_F): "F",
    UInt16(kVK_ANSI_G): "G", UInt16(kVK_ANSI_H): "H", UInt16(kVK_ANSI_I): "I",
    UInt16(kVK_ANSI_J): "J", UInt16(kVK_ANSI_K): "K", UInt16(kVK_ANSI_L): "L",
    UInt16(kVK_ANSI_M): "M", UInt16(kVK_ANSI_N): "N", UInt16(kVK_ANSI_O): "O",
    UInt16(kVK_ANSI_P): "P", UInt16(kVK_ANSI_Q): "Q", UInt16(kVK_ANSI_R): "R",
    UInt16(kVK_ANSI_S): "S", UInt16(kVK_ANSI_T): "T", UInt16(kVK_ANSI_U): "U",
    UInt16(kVK_ANSI_V): "V", UInt16(kVK_ANSI_W): "W", UInt16(kVK_ANSI_X): "X",
    UInt16(kVK_ANSI_Y): "Y", UInt16(kVK_ANSI_Z): "Z",
    UInt16(kVK_ANSI_0): "0", UInt16(kVK_ANSI_1): "1", UInt16(kVK_ANSI_2): "2",
    UInt16(kVK_ANSI_3): "3", UInt16(kVK_ANSI_4): "4", UInt16(kVK_ANSI_5): "5",
    UInt16(kVK_ANSI_6): "6", UInt16(kVK_ANSI_7): "7", UInt16(kVK_ANSI_8): "8",
    UInt16(kVK_ANSI_9): "9",
    UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3",
    UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6",
    UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9",
    UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
    UInt16(kVK_Space): L("空格", "Space"), UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥",
    UInt16(kVK_Delete): "⌫", UInt16(kVK_ForwardDelete): "⌦", UInt16(kVK_Escape): "⎋",
    UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
    UInt16(kVK_DownArrow): "↓", UInt16(kVK_UpArrow): "↑",
    UInt16(kVK_Home): "Home", UInt16(kVK_End): "End",
    UInt16(kVK_PageUp): "PageUp", UInt16(kVK_PageDown): "PageDown",
    UInt16(kVK_ANSI_Minus): "-", UInt16(kVK_ANSI_Equal): "=",
    UInt16(kVK_ANSI_LeftBracket): "[", UInt16(kVK_ANSI_RightBracket): "]",
    UInt16(kVK_ANSI_Backslash): "\\", UInt16(kVK_ANSI_Semicolon): ";",
    UInt16(kVK_ANSI_Quote): "'", UInt16(kVK_ANSI_Comma): ",",
    UInt16(kVK_ANSI_Period): ".", UInt16(kVK_ANSI_Slash): "/",
    UInt16(kVK_ANSI_Grave): "`",
]

private struct BlockedHotKey {
    let keyCode: UInt16
    let modifiers: UInt32
    let name: String
}

/// 系统关键快捷键：注册了会抢走系统行为，直接拒绝
private let kBlockedHotKeys: [BlockedHotKey] = [
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_A), modifiers: UInt32(cmdKey), name: "⌘A"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_Q), modifiers: UInt32(cmdKey), name: "⌘Q"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_W), modifiers: UInt32(cmdKey), name: "⌘W"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_C), modifiers: UInt32(cmdKey), name: "⌘C"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_V), modifiers: UInt32(cmdKey), name: "⌘V"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_X), modifiers: UInt32(cmdKey), name: "⌘X"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_Z), modifiers: UInt32(cmdKey), name: "⌘Z"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_S), modifiers: UInt32(cmdKey), name: "⌘S"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_H), modifiers: UInt32(cmdKey), name: "⌘H"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_M), modifiers: UInt32(cmdKey), name: "⌘M"),
    BlockedHotKey(keyCode: UInt16(kVK_Tab), modifiers: UInt32(cmdKey), name: "⌘Tab"),
    BlockedHotKey(keyCode: UInt16(kVK_Space), modifiers: UInt32(cmdKey), name: "⌘Space"),
    BlockedHotKey(keyCode: UInt16(kVK_ANSI_Q), modifiers: UInt32(cmdKey) | UInt32(shiftKey), name: "⇧⌘Q"),
    BlockedHotKey(keyCode: UInt16(kVK_Escape), modifiers: UInt32(cmdKey) | UInt32(optionKey), name: "⌥⌘Esc"),
]

func hotKeyDisplayText(keyCode: UInt16, modifiers: UInt32, fallbackKey: String = "") -> String {
    var text = ""
    if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
    if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
    if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
    if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
    text += kKeyNames[keyCode] ?? fallbackKey
    return text
}

/// 返回 nil 表示组合合法；否则返回给用户看的原因
func validateHotKey(keyCode: UInt16, modifiers: UInt32) -> String? {
    let mask = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey) | UInt32(shiftKey)
    let masked = modifiers & mask

    if kModifierOnlyKeyCodes.contains(keyCode) {
        return L("不能用单独的修饰键", "Modifier-only keys are not allowed")
    }
    if masked == 0 {
        return L("必须搭配 ⌘ / ⌥ / ⌃ 之一", "Add ⌘, ⌥ or ⌃")
    }
    if masked == UInt32(shiftKey) {
        return L("只有 ⇧ 会吞掉大写字母，请加 ⌥ 或 ⌃", "⇧ alone swallows uppercase letters — add ⌥ or ⌃")
    }
    if let blocked = kBlockedHotKeys.first(where: { $0.keyCode == keyCode && $0.modifiers == masked }) {
        return L("\(blocked.name) 是系统关键快捷键，请换一个", "\(blocked.name) is a system shortcut — choose another")
    }

    let hasOptionOrControl = masked & (UInt32(optionKey) | UInt32(controlKey)) != 0
    let hasCommand = masked & UInt32(cmdKey) != 0
    let isLetter = kLetterKeyCodes.contains(keyCode)
    if !hasOptionOrControl && !(hasCommand && !isLetter) {
        return L("⌘ + 字母会与系统快捷键冲突，请加 ⌥ 或 ⌃", "⌘ + letter conflicts with system shortcuts — add ⌥ or ⌃")
    }
    return nil
}

// MARK: - XML 转义（写 LaunchAgent plist 用）

func xmlEscape(_ text: String) -> String {
    var escaped = text.replacingOccurrences(of: "&", with: "&amp;")
    escaped = escaped.replacingOccurrences(of: "<", with: "&lt;")
    escaped = escaped.replacingOccurrences(of: ">", with: "&gt;")
    escaped = escaped.replacingOccurrences(of: "\"", with: "&quot;")
    escaped = escaped.replacingOccurrences(of: "'", with: "&apos;")
    return escaped
}

// MARK: - 单实例锁

func instanceLockURL() -> URL {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("local.cuul.snaparea.lock")
}

/// 获取进程级 flock；调用方必须把 fd 保持打开直到进程结束
func acquireInstanceLock(retries: Int = 10) -> Int32? {
    let url = instanceLockURL()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    let fd = open(url.path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { return nil }

    let attempts = max(1, retries)
    for attempt in 0..<attempts {
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            return fd
        }
        if attempt < attempts - 1 {
            usleep(100_000)  // 让重启时的新进程等旧进程完全退出
        }
    }
    close(fd)
    return nil
}

func releaseInstanceLock() {
    guard gInstanceLockFD >= 0 else { return }
    flock(gInstanceLockFD, LOCK_UN)
    close(gInstanceLockFD)
    gInstanceLockFD = -1
}

// MARK: - 轻量工具

/// 截图暂存目录：SNAP_AREA_DIR > 自定义路径 > ~/Desktop/截图
func storeDirectory() -> URL {
    Prefs.directory
}

private let kManagedExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]

/// 是否由 SnapArea 管理的截图：Snap_ 前缀 + png/jpg/jpeg/heic + 普通文件
func isManagedScreenshot(_ url: URL) -> Bool {
    guard url.lastPathComponent.hasPrefix(kFilePrefix),
          kManagedExtensions.contains(url.pathExtension.lowercased()) else { return false }
    let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
    return values?.isRegularFile == true
}

/// 删除暂存目录中超过 N 天的截图（只碰 Snap_*.png|jpg|jpeg|heic，绝不动用户其它文件）。
/// days <= 0 表示永不自动清理，直接返回 0。
@discardableResult
func purgeExpiredScreenshots(days: Int? = nil, directory: URL? = nil) -> Int {
    let retention = days ?? Prefs.retentionDays
    guard retention > 0 else { return 0 }

    let fm = FileManager.default
    let dir = directory ?? storeDirectory()
    guard let urls = try? fm.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else { return 0 }

    let cutoff = Date().addingTimeInterval(-Double(retention) * 86_400)
    var removed = 0
    for url in urls {
        guard isManagedScreenshot(url) else { continue }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        if (values?.contentModificationDate ?? Date()) < cutoff {
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
    }
    return removed
}

// MARK: - 图片编码 / 降采样（系统原生 ImageIO）

/// 用 ImageIO 把 CGImage 编码为指定格式；失败返回 nil（调用方安全回退 PNG）
func encodeCGImage(_ image: CGImage, as format: SaveFormat) -> Data? {
    let utType: UTType
    switch format {
    case .png: utType = .png
    case .jpeg: utType = .jpeg
    case .heic: utType = .heic
    }
    guard let mutable = CFDataCreateMutable(nil, 0),
          let destination = CGImageDestinationCreateWithData(
              mutable, utType.identifier as CFString, 1, nil
          ) else { return nil }

    var properties: [CFString: Any] = [:]
    if format != .png {
        properties[kCGImageDestinationLossyCompressionQuality] = 0.9
    }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    let output = mutable as Data
    return output.isEmpty ? nil : output
}

/// 把无损 PNG 数据转成落盘格式（PNG 直接原样返回，避免重编码损失）
func encodePNGData(_ pngData: Data, as format: SaveFormat) -> Data? {
    if format == .png { return pngData }
    guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return encodeCGImage(image, as: format)
}

/// 读取任意受管截图并转成无损 PNG（最近截图重新复制、剪贴板用）
func pngDataFromFile(_ url: URL) -> Data? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    if url.pathExtension.lowercased() == "png" { return data }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return encodeCGImage(image, as: .png)
}

/// 推测截图的像素缩放倍率：优先读 PNG 的 DPI，其次用屏幕 backingScaleFactor
func imageScaleEstimate(for pngData: Data) -> CGFloat {
    if let source = CGImageSourceCreateWithData(pngData as CFData, nil),
       let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let dpiNumber = properties[kCGImagePropertyDPIWidth] as? NSNumber {
        let dpi = dpiNumber.doubleValue
        // DPI 元数据明确存在时以它为准：<= 72.5 说明图片本身就是 1x（如外接 1x 屏截图），
        // 不能再用屏幕 backingScaleFactor 兜底，否则 Retina 机上会被误判成 2x 二次缩小。
        return dpi > 72.5 ? CGFloat(dpi / 72.0) : 1
    }
    // 只有 DPI 元数据缺失时才回退到屏幕 backingScaleFactor
    let backing = NSScreen.screens.map { $0.backingScaleFactor }.max() ?? 1
    return backing > 1 ? backing : 1
}

/// 按 1x 逻辑尺寸重采样；返回无损 PNG 数据，scale <= 1 或无关键信息时原样返回
func downscalePNGTo1x(_ pngData: Data, scale explicitScale: CGFloat? = nil) -> Data {
    let scale = explicitScale ?? imageScaleEstimate(for: pngData)
    guard scale > 1.01 else { return pngData }
    guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return pngData }

    let width = max(1, Int((CGFloat(image.width) / scale).rounded()))
    let height = max(1, Int((CGFloat(image.height) / scale).rounded()))
    guard width != image.width || height != image.height else { return pngData }

    // 优先沿用原图色彩空间（Display P3 等），避免降采样后偏色；不可用时回退 sRGB
    let colorSpace: CGColorSpace
    if let sourceSpace = image.colorSpace, sourceSpace.model == .rgb, sourceSpace.supportsOutput {
        colorSpace = sourceSpace
    } else {
        colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return pngData }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let scaled = context.makeImage(),
          let encoded = encodeCGImage(scaled, as: .png) else { return pngData }
    return encoded
}

// MARK: - 本地 OCR / 二维码（Apple Vision，纯离线）

enum RecognitionResult: Equatable {
    case text(String)
    case barcode(String)
    case empty
}

/// 把 Vision 文字观察按视觉行排序：先从上到下，同一行内从左到右
func joinedVisionText(_ observations: [VNRecognizedTextObservation]) -> String {
    guard !observations.isEmpty else { return "" }
    let sorted = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
    var lines: [[VNRecognizedTextObservation]] = []
    let tolerance: CGFloat = 0.025
    for observation in sorted {
        if let last = lines.last, !last.isEmpty,
           abs(last[0].boundingBox.midY - observation.boundingBox.midY) <= tolerance {
            lines[lines.count - 1].append(observation)
        } else {
            lines.append([observation])
        }
    }
    return lines.map { line in
        line.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }.joined(separator: "\n")
}

/// 纯函数：同时跑文字与条码识别，返回最适合写剪贴板的结果（可独立自测）
func recognizeTextOrBarcode(from cgImage: CGImage) -> RecognitionResult {
    let barcodeRequest = VNDetectBarcodesRequest()
    let textRequest = VNRecognizeTextRequest()
    textRequest.recognitionLevel = .accurate
    textRequest.usesLanguageCorrection = true
    textRequest.automaticallyDetectsLanguage = true
    textRequest.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    do {
        try handler.perform([barcodeRequest, textRequest])
    } catch {
        return .empty
    }

    let text = joinedVisionText(textRequest.results ?? [])
    let payload = (barcodeRequest.results ?? [])
        .compactMap { $0.payloadStringValue }
        .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    let nonEmptyLines = text.split(separator: "\n", omittingEmptySubsequences: true)
    let onlyNoiseText = nonEmptyLines.isEmpty
        || (nonEmptyLines.count <= 1 && text.replacingOccurrences(of: "\n", with: "").count < 8)
    if let payload = payload, onlyNoiseText { return .barcode(payload) }
    if !text.isEmpty { return .text(text) }
    if let payload = payload { return .barcode(payload) }
    return .empty
}

/// Data → CGImage（PNG / JPEG / HEIC 均可）
func decodeCGImage(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

// MARK: - 贴图钉屏：初始尺寸与定位（纯函数，可独立自测）

/// 先按真实缩放倍率算出 1x 逻辑尺寸，超过可见区 80% 等比缩小，再以鼠标为中心并保证完整落在可见区内
func pinnedWindowFrame(imagePixelSize: NSSize,
                       scale: CGFloat,
                       visibleFrame: NSRect,
                       mouseLocation: NSPoint) -> NSRect {
    let effectiveScale = max(1, scale)
    var width = max(1, imagePixelSize.width / effectiveScale)
    var height = max(1, imagePixelSize.height / effectiveScale)

    let maxWidth = max(1, visibleFrame.width * 0.8)
    let maxHeight = max(1, visibleFrame.height * 0.8)
    let cap = min(1, maxWidth / width, maxHeight / height)
    width *= cap
    height *= cap

    let originX = min(max(mouseLocation.x - width / 2, visibleFrame.minX),
                      max(visibleFrame.minX, visibleFrame.maxX - width))
    let originY = min(max(mouseLocation.y - height / 2, visibleFrame.minY),
                      max(visibleFrame.minY, visibleFrame.maxY - height))
    return NSRect(x: originX, y: originY, width: width, height: height)
}

// MARK: - 剪贴板（立即写 PNG，懒生成 TIFF）

/// 只负责「被请求时」生成 TIFF；PNG 已在 copyPNGToPasteboard 中立即写入
final class PNGPasteboardProvider: NSObject, NSPasteboardItemDataProvider {
    private let pngData: Data

    init(pngData: Data) {
        self.pngData = pngData
    }

    func pasteboard(_ pasteboard: NSPasteboard?,
                    item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff else { return }
        if let image = NSImage(data: pngData), let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
    }
}

/// 把 PNG 写进剪贴板：
/// - PNG 立即写入，退出 SnapArea 后图片仍在
/// - TIFF 交给 provider 惰性生成（兼容旧软件）
/// - fileURL 非空时附带文件链接，Finder 可直接 ⌘V 粘贴文件
func copyPNGToPasteboard(pngData: Data, fileURL: URL? = nil, to pasteboard: NSPasteboard = .general) {
    pasteboard.clearContents()

    let provider = PNGPasteboardProvider(pngData: pngData)
    let item = NSPasteboardItem()
    item.setData(pngData, forType: .png)
    item.setDataProvider(provider, forTypes: [.tiff])
    if let fileURL = fileURL {
        item.setString(fileURL.absoluteString, forType: .fileURL)
    }
    pasteboard.writeObjects([item])

    // 由全局强持有，确保 provider 活到下一次写入替换它为止
    gPasteboardProviders[pasteboard.name.rawValue] = provider
}

/// 从系统剪贴板取图片并转成无损 PNG；没有图片时返回 nil
func clipboardImageData() -> Data? {
    let pasteboard = NSPasteboard.general
    if let png = pasteboard.data(forType: .png) { return png }
    if let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) {
        return rep.representation(using: .png, properties: [:])
    }
    if let image = pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage,
       let tiff = image.tiffRepresentation,
       let rep = NSBitmapImageRep(data: tiff) {
        return rep.representation(using: .png, properties: [:])
    }
    return nil
}

// MARK: - 贴图钉屏浮窗

/// 画布：双击关闭、右键菜单、滚轮缩放、按住任意区域拖动
final class PinnedCanvasView: NSImageView {
    weak var panel: PinnedImagePanel?

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        // 双击关闭；单击先让浮窗成为 key window，再交给 NSImageView 处理背景拖动，
        // 这样点一下贴图后 Esc / ⌘W / ⌘C / ⌘0 能立即生效
        if event.clickCount == 2 {
            panel?.requestClose()
            return
        }
        panel?.makeKey()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        panel?.showContextMenu(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        panel?.handleScroll(event)
    }
}

/// 无边框置顶贴图浮窗：拖拽、滚轮缩放（⌥+滚轮调透明度）、Esc/⌘W 关闭、右键菜单
final class PinnedImagePanel: NSPanel {
    let pngData: Data
    let cgImage: CGImage

    private let canvas: PinnedCanvasView
    private let baseSize: NSSize
    private var zoom: CGFloat = 1
    private var imageAlpha: CGFloat = 1

    var onRequestClose: (() -> Void)?
    var onCopy: (() -> Void)?
    var onOCR: (() -> Void)?
    var onCloseAll: (() -> Void)?

    init(contentRect: NSRect, image: NSImage, pngData: Data, cgImage: CGImage) {
        self.pngData = pngData
        self.cgImage = cgImage
        self.baseSize = contentRect.size

        let canvas = PinnedCanvasView(frame: NSRect(origin: .zero, size: contentRect.size))
        canvas.autoresizingMask = [.width, .height]
        canvas.image = image
        canvas.imageScaling = .scaleProportionallyUpOrDown
        canvas.wantsLayer = true
        canvas.layer?.borderWidth = 1
        canvas.layer?.borderColor = NSColor(calibratedWhite: 0.35, alpha: 0.75).cgColor
        canvas.layer?.masksToBounds = true
        self.canvas = canvas

        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)

        canvas.panel = self
        contentView = canvas
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // MARK: 交互

    func requestClose() {
        onRequestClose?()
    }

    func resetZoom() {
        zoom = 1
        applyZoom()
    }

    func handleScroll(_ event: NSEvent) {
        let raw = event.hasPreciseScrollingDeltas
            ? event.scrollingDeltaY * 0.01
            : event.scrollingDeltaY * 0.05
        if event.modifierFlags.contains(.option) {
            imageAlpha = min(1, max(0.2, imageAlpha + raw))
            alphaValue = imageAlpha
        } else {
            let factor = exp(min(0.25, max(-0.25, raw)))
            zoom = min(4, max(0.2, zoom * factor))
            applyZoom()
        }
    }

    /// 以窗口中心锚定缩放，并把结果限制在当前屏幕可见区内
    private func applyZoom() {
        let size = NSSize(width: baseSize.width * zoom, height: baseSize.height * zoom)
        let center = NSPoint(x: frame.midX, y: frame.midY)
        var rect = NSRect(x: center.x - size.width / 2,
                          y: center.y - size.height / 2,
                          width: size.width, height: size.height)
        if let visible = (screen ?? NSScreen.main)?.visibleFrame {
            rect.origin.x = min(max(rect.minX, visible.minX), max(visible.minX, visible.maxX - rect.width))
            rect.origin.y = min(max(rect.minY, visible.minY), max(visible.minY, visible.maxY - rect.height))
        }
        setFrame(rect, display: true)
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == Int(kVK_Escape) {
            requestClose()
            return
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": requestClose(); return
            case "c": onCopy?(); return
            case "0": resetZoom(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "w": requestClose(); return true
        case "c": onCopy?(); return true
        case "0": resetZoom(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: 右键菜单

    func showContextMenu(with event: NSEvent) {
        let menu = NSMenu()

        let copy = actionItem(L("复制图片 (⌘C)", "Copy Image (⌘C)"), #selector(copyAction))
        menu.addItem(copy)

        let ocr = actionItem(L("识别文字 (OCR)", "Recognize Text (OCR)"), #selector(ocrAction))
        menu.addItem(ocr)

        let reset = actionItem(L("缩放还原 (100%)", "Reset Zoom (100%)"), #selector(resetZoomAction))
        menu.addItem(reset)

        let alphaMenu = NSMenu()
        let alphaOptions: [(CGFloat, String)] = [(1.0, "100%"), (0.75, "75%"), (0.5, "50%"), (0.3, "30%")]
        for (value, title) in alphaOptions {
            let item = actionItem(title, #selector(setAlphaAction(_:)))
            item.representedObject = NSNumber(value: Double(value))
            item.state = abs(imageAlpha - value) < 0.01 ? .on : .off
            alphaMenu.addItem(item)
        }
        let alphaItem = NSMenuItem(title: L("透明度", "Opacity"), action: nil, keyEquivalent: "")
        alphaItem.submenu = alphaMenu
        menu.addItem(alphaItem)

        menu.addItem(.separator())
        menu.addItem(actionItem(L("关闭此贴图 (Esc)", "Close This Pin (Esc)"), #selector(closeAction)))
        menu.addItem(actionItem(L("关闭所有贴图", "Close All Pins"), #selector(closeAllAction)))

        NSMenu.popUpContextMenu(menu, with: event, for: canvas)
    }

    private func actionItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func copyAction() { onCopy?() }
    @objc private func ocrAction() { onOCR?() }
    @objc private func resetZoomAction() { resetZoom() }
    @objc private func closeAction() { requestClose() }
    @objc private func closeAllAction() { onCloseAll?() }

    @objc private func setAlphaAction(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? NSNumber else { return }
        imageAlpha = CGFloat(truncating: value)
        alphaValue = imageAlpha
    }
}

// MARK: - 截完图后的可交互胶囊

/// 容器只负责 hover 检测：移入暂停淡出，移出重新计时
final class ActionHUDContainerView: NSView {
    var onMouseEnter: (() -> Void)?
    var onMouseExit: (() -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onMouseEnter?() }
    override func mouseExited(with event: NSEvent) { onMouseExit?() }
}

/// 胶囊里的小圆角按钮，带极轻的 hover 背景反馈
final class ActionHUDButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private let idleColor = NSColor.white.withAlphaComponent(0.12)
    private let hoverColor = NSColor.white.withAlphaComponent(0.28)

    init(title: String, font: NSFont, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: NSColor.white,
            .font: font,
        ])
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        self.target = target
        self.action = action
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = idleColor.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // 非激活面板里的第一次点击也要直接落在按钮上，不抢前台 App 焦点
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = hoverColor.cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = idleColor.cgColor }
}

/// 不抢前台焦点的交互胶囊：普通截图完成后出现，2.8s 自动淡出，鼠标悬停时暂停
final class ActionHUDPanel: NSPanel {
    var onOCR: (() -> Void)?
    var onPin: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var hideWorkItem: DispatchWorkItem?
    private var isDismissed = false

    init(contentRect: NSRect, message: String, metrics: ActionHUDLayoutMetrics,
         buttonTitles: [String]) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)

        isOpaque = false
        backgroundColor = .clear
        level = .statusBar
        sharingType = .none
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        hasShadow = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let container = ActionHUDContainerView(frame: NSRect(origin: .zero,
                                                             size: contentRect.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.90).cgColor
        container.layer?.cornerRadius = metrics.height / 2
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .left
        label.usesSingleLineMode = true
        label.lineBreakMode = .byClipping
        label.frame = metrics.messageFrame
        container.addSubview(label)

        let divider = NSView(frame: metrics.dividerFrame)
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.24).cgColor
        container.addSubview(divider)

        let buttonFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        for (index, title) in buttonTitles.enumerated() where index < metrics.buttonFrames.count {
            let action = index == 0 ? #selector(ocrTapped) : #selector(pinTapped)
            let button = ActionHUDButton(title: title, font: buttonFont,
                                         target: self, action: action)
            button.frame = metrics.buttonFrames[index]
            container.addSubview(button)
        }

        container.onMouseEnter = { [weak self] in self?.pauseAutoFade() }
        container.onMouseExit = { [weak self] in self?.resumeAutoFade() }
        contentView = container
        alphaValue = 0
    }

    func beginAutoFade() { scheduleHide(after: 2.8) }

    private func pauseAutoFade() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    private func resumeAutoFade() { scheduleHide(after: 1.2) }

    private func scheduleHide(after delay: TimeInterval) {
        guard !isDismissed else { return }
        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func fadeOut() {
        guard !isDismissed else { return }
        isDismissed = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.30
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self = self else { return }
            self.orderOut(nil)
            self.onDismiss?()
        })
    }

    func dismissNow() {
        guard !isDismissed else { return }
        isDismissed = true
        hideWorkItem?.cancel()
        hideWorkItem = nil
        orderOut(nil)
        onDismiss?()
    }

    @objc private func ocrTapped() {
        dismissNow()
        onOCR?()
    }

    @objc private func pinTapped() {
        dismissNow()
        onPin?()
    }
}

// MARK: - 登录自启（LaunchAgent）

enum LaunchAgent {
    static let label = kLaunchAgentLabel

    /// launchctl 查询较重，短缓存避免每次打开菜单都卡顿
    private static var loadedCache: (value: Bool, at: Date)?

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// 真实状态：plist 存在且 launchd 里确实加载了该 label
    static var isEnabled: Bool {
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return false }
        return isLoaded()
    }

    static var executablePath: String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
    }

    private static func isLoaded() -> Bool {
        if let cached = loadedCache, Date().timeIntervalSince(cached.at) < 10 {
            return cached.value
        }
        let loaded = launchctl(["print", "gui/\(getuid())/\(label)"]) == 0
        loadedCache = (loaded, Date())
        return loaded
    }

    private static func invalidateCache() {
        loadedCache = nil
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

    /// 生成 plist 文本；executablePath 可注入，便于自检特殊路径转义
    static func plistText(executablePath overridePath: String? = nil) -> String {
        let safePath = xmlEscape(overridePath ?? executablePath)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(safePath)</string>
                <string>--launch-agent</string>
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
    }

    @discardableResult
    private static func writePlist() -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: plistURL.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        do {
            try plistText().write(to: plistURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// 返回 bootstrap 是否成功（已加载的情况下重写 plist 即视为成功）
    static func install() -> Bool {
        guard writePlist() else { return false }
        invalidateCache()
        if launchctl(["print", "gui/\(getuid())/\(label)"]) == 0 {
            return true  // 已在运行，只更新 plist，下次登录用新路径
        }
        let status = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
        invalidateCache()
        return status == 0
    }

    static func uninstall() {
        // 先删 plist 保证下次登录不再启动；不再 bootout，避免把当前运行的实例一起杀掉
        try? FileManager.default.removeItem(at: plistURL)
        invalidateCache()
    }

    /// 程序被移动过位置或旧版 plist 缺少 --launch-agent 时，只原子重写 plist（下次登录生效）。
    /// 绝不在启动瞬间 bootout，否则会直接杀掉当前进程。
    static func syncPathIfNeeded() {
        guard let data = try? Data(contentsOf: plistURL),
              let text = String(data: data, encoding: .utf8) else { return }
        let expectedPath = "<string>\(xmlEscape(executablePath))</string>"
        let hasLaunchAgentFlag = text.contains("<string>--launch-agent</string>")
        guard text.contains(expectedPath), hasLaunchAgentFlag else {
            if writePlist() { invalidateCache() }
            return
        }
    }
}

// MARK: - HUD 布局

/// 轻提示 / 顶部胶囊的精确布局；单独抽出便于自测，避免中文末尾被省略号截断
struct HUDLayoutMetrics {
    var width: CGFloat
    var height: CGFloat
    var labelWidth: CGFloat
    var labelHeight: CGFloat
    var labelFrame: NSRect
}

func hudTextFittingSize(_ text: String, font: NSFont) -> NSSize {
    let label = NSTextField(labelWithString: text)
    label.font = font
    label.cell?.usesSingleLineMode = true
    label.cell?.wraps = false
    label.cell?.lineBreakMode = .byClipping
    return label.fittingSize
}

func hudLayoutMetrics(for text: String, font: NSFont, hasLeadingDot: Bool,
                      maxWidth: CGFloat) -> HUDLayoutMetrics {
    let fitting = hudTextFittingSize(text, font: font)
    let labelWidth = ceil(fitting.width) + 16
    let labelHeight = ceil(fitting.height) + 4
    let sidePadding: CGFloat = 20
    let dotSpace: CGFloat = hasLeadingDot ? 16 : 0
    let needed = labelWidth + sidePadding * 2 + dotSpace
    // 最小 160，最大 680 且绝不超过调用方给的 maxWidth
    let width = min(maxWidth, min(680, max(160, needed)))
    let height = max(44, labelHeight + 22)
    let textX = sidePadding + dotSpace
    let textWidth = max(0, width - textX - sidePadding)
    let labelFrame = NSRect(x: textX, y: (height - labelHeight) / 2,
                            width: textWidth, height: labelHeight)
    return HUDLayoutMetrics(width: width, height: height,
                            labelWidth: labelWidth, labelHeight: labelHeight,
                            labelFrame: labelFrame)
}

/// 交互胶囊（带「识别文字 / 钉在屏幕」按钮）的精确布局
struct ActionHUDLayoutMetrics {
    var width: CGFloat
    var height: CGFloat
    var messageFrame: NSRect
    var dividerFrame: NSRect
    var buttonFrames: [NSRect]
}

func actionHUDLayoutMetrics(for text: String, font: NSFont, buttonTitles: [String],
                            maxWidth: CGFloat,
                            buttonFont: NSFont = .systemFont(ofSize: 12, weight: .semibold)) -> ActionHUDLayoutMetrics {
    let fitting = hudTextFittingSize(text, font: font)
    let messageWidth = ceil(fitting.width) + 16
    let messageHeight = ceil(fitting.height) + 4
    let buttonWidths = buttonTitles.map { title in
        max(56, ceil(hudTextFittingSize(title, font: buttonFont).width) + 24)
    }
    let buttonHeight: CGFloat = 28
    let padding: CGFloat = 20
    let gap: CGFloat = 14
    let dividerWidth: CGFloat = 1
    let buttonGap: CGFloat = 8
    let buttonsWidth = buttonWidths.reduce(0, +)
        + buttonGap * CGFloat(max(0, buttonWidths.count - 1))
    let needed = padding * 2 + messageWidth + gap * 2 + dividerWidth + buttonsWidth
    let width = min(maxWidth, max(200, needed))
    let height = max(46, max(messageHeight, buttonHeight) + 20)

    // 按钮靠右排布，剩余空间给左侧文案，保证任何中文都不被截断
    let buttonsStart = width - padding - buttonsWidth
    var buttonFrames: [NSRect] = []
    var x = buttonsStart
    for buttonWidth in buttonWidths {
        buttonFrames.append(NSRect(x: x, y: (height - buttonHeight) / 2,
                                   width: buttonWidth, height: buttonHeight))
        x += buttonWidth + buttonGap
    }
    let dividerX = buttonsStart - gap - dividerWidth
    let messageFrame = NSRect(x: padding, y: (height - messageHeight) / 2,
                              width: max(0, dividerX - gap - padding),
                              height: messageHeight)
    let dividerFrame = NSRect(x: dividerX, y: height * 0.22,
                              width: dividerWidth, height: height * 0.56)
    return ActionHUDLayoutMetrics(width: width, height: height,
                                  messageFrame: messageFrame,
                                  dividerFrame: dividerFrame,
                                  buttonFrames: buttonFrames)
}

/// 顶部胶囊按钮对应的文件处理规则（纯函数，便于自测）：
/// - 识别文字：删掉刚存盘的那张截图，返回 nil
/// - 钉在屏幕：完全保留落盘文件，返回原 URL
enum CapturePostAction { case ocr, pin }

@discardableResult
func prepareCaptureAction(_ action: CapturePostAction, savedURL: URL?,
                          fileManager: FileManager = .default) -> URL? {
    switch action {
    case .ocr:
        if let savedURL { try? fileManager.removeItem(at: savedURL) }
        return nil
    case .pin:
        return savedURL
    }
}

// MARK: - App

enum CaptureMode {
    case save
    case ocr
    case pin
}

final class SnapAreaDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {

    private let fm = FileManager.default
    private var statusItem: NSStatusItem!
    private var hotKeyRefs: [HotKeySlot: EventHotKeyRef] = [:]
    private var hotKeys: [HotKeySlot: HotKey] = HotKey.allCurrent
    private var hotKeyHandlerRef: EventHandlerRef?
    private var statsItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var permissionItem: NSMenuItem!
    private var cleanupTimer: Timer?
    private var isCapturing = false
    private var captureMode: CaptureMode = .save
    private var captureProcess: Process?
    private var captureTempURL: URL?
    private var captureWatchdog: DispatchWorkItem?
    private var captureGeneration = 0
    private var hudWindow: NSWindow?
    private var hudHideWorkItem: DispatchWorkItem?
    private var captureBorderWindows: [NSWindow] = []
    private var captureCapsuleWindow: NSWindow?
    private var actionHUDPanel: ActionHUDPanel?
    private var recorderWindow: NSWindow?
    private var recorderMonitor: Any?
    private var recorderTipLabel: NSTextField?
    private var recorderSlot: HotKeySlot = .capture
    private var pinnedWindows: [PinnedImagePanel] = []
    private var restartItem: NSMenuItem!
    private var secondLaunchObserver: NSObjectProtocol?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        return formatter
    }()

    /// 「最近截图」子菜单的易读时间格式（静态复用，避免每次展开菜单重建）
    private static let recentDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    /// 截图槽位快捷键（兼容旧代码路径）
    private var currentHotKey: HotKey { hotKeys[.capture] ?? HotKey.default }

    // MARK: 启动

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        try? fm.createDirectory(at: storeDirectory(), withIntermediateDirectories: true)
        LaunchAgent.syncPathIfNeeded()
        purgeExpiredScreenshots()
        buildStatusItem()
        if Prefs.hotKeyPaused {
            // 用户上次手动暂停了所有全局快捷键，启动后保持注销状态
        } else {
            let failed = registerAllHotKeys()
            if let first = failed.first {
                let taken = hotKeys[first]?.text ?? first.defaultHotKey?.text ?? L("未设置", "Not set")
                let message = L("快捷键 \(taken) 被占用，请在菜单里重设",
                                "Hotkey \(taken) is taken — choose another in the menu")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.showHUD(message)
                }
            }
        }
        observeSecondLaunch()
        scheduleCleanup()
        requestScreenPermissionOnFirstRun()
    }

    /// 第二个实例抢锁失败后会广播通知，这里收到就提示用户
    private func observeSecondLaunch() {
        secondLaunchObserver = DistributedNotificationCenter.default().addObserver(
            forName: kSecondLaunchNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.showHUD(L("SnapArea 已在菜单栏运行", "SnapArea is already running in the menu bar"))
        }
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

        if Prefs.hotKeyPaused {
            statusItem.button?.toolTip = L("SnapArea（全局快捷键已暂停）", "SnapArea (global hotkey paused)")
        } else {
            var tip = "SnapArea  \(currentHotKey.text)"
            if let ocr = hotKeys[.ocr]?.text { tip += " · \(ocr)" }
            if let pin = hotKeys[.pin]?.text { tip += " · \(pin)" }
            statusItem.button?.toolTip = tip
        }

        // 顶层只保留最核心入口，OCR / 钉屏默认走截完图后的顶部胶囊
        menu.addItem(actionItem(L("截取区域　\(currentHotKey.text)", "Capture Region  \(currentHotKey.text)"),
                                #selector(captureAction)))

        // 延时截图
        let delayMenu = NSMenu()
        delayMenu.addItem(actionItem(L("3 秒后截取", "Capture in 3 seconds"), #selector(captureDelay3Action)))
        delayMenu.addItem(actionItem(L("5 秒后截取", "Capture in 5 seconds"), #selector(captureDelay5Action)))
        menu.addItem(submenuItem(L("延时截图", "Delayed Capture"), delayMenu))

        // 最近截图（动态：按修改时间倒序最近 5 张）
        menu.addItem(submenuItem(L("最近截图", "Recent Captures"), buildRecentMenu()))

        menu.addItem(actionItem(L("钉住剪贴板图片", "Pin Clipboard Image"), #selector(pinClipboardAction)))

        if !pinnedWindows.isEmpty {
            menu.addItem(actionItem(L("关闭所有贴图 (\(pinnedWindows.count))",
                                      "Close All Pins (\(pinnedWindows.count))"),
                                    #selector(closeAllPinnedAction)))
        }

        menu.addItem(.separator())

        // 统计行（灰色不可点）
        statsItem = NSMenuItem(title: statsText(), action: nil, keyEquivalent: "")
        statsItem.isEnabled = false
        menu.addItem(statsItem)

        menu.addItem(actionItem(L("打开截图文件夹", "Open Capture Folder"), #selector(openFolderAction)))

        let days = Prefs.retentionDays
        let clean = actionItem(cleanupTitle(days: days), #selector(cleanupAction))
        clean.isEnabled = days > 0
        menu.addItem(clean)

        menu.addItem(.separator())

        // 偏好设置（原生二级菜单，无独立设置窗口）
        menu.addItem(submenuItem(L("偏好设置", "Preferences"), buildPreferencesMenu()))

        // 登录自启
        loginItem = actionItem(L("登录时自动启动", "Launch at Login"), #selector(toggleLoginAction))
        loginItem.state = LaunchAgent.isEnabled ? .on : .off
        menu.addItem(loginItem)

        // 屏幕录制权限
        let permitted = CGPreflightScreenCaptureAccess()
        permissionItem = actionItem(
            permitted
                ? L("屏幕录制权限：已允许", "Screen Recording: Allowed")
                : L("屏幕录制权限：未允许（点此设置）", "Screen Recording: Not allowed (click to fix)"),
            #selector(openPermissionSettingsAction)
        )
        if !permitted {
            permissionItem.image = NSImage(systemSymbolName: "exclamationmark.triangle",
                                           accessibilityDescription: nil)
        }
        menu.addItem(permissionItem)

        restartItem = actionItem(L("重新启动 SnapArea", "Restart SnapArea"), #selector(restartAction))
        restartItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        restartItem.isHidden = permitted
        menu.addItem(restartItem)

        menu.addItem(.separator())

        let versionItem = NSMenuItem(title: "SnapArea v\(appVersion)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)

        let quit = actionItem(L("退出 SnapArea", "Quit SnapArea"), #selector(quitAction))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    @discardableResult
    private func actionItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func submenuItem(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private func buildRecentMenu() -> NSMenu {
        let menu = NSMenu()
        let recent = recentScreenshots(limit: 5)
        guard !recent.isEmpty else {
            let empty = NSMenuItem(title: L("暂无截图记录", "No captures yet"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }

        for url in recent {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            let item = actionItem("\(Self.recentDateFormatter.string(from: modificationDate(url)))  ·  \(sizeText)",
                                  #selector(copyRecentScreenshotAction(_:)))
            item.representedObject = url
            item.toolTip = url.lastPathComponent
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(actionItem(L("复制最新截图路径", "Copy Latest Capture Path"),
                                #selector(copyLatestPathAction)))
        menu.addItem(actionItem(L("在 Finder 中显示最新截图", "Reveal Latest Capture in Finder"),
                                #selector(revealLatestAction)))
        menu.addItem(actionItem(L("将最新截图钉在屏幕", "Pin Latest Capture to Screen"),
                                #selector(pinLatestAction)))
        return menu
    }

    private func recentScreenshots(limit: Int) -> [URL] {
        guard let urls = try? fm.contentsOfDirectory(
            at: storeDirectory(),
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls
            .filter { isManagedScreenshot($0) }
            .sorted { modificationDate($0) > modificationDate($1) }
            .prefix(limit)
            .map { $0 }
    }

    private func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }

    private func buildPreferencesMenu() -> NSMenu {
        let menu = NSMenu()

        var directoryTitle = (storeDirectory().path as NSString).abbreviatingWithTildeInPath
        if Prefs.directoryOverriddenByEnvironment {
            directoryTitle += L("（由 SNAP_AREA_DIR 覆盖）", " (overridden by SNAP_AREA_DIR)")
        }
        let directoryItem = NSMenuItem(title: directoryTitle, action: nil, keyEquivalent: "")
        directoryItem.isEnabled = false
        directoryItem.toolTip = storeDirectory().path
        menu.addItem(directoryItem)

        menu.addItem(actionItem(L("更改保存文件夹…", "Change Capture Folder…"), #selector(changeDirectoryAction)))
        let resetDirectory = actionItem(L("恢复默认文件夹", "Restore Default Folder"),
                                        #selector(resetDirectoryAction))
        resetDirectory.isEnabled = Prefs.hasCustomDirectory
        menu.addItem(resetDirectory)

        menu.addItem(.separator())

        // 保留时长
        let retentionMenu = NSMenu()
        let retentionOptions: [(Int, String, String)] = [
            (1, "1 天", "1 day"),
            (3, "3 天", "3 days"),
            (7, "7 天", "7 days"),
            (30, "30 天", "30 days"),
            (0, "永不自动清理", "Never auto-clean"),
        ]
        for (value, zh, en) in retentionOptions {
            let item = actionItem(L(zh, en), #selector(selectRetentionAction(_:)))
            item.tag = value
            item.state = Prefs.retentionDays == value ? .on : .off
            retentionMenu.addItem(item)
        }
        menu.addItem(submenuItem(L("保留时长", "Keep Captures For"), retentionMenu))

        // 保存格式
        let formatMenu = NSMenu()
        let formatOptions: [(SaveFormat, String, String)] = [
            (.png, "PNG 无损", "PNG (lossless)"),
            (.jpeg, "JPEG 较小", "JPEG (smaller)"),
            (.heic, "HEIC 最轻", "HEIC (smallest)"),
        ]
        for (format, zh, en) in formatOptions {
            let item = actionItem(L(zh, en), #selector(selectFormatAction(_:)))
            item.representedObject = format.rawValue
            item.state = Prefs.saveFormat == format ? .on : .off
            formatMenu.addItem(item)
        }
        menu.addItem(submenuItem(L("保存格式", "Save Format"), formatMenu))

        menu.addItem(.separator())

        let mute = actionItem(L("静音截图（关闭快门声）", "Mute Capture Sound"), #selector(toggleMuteAction))
        mute.state = Prefs.muteSound ? .on : .off
        menu.addItem(mute)

        let clipboardOnly = actionItem(L("仅进剪贴板（不存盘）", "Clipboard Only (don't save)"),
                                       #selector(toggleClipboardOnlyAction))
        clipboardOnly.state = Prefs.clipboardOnly ? .on : .off
        menu.addItem(clipboardOnly)

        let downscale = actionItem(L("导出 1x 分辨率（降采样）", "Export at 1x Resolution (downscale)"),
                                   #selector(toggleDownscaleAction))
        downscale.state = Prefs.downscale1x ? .on : .off
        menu.addItem(downscale)

        let fileURL = actionItem(L("剪贴板附带文件（支持 Finder 粘贴）", "Include File in Clipboard (paste in Finder)"),
                                 #selector(toggleCopyFileURLAction))
        fileURL.state = Prefs.copyFileURL ? .on : .off
        menu.addItem(fileURL)

        let indicator = actionItem(L("截图时显示屏幕提示", "Show On-Screen Capture Indicator"),
                                   #selector(toggleCaptureIndicatorAction))
        indicator.state = Prefs.showCaptureIndicator ? .on : .off
        menu.addItem(indicator)

        menu.addItem(.separator())

        menu.addItem(submenuItem(L("快捷键", "Hotkeys"), buildHotKeyMenu()))

        return menu
    }

    private func buildHotKeyMenu() -> NSMenu {
        let menu = NSMenu()
        for slot in HotKeySlot.allCases {
            let text = hotKeys[slot]?.text ?? L("未设置", "Not set")
            let item = actionItem("\(slot.menuName) (\(text))…", #selector(changeHotKeyAction(_:)))
            item.tag = slot.rawValue
            menu.addItem(item)
        }
        if hotKeys[.ocr] != nil {
            let clearOCR = actionItem(L("清除 OCR 快捷键", "Clear OCR Hotkey"),
                                      #selector(clearHotKeyAction(_:)))
            clearOCR.tag = HotKeySlot.ocr.rawValue
            menu.addItem(clearOCR)
        }
        if hotKeys[.pin] != nil {
            let clearPin = actionItem(L("清除贴图钉屏快捷键", "Clear Pin Hotkey"),
                                      #selector(clearHotKeyAction(_:)))
            clearPin.tag = HotKeySlot.pin.rawValue
            menu.addItem(clearPin)
        }
        menu.addItem(.separator())
        menu.addItem(actionItem(L("恢复默认快捷键（仅 ⌥⌘A）", "Restore Default Hotkey (⌥⌘A only)"),
                                #selector(resetAllHotKeysAction)))
        let pause = actionItem(L("暂停全局快捷键", "Pause Global Hotkeys"),
                               #selector(togglePauseHotKeyAction))
        pause.state = Prefs.hotKeyPaused ? .on : .off
        menu.addItem(pause)
        return menu
    }

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
    }

    /// 每次弹出菜单前重建，保证「最近截图」、勾选状态与统计都是最新的
    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func statsText() -> String {
        let urls = (try? fm.contentsOfDirectory(
            at: storeDirectory(),
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var count = 0
        var bytes = 0
        for url in urls where isManagedScreenshot(url) {
            count += 1
            bytes += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        if count == 0 { return L("暂存区暂无截图", "No captures stored") }
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let days = Prefs.retentionDays
        let suffix = days > 0
            ? L("（\(days) 天自动清理）", " (\(days)-day auto-clean)")
            : L("（不自动清理）", " (no auto-clean)")
        return L("暂存 \(count) 张 · \(size)", "\(count) capture(s) · \(size)") + suffix
    }

    private func cleanupTitle(days: Int) -> String {
        days > 0
            ? L("立即清理 \(days) 天前的截图", "Clean Up Captures Older Than \(days) Days")
            : L("立即清理过期截图", "Clean Up Expired Captures")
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
            guard status == noErr, hkID.signature == kHotKeySignature,
                  let slot = HotKeySlot(rawValue: Int(hkID.id)) else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async {
                switch slot {
                case .capture: gDelegate?.startCapture()
                case .ocr: gDelegate?.startOCR()
                case .pin: gDelegate?.startPinCapture()
                }
            }
            return noErr
        }, 1, &eventType, nil, &hotKeyHandlerRef)
    }

    @discardableResult
    private func registerHotKey(_ slot: HotKeySlot) -> Bool {
        unregisterHotKey(slot)
        installHotKeyHandler()
        guard let hotKey = hotKeys[slot] else { return false }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(hotKey.keyCode),
            hotKey.modifiers,
            EventHotKeyID(signature: kHotKeySignature, id: UInt32(slot.rawValue)),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref = ref {
            hotKeyRefs[slot] = ref
            return true
        }
        return false
    }

    private func unregisterHotKey(_ slot: HotKeySlot) {
        if let ref = hotKeyRefs.removeValue(forKey: slot) {
            UnregisterEventHotKey(ref)
        }
    }

    private func unregisterAllHotKeys() {
        for slot in HotKeySlot.allCases { unregisterHotKey(slot) }
    }

    /// 只注册已绑定的槽位，返回注册失败的槽位（由调用方决定提示文案）
    @discardableResult
    private func registerAllHotKeys() -> [HotKeySlot] {
        var failed: [HotKeySlot] = []
        for slot in HotKeySlot.allCases {
            guard hotKeys[slot] != nil else { continue }
            if !registerHotKey(slot) { failed.append(slot) }
        }
        return failed
    }

    @objc private func changeHotKeyAction(_ sender: NSMenuItem) {
        guard let slot = HotKeySlot(rawValue: sender.tag) else { return }
        openRecorder(for: slot)
    }

    private func openRecorder(for slot: HotKeySlot) {
        guard recorderWindow == nil else { return }
        recorderSlot = slot
        let existing = hotKeys[slot]
        let existingText = existing?.text ?? L("未设置", "Not set")

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 150),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        window.title = L("设置「\(slot.menuName)」快捷键", "Set \(slot.menuName) Hotkey")
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 150))
        let title = NSTextField(labelWithString: L("请按下新的组合键", "Press a new key combination"))
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.alignment = .center
        title.frame = NSRect(x: 20, y: 86, width: 360, height: 26)
        content.addSubview(title)

        let subtitle = NSTextField(labelWithString: L(
            "当前：\(existingText)　需含 ⌥ 或 ⌃；不可单独 ⇧ 或 ⌘+字母",
            "Current: \(existingText)  Use ⌥ or ⌃; ⇧ alone or ⌘+letter won't work"
        ))
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center
        subtitle.frame = NSRect(x: 20, y: 60, width: 360, height: 18)
        content.addSubview(subtitle)
        recorderTipLabel = subtitle

        let hint = NSTextField(labelWithString: L("按 Esc 取消", "Press Esc to cancel"))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .center
        hint.frame = NSRect(x: 20, y: 22, width: 360, height: 16)
        content.addSubview(hint)

        window.contentView = content
        window.makeKeyAndOrderFront(nil)
        bringToFront()

        // 录制期间注销全部槽位：否则给 OCR 改键时按到 ⌥⌘A 会被 Carbon 直接拦走触发截图，
        // 无法弹出「与截图快捷键冲突」的红字提示。关闭录制器时统一恢复。
        unregisterAllHotKeys()
        recorderWindow = window
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self = self else { return event }
            return self.handleRecorderEvent(event)
        }
    }

    private func handleRecorderEvent(_ event: NSEvent) -> NSEvent? {
        let modifiers = carbonModifiers(from: event.modifierFlags)

        // 只有「裸 Esc」才取消录制；带修饰键的 Esc（如 ⌥⌘Esc）继续走黑名单校验并给出红字提示
        if Int(event.keyCode) == Int(kVK_Escape) && modifiers == 0 {
            closeRecorder()
            return nil
        }

        let fallback = event.charactersIgnoringModifiers?.uppercased() ?? ""
        let text = hotKeyDisplayText(keyCode: event.keyCode,
                                     modifiers: modifiers,
                                     fallbackKey: fallback.isEmpty ? L("键\(event.keyCode)", "Key\(event.keyCode)") : fallback)

        if let reason = validateHotKey(keyCode: event.keyCode, modifiers: modifiers) {
            NSSound.beep()
            recorderTipLabel?.stringValue = L("不可用：\(reason)", "Unavailable: \(reason)")
            recorderTipLabel?.textColor = .systemRed
            return nil
        }

        let slot = recorderSlot
        // 三个槽位之间互斥，避免同一个组合键被重复注册
        if let clash = hotKeyConflict(keyCode: event.keyCode, modifiers: modifiers,
                                      excluding: slot, among: hotKeys) {
            NSSound.beep()
            recorderTipLabel?.stringValue = L("\(text) 已被「\(clash.menuName)」占用，请换一个",
                                              "\(text) is already used by \(clash.menuName)")
            recorderTipLabel?.textColor = .systemRed
            return nil
        }

        let candidate = HotKey(keyCode: event.keyCode, modifiers: modifiers, text: text)
        // 先记下旧值（可选槽位可能是 nil），注册失败时回滚
        let previous = hotKeys[slot]
        closeRecorder(restoreHotKey: false)
        hotKeys[slot] = candidate
        // 录制开始时已注销全部槽位，这里统一恢复；某个槽位失败不影响目标槽位保存
        let failed = registerAllHotKeys()
        if !failed.contains(slot) {
            candidate.save(for: slot)
            Prefs.hotKeyPaused = false
            rebuildMenu()
            if failed.isEmpty {
                showHUD(L("「\(slot.menuName)」快捷键已改为 \(text)", "\(slot.menuName) hotkey changed to \(text)"))
            } else {
                let names = failed.map { $0.menuName }.joined(separator: " / ")
                showHUD(L("「\(slot.menuName)」已改为 \(text)；\(names) 被占用未恢复",
                          "\(slot.menuName) set to \(text); \(names) could not be restored"))
            }
        } else {
            hotKeys[slot] = previous
            // 暂停状态下不重新注册旧热键（保持暂停语义）
            if !Prefs.hotKeyPaused {
                _ = registerAllHotKeys()
            }
            let fallbackText = previous?.text ?? L("未设置", "Not set")
            showHUD(L("\(text) 被其它软件占用，仍用 \(fallbackText)",
                      "\(text) is taken by another app; still using \(fallbackText)"))
        }
        return nil
    }

    private func closeRecorder(restoreHotKey: Bool = true) {
        if let monitor = recorderMonitor {
            NSEvent.removeMonitor(monitor)
            recorderMonitor = nil
        }
        recorderTipLabel = nil
        if let window = recorderWindow {
            recorderWindow = nil
            window.delegate = nil
            window.orderOut(nil)
            window.close()
        }
        if restoreHotKey && !Prefs.hotKeyPaused {
            _ = registerAllHotKeys()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === recorderWindow else { return }
        closeRecorder()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === recorderWindow else { return }
        if let monitor = recorderMonitor {
            NSEvent.removeMonitor(monitor)
            recorderMonitor = nil
        }
        recorderTipLabel = nil
        recorderWindow = nil
        if !Prefs.hotKeyPaused {
            _ = registerAllHotKeys()
        }
    }

    @objc private func clearHotKeyAction(_ sender: NSMenuItem) {
        guard let slot = HotKeySlot(rawValue: sender.tag), slot != .capture else { return }
        unregisterHotKey(slot)
        hotKeys[slot] = nil
        HotKey.clear(for: slot)
        if !Prefs.hotKeyPaused {
            _ = registerAllHotKeys()
        }
        rebuildMenu()
        showHUD(L("已清除「\(slot.menuName)」快捷键", "Cleared \(slot.menuName) hotkey"))
    }

    /// 恢复默认：只保留 ⌥⌘A，同时清除 OCR / 钉屏的可选绑定
    @objc private func resetAllHotKeysAction() {
        if recorderWindow != nil {
            closeRecorder(restoreHotKey: false)
        }
        unregisterAllHotKeys()
        hotKeys = [.capture: HotKey.default]
        HotKey.default.save(for: .capture)
        HotKey.clear(for: .ocr)
        HotKey.clear(for: .pin)
        var failures: [HotKeySlot] = []
        if !Prefs.hotKeyPaused {
            failures = registerAllHotKeys()
        }
        rebuildMenu()
        if Prefs.hotKeyPaused {
            showHUD(L("已恢复默认快捷键 ⌥⌘A，当前仍为暂停状态",
                      "Default hotkey ⌥⌘A restored; global hotkeys remain paused"))
        } else if failures.isEmpty {
            showHUD(L("已恢复默认快捷键 ⌥⌘A", "Default hotkey ⌥⌘A restored"))
        } else {
            showHUD(L("⌥⌘A 被其它软件占用，请在菜单里重设",
                      "⌥⌘A is taken by another app — choose another in the menu"))
        }
    }

    /// 暂停/恢复全部全局快捷键
    @objc private func togglePauseHotKeyAction() {
        Prefs.hotKeyPaused.toggle()
        if Prefs.hotKeyPaused {
            unregisterAllHotKeys()
            showHUD(L("全局快捷键已暂停", "Global hotkey paused"))
        } else {
            let failed = registerAllHotKeys()
            if failed.isEmpty {
                showHUD(L("全局快捷键已恢复", "Global hotkey resumed"))
            } else {
                unregisterAllHotKeys()
                Prefs.hotKeyPaused = true
                let names = failed.map { $0.menuName }.joined(separator: " / ")
                showHUD(L("\(names) 的快捷键被占用，仍保持暂停",
                          "Hotkeys for \(names) are taken; still paused"))
            }
        }
        rebuildMenu()
    }

    // MARK: 截图进行中提示

    private func captureIndicatorColor(_ mode: CaptureMode) -> NSColor {
        switch mode {
        case .save: return .systemBlue
        case .ocr: return .systemPurple
        case .pin: return .systemOrange
        }
    }

    private func captureIndicatorText(mode: CaptureMode, delay: TimeInterval) -> String {
        if delay > 0 {
            return L("\(Int(delay)) 秒后截取 · 再按 \(currentHotKey.text) 取消",
                     "Capturing in \(Int(delay))s · Press \(currentHotKey.text) to cancel")
        }
        switch mode {
        case .save:
            return L("区域截图 · 拖拽框选，Esc 取消", "Region Capture · Drag to select, Esc to cancel")
        case .ocr:
            return L("识别文字 OCR · 拖拽框选，Esc 取消", "Text OCR · Drag to select, Esc to cancel")
        case .pin:
            return L("贴图钉屏 · 拖拽框选，Esc 取消", "Pin to Screen · Drag to select, Esc to cancel")
        }
    }

    /// 截图态视觉提示：所有屏幕 3pt 模式色细边框 + 鼠标所在屏幕顶部常驻胶囊。
    /// sharingType = .none 保证不会被 screencapture 截进成品图。
    private func showCaptureIndicators(mode: CaptureMode, delay: TimeInterval) {
        hideCaptureIndicators()  // 防重复触发时残留旧边框
        guard Prefs.showCaptureIndicator else { return }

        let color = captureIndicatorColor(mode)

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "viewfinder.circle.fill",
                                accessibilityDescription: "Capturing")
            image?.isTemplate = true
            button.image = image
            button.contentTintColor = color
        }

        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame,
                                  styleMask: [.borderless],
                                  backing: .buffered,
                                  defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .statusBar
            window.ignoresMouseEvents = true
            window.sharingType = .none
            window.hasShadow = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

            let border = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            border.wantsLayer = true
            border.layer?.backgroundColor = NSColor.clear.cgColor
            border.layer?.borderWidth = 3
            border.layer?.borderColor = color.withAlphaComponent(0.85).cgColor
            window.contentView = border
            window.orderFrontRegardless()
            captureBorderWindows.append(window)
        }

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        let text = captureIndicatorText(mode: mode, delay: delay)
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let metrics = hudLayoutMetrics(for: text, font: font, hasLeadingDot: true,
                                       maxWidth: visible.width - 48)
        let origin = NSPoint(x: visible.midX - metrics.width / 2,
                             y: visible.maxY - metrics.height - 16)
        let window = NSWindow(contentRect: NSRect(origin: origin,
                                                  size: NSSize(width: metrics.width, height: metrics.height)),
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .statusBar
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: metrics.width, height: metrics.height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.86).cgColor
        container.layer?.cornerRadius = metrics.height / 2
        container.layer?.masksToBounds = true

        let dot = NSView(frame: NSRect(x: 20, y: (metrics.height - 8) / 2, width: 8, height: 8))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = color.cgColor
        dot.layer?.cornerRadius = 4
        container.addSubview(dot)

        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = .white
        label.usesSingleLineMode = true
        label.lineBreakMode = .byClipping
        label.alignment = .left
        label.frame = metrics.labelFrame
        container.addSubview(label)

        window.contentView = container
        window.orderFrontRegardless()
        captureCapsuleWindow = window
    }

    private func hideCaptureIndicators() {
        for window in captureBorderWindows { window.orderOut(nil) }
        captureBorderWindows.removeAll()
        captureCapsuleWindow?.orderOut(nil)
        captureCapsuleWindow = nil

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "camera.viewfinder",
                                accessibilityDescription: "SnapArea")
            image?.isTemplate = true
            button.image = image
            button.contentTintColor = nil
        }
    }

    @objc private func toggleCaptureIndicatorAction() {
        Prefs.showCaptureIndicator.toggle()
        rebuildMenu()
        showHUD(Prefs.showCaptureIndicator
            ? L("截图时将显示屏幕提示", "On-screen capture indicator enabled")
            : L("截图屏幕提示已关闭", "On-screen capture indicator disabled"))
    }

    // MARK: 截图 / OCR / 钉屏

    @objc func startCapture() {
        startCapture(delay: 0, mode: .save)
    }

    /// OCR：框选后只在内存识别，不写入截图文件夹
    func startOCR() {
        startCapture(delay: 0, mode: .ocr)
    }

    /// 框选后直接钉在屏幕，同时复制无损 PNG（不写入截图文件夹）
    func startPinCapture() {
        startCapture(delay: 0, mode: .pin)
    }

    /// delay > 0 时使用 screencapture -T 延时截图；与普通截图共用取消/watchdog 逻辑
    func startCapture(delay: TimeInterval, mode: CaptureMode = .save) {
        // 已在截图：再次触发热键/菜单视为取消卡住的截图
        if isCapturing {
            cancelCapture(userInitiated: true)
            return
        }

        hudWindow?.orderOut(nil)
        dismissActionHUD()
        isCapturing = true
        captureMode = mode
        captureGeneration += 1
        let generation = captureGeneration
        showCaptureIndicators(mode: mode, delay: delay)

        let tempURL = fm.temporaryDirectory
            .appendingPathComponent("SnapArea-\(UUID().uuidString).png")
        captureTempURL = tempURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        var arguments = ["-i", "-t", "png"]
        if Prefs.muteSound { arguments.append("-x") }
        if delay > 0 { arguments.append(contentsOf: ["-T", String(Int(delay))]) }
        arguments.append(tempURL.path)
        task.arguments = arguments

        let errorPipe = Pipe()
        task.standardError = errorPipe

        task.terminationHandler = { [weak self] _ in
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                guard let self = self, self.captureGeneration == generation else { return }
                self.finishCapture(tempURL: tempURL, errorText: message, mode: mode)
            }
        }

        do {
            try task.run()
        } catch {
            isCapturing = false
            captureTempURL = nil
            hideCaptureIndicators()
            showAlert(L("无法启动截图", "Cannot Start Capture"), error.localizedDescription)
            return
        }

        // 开启屏幕提示时，胶囊本身已显示倒计时，避免与 HUD 重叠
        if delay > 0 && !Prefs.showCaptureIndicator {
            showHUD(L("\(Int(delay)) 秒后截取，再按 \(currentHotKey.text) 取消",
                      "Capturing in \(Int(delay))s — press \(currentHotKey.text) to cancel"))
        }

        captureProcess = task

        // 120 秒 watchdog：screencapture 卡死时兜底取消（延时截图额外放宽延时时间）
        let watchdog = DispatchWorkItem { [weak self] in
            self?.cancelCapture(userInitiated: false)
        }
        captureWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + kCaptureTimeout + delay, execute: watchdog)
    }

    /// 终止当前截图子进程，复位状态并清理临时文件
    private func cancelCapture(userInitiated: Bool) {
        guard isCapturing else { return }
        isCapturing = false
        captureGeneration += 1

        captureWatchdog?.cancel()
        captureWatchdog = nil

        if let task = captureProcess, task.isRunning {
            let pid = task.processIdentifier
            task.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if task.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
        captureProcess = nil
        hideCaptureIndicators()

        if let url = captureTempURL {
            try? fm.removeItem(at: url)
            captureTempURL = nil
        }

        showHUD(userInitiated
            ? L("已取消当前截图", "Capture cancelled")
            : L("截图超时，已取消", "Capture timed out and was cancelled"))
    }

    private func finishCapture(tempURL: URL, errorText: String, mode: CaptureMode) {
        hideCaptureIndicators()
        isCapturing = false
        captureGeneration += 1
        captureWatchdog?.cancel()
        captureWatchdog = nil
        captureProcess = nil
        captureTempURL = nil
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
                    L("需要「屏幕录制」权限", "Screen Recording Permission Required"),
                    L("系统设置 → 隐私与安全性 → 屏幕录制，勾选 SnapArea，然后从菜单栏选择「重新启动 SnapArea」。\n\n系统提示：\(errorText.isEmpty ? "无法截取屏幕" : errorText)",
                      "System Settings → Privacy & Security → Screen Recording, enable SnapArea, then choose \"Restart SnapArea\" from the menu bar.\n\nSystem message: \(errorText.isEmpty ? "Screen capture failed" : errorText)"),
                    openSettings: true
                )
            }
            return
        }

        guard let originalPNGData = try? Data(contentsOf: tempURL) else { return }
        let sourceScale = imageScaleEstimate(for: originalPNGData)
        // OCR 始终使用原始高清图；保存 / 钉屏按偏好决定是否 1x 降采样
        let finalPNGData = (Prefs.downscale1x && mode != .ocr)
            ? downscalePNGTo1x(originalPNGData, scale: sourceScale)
            : originalPNGData
        let finalScale = Prefs.downscale1x ? 1 : sourceScale

        switch mode {
        case .ocr:
            guard let image = decodeCGImage(originalPNGData) else {
                showHUD(L("截图无法解码", "Cannot decode capture"))
                return
            }
            runOCR(on: image)
        case .pin:
            guard let image = decodeCGImage(finalPNGData) else {
                showHUD(L("截图无法解码", "Cannot decode capture"))
                return
            }
            // 钉屏与普通截图一致：先生成剪贴板 / 落盘留档，再置顶显示
            let outcome = saveCapturedImage(finalPNGData)
            pinImage(pngData: finalPNGData, cgImage: image, scale: finalScale)
            showHUD(pinHUDMessage(outcome))
        case .save:
            let outcome = saveCapturedImage(finalPNGData)
            guard let ocrImage = decodeCGImage(originalPNGData) else {
                showHUD(saveOutcomeMessage(outcome))
                return
            }
            let pinCGImage = Prefs.downscale1x
                ? (decodeCGImage(finalPNGData) ?? ocrImage)
                : ocrImage
            let payload = ActionCapturePayload(ocrImage: ocrImage,
                                               savedURL: outcome.savedURL,
                                               finalPNGData: finalPNGData,
                                               pinImage: pinCGImage,
                                               pinScale: finalScale)
            showCaptureActionHUD(message: saveOutcomeMessage(outcome), payload: payload)
        }
    }

    private struct CaptureSaveOutcome {
        var savedURL: URL?
        var clipboardOnly: Bool
        var saveFailed: Bool
    }

    /// 剪贴板 + 落盘（仅进剪贴板 / 按格式保存 / copyFileURL），不弹提示
    private func saveCapturedImage(_ pngData: Data) -> CaptureSaveOutcome {
        // 仅进剪贴板：不落盘，剪贴板始终为无损 PNG（+ 懒 TIFF）
        if Prefs.clipboardOnly {
            copyPNGToPasteboard(pngData: pngData)
            rebuildMenu()
            return CaptureSaveOutcome(savedURL: nil, clipboardOnly: true, saveFailed: false)
        }

        // 按用户所选格式写盘；编码失败安全回退为 PNG（扩展名同步回退，避免 PNG 数据带 .heic 后缀）
        let format = Prefs.saveFormat
        let encoded = encodePNGData(pngData, as: format)
        let payload = encoded ?? pngData
        let fileExtension = encoded == nil ? "png" : format.fileExtension
        let destination = uniqueDestination(fileExtension: fileExtension)
        var savedURL: URL?
        do {
            try payload.write(to: destination, options: .atomic)
            savedURL = destination
        } catch {
            // 跨分区 / 外置卷：先确保目录存在后重试一次
            try? fm.createDirectory(at: destination.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            if (try? payload.write(to: destination, options: .atomic)) != nil {
                savedURL = destination
            }
        }

        // 剪贴板始终无损 PNG；落盘成功且开启 copyFileURL 时附带最终文件 URL
        copyPNGToPasteboard(pngData: pngData,
                            fileURL: (Prefs.copyFileURL && savedURL != nil) ? savedURL : nil)

        purgeExpiredScreenshots()
        rebuildMenu()
        return CaptureSaveOutcome(savedURL: savedURL, clipboardOnly: false,
                                  saveFailed: savedURL == nil)
    }

    private func saveOutcomeMessage(_ outcome: CaptureSaveOutcome) -> String {
        if let savedURL = outcome.savedURL {
            let folder = savedURL.deletingLastPathComponent().lastPathComponent
            return L("已复制 · 已保存到 \(folder)", "Copied · saved to \(folder)")
        }
        return outcome.saveFailed
            ? L("已复制到剪贴板（保存失败）", "Copied to clipboard (save failed)")
            : L("已复制到剪贴板", "Copied to clipboard")
    }

    private func pinHUDMessage(_ outcome: CaptureSaveOutcome) -> String {
        if let savedURL = outcome.savedURL {
            let folder = savedURL.deletingLastPathComponent().lastPathComponent
            return L("已钉在屏幕上 · 已保存到 \(folder)", "Pinned to screen · saved to \(folder)")
        }
        return outcome.saveFailed
            ? L("已钉在屏幕上（保存失败，已复制 PNG）", "Pinned to screen (save failed, PNG copied)")
            : L("已钉在屏幕上 · 已复制 PNG", "Pinned to screen · PNG copied")
    }

    // MARK: OCR 结果与贴图浮窗管理

    func runOCR(on cgImage: CGImage) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = recognizeTextOrBarcode(from: cgImage)
            DispatchQueue.main.async { self?.handleRecognition(result) }
        }
    }

    private func handleRecognition(_ result: RecognitionResult) {
        switch result {
        case .text(let text):
            writeStringToPasteboard(text)
            showHUD(L("已复制识别文字（\(text.count) 字）", "Copied \(text.count) chars"))
        case .barcode(let payload):
            writeStringToPasteboard(payload)
            showHUD(L("已复制二维码内容", "QR / barcode copied"))
        case .empty:
            showHUD(L("未识别到文字或二维码", "No text or QR code found"))
        }
    }

    private func writeStringToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    func pinImage(pngData: Data, cgImage: CGImage, scale explicitScale: CGFloat? = nil) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let pixelSize = NSSize(width: cgImage.width, height: cgImage.height)
        let scale = explicitScale ?? imageScaleEstimate(for: pngData)
        let frame = pinnedWindowFrame(imagePixelSize: pixelSize,
                                      scale: scale,
                                      visibleFrame: visible,
                                      mouseLocation: mouse)
        let image = NSImage(cgImage: cgImage, size: pixelSize)
        let panel = PinnedImagePanel(contentRect: frame, image: image, pngData: pngData, cgImage: cgImage)

        panel.onRequestClose = { [weak self, weak panel] in
            guard let self = self, let panel = panel else { return }
            self.removePinnedWindow(panel)
        }
        panel.onCopy = { [weak self] in
            copyPNGToPasteboard(pngData: pngData)
            self?.showHUD(L("贴图已复制", "Pin copied"))
        }
        panel.onOCR = { [weak self, weak panel] in
            guard let self = self, let panel = panel else { return }
            self.runOCR(on: panel.cgImage)
        }
        panel.onCloseAll = { [weak self] in self?.closeAllPinned() }

        pinnedWindows.append(panel)
        // 当前焦点在其它 App 时也要立刻浮到最上层，并接收键盘事件
        panel.orderFrontRegardless()
        panel.makeKey()
        rebuildMenu()
    }

    private func removePinnedWindow(_ panel: PinnedImagePanel) {
        panel.orderOut(nil)
        pinnedWindows.removeAll { $0 === panel }
        rebuildMenu()
    }

    private func closeAllPinned() {
        for panel in pinnedWindows { panel.orderOut(nil) }
        pinnedWindows.removeAll()
        rebuildMenu()
    }

    private func uniqueDestination(fileExtension: String = "png") -> URL {
        let dir = storeDirectory()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = kFilePrefix + Self.dateFormatter.string(from: Date())
        var url = dir.appendingPathComponent(base + "." + fileExtension)
        var index = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base)-\(index)." + fileExtension)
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
        let days = Prefs.retentionDays
        guard days > 0 else {
            rebuildMenu()
            showHUD(L("当前设置为永不自动清理", "Auto-clean is disabled"))
            return
        }
        let removed = purgeExpiredScreenshots(days: days)
        rebuildMenu()
        showHUD(removed > 0
            ? L("已清理 \(removed) 张旧截图", "Cleaned up \(removed) old capture(s)")
            : L("没有超过 \(days) 天的截图", "No captures older than \(days) day(s)"))
    }

    // MARK: 菜单动作

    @objc private func captureAction() { startCapture() }

    @objc private func ocrAction() { startOCR() }

    @objc private func pinCaptureAction() { startPinCapture() }

    @objc private func captureDelay3Action() { startCapture(delay: 3) }
    @objc private func captureDelay5Action() { startCapture(delay: 5) }

    /// 钉住剪贴板中的图片（PNG / TIFF）
    @objc private func pinClipboardAction() {
        guard let data = clipboardImageData(), let image = decodeCGImage(data) else {
            showHUD(L("剪贴板里没有图片", "No image in the clipboard"))
            return
        }
        pinImage(pngData: data, cgImage: image)
        showHUD(L("已钉住剪贴板图片", "Clipboard image pinned"))
    }

    /// 把最近一张截图钉在屏幕
    @objc private func pinLatestAction() {
        guard let latest = recentScreenshots(limit: 1).first,
              let data = pngDataFromFile(latest),
              let image = decodeCGImage(data) else {
            showHUD(L("暂无截图记录", "No captures yet"))
            return
        }
        pinImage(pngData: data, cgImage: image)
        showHUD(L("已将最新截图钉在屏幕", "Latest capture pinned"))
    }

    @objc private func closeAllPinnedAction() {
        guard !pinnedWindows.isEmpty else { return }
        closeAllPinned()
        showHUD(L("已关闭所有贴图", "All pins closed"))
    }

    /// 点击「最近截图」中的某张：重新以 PNG 写入剪贴板（可选附带文件 URL）
    @objc private func copyRecentScreenshotAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        guard let data = pngDataFromFile(url) else {
            showHUD(L("无法读取该截图", "Cannot read that capture"))
            return
        }
        // 已存盘的截图在落盘时已按需降采样，这里不再二次缩小
        copyPNGToPasteboard(pngData: data, fileURL: Prefs.copyFileURL ? url : nil)
        showHUD(L("已复制 \(url.lastPathComponent)", "Copied \(url.lastPathComponent)"))
    }

    @objc private func copyLatestPathAction() {
        guard let latest = recentScreenshots(limit: 1).first else {
            showHUD(L("暂无截图记录", "No captures yet"))
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(latest.path, forType: .string)
        showHUD(L("已复制最新截图路径", "Latest capture path copied"))
    }

    @objc private func revealLatestAction() {
        guard let latest = recentScreenshots(limit: 1).first else {
            showHUD(L("暂无截图记录", "No captures yet"))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([latest])
    }

    @objc private func openFolderAction() {
        let dir = storeDirectory()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    // MARK: 偏好设置动作

    @objc private func changeDirectoryAction() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("选择", "Choose")
        panel.message = L("选择截图保存文件夹", "Choose a folder for captures")
        panel.directoryURL = storeDirectory()
        bringToFront()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Prefs.customDirectory = url
        rebuildMenu()
        showHUD(L("保存文件夹已更新", "Capture folder updated"))
    }

    @objc private func resetDirectoryAction() {
        Prefs.customDirectory = nil
        rebuildMenu()
        showHUD(L("已恢复默认文件夹", "Default folder restored"))
    }

    @objc private func selectRetentionAction(_ sender: NSMenuItem) {
        Prefs.retentionDays = sender.tag
        purgeExpiredScreenshots(days: sender.tag)
        rebuildMenu()
        showHUD(sender.tag > 0
            ? L("保留 \(sender.tag) 天", "Keep captures for \(sender.tag) day(s)")
            : L("不再自动清理", "Auto-clean disabled"))
    }

    @objc private func selectFormatAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let format = SaveFormat(rawValue: raw) else { return }
        Prefs.saveFormat = format
        rebuildMenu()
        showHUD(L("保存格式：\(format.displayName)", "Save format: \(format.displayName)"))
    }

    @objc private func toggleMuteAction() {
        Prefs.muteSound.toggle()
        rebuildMenu()
    }

    @objc private func toggleClipboardOnlyAction() {
        Prefs.clipboardOnly.toggle()
        rebuildMenu()
        showHUD(Prefs.clipboardOnly
            ? L("仅复制到剪贴板，不再存盘", "Clipboard only — captures won't be saved")
            : L("恢复保存到截图文件夹", "Saving to capture folder again"))
    }

    @objc private func toggleDownscaleAction() {
        Prefs.downscale1x.toggle()
        rebuildMenu()
        showHUD(Prefs.downscale1x
            ? L("已开启 1x 降采样", "1x downscale enabled")
            : L("已关闭 1x 降采样", "1x downscale disabled"))
    }

    @objc private func toggleCopyFileURLAction() {
        Prefs.copyFileURL.toggle()
        rebuildMenu()
    }

    @objc private func toggleLoginAction() {
        if LaunchAgent.isEnabled {
            LaunchAgent.uninstall()
            rebuildMenu()
            showHUD(L("已关闭登录时自动启动", "Launch at login disabled"))
        } else {
            let ok = LaunchAgent.install()
            rebuildMenu()
            showHUD(ok
                ? L("已开启登录时自动启动", "Launch at login enabled")
                : L("开启自启失败，请检查 LaunchAgents 权限", "Failed to enable launch at login; check LaunchAgents permissions"))
        }
    }

    @objc private func restartAction() {
        restartApplication()
    }

    /// 安全重启：先注销热键并释放 flock，新进程才能拿到锁且不会撞上旧实例的热键
    private func restartApplication() {
        // 释放 flock 的同时立刻注销热键，避免新实例启动时与尚未退出的旧实例抢注
        unregisterAllHotKeys()
        releaseInstanceLock()

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: configuration) { [weak self] _, error in
            DispatchQueue.main.async {
                if let error = error {
                    gInstanceLockFD = acquireInstanceLock() ?? -1
                    if !Prefs.hotKeyPaused {
                        self?.registerAllHotKeys()
                    }
                    self?.showHUD(L("重启失败：\(error.localizedDescription)",
                                    "Restart failed: \(error.localizedDescription)"))
                    return
                }
                NSApp.terminate(nil)
            }
        }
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
        if openSettings { alert.addButton(withTitle: L("打开系统设置", "Open System Settings")) }
        alert.addButton(withTitle: L("好", "OK"))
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

    // MARK: 交互胶囊（识别文字 / 钉在屏幕）

    private struct ActionCapturePayload {
        var ocrImage: CGImage
        var savedURL: URL?
        var finalPNGData: Data
        var pinImage: CGImage
        var pinScale: CGFloat
    }

    private func dismissActionHUD() {
        actionHUDPanel?.dismissNow()
        actionHUDPanel = nil
    }

    private func showCaptureActionHUD(message: String, payload: ActionCapturePayload) {
        dismissActionHUD()
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let titles = [L("识别文字", "OCR"), L("钉在屏幕", "Pin")]
        let metrics = actionHUDLayoutMetrics(for: message, font: font,
                                             buttonTitles: titles,
                                             maxWidth: visible.width - 48)
        let origin = NSPoint(x: visible.midX - metrics.width / 2,
                             y: visible.maxY - metrics.height - 16)
        let panel = ActionHUDPanel(contentRect: NSRect(origin: origin,
                                                       size: NSSize(width: metrics.width,
                                                                    height: metrics.height)),
                                   message: message,
                                   metrics: metrics,
                                   buttonTitles: titles)

        panel.onOCR = { [weak self] in
            guard let self = self else { return }
            // 用户拍板：识别文字顺手删掉刚存盘的那张，避免留下“临时图”
            _ = prepareCaptureAction(.ocr, savedURL: payload.savedURL)
            // 文件已删则不要再让剪贴板里的 .fileURL 指向不存在的路径
            if Prefs.copyFileURL, payload.savedURL != nil {
                copyPNGToPasteboard(pngData: payload.finalPNGData)
            }
            self.rebuildMenu()
            self.runOCR(on: payload.ocrImage)
        }
        panel.onPin = { [weak self] in
            guard let self = self else { return }
            // 用户拍板：钉屏与普通截图一致，保留落盘文件
            _ = prepareCaptureAction(.pin, savedURL: payload.savedURL)
            self.pinImage(pngData: payload.finalPNGData,
                          cgImage: payload.pinImage,
                          scale: payload.pinScale)
            self.showHUD(L("已钉在屏幕上", "Pinned to screen"))
        }
        panel.onDismiss = { [weak self, weak panel] in
            guard let self = self, let panel = panel else { return }
            if self.actionHUDPanel === panel { self.actionHUDPanel = nil }
        }

        actionHUDPanel = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        panel.beginAutoFade()
    }

    // MARK: 轻提示 HUD

    private func showHUD(_ text: String) {
        hudHideWorkItem?.cancel()
        hudHideWorkItem = nil
        hudWindow?.orderOut(nil)

        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let metrics = hudLayoutMetrics(for: text, font: font, hasLeadingDot: false,
                                       maxWidth: visible.width - 48)
        let origin = NSPoint(x: visible.midX - metrics.width / 2,
                             y: visible.maxY - metrics.height - 16)

        let window = NSWindow(contentRect: NSRect(origin: origin,
                                                  size: NSSize(width: metrics.width, height: metrics.height)),
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .statusBar
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: metrics.width, height: metrics.height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.82).cgColor
        container.layer?.cornerRadius = metrics.height / 2
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = .white
        label.alignment = .center
        label.usesSingleLineMode = true
        label.lineBreakMode = .byClipping
        label.frame = metrics.labelFrame
        container.addSubview(label)

        window.contentView = container
        window.alphaValue = 0
        window.orderFrontRegardless()
        hudWindow = window

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            window.animator().alphaValue = 1
        }

        // 每次弹 HUD 都取消旧的隐藏任务，连续提示不闪退
        let hide = DispatchWorkItem { [weak self] in
            guard let self = self, self.hudWindow === window else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.35
                window.animator().alphaValue = 0
            }, completionHandler: {
                window.orderOut(nil)
                if self.hudWindow === window { self.hudWindow = nil }
            })
        }
        hudHideWorkItem = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: hide)
    }
}

// MARK: - 入口

let arguments = CommandLine.arguments

if arguments.contains("--cleanup") {
    let removed = purgeExpiredScreenshots()
    print("removed \(removed) expired screenshot(s) in \(storeDirectory().path)")
    exit(0)
}

#if DEBUG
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
    var failures = 0

    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("PASS  \(name)")
        } else {
            failures += 1
            print("FAIL  \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
    }

    // 1. 快捷键合法性 / 黑名单
    check("默认 ⌥⌘A 合法",
          validateHotKey(keyCode: UInt16(kVK_ANSI_A), modifiers: UInt32(optionKey) | UInt32(cmdKey)) == nil)
    check("拒绝纯修饰键",
          validateHotKey(keyCode: UInt16(kVK_Shift), modifiers: UInt32(shiftKey)) != nil)
    check("拒绝无修饰键",
          validateHotKey(keyCode: UInt16(kVK_ANSI_A), modifiers: 0) != nil)
    check("拒绝仅 ⇧",
          validateHotKey(keyCode: UInt16(kVK_ANSI_A), modifiers: UInt32(shiftKey)) != nil)
    check("拒绝 ⌘ + 字母",
          validateHotKey(keyCode: UInt16(kVK_ANSI_A), modifiers: UInt32(cmdKey)) != nil)
    check("拒绝 ⌘Q 黑名单",
          validateHotKey(keyCode: UInt16(kVK_ANSI_Q), modifiers: UInt32(cmdKey)) != nil)
    check("拒绝 ⌘Space 黑名单",
          validateHotKey(keyCode: UInt16(kVK_Space), modifiers: UInt32(cmdKey)) != nil)
    check("拒绝 ⇧⌘Q 黑名单",
          validateHotKey(keyCode: UInt16(kVK_ANSI_Q), modifiers: UInt32(cmdKey) | UInt32(shiftKey)) != nil)
    check("拒绝 ⌥⌘Esc 黑名单",
          validateHotKey(keyCode: UInt16(kVK_Escape), modifiers: UInt32(cmdKey) | UInt32(optionKey)) != nil)
    check("允许 ⌃ + 字母",
          validateHotKey(keyCode: UInt16(kVK_ANSI_A), modifiers: UInt32(controlKey)) == nil)
    check("允许 ⌘ + 非字母键",
          validateHotKey(keyCode: UInt16(kVK_ANSI_1), modifiers: UInt32(cmdKey)) == nil)
    check("允许 ⌥ + 空格",
          validateHotKey(keyCode: UInt16(kVK_Space), modifiers: UInt32(optionKey)) == nil)

    // 2. XML 转义
    let escaped = xmlEscape("a&b<c>\"d\"'e'")
    check("XML 特殊字符转义",
          escaped == "a&amp;b&lt;c&gt;&quot;d&quot;&apos;e&apos;",
          escaped)

    // 3. isManagedScreenshot：识别 png/jpg/jpeg/heic，排除其它文件/目录
    let probeDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapAreaSelfTest-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: probeDir, withIntermediateDirectories: true)
    let managed = probeDir.appendingPathComponent("Snap_ok.png")
    let managedJPG = probeDir.appendingPathComponent("Snap_ok.jpg")
    let managedJPEG = probeDir.appendingPathComponent("Snap_ok.jpeg")
    let managedHEIC = probeDir.appendingPathComponent("Snap_ok.heic")
    let notPNG = probeDir.appendingPathComponent("Snap_no.txt")
    let wrongPrefix = probeDir.appendingPathComponent("Other.png")
    let directoryPNG = probeDir.appendingPathComponent("Snap_dir.png", isDirectory: true)
    for url in [managed, managedJPG, managedJPEG, managedHEIC, notPNG, wrongPrefix] {
        try? Data("x".utf8).write(to: url)
    }
    try? FileManager.default.createDirectory(at: directoryPNG, withIntermediateDirectories: true)

    check("识别 Snap_*.png", isManagedScreenshot(managed))
    check("识别 Snap_*.jpg", isManagedScreenshot(managedJPG))
    check("识别 Snap_*.jpeg", isManagedScreenshot(managedJPEG))
    check("识别 Snap_*.heic", isManagedScreenshot(managedHEIC))
    check("忽略非 png/jpg/jpeg/heic", !isManagedScreenshot(notPNG))
    check("忽略非 Snap_ 前缀", !isManagedScreenshot(wrongPrefix))
    check("忽略目录", !isManagedScreenshot(directoryPNG))
    try? FileManager.default.removeItem(at: probeDir)

    // 3b. 保留时长 0：purgeExpiredScreenshots(days: 0) 不删除任何旧文件
    let purgeDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapAreaPurgeTest-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: purgeDir, withIntermediateDirectories: true)
    let oldFile = purgeDir.appendingPathComponent("Snap_old.png")
    try? Data("old".utf8).write(to: oldFile)
    try? FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-30 * 86_400)],
        ofItemAtPath: oldFile.path
    )
    check("保留 0 天不清理任何文件", purgeExpiredScreenshots(days: 0, directory: purgeDir) == 0)
    check("保留 0 天旧文件仍在", FileManager.default.fileExists(atPath: oldFile.path))
    check("保留 7 天清理旧文件", purgeExpiredScreenshots(days: 7, directory: purgeDir) == 1)
    check("保留 7 天后旧文件已删除", !FileManager.default.fileExists(atPath: oldFile.path))
    try? FileManager.default.removeItem(at: purgeDir)

    // 3c. LaunchAgent plist：含 --launch-agent，特殊路径正确 XML 转义
    let plistText = LaunchAgent.plistText(executablePath: "/tmp/a&b<c>/SnapArea")
    check("plist 含 --launch-agent", plistText.contains("<string>--launch-agent</string>"))
    check("plist 路径 XML 转义", plistText.contains("<string>/tmp/a&amp;b&lt;c&gt;/SnapArea</string>"))

    // 4. 剪贴板：唯一命名，绝不污染系统剪贴板；PNG 立即写入，TIFF 惰性生成，可选 fileURL
    let generalChangeCount = NSPasteboard.general.changeCount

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

    let pasteboard = NSPasteboard.withUniqueName()
    let fileURLProbe = URL(fileURLWithPath: "/tmp/Snap_probe.png")
    copyPNGToPasteboard(pngData: png, fileURL: fileURLProbe, to: pasteboard)

    let types = pasteboard.types ?? []
    check("声明 PNG 类型", types.contains(.png), "\(types)")
    check("声明 TIFF 类型", types.contains(.tiff), "\(types)")
    check("声明 fileURL 类型", types.contains(.fileURL), "\(types)")
    check("PNG 数据立即写入且一致", pasteboard.data(forType: .png) == png)
    check("fileURL 内容正确", pasteboard.string(forType: .fileURL) == fileURLProbe.absoluteString)
    check("按需生成的 TIFF 非空", (pasteboard.data(forType: .tiff)?.count ?? 0) > 8)
    check("provider 在写入后被强持有", gPasteboardProviders[pasteboard.name.rawValue] != nil)
    check("系统剪贴板未被污染", NSPasteboard.general.changeCount == generalChangeCount)
    pasteboard.releaseGlobally()

    // 5. PNG / JPEG / HEIC 编码均非空且可被 ImageIO 解码
    if let cgImage = rep.cgImage {
        for format in [SaveFormat.png, SaveFormat.jpeg, SaveFormat.heic] {
            let encoded = encodeCGImage(cgImage, as: format)
            var decodable = false
            if let data = encoded, let source = CGImageSourceCreateWithData(data as CFData, nil) {
                decodable = CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
            }
            check("\(format.rawValue) 编码非空且可解码", (encoded?.count ?? 0) > 100 && decodable,
                  "bytes=\(encoded?.count ?? 0)")
        }
    } else {
        check("\(SaveFormat.png.rawValue)/\(SaveFormat.jpeg.rawValue)/\(SaveFormat.heic.rawValue) 编码非空且可解码",
              false, "NSBitmapImageRep.cgImage 为 nil")
    }

    // 6. 1x 降采样：200x100 的 2x 图缩到 100x50
    let downscaleRep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB,
                                        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: downscaleRep)
    NSColor.systemOrange.setFill()
    NSRect(x: 0, y: 0, width: 200, height: 100).fill()
    NSGraphicsContext.restoreGraphicsState()
    let downscalePNG = downscaleRep.representation(using: .png, properties: [:])!
    let scaled = downscalePNGTo1x(downscalePNG, scale: 2)
    var scaledSize = (width: 0, height: 0)
    if let source = CGImageSourceCreateWithData(scaled as CFData, nil) {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        scaledSize = ((props?[kCGImagePropertyPixelWidth] as? Int) ?? 0,
                      (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0)
    }
    check("200x100 2x 降采样为 100x50", scaledSize == (100, 50),
          "\(scaledSize.width)x\(scaledSize.height)")

    // 6b. 降采样结果依然可被 ImageIO 解码（编码有效，不是坏 PNG）
    var scaledDecodable = false
    if let source = CGImageSourceCreateWithData(scaled as CFData, nil) {
        scaledDecodable = CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
    check("降采样结果为有效 PNG", scaledDecodable)

    // 6c. 显式写入 DPI = 72 的 PNG 必须判定为 1x（而不是被 Retina 屏幕倍率误判成 2x）
    var dpi72PNG: Data?
    if let cgImage = downscaleRep.cgImage,
       let mutable = CFDataCreateMutable(nil, 0),
       let destination = CGImageDestinationCreateWithData(
           mutable, UTType.png.identifier as CFString, 1, nil
       ) {
        let dpiProperties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72.0,
            kCGImagePropertyDPIHeight: 72.0,
        ]
        CGImageDestinationAddImage(destination, cgImage, dpiProperties as CFDictionary)
        if CGImageDestinationFinalize(destination) {
            dpi72PNG = mutable as Data
        }
    }
    let dpi72Estimate = dpi72PNG.map { imageScaleEstimate(for: $0) } ?? -1
    check("DPI=72 的 PNG 判定为 1x", dpi72Estimate == 1, "scale=\(dpi72Estimate)")
    if let png = dpi72PNG,
       let source = CGImageSourceCreateWithData(png as CFData, nil),
       let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let dpi = props[kCGImagePropertyDPIWidth] as? NSNumber {
        check("DPI 元数据已写入并读回", abs(dpi.doubleValue - 72) < 0.5, "dpi=\(dpi)")
    } else {
        check("DPI 元数据已写入并读回", false, "缺失 DPI 元数据")
    }

    // 7. 本地 Vision OCR：白底黑字实测
    func renderTextImage(_ text: String, pixelWidth: Int, pixelHeight: Int) -> CGImage? {
        guard let textRep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                             pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: textRep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 64),
            .foregroundColor: NSColor.black,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        string.draw(at: NSPoint(x: (CGFloat(pixelWidth) - size.width) / 2,
                                y: (CGFloat(pixelHeight) - size.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
        return textRep.cgImage
    }

    if let textImage = renderTextImage("SnapArea OCR 2026", pixelWidth: 640, pixelHeight: 180) {
        let result = recognizeTextOrBarcode(from: textImage)
        var recognized = ""
        if case .text(let value) = result { recognized = value }
        check("Vision OCR 识别到 SnapArea / 2026",
              recognized.contains("SnapArea") || recognized.contains("2026"),
              recognized)
    } else {
        check("Vision OCR 识别到 SnapArea / 2026", false, "文字图生成失败")
    }

    // 8. 本地 Vision 二维码实测（CoreImage 生成，不联网）
    let qrPayload = "https://example.com/snaparea"
    var qrImage: CGImage?
    if let filter = CIFilter(name: "CIQRCodeGenerator") {
        filter.setValue(Data(qrPayload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        if let output = filter.outputImage {
            let scaledQR = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
            let margin: CGFloat = 40
            let extent = scaledQR.extent.insetBy(dx: -margin, dy: -margin)
            let white = CIImage(color: CIColor.white).cropped(to: extent)
            let composed = scaledQR.composited(over: white)
            qrImage = CIContext().createCGImage(composed, from: composed.extent)
        }
    }
    if let qrImage = qrImage {
        check("Vision 识别二维码 payload", recognizeTextOrBarcode(from: qrImage) == .barcode(qrPayload))
    } else {
        check("Vision 识别二维码 payload", false, "二维码图生成失败")
    }

    // 9. 默认只绑定 ⌥⌘A；OCR / 钉屏默认不占用系统快捷键
    check("截图默认快捷键为 ⌥⌘A", HotKeySlot.capture.defaultHotKey?.text == "⌥⌘A")
    check("OCR 默认不绑定", HotKeySlot.ocr.defaultHotKey == nil)
    check("钉屏默认不绑定", HotKeySlot.pin.defaultHotKey == nil)

    let boundHotKeys: [HotKeySlot: HotKey] = [.capture: HotKey.default]
    check("OCR 槽位拒绝截图默认热键",
          hotKeyConflict(keyCode: HotKey.default.keyCode,
                         modifiers: HotKey.default.modifiers,
                         excluding: .ocr,
                         among: boundHotKeys) == .capture)
    var twoBound = boundHotKeys
    let ocrProbe = HotKey(keyCode: UInt16(kVK_ANSI_T),
                          modifiers: UInt32(optionKey | cmdKey), text: "⌥⌘T")
    twoBound[.ocr] = ocrProbe
    check("Pin 槽位拒绝已绑定的 OCR 热键",
          hotKeyConflict(keyCode: ocrProbe.keyCode,
                         modifiers: ocrProbe.modifiers,
                         excluding: .pin,
                         among: twoBound) == .ocr)
    check("不冲突的组合键可正常使用",
          hotKeyConflict(keyCode: UInt16(kVK_ANSI_Y),
                         modifiers: UInt32(optionKey) | UInt32(cmdKey),
                         excluding: .pin,
                         among: twoBound) == nil)

    // 清除可选槽位后恢复“未绑定”，并还原测试前配置
    let savedOCRBeforeTest = HotKey.current(for: .ocr)
    ocrProbe.save(for: .ocr)
    let ocrWasBound = HotKey.current(for: .ocr) != nil
    HotKey.clear(for: .ocr)
    check("清除 OCR 快捷键后为未绑定",
          ocrWasBound && HotKey.current(for: .ocr) == nil)
    if let savedOCRBeforeTest = savedOCRBeforeTest { savedOCRBeforeTest.save(for: .ocr) }
    let savedCaptureBeforeTest = HotKey.current
    HotKey.clear(for: .capture)
    check("截图槽位不可被清除", HotKey.current(for: .capture) != nil)
    savedCaptureBeforeTest.save(for: .capture)

    // 10. 贴图浮窗初始尺寸与边界
    let smallVisible = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let retinaFrame = pinnedWindowFrame(imagePixelSize: NSSize(width: 2000, height: 1000),
                                        scale: 2,
                                        visibleFrame: smallVisible,
                                        mouseLocation: NSPoint(x: 720, y: 450))
    check("2000x1000@2x 贴图尺寸为 1000x500",
          abs(retinaFrame.width - 1000) < 0.5 && abs(retinaFrame.height - 500) < 0.5,
          "\(retinaFrame.width)x\(retinaFrame.height)")

    let hugeFrame = pinnedWindowFrame(imagePixelSize: NSSize(width: 6000, height: 4000),
                                      scale: 1,
                                      visibleFrame: smallVisible,
                                      mouseLocation: NSPoint(x: 100, y: 100))
    let withinCap = hugeFrame.width <= smallVisible.width * 0.8 + 0.5
        && hugeFrame.height <= smallVisible.height * 0.8 + 0.5
    let insideVisible = hugeFrame.minX >= smallVisible.minX - 0.5
        && hugeFrame.minY >= smallVisible.minY - 0.5
        && hugeFrame.maxX <= smallVisible.maxX + 0.5
        && hugeFrame.maxY <= smallVisible.maxY + 0.5
    check("超大贴图等比收敛到可见区 80% 内", withinCap,
          "\(hugeFrame.width)x\(hugeFrame.height)")
    check("超大贴图完整落在可见区内", insideVisible, "\(hugeFrame)")

    // 11. HUD 布局（中文末尾不截断）与截图提示默认值
    let hudTestFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    let hudSamples: [(String, Bool)] = [
        ("已复制 · 已保存到截图文件夹", false),
        ("区域截图 · 拖拽框选，Esc 取消", true),
    ]
    for (sample, hasDot) in hudSamples {
        let fitting = hudTextFittingSize(sample, font: hudTestFont)
        let metrics = hudLayoutMetrics(for: sample, font: hudTestFont,
                                       hasLeadingDot: hasDot, maxWidth: 1000)
        let ok = metrics.labelWidth > fitting.width + 8
            && metrics.labelHeight >= fitting.height
            && metrics.width <= 1000
        check("HUD 文本不被截断：\(sample)", ok,
              "label=\(metrics.labelWidth)x\(metrics.labelHeight) fit=\(fitting.width)x\(fitting.height) total=\(metrics.width)")
    }
    check("showCaptureIndicator 默认开启", Prefs.showCaptureIndicator)

    // 12. 交互胶囊布局：长中文不截断、按钮与文案不重叠、总宽不超 maxWidth
    let actionButtonTitles = ["识别文字", "钉在屏幕"]
    let actionSamples = [
        "已复制 · 已保存到截图文件夹",
        "已复制 · 已保存到截图-项目资料-2026-冬季版本",
    ]
    for sample in actionSamples {
        let fitting = hudTextFittingSize(sample, font: hudTestFont)
        let metrics = actionHUDLayoutMetrics(for: sample, font: hudTestFont,
                                             buttonTitles: actionButtonTitles,
                                             maxWidth: 1000)
        var noOverlap = !metrics.messageFrame.intersects(metrics.dividerFrame)
        for (index, frame) in metrics.buttonFrames.enumerated() {
            if frame.intersects(metrics.messageFrame) || frame.intersects(metrics.dividerFrame) {
                noOverlap = false
            }
            if index > 0 && frame.intersects(metrics.buttonFrames[index - 1]) {
                noOverlap = false
            }
        }
        let inside = metrics.buttonFrames.allSatisfy { $0.minX >= -0.5 && $0.maxX <= metrics.width + 0.5 }
        check("交互胶囊文案不截断：\(sample)",
              metrics.width <= 1000
                && metrics.messageFrame.width >= ceil(fitting.width)
                && metrics.messageFrame.height >= fitting.height,
              "msg=\(metrics.messageFrame.width) fit=\(fitting.width) total=\(metrics.width)")
        check("交互胶囊各区域不重叠且不越界", noOverlap && inside,
              "buttons=\(metrics.buttonFrames.map { NSStringFromRect($0) })")
    }

    // 13. 胶囊按钮文件规则：识别文字删文件，钉屏保留文件（仅临时目录）
    let actionTestDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapAreaActionTest-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: actionTestDir, withIntermediateDirectories: true)
    let actionTestFile = actionTestDir.appendingPathComponent("Snap_action_test.png")
    try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: actionTestFile)
    let ocrActionResult = prepareCaptureAction(.ocr, savedURL: actionTestFile)
    check("点击识别文字会删除刚存文件",
          ocrActionResult == nil && !FileManager.default.fileExists(atPath: actionTestFile.path))
    try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: actionTestFile)
    let pinActionResult = prepareCaptureAction(.pin, savedURL: actionTestFile)
    check("点击钉在屏幕保留刚存文件",
          pinActionResult == actionTestFile
            && FileManager.default.fileExists(atPath: actionTestFile.path))
    try? FileManager.default.removeItem(at: actionTestDir)

    print("store dir:", storeDirectory().path)
    print("retention days:", Prefs.retentionDays)
    print("save format:", Prefs.saveFormat.rawValue)
    print("purged:", purgeExpiredScreenshots())
    print("screen capture permission:", CGPreflightScreenCaptureAccess())
    print("default hotkeys:", HotKeySlot.capture.defaultHotKey?.text ?? "-",
          HotKeySlot.ocr.defaultHotKey?.text ?? "unbound",
          HotKeySlot.pin.defaultHotKey?.text ?? "unbound")
    print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TEST(S) FAILED")
    exit(Int32(failures == 0 ? 0 : 1))
}
#endif

// 单实例 flock：锁失败说明已有实例在跑，通知它弹 HUD 后退出
guard let lockFD = acquireInstanceLock() else {
    // 由 LaunchAgent 拉起（登录自启）时静默退出，避免开机 1 秒后误弹「已在菜单栏运行」
    if CommandLine.arguments.contains("--launch-agent") {
        exit(0)
    }
    DistributedNotificationCenter.default().postNotificationName(
        kSecondLaunchNotification,
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    exit(0)
}
gInstanceLockFD = lockFD

let application = NSApplication.shared
let delegate = SnapAreaDelegate()
gDelegate = delegate
application.delegate = delegate
application.run()
