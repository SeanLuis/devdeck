import DevDeckCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    /// The left menu folded to its icons. Kept between launches.
    @AppStorage("sidebarCollapsed") private var collapsed = false

    var body: some View {
        let section = model.selectedSection ?? .overview
        ZStack(alignment: .bottom) {
            Theme.background.ignoresSafeArea()
            HStack(spacing: 0) {
                Sidebar(collapsed: $collapsed)
                    .frame(width: collapsed ? 64 : 220)
                VStack(spacing: 0) {
                    GameModeBanner()
                    detail(for: section)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(section)
                }
            }
            ToastOverlay()
        }
        .foregroundStyle(.primary)
        .animation(.snappy, value: model.toast)
        .animation(.easeOut(duration: 0.18), value: collapsed)
        .sheet(isPresented: Binding(get: { model.showUpdate && model.availableUpdate != nil }, set: { model.showUpdate = $0 })) {
            if let update = model.availableUpdate { UpdateSheet(release: update).environment(model) }
        }
    }

    @ViewBuilder
    private func detail(for section: SidebarSection) -> some View {
        switch section {
        case .overview: OverviewView()
        case .checkup: CheckupView()
        case .memory: MemoryView()
        case .history: HistoryView()
        case .ports: PortsView()
        case .projects: ProjectsView()
        case .agents: AgentsView()
        case .load: LoadView()
        case .caches: CachesView()
        case .xcode: XcodeView()
        case .toolkit: ToolkitView()
        case .rules: RulesView()
        case .copilot: CopilotView()
        case .settings: SettingsView()
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var collapsed: Bool

    private let groups: [(String, [SidebarSection])] = [
        (L("Sistema"), [.overview, .checkup, .memory, .history, .load]),
        (L("Desarrollo"), [.ports, .projects, .agents, .caches, .xcode, .toolkit]),
        (L("Control"), [.rules, .copilot, .settings]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if collapsed {
                    VStack(spacing: 10) {
                        AppGlyph(size: 24, game: model.gameMode)
                        collapseButton
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 9) {
                        AppGlyph(size: 24, game: model.gameMode)
                        Text("DevDeck").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        if model.gameMode { Pill(text: L("juego"), color: Theme.success) }
                        Spacer(minLength: 4)
                        collapseButton
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 10)
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 14)

            // The sections scroll when the window is short; the header and the bottom block always keep their room.
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.0) { title, sections in
                        if collapsed {
                            // No room for the group's name: a short rule keeps the groups apart.
                            Rectangle().fill(Theme.ink(0.08)).frame(width: 24, height: 1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .help(title)
                        } else {
                            Text(title.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .kerning(0.5)
                                .foregroundStyle(Theme.tertiaryText)
                                .padding(.horizontal, 16)
                                .padding(.top, 12)
                                .padding(.bottom, 4)
                        }
                        ForEach(sections.filter { $0 != .xcode || model.xcodeAvailable }) { section in
                            SidebarRow(section: section, selected: (model.selectedSection ?? .overview) == section, badge: badge(for: section), collapsed: collapsed)
                                .onTapGesture { model.selectedSection = section }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
            .frame(maxHeight: .infinity)
            VStack(spacing: 8) {
                Button { PaletteController.shared.show() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12))
                        if !collapsed {
                            Text(L("Buscar")).font(.system(size: 13))
                            Spacer()
                            Keycap(text: model.settings.hotKeyLabel)
                        }
                    }
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, collapsed ? 0 : 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .glass(cornerRadius: 8)
                }
                .buttonStyle(.plain)
                .help(L("Buscar (%@)", model.settings.hotKeyLabel))
                if collapsed {
                    CollapsedFooter()
                } else {
                    UpdateCard()
                    SidebarFooter()
                }
            }
            .padding(.horizontal, collapsed ? 8 : 10)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .overlay(alignment: .top) { Rectangle().fill(Theme.ink(0.06)).frame(height: 1) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.ink(0.06)).frame(width: 1) }
    }

    private var collapseButton: some View {
        Button { collapsed.toggle() } label: { Image(systemName: "sidebar.left") }
            .buttonStyle(.icon)
            .keyboardShortcut("s", modifiers: [.control, .command])
            .help(collapsed ? L("Expandir el menú (⌃⌘S)") : L("Contraer el menú (⌃⌘S)"))
    }

    private func badge(for section: SidebarSection) -> String? {
        switch section {
        case .ports: let n = Set(model.devPorts.map(\.port)).count; return n > 0 ? "\(n)" : nil
        case .projects: let n = model.runningProjectRoots.count; return n > 0 ? "\(n)" : nil
        case .agents:
            let n = model.snapshot.groups.filter { $0.kind == .agent }.count
            return n > 0 ? "\(n)" : nil
        case .memory:
            let r = model.swapReport
            if r.thrashing { return "!" }
            return r.swapInRate > 1_048_576 || r.swapOutRate > 1_048_576 ? L("activo") : nil
        case .xcode:
            let n = model.xcodeReport?.simulators.filter(\.isBooted).count ?? 0
            return n > 0 ? "\(n)" : nil
        case .checkup:
            // What the last checkup found and is still ticked, once it is worth a look.
            let bytes = model.checkupSelectedBytes(disk: true)
            return bytes >= 1 << 30 ? Fmt.bytes(bytes) : nil
        case .rules:
            let n = model.alerts.filter { $0.severity != .info && Date().timeIntervalSince($0.time) < 3600 }.count
            return n > 0 ? "\(n)" : nil
        default: return nil
        }
    }
}

struct SidebarRow: View {
    let section: SidebarSection
    let selected: Bool
    let badge: String?
    /// Icon only: the name goes to the tooltip and the badge becomes a dot on the icon.
    var collapsed = false
    @State private var hovering = false

    var body: some View {
        if collapsed {
            Image(systemName: section.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.primary : Theme.secondaryText)
                .frame(width: 40, height: 32)
                .overlay(alignment: .topTrailing) {
                    // A count is information, not a warning: only "!" is coloured.
                    if let badge { Circle().fill(badge == "!" ? Theme.danger : Theme.ink(0.45)).frame(width: 6, height: 6).padding(6) }
                }
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.ink(selected ? 0.09 : hovering ? 0.05 : 0)))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .help(badge.map { "\(section.title) · \($0)" } ?? section.title)
        } else {
            expandedRow
        }
    }

    private var expandedRow: some View {
        HStack(spacing: 9) {
            Image(systemName: section.symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 18)
                .foregroundStyle(selected ? Color.primary : Theme.secondaryText)
            Text(section.title)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Color.primary : Theme.ink(0.78))
                .lineLimit(1)
            Spacer()
            if let badge {
                Text(badge).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Theme.tertiaryText)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink(selected ? 0.09 : hovering ? 0.04 : 0)))
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sys = model.system
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(Color.pressure(sys.pressure)).frame(width: 6, height: 6)
                Text(L("Presión %@", L(sys.pressureLabel))).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                Spacer(minLength: 6)
                Text("Swap \(Fmt.bytes(sys.swapUsed))").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            footerBar("RAM", sys.memPercent / 100)
            footerBar("CPU", sys.cpuPercent / 100)
            let power = model.power
            if power.hasBattery || power.thermalLevel > 0 {
                HStack(spacing: 5) {
                    if let percent = power.batteryPercent {
                        Image(systemName: power.charging ? "battery.100percent.bolt" : percent < 20 ? "battery.25percent" : "battery.75percent")
                            .font(.system(size: 10)).foregroundStyle(!power.onAC && percent < 20 ? Theme.warning : Theme.tertiaryText)
                        Text(batteryText(power, percent)).font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if power.thermalLevel > 0 {
                        Image(systemName: "thermometer.medium").font(.system(size: 10)).foregroundStyle(power.thermalLevel >= 2 ? Theme.danger : Theme.warning)
                        Text(L(power.thermalLabel)).font(.system(size: 10)).foregroundStyle(power.thermalLevel >= 2 ? Theme.danger : Theme.warning).lineLimit(1)
                    }
                }
            }
        }
        .padding(10)
        .glass(cornerRadius: 8)
    }

    private func batteryText(_ power: PowerStatus, _ percent: Double) -> String {
        var text = "\(Int(percent.rounded()))%"
        if let minutes = power.minutesLeft { text += " · " + (minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min") }
        else if power.charging { text += " · " + L("cargando") }
        return text
    }

    private func footerBar(_ title: String, _ value: Double) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 10)).foregroundStyle(Theme.tertiaryText).frame(width: 26, alignment: .leading)
            UsageBar(fraction: value, tint: .usage(value))
            Text(Fmt.percent(value * 100)).font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(width: 30, alignment: .trailing)
        }
    }
}

/// The footer when the menu is folded: RAM and CPU as small rings with their figure inside, which fit the narrow column
/// and read without a legend. Memory pressure is a dot on the RAM ring, like a badge.
struct CollapsedFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sys = model.system
        VStack(spacing: 10) {
            MiniRing(label: "RAM", fraction: sys.memPercent / 100)
                .overlay(alignment: .topTrailing) {
                    Circle().fill(Color.pressure(sys.pressure)).frame(width: 7, height: 7)
                        .overlay(Circle().stroke(Theme.sidebar, lineWidth: 1.5))
                        .offset(x: 3, y: -1)
                }
                .help(L("Presión %@", L(sys.pressureLabel)) + " · RAM " + Fmt.percent(sys.memPercent) + " · Swap " + Fmt.bytes(sys.swapUsed))
            MiniRing(label: "CPU", fraction: sys.cpuPercent / 100)
                .help("CPU " + Fmt.percent(sys.cpuPercent))
            if model.pendingUpdate != nil {
                Button { model.showUpdate = true } label: { Image(systemName: "arrow.down") }
                    .buttonStyle(.icon(tint: Theme.link)).help(L("Hay una versión nueva"))
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .glass(cornerRadius: 8)
    }
}

/// The app's ring, small: the percentage inside and its name below.
private struct MiniRing: View {
    let label: String
    let fraction: Double

    var body: some View {
        VStack(spacing: 3) {
            RingGauge(value: fraction, lineWidth: 3) {
                Text("\(Int((min(max(fraction, 0), 1) * 100).rounded()))")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.ink(0.85))
            }
            .frame(width: 30, height: 30)
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.tertiaryText)
        }
    }
}
