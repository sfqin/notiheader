import Foundation

/// Supported UI languages.
public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case zh
    case en

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        }
    }
}

/// Lightweight localization helper (zero external dependencies).
public func L(_ zh: String, _ en: String, lang: AppLanguage) -> String {
    lang == .en ? en : zh
}

/// User settings (stored as JSON in Application Support so both the app and `nh` can read them).
public struct AppConfig: Codable, Sendable, Equatable {
    public var soundEnabled: Bool = true
    /// Soft sound played when an agent starts working.
    public var workingSoundEnabled: Bool = true
    public var workingSoundName: String = "Tink"
    public var workingSoundVolume: Double = 0.28
    /// Prominent sound played when an agent finishes a task.
    public var soundName: String = "BellLong"
    public var completedSoundVolume: Double = 1.0
    /// Target duration (seconds, 0.8...3.5) for built-in synthesized completion chimes.
    public var completedSoundDuration: Double = 2.0
    /// Number of times the completion chime rings (1...3).
    public var completedSoundRepeat: Int = 1
    public var attentionSoundName: String = "Funk"
    /// Seconds the notch stays expanded for completed alerts.
    public var displaySeconds: Double = 6
    /// Background token collection interval (seconds).
    public var collectIntervalSeconds: Double = 120
    /// Optional remote report endpoint. Empty = disabled.
    public var reportURL: String = ""
    /// Stored in a dedicated `0600` file via `SecretStore` rather than `config.json`.
    public var reportToken: String = ""
    /// When true, only the project directory basename is reported instead of full local paths.
    public var reportAnonymizeProject: Bool = true
    public var reportIntervalMinutes: Double = 15
    /// Disabled agents (no notifications).
    public var mutedAgents: [String] = []
    public var hooksAutoInstalled: Bool = false
    /// Optional GitHub repo ("owner/repo") for checking updates; empty uses Info.plist default.
    public var updateRepo: String = ""
    /// Automatically check for updates once on app launch when a repo is configured.
    public var autoCheckUpdates: Bool = true
    /// UI display language (`zh` or `en`).
    public var language: AppLanguage = .zh

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = AppConfig()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        soundEnabled = (try? c.decode(Bool.self, forKey: .soundEnabled)) ?? d.soundEnabled
        workingSoundEnabled = (try? c.decode(Bool.self, forKey: .workingSoundEnabled)) ?? d.workingSoundEnabled
        workingSoundName = (try? c.decode(String.self, forKey: .workingSoundName)) ?? d.workingSoundName
        workingSoundVolume = (try? c.decode(Double.self, forKey: .workingSoundVolume)) ?? d.workingSoundVolume
        soundName = (try? c.decode(String.self, forKey: .soundName)) ?? d.soundName
        completedSoundVolume = (try? c.decode(Double.self, forKey: .completedSoundVolume)) ?? d.completedSoundVolume
        completedSoundDuration = (try? c.decode(Double.self, forKey: .completedSoundDuration)) ?? d.completedSoundDuration
        completedSoundRepeat = (try? c.decode(Int.self, forKey: .completedSoundRepeat)) ?? d.completedSoundRepeat
        attentionSoundName = (try? c.decode(String.self, forKey: .attentionSoundName)) ?? d.attentionSoundName
        displaySeconds = (try? c.decode(Double.self, forKey: .displaySeconds)) ?? d.displaySeconds
        collectIntervalSeconds = (try? c.decode(Double.self, forKey: .collectIntervalSeconds)) ?? d.collectIntervalSeconds
        reportURL = (try? c.decode(String.self, forKey: .reportURL)) ?? d.reportURL
        reportToken = (try? c.decode(String.self, forKey: .reportToken)) ?? d.reportToken
        reportAnonymizeProject = (try? c.decode(Bool.self, forKey: .reportAnonymizeProject)) ?? d.reportAnonymizeProject
        reportIntervalMinutes = (try? c.decode(Double.self, forKey: .reportIntervalMinutes)) ?? d.reportIntervalMinutes
        mutedAgents = (try? c.decode([String].self, forKey: .mutedAgents)) ?? d.mutedAgents
        hooksAutoInstalled = (try? c.decode(Bool.self, forKey: .hooksAutoInstalled)) ?? d.hooksAutoInstalled
        updateRepo = (try? c.decode(String.self, forKey: .updateRepo)) ?? d.updateRepo
        autoCheckUpdates = (try? c.decode(Bool.self, forKey: .autoCheckUpdates)) ?? d.autoCheckUpdates
        language = (try? c.decode(AppLanguage.self, forKey: .language)) ?? d.language
    }

    public static let reportTokenAccount = "report-token"

    public static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: Paths.config),
              var c = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            var c = AppConfig()
            if let secret = SecretStore.get(reportTokenAccount) { c.reportToken = secret }
            return c
        }
        // Migrate any legacy plain-text reportToken out of config.json into SecretStore (`0600`).
        if !c.reportToken.isEmpty {
            let legacy = c.reportToken
            if SecretStore.set(reportTokenAccount, legacy) {
                var sanitized = c
                sanitized.reportToken = ""
                sanitized.writeJSONOnly()
            }
        } else if let secret = SecretStore.get(reportTokenAccount) {
            c.reportToken = secret
        }
        return c
    }

    public func save() {
        let stored = SecretStore.set(Self.reportTokenAccount, reportToken)
        var toWrite = self
        if stored {
            toWrite.reportToken = ""
        }
        toWrite.writeJSONOnly()
    }

    private func writeJSONOnly() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(self) { try? data.write(to: Paths.config, options: .atomic) }
    }
}
