import DevDeckCore
import SwiftUI

/// The checkup's banner, built like the health hero in Overview: a ring, a verdict, a few figures and one button.
/// Colour only where it means something (the ring's level, the status dot); the rest is ink on glass.
/// `onOverview`: the compact version that takes you to the checkup instead of showing its groups.
struct CheckupCallout: View {
    @Environment(AppModel.self) private var model
    var onOverview = false

    var body: some View {
        let s = model.system
        let disk = model.checkupSelectedBytes(disk: true)
        let memory = model.checkupSelectedBytes(disk: false)
        let checked = model.checkupDate != nil
        let found = checked && (disk > 0 || memory > 0)
        let ringSize: CGFloat = onOverview ? 120 : 150
        let diskUsed = s.diskTotal > 0 ? 1 - Double(s.diskFree) / Double(s.diskTotal) : 0
        HStack(spacing: 30) {
            // Disk as it is now; what the checkup can give back is the figure in the middle.
            // While it runs the ring is the checkup's own progress, in the neutral tint; after, the disk as it is.
            let cleaning = model.checkupCleaningActive ? model.checkupCleaning : nil
        // Progress is not an alarm: neutral while measuring or cleaning, coloured by level only for the disk.
        RingGauge(value: cleaning?.fraction ?? (model.checkupRunning ? model.checkupFraction : diskUsed), lineWidth: 8, semantic: !model.checkupBusy) {
                VStack(spacing: 2) {
                    if let cleaning {
                        Text(Fmt.bytes(cleaning.freedDisk)).font(.system(size: onOverview ? 22 : 26, weight: .semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                        Text(L("liberados")).font(.system(.caption).weight(.semibold)).foregroundStyle(Theme.secondaryText)
                        Text(L("de %@", Fmt.bytes(cleaning.total))).font(.caption2).foregroundStyle(Theme.tertiaryText)
                    } else if model.checkupRunning {
                        Text("\(Int((model.checkupFraction * 100).rounded()))%").font(.system(size: onOverview ? 24 : 30, weight: .semibold).monospacedDigit())
                            .contentTransition(.numericText())
                        Text(L("revisado")).font(.system(.caption).weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    } else if found {
                        Text(Fmt.bytes(disk)).font(.system(size: onOverview ? 24 : 30, weight: .semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Text(L("recuperables")).font(.system(.caption).weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    } else {
                        Text(Fmt.bytes(s.diskFree)).font(.system(size: onOverview ? 24 : 30, weight: .semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Text(L("libres")).font(.system(.caption).weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    }
                    if !model.checkupBusy {
                        Text(L("de %@", Fmt.bytes(s.diskTotal))).font(.caption2).foregroundStyle(Theme.tertiaryText)
                    }
                }
                .padding(.horizontal, 14)
            }
            .frame(width: ringSize, height: ringSize)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle().fill(dotColor(found: found)).frame(width: 10, height: 10)
                        Text(title(found: found)).font(.system(size: 17, weight: .semibold))
                    }
                    if !model.checkupRunning {
                        Text(detail(found: found)).font(.callout).foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true).lineLimit(2).truncationMode(.middle)
                    }
                }
                if model.checkupRunning { CheckupStepsList() }
                HStack(spacing: 14) {
                    if found && !model.checkupBusy {
                        MetricRing(title: L("Disco"), value: s.diskTotal > 0 ? Double(disk) / Double(s.diskTotal) : 0, text: Fmt.bytes(disk),
                                   subtitle: L("recuperables"), size: 72, colors: [Theme.tint, Theme.tint])
                        if memory > 0 {
                            MetricRing(title: L("Memoria"), value: s.memTotal > 0 ? Double(memory) / Double(s.memTotal) : 0, text: Fmt.bytes(memory),
                                       subtitle: L("aproximado"), size: 72, colors: [Theme.tint, Theme.tint])
                        }
                        MetricRing(title: L("Marcados"), value: model.checkupItems.isEmpty ? 0 : Double(model.checkupSelection.count) / Double(model.checkupItems.count),
                                   text: "\(model.checkupSelection.count)", subtitle: L("de %@", "\(model.checkupItems.count)"), size: 72, colors: [Theme.tint, Theme.tint])
                        Spacer(minLength: 0)
                    }
                    if let cleaning, !onOverview {
                        Button { model.stopCheckupCleaning() } label: { Label(L("Detener"), systemImage: "stop.circle") }
                            .buttonStyle(.pill(prominent: false))
                            .disabled(cleaning.stopRequested)
                    } else {
                        Button(action: act) {
                            Label(buttonTitle(found: found), systemImage: model.checkupBusy ? "hourglass" : found && onOverview ? "arrow.right" : "stethoscope")
                        }
                        .buttonStyle(.pill(prominent: !model.checkupBusy))
                        .disabled(model.checkupBusy && !onOverview)
                        .keyboardShortcut(onOverview ? nil : .defaultAction)
                    }
                    if let date = model.checkupDate, !model.checkupBusy {
                        Text(L("revisado %@", relative(date))).font(.caption).foregroundStyle(Theme.tertiaryText)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .glass(cornerRadius: 12)
        .animation(.easeOut(duration: 0.2), value: model.checkupBusy)
        .animation(.easeOut(duration: 0.35), value: model.checkupCleaning?.fraction ?? 0)
        .animation(.easeOut(duration: 0.35), value: model.checkupFraction)
    }

    private func dotColor(found: Bool) -> Color {
        if model.checkupCleaningActive { return Theme.success }
        if model.checkupRunning { return Theme.tint }
        guard model.checkupDate != nil else { return Theme.tint }
        return found ? Theme.warning : Theme.success
    }

    private func title(found: Bool) -> String {
        if model.checkupCleaningActive { return L("Limpiando tu Mac…") }
        if model.checkupRunning { return L("Revisando tu Mac…") }
        guard model.checkupDate != nil else { return L("¿Cuánto espacio te sobra?") }
        return found ? L("Hay espacio que recuperar") : L("Tu Mac está en orden")
    }

    private func detail(found: Bool) -> String {
        if let cleaning = model.checkupCleaning, !cleaning.finished {
            guard let current = cleaning.current else { return L("Terminando…") }
            return "\(current.group.title) · \(current.title)"
        }
        if model.checkupRunning { return model.cacheScanProgress ?? model.checkupProgress ?? "" }
        guard model.checkupDate != nil else {
            return L("En un minuto mide cachés, builds, Docker, Xcode, procesos olvidados y memoria retenida. No borra nada sin preguntarte.")
        }
        if found {
            let memory = model.checkupSelectedBytes(disk: false)
            let marked = memory > 0 ? L("Con lo marcado recuperas %@ de disco y unos %@ de memoria.", Fmt.bytes(model.checkupSelectedBytes(disk: true)), Fmt.bytes(memory))
                                    : L("Con lo marcado recuperas %@ de disco.", Fmt.bytes(model.checkupSelectedBytes(disk: true)))
            return marked + " " + L("Ahora tienes %@ libres.", Fmt.bytes(model.system.diskFree))
        }
        return L("No hay nada que valga la pena recuperar ahora mismo.")
    }

    private func buttonTitle(found: Bool) -> String {
        if model.checkupCleaningActive { return onOverview ? L("Ver la limpieza") : L("Limpiando") }
        if model.checkupRunning { return onOverview ? L("Ver la revisión") : L("Revisando") }
        if onOverview { return found ? L("Ver y limpiar") : L("Revisar mi Mac") }
        return model.checkupDate == nil ? L("Revisar mi Mac") : L("Revisar otra vez")
    }

    private func act() {
        if onOverview {
            let rerun = model.checkupDate == nil && !model.checkupBusy
            model.selectedSection = .checkup
            if rerun { Task { await model.runCheckup() } }
        } else {
            Task { await model.runCheckup() }
        }
    }
}

/// Each step with its state: done, running (with its detail) or still to come.
private struct CheckupStepsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(CheckupStep.allCases.filter { $0 != .xcode || model.xcodeAvailable }, id: \.rawValue) { step in
                let state = step.rawValue < model.checkupStep ? 2 : step.rawValue == model.checkupStep ? 1 : 0
                HStack(spacing: 8) {
                    Group {
                        if state == 2 { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success) }
                        else if state == 1 { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "circle").foregroundStyle(Theme.tertiaryText) }
                    }
                    .font(.system(size: 12)).frame(width: 14)
                    Image(systemName: step.symbol).font(.system(size: 11)).foregroundStyle(state == 0 ? Theme.tertiaryText : Theme.secondaryText).frame(width: 14)
                    Text(step.title).font(.system(size: 12, weight: state == 1 ? .medium : .regular))
                        .foregroundStyle(state == 0 ? Theme.tertiaryText : .primary)
                    if state == 1, let detail = model.cacheScanProgress ?? model.checkupProgress {
                        Text("· " + detail).font(.system(size: 12)).foregroundStyle(Theme.tertiaryText).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        }
    }
}
