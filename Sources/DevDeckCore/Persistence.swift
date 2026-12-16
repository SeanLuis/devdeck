import Foundation

public enum AutopilotMode: String, Codable, CaseIterable, Sendable {
    case off, suggest, autoSafe

    public var title: String {
        switch self {
        case .off: return L("Apagado")
        case .suggest: return L("Sugerir")
        case .autoSafe: return L("Aplicar lo seguro")
        }
    }

    public var help: String {
        switch self {
        case .off: return L("La IA solo se usa cuando tú lo pides.")
        case .suggest: return L("Ante una alerta crítica, la IA diagnostica y propone acciones; tú decides.")
        case .autoSafe: return L("Ante una alerta crítica, la IA diagnostica y aplica sola las acciones de riesgo bajo (cerrar Chrome headless, borrar cachés regenerables de proyectos parados).")
        }
    }
}

public enum ReasoningEffort: String, Codable, CaseIterable, Sendable {
    case auto, low, medium, high
    public var title: String {
        switch self {
        case .auto: return L("Automático")
        case .low: return L("Bajo (rápido)")
        case .medium: return L("Medio")
        case .high: return L("Alto (más preciso)")
        }
    }
}

public struct AIConfig: Codable, Hashable, Sendable {
    /// Which engine answers: a local agent CLI (no key) or the OpenAI API.
    public var provider: AIProvider = .claudeCode
    /// False until the user (or first-run detection) picks a provider.
    public var providerChosen = false
    /// Model for the copilot's conversations.
    public var claudeModel: String = "sonnet"
    /// Model for analyses nobody asked for (alerts): the small, fast one by default.
    public var claudeAutoModel: String = "haiku"
    public var codexModel: String = "default"
    public var geminiModel: String = "default"
    public var model: String = "gpt-6-luna"
    public var baseURL: String = "https://api.openai.com/v1"
    /// Legacy: a .env file with OPENAI_API_KEY. Migrated into the app's own key storage on launch.
    public var envFilePath: String?
    public var autopilot: AutopilotMode = .suggest
    public var reasoningEffort: ReasoningEffort = .auto
    public var language: String = "español"
    /// Send (redacted) command lines to the model. Off = only names, sizes and ports.
    public var shareCommandLines = true
    public var autoDiagnoseOnAlerts = true
    public var autoDiagnoseEveryMinutes: Double = 5
    public var maxActions: Int = 6
    /// Models the key can use (filled by "Verificar").
    public var availableModels: [String] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AIConfig()
        provider = (try? c.decodeIfPresent(AIProvider.self, forKey: .provider)) ?? d.provider
        providerChosen = try c.decodeIfPresent(Bool.self, forKey: .providerChosen) ?? false
        claudeModel = try c.decodeIfPresent(String.self, forKey: .claudeModel) ?? d.claudeModel
        claudeAutoModel = try c.decodeIfPresent(String.self, forKey: .claudeAutoModel) ?? d.claudeAutoModel
        codexModel = try c.decodeIfPresent(String.self, forKey: .codexModel) ?? d.codexModel
        geminiModel = try c.decodeIfPresent(String.self, forKey: .geminiModel) ?? d.geminiModel
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? d.baseURL
        envFilePath = try c.decodeIfPresent(String.self, forKey: .envFilePath)
        autopilot = (try? c.decodeIfPresent(AutopilotMode.self, forKey: .autopilot)) ?? d.autopilot
        reasoningEffort = (try? c.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort)) ?? d.reasoningEffort
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? d.language
        shareCommandLines = try c.decodeIfPresent(Bool.self, forKey: .shareCommandLines) ?? d.shareCommandLines
        autoDiagnoseOnAlerts = try c.decodeIfPresent(Bool.self, forKey: .autoDiagnoseOnAlerts) ?? d.autoDiagnoseOnAlerts
        autoDiagnoseEveryMinutes = try c.decodeIfPresent(Double.self, forKey: .autoDiagnoseEveryMinutes) ?? d.autoDiagnoseEveryMinutes
        maxActions = try c.decodeIfPresent(Int.self, forKey: .maxActions) ?? d.maxActions
        availableModels = try c.decodeIfPresent([String].self, forKey: .availableModels) ?? []
    }
}

/// What the menu bar shows: the text beside its icon and the sections of the panel it opens. Each person keeps what
/// is useful to them.
public struct MenuBarConfig: Codable, Hashable, Sendable {
    /// Memory in use beside the icon.
    public var labelMemory = true
    /// How far the agent account in use has gone, beside the icon.
    public var labelAccount = true
    /// RAM, CPU, swap and disk.
    public var system = true
    /// A warning about memory or swap, when there is one.
    public var insight = true
    /// The agent account in use, with a selector to change it.
    public var account = true
    /// What uses the most memory.
    public var consumers = true
    /// Dev servers and their ports.
    public var servers = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MenuBarConfig()
        labelMemory = try c.decodeIfPresent(Bool.self, forKey: .labelMemory) ?? d.labelMemory
        labelAccount = try c.decodeIfPresent(Bool.self, forKey: .labelAccount) ?? d.labelAccount
        system = try c.decodeIfPresent(Bool.self, forKey: .system) ?? d.system
        insight = try c.decodeIfPresent(Bool.self, forKey: .insight) ?? d.insight
        account = try c.decodeIfPresent(Bool.self, forKey: .account) ?? d.account
        consumers = try c.decodeIfPresent(Bool.self, forKey: .consumers) ?? d.consumers
        servers = try c.decodeIfPresent(Bool.self, forKey: .servers) ?? d.servers
    }
}

/// What a notice is about, so the user can choose which kinds may open the island and which may reach macOS.
public enum IslandAlertKind: String, Sendable, CaseIterable {
    /// Memory, CPU, swap, processes that keep growing, dev servers that close, the copilot's diagnosis.
    case system
    /// An agent that waits for an answer, finishes, or asks DevDeck to do something.
    case agents
    /// Switching accounts and windows that reset.
    case accounts
    case budgets
    /// DevDeck itself: new versions, game mode.
    case app
    /// The answer to something the user just did (a port taken when they start a server): always shown.
    case always
}

/// Which kinds of notice one place (the island, or macOS notifications) lets through. One turned off still reaches the history.
public struct IslandAlertsConfig: Codable, Hashable, Sendable {
    public var system = true
    public var agents = true
    public var accounts = true
    public var budgets = true
    public var app = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = IslandAlertsConfig()
        system = try c.decodeIfPresent(Bool.self, forKey: .system) ?? d.system
        agents = try c.decodeIfPresent(Bool.self, forKey: .agents) ?? d.agents
        accounts = try c.decodeIfPresent(Bool.self, forKey: .accounts) ?? d.accounts
        budgets = try c.decodeIfPresent(Bool.self, forKey: .budgets) ?? d.budgets
        app = try c.decodeIfPresent(Bool.self, forKey: .app) ?? d.app
    }

    public func allows(_ kind: IslandAlertKind) -> Bool {
        switch kind {
        case .system: return system
        case .agents: return agents
        case .accounts: return accounts
        case .budgets: return budgets
        case .app: return app
        case .always: return true
        }
    }
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var sampleInterval: Double = 2
    public var historyMinutes: Double = 30
    public var projectRoots: [String] = ProjectDiscovery.defaultRoots
    public var notificationsEnabled = true
    /// Tell when an agent finishes a long turn or stops to ask something.
    public var notifyAgentWaiting = true
    /// Hooks in Claude Code's settings that tell DevDeck at once when a session stops or asks for a permission.
    public var claudeHooks = false
    /// Read the limits of the account in use from Claude Code's status line instead of asking Anthropic.
    public var claudeStatusRelay = true
    /// Let coding agents ask, through DevDeck's MCP server, to free a port or restart a server. Each request needs approval.
    public var agentRequests = true
    /// "Tell me when it resets": account window ("<account id>|<window>") → when it resets (seconds since 1970).
    public var resetNotices: [String: Double] = [:]
    public var menuBar = MenuBarConfig()
    /// Closing DevDeck (its window or ⌘Q) leaves it in the menu bar; only "Quit" in the menu bar panel ends it.
    public var keepInMenuBar = true
    /// Suggest another saved account when the one in use is about to hit its limit (it only suggests).
    public var suggestAccountSwitch = true
    public var accountSwitchPercent: Double = 90
    /// What to do when the account in use is nearly spent and another has room:
    /// "off" | "suggest" (a notice with a button) | "auto" (switch, then tell).
    public var accountSwitchMode = "auto"
    /// Saved accounts (their ids) that are never switched to automatically.
    public var accountSwitchExcluded: [String] = []
    /// Folder → saved account (its id) that the agent's work there belongs to.
    public var folderAccounts: [String: String] = [:]
    public var ai = AIConfig()
    /// "system" | "light" | "dark"
    public var appearance = "system"
    /// Live status pill at the top of the screen.
    public var islandEnabled = true
    /// When the island is on screen: "always" | "auto" (only while something needs attention) | "off".
    public var islandMode = "always"
    /// Which kinds of notice may open the island.
    public var islandAlerts = IslandAlertsConfig()
    /// Which kinds may become a macOS notification. DevDeck's own notices (`app`) are only shown on the island.
    public var systemAlerts = IslandAlertsConfig()
    /// App and agent icons: "color" | "mono" (desaturated) | "symbols" (no logos).
    public var iconStyle = "color"
    public var game = GameSettings()
    /// Look for new versions once a day (it only tells you; installing is always your click).
    public var checkForUpdates = true
    /// A version the user chose not to be told about again.
    public var skippedVersion: String?
    /// Board the island opens on: "system" | "agents" | "accounts" | "copilot".
    public var deckTab = "system"
    /// Global launcher shortcut (Carbon key code + modifiers) and its printable label.
    public var hotKeyCode: Int = 2
    public var hotKeyModifiers: Int = 2304
    public var hotKeyLabel = "⌥⌘D"
    /// Interface language (also the language the copilot answers in).
    public var language: AppLanguage = .system

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        sampleInterval = try c.decodeIfPresent(Double.self, forKey: .sampleInterval) ?? d.sampleInterval
        historyMinutes = try c.decodeIfPresent(Double.self, forKey: .historyMinutes) ?? d.historyMinutes
        projectRoots = try c.decodeIfPresent([String].self, forKey: .projectRoots) ?? d.projectRoots
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? d.notificationsEnabled
        notifyAgentWaiting = try c.decodeIfPresent(Bool.self, forKey: .notifyAgentWaiting) ?? d.notifyAgentWaiting
        claudeHooks = try c.decodeIfPresent(Bool.self, forKey: .claudeHooks) ?? false
        claudeStatusRelay = try c.decodeIfPresent(Bool.self, forKey: .claudeStatusRelay) ?? true
        agentRequests = try c.decodeIfPresent(Bool.self, forKey: .agentRequests) ?? true
        resetNotices = try c.decodeIfPresent([String: Double].self, forKey: .resetNotices) ?? [:]
        menuBar = try c.decodeIfPresent(MenuBarConfig.self, forKey: .menuBar) ?? MenuBarConfig()
        keepInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .keepInMenuBar) ?? true
        suggestAccountSwitch = try c.decodeIfPresent(Bool.self, forKey: .suggestAccountSwitch) ?? d.suggestAccountSwitch
        accountSwitchPercent = try c.decodeIfPresent(Double.self, forKey: .accountSwitchPercent) ?? d.accountSwitchPercent
        accountSwitchMode = try c.decodeIfPresent(String.self, forKey: .accountSwitchMode) ?? (suggestAccountSwitch ? "auto" : "off")
        accountSwitchExcluded = try c.decodeIfPresent([String].self, forKey: .accountSwitchExcluded) ?? []
        folderAccounts = try c.decodeIfPresent([String: String].self, forKey: .folderAccounts) ?? [:]
        ai = try c.decodeIfPresent(AIConfig.self, forKey: .ai) ?? d.ai
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? d.appearance
        islandEnabled = try c.decodeIfPresent(Bool.self, forKey: .islandEnabled) ?? d.islandEnabled
        islandMode = try c.decodeIfPresent(String.self, forKey: .islandMode) ?? (islandEnabled ? "always" : "off")
        islandAlerts = try c.decodeIfPresent(IslandAlertsConfig.self, forKey: .islandAlerts) ?? d.islandAlerts
        systemAlerts = try c.decodeIfPresent(IslandAlertsConfig.self, forKey: .systemAlerts) ?? d.systemAlerts
        deckTab = try c.decodeIfPresent(String.self, forKey: .deckTab) ?? d.deckTab
        iconStyle = try c.decodeIfPresent(String.self, forKey: .iconStyle) ?? d.iconStyle
        checkForUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkForUpdates) ?? d.checkForUpdates
        skippedVersion = try c.decodeIfPresent(String.self, forKey: .skippedVersion)
        game = try c.decodeIfPresent(GameSettings.self, forKey: .game) ?? d.game
        hotKeyCode = try c.decodeIfPresent(Int.self, forKey: .hotKeyCode) ?? d.hotKeyCode
        hotKeyModifiers = try c.decodeIfPresent(Int.self, forKey: .hotKeyModifiers) ?? d.hotKeyModifiers
        hotKeyLabel = try c.decodeIfPresent(String.self, forKey: .hotKeyLabel) ?? d.hotKeyLabel
        language = (try? c.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? d.language
    }
}

/// Small JSON files in ~/Library/Application Support/DevDeck.
public final class JSONStore: @unchecked Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DevDeck", isDirectory: true)
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    public var logsDirectory: URL { directory.appendingPathComponent("logs", isDirectory: true) }

    public func load<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    public func save<T: Encodable>(_ value: T, _ name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    public func remove(_ name: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
}
