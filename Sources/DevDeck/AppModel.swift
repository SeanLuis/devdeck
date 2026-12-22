import AppKit
import DevDeckCore
import Observation
import SwiftUI

struct MetricPoint: Hashable {
    let time: Date
    let memMB: Double
    let cpu: Double
}

struct ManagedRun: Identifiable {
    let id = UUID()
    let recipe: LaunchRecipe
    let logURL: URL
    let started: Date
    let process: Process

    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }
}

struct ChatMessage: Identifiable, Hashable {
    let id = UUID()
    let role: String
    var text: String
    var streaming = false
}

struct CacheReport: Codable {
    var date: Date
    var global: [CacheEntry]
    var projects: [String: [CacheEntry]]
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview, checkup, memory, history, ports, projects, agents, load, caches, xcode, toolkit, rules, copilot, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return L("Resumen")
        case .checkup: return L("Revisión")
        case .memory: return L("Memoria y swap")
        case .history: return L("Historial")
        case .ports: return L("Puertos")
        case .projects: return L("Proyectos")
        case .agents: return L("Agentes de IA")
        case .load: return L("Carga por origen")
        case .caches: return L("Cachés y disco")
        case .xcode: return "Xcode"
        case .toolkit: return L("Herramientas")
        case .rules: return L("Límites y alertas")
        case .copilot: return L("Copiloto IA")
        case .settings: return L("Ajustes")
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.50percent"
        case .checkup: return "stethoscope"
        case .memory: return "memorychip"
        case .history: return "clock.arrow.circlepath"
        case .ports: return "point.3.connected.trianglepath.dotted"
        case .projects: return "folder"
        case .agents: return "cpu"
        case .load: return "flame"
        case .caches: return "internaldrive"
        case .xcode: return "hammer"
        case .toolkit: return "wrench.and.screwdriver"
        case .rules: return "bell.badge"
        case .copilot: return "sparkles"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    // Live state
    var snapshot: Snapshot = .empty
    var system: SystemSample = .empty
    var systemHistory: [SystemSample] = []
    var groupHistory: [String: [MetricPoint]] = [:]
    var hasSample = false
    var swapReport: SwapReport = .empty
    var agentUsage: AgentUsageReport = .empty
    var agentScanning = false
    var accounts: AccountsReport = .empty
    var liveSessions: [LiveAgentSession] = []
    var power: PowerStatus = .unknown
    @ObservationIgnored var powerReadAt: Date = .distantPast
    /// Session id → the last step its agent took.
    var activities: [String: AgentActivity] = [:]
    var switchingAccount: String?
    /// Agent whose login DevDeck is waiting for ("Añadir cuenta").
    var addingAccount: String?
    /// Past sessions of the agents, and the search over what was said in them.
    var sessionLibrary: [SessionEntry] = []
    var sessionHits: [SessionHit]?
    var sessionsLoading = false
    var sessionSearching = false
    var sessionProgress = 0
    var sessionSearchTotal = 0
    @ObservationIgnored var sessionSearchTask: Task<Void, Never>?
    /// Sessions already checked against their folder's account (nil until the first look).
    @ObservationIgnored var folderChecked: Set<String>?
    /// Branches, worktrees and sessions of each project that was opened, by its folder.
    var projectWork: [String: ProjectWork] = [:]
    @ObservationIgnored var projectWorkLoading: String?
    /// Each opened project's `devdeck.json` and whether its services answer.
    var projectManifests: [String: ProjectManifest] = [:]
    var projectHealth: [String: [String: ServiceHealth]] = [:]
    var manifestErrors: [String: String] = [:]
    var digest: DailyDigest?
    var digestLoading = false
    /// What a hook said a session is waiting for, until the session moves on.
    var hookWaiting: [String: String] = [:]
    @ObservationIgnored var hookOffset: UInt64 = 0
    /// Requests from agents already shown to the person.
    @ObservationIgnored var shownRequests: Set<String> = []
    /// When each session was last announced as waiting, so a hook and the periodic look do not both tell.
    @ObservationIgnored var waitAnnounced: [String: Date] = [:]
    /// Codex's limits as Codex itself reports them, and when they were asked.
    @ObservationIgnored var codexLive: CodexPlan?
    @ObservationIgnored var codexAskedAt: Date = .distantPast
    @ObservationIgnored var addingTask: Task<Void, Never>?
    var budgets: [Budget] = []
    var startingProjects: Set<String> = []
    var profiles: [WorkProfile] = []
    @ObservationIgnored var prices = PriceTable()
    @ObservationIgnored var budgetFired: [String: String] = [:]
    @ObservationIgnored var waitTracker = AgentWaitTracker()
    @ObservationIgnored var suggestedSwitches: Set<String> = []
    @ObservationIgnored var lastAutoSwitch: Date = .distantPast
    @ObservationIgnored var lastClaudeTokens: Double = -1
    var availableProviders: [AIProvider] = []
    var notificationStatus = "desconocido"
    var notificationsAllowed = false
    var aiKeyStatus: String?
    var aiVerifying = false

    // Projects & caches
    var discoveredProjects: [ProjectIdentity] = []
    var projectCaches: [String: [CacheEntry]] = [:]
    var globalCaches: [CacheEntry] = []
    var cacheScanProgress: String?
    /// 0…1 while a cache scan runs: global caches first, then one share per project.
    var cacheScanFraction: Double = 0
    var cacheScanDate: Date?
    // Mac checkup: what it found, what is ticked, and where it is going.
    var checkupItems: [CheckupItem] = []
    var checkupSelection: Set<String> = []
    var checkupProgress: String?
    var checkupDate: Date?
    var checkupResult: String?
    /// What "Clean what is ticked" is doing, item by item; kept once finished to show what came back.
    var checkupCleaning: CheckupCleaning?
    /// Which step of the checkup is running (index into CheckupStep.allCases).
    var checkupStep: Int = 0
    /// Docker is installed but not running, so its disk could not be measured.
    var checkupDockerAsleep = false
    // Xcode: simulators, runtimes and the folders it fills. nil until Xcode is found.
    var xcodeInstall: XcodeInstall?
    var xcodeReport: XcodeReport?
    var xcodeScanProgress: String?
    var xcodeAvailable: Bool { xcodeInstall != nil }

    // Rules, alerts, launches
    var rules: [Rule]
    var alerts: [AlertEvent]
    var recipes: [String: [LaunchRecipe]]
    var managedRuns: [ManagedRun] = []
    var busyPids: Set<Int32> = []

    var settings: AppSettings

    // AI
    var diagnosis: AIDiagnosis?
    var diagnosisDate: Date?
    var aiBusy = false
    var aiError: String?
    var chat: [ChatMessage] = []
    var autopilotLog: [String] = []
    var actionResults: [String: String] = [:]

    // UI
    var toast: String?
    var selectedSection: SidebarSection? = .overview
    var selectedProjectRoot: String?
    var paletteToken = UUID()
    var conversation: [AgentItem] = []
    var history: [StoredConversation] = []
    var recipeRuns: [String: RecipeRun] = [:]
    var storageBytes: UInt64 = 0
    @ObservationIgnored var conversationID: UUID?
    var islandAlert: IslandAlert?
    /// The island's boards are open (pinned by a click).
    var deckOpen = false
    var deckTab = "system"
    /// Number of conversation blocks when the user dismissed the copilot from the island; it comes back when there is something new.
    var copilotDismissedAt: Int?
    /// The launcher should open straight on the conversation (set by the island).
    var paletteWantsChat = false
    /// The floating launcher is on screen (its view does no work while hidden).
    var paletteVisible = false
    @ObservationIgnored var tickCount = 0
    var swapRelieving = false
    // Timeline: the last hours in memory, a week on disk.
    var timeline: [TimelinePoint] = []
    var leaks: [MemoryLeak] = []
    @ObservationIgnored var announcedLeaks: Set<String> = []
    @ObservationIgnored lazy var timelineStore = TimelineStore(directory: store.directory.appendingPathComponent("timeline", isDirectory: true))
    // Game mode
    var gameMode = false
    /// Name of the game that turned it on (nil when the user did).
    var gameStartedBy: String?
    var gamePausedGroups: [String] = []
    @ObservationIgnored var pausedProcesses: [PausedProcess] = []
    @ObservationIgnored var gameSuggestion: DetectedGame?
    @ObservationIgnored var declinedGames: Set<String> = []
    // Updates
    var availableUpdate: AppRelease?
    var showUpdate = false
    var updateChecking = false
    var updateInstalling = false
    /// What the update is doing now ("Descargando…"), shown next to the spinner.
    var updateStage: String?
    var updateError: String?
    var lastUpdateCheck: Date?
    /// Changes whenever something asks the launcher (floating or embedded) to show the conversation.
    var chatToken = UUID()
    @ObservationIgnored var chatRequested = Date.distantPast

    /// Shows the current conversation in the copilot, wherever it is open.
    func showConversation() {
        chatRequested = Date()
        chatToken = UUID()
    }
    var notchWidth: CGFloat = 0
    var notchHeight: CGFloat = 0
    @ObservationIgnored var islandTask: Task<Void, Never>?
    var agentRunning = false
    @ObservationIgnored var agentTask: Task<Void, Never>?

    @ObservationIgnored let sampler = Sampler()
    @ObservationIgnored let usageScanner = AgentUsageScanner()
    /// DevDeck's own account store (nil in the demo: it must never read a real login).
    @ObservationIgnored var vault: AccountVault?
    @ObservationIgnored var accountUsage = AccountUsageService(directory: nil)
    @ObservationIgnored let store: JSONStore
    @ObservationIgnored let ruleEngine = RuleEngine()
    @ObservationIgnored var loginEnv: [String: String] = ProcessInfo.processInfo.environment
    @ObservationIgnored var tasks: [Task<Void, Never>] = []
    @ObservationIgnored var lastAutoAI: Date = .distantPast
    @ObservationIgnored var dockerPath: String?
    @ObservationIgnored var capturedRoots: Set<Int32> = []
    /// Dev servers seen alive (root pid → what and where), to notice when one disappears.
    @ObservationIgnored var knownServices: [Int32: (label: String, project: String, since: Date)] = [:]
    /// Pids DevDeck itself is stopping: their exit is expected and needs no alert.
    @ObservationIgnored var expectedExits: Set<Int32> = []
    @ObservationIgnored var toastTask: Task<Void, Never>?
    @ObservationIgnored let headless: Bool
    /// Runs on a made-up machine (for screenshots): nothing is sampled and nothing is written to the real data folder.
    @ObservationIgnored let demo: Bool

    init(headless: Bool = false, demo: Bool = false) {
        self.headless = headless
        self.demo = demo
        store = demo ? JSONStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("devdeck-demo-\(UUID().uuidString)", isDirectory: true)) : JSONStore()
        let loaded = store.load("settings.json", as: AppSettings.self) ?? AppSettings()
        settings = loaded
        deckTab = loaded.deckTab
        if !demo { OwnUsage.shared.use(directory: store.directory) }
        L10n.language = loaded.language
        rules = store.load("rules.json", as: [Rule].self) ?? Rule.defaults
        alerts = store.load("alerts.json", as: [AlertEvent].self) ?? []
        recipes = (store.load("recipes.json", as: [String: [LaunchRecipe]].self) ?? [:]).mapValues(LaunchRecipe.cleaned).filter { !$0.value.isEmpty }
        // New default rules (e.g. swap) for people with an older rules.json.
        for rule in Rule.defaults where !rules.contains(where: { $0.metric == rule.metric && $0.targetGroupID == nil }) {
            rules.append(rule)
        }
        // The key used to come from a .env file path; now it lives in the app (paste once and forget).
        if AIKeyProvider.storedKey(store: store) == nil, let path = settings.ai.envFilePath,
           let key = AIKeyProvider.readEnvFile(path, variable: "OPENAI_API_KEY") {
            try? AIKeyProvider.store(key: key, store: store)
        }
        settings.ai.envFilePath = nil
        history = store.load("conversations.json", as: [StoredConversation].self) ?? []
        budgets = store.load("budgets.json", as: [Budget].self) ?? []
        profiles = store.load("profiles.json", as: [WorkProfile].self) ?? []
        if !demo {
            prices = PriceTable.load(directory: store.directory)
            vault = AccountVault(directory: store.directory)
            accountUsage = AccountUsageService(directory: store.directory)
        }
        budgetFired = store.load("budget-state.json", as: [String: String].self) ?? [:]
        if let report = store.load("caches.json", as: CacheReport.self) {
            projectCaches = report.projects
            globalCaches = report.global
            cacheScanDate = report.date
        }
        if let report = store.load("xcode.json", as: XcodeReport.self) {
            xcodeReport = report
            xcodeInstall = report.install
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard tasks.isEmpty else { return }
        if demo { applyDemo(); return }
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                // Game mode leaves the CPU to the game: sample every 10 s.
                let interval = self.gameMode && self.settings.game.lowPower ? max(10, self.settings.sampleInterval) : max(1, self.settings.sampleInterval)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        })
        tasks.append(Task { [weak self] in
            let env = await LoginEnvironment.load()
            guard let self else { return }
            self.loginEnv = env
            self.dockerPath = DockerProbe.dockerBinary(env: env)
            self.refreshProviders()
            Task { [weak self] in
                guard let self else { return }
                self.xcodeInstall = await XcodeProbe.detect(env: env)
                if self.xcodeInstall == nil { self.xcodeReport = nil; self.store.remove("xcode.json") }
                else { await self.refreshXcode(onlyIfStale: true) }
            }
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refreshAgentUsage()
                    try? await Task.sleep(nanoseconds: 90_000_000_000)
                }
            }
            Task { [weak self] in
                // Hooks, when the user turned them on: what Claude Code says is heard within a second.
                guard let self, !self.demo else { return }
                ClaudeHooks.trim(directory: self.store.directory)
                self.hookOffset = ClaudeHooks.read(directory: self.store.directory, from: 0).offset
                self.repairClaudeHooks()
                self.repairClaudeStatusRelay()
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if self.settings.claudeHooks { await self.readHookEvents() }
                    self.checkAgentRequests()
                }
            }
            Task { [weak self] in
                // Cheap (a few small files): often enough to tell when an agent stops and waits.
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    guard let self else { return }
                    if !(self.gameMode && self.settings.game.lowPower) { await self.refreshLiveSessions() }
                }
            }
            while !Task.isCancelled {
                await self.refreshDocker()
                await self.refreshXcodeSimulators()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        })
        if !headless { refreshNotificationStatus(); loadRecentTimeline() }
        // If DevDeck quit while something was paused, let it continue.
        if !headless, !(store.load("paused.json", as: [PausedProcess].self) ?? []).isEmpty { resumePaused() }
        if !headless {
            tasks.append(Task { [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                while !Task.isCancelled {
                    if let self, self.settings.checkForUpdates { await self.checkForUpdates() }
                    try? await Task.sleep(nanoseconds: 24 * 3600 * 1_000_000_000)
                }
            })
        }
        tasks.append(Task { [weak self] in
            await self?.discoverProjects()
            await self?.scanCaches(onlyIfStale: true)
            while !Task.isCancelled {
                await self?.remindMergedWorktrees()
                try? await Task.sleep(nanoseconds: 24 * 3600 * 1_000_000_000)
            }
        })
    }

    private func applyDemo() {
        let data = DemoData.make()
        snapshot = data.snapshot
        system = data.system
        systemHistory = data.history
        hasSample = true
        for group in data.snapshot.groups {
            groupHistory[group.id] = data.history.suffix(240).enumerated().map { index, sample in
                MetricPoint(time: sample.time, memMB: Fmt.mb(group.memoryBytes) * (0.93 + 0.07 * sin(Double(index) / 17 + Double(group.name.count))), cpu: group.cpuPercent)
            }
        }
        swapReport = SwapAnalyzer.analyze(history: systemHistory, snapshot: snapshot)
        timeline = data.timeline
        leaks = TimelineAnalysis.leaks(Array(data.timeline.suffix(180)))
        agentUsage = data.usage
        accounts = data.accounts
        liveSessions = data.liveSessions
        power.batteryPercent = 68; power.onAC = false; power.minutesLeft = 214; power.thermalLevel = 1
        profiles = [WorkProfile(name: "Storefront", projects: data.snapshot.groups.compactMap { $0.kind == .project ? $0.projectRoot : nil }.prefix(2).map { $0 }),
                    WorkProfile(name: "Docs", projects: data.projects.suffix(2).map(\.root))]
        activities = ["demo-a": AgentActivity(tool: "Bash", detail: "Run the checkout test suite", at: Date()),
                      "demo-b": AgentActivity(tool: nil, detail: "The export now streams rows instead of loading them all.", at: Date().addingTimeInterval(-1300))]
        budgets = [Budget(kind: .project, target: data.usage.byProject(limit: 1).first?.project ?? "", period: .week, limit: 400_000_000),
                   Budget(kind: .agent, target: "Codex", period: .day, limit: 10_000_000),
                   Budget(kind: .account, target: "alex@example.net", period: .week, limit: 75)]
        discoveredProjects = data.projects
        projectCaches = data.projectCaches
        globalCaches = data.globalCaches
        cacheScanDate = Date().addingTimeInterval(-1800)
        xcodeReport = XcodeProbe.demoReport()
        xcodeInstall = xcodeReport?.install
        alerts = data.alerts
        availableProviders = AIProvider.allCases
        settings.ai.provider = .claudeCode
        notificationStatus = L("permitidas")
        notificationsAllowed = true
    }

    func tick() async {
        let (snap, sys) = await sampler.sample()
        snapshot = snap
        system = sys
        hasSample = true
        if sys.time.timeIntervalSince(powerReadAt) >= 20 {
            powerReadAt = sys.time
            let status = PowerStatus.read()
            if status != power { power = status }
        }

        let cutoff = sys.time.addingTimeInterval(-settings.historyMinutes * 60)
        systemHistory.append(sys)
        if let first = systemHistory.first, first.time < cutoff { systemHistory.removeAll { $0.time < cutoff } }
        for g in snap.groups where g.memoryBytes > 30_000_000 || g.kind == .project {
            groupHistory[g.id, default: []].append(MetricPoint(time: sys.time, memMB: Fmt.mb(g.memoryBytes), cpu: g.cpuPercent))
        }
        for key in Array(groupHistory.keys) {
            guard var points = groupHistory[key], let first = points.first, first.time < cutoff else { continue }
            points.removeAll { $0.time < cutoff }
            groupHistory[key] = points.isEmpty ? nil : points
        }

        swapReport = SwapAnalyzer.analyze(history: systemHistory, snapshot: snap)
        tickCount += 1
        recordTimeline()
        if !headless {
            // Looking for a game means asking the system for every running app: every few samples is plenty.
            if gameMode || tickCount % 5 == 1 { updateGameDetection() }
            IslandController.shared.update(model: self)
        }
        // The agents panel shows who is busy right now: keep it fresh while it is on screen.
        if selectedSection == .agents { Task { await self.refreshLiveSessions() } }
        captureNewServices(snap)
        for firing in ruleEngine.evaluate(rules: rules, snapshot: snap, system: sys, swap: swapReport, power: power) {
            handle(firing)
        }
    }

    /// Remember how every dev server was started, so it can be relaunched even after it dies.
    private func captureNewServices(_ snap: Snapshot) {
        let live = Set(snap.groups.flatMap { $0.services.map(\.rootPid) })
        capturedRoots.formIntersection(live)
        reportVanishedServices(live: live)
        for group in snap.groups where group.kind == .project {
            // Only real servers (something listening on a port): one-off commands such as a build, tsc or tail end by themselves.
            for service in group.services where knownServices[service.rootPid] == nil && !service.ports.isEmpty {
                knownServices[service.rootPid] = (service.label, group.name, Date())
            }
        }
        for group in snap.groups where group.kind == .project {
            // Only real servers, once they listen: agents' git, gh and tail calls are not something to start again.
            for service in group.services where !capturedRoots.contains(service.rootPid) && !service.ports.isEmpty {
                capturedRoots.insert(service.rootPid)
                Task { await self.captureRecipe(service: service, group: group) }
            }
        }
    }

    /// A dev server that ends without DevDeck stopping it gets an alert: nothing should close a project silently.
    private func reportVanishedServices(live: Set<Int32>) {
        for (pid, info) in knownServices where !live.contains(pid) {
            knownServices[pid] = nil
            // Still running but no longer a "service" (e.g. it stopped listening): not a shutdown.
            if snapshot.processes[pid] != nil { continue }
            if expectedExits.remove(pid) != nil || Date().timeIntervalSince(info.since) < 60 { continue }
            let cause = Self.watchdogKill(within: 90)
            let message = cause.map { L("%@ (%@) se cerró. Lo cerró el vigilante de RAM: %@", info.label, info.project, $0) }
                ?? L("%@ (%@) se cerró y no fue DevDeck. Puedes volver a arrancarlo desde Proyectos.", info.label, info.project)
            pushAlert(AlertEvent(title: L("Servidor cerrado"), message: message, severity: cause == nil ? .info : .warning))
            notify(.system, title: L("Servidor cerrado"), body: message, severity: cause == nil ? .info : .warning)
        }
        expectedExits.formIntersection(Set(snapshot.processes.keys))
    }

    /// What the separate RAM watchdog script (~/ram-watchdog.log) killed in the last seconds, if anything.
    static func watchdogKill(within seconds: TimeInterval) -> String? {
        let path = NSHomeDirectory() + "/ram-watchdog.log"
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 4096 ? size - 4096 : 0)
        let tail = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        for line in tail.split(separator: "\n").reversed() where line.contains(" killed ") {
            guard line.count > 19, let date = format.date(from: String(line.prefix(19))) else { continue }
            return Date().timeIntervalSince(date) <= seconds ? String(line.dropFirst(20)) : nil
        }
        return nil
    }

    @discardableResult
    func captureRecipe(service: ServiceInfo, group: ProcessGroup) async -> LaunchRecipe? {
        guard let ctx = await sampler.launchContext(of: service.rootPid), !ctx.args.isEmpty else { return nil }
        let root = group.projectRoot ?? service.cwd ?? NSHomeDirectory()
        let recipe = LaunchRecipe(projectRoot: root, cwd: service.cwd ?? root, argv: ProcessControl.normalizedArgv(ctx.args),
                                  env: ctx.env, label: service.label, ports: service.ports).typed()
        remember(recipe)
        return recipe
    }

    func refreshDocker() async {
        guard let docker = dockerPath, snapshot.group(Classifier.dockerID) != nil else {
            await sampler.setContainers([])
            return
        }
        let list = await DockerProbe.containers(docker: docker, env: loginEnv) ?? []
        await sampler.setContainers(list)
    }

    func discoverProjects() async {
        let roots = settings.projectRoots
        discoveredProjects = await Task.detached(priority: .utility) { ProjectDiscovery.scan(roots: roots) }.value
    }

    // MARK: - Derived

    var runningProjectRoots: Set<String> {
        Set(snapshot.groups.compactMap { $0.kind == .project ? $0.projectRoot : nil })
    }

    var projectsList: [ProjectIdentity] {
        var seen = Set<String>()
        var list: [ProjectIdentity] = []
        let parents = Dictionary(discoveredProjects.compactMap { p in p.parent.map { (p.root, $0) } }, uniquingKeysWith: { a, _ in a })
        for g in snapshot.groups where g.kind == .project {
            if let root = g.projectRoot, seen.insert(root).inserted {
                list.append(ProjectIdentity(root: root, name: g.name, parent: parents[root] ?? ProjectIdentity.named(root: root).parent))
            }
        }
        for p in discoveredProjects where seen.insert(p.root).inserted { list.append(p) }
        return list
    }

    var allProjectCaches: [CacheEntry] { projectCaches.values.flatMap { $0 } }

    var devPorts: [PortBinding] {
        snapshot.ports.filter { $0.groupKind == .project || $0.container != nil || ($0.groupKind == .other && $0.framework != nil) }
    }

    func history(for id: String, minutes: Double) -> [MetricPoint] {
        let cutoff = Date().addingTimeInterval(-minutes * 60)
        return (groupHistory[id] ?? []).filter { $0.time >= cutoff }
    }

    func memoryTrends() -> [String: Double] {
        let cutoff = Date().addingTimeInterval(-600)
        var out: [String: Double] = [:]
        for (id, points) in groupHistory {
            guard let last = points.last, let past = points.first(where: { $0.time >= cutoff }) else { continue }
            out[id] = last.memMB - past.memMB
        }
        return out
    }

    /// Running services that may be using a cache. Deliberately conservative: a service counts if any of its
    /// processes works inside the cache's folder *or in a parent of it* (e.g. `pnpm --filter` / `turbo` from the repo
    /// root), across every group (nested repos), and dependencies count for every service of their project.
    /// Processes whose program lives inside the cache (an MCP server `uvx` unpacked there, a browser Playwright runs…),
    /// named for the person: "colab-mcp, mcp-email-server". nil when none.
    func processesRunning(from entry: CacheEntry) -> String? {
        let prefix = entry.path.hasSuffix("/") ? entry.path : entry.path + "/"
        // The program's own path, or how it was started: `uvx` starts the Python of an environment in the cache
        // through a link, so the resolved executable is outside it but argv[0] and the script are inside.
        let users = snapshot.processes.values.filter { p in
            p.executablePath.hasPrefix(prefix) || p.args.prefix(2).contains { $0.hasPrefix(prefix) }
        }
        guard !users.isEmpty else { return nil }
        let names = users.map { p -> String in
            // A Python or Node interpreter: the script it runs says more than "python".
            let script = p.args.dropFirst().first { !$0.hasPrefix("-") }
            return ((script ?? p.executablePath) as NSString).lastPathComponent
        }
        var seen = Set<String>()
        let unique = names.filter { seen.insert($0).inserted }
        return unique.prefix(3).joined(separator: ", ") + (unique.count > 3 ? " +\(unique.count - 3)" : "")
    }

    func services(using entry: CacheEntry) -> [(ProcessGroup, ServiceInfo)] {
        let base = (entry.path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        let isDependency = entry.kind == .dependencies || entry.kind == .virtualEnv
        func overlaps(_ dir: String) -> Bool {
            guard dir != "/", dir != home else { return false }
            return dir == base || dir.hasPrefix(base + "/") || base.hasPrefix(dir + "/")
        }
        var result: [(ProcessGroup, ServiceInfo)] = []
        for group in snapshot.groups where !group.services.isEmpty {
            let sameProject = entry.projectRoot != nil && group.projectRoot == entry.projectRoot
            for service in group.services {
                let dirs = service.dirs + [service.appDir, service.cwd].compactMap { $0 }
                if (isDependency && sameProject) || dirs.contains(where: overlaps) { result.append((group, service)) }
            }
        }
        return result
    }

    func cacheEntry(path: String) -> CacheEntry? {
        let full = unredact(path)
        return allProjectCaches.first { $0.path == full } ?? globalCaches.first { $0.path == full }
    }

    // MARK: - Alerts

    private func handle(_ firing: RuleFiring) {
        var event = AlertEvent(title: firing.rule.name, message: firing.message, severity: firing.severity, groupID: firing.groupID)
        let group = firing.groupID.flatMap { snapshot.group($0) }
        switch firing.rule.action {
        case .notify:
            break
        case .killGroup:
            if let group, group.killable {
                event.actionTaken = L("Cerrado %@", group.name)
                Task { await self.kill(group: group) }
            }
        case .restartServices:
            if let group, !group.services.isEmpty {
                event.actionTaken = L("Reiniciando %@ servicio(s) de %@", "\(group.services.count)", group.name)
                Task { for s in group.services { await self.restart(service: s, in: group) } }
            }
        case .askAI:
            event.actionTaken = settings.ai.autopilot == .off ? nil : L("Diagnóstico IA en curso")
        }
        pushAlert(event)
        // Not only a notice: a recommendation with a way to act on it.
        let quiet = gameMode && settings.game.quietAlerts && firing.severity != .critical
        if !headless, !quiet, firing.severity != .info, aiReady {
            let question = L("Saltó la alerta “%@”: %@. ¿Qué la causa y qué me recomiendas hacer?", L(firing.rule.name), firing.message)
            presentAlert(.system, title: L(firing.rule.name), body: firing.message + (event.actionTaken.map { " — \($0)" } ?? ""), severity: firing.severity,
                         actionLabel: L("Ver qué hacer"), seconds: 20,
                         action: { [weak self] in
                             guard let self else { return }
                             self.startAgent(question)
                             self.deckTab = DeckTab.copilot.rawValue
                             self.deckOpen = true
                         })
            if Notifier.shared.systemAllowed { notify(.system, title: firing.rule.name, body: firing.message, severity: firing.severity, alsoOnIsland: true) }
        } else {
            notify(.system, title: firing.rule.name, body: firing.message + (event.actionTaken.map { " — \($0)" } ?? ""), severity: firing.severity)
        }

        let wantsAI = firing.rule.action == .askAI || (firing.severity == .critical && settings.ai.autoDiagnoseOnAlerts)
        if wantsAI, settings.ai.autopilot != .off, Date().timeIntervalSince(lastAutoAI) > settings.ai.autoDiagnoseEveryMinutes * 60 {
            lastAutoAI = Date()
            Task { await self.diagnose(focus: "Se disparó la alerta '\(firing.rule.name)': \(firing.message). ¿Qué la causa y qué hago?", automatic: true) }
        }
    }

    func pushAlert(_ event: AlertEvent) {
        alerts.insert(event, at: 0)
        if alerts.count > 300 { alerts.removeLast(alerts.count - 300) }
        store.save(alerts, "alerts.json")
    }

    func clearAlerts() {
        alerts.removeAll()
        store.save(alerts, "alerts.json")
    }

    /// `kind` is what it is about: the user chooses in Settings → Notifications which kinds may reach macOS.
    /// One kept out of macOS goes to the island (if it may open it), unless the caller already shows it there: `alsoOnIsland`.
    func notify(_ kind: IslandAlertKind, title: String, body: String, severity: AlertSeverity = .warning, force: Bool = false, alsoOnIsland: Bool = false) {
        guard !headless, settings.notificationsEnabled || force else { return }
        if gameMode && settings.game.quietAlerts && severity != .critical && !force { return }
        if Notifier.shared.systemAllowed, !settings.systemAlerts.allows(kind) {
            if !alsoOnIsland { presentAlert(kind, title: title, body: body, severity: severity) }
            return
        }
        Notifier.shared.post(kind, title: title, body: body, severity: severity)
    }

    /// In-app alert: shown on the island (or a corner banner if the island is off).
    /// `actionLabel` + `action` turn it into a recommendation the user can accept right there.
    /// `kind` is what it is about: the user chooses in Settings → Notifications which kinds may open the island.
    func presentAlert(_ kind: IslandAlertKind, title: String, body: String, severity: AlertSeverity, actionLabel: String? = nil, seconds: Double = 7,
                      action: (() -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        guard settings.islandAlerts.allows(kind) else { return }
        // Game mode: only what is critical interrupts.
        if gameMode && settings.game.quietAlerts && severity != .critical { return }
        guard settings.islandMode != "off" || actionLabel != nil else {
            BannerCenter.shared.show(title: title, body: body, severity: severity) { Notifier.shared.onOpen?(.rules) }
            return
        }
        islandAlert = IslandAlert(title: title, message: body, severity: severity, actionLabel: actionLabel, action: action, onDismiss: onDismiss)
        IslandController.shared.update(model: self)
        islandTask?.cancel()
        islandTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled, let self {
                self.islandAlert = nil
                IslandController.shared.update(model: self)
            }
        }
    }

    func applyHotKey() {
        HotKey.set(keyCode: UInt32(settings.hotKeyCode), modifiers: UInt32(settings.hotKeyModifiers)) { PaletteController.shared.toggle() }
    }

    func refreshNotificationStatus() {
        Notifier.shared.currentStatus { [weak self] label, allowed in
            self?.notificationStatus = label
            self?.notificationsAllowed = allowed
        }
    }

    func show(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    // MARK: - Process actions

    /// Kills only PIDs that still are the same processes we saw (start time matches), so reused PIDs are safe.
    @discardableResult
    func terminateVerified(_ pids: [Int32], grace: TimeInterval = 4) async -> (graceful: Int, forced: Int) {
        expectedExits.formUnion(pids)
        var expected: [Int32: Date] = [:]
        for pid in pids { if let p = snapshot.processes[pid] { expected[pid] = p.startTime } }
        return await ProcessControl.terminate(pids, expectedStarts: expected, grace: grace)
    }

    func kill(group: ProcessGroup) async {
        guard group.killable else { return }
        show(L("Cerrando %@…", group.name))
        let apps = NSWorkspace.shared.runningApplications.filter { group.pids.contains($0.processIdentifier) }
        for app in apps { app.terminate() }
        if !apps.isEmpty { try? await Task.sleep(nanoseconds: 2_500_000_000) }
        for service in group.services { await captureRecipe(service: service, group: group) }
        let remaining = group.pids.filter { Darwin.kill($0, 0) == 0 }
        let result = await terminateVerified(remaining)
        show(L("Cerrado %@ — %@ procesos", group.name, "\(group.pids.count)") + (result.forced > 0 ? L(" (%@ forzados)", "\(result.forced)") : ""))
        pushAlert(AlertEvent(title: L("Cerrado manualmente"), message: group.name, severity: .info, groupID: group.id))
    }

    /// Asks the apps of a group to quit the way ⌘Q does: each can ask to save first, and nothing is forced.
    /// Returns how many apps were asked and how many are still open after `wait` seconds (one asking to save, say).
    func quitApps(of group: ProcessGroup, wait: TimeInterval = 6) async -> (asked: Int, stillOpen: Int) {
        let apps = NSWorkspace.shared.runningApplications.filter { group.pids.contains($0.processIdentifier) && $0.processIdentifier != getpid() }
        guard !apps.isEmpty else { return (0, 0) }
        show(L("Pidiendo a %@ que se cierre…", group.name))
        for app in apps { app.terminate() }
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline, apps.contains(where: { !$0.isTerminated }) { try? await Task.sleep(nanoseconds: 300_000_000) }
        let open = apps.filter { !$0.isTerminated }.count
        if open == 0 { pushAlert(AlertEvent(title: L("Cerrado manualmente"), message: group.name, severity: .info, groupID: group.id)) }
        return (apps.count, open)
    }

    func kill(pid: Int32) async {
        busyPids.insert(pid)
        defer { busyPids.remove(pid) }
        await terminateVerified([pid])
        show(L("Proceso %@ terminado", "\(pid)"))
    }

    func stop(service: ServiceInfo, in group: ProcessGroup) async {
        busyPids.insert(service.rootPid)
        defer { busyPids.remove(service.rootPid) }
        await captureRecipe(service: service, group: group)
        show(L("Deteniendo %@…", service.label))
        await terminateVerified(service.pids)
        show(L("Detenido %@. Puedes volver a arrancarlo desde el proyecto.", service.label))
    }

    func restart(service: ServiceInfo, in group: ProcessGroup, cleaning cachePaths: [String] = []) async {
        guard !busyPids.contains(service.rootPid) else { return }
        busyPids.insert(service.rootPid)
        defer { busyPids.remove(service.rootPid) }
        guard let recipe = await captureRecipe(service: service, group: group) else {
            show(L("No pude leer el comando de %@", service.label))
            return
        }
        show(L("Deteniendo %@…", service.label))
        await terminateVerified(service.pids)
        // Gradle and Spring take a while to let go of the port; if it is still held, Start asks before closing anything.
        await ProcessControl.waitUntilFree(ports: service.ports, timeout: 20)
        if !cachePaths.isEmpty {
            show(L("Limpiando caché…"))
            let failures = await deletePaths(cachePaths)
            if !failures.isEmpty { pushAlert(AlertEvent(title: L("Limpieza incompleta"), message: failures.joined(separator: "; "), severity: .warning)) }
        }
        launch(recipe)
    }

    /// Stops every service that uses the cache, deletes it, and starts them again with the same command and env.
    func cleanAndRestart(_ entry: CacheEntry) async {
        let affected = services(using: entry)
        var recipesToRun: [LaunchRecipe] = []
        for (group, service) in affected {
            guard let r = await captureRecipe(service: service, group: group) else {
                show(L("No pude leer el comando de %@; no toco nada para no dejarlo apagado.", service.label))
                return
            }
            recipesToRun.append(r)
        }
        show(L("Deteniendo %@ servicio(s)…", "\(affected.count)"))
        await terminateVerified(affected.flatMap { $0.1.pids })
        await ProcessControl.waitUntilFree(ports: affected.flatMap { $0.1.ports })
        let failures = await deletePaths([entry.path])
        for r in recipesToRun { launch(r) }
        if failures.isEmpty {
            show(L("Limpio %@ (%@) y reiniciado", L(entry.label), Fmt.bytes(entry.sizeBytes)))
        } else {
            show(L("Reiniciado, pero no se pudo borrar todo: %@", failures.joined(separator: "; ")))
        }
    }

    /// Deletes paths and returns error messages for the ones that failed (those stay listed).
    private func deletePaths(_ paths: [String]) async -> [String] {
        let failures: [String] = await Task.detached(priority: .userInitiated) {
            var errors: [String] = []
            for p in paths {
                do { try FileManager.default.removeItem(atPath: p) }
                catch { errors.append("\((p as NSString).lastPathComponent): \(error.localizedDescription)") }
            }
            return errors
        }.value
        for p in paths where !FileManager.default.fileExists(atPath: p) {
            for key in Array(projectCaches.keys) { projectCaches[key]?.removeAll { $0.path == p } }
        }
        saveCacheReport()
        return failures
    }

    /// Starts a remembered or declared command. When its port is taken, it does not start blind: if the same command
    /// already runs it says so, and otherwise it offers to close whatever holds the port first.
    func launch(_ recipe: LaunchRecipe) {
        let holders = recipe.ports.compactMap { port in snapshot.ports.first { $0.port == port } }
        guard let holder = holders.first else { start(recipe); return }
        if let root = holder.serviceRootPid, let found = snapshot.service(rootPid: root),
           ProjectStart.isRunning(recipe, services: [found.1], boundPorts: []) {
            show(L("%@ ya está corriendo", recipe.label))
            return
        }
        guard holder.groupKind != .system, holder.container == nil else {
            show(L("El puerto :%d lo usa %@; DevDeck no lo toca.", Int(holder.port), holder.container ?? holder.processName))
            return
        }
        let title = L("El puerto :%d está ocupado", Int(holder.port))
        let body = L("Lo usa %@ (%@). ¿Lo cierro y arranco %@?", holder.processName, holder.groupName, recipe.label)
        presentAlert(.always, title: title, body: body, severity: .warning, actionLabel: L("Liberar y arrancar"), seconds: 30) { [weak self] in
            Task { await self?.freeAndLaunch(recipe, holders: holders) }
        }
    }

    /// Closes what holds the recipe's ports (the whole server it belongs to), waits for them to be free, then starts it.
    func freeAndLaunch(_ recipe: LaunchRecipe, holders: [PortBinding]) async {
        for holder in holders {
            if let root = holder.serviceRootPid, let found = snapshot.service(rootPid: root) {
                await captureRecipe(service: found.1, group: found.0)
                await terminateVerified(found.1.pids)
            } else {
                await terminateVerified([holder.pid])
            }
        }
        guard await ProcessControl.waitUntilFree(ports: recipe.ports, timeout: 20) else {
            show(L("El puerto sigue ocupado; no arranco %@ para no chocar.", recipe.label))
            return
        }
        start(recipe)
    }

    private func start(_ recipe: LaunchRecipe) {
        do {
            let (process, log) = try ProcessControl.launch(recipe, logDirectory: store.logsDirectory, fallbackEnv: loginEnv)
            managedRuns.insert(ManagedRun(recipe: recipe, logURL: log, started: Date(), process: process), at: 0)
            remember(recipe)
            show(L("Arrancado: %@", recipe.label))
        } catch {
            show(L("No se pudo arrancar %@: %@", recipe.label, error.localizedDescription))
        }
    }

    func startPlan(root: String) -> ProjectStartPlan {
        let services = snapshot.groups.first { $0.projectRoot == root }?.services ?? []
        // What the project declares is the plan; without a manifest, the commands DevDeck remembers are.
        let declared = projectManifests[root]?.recipes(root: root) ?? []
        return ProjectStart.plan(root: root, recipes: declared.isEmpty ? recipes[root] ?? [] : declared, services: services, boundPorts: Set(snapshot.ports.map(\.port)),
                                 containers: snapshot.containers, dockerAvailable: dockerPath != nil)
    }

    /// Brings up everything the project needs: its containers first (databases), then every remembered command that is not running.
    func startProject(root: String) async {
        let plan = startPlan(root: root)
        guard !plan.isEmpty, !startingProjects.contains(root) else { return }
        startingProjects.insert(root)
        defer { startingProjects.remove(root) }
        var failures: [String] = []
        if let file = plan.composeFile, let docker = dockerPath {
            show(L("Levantando los contenedores…"))
            let result = await Shell.run(docker, ["compose", "-f", file, "up", "-d"], cwd: root, env: loginEnv, timeout: 180)
            if !result.ok { failures.append("docker compose: " + String(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(140))) }
            await refreshDocker()
        }
        var started = 0
        for recipe in plan.recipes.reversed() {
            do {
                let (process, log) = try ProcessControl.launch(recipe, logDirectory: store.logsDirectory, fallbackEnv: loginEnv)
                managedRuns.insert(ManagedRun(recipe: recipe, logURL: log, started: Date(), process: process), at: 0)
                started += 1
            } catch {
                failures.append("\(recipe.label): \(error.localizedDescription)")
            }
        }
        let name = (root as NSString).lastPathComponent
        if failures.isEmpty {
            show(L("%@ arrancado: %d comandos", name, started) + (plan.composeFile != nil ? " + Docker" : ""))
        } else {
            show(L("%@ arrancó a medias: %@", name, failures.joined(separator: "; ")))
            pushAlert(AlertEvent(title: L("Arranque incompleto"), message: name + " — " + failures.joined(separator: "; "), severity: .warning))
        }
    }

    // MARK: - Work profiles

    func profilePlan(_ profile: WorkProfile) -> WorkProfilePlan {
        WorkProfiles.plan(profile, running: runningProjectRoots, headlessRunning: snapshot.group(Classifier.headlessID) != nil)
    }

    /// Saves what is running now as a profile (or replaces the one with the same name).
    func saveProfile(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let roots = runningProjectRoots.sorted()
        if let index = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            profiles[index].projects = roots
        } else {
            profiles.append(WorkProfile(name: trimmed, projects: roots))
        }
        store.save(profiles, "profiles.json")
        show(L("Perfil “%@” guardado con %d proyectos", trimmed, roots.count))
    }

    func updateProfile(_ profile: WorkProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
        store.save(profiles, "profiles.json")
    }

    func removeProfile(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        store.save(profiles, "profiles.json")
    }

    /// Switches to a profile. Only ever called after the user saw the plan and confirmed it.
    func apply(profile: WorkProfile) async {
        let plan = profilePlan(profile)
        for root in plan.close {
            if let group = snapshot.group(forProject: root) { await kill(group: group) }
        }
        if plan.closeHeadless, let group = snapshot.group(Classifier.headlessID) { await kill(group: group) }
        for root in plan.start { await startProject(root: root) }
        show(L("Perfil “%@” aplicado", profile.name))
        pushAlert(AlertEvent(title: L("Perfil aplicado"), message: profile.name, severity: .info))
    }

    func remember(_ recipe: LaunchRecipe) {
        let list = LaunchRecipe.cleaned([recipe] + (recipes[recipe.projectRoot] ?? []))
        recipes[recipe.projectRoot] = Array(list.prefix(8))
        store.save(recipes, "recipes.json")
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.directory.appendingPathComponent("recipes.json").path)
    }

    func forget(_ recipe: LaunchRecipe) {
        recipes[recipe.projectRoot]?.removeAll { $0.id == recipe.id }
        store.save(recipes, "recipes.json")
    }

    func managedRun(for pid: Int32) -> ManagedRun? { managedRuns.first { $0.pid == pid && $0.isRunning } }

    // MARK: - Caches

    func scanCaches(onlyIfStale: Bool = false) async {
        guard cacheScanProgress == nil else { return }
        if onlyIfStale, let date = cacheScanDate, Date().timeIntervalSince(date) < 6 * 3600 { return }
        if discoveredProjects.isEmpty { await discoverProjects() }
        let projects = projectsList
        cacheScanProgress = L("Cachés globales…")
        cacheScanFraction = 0
        globalCaches = await CacheScanner.scanGlobal()
        cacheScanFraction = projects.isEmpty ? 1 : 0.15
        var results: [String: [CacheEntry]] = [:]
        for (index, project) in projects.enumerated() {
            cacheScanProgress = L("Proyecto %@ de %@: %@", "\(index + 1)", "\(projects.count)", project.name)
            cacheScanFraction = 0.15 + 0.85 * Double(index) / Double(projects.count)
            let entries = await CacheScanner.scanProject(project)
            if !entries.isEmpty {
                results[project.root] = entries
                projectCaches[project.root] = entries
            }
        }
        projectCaches = results
        cacheScanFraction = 1
        cacheScanDate = Date()
        cacheScanProgress = nil
        saveCacheReport()
    }

    func saveCacheReport() {
        store.save(CacheReport(date: cacheScanDate ?? Date(), global: globalCaches, projects: projectCaches), "caches.json")
    }

    // MARK: - Xcode

    /// Measures simulators, runtimes and folders. Only when Xcode is there; nothing is changed.
    func refreshXcode(onlyIfStale: Bool = false) async {
        guard let install = xcodeInstall, xcodeScanProgress == nil, !demo else { return }
        if onlyIfStale, let date = xcodeReport?.date, Date().timeIntervalSince(date) < 6 * 3600 { return }
        xcodeScanProgress = L("Simuladores…")
        let simulators = await XcodeProbe.simulators(env: loginEnv) ?? []
        let runtimes = await XcodeProbe.runtimes(env: loginEnv) ?? []
        xcodeScanProgress = L("Carpetas de Xcode…")
        let folders = await XcodeProbe.folders()
        xcodeReport = XcodeReport(date: Date(), install: install, simulators: simulators, runtimes: runtimes, folders: folders)
        store.save(xcodeReport, "xcode.json")
        xcodeScanProgress = nil
    }

    /// Only the simulator list (one quick simctl call): booted or shut down shows within seconds, without measuring folders again.
    /// Only while someone looks or a simulator may be running: every `simctl` call keeps CoreSimulatorService alive.
    func refreshXcodeSimulators() async {
        guard xcodeInstall != nil, xcodeScanProgress == nil, !demo, let known = xcodeReport else { return }
        let simulatorRunning = known.simulators.contains(where: \.isBooted)
            || snapshot.processes.values.contains { ["Xcode", "Simulator", "launchd_sim"].contains($0.name) }
        guard selectedSection == .xcode || simulatorRunning else { return }
        guard let simulators = await XcodeProbe.simulators(env: loginEnv) else { return }
        // A full measurement may have finished meanwhile: update the report as it is now, not the copy from before.
        guard xcodeScanProgress == nil, var report = xcodeReport else { return }
        if simulators != report.simulators {
            report.simulators = simulators
            xcodeReport = report
        }
    }

    /// Processes of Xcode and its simulators, from the last sample.
    var xcodeProcesses: [ProcessRecord] {
        snapshot.processes.values.filter { XcodeProbe.isXcodeProcess(path: $0.executablePath, name: $0.name) }
            .sorted { $0.memoryBytes > $1.memoryBytes }
    }

    func xcodeAction(_ title: String, _ work: () async -> Bool) async {
        show(L("%@…", title))
        let ok = await work()
        if ok {
            show(L("Hecho: %@", title))
            pushAlert(AlertEvent(title: "Xcode", message: title, severity: .info))
        } else {
            show(L("No se pudo: %@", title))
        }
        // The list reflects the change right away; the slow folder measurement follows on its own.
        await refreshXcodeSimulators()
        Task { await refreshXcode() }
    }

    /// Runs one Xcode cleanup action; true when it went through.
    func performXcode(_ action: XcodeCheckupItem.Action) async -> Bool {
        switch action {
        case .deleteUnavailable: return await XcodeProbe.deleteUnavailable(env: loginEnv)
        case .deleteRuntime(let runtime): return await XcodeProbe.deleteRuntime(runtime.id, env: loginEnv)
        case .deleteSimulator(let sim): return await XcodeProbe.delete(sim.udid, env: loginEnv)
        case .empty(let path, _): return await XcodeProbe.empty(path) == 0
        case .remove(let path, _): return await XcodeProbe.remove(path)
        }
    }

    /// Carries out a recommendation: every action in turn, then a fresh measurement.
    func applyXcodeAdvice(_ advice: XcodeAdvice) async {
        await xcodeAction(advice.title) {
            var ok = true
            for action in advice.actions where !(await performXcode(action)) { ok = false }
            return ok
        }
    }

    /// Deletes a folder entry or empties a whole folder; says how much came back.
    @discardableResult
    func cleanXcode(path: String, label: String, whole: Bool) async -> UInt64 {
        let before = await CacheScanner.size(of: path)
        let ok = whole ? await XcodeProbe.empty(path) == 0 : await XcodeProbe.remove(path)
        let after = FileManager.default.fileExists(atPath: path) ? await CacheScanner.size(of: path) : 0
        let freed = before > after ? before - after : 0
        let message = ok ? L("Borrado %@ (%@)", label, Fmt.bytes(freed)) : L("No se pudo borrar %@", label)
        show(message)
        pushAlert(AlertEvent(title: "Xcode", message: message, severity: ok ? .info : .warning))
        await refreshXcode()
        return freed
    }

    /// Returns how many bytes it got back. `report: false` leaves the toast and the history to the caller (the checkup).
    @discardableResult
    func clean(_ entry: CacheEntry, report: Bool = true) async -> UInt64 {
        // `uv cache clean` and the like wait, without end, for every process running from the cache to let it go.
        if case .command = entry.method, let users = processesRunning(from: entry), !users.isEmpty {
            if report {
                let message = L("%@ no se limpió: lo usan %@", L(entry.label), users)
                show(message)
                pushAlert(AlertEvent(title: L("Limpieza"), message: message, severity: .warning))
            }
            return 0
        }
        if report { show(L("Limpiando %@…", L(entry.label))) }
        let message = await CacheScanner.clean(entry, env: loginEnv)
        var after: UInt64 = 0
        if let root = entry.projectRoot {
            if FileManager.default.fileExists(atPath: entry.path) {
                after = await CacheScanner.size(of: entry.path)
                if let index = projectCaches[root]?.firstIndex(where: { $0.path == entry.path }) {
                    projectCaches[root]?[index].sizeBytes = after
                }
            } else {
                projectCaches[root]?.removeAll { $0.path == entry.path }
            }
        } else {
            after = FileManager.default.fileExists(atPath: entry.path) ? await CacheScanner.size(of: entry.path) : 0
            if let index = globalCaches.firstIndex(where: { $0.path == entry.path }) { globalCaches[index].sizeBytes = after }
        }
        saveCacheReport()
        if report {
            show(message)
            pushAlert(AlertEvent(title: L("Limpieza"), message: message, severity: .info))
        }
        return entry.sizeBytes > after ? entry.sizeBytes - after : 0
    }

    // MARK: - Rules

    func saveRules() { store.save(rules, "rules.json") }
    func saveSettings() {
        // One language for the whole app: the interface and the copilot's answers.
        if L10n.language != settings.language { L10n.language = settings.language }
        settings.ai.language = settings.language.aiName
        // Headless runs (snapshots, smoke tests) may change settings in memory; they must not touch the user's file.
        if !headless || demo { store.save(settings, "settings.json") }
    }

    func limitRule(for groupID: String) -> Rule? {
        rules.first { $0.metric == .groupMemoryMB && $0.targetGroupID == groupID }
    }

    func setLimit(groupID: String, name: String, mb: Double, action: RuleAction) {
        if let index = rules.firstIndex(where: { $0.metric == .groupMemoryMB && $0.targetGroupID == groupID }) {
            rules[index].threshold = mb
            rules[index].action = action
            rules[index].enabled = true
        } else {
            rules.append(Rule(name: L("Límite de RAM: %@", name), metric: .groupMemoryMB, threshold: mb, targetGroupID: groupID,
                              sustainSeconds: 20, action: action, cooldownSeconds: 600))
        }
        saveRules()
    }

    func removeLimit(groupID: String) {
        rules.removeAll { $0.metric == .groupMemoryMB && $0.targetGroupID == groupID }
        saveRules()
    }

    // MARK: - AI

    var aiKeyAvailable: Bool { AIKeyProvider.key(config: settings.ai, store: store) != nil }

    /// True when the selected engine can answer (CLI installed, or key present for the API).
    var aiReady: Bool { availableProviders.contains(settings.ai.provider) }

    var aiEngineLabel: String {
        switch settings.ai.provider {
        case .claudeCode: return "Claude Code" + (settings.ai.claudeModel == "default" ? "" : " · \(settings.ai.claudeModel)")
        case .codex: return "Codex" + (settings.ai.codexModel == "default" ? "" : " · \(settings.ai.codexModel)")
        case .gemini: return "Gemini CLI" + (settings.ai.geminiModel == "default" ? "" : " · \(settings.ai.geminiModel)")
        case .openAI: return settings.ai.model
        }
    }

    func refreshProviders() {
        availableProviders = AIEngine.available(env: loginEnv, store: store, config: settings.ai)
        // First run: prefer an agent the user is already logged into, so no key is needed.
        if !settings.ai.providerChosen, let first = availableProviders.first {
            settings.ai.provider = first
            settings.ai.providerChosen = true
            saveSettings()
        }
    }

    func refreshAgentUsage() async {
        guard !agentScanning else { return }
        // Low-power game mode skips reading the agents' logs, but limits are still read so accounts keep switching.
        if gameMode && settings.game.lowPower { await refreshAccounts(); return }
        agentScanning = true
        if agentUsage.installs.isEmpty { agentUsage.installs = await usageScanner.installs(env: loginEnv) }
        agentUsage = await usageScanner.scan(days: 7, env: loginEnv)
        prices = PriceTable.load(directory: store.directory)
        agentScanning = false
        await refreshAccounts()
        await refreshLiveSessions()
        checkBudgets()
    }

    /// `fast` forces Claude's small model: automatic analyses do not need a large one and should not make anyone wait.
    func backend(fast: Bool = false) throws -> AIBackend {
        var config = settings.ai
        if fast, config.provider == .claudeCode { config.claudeModel = config.claudeAutoModel }
        return try AIEngine.backend(config: config, store: store, env: loginEnv, purpose: fast ? "automatic" : "copilot")
    }

    func aiPayload() -> String {
        AISnapshotBuilder.build(snapshot: snapshot, system: system, caches: allProjectCaches + globalCaches,
                                alerts: alerts, memoryTrendMB: memoryTrends(), swap: swapReport,
                                includeCommands: settings.ai.shareCommandLines)
    }

    var storedKeyMasked: String? { AIKeyProvider.storedKey(store: store).map(AIKeyProvider.masked) }

    /// Saves the pasted key, checks it against the API and loads the models it can use.
    func saveAndVerifyKey(_ raw: String?) async {
        if let raw {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            do { try AIKeyProvider.store(key: key, store: store) } catch {
                aiKeyStatus = L("No se pudo guardar: %@", error.localizedDescription)
                return
            }
        }
        guard let key = AIKeyProvider.key(config: settings.ai, store: store) else {
            aiKeyStatus = AIError.missingKey.localizedDescription
            return
        }
        aiVerifying = true
        defer { aiVerifying = false }
        do {
            let models = try await OpenAIClient(config: settings.ai, apiKey: key).listModels()
            settings.ai.availableModels = models
            if !models.isEmpty, !models.contains(settings.ai.model) {
                settings.ai.model = models.first { $0.hasPrefix("gpt-6") } ?? models[0]
            }
            saveSettings()
            aiKeyStatus = L("Conectado · %@ modelos disponibles", "\(models.count)")
            refreshProviders()
        } catch {
            aiKeyStatus = error.localizedDescription
        }
    }

    func removeKey() {
        AIKeyProvider.removeKey(store: store)
        aiKeyStatus = L("Key eliminada")
        refreshProviders()
    }

    /// Raycast-style answer that streams in token by token.
    func askStreaming(_ question: String) async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !aiBusy else { return }
        chat.append(ChatMessage(role: "user", text: trimmed))
        aiBusy = true
        defer { aiBusy = false }
        let history = chat.map { AIChatTurn(role: $0.role, text: $0.text) }
        chat.append(ChatMessage(role: "assistant", text: "", streaming: true))
        let index = chat.count - 1
        do {
            for try await delta in try backend().streamChat(history: history, snapshotJSON: aiPayload()) {
                chat[index].text += delta
            }
            if chat[index].text.isEmpty { chat[index].text = L("(sin respuesta)") }
        } catch {
            chat[index].text += (chat[index].text.isEmpty ? "" : "\n\n") + "\(error.localizedDescription)"
        }
        chat[index].streaming = false
    }

    func diagnose(focus: String? = nil, automatic: Bool = false) async {
        guard !aiBusy else { return }
        aiBusy = true
        aiError = nil
        defer { aiBusy = false }
        do {
            let result = try await backend(fast: automatic).diagnose(snapshotJSON: aiPayload(), focus: focus)
            diagnosis = result
            diagnosisDate = Date()
            actionResults = [:]
            if automatic {
                log(L("Diagnóstico automático: %@", result.summary))
                if settings.ai.autopilot == .autoSafe {
                    for action in result.actions {
                        // Re-validated against the latest snapshot immediately before acting; never escalates.
                        guard isAutoSafe(action) else { continue }
                        let outcome = await apply(action, automatic: true)
                        log("  ↳ \(action.title): \(outcome)")
                    }
                }
                notify(.system, title: L("Copiloto IA"), body: result.summary)
            }
        } catch {
            aiError = error.localizedDescription
            if automatic { log(L("Error de IA: %@", error.localizedDescription)) }
        }
    }

    func ask(_ question: String) async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !aiBusy else { return }
        await askStreaming(trimmed)
    }

    private func log(_ line: String) {
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        autopilotLog.insert("\(stamp)  \(line)", at: 0)
        if autopilotLog.count > 200 { autopilotLog.removeLast() }
    }

    func unredact(_ value: String) -> String {
        let home = NSHomeDirectory()
        if value.hasPrefix("~/") { return home + value.dropFirst() }
        return value.replacingOccurrences(of: ":~/", with: ":\(home)/")
    }

    func isAutoSafe(_ action: AIAction) -> Bool {
        guard action.risk == "low" else { return false }
        switch action.type {
        case "kill_group":
            return unredact(action.target) == Classifier.headlessID
        case "clean_cache":
            guard let entry = cacheEntry(path: action.target), entry.safe, entry.kind == .buildCache else { return false }
            return services(using: entry).isEmpty
        default:
            return false
        }
    }

    /// Validates an AI-proposed action against the live snapshot and runs it.
    func apply(_ action: AIAction, automatic: Bool = false) async -> String {
        let target = unredact(action.target)
        let outcome: String
        switch action.type {
        case "kill_group":
            // "other:" groups merge same-named processes, so they are never touched without an explicit human approval.
            guard let group = snapshot.group(target), group.killable, !(automatic && group.kind == .other) else {
                outcome = L("Grupo no válido o protegido"); break
            }
            if automatic && group.kind != .headless { outcome = L("Solo se cierran navegadores headless en automático"); break }
            await kill(group: group)
            outcome = L("Cerrado %@", group.name)
        case "kill_process":
            guard let pid = Int32(target), let proc = snapshot.processes[pid], proc.isMine, pid != getpid(),
                  let owner = snapshot.group(forPid: pid), owner.killable else { outcome = L("PID no válido o protegido"); break }
            if automatic { outcome = L("En automático no se matan procesos sueltos"); break }
            await kill(pid: pid)
            outcome = L("Proceso %@ terminado", "\(pid)")
        case "restart_service":
            guard let pid = Int32(target), let found = snapshot.service(rootPid: pid) ?? snapshot.service(containing: pid) else {
                outcome = L("Servicio no encontrado"); break
            }
            if automatic { outcome = L("En automático no se reinician servicios"); break }
            await restart(service: found.1, in: found.0)
            outcome = L("Reiniciado %@", found.1.label)
        case "clean_cache":
            guard let entry = cacheEntry(path: target) else { outcome = L("Caché no reconocida"); break }
            let inUse = !services(using: entry).isEmpty
            if automatic && (inUse || !entry.safe) { outcome = L("En uso o no regenerable: no se toca en automático"); break }
            if inUse { await cleanAndRestart(entry) } else { await clean(entry) }
            outcome = L("Limpio %@", L(entry.label))
        case "set_memory_limit":
            guard let group = snapshot.group(target), let mb = action.value, mb > 0 else { outcome = L("Límite no válido"); break }
            setLimit(groupID: group.id, name: group.name, mb: mb, action: .notify)
            outcome = L("Alerta creada: avisaré si %@ pasa de %d MB. No reduce su memoria.", group.name, Int(mb))
        case "set_docker_memory":
            if automatic { outcome = L("En automático no se cambia la configuración de Docker"); break }
            guard let mb = action.value, mb >= 2048, Double(system.memTotal) / 1_048_576 >= mb else { outcome = L("Tamaño no válido (mínimo 2048 MB)"); break }
            outcome = await setDockerMemory(Int(mb))
        case "run_tool":
            if automatic { outcome = L("En automático no se ejecutan herramientas"); break }
            guard let recipe = Toolkit.recipe(target), LoginEnvironment.which(recipe.tool, env: loginEnv) != nil else {
                outcome = L("Receta no disponible en este Mac"); break
            }
            await run(recipe)
            let result = recipeRuns[recipe.id]
            outcome = (result?.ok == true ? L("Hecho: %@", recipe.title) : L("Falló: %@", recipe.title))
                + (result.map { $0.output.isEmpty ? "" : "\n" + String($0.output.suffix(900)) } ?? "")
        default:
            outcome = L("Acción desconocida")
        }
        actionResults[action.id] = outcome
        return outcome
    }

    /// Really lowers Docker's memory: changes the size of Docker Desktop's VM and restarts it so it applies.
    func setDockerMemory(_ mb: Int) async -> String {
        guard let before = DockerDesktop.memoryMiB() else { return L("No encuentro la configuración de Docker Desktop") }
        guard before != mb else { return L("Docker ya tiene %d MB asignados", mb) }
        do { try DockerDesktop.setMemoryMiB(mb) } catch { return L("No pude guardar la configuración de Docker: %@", error.localizedDescription) }
        show(L("Reiniciando Docker con %d MB…", mb))
        var restarted = false
        if let docker = dockerPath {
            restarted = await Shell.run(docker, ["desktop", "restart"], env: loginEnv, timeout: 180).ok
        }
        if !restarted {
            _ = await Shell.run("/usr/bin/osascript", ["-e", "quit app \"Docker Desktop\""], timeout: 30)
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            restarted = await Shell.run("/usr/bin/open", ["-a", "Docker"], timeout: 15).ok
        }
        pushAlert(AlertEvent(title: L("Memoria de Docker"), message: L("VM de %d MB (antes %d MB)", mb, before), severity: .info, groupID: Classifier.dockerID))
        return restarted ? L("Docker reiniciado con %d MB de RAM (antes %d MB).", mb, before)
                         : L("Guardado: %d MB (antes %d MB). Reinicia Docker Desktop para aplicarlo.", mb, before)
    }

    // MARK: - Shell helpers

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openTerminal(at path: String) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    func openInBrowser(port: UInt16) {
        if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
    }
}

extension AppModel {
    /// Once a day at most: when merged agent worktrees pile up, say how much they take and offer the checkup.
    func remindMergedWorktrees(now: Date = Date()) async {
        guard !headless, !demo else { return }
        let key = "lastWorktreeReminder"
        if let last = UserDefaults.standard.object(forKey: key) as? Date, now.timeIntervalSince(last) < 20 * 3600 { return }
        let repos = await scanWorktreeRepos()
        let attended = attendedWorktrees(in: repos)
        let merged = repos.flatMap { $0.syncedWorktrees }.filter { !attended.contains($0.path) }
        let bytes = merged.compactMap(\.sizeBytes).reduce(0, +)
        guard CheckupRules.worthReminding(count: merged.count, bytes: bytes) else { return }
        UserDefaults.standard.set(now, forKey: key)
        presentAlert(.agents, title: L("Worktrees ya mezclados"),
                     body: L("%d worktrees de agentes ya están en su rama principal y ocupan %@. Quitarlos no pierde nada.", merged.count, Fmt.bytes(bytes)),
                     severity: .info, actionLabel: L("Revisar"), seconds: 20) { [weak self] in
            self?.selectedSection = .checkup
            Task { await self?.runCheckup() }
        }
    }
}
