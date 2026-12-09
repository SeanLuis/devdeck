import Foundation

/// How sure we are that something can go.
public enum AdviceLevel: String, Sendable, CaseIterable {
    /// Comes back on its own or nothing uses it: delete without a second thought.
    case safe
    /// Deleting costs something the user may or may not care about: their call.
    case decide
    /// Does not come back, or is in use: better left alone.
    case keep
}

/// One recommendation about what Xcode leaves on disk, with the actions that carry it out.
public struct XcodeAdvice: Sendable, Identifiable {
    public let id: String
    public let level: AdviceLevel
    public let title: String
    public let reason: String
    public let bytes: UInt64
    public let actions: [XcodeCheckupItem.Action]

    public init(id: String, level: AdviceLevel, title: String, reason: String, bytes: UInt64, actions: [XcodeCheckupItem.Action] = []) {
        self.id = id; self.level = level; self.title = title; self.reason = reason; self.bytes = bytes; self.actions = actions
    }
}

/// Reads a report and says what to delete, what to think about, and what to leave.
public enum XcodeAdvisor {
    /// Builds of projects untouched this long are not worth keeping.
    public static let staleBuild: TimeInterval = 30 * 86400
    /// Below this a folder is not worth a line.
    public static let minimum: UInt64 = 200 << 20

    public static func advice(_ report: XcodeReport, now: Date = Date()) -> [XcodeAdvice] {
        var out: [XcodeAdvice] = []
        let sims = report.simulators

        // Safe: orphan runtimes.
        let orphans = report.orphanRuntimes
        if !orphans.isEmpty {
            let bytes = orphans.reduce(0) { $0 + $1.sizeBytes }
            out.append(XcodeAdvice(id: "runtimes:orphan", level: .safe,
                                   title: orphans.count == 1 ? L("1 runtime que ningún simulador usa (%@)", orphans[0].name) : L("%@ runtimes que ningún simulador usa", "\(orphans.count)"),
                                   reason: L("Nada depende de ellos. Si un día te hace falta uno, Xcode lo descarga de nuevo en unos minutos."),
                                   bytes: bytes, actions: orphans.map { .deleteRuntime($0) }))
        }

        // Safe: simulators that cannot boot.
        let unavailable = sims.filter { !$0.isAvailable }
        if !unavailable.isEmpty {
            out.append(XcodeAdvice(id: "sims:unavailable", level: .safe,
                                   title: L("%@ simuladores que ya no pueden arrancar", "\(unavailable.count)"),
                                   reason: L("Su versión de iOS ya no está instalada. Solo ocupan sitio."),
                                   bytes: unavailable.reduce(0) { $0 + $1.dataPathSize }, actions: [.deleteUnavailable]))
        }

        // Decide: duplicates of the same device and version; the least used one can go.
        let groups = Dictionary(grouping: sims.filter(\.isAvailable)) { "\($0.name)|\($0.runtimeIdentifier)" }
        for (_, twins) in groups where twins.count > 1 {
            // The booted one is the one kept; among the rest, the most recently used.
            let sorted = twins.sorted {
                $0.isBooted != $1.isBooted ? $0.isBooted : ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast)
            }
            let spare = Array(sorted.dropFirst()).filter { !$0.isBooted }
            guard !spare.isEmpty else { continue }
            out.append(XcodeAdvice(id: "sims:dup:" + sorted[0].udid, level: .decide,
                                   title: L("%@ copias de “%@” con %@", "\(twins.count)", sorted[0].name, sorted[0].runtimeName),
                                   reason: L("Son el mismo dispositivo. Se conserva la más reciente; las otras pierden sus apps y datos."),
                                   bytes: spare.reduce(0) { $0 + $1.dataPathSize }, actions: spare.map { .deleteSimulator($0) }))
        }

        // Decide: idle simulators.
        let dupUdids = Set(out.flatMap(\.actions).compactMap { if case .deleteSimulator(let s) = $0 { return s.udid } else { return nil } })
        let idle = sims.filter { sim in
            sim.isAvailable && !sim.isBooted && sim.dataPathSize > 100 << 20 && !dupUdids.contains(sim.udid)
                && (sim.lastUsedAt.map { now.timeIntervalSince($0) > XcodeProbe.idleAfter } ?? true)
        }
        if !idle.isEmpty {
            out.append(XcodeAdvice(id: "sims:idle", level: .decide,
                                   title: L("%@ simuladores sin usar en %@ días", "\(idle.count)", "\(Int(XcodeProbe.idleAfter / 86400))"),
                                   reason: L("Crear otro igual es gratis, pero las apps y datos que tengan dentro no vuelven. Si no recuerdas para qué eran, sobran."),
                                   bytes: idle.reduce(0) { $0 + $1.dataPathSize }, actions: idle.map { .deleteSimulator($0) }))
        }

        // Keep: simulators in use.
        let active = sims.filter { $0.isAvailable && !idle.contains($0) && !dupUdids.contains($0.udid) }
        if !active.isEmpty {
            out.append(XcodeAdvice(id: "sims:active", level: .keep, title: L("%@ simuladores que usas", "\(active.count)"),
                                   reason: L("Han arrancado hace poco o están encendidos: son tu entorno de pruebas."),
                                   bytes: active.reduce(0) { $0 + $1.dataPathSize }))
        }

        // Keep: runtimes with simulators on them.
        let used = report.runtimes.filter { !report.simulators(on: $0).isEmpty }
        if !used.isEmpty {
            out.append(XcodeAdvice(id: "runtimes:used", level: .keep, title: L("%@ runtimes en uso", "\(used.count)"),
                                   reason: L("Tus simuladores dependen de ellos; sin su runtime no arrancan."),
                                   bytes: used.reduce(0) { $0 + $1.sizeBytes }))
        }

        for folder in report.folders {
            switch (folder.label, folder.kind) {
            case ("DerivedData", _):
                let stale = folder.items.filter { $0.modified.map { now.timeIntervalSince($0) > staleBuild } ?? false }
                let staleBytes = stale.reduce(0) { $0 + $1.sizeBytes }
                if staleBytes >= minimum {
                    out.append(XcodeAdvice(id: "derived:stale", level: .safe,
                                           title: L("Builds de %@ proyectos que no tocas desde hace un mes", "\(stale.count)"),
                                           reason: L("DerivedData se regenera solo. El próximo build de esos proyectos tarda un poco más, nada más."),
                                           bytes: staleBytes, actions: stale.map { .remove(path: $0.path, label: XcodeProbe.displayName($0.name, label: folder.label)) }))
                }
                let fresh = folder.sizeBytes - min(staleBytes, folder.sizeBytes)
                if fresh >= minimum {
                    out.append(XcodeAdvice(id: "derived:fresh", level: .keep, title: L("Builds de los proyectos en los que trabajas"),
                                           reason: L("Se pueden borrar, pero volver a compilarlos desde cero cuesta tiempo. Hazlo solo si un build se comporta raro."),
                                           bytes: fresh))
                }
            case (_, .deviceSupport):
                // Keep the newest symbols of each device; the older versions of that same device can go.
                let byModel = Dictionary(grouping: folder.items) { $0.name.split(separator: " ").first.map(String.init) ?? $0.name }
                var old: [XcodeFolderItem] = []
                for (_, versions) in byModel where versions.count > 1 {
                    let sorted = versions.sorted { versionKey($0.name).lexicographicallyPrecedes(versionKey($1.name)) }
                    old.append(contentsOf: sorted.dropLast())
                }
                let oldBytes = old.reduce(0) { $0 + $1.sizeBytes }
                if oldBytes >= minimum {
                    out.append(XcodeAdvice(id: "support:old:" + folder.label, level: .safe,
                                           title: L("%@: símbolos antiguos de dispositivos que ya tienen otros más nuevos", folder.label),
                                           reason: L("De cada dispositivo se guarda la versión más reciente. Las anteriores solo sirven para depurar ese iPhone con un iOS que ya no lleva."),
                                           bytes: oldBytes, actions: old.map { .remove(path: $0.path, label: $0.name) }))
                }
                let rest = folder.sizeBytes - min(oldBytes, folder.sizeBytes)
                if rest >= minimum {
                    out.append(XcodeAdvice(id: "support:current:" + folder.label, level: .decide,
                                           title: L("%@: símbolos actuales de %@ dispositivos", folder.label, "\(max(byModel.count, 1))"),
                                           reason: L("Sirven para depurar en esos dispositivos. Si ya no los conectas, sobran; si los conectas, Xcode los vuelve a copiar en unos minutos."),
                                           bytes: rest))
                }
            case (_, .artifacts):
                if folder.sizeBytes >= minimum {
                    out.append(XcodeAdvice(id: "artifacts:" + folder.label, level: .keep, title: folder.label,
                                           reason: L("Son tus builds publicadas con sus dSYM. Sin ellos no puedes leer los crashes de esas versiones. No se recuperan."),
                                           bytes: folder.sizeBytes))
                }
            case (_, .cache):
                if folder.sizeBytes >= minimum {
                    out.append(XcodeAdvice(id: "cache:" + folder.label, level: .safe, title: folder.label,
                                           reason: L("%@. %@.", L(folder.note), L(folder.regenerate)),
                                           bytes: folder.sizeBytes, actions: [.empty(path: folder.path, label: folder.label)]))
                }
            }
        }

        let order: [AdviceLevel] = [.safe, .decide, .keep]
        return out.sorted { a, b in
            let la = order.firstIndex(of: a.level)!, lb = order.firstIndex(of: b.level)!
            return la != lb ? la < lb : a.bytes > b.bytes
        }
    }

    /// "iPhone16,2 27.2 (24B119)" → [27, 2] so versions sort as numbers.
    static func versionKey(_ name: String) -> [Int] {
        let parts = name.split(separator: " ")
        guard parts.count > 1 else { return [] }
        return parts[1].split(separator: ".").map { Int($0) ?? 0 }
    }
}
