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
        case swap(SwapReliefOption)
        case restartLeak(groupID: String)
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

    var selectable: Bool { if case .none = action { return false } else { return true } }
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
        }
    }
}

@MainActor
extension AppModel {
    var checkupRunning: Bool { checkupProgress != nil }

    /// Roots of the projects that looked parked at the last checkup, with when they were last touched.
    private static var abandonedRoots: [String: Date] = [:]
    /// Repositories with extra worktrees, as measured at the last checkup.
    private static var worktreeRepos: [GitRepo] = []

    /// Every repository DevDeck knows with worktrees under it, each worktree measured and compared with main.
    func scanWorktreeRepos(progress: Bool = false) async -> [GitRepo] {
        let roots = Array(Set(projectsList.compactMap(\.parent))).sorted()
        var repos: [GitRepo] = []
        for (index, root) in roots.enumerated() {
            if progress { checkupProgress = L("Worktrees %@ de %@: %@", "\(index + 1)", "\(roots.count)", (root as NSString).lastPathComponent) }
            let env = loginEnv
            if let repo = await Task.detached(priority: .utility, operation: { await GitWork.repo(containing: root, env: env, measure: true) }).value,
               repo.worktrees.count > 1 { repos.append(repo) }
        }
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
        guard !checkupRunning else { return }
        checkupResult = nil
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
            var note: String?
            if let first = users.first { note = L("Lo usa %@", first.1.label) }
            else if let parkedSince { note = L("sin tocar desde hace %@", Fmt.duration(since: parkedSince)) }
            else if !entry.safe { note = entry.regenerate.isEmpty || entry.regenerate == "—" ? nil : L("Para recuperarlo: %@", L(entry.regenerate)) }
            let project = entry.projectRoot.map { ($0 as NSString).lastPathComponent }
            items.append(CheckupItem(id: "cache:" + entry.path, group: group,
                                     title: project.map { "\($0) · \(entry.relativePath)" } ?? L(entry.label),
                                     detail: L(entry.note), bytes: entry.sizeBytes, note: note,
                                     preselected: parkedSince == nil && CheckupRules.preselected(entry, inUse: !users.isEmpty), action: .cache(entry)))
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
        return items
    }

    /// Does what is ticked, one by one, and says how much came back.
    func applyCheckup() async {
        let chosen = checkupItems.filter { checkupSelection.contains($0.id) && $0.selectable }
        guard !chosen.isEmpty, !checkupRunning else { return }
        var disk: UInt64 = 0
        var failures: [String] = []
        var skipped: [String] = []
        var leftovers: [AgentLeftover] = []
        var swaps: [SwapReliefOption] = []
        var done: Set<String> = []
        for (index, item) in chosen.enumerated() {
            checkupProgress = L("%@ de %@: %@", "\(index + 1)", "\(chosen.count)", item.title)
            switch item.action {
            case .cache(let entry):
                // Measured at checkup time; a server may have started on it since.
                if let user = services(using: entry).first {
                    skipped.append(L("%@ (lo usa %@ ahora)", item.title, user.1.label)); continue
                }
                let freed = await clean(entry, report: false)
                disk += freed
                if freed > 0 || !FileManager.default.fileExists(atPath: entry.path) { done.insert(item.id) } else { failures.append(item.title) }
            case .dockerBuildCache, .dockerImages:
                guard let path = dockerPath else { failures.append(item.title); continue }
                let ok: Bool
                if case .dockerBuildCache = item.action { ok = await DockerDisk.pruneBuildCache(docker: path, env: loginEnv) }
                else { ok = await DockerDisk.pruneUnusedImages(docker: path, env: loginEnv) }
                if ok { disk += item.bytes; done.insert(item.id) } else { failures.append(item.title) }
            case .xcode(let action):
                let ok = await performXcode(action)
                if ok { disk += item.bytes; done.insert(item.id) } else { failures.append(item.title) }
            case .worktree(let tree, let repo):
                // Measured at checkup time: re-read it, since an agent may have committed there since.
                let fresh = await GitWork.repo(containing: repo.root, env: loginEnv, measure: false)
                guard let now = fresh?.worktrees.first(where: { $0.path == tree.path }), now.isSynced || now.missing else {
                    skipped.append(L("%@ (tiene trabajo nuevo)", item.title)); continue
                }
                let result = await GitWork.remove(now, from: repo, env: loginEnv)
                if result.ok {
                    disk += item.bytes; done.insert(item.id)
                    if let branch = now.branch, GitWork.agentBranchPrefixes.contains(where: { branch.hasPrefix($0) }) {
                        _ = await GitWork.deleteBranches([branch], in: repo, env: loginEnv)
                    }
                } else { failures.append(item.title) }
            case .leftover(let leftover):
                leftovers.append(leftover); done.insert(item.id)
            case .swap(let option):
                swaps.append(option); done.insert(item.id)
            case .restartLeak(let id):
                if let group = snapshot.group(id) { for service in group.services { await restart(service: service, in: group) } }
                done.insert(item.id)
            case .none:
                break
            }
        }
        let memory = chosen.filter { done.contains($0.id) && !$0.group.isDisk }.reduce(UInt64(0)) { $0 + $1.bytes }
        if !leftovers.isEmpty {
            checkupProgress = L("Cerrando procesos de agentes…")
            await close(leftovers: leftovers)
        }
        if !swaps.isEmpty {
            checkupProgress = L("Liberando swap…")
            await applySwapRelief(swaps)
        }
        if chosen.contains(where: { if case .xcode = $0.action { return true } else { return false } }) { await refreshXcode() }
        var parts: [String] = []
        if disk > 0 { parts.append(L("%@ de disco", Fmt.bytes(disk))) }
        if memory > 0 { parts.append(L("unos %@ de memoria", Fmt.bytes(memory))) }
        var message = parts.isEmpty ? L("Hecho.") : L("Recuperado: %@.", parts.joined(separator: L(" y ")))
        if !skipped.isEmpty { message += " " + L("Sin tocar: %@.", skipped.joined(separator: ", ")) }
        if !failures.isEmpty { message += " " + L("No se pudo con: %@.", failures.joined(separator: ", ")) }
        checkupResult = message
        checkupItems.removeAll { done.contains($0.id) }
        checkupSelection.subtract(done)
        checkupProgress = nil
        show(message)
        pushAlert(AlertEvent(title: L("Revisión"), message: message, severity: failures.isEmpty && skipped.isEmpty ? .info : .warning))
    }
}

/// Everything that can be got back, measured at once, with the safe things ticked and nothing done without a click.
struct CheckupView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeroHeader(section: .checkup, title: L("Revisión"), subtitle: L("Lo que puedes recuperar de disco y memoria, revisado de una vez"))
                CheckupCallout()
                if model.checkupDate != nil || model.checkupRunning {
                    CheckupGroupGrid()
                }
                if model.checkupDate != nil {
                    results
                }
            }
            .padding(24)
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming) {
            Button(L("Limpiar")) { Task { await model.applyCheckup() } }
        } message: {
            Text(L("Se hace lo marcado, uno por uno. Lo que se borra de disco no va a la papelera."))
        }
    }

    @ViewBuilder
    private var results: some View {
        let disk = model.checkupSelectedBytes(disk: true)
        let memory = model.checkupSelectedBytes(disk: false)
        if let result = model.checkupResult {
            Label(result, systemImage: "checkmark.circle.fill")
                .font(.system(size: 13)).foregroundStyle(Theme.success)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glass(cornerRadius: 10)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
            StatCard(title: L("Disco que recuperas"), value: Fmt.bytes(disk), subtitle: L("con lo marcado"), symbol: "internaldrive", tint: Theme.success)
            StatCard(title: L("Memoria que recuperas"), value: Fmt.bytes(memory), subtitle: L("aproximado"), symbol: "memorychip")
            StatCard(title: L("Disco libre"), value: Fmt.bytes(model.system.diskFree),
                     subtitle: model.checkupDate.map { L("revisado %@", relative($0)) } ?? "", symbol: "externaldrive")
        }
        let groups = CheckupGroup.allCases.filter { group in model.checkupItems.contains { $0.group == group } }
        if groups.isEmpty && !model.checkupRunning {
            EmptyHint(title: L("Todo en orden"), symbol: "checkmark.seal", message: L("No hay nada que valga la pena recuperar ahora mismo."))
        }
        ForEach(groups, id: \.self) { group in
            CheckupGroupPanel(group: group)
        }
        if model.checkupDockerAsleep {
            Label(L("Docker no está abierto: ábrelo y vuelve a revisar para medir sus imágenes y su caché."), systemImage: "info.circle")
                .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
        }
        if !groups.isEmpty {
            HStack(spacing: 12) {
                Spacer()
                Text(L("%@ elementos marcados", "\(model.checkupSelection.count)")).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                Button(L("Limpiar lo marcado")) { confirming = true }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(model.checkupSelection.isEmpty || model.checkupRunning)
            }
        }
    }

    private var confirmTitle: String {
        var parts: [String] = []
        let disk = model.checkupSelectedBytes(disk: true), memory = model.checkupSelectedBytes(disk: false)
        if disk > 0 { parts.append(L("%@ de disco", Fmt.bytes(disk))) }
        if memory > 0 { parts.append(L("unos %@ de memoria", Fmt.bytes(memory))) }
        return parts.isEmpty ? L("¿Limpiar lo marcado?") : L("¿Recuperar %@?", parts.joined(separator: L(" y ")))
    }
}

/// What each group holds so far: measured live while the checkup runs, a summary once it is done.
private struct CheckupGroupGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
            ForEach(CheckupGroup.allCases.filter { $0 != .xcode || model.xcodeAvailable }, id: \.self) { group in
                let live = model.liveCheckup(group)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: group.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondaryText).frame(width: 18)
                        Text(group.title).font(.system(size: 12, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        switch live.state {
                        case .pending: Image(systemName: "circle").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                        case .measuring: ProgressView().controlSize(.mini)
                        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(live.count > 0 ? Theme.success : Theme.tertiaryText)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(live.state == .pending ? "—" : Fmt.bytes(live.bytes))
                            .font(.system(size: 22, weight: .semibold).monospacedDigit()).contentTransition(.numericText())
                        if live.count > 0 {
                            Text(L("%@ elementos", "\(live.count)")).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                        }
                    }
                    Text(live.state == .done && live.count == 0 ? L("Nada que recuperar") : group.isDisk ? L("disco") : L("memoria"))
                        .font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glass(cornerRadius: 10)
                .opacity(live.state == .pending ? 0.6 : 1)
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.checkupStep)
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
        case .leftovers, .swap, .leaks:
            return (0, 0, checkupStep < 4 ? .pending : .measuring)
        }
    }
}

/// One group: a checkbox for all of it, its total, and its items when opened.
private struct CheckupGroupPanel: View {
    @Environment(AppModel.self) private var model
    let group: CheckupGroup
    @State private var expanded: Bool?

    var body: some View {
        let items = model.checkupItems.filter { $0.group == group }.sorted { $0.bytes > $1.bytes }
        let selectable = items.filter(\.selectable)
        let total = items.filter(\.selectable).reduce(UInt64(0)) { $0 + $1.bytes }
        let open = expanded ?? (items.count <= 4)
        Panel {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    if selectable.isEmpty {
                        Image(systemName: group.symbol).font(.system(size: 13)).foregroundStyle(Theme.secondaryText).frame(width: 18)
                    } else {
                        Toggle(sources: selectable.map(binding), isOn: \.self) { EmptyView() }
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
                    Button { expanded = !open } label: {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(open ? L("Ocultar") : L("Ver detalle"))
                }
                if open {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            Divider().padding(.leading, 28)
                            row(item)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .animation(.easeOut(duration: 0.15), value: open)
        }
    }

    private func binding(_ item: CheckupItem) -> Binding<Bool> {
        Binding(get: { model.checkupSelection.contains(item.id) },
                set: { on in if on { model.checkupSelection.insert(item.id) } else { model.checkupSelection.remove(item.id) } })
    }

    private func row(_ item: CheckupItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: binding(item)).toggleStyle(.checkbox).labelsHidden()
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
            Text(Fmt.bytes(item.bytes)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondaryText)
                .frame(width: 72, alignment: .trailing)
            Color.clear.frame(width: 20, height: 1)
        }
        .padding(.vertical, 7)
    }
}
