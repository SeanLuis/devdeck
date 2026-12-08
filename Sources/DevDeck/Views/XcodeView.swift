import DevDeckCore
import SwiftUI

/// Everything Xcode leaves on the Mac, with what each thing costs and a way to take it back:
/// simulators and their runtimes, the folders it fills (DerivedData, DeviceSupport, Archives…) and its live processes.
struct XcodeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let report = model.xcodeReport
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeroHeader(section: .xcode, title: "Xcode", subtitle: subtitle) {
                    if let progress = model.xcodeScanProgress {
                        HStack { ProgressView().controlSize(.small); Text(progress).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                    } else {
                        Button { Task { await model.refreshXcode() } } label: { Label(L("Volver a medir"), systemImage: "arrow.clockwise") }
                    }
                }
                XcodeIntro()
                if let report {
                    summary(report)
                    XcodeAdvicePanel(report: report)
                    XcodeProcessesPanel()
                    XcodeSimulatorsPanel(report: report)
                    XcodeRuntimesPanel(report: report)
                    ForEach(report.folders) { folder in
                        XcodeFolderPanel(folder: folder)
                    }
                } else {
                    EmptyHint(title: model.xcodeScanProgress == nil ? L("Sin medir") : L("Midiendo…"), symbol: "hammer",
                              message: L("Se leen los simuladores con simctl y se miden las carpetas de ~/Library/Developer."))
                }
            }
            .padding(28)
        }
    }

    private var subtitle: String {
        guard let install = model.xcodeInstall else { return L("Simuladores, runtimes y todo lo que Xcode deja en el disco") }
        let version = install.version.map { "Xcode \($0)" } ?? L("Command Line Tools")
        return L("%@ · simuladores, runtimes y todo lo que deja en el disco", version)
    }

    @ViewBuilder
    private func summary(_ report: XcodeReport) -> some View {
        let processes = model.xcodeProcesses
        // Every card as tall as the tallest, pinned to the top, so titles and figures share a baseline.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
            SegmentCard(title: L("En disco"), symbol: "internaldrive", value: Fmt.bytes(report.totalBytes), subtitle: L("medido %@", relative(report.date)),
                        segments: diskSegments(report))
            SegmentCard(title: L("Simuladores"), symbol: "iphone", value: "\(report.simulators.count)", subtitle: Fmt.bytes(report.simulatorBytes),
                        segments: simulatorSegments(report))
            SegmentCard(title: L("Runtimes"), symbol: "shippingbox", value: Fmt.bytes(report.runtimeBytes), subtitle: L("%@ versiones", "\(report.runtimes.count)"),
                        segments: runtimeSegments(report))
            SegmentCard(title: L("En memoria ahora"), symbol: "memorychip", value: Fmt.bytes(processes.reduce(0) { $0 + $1.memoryBytes }),
                        subtitle: processes.isEmpty ? L("Xcode no está abierto") : L("%@ procesos", "\(processes.count)"),
                        segments: memorySegments(processes))
        }
    }

    /// Monochrome steps, strongest first: the bands read as bands without turning the card into confetti.
    private static let ramp: [Double] = [0.85, 0.6, 0.42, 0.28, 0.16, 0.1]

    private func diskSegments(_ report: XcodeReport) -> [Segment] {
        var parts: [(String, UInt64)] = [(L("Sims"), report.simulatorBytes), ("Runtimes", report.runtimeBytes)]
        var support: UInt64 = 0, other: UInt64 = 0
        for folder in report.folders {
            switch folder.label {
            case "DerivedData", "Archives": parts.append((folder.label, folder.sizeBytes))
            default: if folder.kind == .deviceSupport { support += folder.sizeBytes } else { other += folder.sizeBytes }
            }
        }
        if support > 0 { parts.append((L("Símbolos"), support)) }
        parts.sort { $0.1 > $1.1 }
        if other > 0 { parts.append((L("Otros"), other)) }
        return parts.enumerated().map { Segment(label: $1.0, value: Double($1.1), text: Fmt.bytes($1.1), color: Theme.ink(Self.ramp[min($0, Self.ramp.count - 1)])) }
    }

    private func simulatorSegments(_ report: XcodeReport) -> [Segment] {
        let booted = report.simulators.filter(\.isBooted)
        let unavailable = report.simulators.filter { !$0.isAvailable }
        let idle = report.simulators.filter { $0.isAvailable && !$0.isBooted && isIdle($0) }
        let used = report.simulators.count - booted.count - unavailable.count - idle.count
        return [Segment(label: L("encendidos"), value: Double(booted.count), text: "\(booted.count)", color: Theme.success),
                Segment(label: L("en uso"), value: Double(used), text: "\(used)", color: Theme.ink(0.6)),
                Segment(label: L("sin usar"), value: Double(idle.count), text: "\(idle.count)", color: Theme.warning),
                Segment(label: L("no disponibles"), value: Double(unavailable.count), text: "\(unavailable.count)", color: Theme.danger)]
            .filter { $0.value > 0 }
    }

    private func runtimeSegments(_ report: XcodeReport) -> [Segment] {
        let orphan = report.orphanRuntimes
        let orphanBytes = orphan.reduce(0) { $0 + $1.sizeBytes }
        let usedBytes = report.runtimeBytes - min(orphanBytes, report.runtimeBytes)
        return [Segment(label: L("en uso"), value: Double(usedBytes), text: Fmt.bytes(usedBytes), color: Theme.ink(0.6)),
                Segment(label: L("sin uso"), value: Double(orphanBytes), text: Fmt.bytes(orphanBytes), color: Theme.warning)]
            .filter { $0.value > 0 }
    }

    private func memorySegments(_ processes: [ProcessRecord]) -> [Segment] {
        let groups = Dictionary(grouping: processes) { XcodeProbe.role(path: $0.executablePath, name: $0.name) }
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.memoryBytes }) }
            .sorted { $0.1 > $1.1 }
        let short: [String: String] = ["Servicio de simuladores": L("Servicio sim."), "Indexado y autocompletado": L("Indexado"), "Simulator.app": "Simulator"]
        return groups.enumerated().map { Segment(label: short[$1.0] ?? L($1.0), value: Double($1.1), text: Fmt.bytes($1.1), color: Theme.ink(Self.ramp[min($0, Self.ramp.count - 1)])) }
    }

    private func isIdle(_ sim: Simulator) -> Bool {
        guard let last = sim.lastUsedAt else { return sim.dataPathSize > 100 << 20 }
        return Date().timeIntervalSince(last) > XcodeProbe.idleAfter
    }
}

struct Segment: Identifiable {
    var id: String { label }
    let label: String
    let value: Double
    let text: String
    let color: Color
}

/// A figure with its parts drawn as one bar and named under it.
struct SegmentCard: View {
    let title: String
    let symbol: String
    let value: String
    let subtitle: String
    let segments: [Segment]

    var body: some View {
        let total = max(segments.reduce(0) { $0 + $1.value }, 1)
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 20, weight: .semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(segments) { seg in
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(seg.color)
                            .frame(width: max(3, (geo.size.width - CGFloat(segments.count - 1) * 2) * seg.value / total))
                    }
                    if segments.isEmpty { RoundedRectangle(cornerRadius: 2).fill(Theme.ink(0.08)) }
                }
            }
            .frame(height: 8)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 3) {
                ForEach(segments.prefix(6)) { seg in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(seg.color).frame(width: 7, height: 7)
                        Text(seg.label).font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText).lineLimit(1).minimumScaleFactor(0.75)
                        Text(seg.text).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.tertiaryText).lineLimit(1).fixedSize()
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity, alignment: .topLeading)
        .glass(cornerRadius: 12)
    }
}

/// A small "?" that opens a short explanation: what something is and what happens if it is removed.
struct HelpTip: View {
    let text: String
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "questionmark.circle").font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
        }
        .buttonStyle(.plain)
        .help(L("Qué es y qué pasa si se borra"))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            Text(text).font(.system(size: 12)).lineSpacing(2).frame(width: 320, alignment: .leading).padding(14)
        }
    }
}

/// What this page is for, in two lines, with the rule that nothing is deleted without a click.
private struct XcodeIntro: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(Theme.secondaryText).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Xcode guarda en ~/Library/Developer todo lo que genera: simuladores, sus runtimes, builds, símbolos de dispositivos y archives. Con el tiempo son decenas de GB."))
                Text(L("Aquí ves cuánto ocupa cada cosa, para qué sirve y qué pasa si la borras. Cada acción pide confirmación; lo que se borra no va a la papelera. Pulsa el “?” de cada bloque para saber más."))
                    .foregroundStyle(Theme.secondaryText)
            }
            .font(.system(size: 12))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(cornerRadius: 12)
    }
}

// MARK: - Advice

/// What to delete, what to think about, what to leave: the report read for the user.
private struct XcodeAdvicePanel: View {
    @Environment(AppModel.self) private var model
    let report: XcodeReport
    @AppStorage("xcode.open.advice") private var open = true
    @State private var showKeep = false

    var body: some View {
        let advice = XcodeAdvisor.advice(report)
        let safe = advice.filter { $0.level == .safe }
        let safeBytes = safe.reduce(0) { $0 + $1.bytes }
        if !advice.isEmpty {
            Panel {
                VStack(alignment: .leading, spacing: 12) {
                    PanelTitle(L("Recomendaciones"), help: L("DevDeck lee lo que hay y lo reparte en tres grupos.\n\nBórralo: se regenera solo o nada lo usa; borrarlo no te quita nada.\nTú decides: borrarlo ahorra sitio pero cuesta algo (datos de un simulador, tiempo de compilación). Depende de lo que hagas.\nDéjalo: no vuelve o está en uso. Mejor no tocarlo.\n\nCada botón pide confirmación y explica qué pasa."),
                               summary: safe.isEmpty ? L("Nada que borrar sin pensarlo") : L("%@ se pueden borrar sin miedo", Fmt.bytes(safeBytes)), open: $open)
                    if open {
                        if !safe.isEmpty {
                            HStack(spacing: 8) {
                                Text(L("Lo seguro suma %@. Puedes borrarlo todo de una vez o ir línea a línea.", Fmt.bytes(safeBytes)))
                                    .font(.caption).foregroundStyle(Theme.secondaryText)
                                Spacer()
                                KillButton(title: L("¿Borrar todo lo seguro (%@)?", Fmt.bytes(safeBytes)),
                                           message: safe.map(\.title).joined(separator: "\n"),
                                           label: L("Borrar lo seguro (%@)", Fmt.bytes(safeBytes))) {
                                    for item in safe { await model.applyXcodeAdvice(item) }
                                }
                            }
                        }
                        ForEach(AdviceLevel.allCases, id: \.self) { level in
                            let items = advice.filter { $0.level == level }
                            if !items.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Image(systemName: symbol(level)).font(.system(size: 11, weight: .semibold)).foregroundStyle(color(level))
                                        Text(title(level)).font(.system(size: 12, weight: .semibold)).foregroundStyle(color(level))
                                        Text(Fmt.bytes(items.reduce(0) { $0 + $1.bytes })).font(.caption.monospacedDigit()).foregroundStyle(Theme.tertiaryText)
                                        if level == .keep {
                                            Spacer()
                                            Button(showKeep ? L("Ocultar") : L("Ver por qué")) { withAnimation(.easeOut(duration: 0.15)) { showKeep.toggle() } }
                                                .buttonStyle(.link).font(.caption)
                                        }
                                    }
                                    .padding(.top, 4)
                                    if level != .keep || showKeep {
                                        ForEach(items) { item in
                                            HStack(alignment: .top, spacing: 10) {
                                                Circle().fill(color(level)).frame(width: 6, height: 6).padding(.top, 7)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(item.title).fontWeight(.medium)
                                                    Text(item.reason).font(.caption).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                                                }
                                                Spacer(minLength: 12)
                                                Text(Fmt.bytes(item.bytes)).font(.callout.monospacedDigit().weight(.medium)).frame(width: 80, alignment: .trailing)
                                                RowActions {
                                                    if !item.actions.isEmpty {
                                                        KillButton(title: L("¿%@?", item.title), message: L("%@ Se recuperan %@.", item.reason, Fmt.bytes(item.bytes)),
                                                                   label: L("Borrar"), compact: true) {
                                                            await model.applyXcodeAdvice(item)
                                                        }
                                                    }
                                                }
                                            }
                                            .padding(.vertical, 4)
                                            Divider()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func title(_ level: AdviceLevel) -> String {
        switch level {
        case .safe: return L("Bórralo sin miedo")
        case .decide: return L("Tú decides")
        case .keep: return L("Déjalo")
        }
    }

    private func symbol(_ level: AdviceLevel) -> String {
        switch level {
        case .safe: return "checkmark.circle.fill"
        case .decide: return "questionmark.circle.fill"
        case .keep: return "hand.raised.fill"
        }
    }

    private func color(_ level: AdviceLevel) -> Color {
        switch level {
        case .safe: return Theme.success
        case .decide: return Theme.warning
        case .keep: return Theme.secondaryText
        }
    }
}

// MARK: - Processes

/// Xcode, the simulators and their helpers, grouped by what they do, with their memory.
private struct XcodeProcessesPanel: View {
    @Environment(AppModel.self) private var model
    @AppStorage("xcode.open.processes") private var open = true

    var body: some View {
        let processes = model.xcodeProcesses
        if !processes.isEmpty {
            Panel {
                PanelTitle(L("En marcha"), help: L("Procesos que Xcode y los simuladores tienen abiertos ahora mismo y la RAM que usan. Cerrar un grupo libera esa memoria; Xcode vuelve a abrir sus ayudantes (indexado, compilación, previews) cuando los necesita. Si cierras “Xcode” se cierra la app entera: guarda antes tus cambios. Cerrar “Simulador” apaga los simuladores encendidos."),
                           summary: L("%@ procesos · %@", "\(processes.count)", Fmt.bytes(processes.reduce(0) { $0 + $1.memoryBytes })), open: $open)
                if open {
                let groups = Dictionary(grouping: processes) { XcodeProbe.role(path: $0.executablePath, name: $0.name) }
                let total = Double(max(model.system.memTotal, 1))
                ForEach(groups.keys.sorted { (groups[$0]!.reduce(0) { $0 + $1.memoryBytes }) > (groups[$1]!.reduce(0) { $0 + $1.memoryBytes }) }, id: \.self) { role in
                    let list = groups[role] ?? []
                    let bytes = list.reduce(0) { $0 + $1.memoryBytes }
                    HStack(spacing: 10) {
                        Image(systemName: symbol(role)).frame(width: 18).foregroundStyle(Theme.secondaryText)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L(role)).fontWeight(.medium)
                            Text(list.count == 1 ? list[0].name : L("%@ procesos · %@", "\(list.count)", Set(list.map(\.name)).sorted().prefix(3).joined(separator: ", ")))
                                .font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        Spacer()
                        UsageBar(fraction: Double(bytes) / total, tint: Theme.tint).frame(width: 90)
                        Text(Fmt.bytes(bytes)).font(.callout.monospacedDigit().weight(.medium)).frame(width: 80, alignment: .trailing)
                        Text(Fmt.percent(list.reduce(0) { $0 + $1.cpuPercent })).font(.caption.monospacedDigit()).foregroundStyle(Theme.tertiaryText).frame(width: 46, alignment: .trailing)
                        RowActions {
                            KillButton(title: L("¿Cerrar %@?", L(role)), message: killMessage(role, count: list.count), compact: true) {
                                for p in list { await model.kill(pid: p.pid) }
                            }
                        }
                    }
                    Divider()
                }
                }
            }
        }
    }

    private func killMessage(_ role: String, count: Int) -> String {
        let base = L("Se terminarán %@ procesos (primero de forma ordenada).", "\(count)")
        switch role {
        case "Xcode": return base + " " + L("Es la app entera: guarda antes los cambios sin guardar.")
        case "Simulador", "Simulator.app", "Servicio de simuladores": return base + " " + L("Los simuladores encendidos se apagan; sus datos se conservan.")
        case "Compilación": return base + " " + L("Se interrumpe el build en curso; vuelve a compilar cuando quieras.")
        default: return base + " " + L("Xcode lo vuelve a abrir solo cuando lo necesite.")
        }
    }

    private func symbol(_ role: String) -> String {
        switch role {
        case "Xcode": return "hammer"
        case "Simulator.app", "Simulador": return "iphone"
        case "Compilación": return "gearshape.2"
        case "Indexado y autocompletado": return "text.magnifyingglass"
        case "Depurador": return "ant"
        case "Previews": return "eye"
        default: return "circle.dotted"
        }
    }
}

// MARK: - Simulators

private struct XcodeSimulatorsPanel: View {
    @Environment(AppModel.self) private var model
    let report: XcodeReport
    @State private var showAll = false
    @AppStorage("xcode.open.simulators") private var open = true

    var body: some View {
        let unavailable = report.simulators.filter { !$0.isAvailable }
        let idle = report.simulators.filter { $0.isAvailable && !$0.isBooted && isIdle($0) }
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                PanelTitle(L("Simuladores"), help: L("Un simulador es un iPhone, iPad, Watch o TV virtual donde Xcode ejecuta tus apps. Cada uno guarda sus apps, fotos y ajustes en disco: eso es lo que ocupa.\n\n⏻ Apagar: lo detiene y libera RAM. No borra nada.\nVaciar: lo deja como recién creado. Pierde apps y datos instalados.\nBorrar: desaparece el dispositivo. Puedes crear otro igual desde Xcode (Window → Devices and Simulators) sin descargar nada.\n\n“No disponible”: su versión de iOS ya no está instalada, así que no puede arrancar y solo ocupa sitio.\n“Sin usar”: lleva más de 60 días sin arrancar."),
                           summary: L("%@ simuladores · %@ en disco", "\(report.simulators.count)", Fmt.bytes(report.simulatorBytes)), open: $open)
                if open {
                HStack(spacing: 8) {
                    Text(L("%@ simuladores · %@ en disco", "\(report.simulators.count)", Fmt.bytes(report.simulatorBytes))).font(.caption).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    if !unavailable.isEmpty {
                        KillButton(title: L("¿Borrar %@ simuladores no disponibles?", "\(unavailable.count)"),
                                   message: L("Sus runtimes ya no están instalados; Xcode no puede arrancarlos. Se recuperan %@.", Fmt.bytes(unavailable.reduce(0) { $0 + $1.dataPathSize })),
                                   label: L("Borrar no disponibles (%@)", "\(unavailable.count)")) {
                            await model.xcodeAction(L("Borrar simuladores no disponibles")) { await XcodeProbe.deleteUnavailable(env: model.loginEnv) }
                        }
                    }
                    if !idle.isEmpty {
                        Text(L("%@ sin usar en 60 días", "\(idle.count)")).font(.caption).foregroundStyle(Theme.warning)
                    }
                }
                if report.simulators.isEmpty {
                    EmptyHint(title: L("Sin simuladores"), symbol: "iphone", message: L("Xcode los crea al instalar un runtime, o desde Window → Devices and Simulators."))
                }
                let visible = showAll ? report.simulators : Array(report.simulators.prefix(8))
                ForEach(visible) { sim in
                    SimulatorRow(sim: sim, idle: isIdle(sim))
                    Divider()
                }
                if report.simulators.count > 8 {
                    ShowMoreButton(expanded: $showAll, hidden: report.simulators.count - 8)
                }
                }
            }
        }
    }

    private func isIdle(_ sim: Simulator) -> Bool {
        guard let last = sim.lastUsedAt else { return sim.dataPathSize > 100 << 20 }
        return Date().timeIntervalSince(last) > XcodeProbe.idleAfter
    }
}

private struct SimulatorRow: View {
    @Environment(AppModel.self) private var model
    let sim: Simulator
    let idle: Bool
    @State private var confirmErase = false
    @State private var confirmDelete = false
    @State private var busy = false

    private func run(_ title: String, _ work: @escaping () async -> Bool) {
        guard !busy else { return }
        busy = true
        Task { await model.xcodeAction(title, work); busy = false }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(sim.isBooted ? Theme.success : sim.isAvailable ? Theme.secondaryText : Theme.danger)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(sim.name).fontWeight(.medium)
                    Pill(text: sim.runtimeName, color: .secondary)
                    if sim.isBooted { Pill(text: L("encendido"), color: Theme.success) }
                    else if !sim.isAvailable { Pill(text: L("no disponible"), color: Theme.danger) }
                    else if idle { Pill(text: L("sin usar"), color: Theme.warning) }
                }
                Text(sim.lastUsedAt.map { L("usado %@", relative($0)) } ?? L("nunca usado")).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Text(Fmt.bytes(sim.dataPathSize)).font(.callout.monospacedDigit().weight(.medium)).frame(width: 80, alignment: .trailing)
            RowActions {
            if busy {
                ProgressView().controlSize(.small).frame(width: 26, height: 26)
            } else if sim.isBooted {
                Button { run(L("Apagar %@", sim.name)) { await XcodeProbe.shutdown(sim.udid, env: model.loginEnv) } } label: { Image(systemName: "power") }
                    .buttonStyle(.icon(tint: Theme.warning)).help(L("Apagar: lo detiene y libera su RAM. No borra nada."))
            }
            Button { model.reveal(sim.dataPath) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.icon).help(L("Mostrar su carpeta de datos en Finder"))
            Menu {
                Button(L("Vaciar contenido (erase)…")) { confirmErase = true }
                Divider()
                Button(L("Borrar simulador…"), role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button).buttonStyle(.icon).menuIndicator(.hidden).fixedSize()
            .disabled(busy)
            .help(L("Vaciar o borrar"))
            }
        }
        .confirmationDialog(L("¿Vaciar %@?", sim.name), isPresented: $confirmErase) {
            Button(L("Vaciar"), role: .destructive) {
                run(L("Vaciar %@", sim.name)) { await XcodeProbe.erase(sim.udid, env: model.loginEnv) }
            }
        } message: {
            Text(L("Queda como recién creado: se pierden las apps instaladas, sus datos y los ajustes. El simulador sigue existiendo. Se recuperan %@.", Fmt.bytes(sim.dataPathSize)))
        }
        .confirmationDialog(L("¿Borrar el simulador %@?", sim.name), isPresented: $confirmDelete) {
            Button(L("Borrar"), role: .destructive) {
                run(L("Borrar %@", sim.name)) { await XcodeProbe.delete(sim.udid, env: model.loginEnv) }
            }
        } message: {
            Text(L("Desaparece el dispositivo con sus apps y datos. Puedes crear otro igual desde Xcode sin descargar nada; su runtime (%@) se conserva. Se recuperan %@.", sim.runtimeName, Fmt.bytes(sim.dataPathSize)))
        }
    }

    private var symbol: String {
        let n = sim.name.lowercased()
        if n.contains("ipad") { return "ipad" }
        if n.contains("watch") { return "applewatch" }
        if n.contains("tv") { return "appletv" }
        if n.contains("vision") { return "visionpro" }
        return "iphone"
    }
}

// MARK: - Runtimes

private struct XcodeRuntimesPanel: View {
    @Environment(AppModel.self) private var model
    let report: XcodeReport
    @State private var showAll = false
    @AppStorage("xcode.open.runtimes") private var open = true

    var body: some View {
        if !report.runtimes.isEmpty {
            // Those nobody uses first: they are the ones worth a look.
            let ordered = report.runtimes.sorted { a, b in
                let oa = report.simulators(on: a).isEmpty, ob = report.simulators(on: b).isEmpty
                return oa != ob ? oa : a.sizeBytes > b.sizeBytes
            }
            let visible = showAll ? ordered : Array(ordered.prefix(6))
            Panel {
                PanelTitle(L("Runtimes de simulador"), help: L("Un runtime es una versión completa de iOS, watchOS, tvOS o visionOS para simular. Cada una ocupa varios GB y sirve a todos los simuladores de esa versión.\n\nSi ningún simulador la usa (“sin simuladores”), borrarla no afecta a nada que tengas.\nSi la borras y la necesitas más adelante, Xcode la descarga de nuevo desde Settings → Components (varios GB, unos minutos).\nSi borras una que sí usan simuladores, esos simuladores dejan de arrancar hasta que la vuelvas a instalar."),
                           summary: L("%@ versiones · %@ · %@ sin simuladores", "\(report.runtimes.count)", Fmt.bytes(report.runtimeBytes), Fmt.bytes(report.orphanRuntimes.reduce(0) { $0 + $1.sizeBytes })), open: $open)
                if open {
                let orphans = report.orphanRuntimes
                let orphanBytes = orphans.reduce(0) { $0 + $1.sizeBytes }
                HStack(spacing: 8) {
                    Text(L("Cada versión de iOS, watchOS… instalada para simular. Las que ningún simulador usa se pueden borrar; Xcode las descarga de nuevo si hacen falta."))
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    if orphans.count > 1 {
                        KillButton(title: L("¿Borrar %@ runtimes sin simuladores?", "\(orphans.count)"),
                                   message: L("%@. Ningún simulador los usa; se recuperan %@. Xcode descarga de nuevo cualquiera que necesites.", orphans.map(\.name).joined(separator: ", "), Fmt.bytes(orphanBytes)),
                                   label: L("Borrar sin uso (%@)", Fmt.bytes(orphanBytes))) {
                            await model.xcodeAction(L("Borrar %@ runtimes sin simuladores", "\(orphans.count)")) {
                                var ok = true
                                for runtime in orphans where !(await XcodeProbe.deleteRuntime(runtime.id, env: model.loginEnv)) { ok = false }
                                return ok
                            }
                        }
                    }
                }
                ForEach(visible) { runtime in
                    let devices = report.simulators(on: runtime)
                    HStack(spacing: 10) {
                        Image(systemName: "shippingbox").frame(width: 18).foregroundStyle(devices.isEmpty ? Theme.warning : Theme.secondaryText)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(runtime.name).fontWeight(.medium)
                                Text("(\(runtime.build))").font(.caption).foregroundStyle(Theme.tertiaryText)
                                if devices.isEmpty { Pill(text: L("sin simuladores"), color: Theme.warning) }
                                if runtime.state != "Ready", !runtime.state.isEmpty { Pill(text: runtime.state, color: .secondary) }
                            }
                            Text(devices.isEmpty ? (runtime.lastUsedAt.map { L("usado %@", relative($0)) } ?? L("nunca usado"))
                                                 : L(devices.count == 1 ? "%@ simulador: %@" : "%@ simuladores: %@", "\(devices.count)", devices.map(\.name).prefix(3).joined(separator: ", ")))
                                .font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        Spacer()
                        Text(Fmt.bytes(runtime.sizeBytes)).font(.callout.monospacedDigit().weight(.medium)).frame(width: 80, alignment: .trailing)
                        RowActions {
                            if runtime.deletable {
                                KillButton(title: L("¿Borrar el runtime %@?", runtime.name),
                                           message: devices.isEmpty ? L("Se recuperan %@. Xcode lo descarga de nuevo si lo necesitas.", Fmt.bytes(runtime.sizeBytes))
                                                                    : L("%@ simuladores dejan de funcionar hasta que lo vuelvas a instalar.", "\(devices.count)"),
                                           label: L("Borrar"), compact: true) {
                                    await model.xcodeAction(L("Borrar runtime %@", runtime.name)) { await XcodeProbe.deleteRuntime(runtime.id, env: model.loginEnv) }
                                }
                            }
                        }
                    }
                    Divider()
                }
                if ordered.count > 6 {
                    ShowMoreButton(expanded: $showAll, hidden: ordered.count - 6)
                }
                }
            }
        }
    }
}

// MARK: - Folders

/// One folder Xcode fills, with its biggest entries and a way to delete some or all of it.
private struct XcodeFolderPanel: View {
    @Environment(AppModel.self) private var model
    let folder: XcodeFolder
    @State private var expanded = false
    @State private var open = true

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: symbol).frame(width: 18).foregroundStyle(folder.safe ? Theme.success : Theme.warning)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            if !folder.items.isEmpty {
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                            }
                            Text(folder.label).fontWeight(.semibold)
                            Pill(text: kindTitle, color: folder.safe ? Theme.success : Theme.warning)
                            HelpTip(text: help)
                        }
                        Text("\(L(folder.note)) · \(Fmt.tilde(folder.path))").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
                        Text(L("Si lo borras: %@", consequence)).font(.caption).foregroundStyle(folder.safe ? Theme.secondaryText : Theme.warning).lineLimit(2)
                    }
                    Spacer()
                    Text(Fmt.bytes(folder.sizeBytes)).font(.callout.monospacedDigit().weight(.medium)).frame(width: 80, alignment: .trailing)
                    Button { model.reveal(folder.path) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.icon).help(L("Mostrar en Finder"))
                    KillButton(title: L("¿Vaciar %@?", folder.label), message: L("Se borra todo lo que hay dentro (%@). %@ Si lo borras: %@", Fmt.bytes(folder.sizeBytes), L(folder.note) + ".", consequence), label: L("Vaciar")) {
                        await model.cleanXcode(path: folder.path, label: folder.label, whole: true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { if !folder.items.isEmpty { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } }
                if open, !folder.items.isEmpty {
                    let visible = expanded ? folder.items : Array(folder.items.prefix(5))
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(visible) { item in
                            HStack(spacing: 10) {
                                Text(item.name).font(.callout).lineLimit(1).truncationMode(.middle)
                                if let modified = item.modified {
                                    Text(L("tocado %@", relative(modified))).font(.caption).foregroundStyle(Theme.tertiaryText)
                                }
                                Spacer()
                                Text(Fmt.bytes(item.sizeBytes)).font(.callout.monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(width: 80, alignment: .trailing)
                                RowActions {
                                    KillButton(title: L("¿Borrar %@?", item.name), message: L("%@ dentro de %@. Si lo borras: %@", Fmt.bytes(item.sizeBytes), folder.label, consequence),
                                               label: L("Borrar"), compact: true) {
                                        await model.cleanXcode(path: item.path, label: item.name, whole: false)
                                    }
                                }
                            }
                            .padding(.leading, 28)
                        }
                        if folder.items.count > 5 {
                            ShowMoreButton(expanded: $expanded, hidden: folder.items.count - 5).padding(.leading, 28)
                        }
                    }
                }
            }
        }
    }

    private var symbol: String {
        switch folder.kind {
        case .cache: return "arrow.triangle.2.circlepath"
        case .deviceSupport: return "iphone.and.arrow.forward"
        case .artifacts: return "archivebox"
        }
    }

    private var kindTitle: String {
        switch folder.kind {
        case .cache: return L("se regenera")
        case .deviceSupport: return L("se vuelve a descargar")
        case .artifacts: return L("no se recupera")
        }
    }

    /// One line under the folder: the cost of deleting it, in plain words.
    private var consequence: String {
        switch folder.label {
        case "DerivedData": return L("el próximo build de cada proyecto tarda más (compila todo desde cero) y el indexado se rehace. No pierdes código.")
        case "Archives": return L("pierdes los builds archivados y sus dSYM. Sin ellos no puedes leer los crashes de esas versiones ni volver a subirlas a App Store Connect.")
        case "Products": return L("pierdes los productos exportados. Puedes volver a exportarlos desde un archive si lo conservas.")
        case "DocumentationCache": return L("la documentación se descarga de nuevo la próxima vez que la abras sin conexión.")
        case "CodingAssistant": return L("el asistente de código de Xcode descarga sus modelos de nuevo al usarlo.")
        default:
            switch folder.kind {
            case .cache: return L("se vuelve a generar solo la próxima vez que haga falta. Nada que hayas hecho se pierde.")
            case .deviceSupport: return L("Xcode copia los símbolos de nuevo al conectar ese dispositivo (tarda unos minutos). Solo sirven para depurar en ese iPhone con esa versión.")
            case .artifacts: return L("no se vuelve a generar.")
            }
        }
    }

    private var help: String {
        switch folder.kind {
        case .cache: return L("Una caché: Xcode la crea sola a partir de tu código o de descargas. Borrarla solo cuesta tiempo la próxima vez (un build completo, una descarga). Cada entrada de la lista se puede borrar por separado; las que llevan meses sin tocarse suelen ser de proyectos que ya no abres.")
        case .deviceSupport: return L("Cada carpeta son los símbolos de un modelo de iPhone (iPhone16,2 = iPhone 15 Pro Max) con una versión de iOS concreta. Xcode los copia del dispositivo al conectarlo y los usa para depurar ahí. Suelen quedarse de versiones viejas que ya no tiene ningún dispositivo tuyo: esas se pueden borrar sin consecuencias. Si conectas de nuevo un iPhone con esa versión, Xcode los copia otra vez.")
        case .artifacts: return L("Trabajo tuyo: builds archivados o exportados. Xcode no los regenera. Un archive guarda el binario y sus dSYM (los símbolos para leer crashes). Bórralos solo si esa versión ya no está en manos de nadie o tienes copia en otro sitio.")
        }
    }
}

/// A panel title with a help tip beside it.
/// Panel header: click anywhere on it to fold the panel. A folded panel keeps its one-line summary.
private struct PanelTitle: View {
    let title: String
    let help: String
    var summary: String? = nil
    @Binding var open: Bool

    init(_ title: String, help: String, summary: String? = nil, open: Binding<Bool>) {
        self.title = title; self.help = help; self.summary = summary; _open = open
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
            Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(0.4).foregroundStyle(Theme.tertiaryText)
            HelpTip(text: help)
            if let summary, !open {
                Text(summary).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1).padding(.leading, 4)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } }
        .help(open ? L("Plegar") : L("Desplegar"))
    }
}

/// Fixed-width slot for the row actions so the size column lines up across every panel.
let actionsWidth: CGFloat = 26 * 3 + 6 * 2

struct RowActions<Content: View>: View {
    /// How many 26-point buttons the slot holds.
    var slots = 3
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 6) { content() }.frame(width: 26 * CGFloat(slots) + 6 * CGFloat(slots - 1), alignment: .trailing)
    }
}

private struct ShowMoreButton: View {
    @Binding var expanded: Bool
    let hidden: Int
    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
        } label: {
            Label(expanded ? L("Mostrar menos") : L("Mostrar más (%@)", "\(hidden)"), systemImage: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.pill)
    }
}
