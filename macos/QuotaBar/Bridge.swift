import Foundation

// MARK: - JSON contract (mirrors scripts/quota-bar/model.ts)

struct BarWindow: Decodable, Hashable {
    let label: String
    let leftPercent: Double?
    let resetLabel: String?
}

struct BarFact: Decodable, Hashable {
    let label: String
    let value: String
}

struct BarClaudeGrant: Decodable, Hashable, Identifiable {
    let id: String
    let label: String
    let endsAt: String?
    let usable: Bool
    let left: Int
    let total: Int
}

struct BarClaudeReset: Decodable, Hashable {
    let remaining: Int?
    let grants: [BarClaudeGrant]
}

struct BarAccount: Decodable, Hashable, Identifiable {
    var id: String { name }
    let name: String
    let displayName: String
    let status: String
    let error: String?
    let errorStatus: Int?
    let plan: String?
    let primaryLeft: Double?
    let windows: [BarWindow]
    let facts: [BarFact]
    var claudeReset: BarClaudeReset?
    let codexResetsAvailable: Int?
    let codexOverage: Bool
    let verificationUrl: String?

    var ok: Bool { status == "success" }
}

struct BarTotal: Decodable, Hashable {
    var leftSum: Double
    let of: Double
    var loaded: Int
    let count: Int
}

struct BarProvider: Decodable, Hashable, Identifiable {
    var id: String { type }
    let type: String
    let label: String
    var total: BarTotal?
    var accounts: [BarAccount]
}

struct BarItem: Decodable, Hashable {
    let type: String
    let leftPercents: [Double]
}

struct BarSnapshot: Decodable {
    let fetchedAt: Double
    var bar: [BarItem]
    var providers: [BarProvider]
}

struct Envelope: Decodable {
    let ok: Bool
    let kind: String?
    let message: String?
}

struct AccountEnvelope: Decodable { let account: BarAccount }

struct GrantsEnvelope: Decodable { let claudeReset: BarClaudeReset? }

struct ClaudeResetResult: Decodable {
    let result: String
    let requestId: String?
    let message: String?
}

struct OverageResult: Decodable {
    let outcome: String
    let value: Bool?
    let message: String?
}

enum BridgeError: Error {
    case bunMissing([String])
    case scriptMissing(String)
    case timedOut
    case remote(kind: String, message: String)
    case badOutput(String)

    var text: String {
        switch self {
        case .bunMissing(let paths): return "Bun not found. Looked in: \(paths.joined(separator: ", "))"
        case .scriptMissing(let path): return "Quota script not found at \(path). Rebuild usageMenu from the repo."
        case .timedOut: return "The quota script timed out after 90 seconds."
        case .remote(_, let message): return message
        case .badOutput(let detail): return "Unexpected output from the quota script: \(detail)"
        }
    }

    var isUnauthorized: Bool {
        if case .remote(let kind, _) = self { return kind == "unauthorized" }
        return false
    }
}

// MARK: - One-shot CLI runner

enum Bridge {
    static let bunCandidates = [
        NSString(string: "~/.bun/bin/bun").expandingTildeInPath,
        "/opt/homebrew/bin/bun",
        "/usr/local/bin/bun",
    ]

    /// Runs `bun scripts/quota-bar/cli.ts <args>` once and decodes its single JSON line.
    static func run<T: Decodable>(_ args: [String], key: String, as type: T.Type) async throws -> T {
        guard let bun = bunCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw BridgeError.bunMissing(bunCandidates)
        }
        let script = "\(Config.repoPath)/scripts/quota-bar/cli.ts"
        guard FileManager.default.fileExists(atPath: script) else { throw BridgeError.scriptMissing(script) }
        let (data, timedOut) = try await Task.detached(priority: .userInitiated) { () -> (Data, Bool) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: bun)
            process.arguments = [script] + args
            process.currentDirectoryURL = URL(fileURLWithPath: Config.repoPath)
            var env = ProcessInfo.processInfo.environment
            env["CPA_MANAGEMENT_KEY"] = key  // env, never argv: keeps the key out of `ps`
            env["CPA_BASE_URL"] = Config.baseURL
            process.environment = env
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            try process.run()
            // ponytail: hard stop so a hung request can't leave a process behind.
            let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: killer)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            killer.cancel()
            return (data, process.terminationReason == .uncaughtSignal)
        }.value
        if timedOut { throw BridgeError.timedOut }

        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else {
            throw BridgeError.badOutput(String(data: data.prefix(200), encoding: .utf8) ?? "")
        }
        if !envelope.ok {
            throw BridgeError.remote(kind: envelope.kind ?? "failed", message: envelope.message ?? "Failed")
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw BridgeError.badOutput(String(describing: error))
        }
    }
}
