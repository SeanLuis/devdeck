import Foundation

/// The groups of the Mac checkup: what can be got back, disk first, then memory.
public enum CheckupGroup: String, CaseIterable, Sendable, Codable {
    /// npm, pnpm, Homebrew, Xcode DerivedData…: downloaded or generated again on their own.
    case toolCaches
    /// .next, .turbo, target, coverage… inside projects: generated again on the next build.
    case projectBuilds
    /// node_modules and Python environments: a reinstall is needed before working again.
    case dependencies
    /// Old agent transcripts and the Trash: they do not come back.
    case history
    /// Docker's build cache and the images no container uses.
    case docker
    /// Simulators nobody uses, runtimes no simulator is built on, and the folders Xcode fills.
    case xcode
    /// Builds and dependencies of projects nobody has touched in months.
    case abandoned
    /// Worktrees agents made for their subagents: the ones already merged go without losing anything.
    case worktrees
    /// Processes an agent started and left running after it was gone.
    case leftovers
    /// Memory held out of RAM by apps and servers that would return it if restarted.
    case swap
    /// Processes whose memory only grows.
    case leaks
    /// Processes kept busy on the CPU for a long while: they heat the Mac and drain the battery.
    case cpu

    /// Disk groups count toward the disk total; the rest toward memory.
    public var isDisk: Bool {
        switch self {
        case .toolCaches, .projectBuilds, .dependencies, .history, .docker, .xcode, .abandoned, .worktrees: return true
        case .leftovers, .swap, .leaks, .cpu: return false
        }
    }
}

/// What the checkup offers for a process that keeps the CPU busy. Never ticked: it may be doing real work.
public enum CPUHogRemedy: Equatable, Sendable {
    /// A dev server of a project: restarting it usually ends a watcher or a loop that got stuck.
    case restart
    /// A headless browser or a loose process: closing it loses nothing of yours.
    case close
    /// An app or a browser: asked to quit the way ⌘Q does, so it can ask to save first. Never forced.
    case quit
    /// Docker, or a project with no server DevDeck can restart: shown so you know; you close it yourself.
    case none
}

/// What starts ticked. Only what is generated again without losing work and that nothing is using right now.
public enum CheckupRules {
    public static func group(of entry: CacheEntry) -> CheckupGroup {
        if entry.kind == .agentData || entry.kind == .appData { return .history }
        if entry.kind == .dependencies || entry.kind == .virtualEnv { return .dependencies }
        return entry.projectRoot == nil ? .toolCaches : .projectBuilds
    }

    /// `inUse`: a running dev server works in or above the cache's folder.
    public static func preselected(_ entry: CacheEntry, inUse: Bool) -> Bool {
        guard entry.safe, !inUse else { return false }
        switch group(of: entry) {
        case .toolCaches, .projectBuilds: return true
        default: return false
        }
    }

    /// Nothing committed or changed in this long: the project is parked, and its builds and dependencies with it.
    public static let abandonedAfter: TimeInterval = 90 * 86400

    public static func isAbandoned(lastTouched: Date?, running: Bool, now: Date = Date()) -> Bool {
        guard !running, let last = lastTouched else { return false }
        return now.timeIntervalSince(last) > abandonedAfter
    }

    /// A worktree is ticked only when removing it loses nothing and no agent is in it; one holding work is shown, never offered.
    public static func worktreeOffer(_ tree: GitWorktree, attended: Bool) -> (selectable: Bool, preselected: Bool) {
        guard !tree.isMain, !tree.locked, !attended else { return (false, false) }
        if tree.missing || tree.isSynced { return (true, true) }
        return (false, false)
    }

    /// Enough merged worktrees on disk to be worth a reminder.
    public static func worthReminding(count: Int, bytes: UInt64) -> Bool { count >= 3 || bytes >= 500 << 20 }

    /// What to do about a process busy on the CPU, by what kind of process it is.
    public static func remedy(forCPUHogOf kind: GroupKind?, hasServices: Bool) -> CPUHogRemedy {
        switch kind {
        case .project: return hasServices ? .restart : .none
        case .headless, .other: return .close
        case .app, .browser: return .quit
        default: return .none
        }
    }

    /// A leftover listening on a port may still be serving someone: it is shown, not ticked.
    public static func preselected(_ leftover: AgentLeftover) -> Bool { leftover.ports.isEmpty }

    /// What the checkup lists for Xcode. DerivedData is left out: it is already a tool cache.
    /// Ticked: simulators Xcode can no longer start, and caches that come back on their own. Runtimes, idle simulators,
    /// device symbols and archives are listed unticked: each means a download of several GB or work that does not come back.
    public static func xcodeItems(_ report: XcodeReport, now: Date = Date()) -> [XcodeCheckupItem] {
        var items: [XcodeCheckupItem] = []
        let unavailable = report.simulators.filter { !$0.isAvailable }
        if !unavailable.isEmpty {
            items.append(XcodeCheckupItem(id: "xcode:unavailable", title: L("Simuladores no disponibles (%@)", "\(unavailable.count)"),
                                          detail: L("Su runtime ya no está instalado; Xcode no puede arrancarlos"), bytes: unavailable.reduce(0) { $0 + $1.dataPathSize },
                                          note: nil, preselected: true, action: .deleteUnavailable))
        }
        for runtime in report.orphanRuntimes {
            items.append(XcodeCheckupItem(id: "xcode:runtime:" + runtime.id, title: L("Runtime %@", runtime.name), detail: L("Ningún simulador lo usa"),
                                          bytes: runtime.sizeBytes, note: L("Se vuelve a descargar si hace falta"), preselected: false, action: .deleteRuntime(runtime)))
        }
        for sim in report.simulators where sim.isAvailable && !sim.isBooted && sim.dataPathSize > 100 << 20 {
            let idle = sim.lastUsedAt.map { now.timeIntervalSince($0) > XcodeProbe.idleAfter } ?? true
            guard idle else { continue }
            items.append(XcodeCheckupItem(id: "xcode:sim:" + sim.udid, title: "\(sim.name) · \(sim.runtimeName)",
                                          detail: sim.lastUsedAt.map { L("sin usar desde hace %@", Fmt.duration(since: $0, now: now)) } ?? L("nunca usado"),
                                          bytes: sim.dataPathSize, note: L("Sus apps y datos no se recuperan"), preselected: false, action: .deleteSimulator(sim)))
        }
        for folder in report.folders where folder.label != "DerivedData" {
            switch folder.kind {
            case .cache:
                items.append(XcodeCheckupItem(id: "xcode:folder:" + folder.path, title: folder.label, detail: L(folder.note), bytes: folder.sizeBytes,
                                              note: nil, preselected: true, action: .empty(path: folder.path, label: folder.label)))
            case .deviceSupport:
                for item in folder.items {
                    items.append(XcodeCheckupItem(id: "xcode:support:" + item.path, title: "\(folder.label) · \(item.name)", detail: L(folder.note),
                                                  bytes: item.sizeBytes, note: L(folder.regenerate), preselected: false, action: .remove(path: item.path, label: item.name)))
                }
                if folder.items.isEmpty {
                    items.append(XcodeCheckupItem(id: "xcode:folder:" + folder.path, title: folder.label, detail: L(folder.note), bytes: folder.sizeBytes,
                                                  note: L(folder.regenerate), preselected: false, action: .empty(path: folder.path, label: folder.label)))
                }
            case .artifacts:
                items.append(XcodeCheckupItem(id: "xcode:folder:" + folder.path, title: folder.label, detail: L(folder.note), bytes: folder.sizeBytes,
                                              note: L(folder.regenerate), preselected: false, action: .empty(path: folder.path, label: folder.label)))
            }
        }
        return items
    }
}

/// One Xcode thing the checkup can take back.
public struct XcodeCheckupItem: Sendable {
    public enum Action: Sendable {
        case deleteUnavailable
        case deleteRuntime(SimRuntime)
        case deleteSimulator(Simulator)
        case empty(path: String, label: String)
        case remove(path: String, label: String)
    }

    public let id: String
    public let title: String
    public let detail: String
    public let bytes: UInt64
    public let note: String?
    public let preselected: Bool
    public let action: Action
}

/// What Docker could give back, from `docker system df`.
public struct DockerDiskUsage: Sendable, Hashable {
    public var buildCacheReclaimable: UInt64 = 0
    /// Images no container uses (they are pulled or built again when needed).
    public var imagesReclaimable: UInt64 = 0
    public var volumesSize: UInt64 = 0

    public init(buildCacheReclaimable: UInt64 = 0, imagesReclaimable: UInt64 = 0, volumesSize: UInt64 = 0) {
        self.buildCacheReclaimable = buildCacheReclaimable
        self.imagesReclaimable = imagesReclaimable
        self.volumesSize = volumesSize
    }
}

public enum DockerDisk {
    /// One JSON object per line: {"Type":"Images","Size":"2.214GB","Reclaimable":"1.071GB (48%)",…}.
    /// nil when nothing in it can be read (the daemon is not running, or the format changed).
    public static func parse(_ output: String) -> DockerDiskUsage? {
        var usage = DockerDiskUsage()
        var read = false
        for line in output.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["Type"] as? String else { continue }
            let reclaimable = (obj["Reclaimable"] as? String).flatMap(bytes) ?? 0
            let size = (obj["Size"] as? String).flatMap(bytes) ?? 0
            switch type {
            case "Images": usage.imagesReclaimable = reclaimable; read = true
            case "Build Cache": usage.buildCacheReclaimable = reclaimable; read = true
            case "Local Volumes": usage.volumesSize = size; read = true
            default: break
            }
        }
        return read ? usage : nil
    }

    /// Docker's sizes are decimal ("1.071GB (48%)", "512kB", "0B").
    static func bytes(_ text: String) -> UInt64? {
        let value = text.split(separator: " ").first.map(String.init) ?? text
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
        for (unit, factor) in units where value.hasSuffix(unit) {
            guard let number = Double(value.dropLast(unit.count)) else { return nil }
            return UInt64((number * factor).rounded())
        }
        return nil
    }

    /// nil when Docker is not running.
    public static func usage(docker: String, env: [String: String]) async -> DockerDiskUsage? {
        let result = await Shell.run(docker, ["system", "df", "--format", "{{json .}}"], env: env, timeout: 30)
        guard result.ok else { return nil }
        return parse(result.stdout)
    }

    /// Build cache only: every layer is built again when needed.
    public static func pruneBuildCache(docker: String, env: [String: String]) async -> Bool {
        await Shell.run(docker, ["builder", "prune", "--force"], env: env, timeout: 600).ok
    }

    /// Images no container uses, tagged or not. Running and stopped containers keep theirs.
    public static func pruneUnusedImages(docker: String, env: [String: String]) async -> Bool {
        await Shell.run(docker, ["image", "prune", "--all", "--force"], env: env, timeout: 600).ok
    }
}

/// When a project was last worked on: its last commit, or, without git, the newest file at its root.
public enum ProjectActivity {
    public static func lastTouched(root: String, env: [String: String]? = nil) async -> Date? {
        if let git = LoginEnvironment.which("git", env: env ?? ProcessInfo.processInfo.environment) {
            let log = await Shell.run(git, ["-C", root, "log", "-1", "--format=%ct"], env: env, timeout: 8)
            if log.ok, let seconds = Double(log.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return Date(timeIntervalSince1970: seconds)
            }
        }
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).filter { !$0.hasPrefix(".") && !CacheScanner.neverDescend.contains($0) }
        return names.compactMap { (try? fm.attributesOfItem(atPath: root + "/" + $0))?[.modificationDate] as? Date }.max()
    }
}
