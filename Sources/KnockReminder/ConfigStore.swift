import Foundation
import AppKit
import ServiceManagement

/// 单个精灵图动作帧定义
struct SpriteFrameStep {
    let frameIndex: Int
    let durationMs: Int
    let cue: String?       // "windup" 或 "hit"
    let fistX: Double?     // 拳头在格子中的 X 比例 (0~1)
    let fistY: Double?     // 拳头在格子中的 Y 比例 (0~1)
}

/// 内置精灵图角色元数据
struct SpriteCharacterMeta {
    let id: String
    let name: String
    let sheetURL: URL
    let thumbURL: URL
    let cols: Int
    let rows: Int
    let idle: [SpriteFrameStep]
    let combo: [SpriteFrameStep]
}

/// 提醒配置模型（与原版 config.json 完全兼容）
struct AppSettings: Codable, Equatable {
    var activeStart: String = "09:00"
    var activeEnd: String = "21:00"
    var weekdaysOnly: Bool = false
    var sound: Bool = true
    var volume: Double = 0.8
    var dim: Bool = true
    var scale: Double = 0.55
    var autoCloseSec: Int = 60
    var snoozeMin: Int = 5
    var openAtLogin: Bool = false
    var paused: Bool = false
}

/// 提醒模式
enum ReminderMode: String, Codable, CaseIterable {
    case interval
    case times
}

/// 单条提醒事项
struct ReminderItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var message: String
    var character: String
    var mode: ReminderMode
    var intervalMin: Int
    var times: [String]
    var enabled: Bool
}

/// 用户自定义形象
struct CustomCharacter: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var file: String
}

/// 磁盘持久化结构
struct StoredConfig: Codable {
    var settings: AppSettings
    var reminders: [ReminderItem]
    var customCharacters: [CustomCharacter]
}

/// 解析后的展示形象类型
enum ResolvedCharacter {
    case sprite(SpriteCharacterMeta)
    case image(URL)
}

/// 资源查找辅助函数（同时兼容 swift run 与打包后的 .app）
enum ResourceLocator {
    static func url(forRelativePath relPath: String) -> URL? {
        if let mainRes = Bundle.main.resourceURL {
            let direct = mainRes.appendingPathComponent(relPath)
            if FileManager.default.fileExists(atPath: direct.path) {
                return direct
            }
            let inResources = mainRes.appendingPathComponent("Resources").appendingPathComponent(relPath)
            if FileManager.default.fileExists(atPath: inResources.path) {
                return inResources
            }
        }
        if let modRes = Bundle.module.resourceURL {
            let direct = modRes.appendingPathComponent(relPath)
            if FileManager.default.fileExists(atPath: direct.path) {
                return direct
            }
            let inResources = modRes.appendingPathComponent("Resources").appendingPathComponent(relPath)
            if FileManager.default.fileExists(atPath: inResources.path) {
                return inResources
            }
        }
        return nil
    }
}

/// 全局配置仓库
@MainActor
final class ConfigStore: ObservableObject {
    static let defaultCharacterID = "whale-maid"

    @Published var settings: AppSettings
    @Published var reminders: [ReminderItem]
    @Published var customCharacters: [CustomCharacter]
    let builtinCharacters: [SpriteCharacterMeta]

    /// 配置变更回调，用于通知调度器和菜单栏刷新
    var onDidSave: ((_ beforeReminders: [ReminderItem], _ wasPaused: Bool) -> Void)?

    private let appSupportDir: URL
    private var configURL: URL { appSupportDir.appendingPathComponent("config.json") }
    private var customCharsDir: URL { appSupportDir.appendingPathComponent("characters") }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.appSupportDir = base.appendingPathComponent("knock-reminder", isDirectory: true)
        self.builtinCharacters = Self.loadBuiltinCharacters()

        let loaded = Self.loadFromDisk(url: appSupportDir.appendingPathComponent("config.json"))
        self.settings = loaded.settings
        self.reminders = loaded.reminders
        self.customCharacters = loaded.customCharacters.filter {
            FileManager.default.fileExists(atPath: $0.file)
        }

        if !FileManager.default.fileExists(atPath: configURL.path) {
            persistToDisk()
        }
    }

    /// 默认提醒列表
    static func defaultReminders() -> [ReminderItem] {
        [
            ReminderItem(id: "water", title: "喝水", message: "起来喝口水吧,一次 200ml 就够!", character: defaultCharacterID, mode: .interval, intervalMin: 45, times: [], enabled: true),
            ReminderItem(id: "kegel", title: "提肛", message: "提肛运动:收紧 3 秒,放松 3 秒,做 10 次~", character: defaultCharacterID, mode: .interval, intervalMin: 60, times: [], enabled: true),
            ReminderItem(id: "stand", title: "起身活动", message: "坐太久啦,站起来伸个懒腰,看看远处。", character: defaultCharacterID, mode: .interval, intervalMin: 90, times: [], enabled: false),
            ReminderItem(id: "lunch", title: "吃午饭", message: "到饭点了,好好吃饭!", character: defaultCharacterID, mode: .times, intervalMin: 60, times: ["12:00"], enabled: false),
        ]
    }

    /// 解析内置精灵图角色
    private static func loadBuiltinCharacters() -> [SpriteCharacterMeta] {
        let id = defaultCharacterID
        guard let metaURL = ResourceLocator.url(forRelativePath: "characters/\(id)/meta.json"),
              let data = try? Data(contentsOf: metaURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let name = json["name"] as? String ?? "鲸鱼娘"
        let sheetName = json["sheet"] as? String ?? "sheet.webp"
        let thumbName = json["thumb"] as? String ?? "thumb.png"
        let cols = json["cols"] as? Int ?? 6
        let rows = json["rows"] as? Int ?? 5

        guard let sheetURL = ResourceLocator.url(forRelativePath: "characters/\(id)/\(sheetName)"),
              let thumbURL = ResourceLocator.url(forRelativePath: "characters/\(id)/\(thumbName)") else {
            return []
        }

        func parseSteps(_ raw: Any?) -> [SpriteFrameStep] {
            guard let arr = raw as? [[Any]] else { return [] }
            return arr.compactMap { item in
                guard item.count >= 2,
                      let frameIdx = (item[0] as? NSNumber)?.intValue,
                      let dur = (item[1] as? NSNumber)?.intValue else { return nil }
                let cue = item.count >= 3 ? (item[2] as? String) : nil
                let fx = item.count >= 4 ? (item[3] as? NSNumber)?.doubleValue : nil
                let fy = item.count >= 5 ? (item[4] as? NSNumber)?.doubleValue : nil
                return SpriteFrameStep(frameIndex: frameIdx, durationMs: dur, cue: cue, fistX: fx, fistY: fy)
            }
        }

        let meta = SpriteCharacterMeta(
            id: id,
            name: name,
            sheetURL: sheetURL,
            thumbURL: thumbURL,
            cols: cols,
            rows: rows,
            idle: parseSteps(json["idle"]),
            combo: parseSteps(json["combo"])
        )
        return [meta]
    }

    /// 从磁盘读取配置并做容错清洗
    private static func loadFromDisk(url: URL) -> StoredConfig {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StoredConfig.self, from: data) else {
            return StoredConfig(settings: AppSettings(), reminders: defaultReminders(), customCharacters: [])
        }
        return StoredConfig(
            settings: sanitizeSettings(decoded.settings),
            reminders: decoded.reminders.map(sanitizeReminder),
            customCharacters: decoded.customCharacters
        )
    }

    static func isValidHM(_ s: String) -> Bool {
        s.range(of: #"^([01]\d|2[0-3]):[0-5]\d$"#, options: .regularExpression) != nil
    }

    static func sanitizeSettings(_ s: AppSettings) -> AppSettings {
        let d = AppSettings()
        var out = s
        if !isValidHM(out.activeStart) { out.activeStart = d.activeStart }
        if !isValidHM(out.activeEnd) { out.activeEnd = d.activeEnd }
        out.volume = min(1.0, max(0.0, out.volume))
        out.scale = min(1.2, max(0.3, (out.scale * 100).rounded() / 100))
        out.autoCloseSec = min(3600, max(0, out.autoCloseSec))
        out.snoozeMin = min(120, max(1, out.snoozeMin))
        return out
    }

    static func sanitizeReminder(_ r: ReminderItem) -> ReminderItem {
        var out = r
        if out.id.isEmpty {
            out.id = "r\(Int(Date().timeIntervalSince1970 * 1000))\(Int.random(in: 100...999))"
        }
        let trimmedTitle = out.title.trimmingCharacters(in: .whitespacesAndNewlines)
        out.title = String((trimmedTitle.isEmpty ? "提醒" : trimmedTitle).prefix(30))
        out.message = String(out.message.prefix(200))
        if out.character.isEmpty { out.character = defaultCharacterID }
        out.intervalMin = min(1440, max(1, out.intervalMin))
        out.times = Array(Set(out.times.filter(isValidHM))).sorted()
        return out
    }

    /// 保存当前配置并应用登录项设置
    func save(previousReminders: [ReminderItem]? = nil, previousPaused: Bool? = nil, previousOpenAtLogin: Bool? = nil) {
        let oldReminders = previousReminders ?? reminders
        let oldPaused = previousPaused ?? settings.paused
        let oldLogin = previousOpenAtLogin ?? settings.openAtLogin

        settings = Self.sanitizeSettings(settings)
        reminders = reminders.map(Self.sanitizeReminder)
        persistToDisk()

        if settings.openAtLogin != oldLogin {
            applyOpenAtLogin()
        }
        onDidSave?(oldReminders, oldPaused)
    }

    private func persistToDisk() {
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        let payload = StoredConfig(settings: settings, reminders: reminders, customCharacters: customCharacters)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(payload) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    /// 应用 macOS 原生开机自启（SMAppService）
    func applyOpenAtLogin() {
        do {
            if settings.openAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // 未打包为 .app（如直接 swift run）时系统会拒绝注册，静默忽略即可
        }
    }

    /// 解析提醒对应的展示形象
    func resolveCharacter(_ id: String) -> ResolvedCharacter {
        if let custom = customCharacters.first(where: { $0.id == id }),
           FileManager.default.fileExists(atPath: custom.file) {
            return .image(URL(fileURLWithPath: custom.file))
        }
        if let builtin = builtinCharacters.first(where: { $0.id == id }) ?? builtinCharacters.first {
            return .sprite(builtin)
        }
        fatalError("未找到内置形象资源")
    }

    /// 导入自定义图片形象
    func importCustomCharacter(from sourceURL: URL) -> CustomCharacter? {
        try? FileManager.default.createDirectory(at: customCharsDir, withIntermediateDirectories: true)
        let id = "img-\(Int(Date().timeIntervalSince1970 * 1000))"
        let ext = sourceURL.pathExtension.lowercased()
        let destURL = customCharsDir.appendingPathComponent(ext.isEmpty ? id : "\(id).\(ext)")
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
        } catch {
            return nil
        }
        let rawName = sourceURL.deletingPathExtension().lastPathComponent
        let item = CustomCharacter(id: id, name: String(rawName.prefix(12)), file: destURL.path)
        customCharacters.append(item)
        persistToDisk()
        return item
    }

    /// 删除自定义图片形象
    func removeCustomCharacter(id: String) {
        if let c = customCharacters.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(atPath: c.file)
            customCharacters.removeAll { $0.id == id }
            for idx in reminders.indices where reminders[idx].character == id {
                reminders[idx].character = Self.defaultCharacterID
            }
            persistToDisk()
            onDidSave?(reminders, settings.paused)
        }
    }
}
