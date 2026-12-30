import Foundation

struct Counts: Codable, Hashable {
    let input_tokens: Int64
    let cached_input_tokens: Int64
    let cache_write_input_tokens: Int64
    let output_tokens: Int64
    let reasoning_output_tokens: Int64
    let total_tokens: Int64

    var valid: Bool {
        input_tokens >= 0 && cached_input_tokens >= 0 && cached_input_tokens <= input_tokens &&
        cache_write_input_tokens == 0 && output_tokens >= 0 && reasoning_output_tokens >= 0 &&
        reasoning_output_tokens <= output_tokens && total_tokens >= input_tokens &&
        total_tokens - input_tokens == output_tokens
    }

    func subtract(_ other: Counts) -> Counts {
        Counts(input_tokens: input_tokens - other.input_tokens,
               cached_input_tokens: cached_input_tokens - other.cached_input_tokens,
               cache_write_input_tokens: cache_write_input_tokens - other.cache_write_input_tokens,
               output_tokens: output_tokens - other.output_tokens,
               reasoning_output_tokens: reasoning_output_tokens - other.reasoning_output_tokens,
               total_tokens: total_tokens - other.total_tokens)
    }
}

struct Turn: Codable, Equatable {
    var id: String?
    var ordinal: Int
    var model: String?
}

struct Sample: Codable, Equatable {
    let time: Date
    let ordinal: Int
    var turn: Turn
    let total: Counts
    let last: Counts?
}

struct StreamInfo: Codable {
    var thread: String?
    var parent: String?
    var fork: String?
    var ordinalBase: Int?
    var historyStart: Int?
    var parentHeader: Int?
    var independent = false
    var turn = Turn(ordinal: -1)
}

struct ClaudeSample: Codable, Equatable {
    let time: Date
    let message: String?
    let request: String?
    let agent: String?
    let child: Bool
    var model: String?
    let components: [Int64]
    let final: Bool

    var usable: Bool {
        components.count == 4 && components.allSatisfy { $0 >= 0 && $0 <= Int64.max / 4 } &&
            components.contains { $0 > 0 }
    }

    var canReplaceHistory: Bool { final && usable }
}

struct Projection: Codable {
    var lines = 0
    var stream = StreamInfo()
    var codex: [Sample] = []
    var claude: [ClaudeSample] = []
    var issues: [Issue: Int] = [:]

    // Superseded samples remain usable as the previous counter of a historical
    // delta, but cannot produce events or prove another stream's baseline.
    var superseded: Set<Int>?

    // Also sanitize older projections written before model filtering was tightened.
    mutating func sanitizeModels() -> Bool {
        var changed = false
        var safe: Set<String> = []
        func rejected(_ label: String?) -> Bool {
            guard let label, !safe.contains(label) else { return false }
            guard modelName(label) != nil else { return true }
            safe.insert(label)
            return false
        }
        if rejected(stream.turn.model) {
            stream.turn.model = nil
            changed = true
        }
        for i in codex.indices where rejected(codex[i].turn.model) {
            codex[i].turn.model = nil
            changed = true
        }
        for i in claude.indices where rejected(claude[i].model) {
            claude[i].model = nil
            changed = true
        }
        return changed
    }

    // A corrected cumulative value is not a second observation at the same
    // physical position. Keep unshadowed rows of an older rotation, including
    // multiple increases at the same timestamp on different lines.
    mutating func retire(against newer: Projection) -> Bool {
        if !claude.isEmpty {
            let replacements = newer.claude.filter(\.canReplaceHistory)
            let messages = Set(replacements.compactMap(\.message))
            let requests = Set(replacements.compactMap(\.request))
            claude.removeAll { row in
                if let message = row.message { return messages.contains(message) }
                return row.request.map(requests.contains) ?? false
            }
            return !claude.isEmpty
        }
        guard !codex.isEmpty else { return false }
        guard stream.thread == newer.stream.thread else { return true }
        var replaced = superseded ?? []
        var next = newer.codex.makeIterator()
        var current = next.next()
        for old in codex {
            while let row = current, row.ordinal < old.ordinal { current = next.next() }
            if let row = current, old.ordinal == row.ordinal, old.time == row.time, old.turn.id == row.turn.id {
                replaced.insert(old.ordinal)
            }
        }
        superseded = replaced
        return replaced.count < codex.count
    }
}

// Decode a closed set of keys. No text, content, command arguments, headers or instructions
// are materialized as Swift fields, even on a relevant line.
private enum Key: String, CodingKey {
    case timestamp, type, payload, info, total_token_usage, last_token_usage
    case turn_id, id, model, parent_thread_id, forked_from_id, subagent_history_start_ordinal, source
    case forked_from_ordinal_exclusive, history_base, thread_id, end_ordinal_exclusive
    case message, requestId, agentId, isSidechain, stop_reason, usage
    case input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens
}

private struct Record: Decodable {
    enum Value {
        case ignored, meta(StreamInfo), start(String?)
        case context(String?, String?), count(Date, Counts, Counts?), assistant(ClaudeSample)
    }
    var value = Value.ignored

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: Key.self)
        func time() throws -> Date {
            let iso = try root.decode(String.self, forKey: .timestamp)
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: iso.contains("."))
            return try style.parse(iso)
        }
        switch try root.decodeIfPresent(String.self, forKey: .type) {
        case "session_meta":
            let p = try root.nestedContainer(keyedBy: Key.self, forKey: .payload)
            let source = try? p.decode(String.self, forKey: .source)
            let history = try? p.nestedContainer(keyedBy: Key.self, forKey: .history_base)
            let base = try history?.decodeIfPresent(Int.self, forKey: .end_ordinal_exclusive)
            let ancestor = identifier(try history?.decodeIfPresent(String.self, forKey: .thread_id))
            let fork = identifier(try p.decodeIfPresent(String.self, forKey: .forked_from_id))
            let offset = try p.decodeIfPresent(Int.self, forKey: .forked_from_ordinal_exclusive)
            value = .meta(StreamInfo(
                thread: identifier(try p.decodeIfPresent(String.self, forKey: .id)),
                parent: identifier(try p.decodeIfPresent(String.self, forKey: .parent_thread_id)),
                fork: fork ?? ancestor, ordinalBase: offset ?? base,
                historyStart: try p.decodeIfPresent(Int.self, forKey: .subagent_history_start_ordinal),
                independent: source == "cli" || source == "exec"))
        case "turn_context":
            let p = try root.nestedContainer(keyedBy: Key.self, forKey: .payload)
            value = .context(identifier(try p.decodeIfPresent(String.self, forKey: .turn_id)),
                             modelName(try p.decodeIfPresent(String.self, forKey: .model)))
        case "event_msg":
            let p = try root.nestedContainer(keyedBy: Key.self, forKey: .payload)
            switch try p.decodeIfPresent(String.self, forKey: .type) {
            case "task_started":
                value = .start(identifier(try p.decodeIfPresent(String.self, forKey: .turn_id)))
            case "token_count":
                let info = try p.nestedContainer(keyedBy: Key.self, forKey: .info)
                value = .count(try time(), try info.decode(Counts.self, forKey: .total_token_usage),
                               try info.decodeIfPresent(Counts.self, forKey: .last_token_usage))
            default: break
            }
        case "assistant":
            let m = try root.nestedContainer(keyedBy: Key.self, forKey: .message)
            guard m.contains(.usage) else { return }
            let usage = try m.nestedContainer(keyedBy: Key.self, forKey: .usage)
            let components = try [Key.input_tokens, .cache_creation_input_tokens,
                                  .cache_read_input_tokens, .output_tokens].map { try usage.decode(Int64.self, forKey: $0) }
            let reason = try m.decodeIfPresent(String.self, forKey: .stop_reason)
            value = .assistant(ClaudeSample(
                time: try time(), message: identifier(try m.decodeIfPresent(String.self, forKey: .id)),
                request: identifier(try root.decodeIfPresent(String.self, forKey: .requestId)),
                agent: identifier(try root.decodeIfPresent(String.self, forKey: .agentId)),
                child: try root.decodeIfPresent(Bool.self, forKey: .isSidechain) ?? false,
                model: modelName(try m.decodeIfPresent(String.self, forKey: .model)),
                components: components, final: !(reason ?? "").isEmpty))
        default: break
        }
    }
}

final class Projector {
    private let decoder = JSONDecoder()
    private let source: Source
    private let subagent: Bool
    var projection: Projection

    init(_ source: Source, previous: Projection, subagent: Bool) {
        self.source = source
        self.subagent = subagent
        projection = previous
    }

    func line(_ bytes: UnsafePointer<UInt8>, size: Int, oversized: Bool) {
        let n = projection.lines
        projection.lines += 1
        guard size > 0 else { return }
        if oversized {
            projection.issues[.oversizedLine, default: 0] += 1
            return
        }
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: size, deallocator: .none)
        do {
            switch try decoder.decode(Record.self, from: data).value {
            case let .meta(metadata) where source == .codex:
                if projection.stream.thread == nil {
                    projection.stream = metadata
                } else if let id = metadata.thread, id != projection.stream.thread,
                          id == projection.stream.parent || id == projection.stream.fork {
                    // Only a declared ancestor may introduce an inherited prefix.
                    // Repeated local headers must not affect earlier samples or reset the turn.
                    if projection.stream.parentHeader == nil { projection.stream.parentHeader = n }
                }
            case let .start(id) where source == .codex:
                projection.stream.turn = Turn(id: id, ordinal: n)
            case let .context(id, model) where source == .codex:
                if let id, projection.stream.turn.id != id { projection.stream.turn = Turn(id: id, ordinal: n) }
                projection.stream.turn.model = model
            case let .count(time, total, last) where source == .codex:
                projection.codex.append(Sample(time: time, ordinal: n, turn: projection.stream.turn,
                                               total: total, last: last))
            case let .assistant(sample) where source == .claudeCode:
                projection.claude.append(ClaudeSample(time: sample.time, message: sample.message,
                    request: sample.request, agent: sample.agent, child: sample.child || subagent || sample.agent != nil,
                    model: sample.model, components: sample.components, final: sample.final))
            default: break
            }
        } catch {
            projection.issues[.malformedRecord, default: 0] += 1
        }
    }
}
