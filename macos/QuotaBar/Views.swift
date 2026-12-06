import AppKit
import SwiftUI

// MARK: - Shared bits

let providerColors: [String: Color] = [
    "claude": Color(red: 0.85, green: 0.47, blue: 0.34),
    "codex": Color(red: 0.06, green: 0.64, blue: 0.50),
    "antigravity": Color(red: 0.26, green: 0.52, blue: 0.96),
    "xai": .gray,
    "kimi": .indigo,
    "devin": .teal,
    "meta": .blue,
    "copilot": .purple,
    "plugin": .brown,
]

func barColor(_ left: Double) -> Color {
    left < 10 ? .red : left < 30 ? .orange : .green
}

func pct(_ value: Double?) -> String {
    guard let value else { return "--" }
    return "\(Int(value.rounded()))%"
}

struct Dot: View {
    let type: String
    var body: some View {
        Circle().fill(providerColors[type] ?? .gray).frame(width: 8, height: 8)
    }
}

struct Meter: View {
    let left: Double?
    var height: CGFloat = 5
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                if let left {
                    Capsule().fill(barColor(left))
                        .frame(width: geo.size.width * CGFloat(max(0, min(100, left)) / 100))
                }
            }
        }
        .frame(height: height)
        .accessibilityLabel(left.map { "\(Int($0.rounded())) percent left" } ?? "Unknown")
    }
}

struct Chip: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11)).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}

struct Pill: View {
    let title: String
    var prominent = false
    var warn = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12))
                .foregroundStyle(prominent ? Color.white : warn ? Color.orange : Color.primary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(prominent ? Color.accentColor : Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }
}

struct Header: View {
    let title: String
    var back: (() -> Void)?
    var body: some View {
        ZStack {
            Text(title).font(.system(size: 13, weight: .semibold))
            if let back {
                HStack {
                    Button(action: back) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                            .frame(width: 26, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Back")
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 8).padding(.top, 9).padding(.bottom, 6)
    }
}

struct Notice: View {
    let text: String?
    var body: some View {
        if let text {
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 6)
        }
    }
}

/// A ScrollView inside a menu bar window collapses to zero height; this one
/// measures its content and grows up to `maxHeight`, scrolling only past that.
struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content.background(
                GeometryReader { geo in Color.clear.preference(key: HeightKey.self, value: geo.size.height) })
        }
        .frame(height: min(height, maxHeight))
        .onPreferenceChange(HeightKey.self) { height = $0 }
    }
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        Group {
            if store.needsKey {
                KeyPromptView()
            } else {
                switch store.route {
                case .list: ListView()
                case .account(let name): AccountView(name: name)
                case .claudeReset(let name): ClaudeResetView(name: name)
                case .codexReset(let name): CodexResetView(name: name)
                case .overage(let name): OverageView(name: name)
                }
            }
        }
        .frame(width: 330)
        .onAppear { store.menuOpened() }
        // MenuBarExtra keeps the view alive between opens; reload each time it opens.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.menuOpened()
        }
        .background(
            // No Quit button: ⌘Q quits while the dropdown is focused.
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q").opacity(0)
        )
    }
}

// MARK: - List

struct ListView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Quotas").font(.system(size: 13, weight: .semibold))
                Spacer()
                if store.loading {
                    ProgressView().controlSize(.small)
                    Text("Loading…").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if let snapshot = store.snapshot {
                    Text(updatedLabel(snapshot.fetchedAt)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)

            if let error = store.error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.bottom, 8)
            }

            if let snapshot = store.snapshot {
                CappedScroll(maxHeight: 520) {
                    VStack(spacing: 0) {
                        ForEach(snapshot.providers) { ProviderSection(provider: $0) }
                    }
                }
                // Dimmed while reloading, and when the last reload failed (data is old).
                .opacity(store.loading || store.error != nil ? 0.55 : 1)
            } else if !store.loading && store.error == nil {
                Text("No credentials found.").font(.system(size: 12)).foregroundStyle(.secondary).padding(14)
            }

            Divider()
            HStack(spacing: 0) {
                Button { store.refreshAll() } label: {
                    Label("Refresh", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                }
                .disabled(store.loading)
                Divider().frame(height: 18)
                Button { store.openPanel() } label: { Text("Open panel").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.plain).font(.system(size: 12)).padding(.vertical, 8)
        }
    }

    private func updatedLabel(_ ms: Double) -> String {
        let seconds = Date().timeIntervalSince1970 - ms / 1000
        if seconds < 60 { return "Updated just now" }
        return "Updated \(Int(seconds / 60)) min ago"
    }
}

struct ProviderSection: View {
    @EnvironmentObject var store: Store
    let provider: BarProvider

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Divider().padding(.bottom, 5)
            HStack(alignment: .firstTextBaseline) {
                Dot(type: provider.type)
                Text(provider.label).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let t = provider.total {
                    Text("\(Int(t.leftSum))%").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    + Text(" of \(Int(t.of))%" + (t.loaded < t.count ? " · \(t.loaded) of \(t.count) loaded" : ""))
                        .font(.system(size: 12)).foregroundColor(.secondary)
                } else {
                    Text(provider.accounts.count == 1 ? "1 account" : "\(provider.accounts.count) accounts")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            ForEach(provider.accounts) { account in
                Button { store.route = .account(account.name) } label: { AccountRow(account: account) }
                    .buttonStyle(.plain)
            }
            if provider.type == "claude" && store.claudePaused {
                Text("Rate-limited by Anthropic · paused until \(store.pausedTime) · last numbers shown")
                    .font(.system(size: 11)).foregroundStyle(.orange).padding(.top, 2)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 9)
    }
}

struct AccountRow: View {
    let account: BarAccount
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Text(account.displayName).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if account.ok {
                Meter(left: account.primaryLeft).frame(width: 86)
                Text(pct(account.primaryLeft)).font(.system(size: 12)).monospacedDigit()
                    .frame(width: 36, alignment: .trailing)
            } else {
                Text(account.verificationUrl != nil ? "Needs verification" : (account.error ?? "Failed"))
                    .font(.system(size: 11)).foregroundStyle(.red).lineLimit(1)
                    .frame(width: 130, alignment: .trailing)
            }
            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.06 : 0)))
        .padding(.horizontal, -6)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

// MARK: - Account

struct AccountView: View {
    @EnvironmentObject var store: Store
    let name: String

    var body: some View {
        if let (provider, account) = store.account(name) {
            let busy = store.busy.contains(name)
            VStack(spacing: 0) {
                Header(title: "\(provider.label) account") { store.route = .list }
                HStack(spacing: 8) {
                    Dot(type: provider.type)
                    Text(account.displayName).font(.system(size: 12, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                    if let plan = account.plan { Chip(text: plan) }
                    if let reset = account.claudeReset, let left = reset.remaining {
                        Chip(text: "Resets remaining \(left)")
                    }
                    if let n = account.codexResetsAvailable { Chip(text: "Manual resets \(n)") }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.bottom, 10)

                CappedScroll(maxHeight: 440) {
                    VStack(spacing: 0) {
                        if !account.ok {
                            Divider()
                            Text(account.error ?? "Quota could not be loaded.").font(.system(size: 12))
                                .foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                        }
                        ForEach(account.windows, id: \.self) { WindowRow(window: $0) }
                        ForEach(account.facts, id: \.self) { fact in
                            FactRow(label: fact.label, value: fact.value)
                        }
                        // Spent grants (0 left) are hidden, matching the dashboard.
                        let banked = account.claudeReset?.grants.filter { $0.left > 0 } ?? []
                        if !banked.isEmpty {
                            Divider()
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Banked reset expiry").font(.system(size: 12)).foregroundStyle(.secondary)
                                ForEach(banked) { grant in
                                    HStack {
                                        Text("\(grant.label) · \(grant.left) / \(grant.total) left")
                                        Spacer()
                                        Text(grant.endsAt.map(formatDate) ?? "Expiry unknown")
                                    }
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 7)
                        }
                        if account.codexOverage && account.ok {
                            Divider()
                            HStack {
                                Text("Credits after limit").foregroundStyle(.secondary)
                                Spacer()
                                Text(overageState(account.name))
                                Button("Configure") { store.route = .overage(name) }
                                    .buttonStyle(.link).disabled(busy || store.actionsLocked)
                            }
                            .font(.system(size: 12)).padding(.horizontal, 14).padding(.vertical, 7)
                        }
                    }
                }

                Notice(text: store.notice[name])
                    .onAppear { store.loadGrantsIfNeeded(name) }
                Divider()
                FlowActions(account: account, busy: busy)
            }
        } else {
            VStack {
                Header(title: "Account") { store.route = .list }
                Text("This credential is no longer listed.").font(.system(size: 12)).padding(14)
            }
        }
    }

    private func overageState(_ name: String) -> String {
        if let target = store.unconfirmedOverage[name] { return "Unconfirmed (\(target ? "allow" : "don't allow"))" }
        if let known = store.knownOverage[name] { return known ? "Allowed" : "Not allowed" }
        return "Unknown"
    }
}

struct FlowActions: View {
    @EnvironmentObject var store: Store
    let account: BarAccount
    let busy: Bool

    var body: some View {
        HStack(spacing: 6) {
            let locked = busy || store.actionsLocked
            if let reset = account.claudeReset, account.ok {
                let pending = store.pendingClaims[account.name]
                let canClaim = pending.map { !$0.expired } ?? reset.grants.contains { $0.usable }
                Pill(title: pending == nil || busy ? "↺ Reset limits" : "↺ Retry the same claim", warn: true) {
                    store.route = .claudeReset(account.name)
                }
                .disabled(locked || !canClaim)
            }
            if let n = account.codexResetsAvailable, n > 0, account.ok {
                Pill(title: "↺ Reset quota", warn: true) { store.route = .codexReset(account.name) }
                    .disabled(locked)
            }
            if let link = account.verificationUrl, let url = URL(string: link) {
                Pill(title: "Open verification link", prominent: true) { NSWorkspace.shared.open(url) }
            }
            Pill(title: busy ? "Working…" : (account.ok ? "↻ Refresh this account" : "↻ Retry")) {
                store.refresh(account.name)
            }
            .disabled(busy)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

struct WindowRow: View {
    let window: BarWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(window.label).font(.system(size: 12, weight: .medium))
                Spacer()
                Text("\(pct(window.leftPercent)) left").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            Meter(left: window.leftPercent, height: 7)
            HStack {
                Text(window.leftPercent.map { "\(Int((100 - $0).rounded()))% used" } ?? "")
                Spacer()
                if let reset = window.resetLabel { Text("Resets \(reset)") }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .overlay(alignment: .top) { Divider() }
    }
}

struct FactRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(.system(size: 12)).padding(.horizontal, 14).padding(.vertical, 7)
        .overlay(alignment: .top) { Divider() }
    }
}

func formatDate(_ iso: String) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    guard let date else { return iso }
    return "Expires " + date.formatted(date: .abbreviated, time: .omitted)
}

// MARK: - Confirm sheets

struct ClaudeResetView: View {
    @EnvironmentObject var store: Store
    let name: String
    @State private var selected: String?

    var body: some View {
        let account = store.account(name)?.1
        let grants = account?.claudeReset?.grants ?? []
        let pending = store.pendingClaims[name]
        VStack(alignment: .leading, spacing: 8) {
            Header(title: "Banked resets") { store.route = .account(name) }
            Group {
                if let pending {
                    Text(pending.expired
                        ? "The retry window has expired. Further claims are blocked until usageMenu restarts. Check your Claude account before doing anything else."
                        : "The last claim's outcome is unknown and a reset may already have been spent. You can retry the same claim (same request ID) within 10 minutes.")
                } else {
                    Text("Uses one limited reset grant to clear this account's eligible Claude usage windows. Only confirm if you want to spend a reset.")
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            ForEach(grants) { grant in
                let enabled = pending.map { $0.grantId == grant.id && !$0.expired } ?? grant.usable
                Radio(
                    title: "\(grant.label)\(grant.endsAt.map { " · " + formatDate($0).lowercased() } ?? "")",
                    on: choice(grants, pending) == grant.id,
                    enabled: enabled
                ) { selected = grant.id }
            }
            if grants.isEmpty { Text("No reset grants available.").font(.system(size: 12)) }

            HStack {
                Spacer()
                Pill(title: "Cancel") { store.route = .account(name) }
                Pill(title: pending == nil ? "Reset limits" : "Retry the same claim", prominent: true) {
                    if let id = choice(grants, pending) { store.claimClaudeReset(name, grantId: id) }
                }
                .disabled(choice(grants, pending) == nil || pending?.expired == true || store.actionsLocked)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }

    /// A pending claim pins its own grant; otherwise the user's pick among usable grants.
    private func choice(_ grants: [BarClaudeGrant], _ pending: PendingClaim?) -> String? {
        if let pending { return pending.grantId }
        if let selected, grants.contains(where: { $0.id == selected && $0.usable }) { return selected }
        return nil
    }
}

struct CodexResetView: View {
    @EnvironmentObject var store: Store
    let name: String

    var body: some View {
        let left = store.account(name)?.1.codexResetsAvailable ?? 0
        VStack(alignment: .leading, spacing: 8) {
            Header(title: "Reset quota") { store.route = .account(name) }
            Text("Spends 1 of this account's manual resets (\(left) left) to reset its usage limits now.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Pill(title: "Cancel") { store.route = .account(name) }
                Pill(title: "Reset quota", prominent: true) { store.resetCodex(name) }
                    .disabled(left <= 0 || store.actionsLocked)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }
}

struct OverageView: View {
    @EnvironmentObject var store: Store
    let name: String
    @State private var allow: Bool?

    var body: some View {
        let pinned = store.unconfirmedOverage[name]
        let current = allow ?? pinned ?? store.knownOverage[name]
        VStack(alignment: .leading, spacing: 8) {
            Header(title: "Credits after limit") { store.route = .account(name) }
            Text("Allowing this lets apps keep going after the plan's usage limit by spending the account's credit balance. It applies to every app using this ChatGPT plan.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if pinned != nil {
                Text("The previous change could not be confirmed. Only the same choice can be retried for now.")
                    .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Radio(title: "Allow credits", on: current == true, enabled: pinned != false) { allow = true }
            Radio(title: "Don't allow credits", on: current == false, enabled: pinned != true) { allow = false }
            HStack {
                Spacer()
                Pill(title: "Cancel") { store.route = .account(name) }
                Pill(title: "Save", prominent: true) {
                    if let current { store.setOverage(name, allow: current) }
                }
                .disabled(current == nil || store.actionsLocked)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }
}

struct Radio: View {
    let title: String
    let on: Bool
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                Text(title).font(.system(size: 12))
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).stroke(on ? Color.accentColor : Color.primary.opacity(0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

// MARK: - Key prompt

struct KeyPromptView: View {
    @EnvironmentObject var store: Store
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Connect to proxy").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(Config.baseURL.replacingOccurrences(of: "http://", with: ""))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error = store.error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            SecureField("Management key", text: $key).textFieldStyle(.roundedBorder).onSubmit(save)
            Text("Saved in your macOS Keychain.").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Pill(title: "Save & load", prominent: true, action: save).disabled(key.isEmpty)
            }
        }
        .padding(14)
    }

    private func save() {
        guard !key.isEmpty else { return }
        store.error = nil
        store.saveKey(key)
    }
}
