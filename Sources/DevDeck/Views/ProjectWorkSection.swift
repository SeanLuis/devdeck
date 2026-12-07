import DevDeckCore
import SwiftUI

/// What is known about one project's repository, worked out once when the project is opened (never while drawing).
struct ProjectWork: Equatable {
    var repo: GitRepo?
    /// Last agent session in each worktree, by the worktree's path.
    var lastSession: [String: SessionEntry] = [:]
    /// Sessions that worked anywhere in the project, newest first.
    var sessions: [SessionEntry] = []
    var measured = false
    /// Builds and dependencies inside each extra worktree, by its path: what makes a worktree heavy.
    var builds: [String: [CacheEntry]] = [:]
}

extension AppModel {
    /// Reads a project's branches, worktrees and sessions. Quick first; the disk size of extra worktrees comes after.
    func loadProjectWork(root: String) async {
        guard projectWorkLoading != root else { return }
        if demo {
            projectWork[root] = demoProjectWork(root: root)
            return
        }
        projectWorkLoading = root
        defer { if projectWorkLoading == root { projectWorkLoading = nil } }
        if sessionLibrary.isEmpty { await loadSessions() }
        let (env, library) = (loginEnv, sessionLibrary)
        func build(measure: Bool) async -> ProjectWork {
            await Task.detached(priority: .utility) {
                var work = ProjectWork()
                work.repo = await GitWork.repo(containing: root, env: env, measure: measure)
                work.measured = measure
                if measure {
                    for tree in work.repo?.worktrees ?? [] where !tree.isMain && !tree.missing {
                        let found = await CacheScanner.scanProject(.named(root: tree.path)).filter { $0.kind != .agentData }
                        if !found.isEmpty { work.builds[tree.path] = found }
                    }
                }
                let trees = work.repo?.worktrees ?? []
                let base = (root as NSString).standardizingPath
                for entry in library {
                    let folder = (entry.folder as NSString).standardizingPath
                    let tree = trees.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
                    guard tree != nil || folder == base || folder.hasPrefix(base + "/") else { continue }
                    work.sessions.append(entry)
                    if let tree, work.lastSession[tree.path] == nil { work.lastSession[tree.path] = entry }
                }
                return work
            }.value
        }
        projectWork[root] = await build(measure: false)
        // Sizes only matter when there are extra worktrees to weigh.
        if (projectWork[root]?.repo?.worktrees.count ?? 0) > 1 { projectWork[root] = await build(measure: true) }
    }

    private func demoProjectWork(root: String) -> ProjectWork {
        func tree(_ path: String, _ branch: String, main: Bool = false, changes: Int = 0, ahead: Int = 0, days: Double, size: UInt64? = nil) -> GitWorktree {
            var t = GitWorktree(path: path)
            t.branch = branch; t.isMain = main; t.changes = changes; t.ahead = ahead
            t.lastCommit = Date().addingTimeInterval(-days * 86_400); t.sizeBytes = size
            return t
        }
        var work = ProjectWork(measured: true)
        var trees = [tree(root, "main", main: true, changes: 4, ahead: 1, days: 0.1)]
        if root.hasSuffix("storefront") {
            trees.append(tree(root + "/.claude/worktrees/checkout-tests", "agent/checkout-tests", changes: 12, days: 0.02, size: 640 << 20))
            trees.append(tree(root + "/.claude/worktrees/old-cart-api", "agent/old-cart-api", days: 26, size: 1_480 << 20))
        }
        work.repo = GitRepo(root: root, worktrees: trees)
        work.sessions = sessionLibrary.filter { $0.folder == root }
        if let first = work.sessions.first { work.lastSession[root] = first }
        return work
    }

    /// `force`: the person was told about commits main lacks and accepts losing them.
    func removeWorktree(_ worktree: GitWorktree, from repo: GitRepo, project root: String, force: Bool = false) async {
        let result = await GitWork.remove(worktree, from: repo, env: loginEnv, force: force)
        if result.ok {
            // Merged agent branch: nothing on it main lacks, so it goes too (`branch -d` refuses otherwise).
            if worktree.isSynced, let branch = worktree.branch, GitWork.agentBranchPrefixes.contains(where: { branch.hasPrefix($0) }) {
                _ = await GitWork.deleteBranches([branch], in: repo, env: loginEnv)
            }
            show(L("Worktree quitado: %@", worktree.branch ?? (worktree.path as NSString).lastPathComponent))
        } else {
            let detail = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            show(L("Git no lo quitó: %@", String(detail.suffix(180))))
        }
        await loadProjectWork(root: root)
    }

    /// Empties the builds and dependencies of a worktree; the worktree and its work stay.
    func cleanWorktreeBuilds(_ entries: [CacheEntry], project root: String) async {
        var freed: UInt64 = 0
        for entry in entries { freed += await clean(entry, report: false) }
        show(L("Builds del worktree borrados · %@ liberados", Fmt.bytes(freed)))
        await loadProjectWork(root: root)
    }

    /// Deletes agent branches already in the main checkout. `git branch -d` refuses any that is not.
    func deleteMergedBranches(in repo: GitRepo, project root: String) async {
        let deleted = await GitWork.deleteBranches(repo.mergedAgentBranches, in: repo, env: loginEnv)
        show(plural(deleted.count, "%d rama borrada", "%d ramas borradas"))
        await loadProjectWork(root: root)
    }

    /// Writes a worktree file's changes against main to a patch and opens it in the app for `.diff` files.
    /// A new file has no patch against main: the file itself opens.
    func openDiff(_ file: GitDiffFile, in worktree: GitWorktree, repo: GitRepo) async {
        let path = worktree.path + "/" + file.path
        guard file.status != "?" else { NSWorkspace.shared.open(URL(fileURLWithPath: path)); return }
        let patch = await GitWork.patch(of: file.path, in: worktree, against: repo.mainHead, env: loginEnv)
        guard !patch.isEmpty else { show(L("Sin diferencias en %@", file.path)); return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devdeck-diffs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = ((worktree.branch ?? worktree.head) + "-" + file.path).map { $0.isLetter || $0.isNumber || $0 == "." ? $0 : "-" }
        let url = folder.appendingPathComponent(String(name) + ".diff")
        do {
            try patch.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        } catch {
            show(L("No se pudo abrir el diff: %@", error.localizedDescription))
        }
    }

    /// Removes every worktree of the project already in main, idle and with no agent in it.
    func removeSyncedWorktrees(from repo: GitRepo, project root: String) async {
        let attended = Set(liveSessions.compactMap { GitWork.worktree(of: $0.cwd, in: [repo])?.path })
        let outcome = await GitWork.removeSynced(in: repo, attended: attended, env: loginEnv)
        let freed = outcome.removed.compactMap(\.sizeBytes).reduce(0, +)
        if outcome.refused.isEmpty {
            show(L("%d worktrees quitados · %@ liberados", outcome.removed.count, Fmt.bytes(freed)))
        } else {
            show(L("%d quitados, %d que git no quitó", outcome.removed.count, outcome.refused.count))
        }
        await loadProjectWork(root: root)
    }
}

/// What the panel tells about a worktree compared with the main checkout, in one pill.
enum WorktreeSync {
    case synced, unmerged(Int), uncommitted(Int)

    init(_ tree: GitWorktree) {
        if tree.changes > 0 { self = .uncommitted(tree.changes) }
        else if tree.unmergedCommits > 0 { self = .unmerged(tree.unmergedCommits) }
        else { self = .synced }
    }
}

/// The agents' side of a project: the branch and worktree each one works in, and the sessions to pick up again.
struct ProjectWorkSection: View {
    @Environment(AppModel.self) private var model
    let root: String
    @State private var allSessions = false

    var body: some View {
        let work = model.projectWork[root]
        VStack(alignment: .leading, spacing: 18) {
            if let repo = work?.repo {
                Panel(L("Ramas y worktrees")) {
                    VStack(alignment: .leading, spacing: 10) {
                        // Few open sessions against this project's few worktrees: cheap enough to match here.
                        let live = model.liveSessions
                        let attended = Set(live.compactMap { deepest($0.cwd, in: repo)?.path })
                        if let main = repo.main {
                            WorktreeRow(root: root, repo: repo, worktree: main, live: live.filter { attended.contains(main.path) && deepest($0.cwd, in: repo)?.path == main.path },
                                        last: work?.lastSession[main.path])
                        }
                        ForEach(repo.worktreesByOwner, id: \.owner) { entry in
                            let total = entry.worktrees.compactMap(\.sizeBytes).reduce(0, +)
                            HStack(spacing: 6) {
                                if let owner = entry.owner, owner != .person { AgentIcon(name: owner.rawValue, size: 16) }
                                else { Image(systemName: "arrow.triangle.branch").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).frame(width: 16) }
                                Text(ownerTitle(entry.owner, count: entry.worktrees.count)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                                Spacer()
                                if total > 0 { Text(Fmt.bytes(total)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.tertiaryText).frame(width: 70, alignment: .trailing) }
                            }
                            .padding(.top, 6)
                            ForEach(entry.worktrees) { worktree in
                                WorktreeRow(root: root, repo: repo, worktree: worktree,
                                            live: live.filter { deepest($0.cwd, in: repo)?.path == worktree.path },
                                            last: work?.lastSession[worktree.path], builds: work?.builds[worktree.path] ?? [])
                                    .padding(.leading, 14)
                            }
                        }
                        let synced = repo.worktrees.filter { ($0.isSynced || $0.missing) && !$0.locked && !attended.contains($0.path) }
                        if synced.count > 1 {
                            let bytes = synced.compactMap(\.sizeBytes).reduce(0, +)
                            HStack {
                                Spacer()
                                KillButton(title: L("¿Quitar %d worktrees ya mezclados?", synced.count),
                                           message: L("Todo lo que tienen ya está en %@: no se pierde ningún commit ni cambio. Se liberan %@.", repo.main?.branch ?? "main", Fmt.bytes(bytes)),
                                           label: L("Quitar los %d ya mezclados (%@)", synced.count, Fmt.bytes(bytes))) {
                                    await model.removeSyncedWorktrees(from: repo, project: root)
                                }
                                .buttonStyle(.pill)
                            }
                            .padding(.top, 4)
                        }
                        if !repo.mergedAgentBranches.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.triangle.merge").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).frame(width: 16)
                                Text(plural(repo.mergedAgentBranches.count, "%d rama de agente ya mezclada", "%d ramas de agentes ya mezcladas"))
                                    .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                                    .help(repo.mergedAgentBranches.joined(separator: "\n"))
                                Spacer()
                                KillButton(title: L("¿Borrar %d ramas ya mezcladas?", repo.mergedAgentBranches.count),
                                           message: L("Todo lo que tienen ya está en %@ y ningún worktree las usa. Git se niega a borrar cualquiera que no lo esté.", repo.main?.branch ?? "main"),
                                           label: L("Borrar ramas")) {
                                    await model.deleteMergedBranches(in: repo, project: root)
                                }
                                .buttonStyle(.pill)
                            }
                            .padding(.top, 6)
                        }
                    }
                }
            }
            if let sessions = work?.sessions, !sessions.isEmpty {
                Panel(L("Sesiones de agentes aquí")) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(sessions.prefix(allSessions ? 30 : 4)) { SessionRow(entry: $0, hit: nil) }
                        if sessions.count > 4, !allSessions {
                            Button(L("Ver %d más", sessions.count - 4)) { withAnimation(.easeOut(duration: 0.15)) { allSessions = true } }.buttonStyle(.pill)
                                .help(L("Muestra hasta 30 sesiones de agentes en este proyecto"))
                        }
                    }
                }
            }
        }
        .task(id: root) { await model.loadProjectWork(root: root) }
    }

    private func deepest(_ folder: String, in repo: GitRepo) -> GitWorktree? {
        repo.worktrees.filter { folder == $0.path || folder.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
    }

    private func ownerTitle(_ owner: WorktreeOwner?, count: Int) -> String {
        switch owner {
        case .person: return plural(count, "%d worktree manual", "%d worktrees manuales")
        case .some(let agent): return L("Worktrees de %@ (%d)", agent.rawValue, count)
        case nil: return plural(count, "%d worktree fuera del proyecto", "%d worktrees fuera del proyecto")
        }
    }
}

struct WorktreeRow: View {
    @Environment(AppModel.self) private var model
    let root: String
    let repo: GitRepo
    let worktree: GitWorktree
    let live: [LiveAgentSession]
    let last: SessionEntry?
    var builds: [CacheEntry] = []
    @State private var showDiff = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row
            if showDiff, !worktree.diff.isEmpty { DiffList(worktree: worktree, repo: repo) }
        }
    }

    private var row: some View {
        let leftover = worktree.isLeftover(hasSession: !live.isEmpty)
        return HStack(alignment: .center, spacing: 10) {
            Circle().fill(live.contains(where: \.isBusy) ? Theme.success : live.isEmpty ? Theme.ink(0.18) : Theme.warning).frame(width: 7, height: 7)
                .help(live.contains(where: \.isBusy) ? L("Un agente está trabajando aquí ahora")
                      : live.isEmpty ? L("Ningún agente abierto aquí") : L("Hay un agente abierto aquí, esperando"))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(worktree.branch ?? L("sin rama (%@)", worktree.head)).font(.system(size: 13, weight: .medium, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    let main = repo.main?.branch ?? "main"
                    if worktree.isMain {
                        Pill(text: L("principal")).help(L("La carpeta original del repositorio; los worktrees se comparan con ella"))
                        if worktree.changes > 0 {
                            Pill(text: plural(worktree.changes, "%d cambio sin confirmar", "%d cambios sin confirmar"), color: Theme.warning)
                                .help(L("Archivos modificados o nuevos que aún no están en ningún commit"))
                        }
                    } else if worktree.missing {
                        Pill(text: L("carpeta borrada"), color: Theme.danger)
                            .help(L("Git aún lo tiene registrado pero su carpeta ya no existe. Quitarlo solo limpia el registro."))
                    } else {
                        // One pill says where it stands against main; a second only when it is also going stale.
                        switch WorktreeSync(worktree) {
                        case .synced:
                            Pill(text: L("todo en %@", main), color: Theme.success)
                                .help(L("Todo lo que hay aquí ya está en %@. Quitarlo no pierde nada y libera su espacio.", main))
                        case .unmerged(let n):
                            Pill(text: plural(n, "%d commit sin mezclar", "%d commits sin mezclar"), color: Theme.warning)
                                .help(L("Commits hechos aquí que %@ no tiene. Mézclalos antes de quitarlo o se pueden perder.", main))
                        case .uncommitted(let n):
                            Pill(text: plural(n, "%d cambio sin confirmar", "%d cambios sin confirmar"), color: Theme.warning)
                                .help(L("Archivos modificados o nuevos que aún no están en ningún commit. Git no deja quitarlo así."))
                        }
                        if leftover {
                            Pill(text: L("sin uso"), color: Theme.danger)
                                .help(L("Sin cambios pendientes, sin agente abierto y sin commits en más de 14 días: probablemente sobra"))
                        }
                    }
                }
                Text(caption).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if !worktree.isMain, !worktree.missing, !worktree.diff.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.15)) { showDiff.toggle() } } label: {
                    HStack(spacing: 4) {
                        Text(plural(worktree.diff.count, "%d archivo", "%d archivos") + (worktree.diffTruncated ? "+" : ""))
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(showDiff ? 90 : 0))
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.pill).controlSize(.small).help(L("Muestra los archivos que difieren de %@ (A nuevo, M modificado, D borrado, ? sin seguimiento)", repo.main?.branch ?? "main"))
            }
            Text(worktree.sizeBytes.map(Fmt.bytes) ?? "").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondaryText)
                .frame(width: 70, alignment: .trailing)
                .help(worktree.isMain ? "" : L("Lo que ocupa en disco esta copia, con sus dependencias y builds"))
            RowActions(slots: 4) {
            if !builds.isEmpty, live.isEmpty {
                let bytes = builds.reduce(0) { $0 + $1.sizeBytes }
                KillButton(title: L("¿Borrar los builds de %@?", worktree.branch ?? (worktree.path as NSString).lastPathComponent),
                           message: L("Se borran %@ (%@). El código y los commits se quedan; se regeneran al instalar o compilar.",
                                      builds.map(\.label).joined(separator: ", "), Fmt.bytes(bytes)),
                           label: L("Borrar builds (%@)", Fmt.bytes(bytes)), compact: true, symbol: "paintbrush") {
                    await model.cleanWorktreeBuilds(builds, project: root)
                }
                .buttonStyle(.icon(tint: Theme.warning))
            }
            if !worktree.isMain, !worktree.missing {
                Button { model.openTerminal(at: worktree.path) } label: { Image(systemName: "terminal") }
                    .buttonStyle(.icon).help(L("Abre una terminal en la carpeta de este worktree"))
                Button { Task { await model.openAgent(in: worktree.path) } } label: { Image(systemName: "sparkle") }
                    .buttonStyle(.icon).help(L("Abre Claude Code en esta carpeta, con la cuenta de este proyecto"))
            }
            if !worktree.isMain, live.isEmpty {
                let name = worktree.branch ?? (worktree.path as NSString).lastPathComponent
                let main = repo.main?.branch ?? "main"
                let unmerged = worktree.unmergedCommits
                KillButton(title: L("¿Quitar el worktree %@?", name),
                           message: unmerged > 0
                               ? L("Tiene %d commit(s) que %@ no tiene%@. Si no están en otra rama, se pierden al quitarlo.", unmerged, main,
                                   worktree.branch == nil ? L(" y no hay rama que los guarde") : "")
                               : worktree.isSynced && GitWork.agentBranchPrefixes.contains(where: { (worktree.branch ?? "").hasPrefix($0) })
                               ? L("Se borra su carpeta y su rama %@. Todo lo que tenían ya está en %@: no se pierde nada.", worktree.branch ?? "", main)
                               : L("Se borra su carpeta; la rama y sus commits se quedan. Git se niega si hay cambios sin confirmar."),
                           label: L("Quitar worktree"), compact: true, symbol: "trash") {
                    await model.removeWorktree(worktree, from: repo, project: root, force: unmerged > 0)
                }
                // Red when removing it is the obvious move; warning when it would lose work.
                .buttonStyle(.icon(tint: leftover || worktree.isSynced ? Theme.danger : worktree.holdsWork ? Theme.warning : .primary))
            }
            }
        }
    }

    private var caption: String {
        var parts: [String] = []
        if let busy = live.first(where: \.isBusy) {
            parts.append(L("%@ trabajando", "Claude Code") + (busy.name.map { " · " + $0 } ?? ""))
        } else if !live.isEmpty {
            parts.append(L("%@ abierto, en espera", "Claude Code"))
        } else if let last {
            parts.append("\(last.agent) · \(last.title) · \(relative(last.modified))")
        }
        if let commit = worktree.lastCommit { parts.append(L("último commit %@", relative(commit))) }
        if worktree.ahead > 0 { parts.append(L("%d por subir", worktree.ahead)) }
        if worktree.behind > 0 { parts.append(L("%d por detrás", worktree.behind)) }
        if !worktree.isMain, worktree.behindMain > 0 { parts.append(L("%d por detrás de %@", worktree.behindMain, repo.main?.branch ?? "main")) }
        if !worktree.isMain { parts.append((worktree.path as NSString).lastPathComponent) }
        return parts.isEmpty ? Fmt.tilde(worktree.path) : parts.joined(separator: " · ")
    }
}

/// The files a worktree changes against the main checkout, committed or not.
struct DiffList: View {
    @Environment(AppModel.self) private var model
    let worktree: GitWorktree
    let repo: GitRepo

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(worktree.diff, id: \.self) { file in
                DiffFileRow(file: file, color: color(file.status)) {
                    Task { await model.openDiff(file, in: worktree, repo: repo) }
                }
            }
            if worktree.diffTruncated {
                Text(L("Solo los primeros %d; el resto en la terminal.", GitWork.diffLimit)).font(.system(size: 10)).foregroundStyle(Theme.tertiaryText)
            }
        }
        .padding(.leading, 17)
        .padding(.bottom, 4)
    }

    private func color(_ status: String) -> Color {
        switch status {
        case "A", "?": return Theme.success
        case "D": return Theme.danger
        default: return Theme.warning
        }
    }
}

/// One changed file: click it to see what changed against main.
private struct DiffFileRow: View {
    let file: GitDiffFile
    let color: Color
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(file.status).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(color).frame(width: 12)
                Text(file.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(hovering ? Theme.ink(0.95) : Theme.ink(0.75))
                    .underline(hovering)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(file.status == "?" ? L("Archivo nuevo: lo abre") : L("Abre los cambios de este archivo frente a la rama principal"))
    }
}
