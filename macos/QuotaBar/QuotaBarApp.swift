import AppKit
import SwiftUI

@main
struct QuotaBarApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            RootView().environmentObject(store)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chart.bar.fill")
                if !store.title.isEmpty { Text(store.title).monospacedDigit() }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

enum Route: Equatable {
    case list
    case account(String)
    case claudeReset(String)
    case codexReset(String)
    case overage(String)
}

/// Claude claim whose outcome is unknown; retried only with the same request ID.
struct PendingClaim {
    let grantId: String
    let requestId: String
    let createdAt: Date
    var expired: Bool { Date().timeIntervalSince(createdAt) >= 10 * 60 }
}

@MainActor
final class Store: ObservableObject {
    @Published var snapshot: BarSnapshot?
    @Published var title = ""
    @Published var loading = false
    @Published var error: String?
    @Published var needsKey = Keychain.read() == nil
    @Published var route: Route = .list
    @Published var busy: Set<String> = []
    @Published var notice: [String: String] = [:]
    // Session-only safety state (the panel keeps the same in tab memory).
    @Published var pendingClaims: [String: PendingClaim] = [:]
    @Published var unconfirmedOverage: [String: Bool] = [:]
    @Published var knownOverage: [String: Bool] = [:]

    private var key: String { Keychain.read() ?? "" }

    func account(_ name: String) -> (BarProvider, BarAccount)? {
        for provider in snapshot?.providers ?? [] {
            if let account = provider.accounts.first(where: { $0.name == name }) { return (provider, account) }
        }
        return nil
    }

    func saveKey(_ value: String) {
        Keychain.save(value)
        needsKey = false
        refreshAll()
    }

    func openPanel() {
        if let url = URL(string: "\(Config.baseURL)/management.html") { NSWorkspace.shared.open(url) }
    }

    /// Loads every credential once. Called when the dropdown opens and on Refresh.
    func refreshAll() {
        guard !needsKey, !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let result = try await Bridge.run(["snapshot"], key: key, as: BarSnapshot.self)
                snapshot = result
                title = result.title
                error = nil
            } catch let failure as BridgeError {
                handle(failure)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func refresh(_ name: String) {
        perform(name, ["refresh", "--name", name]) { (envelope: AccountEnvelope) in
            self.replace(envelope.account)
        }
    }

    func resetCodex(_ name: String) {
        route = .account(name)
        perform(name, ["codex-reset", "--name", name]) { (envelope: AccountEnvelope) in
            self.replace(envelope.account)
            self.notice[name] = "Quota reset."
        }
    }

    func setOverage(_ name: String, allow: Bool) {
        route = .account(name)
        perform(name, ["codex-overage", "--name", name, "--value", allow ? "true" : "false"]) { (r: OverageResult) in
            switch r.outcome {
            case "applied":
                self.unconfirmedOverage[name] = nil
                self.knownOverage[name] = r.value ?? allow
                self.notice[name] = allow ? "Credits after the limit are now allowed." : "Credits after the limit are now not allowed."
            case "unconfirmed":
                self.unconfirmedOverage[name] = allow
                self.notice[name] = "The change could not be confirmed. Only the same choice can be retried for now."
            case "busy":
                self.notice[name] = "This account is already being updated. Try again in a moment."
            default:
                self.notice[name] = r.message ?? "Could not update the setting. Try again later."
            }
        }
    }

    func claimClaudeReset(_ name: String, grantId: String) {
        let pending = pendingClaims[name]
        if let pending, pending.expired || pending.grantId != grantId { return }
        route = .account(name)
        var args = ["claude-reset", "--name", name, "--grant", grantId]
        if let pending { args += ["--request-id", pending.requestId] }
        perform(name, args) { (r: ClaudeResetResult) in
            switch r.result {
            case "unknown":
                if let id = r.requestId {
                    self.pendingClaims[name] = PendingClaim(
                        grantId: grantId, requestId: id, createdAt: pending?.createdAt ?? Date())
                }
            case "blocked" where pending != nil:
                break  // still ambiguous: keep the claim pinned until it expires
            default:
                self.pendingClaims[name] = nil
            }
            self.notice[name] = r.message ?? r.result
            if r.result != "unknown" && r.result != "blocked" { self.refresh(name) }
        }
    }

    // MARK: helpers

    private func perform<T: Decodable>(_ name: String, _ args: [String], done: @escaping (T) -> Void) {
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
