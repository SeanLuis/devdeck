import DevDeckCore
import SwiftUI

/// One thing the checkup found: what it is, how much it gives back, and what doing it means.
struct CheckupItem: Identifiable {
    enum Action {
        case cache(CacheEntry)
        case dockerBuildCache
        case dockerImages
        case xcode(XcodeCheckupItem.Action)
        case leftover(AgentLeftover)
        case worktree(GitWorktree, GitRepo)
        /// A worktree folder git no longer knows: only the folder is left to delete.
        case removeFolder(String)
        case swap(SwapReliefOption)
        case restartLeak(groupID: String)
        /// Closes every process of a group that keeps the CPU busy.
        case closeGroup(groupID: String)
        /// Asks an app or a browser to quit, as ⌘Q does: it may ask to save first, and it is never forced.
        case quitApp(groupID: String)
        /// Shown so the user knows; there is nothing safe DevDeck can do about it from here.
        case none
    }

    let id: String
    let group: CheckupGroup
    let title: String
    let detail: String
    let bytes: UInt64
    /// Why it is not ticked, or what to know before ticking it.
    var note: String?
    let preselected: Bool
    let action: Action
    /// For the CPU group: the average CPU it has held, in % of one core. It gives back no bytes.
    var cpuPercent: Int? = nil

    var selectable: Bool { if case .none = action { return false } else { return true } }
    /// What the row shows on the right: the size, or the CPU for a busy process.
    var figure: String { cpuPercent.map { L("%@%% CPU", "\($0)") } ?? Fmt.bytes(bytes) }
}

/// "Clean what is ticked" as it goes: every chosen item with what happened to it, and what came back so far.
struct CheckupCleaning {
    enum Status: Equatable {
        case pending, running
        case done(UInt64)
        case skipped(String)
        case failed(String)
    }

    struct Row: Identifiable {
        let id: String
        let group: CheckupGroup
        let title: String
        let bytes: UInt64
        var status: Status = .pending
    }

    var rows: [Row]
    var freedDisk: UInt64 = 0
    var freedMemory: UInt64 = 0
    var stopRequested = false
    var finished = false
    let started = Date()
    var ended: Date?

    init(items: [CheckupItem]) {
        rows = items.map { Row(id: $0.id, group: $0.group, title: $0.title, bytes: $0.bytes) }
    }

    var total: UInt64 { rows.reduce(0) { $0 + $1.bytes } }
    var current: Row? { rows.first { $0.status == .running } }
    var doneCount: Int { rows.filter { if case .done = $0.status { return true } else { return false } }.count }
    var skipped: [Row] { rows.filter { if case .skipped = $0.status { return true } else { return false } } }
    var failed: [Row] { rows.filter { if case .failed = $0.status { return true } else { return false } } }
    /// How far it went, by size, so a 20 GB item weighs more than a 2 MB one; by count when nothing has a size.
    var fraction: Double {
        let processed = rows.filter { $0.status != .pending && $0.status != .running }
        guard total > 0 else { return rows.isEmpty ? 1 : Double(processed.count) / Double(rows.count) }
        return min(1, Double(processed.reduce(0) { $0 + $1.bytes }) / Double(total))
    }
}

/// The checkup's steps, in order, for the progress shown while it runs.
enum CheckupStep: Int, CaseIterable {
    case caches, projects, docker, xcode, memory

    var title: String {
        switch self {
        case .caches: return L("Cachés y builds")
        case .projects: return L("Proyectos y worktrees")
        case .docker: return "Docker"
        case .xcode: return "Xcode"
        case .memory: return L("Memoria y procesos")
        }
    }

    var symbol: String {
        switch self {
        case .caches: return "internaldrive"
        case .projects: return "folder.badge.questionmark"
        case .docker: return "cube.transparent"
        case .xcode: return "hammer"
        case .memory: return "memorychip"
        }
    }
}

@MainActor
extension AppModel {
    /// 0…1: the cache scan is most of the work; Docker and memory are quick.
    var checkupFraction: Double {
        guard checkupRunning else { return checkupDate == nil ? 0 : 1 }
        switch checkupStep {
        case 0: return 0.8 * cacheScanFraction
        case 1: return 0.85
        case 2: return 0.9
        case 3: return 0.94
        default: return 0.97
        }
    }
}

extension CheckupGroup {
    var title: String {
        switch self {
        case .toolCaches: return L("Cachés de herramientas")
        case .projectBuilds: return L("Builds de proyectos")
        case .dependencies: return L("Dependencias")
        case .history: return L("Historial y papelera")
        case .docker: return "Docker"
        case .xcode: return "Xcode"
        case .abandoned: return L("Proyectos sin actividad")
        case .worktrees: return L("Worktrees de agentes")
        case .leftovers: return L("Procesos que dejaron los agentes")
        case .swap: return L("Swap retenido")
        case .leaks: return L("Memoria que solo crece")
        case .cpu: return L("CPU ocupada sin descanso")
        }
    }

    /// Whether what it deletes comes back on its own; the rest is said in the warning colour before cleaning.
    var recoverable: Bool {
        switch self {
        case .dependencies, .history, .abandoned: return false
        default: return true
        }
    }

    var explanation: String {
        switch self {
        case .toolCaches: return L("npm, pnpm, Homebrew, Xcode… Se descargan o se generan solos cuando hacen falta.")
        case .projectBuilds: return L("Se generan de nuevo al compilar. Lo que usa un servidor en marcha no se marca.")
        case .dependencies: return L("Para volver a trabajar en ese proyecto hay que reinstalarlas.")
        case .history: return L("Transcripciones viejas de los agentes y la papelera. No se recuperan.")
        case .docker: return L("La caché de build se regenera sola; las imágenes sin usar se vuelven a descargar o construir. Los volúmenes no se tocan.")
        case .xcode: return L("Simuladores que Xcode ya no puede arrancar y cachés que vuelven solas se marcan. Runtimes sin simuladores, simuladores sin usar, símbolos de dispositivos y archives se listan sin marcar: cada uno es una descarga de varios GB o trabajo que no vuelve.")
        case .abandoned: return L("Sin commits ni cambios en más de 90 días. Sus builds y dependencias vuelven con un install cuando retomes el proyecto.")
        case .worktrees: return L("Copias del proyecto que un agente creó para trabajar aparte. Se marcan las que ya están mezcladas en la rama principal: quitarlas no pierde nada. Las que tienen trabajo sin mezclar solo se listan.")
        case .leftovers: return L("Siguen abiertos aunque su agente ya terminó. Los que escuchan en un puerto no se marcan.")
        case .swap: return L("macOS solo devuelve esa memoria si la app o el servidor se cierra o se reinicia.")
        case .leaks: return L("Si es un servidor tuyo, reiniciarlo la devuelve.")
        case .cpu: return L("Procesos con la CPU alta durante más de 20 minutos seguidos: calientan el Mac y gastan batería. Un servidor tuyo se reinicia, un proceso suelto se cierra y a una app se le pide cerrar como con ⌘Q, así que puede preguntarte si guardar. Nada se marca solo, porque puede estar trabajando de verdad.")
        }
    }

    var symbol: String {
        switch self {
        case .toolCaches: return "shippingbox"
        case .projectBuilds: return "hammer"
        case .dependencies: return "cube"
        case .history: return "clock.arrow.circlepath"
        case .docker: return "cube.transparent"
        case .xcode: return "hammer"
        case .abandoned: return "folder.badge.questionmark"
        case .worktrees: return "arrow.triangle.branch"
        case .leftovers: return "terminal"
        case .swap: return "memorychip"
        case .leaks: return "chart.line.uptrend.xyaxis"
        case .cpu: return "cpu"
        }
    }
}

@MainActor
extension AppModel {
    /// Measuring (not cleaning).
    var checkupRunning: Bool { checkupProgress != nil }
    /// Cleaning what was ticked, not finished yet.
    var checkupCleaningActive: Bool { checkupCleaning.map { !$0.finished } ?? false }
    var checkupBusy: Bool { checkupRunning || checkupCleaningActive }

    /// Roots of the projects that looked parked at the last checkup, with when they were last touched.
    private static var abandonedRoots: [String: Date] = [:]
    /// Repositories with extra worktrees, as measured at the last checkup.
    private static var worktreeRepos: [GitRepo] = []
    /// Worktree folders left in an agent's folder that git no longer has on record, with their size.
    private static var orphanWorktrees: [(GitWork.HomeWorktree, UInt64)] = []

    /// Every repository with extra worktrees, wherever they are, each worktree measured and compared with main.
    /// Repositories come from the project list, from the folders the agents worked in (their sessions), and from the
    /// agents' own worktree folders (`~/.codex/worktrees`…), so a worktree next to its repo or in an agent's folder counts too.
    func scanWorktreeRepos(progress: Bool = false) async -> [GitRepo] {
        if sessionLibrary.isEmpty, !demo { await loadSessions() }
        let since = Date().addingTimeInterval(-120 * 86_400)
        let projectRoots = projectsList.map { $0.parent ?? $0.root }
        let sessionFolders = sessionLibrary.filter { $0.modified >= since }.map(\.folder)
        let found = await Task.detached(priority: .utility) { () -> ([String], [GitWork.HomeWorktree]) in
            let home = GitWork.homeWorktrees()
            var candidates = Set(projectRoots)
            for folder in sessionFolders { if let root = GitWork.repoRoot(of: folder) { candidates.insert(root) } }
            for tree in home { if let repo = tree.repo, !tree.orphan { candidates.insert(repo) } }
            // Only repositories git has extra worktrees on record for: one directory listing each, no git process.
            let roots = candidates.filter { root in
                !(((try? FileManager.default.contentsOfDirectory(atPath: root + "/.git/worktrees")) ?? []).isEmpty)
            }
            return (roots.sorted(), home.filter(\.orphan))
        }.value
        let roots = found.0
        var repos: [GitRepo] = []
        for (index, root) in roots.enumerated() {
            if progress { checkupProgress = L("Worktrees %@ de %@: %@", "\(index + 1)", "\(roots.count)", (root as NSString).lastPathComponent) }
            let env = loginEnv
            if let repo = await Task.detached(priority: .utility, operation: { await GitWork.repo(containing: root, env: env, measure: true) }).value,
               repo.worktrees.count > 1, !repos.contains(where: { $0.root == repo.root }) { repos.append(repo) }
        }
        var orphans: [(GitWork.HomeWorktree, UInt64)] = []
        for tree in found.1 { orphans.append((tree, await CacheScanner.size(of: tree.path))) }
        Self.orphanWorktrees = orphans
        return repos
    }

    /// Worktree folders where an agent session is open right now.
    func attendedWorktrees(in repos: [GitRepo]) -> Set<String> {
        Set(liveSessions.compactMap { GitWork.worktree(of: $0.cwd, in: repos)?.path })
    }

    func checkupSelectedBytes(disk: Bool) -> UInt64 {
        checkupItems.filter { checkupSelection.contains($0.id) && $0.group.isDisk == disk }.reduce(0) { $0 + $1.bytes }
    }

    /// Measures everything the checkup looks at, then lists it with the safe things ticked. Nothing is changed.
    func runCheckup() async {
        guard !checkupBusy else { return }
        checkupResult = nil
        checkupCleaning = nil
        DockProgress.track(self)
        checkupItems = []
        checkupSelection = []
        checkupStep = 0
        checkupProgress = L("Midiendo cachés…")
        // A scan already running (from Caches) is waited for instead of being skipped half done.
        while cacheScanProgress != nil { try? await Task.sleep(nanoseconds: 300_000_000) }
        await scanCaches()

        checkupStep = 1
        var parked: [String: Date] = [:]
        let roots = Array(projectCaches.keys)
        for (index, root) in roots.enumerated() {
            checkupProgress = L("Proyecto %@ de %@: %@", "\(index + 1)", "\(roots.count)", (root as NSString).lastPathComponent)
            let last = await ProjectActivity.lastTouched(root: root, env: loginEnv)
            if CheckupRules.isAbandoned(lastTouched: last, running: runningProjectRoots.contains(root)), let last { parked[root] = last }
        }
        Self.abandonedRoots = parked
        Self.worktreeRepos = await scanWorktreeRepos(progress: true)

        checkupStep = 2
        checkupProgress = "Docker…"
        var docker: DockerDiskUsage?
        if let path = dockerPath { docker = await DockerDisk.usage(docker: path, env: loginEnv) }
        checkupDockerAsleep = dockerPath != nil && docker == nil

        checkupItems = buildCheckupItems(docker: docker, groups: [.docker])
        checkupStep = 3
        if xcodeAvailable {
            checkupProgress = "Xcode…"
            await refreshXcode()
            checkupItems = buildCheckupItems(docker: docker, groups: [.docker, .xcode])
        }
        checkupStep = 4
        checkupProgress = L("Memoria y procesos…")
        checkupItems = buildCheckupItems(docker: docker)
        checkupSelection = Set(checkupItems.filter { $0.preselected && $0.selectable }.map(\.id))
        checkupDate = Date()
        checkupProgress = nil
    }

    /// `groups`: only these (nil: all). Used to show Docker's figures before memory is looked at.
    private func buildCheckupItems(docker: DockerDiskUsage?, groups: Set<CheckupGroup>? = nil) -> [CheckupItem] {
        var items: [CheckupItem] = []
        let wanted: (CheckupGroup) -> Bool = { groups?.contains($0) ?? true }
        for entry in (globalCaches + allProjectCaches) where entry.sizeBytes > 0 {
            let parkedSince = entry.projectRoot.flatMap { Self.abandonedRoots[$0] }
            let group: CheckupGroup = parkedSince != nil ? .abandoned : CheckupRules.group(of: entry)
            guard wanted(group) else { continue }
            let users = services(using: entry)
            let runningFrom = processesRunning(from: entry)
            var note: String?
            if let first = users.first { note = L("Lo usa %@", first.1.label) }
            else if let runningFrom { note = L("Lo usan %@", runningFrom) }
            else if let parkedSince { note = L("sin tocar desde hace %@", Fmt.duration(since: parkedSince)) }
            else if !entry.safe { note = entry.regenerate.isEmpty || entry.regenerate == "—" ? nil : L("Para recuperarlo: %@", L(entry.regenerate)) }
            let project = entry.projectRoot.map { ($0 as NSString).lastPathComponent }
            items.append(CheckupItem(id: "cache:" + entry.path, group: group,
                                     title: project.map { "\($0) · \(entry.relativePath)" } ?? L(entry.label),
                                     detail: L(entry.note), bytes: entry.sizeBytes, note: note,
                                     preselected: parkedSince == nil && CheckupRules.preselected(entry, inUse: !users.isEmpty || runningFrom != nil), action: .cache(entry)))
        }
        if wanted(.worktrees) {
            let attended = attendedWorktrees(in: Self.worktreeRepos)
            for repo in Self.worktreeRepos {
                let main = repo.main?.branch ?? "main"
                for tree in repo.worktrees where !tree.isMain {
                    let offer = CheckupRules.worktreeOffer(tree, attended: attended.contains(tree.path))
                    let name = tree.branch ?? (tree.path as NSString).lastPathComponent
                    let who = tree.owner.map { $0 == .person ? L("manual") : $0.rawValue } ?? "git"
                    var note: String?
                    if attended.contains(tree.path) { note = L("Hay un agente abierto en él") }
                    else if tree.missing { note = L("Su carpeta ya no existe") }
                    else if tree.changes > 0 { note = plural(tree.changes, "%d cambio sin confirmar", "%d cambios sin confirmar") }
                    else if tree.unmergedCommits > 0 { note = plural(tree.unmergedCommits, "%d commit sin mezclar", "%d commits sin mezclar") }
                    else { note = L("todo en %@", main) }
                    items.append(CheckupItem(id: "worktree:" + tree.path, group: .worktrees, title: "\(repo.name) ⎇ \(name)",
                                             detail: who + (tree.lastCommit.map { " · " + L("último commit %@", relative($0)) } ?? ""),
                                             bytes: tree.sizeBytes ?? 0, note: note, preselected: offer.preselected,
                                             action: offer.selectable ? .worktree(tree, repo) : .none))
                }
            }
        }
        if wanted(.worktrees) {
            for (tree, bytes) in Self.orphanWorktrees {
                let who = tree.owner?.rawValue ?? L("agente")
                items.append(CheckupItem(id: "orphan:" + tree.path, group: .worktrees, title: "\((tree.path as NSString).lastPathComponent) · \(Fmt.tilde(tree.path))",
                                         detail: L("Worktree de %@ que git ya no conoce", who), bytes: bytes,
                                         note: L("Revisa que no tenga trabajo sin guardar"), preselected: false, action: .removeFolder(tree.path)))
            }
        }
        if let docker, wanted(.docker) {
            if docker.buildCacheReclaimable > 0 {
                items.append(CheckupItem(id: "docker:build", group: .docker, title: L("Caché de build"), detail: "docker builder prune",
                                         bytes: docker.buildCacheReclaimable, preselected: true, action: .dockerBuildCache))
            }
            if docker.imagesReclaimable > 0 {
                items.append(CheckupItem(id: "docker:images", group: .docker, title: L("Imágenes sin usar"), detail: "docker image prune --all",
                                         bytes: docker.imagesReclaimable, note: L("Se vuelven a descargar al usarlas"),
                                         preselected: false, action: .dockerImages))
            }
            if docker.volumesSize > 0 {
                items.append(CheckupItem(id: "docker:volumes", group: .docker, title: L("Volúmenes"), detail: L("Pueden tener datos de tus bases de datos"),
                                         bytes: docker.volumesSize, note: L("Solo informativo"), preselected: false, action: .none))
            }
        }
        if let report = xcodeReport, wanted(.xcode) {
            for item in CheckupRules.xcodeItems(report) {
                items.append(CheckupItem(id: item.id, group: .xcode, title: item.title, detail: item.detail, bytes: item.bytes,
                                         note: item.note, preselected: item.preselected, action: .xcode(item.action)))
            }
        }
        for leftover in agentLeftovers() where wanted(.leftovers) {
            items.append(CheckupItem(id: "leftover:\(leftover.rootPid)", group: .leftovers, title: leftover.command,
                                     detail: L("abierto hace %@", Fmt.duration(since: leftover.since)), bytes: leftover.memoryBytes,
                                     note: leftover.ports.isEmpty ? nil : L("Escucha en :%@", leftover.ports.map(String.init).joined(separator: ", :")),
                                     preselected: CheckupRules.preselected(leftover), action: .leftover(leftover)))
        }
        for option in swapReliefOptions() where wanted(.swap) {
            items.append(CheckupItem(id: "swap:" + option.group.id, group: .swap, title: option.group.name, detail: option.note,
                                     bytes: option.recover, note: option.actionTitle, preselected: false, action: .swap(option)))
        }
        for leak in leaks where wanted(.leaks) {
            let group = snapshot.group(leak.id)
            let restartable = group.map { $0.kind == .project && !$0.services.isEmpty } ?? false
            items.append(CheckupItem(id: "leak:" + leak.id, group: .leaks, title: leak.name,
                                     detail: L("De %@ a %@ en %@", Fmt.bytes(UInt64(leak.fromMB) << 20), Fmt.bytes(UInt64(leak.toMB) << 20), Self.hoursText(leak.hours)),
                                     bytes: UInt64(leak.toMB) << 20, note: restartable ? L("Se reinicia") : L("Ciérralo tú cuando puedas"),
                                     preselected: false, action: restartable ? .restartLeak(groupID: leak.id) : .none))
        }
        if wanted(.cpu) {
            let cutoff = Int(Date().timeIntervalSince1970 / 60) - 120
            for hog in TimelineAnalysis.cpuHogs(timeline.filter { $0.minute >= cutoff }) {
                let group = snapshot.group(hog.id)
                guard group?.killable ?? true else { continue }
                let remedy = CheckupRules.remedy(forCPUHogOf: group?.kind ?? GroupKind(rawValue: hog.kind), hasServices: !(group?.services.isEmpty ?? true))
                let action: CheckupItem.Action
                let note: String
                switch remedy {
                case .restart: action = .restartLeak(groupID: hog.id); note = L("Se reinicia")
                case .close where group != nil: action = .closeGroup(groupID: hog.id); note = L("Se cierra")
                case .quit where group != nil: action = .quitApp(groupID: hog.id); note = L("Se le pide cerrar, como ⌘Q")
                default: action = .none; note = L("Ciérralo tú cuando puedas")
                }
                items.append(CheckupItem(id: "cpu:" + hog.id, group: .cpu, title: hog.name,
                                         detail: L("%@%% de media durante %@, pico de %@%%", "\(hog.averageCPU)", Fmt.duration(since: Date().addingTimeInterval(-Double(hog.minutes * 60))), "\(hog.peakCPU)"),
                                         bytes: 0, note: note, preselected: false, action: action, cpuPercent: hog.averageCPU))
            }
        }
        // Nothing to get back, nothing to show; a process busy on the CPU gives back no bytes but is still worth showing.
        return items.filter { $0.bytes > 0 || $0.cpuPercent != nil }
    }

    /// Asks the cleaning in progress to stop after the item it is on.
    func stopCheckupCleaning() { checkupCleaning?.stopRequested = true }

    /// Does what is ticked, one by one, showing each item's outcome as it goes, and says how much came back.
    func applyCheckup() async {
        let chosen = checkupItems.filter { checkupSelection.contains($0.id) && $0.selectable }
            .sorted { ($0.group.isDisk ? 0 : 1, $1.bytes) < ($1.group.isDisk ? 0 : 1, $0.bytes) }
        guard !chosen.isEmpty, !checkupBusy else { return }
        checkupResult = nil
        checkupCleaning = CheckupCleaning(items: chosen)
        DockProgress.track(self)
        var leftovers: [(AgentLeftover, String)] = []
        var swaps: [(SwapReliefOption, String)] = []
        var refreshXcodeAfter = false

        func mark(_ id: String, _ status: CheckupCleaning.Status) {
            guard let index = checkupCleaning?.rows.firstIndex(where: { $0.id == id }) else { return }
            checkupCleaning?.rows[index].status = status
            if case .done(let bytes) = status, let row = checkupCleaning?.rows[index] {
                if row.group.isDisk { checkupCleaning?.freedDisk += bytes } else { checkupCleaning?.freedMemory += bytes }
            }
        }

        for item in chosen {
            if checkupCleaning?.stopRequested == true { mark(item.id, .skipped(L("detenido"))); continue }
            mark(item.id, .running)
            switch item.action {
            case .cache(let entry):
                // Measured at checkup time; a server may have started on it since.
                if let user = services(using: entry).first { mark(item.id, .skipped(L("lo usa %@ ahora", user.1.label))); continue }
                if case .command = entry.method, let users = processesRunning(from: entry) { mark(item.id, .skipped(L("lo usan %@", users))); continue }
                let freed = await clean(entry, report: false)
                if freed > 0 || !FileManager.default.fileExists(atPath: entry.path) { mark(item.id, .done(freed > 0 ? freed : item.bytes)) }
                else if case .deleteStale = entry.method { mark(item.id, .skipped(L("nada lo bastante antiguo"))) }
                else if case .deleteFilesOlderThan = entry.method { mark(item.id, .skipped(L("nada lo bastante antiguo"))) }
                else { mark(item.id, .failed(L("no se pudo borrar"))) }
            case .dockerBuildCache, .dockerImages:
                guard let path = dockerPath else { mark(item.id, .failed(L("Docker no está abierto"))); continue }
                let ok: Bool
                if case .dockerBuildCache = item.action { ok = await DockerDisk.pruneBuildCache(docker: path, env: loginEnv) }
                else { ok = await DockerDisk.pruneUnusedImages(docker: path, env: loginEnv) }
                mark(item.id, ok ? .done(item.bytes) : .failed(L("Docker no respondió")))
            case .xcode(let action):
                refreshXcodeAfter = true
                mark(item.id, await performXcode(action) ? .done(item.bytes) : .failed(L("Xcode no lo permitió")))
            case .worktree(let tree, let repo):
                // Measured at checkup time: re-read it, since an agent may have committed there since.
                let fresh = await GitWork.repo(containing: repo.root, env: loginEnv, measure: false)
                guard let now = fresh?.worktrees.first(where: { $0.path == tree.path }), now.isSynced || now.missing else {
                    mark(item.id, .skipped(L("tiene trabajo nuevo"))); continue
                }
                let result = await GitWork.remove(now, from: repo, env: loginEnv)
                if result.ok {
                    mark(item.id, .done(item.bytes))
                    if let branch = now.branch, GitWork.agentBranchPrefixes.contains(where: { branch.hasPrefix($0) }) {
                        _ = await GitWork.deleteBranches([branch], in: repo, env: loginEnv)
                    }
                } else {
                    mark(item.id, .failed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? L("git lo rechazó")))
                }
            case .removeFolder(let path):
                mark(item.id, await XcodeProbe.remove(path) ? .done(item.bytes) : .failed(L("no se pudo borrar")))
            case .leftover(let leftover):
                leftovers.append((leftover, item.id))
            case .swap(let option):
                swaps.append((option, item.id))
            case .restartLeak(let id):
                if let group = snapshot.group(id) { for service in group.services { await restart(service: service, in: group) } }
                mark(item.id, .done(item.bytes))
            case .closeGroup(let id):
                guard let group = snapshot.group(id) else { mark(item.id, .skipped(L("ya no está abierto"))); continue }
                await kill(group: group)
                mark(item.id, .done(0))
            case .quitApp(let id):
                guard let group = snapshot.group(id) else { mark(item.id, .skipped(L("ya no está abierto"))); continue }
                let result = await quitApps(of: group)
                if result.asked == 0 { mark(item.id, .skipped(L("no es una app que se pueda cerrar desde aquí"))) }
                else if result.stillOpen > 0 { mark(item.id, .skipped(L("sigue abierta: puede estar preguntando si guardar"))) }
                else { mark(item.id, .done(0)) }
            case .none:
                mark(item.id, .skipped(L("solo informativo")))
            }
        }
        if !leftovers.isEmpty {
            await close(leftovers: leftovers.map(\.0))
            for (_, id) in leftovers { mark(id, .done(chosen.first { $0.id == id }?.bytes ?? 0)) }
        }
        if !swaps.isEmpty {
            await applySwapRelief(swaps.map(\.0))
            for (_, id) in swaps { mark(id, .done(chosen.first { $0.id == id }?.bytes ?? 0)) }
        }
        if refreshXcodeAfter { await refreshXcode() }

        let done = Set(checkupCleaning?.rows.compactMap { row -> String? in if case .done = row.status { return row.id } else { return nil } } ?? [])
        checkupCleaning?.finished = true
        checkupCleaning?.ended = Date()
        checkupItems.removeAll { done.contains($0.id) }
        checkupSelection.subtract(done)

        let cleaning = checkupCleaning
        var parts: [String] = []
        if let disk = cleaning?.freedDisk, disk > 0 { parts.append(L("%@ de disco", Fmt.bytes(disk))) }
        if let memory = cleaning?.freedMemory, memory > 0 { parts.append(L("unos %@ de memoria", Fmt.bytes(memory))) }
        var message = parts.isEmpty ? L("Hecho.") : L("Recuperado: %@.", parts.joined(separator: L(" y ")))
        let untouched = (cleaning?.skipped.count ?? 0) + (cleaning?.failed.count ?? 0)
        if untouched > 0 { message += " " + plural(untouched, "%d elemento quedó sin tocar.", "%d elementos quedaron sin tocar.") }
        DockProgress.finish(badge: (cleaning?.freedDisk ?? 0) > 0 ? Fmt.bytes(cleaning?.freedDisk ?? 0) : nil)
        show(message)
        pushAlert(AlertEvent(title: L("Revisión"), message: message, severity: untouched == 0 ? .info : .warning))
    }
}

/// Everything that can be got back, measured at once, with the safe things ticked and nothing done without a click.
struct CheckupView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false
    /// The group whose items are shown below the cards; the first one with something in it when none is chosen.
    @State private var chosenGroup: CheckupGroup?

    private var groups: [CheckupGroup] { CheckupGroup.allCases.filter { group in model.checkupItems.contains { $0.group == group } } }

    var body: some View {
        let shownGroup = chosenGroup.flatMap { groups.contains($0) ? $0 : nil } ?? groups.first
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeroHeader(section: .checkup, title: L("Revisión"), subtitle: L("Lo que puedes recuperar de disco y memoria, revisado de una vez"))
                CheckupCallout()
                if let cleaning = model.checkupCleaning {
                    if cleaning.finished { CheckupSummaryPanel(cleaning: cleaning) }
                    else { CheckupCleaningPanel(cleaning: cleaning) }
                }
                if !model.checkupCleaningActive {
                    if model.checkupRunning || (model.checkupDate != nil && model.checkupCleaning == nil) || (model.checkupCleaning?.finished == true && !groups.isEmpty) {
                        CheckupGroupGrid(selected: model.checkupRunning ? nil : shownGroup) { chosenGroup = $0 }
                    }
                    if model.checkupDate != nil && !model.checkupRunning {
                        if let shownGroup {
                            CheckupGroupDetail(group: shownGroup) { confirming = true }
                        } else if model.checkupCleaning == nil {
                            EmptyHint(title: L("Todo en orden"), symbol: "checkmark.seal", message: L("No hay nada que valga la pena recuperar ahora mismo."))
                        }
                        if model.checkupDockerAsleep {
                            Label(L("Docker no está abierto: ábrelo y vuelve a revisar para medir sus imágenes y su caché."), systemImage: "info.circle")
                                .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
            }
            .padding(24)
            .animation(.easeOut(duration: 0.25), value: model.checkupCleaningActive)
        }
        .sheet(isPresented: $confirming) {
            CheckupConfirmSheet { confirming = false; Task { await model.applyCheckup() } } cancel: { confirming = false }
        }
    }
}

/// Before anything is deleted: every ticked item, by group, with what it means, and the total.
struct CheckupConfirmSheet: View {
    @Environment(AppModel.self) private var model
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        let chosen = model.checkupItems.filter { model.checkupSelection.contains($0.id) && $0.selectable }
        let groups = CheckupGroup.allCases.filter { g in chosen.contains { $0.group == g } }
        let disk = chosen.filter(\.group.isDisk).reduce(UInt64(0)) { $0 + $1.bytes }
        let memory = chosen.filter { !$0.group.isDisk }.reduce(UInt64(0)) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Esto es lo que se va a limpiar")).font(.system(size: 17, weight: .semibold))
                Text(memory > 0 ? L("%@ de disco y unos %@ de memoria, en %@ elementos.", Fmt.bytes(disk), Fmt.bytes(memory), "\(chosen.count)")
                                : L("%@ de disco, en %@ elementos.", Fmt.bytes(disk), "\(chosen.count)"))
                    .font(.callout).foregroundStyle(Theme.secondaryText)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups, id: \.self) { group in
                        let items = chosen.filter { $0.group == group }.sorted { $0.bytes > $1.bytes }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: group.symbol).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).frame(width: 16)
                                Text(group.title).font(.system(size: 13, weight: .semibold))
                                Spacer()
                                Text(group == .cpu ? plural(items.count, "%d proceso", "%d procesos") : Fmt.bytes(items.reduce(0) { $0 + $1.bytes }))
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                            }
                            Text(group.explanation).font(.system(size: 11))
                                .foregroundStyle(group.recoverable ? Theme.secondaryText : Theme.warning)
                                .fixedSize(horizontal: false, vertical: true).padding(.leading, 24)
                            VStack(spacing: 0) {
                                ForEach(items) { item in
                                    HStack(spacing: 8) {
                                        Text(item.title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        if let note = item.note {
                                            Text(note).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                                        }
                                        Text(item.figure).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondaryText)
                                            .frame(width: 70, alignment: .trailing)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                            .padding(.leading, 24)
                        }
                    }
                }
                .padding(20)
            }
            .frame(maxHeight: 420)
            Divider()
            HStack(spacing: 10) {
                Label(L("Lo que se borra no va a la papelera."), systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button(L("Cancelar"), action: cancel).keyboardShortcut(.cancelAction)
                Button(disk + memory > 0 ? L("Limpiar %@", Fmt.bytes(disk + memory)) : L("Aplicar"), action: confirm)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 560)
    }
}

/// While cleaning: every item in order, the one being done, and what each one gave back.
struct CheckupCleaningPanel: View {
    @Environment(AppModel.self) private var model
    let cleaning: CheckupCleaning

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Limpiando %@ de %@", "\(min(cleaning.rows.count, cleaning.rows.filter { $0.status != .pending }.count))", "\(cleaning.rows.count)"))
                            .font(.system(size: 14, weight: .semibold))
                        Text(cleaning.stopRequested ? L("Se detiene al terminar el elemento en curso…") : L("Cada elemento se comprueba otra vez justo antes de borrarlo."))
                            .font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                }
                ProgressView(value: cleaning.fraction).progressViewStyle(.linear).tint(Theme.success)
                    .animation(.easeOut(duration: 0.4), value: cleaning.fraction)
                VStack(spacing: 0) {
                    ForEach(cleaning.rows) { row in
                        CheckupCleaningRow(row: row)
                        if row.id != cleaning.rows.last?.id { Divider().padding(.leading, 30) }
                    }
                }
            }
        }
    }
}

private struct CheckupCleaningRow: View {
    let row: CheckupCleaning.Row

    var body: some View {
        HStack(spacing: 10) {
            Group {
                switch row.status {
                case .pending: Image(systemName: "circle").foregroundStyle(Theme.tertiaryText)
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(Theme.warning)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger)
                }
            }
            .font(.system(size: 13)).frame(width: 20, height: 20)
            Image(systemName: row.group.symbol).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 12, weight: row.status == .running ? .semibold : .regular))
                    .foregroundStyle(row.status == .pending ? Theme.secondaryText : .primary).lineLimit(1).truncationMode(.middle)
                if let reason {
                    Text(reason).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(figure).font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(isDone ? Theme.success : Theme.tertiaryText)
                .contentTransition(.numericText())
        }
        .padding(.vertical, 6)
        .animation(.easeOut(duration: 0.2), value: row.status)
    }

    private var isDone: Bool { if case .done = row.status { return true } else { return false } }

    private var reason: String? {
        switch row.status {
        case .running: return row.group == .cpu ? L("cerrando…") : L("borrando…")
        case .skipped(let why): return L("Sin tocar: %@", why)
        case .failed(let why): return why
        default: return nil
        }
    }

    private var figure: String {
        if row.group == .cpu { return isDone ? "✓" : "" }
        if case .done(let bytes) = row.status { return "−" + Fmt.bytes(bytes) }
        return Fmt.bytes(row.bytes)
    }
}

/// Once cleaning is over: what came back, by group, and what was left alone and why.
struct CheckupSummaryPanel: View {
    @Environment(AppModel.self) private var model
    let cleaning: CheckupCleaning
    @State private var showAll = false

    var body: some View {
        let untouched = cleaning.skipped + cleaning.failed
        let groups = CheckupGroup.allCases.compactMap { group -> (CheckupGroup, UInt64)? in
            let bytes = cleaning.rows.filter { $0.group == group }.reduce(UInt64(0)) { sum, row in
                if case .done(let b) = row.status { return sum + b } else { return sum }
            }
            return bytes > 0 ? (group, bytes) : nil
        }
        Panel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: untouched.isEmpty ? "checkmark.seal.fill" : "checkmark.seal")
                        .font(.system(size: 30)).foregroundStyle(untouched.isEmpty ? Theme.success : Theme.warning)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(cleaning.freedDisk > 0 ? L("Recuperaste %@", Fmt.bytes(cleaning.freedDisk)) : L("Limpieza terminada"))
                            .font(.system(size: 20, weight: .semibold).monospacedDigit())
                        Text(summaryLine).font(.callout).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Button(L("Listo")) { model.checkupCleaning = nil }
                }
                if !groups.isEmpty {
                    CardGrid(minimum: 250, spacing: 10, uniform: true) {
                        ForEach(groups, id: \.0) { group, bytes in
                            HStack(spacing: 8) {
                                Image(systemName: group.symbol).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).frame(width: 16)
                                Text(group.title).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text(Fmt.bytes(bytes)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Theme.success)
                                    .fixedSize().layoutPriority(1)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.secondaryText.opacity(0.08)))
                        }
                    }
                }
                if !untouched.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(plural(untouched.count, "%d elemento quedó sin tocar", "%d elementos quedaron sin tocar"))
                            .font(.system(size: 12, weight: .semibold)).padding(.bottom, 4)
                        ForEach(showAll ? untouched : Array(untouched.prefix(5))) { row in CheckupCleaningRow(row: row) }
                        if untouched.count > 5 {
                            ShowMoreButton(expanded: $showAll, hidden: untouched.count - 5)
                        }
                    }
                }
            }
        }
    }

    private var summaryLine: String {
        var parts = [plural(cleaning.doneCount, "%d elemento limpio", "%d elementos limpios")]
        if cleaning.freedMemory > 0 { parts.append(L("unos %@ de memoria", Fmt.bytes(cleaning.freedMemory))) }
        if let ended = cleaning.ended { parts.append(L("en %@", Fmt.duration(since: cleaning.started, now: ended))) }
        parts.append(L("disco libre: %@", Fmt.bytes(model.system.diskFree)))
        return parts.joined(separator: " · ")
    }
}

/// What each group holds so far: measured live while the checkup runs, a summary once it is done.
private struct CheckupGroupGrid: View {
    @Environment(AppModel.self) private var model
    /// The group shown below; nil while measuring, when the cards are only progress.
    var selected: CheckupGroup?
    var choose: (CheckupGroup) -> Void = { _ in }

    var body: some View {
        // Once measured, a group with nothing in it is not worth a card.
        let shown = CheckupGroup.allCases.filter { group in
            guard group != .xcode || model.xcodeAvailable else { return false }
            let live = model.liveCheckup(group)
            return live.state != .done || live.bytes > 0 || live.count > 0
        }
        CardGrid(minimum: 200, uniform: true) {
            ForEach(shown, id: \.self) { group in card(group) }
        }
        .animation(.easeOut(duration: 0.25), value: model.checkupStep)
    }

    private func card(_ group: CheckupGroup) -> some View {
        let live = model.liveCheckup(group)
        let measured = live.state == .done || live.bytes > 0
        let items = model.checkupItems.filter { $0.group == group && $0.selectable }
        let ticked = items.filter { model.checkupSelection.contains($0.id) }
        let tickedBytes = ticked.reduce(UInt64(0)) { $0 + $1.bytes }
        let isSelected = selected == group
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: group.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondaryText).frame(width: 18)
                Text(group.title).font(.system(size: 12, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if model.checkupRunning {
                    switch live.state {
                    case .pending: Image(systemName: "circle").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                    case .measuring: ProgressView().controlSize(.mini)
                    case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.success)
                    }
                } else if !items.isEmpty {
                    // Ticks the whole group from its card.
                    Toggle(sources: items.map { model.checkupBinding($0) }, isOn: \.self) { EmptyView() }
                        .toggleStyle(.checkbox).labelsHidden()
                        .help(L("Marca o desmarca todo el grupo"))
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(group == .cpu ? (live.count > 0 ? "\(model.checkupItems.filter { $0.group == .cpu }.compactMap(\.cpuPercent).max() ?? 0)%" : "—")
                                   : measured ? Fmt.bytes(live.bytes) : "—")
                    .font(.system(size: 22, weight: .semibold).monospacedDigit()).contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.7)
                if live.count > 0 {
                    Text(plural(live.count, "%d elemento", "%d elementos")).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                }
            }
            Group {
                if model.checkupRunning {
                    Text(live.state == .pending ? L("en espera") : live.state == .measuring ? L("midiendo…") : group == .cpu ? "CPU" : group.isDisk ? L("disco") : L("memoria"))
                        .foregroundStyle(Theme.tertiaryText)
                } else if group == .cpu {
                    Text(ticked.isEmpty ? L("la más alta, de media") : plural(ticked.count, "%d marcado", "%d marcados")).foregroundStyle(Theme.secondaryText)
                } else if tickedBytes > 0 {
                    Text(L("%@ marcado", Fmt.bytes(tickedBytes))).foregroundStyle(Theme.secondaryText)
                } else {
                    Text(items.isEmpty ? L("solo informativo") : L("nada marcado")).foregroundStyle(Theme.tertiaryText)
                }
            }
            .font(.system(size: 11)).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
        .glass(cornerRadius: 10)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.tint.opacity(isSelected ? 0.8 : 0), lineWidth: 1.5))
        .opacity(live.state == .pending && model.checkupRunning ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if !model.checkupRunning { choose(group) } }
        .help(model.checkupRunning ? "" : L("Ver lo que hay en %@", group.title))
    }
}

@MainActor
extension AppModel {
    enum CheckupLiveState { case pending, measuring, done }

    /// What a group holds right now: caches straight from the scan as it goes, the rest once their step has run.
    func liveCheckup(_ group: CheckupGroup) -> (bytes: UInt64, count: Int, state: CheckupLiveState) {
        if !checkupRunning {
            let items = checkupItems.filter { $0.group == group }
            return (items.reduce(0) { $0 + $1.bytes }, items.count, checkupDate == nil ? .pending : .done)
        }
        switch group {
        case .toolCaches, .projectBuilds, .dependencies, .history:
            let entries = (globalCaches + allProjectCaches).filter { CheckupRules.group(of: $0) == group && $0.sizeBytes > 0 }
            return (entries.reduce(0) { $0 + $1.sizeBytes }, entries.count, checkupStep == 0 ? .measuring : .done)
        case .abandoned, .worktrees:
            return (0, 0, checkupStep < 1 ? .pending : .measuring)
        case .docker:
            let items = checkupItems.filter { $0.group == .docker }
            return (items.reduce(0) { $0 + $1.bytes }, items.count, checkupStep < 2 ? .pending : checkupStep == 2 ? .measuring : .done)
        case .xcode:
            let items = checkupItems.filter { $0.group == .xcode }
            return (items.reduce(0) { $0 + $1.bytes }, items.count, checkupStep < 3 ? .pending : checkupStep == 3 ? .measuring : .done)
        case .leftovers, .swap, .leaks, .cpu:
            return (0, 0, checkupStep < 4 ? .pending : .measuring)
        }
    }
}

extension AppModel {
    func checkupBinding(_ item: CheckupItem) -> Binding<Bool> {
        Binding(get: { self.checkupSelection.contains(item.id) },
                set: { on in if on { self.checkupSelection.insert(item.id) } else { self.checkupSelection.remove(item.id) } })
    }
}

/// The chosen group: what it holds, each item with its tick, in a list of fixed height with its own scroll,
/// and the button that reviews and cleans everything ticked, always in sight.
private struct CheckupGroupDetail: View {
    @Environment(AppModel.self) private var model
    let group: CheckupGroup
    let clean: () -> Void
    /// Past this many rows the list scrolls inside the panel instead of stretching the page.
    private let visibleRows = 8

    var body: some View {
        let items = model.checkupItems.filter { $0.group == group }.sorted { $0.bytes > $1.bytes }
        let selectable = items.filter(\.selectable)
        let total = selectable.reduce(UInt64(0)) { $0 + $1.bytes }
        Panel {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    if selectable.isEmpty {
                        Image(systemName: group.symbol).font(.system(size: 13)).foregroundStyle(Theme.secondaryText).frame(width: 18)
                    } else {
                        Toggle(sources: selectable.map { model.checkupBinding($0) }, isOn: \.self) { EmptyView() }
                            .toggleStyle(.checkbox).labelsHidden()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(group.title).font(.system(size: 14, weight: .semibold))
                            Text("\(items.count)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Theme.tertiaryText)
                        }
                        Text(group.explanation).font(.system(size: 11)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if total > 0 {
                        Text(Fmt.bytes(total)).font(.system(size: 13, weight: .medium).monospacedDigit())
                    }
                }
                .padding(.bottom, 8)
                let list = VStack(spacing: 0) {
                    ForEach(items) { item in
                        Divider().padding(.leading, 28)
                        row(item)
                    }
                }
                if items.count > visibleRows {
                    ScrollView { list }.frame(height: CGFloat(visibleRows) * 44)
                } else {
                    list
                }
                Divider()
                HStack(spacing: 12) {
                    Text(L("%@ elementos marcados", "\(model.checkupSelection.count)")).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Button(L("Revisar y limpiar…"), action: clean)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(model.checkupSelection.isEmpty || model.checkupBusy)
                }
                .padding(.top, 12)
            }
        }
        .id(group)
    }

    private func row(_ item: CheckupItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: model.checkupBinding(item)).toggleStyle(.checkbox).labelsHidden()
                .disabled(!item.selectable)
                .opacity(item.selectable ? 1 : 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(item.detail).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let note = item.note {
                Text(note).font(.system(size: 11)).foregroundStyle(item.preselected ? Theme.secondaryText : Theme.warning).lineLimit(1)
            }
            Text(item.figure).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondaryText)
                .frame(width: 72, alignment: .trailing)
        }
        .frame(minHeight: 43)
    }
}
