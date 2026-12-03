import DevDeckCore
import AppKit
import SwiftUI

/// The Claude Code account in use, at the top of every page: who, how full, and a menu to move to another one.
struct AccountChip: View {
    @Environment(AppModel.self) private var model
    @State private var pending: AgentAccount?
    @State private var anchor = MenuAnchor.Box()

    var body: some View {
        let accounts = model.accounts.accounts(of: "Claude Code")
        if let active = accounts.first(where: \.active) {
            let window = active.windows.first { $0.name == "5 h" } ?? active.windows.first
            // An AppKit menu, built whole before it shows and anchored under the chip. SwiftUI's Menu split this label
            // into three pop-up buttons and filled its items in after opening, so the menu jumped as it appeared.
            Button { popUpMenu(accounts) } label: {
                HStack(spacing: 7) {
                    Circle().fill(window.map { Theme.level($0.percent / 100) } ?? Theme.success).frame(width: 6, height: 6)
                    Text(title(active)).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 190)
                    if let window {
                        Text("\(Int(window.percent.rounded()))%").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondaryText)
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(Theme.ink(0.05)))
                .overlay(Capsule().strokeBorder(Theme.ink(0.09)))
                .contentShape(Capsule())
                .background(MenuAnchor(box: anchor))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(L("Cuenta de Claude Code en uso: %@", active.email))
            .confirmationDialog(L("¿Cambiar %@ a %@?", "Claude Code", pending?.email ?? ""), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
                Button(L("Cambiar de cuenta")) {
                    if let account = pending { Task { await model.switchClaudeAccount(account) } }
                    pending = nil
                }
            } message: {
                Text(L("Las sesiones nuevas usarán esta cuenta. Las que ya están abiertas pueden necesitar reiniciarse."))
            }
        }
    }

    private func popUpMenu(_ accounts: [AgentAccount]) {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem.sectionHeader(title: "Claude Code"))
        for account in accounts {
            let item = MenuAction.item(title(account)) { if !account.active { pending = account } }
            item.state = account.active ? .on : .off
            item.isEnabled = account.active || switchable(account)
            if !account.windows.isEmpty {
                // Name and limits on two lines: on one line the menu cut the address in the middle.
                if #available(macOS 14.4, *) { item.subtitle = usage(account) } else { item.title += "  ·  " + usage(account) }
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction.item(L("Ver cuentas y límites")) {
            UserDefaults.standard.set("accounts", forKey: "agentsTab")
            model.selectedSection = .agents
        })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 8 : -8), in: view)
    }

    private func title(_ account: AgentAccount) -> String { account.alias ?? account.email }

    private func usage(_ account: AgentAccount) -> String {
        account.windows.prefix(2).map { "\(L($0.name)) \(Int($0.percent.rounded()))%" }.joined(separator: " · ")
    }

    private func switchable(_ account: AgentAccount) -> Bool {
        model.switchingAccount == nil && account.number != nil && (account.vaultID != nil || model.accounts.switcherPath != nil)
    }
}

/// The AppKit view behind the chip, so its menu opens right under it.
private struct MenuAnchor: NSViewRepresentable {
    final class Box { weak var view: NSView? }
    let box: Box

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { box.view = view }
}

/// A menu item that runs a closure.
private final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }

    static func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action  // the item keeps its action alive
        return item
    }
}
