import Foundation
import CryptoKit

public enum Source: String, Codable, Sendable, CaseIterable {
    case codex, claudeCode, orca
}

public enum Availability: String, Sendable {
    case notDetected, inaccessible, cachedOnly, partial, available, noObservations
}

public enum Issue: String, Codable, Sendable {
    case unavailableIndex, missingLog, missingTurn, unindexedTurn, ordinalMismatch, modelUnknown, identityUnknown
    case unverifiedParent, inheritedHistory, unknownBaseline, counterMismatch, unsupportedWrite
    case inconsistentAttribution, journalUnconfirmed, missingRegistry, missingDispatch
    case ambiguousID, missingID, missingFinal, conflictingSnapshots, invalidUsage
    case oversizedLine, malformedRecord, incompleteLine, unreadable, corruptArchive
    case staleHistory, cacheUnavailable, cacheDamaged, fileChanged
    case unverifiedSnapshot, threadIndexUnreadable, turnIndexUnreadable
}

public struct Coverage: Sendable {
    public internal(set) var availability: Availability = .notDetected
    public internal(set) var files = 0
    public internal(set) var compressedFiles = 0
    public internal(set) var filesReused = 0
    /// Source bytes streamed this pass, excluding bounded identity checks.
    public internal(set) var bytesRead: Int64 = 0
    public internal(set) var decodedBytes: UInt64 = 0
    public internal(set) var unchangedCounters = 0
    public internal(set) var duplicates = 0
    public internal(set) var matchedThreads = 0
    public internal(set) var observations = 0
    public internal(set) var earliest: Date?
    public internal(set) var latest: Date?
    public internal(set) var issues: [Issue: Int] = [:]

    mutating func note(_ issue: Issue, _ count: Int = 1) { issues[issue, default: 0] += count }
    mutating func observe(_ date: Date) {
        observations += 1
        earliest = min(earliest ?? date, date)
        latest = max(latest ?? date, date)
    }

    mutating func finish() {
        if files == 0, observations > 0 { availability = .cachedOnly }
        else if availability == .available {
            if !issues.isEmpty { availability = .partial }
            else if observations == 0 { availability = .noObservations }
        }
    }
}

public struct Agent: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case worker, bot, orcaUnassigned, orcaChild, codexChild, codexReview, codexStandalone
        case claude, claudeSubagent, unknown
    }

    /// Display context for a verified assignment. Never part of the worker's accounting key.
    public struct Dispatcher: Hashable, Sendable {
        public let id: String
        public let name: String
    }

    public let kind: Kind
    /// Stable opaque ID. Different sessions of a registered bot share the same ID.
    public let id: String?
    /// Registry display name only. Neither this nor a workspace path goes into the cache.
    public let name: String?
    public let isCurrentBotChat: Bool
    public let dispatcher: Dispatcher?

    init(_ kind: Kind, _ id: String? = nil, name: String? = nil, current: Bool = false,
         dispatcher: Dispatcher? = nil) {
        self.kind = kind
        self.id = id
        self.name = name
        self.isCurrentBotChat = current
        self.dispatcher = kind == .worker ? dispatcher : nil
    }
}

public struct UsageEvent: Sendable, Equatable, Identifiable {
    public let id: String
    public let time: Date
    public let tool: Source
    public let agent: Agent
    public let model: String?
    public let tokens: Int64
    public let issues: Set<Issue>
    public let compressed: Bool
    /// Pseudonymous physical provider thread or Claude agent, never a path.
    public let stream: String?
    /// Evidence for this increment only. The accepted total remains authoritative.
    public internal(set) var split: TokenSplit = .missing
}

public struct Snapshot: Sendable {
    public let events: [UsageEvent]
    public let coverage: [Source: Coverage]
    // Suppressed conflicts can establish prior identity, never an amount.
    var withheld = [ActivityEvidence.Fingerprint]()
}

public struct Locations: Sendable {
    public let codex: URL
    public let claudeProjects: URL
    public let orca: URL
    public let cache: URL?

    public init(codex: URL, claudeProjects: URL, orca: URL, cache: URL?) {
        self.codex = Self.directory(codex)
        self.claudeProjects = Self.directory(claudeProjects)
        self.orca = Self.directory(orca)
        self.cache = cache.map(Self.directory)
    }

    // Foundation strips the physical prefix only while the leaf exists.
    // Use the system aliases in both states, without resolving user symlinks.
    private static let aliases = ["/tmp", "/var"].filter {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)) == "private" + $0
    }

    private static func directory(_ url: URL) -> URL {
        var path = url.standardizedFileURL.path
        if aliases.contains(where: { path == "/private" + $0 || path.hasPrefix("/private" + $0 + "/") }) {
            path.removeFirst("/private".count)
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    // A pre-upgrade scope can mix both spellings when only some roots existed.
    // Select a single populated scope. Never pool projections across scopes.
    func cacheDirectory(in root: URL) -> URL {
        let variants = [codex, claudeProjects, orca].reduce([String]()) { prior, url in
            let path = url.path
            let names = Self.aliases.contains { path == $0 || path.hasPrefix($0 + "/") }
                ? [path, "/private" + path] : [path]
            return prior.isEmpty ? names : prior.flatMap { prefix in names.map { prefix + "\0" + $0 } }
        }
        let options = variants.map { root.appendingPathComponent(opaque($0), isDirectory: true) }
        if options.count > 1 {
            for directory in options {
                let fm = FileManager.default
                guard let attrs = try? fm.attributesOfItem(atPath: directory.path),
                      attrs[.type] as? FileAttributeType == .typeDirectory,
                      (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                      let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
                      let names = try? fm.contentsOfDirectory(atPath: directory.path) else { continue }
                if names.contains(where: { $0.hasSuffix(".projection") }) { return directory }
            }
        }
        return options[0]
    }

    public static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        func directory(_ key: String, _ fallback: String) -> URL {
            guard let path = environment[key], path.hasPrefix("/") else {
                return home.appendingPathComponent(fallback)
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let support = home.appendingPathComponent("Library/Application Support")
        return .init(codex: directory("CODEX_HOME", ".codex"),
                     claudeProjects: directory("CLAUDE_CONFIG_DIR", ".claude").appendingPathComponent("projects"),
                     orca: support.appendingPathComponent("orca"),
                     cache: support.appendingPathComponent("TokenMeow/Usage-v1"))
    }
}

// Hash identifiers before they enter a durable projection. Domain separation avoids collisions
// between provider IDs of different kinds. Do not use a provider-supplied string as a file name.
func opaque(_ raw: String) -> String {
    Data(SHA256.hash(data: Data(raw.utf8))).base64EncodedString()
        .replacingOccurrences(of: "/", with: "_")
}

func identifier(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw.utf8.count <= 512 else { return nil }
    return opaque(raw)
}

// Display strings are the only free-form input allowed to leave the projector.
// Keep ordinary Unicode bot names and model version suffixes, but reject content
// markers, paths and common credential formats even inside a plausible label.
private let sensitiveLabel = try! NSRegularExpression(pattern: #"""
(?ix)
  (?:^|[^a-z0-9])(?:sk-(?:ant-|proj-)?|gh[pousr]_|github_pat_|glpat-|xox[baprs]-|AIza|AKIA|ASIA)[A-Za-z0-9_.-]{10,}
  |eyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\.
  |(?:api[-_ ]?key|password|access[-_ ]?token|authorization|bearer|secret|private[-_ ]?key)[\s:=_-]+.{4,}
  |(?:^|\s)(?:system|assistant|user|prompt|content|instructions?|message|用户|正文|提示词|系统)[：:]
  |(?:^|[^\p{L}\d])[a-f0-9]{32,}(?:$|[^\p{L}\d])
  |[A-Za-z0-9_]{48,}
  |(?:https?://|/Users/|/private/|/home/|~/|-----BEGIN|[^\s]+@[^\s]+\.)
"""#)

func displayName(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw.utf8.count <= 192, raw.count <= 64,
          !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          raw.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil,
          raw.rangeOfCharacter(from: CharacterSet(charactersIn: "{}<>\\。！？")) == nil,
          raw.split(whereSeparator: \.isWhitespace).count <= 8,
          sensitiveLabel.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) == nil else { return nil }
    return raw
}

func modelName(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw.utf8.count <= 128, !raw.hasPrefix("/"), !raw.contains(".."),
          raw.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
              (97...122).contains($0) || "._-:".utf8.contains($0) }) else { return nil }
    guard sensitiveLabel.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) == nil else { return nil }
    return raw
}
