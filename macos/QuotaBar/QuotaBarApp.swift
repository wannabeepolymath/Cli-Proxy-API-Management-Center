import AppKit
import SwiftUI

@main
struct QuotaBarApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            RootView().environmentObject(store)
        } label: {
            BarLabel(items: store.snapshot?.bar ?? [])
        }
        .menuBarExtraStyle(.window)
    }
}

/// Provider logos with their average % left, e.g. [Claude] 98%  [Codex] 10%.
/// The menu bar ignores font modifiers on Text, so the label is drawn as one
/// template image (macOS tints it for light/dark menu bars, like other icons).
struct BarLabel: View {
    let items: [BarItem]

    var body: some View {
        Image(nsImage: Self.render(items))
            .accessibilityLabel(items.isEmpty ? "Quotas" : items.map { "\($0.type) \(Int($0.leftPercent))%" }.joined(separator: ", "))
    }

    /// Logos are copied into the app's Resources by build.sh, named by provider type.
    static func logo(_ type: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: type, withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 13, height: 13)  // SVGs declare 1em; set a real size
        return image
    }

    @MainActor static func render(_ items: [BarItem]) -> NSImage {
        let content = HStack(spacing: 7) {
            if items.isEmpty {
                // Nothing loaded yet this launch; still give the user something to click.
                Text("Quota").font(.system(size: 11, weight: .medium))
            }
            ForEach(items, id: \.self) { item in
                HStack(spacing: 3) {
                    if let logo = logo(item.type) {
                        Image(nsImage: logo).resizable().frame(width: 13, height: 13)
                    } else {
                        Text(item.type.prefix(1).uppercased()).font(.system(size: 10, weight: .bold))
                    }
                    Text("\(Int(item.leftPercent))%").font(.system(size: 10, weight: .medium)).monospacedDigit()
                }
            }
        }
        .foregroundStyle(.black)
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}

enum Route: Equatable {
    case list
    case account(String)
    case claudeReset(String)
    case codexReset(String)
    case overage(String)
}

/// Claude claim that may have reached Anthropic; retried only with the same request ID.
/// Recorded before the CLI is spawned, so a crash or timeout can't lose it.
struct PendingClaim {
    let grantId: String
    let requestId: String
    let createdAt: Date
    var expired: Bool { Date().timeIntervalSince(createdAt) >= 10 * 60 }
}

/// Claude results that prove the claim settled (the panel clears its journal on these).
private let settledClaudeResults: Set<String> = ["reset", "already_used", "cooldown_clear_failed"]

@MainActor
final class Store: ObservableObject {
    @Published var snapshot: BarSnapshot?
    @Published var loading = false
    @Published var error: String?
    @Published var needsKey: Bool
    @Published var route: Route = .list
    @Published var busy: Set<String> = []
    @Published var notice: [String: String] = [:]
    // Session-only safety state (the panel keeps the same in tab memory).
    @Published var pendingClaims: [String: PendingClaim] = [:]
    /// Overage writes that may have reached ChatGPT; only the same value may follow.
    @Published var unconfirmedOverage: [String: Bool] = [:]
    @Published var knownOverage: [String: Bool] = [:]
    /// After Anthropic answers 429, Claude is left out of refreshes until this time.
    @Published var claudePausedUntil: Date?

    /// Opening the dropdown reuses results younger than this; Refresh always fetches.
    private let reuseWindow: TimeInterval = 10 * 60
    private let claudeBackoff: TimeInterval = 15 * 60
    var claudePaused: Bool { (claudePausedUntil ?? .distantPast) > Date() }

    /// Read from the Keychain once per launch: every read can raise the
    /// "allow access" prompt, so later fetches use this in-memory copy.
    private var key: String

    init() {
        key = Keychain.read() ?? ""
        needsKey = key.isEmpty
    }

    /// Spending or writing while a snapshot is in flight would let the older
    /// snapshot overwrite the fresh result.
    var actionsLocked: Bool { loading }

    func account(_ name: String) -> (BarProvider, BarAccount)? {
        for provider in snapshot?.providers ?? [] {
            if let account = provider.accounts.first(where: { $0.name == name }) { return (provider, account) }
        }
        return nil
    }

    func saveKey(_ value: String) {
        Keychain.save(value)
        key = value
        needsKey = false
        refreshAll()
    }

    func openPanel() {
        if let url = URL(string: "\(Config.baseURL)/management.html") { NSWorkspace.shared.open(url) }
    }

    /// The dropdown opened: never land on a confirm page left over from last time.
    func menuOpened() {
        switch route {
        case .claudeReset(let name), .codexReset(let name), .overage(let name): route = .account(name)
        default: break
        }
        refreshAll(force: false)
    }

    /// Loads every credential once. Opening the dropdown (force: false) reuses a
    /// result from the last 10 minutes; the Refresh button (force: true) always fetches.
    func refreshAll(force: Bool = true) {
        // An action in flight would be overwritten by this (older) snapshot.
        guard !needsKey, !loading, busy.isEmpty else { return }
        if !force, error == nil, let fetched = snapshot?.fetchedAt,
           Date().timeIntervalSince1970 - fetched / 1000 < reuseWindow { return }
        let skipClaude = claudePaused
        loading = true
        Task {
            defer { loading = false }
            do {
                let fresh = try await Bridge.run(
                    ["snapshot"] + (skipClaude ? ["--skip", "claude"] : []), key: key, as: BarSnapshot.self)
                snapshot = mergeClaude(old: snapshot, new: fresh, skipped: skipClaude)
                error = nil
            } catch let failure as BridgeError {
                handle(failure)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// While Claude is paused (or just got a 429), keep the last good Claude data
    /// instead of showing errors, and start/extend the pause on a fresh 429.
    private func mergeClaude(old: BarSnapshot?, new: BarSnapshot, skipped: Bool) -> BarSnapshot {
        let freshClaude = new.providers.first { $0.type == "claude" }
        let limited = freshClaude?.accounts.contains { $0.errorStatus == 429 } ?? false
        if limited { claudePausedUntil = Date().addingTimeInterval(claudeBackoff) }
        guard skipped || limited, let old,
              let oldClaude = old.providers.first(where: { $0.type == "claude" }) else { return new }
        var merged = new
        merged.providers.removeAll { $0.type == "claude" }
        merged.providers.insert(oldClaude, at: 0)  // Claude is first in the panel's tab order
        merged.bar.removeAll { $0.type == "claude" }
        if let item = old.bar.first(where: { $0.type == "claude" }) { merged.bar.insert(item, at: 0) }
        return merged
    }

    func refresh(_ name: String) {
        if claudePaused, account(name)?.0.type == "claude" {
            notice[name] = pausedNotice
            return
        }
        perform(name, ["refresh", "--name", name]) { (envelope: AccountEnvelope) in
            if envelope.account.errorStatus == 429 {
                self.claudePausedUntil = Date().addingTimeInterval(self.claudeBackoff)
                self.notice[name] = self.pausedNotice
            } else {
                self.replace(envelope.account)
            }
        }
    }

    var pausedNotice: String {
        "Anthropic rate-limited the usage checks. Claude is paused until \(pausedTime); showing the last numbers."
    }

    var pausedTime: String {
        (claudePausedUntil ?? Date()).formatted(date: .omitted, time: .shortened)
    }

    /// Banked Claude resets are read only when that account's page opens.
    func loadGrantsIfNeeded(_ name: String) {
        guard !claudePaused, let (provider, account) = account(name), provider.type == "claude",
              account.ok, account.claudeReset == nil, !busy.contains(name) else { return }
        perform(name, ["claude-grants", "--name", name]) { (envelope: GrantsEnvelope) in
            guard var current = self.account(name)?.1 else { return }
            current.claudeReset = envelope.claudeReset
            self.replace(current)
        }
    }

    func resetCodex(_ name: String) {
        guard !actionsLocked else { return }
        route = .account(name)
        perform(name, ["codex-reset", "--name", name]) { (envelope: AccountEnvelope) in
            self.replace(envelope.account)
            self.notice[name] = "Quota reset."
        }
    }

    func setOverage(_ name: String, allow: Bool) {
        if actionsLocked { return }
        if let pinned = unconfirmedOverage[name], pinned != allow { return }
        route = .account(name)
        let hadPin = unconfirmedOverage[name] != nil
        // Pin before sending: if the CLI dies mid-write, the write may still land.
        unconfirmedOverage[name] = allow
        // A crashed or timed-out CLI never reaches `done`, so the pin stays: the write may still land.
        perform(name, ["codex-overage", "--name", name, "--value", allow ? "true" : "false"]) { (r: OverageResult) in
            switch r.outcome {
            case "applied":
                // A clean first write settles; after an earlier ambiguous one the pin stays
                // for the session, because that earlier request may still arrive later.
                if !hadPin { self.unconfirmedOverage[name] = nil }
                self.knownOverage[name] = r.value ?? allow
                self.notice[name] = allow ? "Credits after the limit are now allowed." : "Credits after the limit are now not allowed."
            case "unconfirmed":
                self.notice[name] = r.message ?? "The change could not be confirmed. Only the same choice can be retried for now."
            default:
                // failed (rejected before reaching ChatGPT) or busy: nothing was written.
                if !hadPin { self.unconfirmedOverage[name] = nil }
                self.notice[name] = r.message ?? "Could not update the setting. Try again later."
            }
        }
    }

    func claimClaudeReset(_ name: String, grantId: String) {
        if actionsLocked { return }
        let existing = pendingClaims[name]
        if let existing, existing.expired || existing.grantId != grantId { return }
        route = .account(name)
        // UUIDs match Anthropic's request-id rule; generated here so a lost CLI can't lose it.
        let claim = existing ?? PendingClaim(grantId: grantId, requestId: UUID().uuidString, createdAt: Date())
        pendingClaims[name] = claim
        let args = ["claude-reset", "--name", name, "--grant", grantId, "--request-id", claim.requestId]
        // A crashed or timed-out CLI never reaches `done`, so the claim stays pinned.
        perform(name, args) { (r: ClaudeResetResult) in
            let settled = settledClaudeResults.contains(r.result)
            // On a first attempt every answer except "unknown" is definitive (a preflight
            // block never sent anything). On a retry, a refusal can't prove the earlier
            // request didn't spend, so only a settled result releases the claim.
            if settled || (existing == nil && r.result != "unknown") {
                self.pendingClaims[name] = nil
            }
            self.notice[name] = r.message ?? r.result
            if settled {
                // Runs after perform() releases the busy flag.
                Task { self.refresh(name) }
            }
        }
    }

    // MARK: helpers

    private func perform<T: Decodable>(
        _ name: String,
        _ args: [String],
        done: @escaping (T) -> Void
    ) {
        guard !busy.contains(name) else { return }
        busy.insert(name)
        notice[name] = nil
        Task {
            defer { busy.remove(name) }
            do {
                done(try await Bridge.run(args, key: key, as: T.self))
            } catch let failure as BridgeError {
                if failure.isUnauthorized { handle(failure) } else { notice[name] = failure.text }
            } catch {
                notice[name] = error.localizedDescription
            }
        }
    }

    private func handle(_ failure: BridgeError) {
        if failure.isUnauthorized {
            needsKey = true
            error = "Management key rejected. Enter it again."
        } else {
            error = failure.text
        }
    }

    private func replace(_ account: BarAccount) {
        guard var current = snapshot else { return }
        for p in current.providers.indices {
            if let a = current.providers[p].accounts.firstIndex(where: { $0.name == account.name }) {
                current.providers[p].accounts[a] = account
            }
        }
        snapshot = current
    }
}
