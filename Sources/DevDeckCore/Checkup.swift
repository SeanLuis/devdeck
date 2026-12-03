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
    /// Builds and dependencies of projects nobody has touched in months.
    case abandoned
    /// Processes an agent started and left running after it was gone.
    case leftovers
    /// Memory held out of RAM by apps and servers that would return it if restarted.
    case swap
    /// Processes whose memory only grows.
    case leaks

    /// Disk groups count toward the disk total; the rest toward memory.
    public var isDisk: Bool {
        switch self {
        case .toolCaches, .projectBuilds, .dependencies, .history, .docker, .abandoned: return true
        case .leftovers, .swap, .leaks: return false
        }
    }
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

    /// A leftover listening on a port may still be serving someone: it is shown, not ticked.
    public static func preselected(_ leftover: AgentLeftover) -> Bool { leftover.ports.isEmpty }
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
