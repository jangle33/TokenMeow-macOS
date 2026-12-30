import Foundation
import Testing
import CUsage
@testable import TokenMeowCore

final class Sandbox {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    var locations: Locations {
        Locations(codex: base.appendingPathComponent("codex"),
                  claudeProjects: base.appendingPathComponent("claude/projects"),
                  orca: base.appendingPathComponent("orca"),
                  cache: base.appendingPathComponent("private"))
    }
    var databases = [OpaquePointer]()
    init() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    deinit {
        for db in databases { sqlite3_close(db) }
        try? FileManager.default.removeItem(at: base)
    }

    func write(_ path: String, _ text: String, append: Bool = false) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data(text.utf8)
        if append {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: bytes)
        } else { try bytes.write(to: url, options: .atomic) }
    }

    // Concatenated valid raw zstd frames. No zstd CLI or external fixture is required.
    func archive(_ path: String, _ text: String) throws {
        try write(path, "")
        let bytes = Array(text.utf8)
        var frames = Data()
        for i in stride(from: 0, to: bytes.count, by: 200) {
            let n = min(200, bytes.count - i)
            let header = n << 3 | 1
            frames.append(contentsOf: [0x28, 0xb5, 0x2f, 0xfd, 0x20, UInt8(n), UInt8(header & 255), UInt8(header >> 8), 0])
            frames.append(contentsOf: bytes[i..<(i+n)])
        }
        try frames.write(to: base.appendingPathComponent(path))
    }

    func sql(_ path: String, _ schema: String) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw CocoaError(.fileWriteUnknown) }
        databases.append(db)
        let statement = "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;" + schema
        guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
}

func meta(_ id: String, _ extra: String = "") -> String {
    "{\"type\":\"session_meta\",\"payload\":{\"id\":\"\(id)\"\(extra)}}\n"
}

func task(_ id: String, _ model: String = "test-model") -> String {
    """
    {"type":"event_msg","payload":{"type":"task_started","turn_id":"\(id)"}}
    {"type":"turn_context","payload":{"turn_id":"\(id)","model":"\(model)"}}

    """
}

func counts(_ n: Int, _ write: Int = 0) -> String {
    """
    {"input_tokens":\(n*3),"cached_input_tokens":\(n),"cache_write_input_tokens":\(write),"output_tokens":\(n*2),"reasoning_output_tokens":\(n),"total_tokens":\(n*5)}
    """
}

func token(_ step: Int, _ total: Int, _ last: Int, write: Int = 0) -> String {
    let stamp = String(format: "2025-01-01T00:00:%02d.123Z", step)
    return """
    {"timestamp":"\(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\(counts(total,write)),"last_token_usage":\(counts(last,write))}}}

    """
}

func assistant(_ id: String?, _ request: String?, _ values: [Int], _ second: Int = 1,
               final: Bool = true, extra: String = "", model: String = "test",
               session: String = "session") -> String {
    let stamp = String(format: "2025-01-02T00:00:%02dZ", second)
    let message = id.map { "\"id\":\"\($0)\"," } ?? ""
    let req = request.map { "\"requestId\":\"\($0)\"," } ?? ""
    return """
    {"type":"assistant","timestamp":"\(stamp)","sessionId":"\(session)",\(req)"message":{\(message)"model":"\(model)","stop_reason":\(final ? "\"end_turn\"" : "null"),"usage":{"input_tokens":\(values[0]),"cache_creation_input_tokens":\(values[1]),"cache_read_input_tokens":\(values[2]),"output_tokens":\(values[3])\(extra)}}}

    """
}
