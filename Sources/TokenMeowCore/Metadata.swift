import CUsage
import Foundation

/// Reads only projections from a single consistent snapshot of each database.
/// Active databases always use SQLite's normal WAL-aware transaction.
private final class Reader {
    enum Failure: Error { case unavailable }
    private let db: OpaquePointer
    private let snapshot: (URL, Stamp)?

    private static func absent(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == -1 && errno == ENOENT
    }

    private func verifySnapshot() throws {
        guard let (file, before) = snapshot else { return }
        var st = stat()
        guard lstat(file.path, &st) == 0, Stamp(st) == before,
              Self.absent(file.path + "-wal"), Self.absent(file.path + "-shm"),
              Self.absent(file.path + "-journal") else { throw Failure.unavailable }
    }

    init(_ url: URL, report: inout Coverage) throws {
        var handle: OpaquePointer?
        // macOS can present a system alias for a temporary directory. Resolve only
        // its parent so SQLite still refuses a symlink in place of the database.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { throw Failure.unavailable }
        defer { free(parent) }
        let file = URL(fileURLWithPath: String(cString: parent)).appendingPathComponent(url.lastPathComponent)
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.unavailable }
        var st = stat()
        var versions = [UInt8](repeating: 0, count: 2)
        let headerReadable = fstat(fd, &st) == 0 && st.st_mode & S_IFMT == S_IFREG &&
            pread(fd, &versions, 2, 18) == 2
        close(fd)
        guard headerReadable else { throw Failure.unavailable }
        var options = "?mode=ro"
        if versions == [2, 2], Self.absent(file.path + "-wal") || Self.absent(file.path + "-shm") {
            // Never ignore a surviving WAL. A bare main file can provide provisional
            // evidence, but cannot prove that an outstanding journal wasn't lost.
            report.note(.unverifiedSnapshot)
            snapshot = (file, Stamp(st))
            options += "&immutable=1"
        } else {
            snapshot = nil
        }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file.absoluteString + options, &handle, flags, nil) == SQLITE_OK,
              let connection = handle else {
            sqlite3_close(handle)
            throw Failure.unavailable
        }
        db = connection
        sqlite3_busy_timeout(db, 150)
        guard sqlite3_db_readonly(db, "main") == 1,
              sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; BEGIN", nil, nil, nil) == SQLITE_OK
        else { throw Failure.unavailable }
        if snapshot != nil {
            guard try rows("PRAGMA quick_check(1)") == [["ok"]] else { throw Failure.unavailable }
        }
    }

    deinit { sqlite3_close(db) }

    func rows(_ sql: String) throws -> [[String?]] {
        try verifySnapshot()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Failure.unavailable }
        defer { sqlite3_finalize(statement) }
        var output = [[String?]]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE:
                try verifySnapshot()
                return output
            case SQLITE_ROW:
                output.append((0..<sqlite3_column_count(statement)).map { index in
                    sqlite3_column_text(statement, index).map { String(cString: $0) }
                })
            default: throw Failure.unavailable
            }
        }
    }
}

func normalizedLog(_ url: URL) -> String {
    let base = url.pathExtension == "zst" ? url.deletingPathExtension() : url
    return opaque(base.standardizedFileURL.path)
}

struct ThreadIndex {
    struct TurnRange: Equatable {
        let start: Int
        let end: Int?

        func matches(_ sample: Sample, base: Int) -> Bool {
            let (first, badStart) = sample.turn.ordinal.addingReportingOverflow(base)
            let (position, badPosition) = sample.ordinal.addingReportingOverflow(base)
            return !badStart && !badPosition && first == start && position >= start &&
                (end.map { position < $0 } ?? true)
        }
    }

    var byPath: [String: String] = [:]
    var turns: [String: [String: TurnRange]] = [:]
    private var turnOwners: [String: Set<String>] = [:]
    private var disputedTurns: Set<String> = []
    private var suffixes: [String: String] = [:]
    var parents: [String: String] = [:]
    var disputedParents: Set<String> = []
    var forks: [String: String] = [:]
    var standalone: Set<String> = []
    var reviews: Set<String> = []

    init(_ root: URL, report: inout Coverage) {
        do {
            let state = try Reader(root.appendingPathComponent("state_5.sqlite"), report: &report)
            let columns = Set(try state.rows("PRAGMA table_info(threads)").compactMap { $0[1] })
            let explicit = columns.contains("source") ? "source IN ('cli','exec')" : "0"
            let parent = columns.contains("parent_thread_id") ? "parent_thread_id" : "NULL"
            let fork = columns.contains("forked_from_id") ? "forked_from_id" : "NULL"
            let review = columns.contains("thread_source") ? "thread_source='guardian_review'" : "0"
            for r in try state.rows("SELECT id,rollout_path,\(explicit),\(parent),\(review),\(fork) FROM threads") {
                guard let id = identifier(r[0]), let path = r[1] else { continue }
                let file = URL(fileURLWithPath: path, relativeTo: root)
                let key = normalizedLog(file)
                byPath[key] = id
                let log = file.pathExtension == "zst" ? file.deletingPathExtension() : file
                let name = log.deletingPathExtension().lastPathComponent
                let tail = String(name.suffix(36))
                if let raw = r[0], name.dropLast(36).contains(raw), UUID(uuidString: tail) != nil {
                    suffixes[key] = identifier(tail)
                }
                if r[2] == "1" { standalone.insert(id) }
                if r[4] == "1" { reviews.insert(id) }
                if let parent = identifier(r[3]) { parents[id] = parent }
                if let fork = identifier(r[5]) { forks[id] = fork }
            }
            for r in try state.rows("SELECT child_thread_id,parent_thread_id FROM thread_spawn_edges") {
                if let child = identifier(r[0]), let parent = identifier(r[1]) {
                    if let old = parents[child], old != parent { disputedParents.insert(child) }
                    else { parents[child] = parent }
                }
            }
        } catch { report.note(.threadIndexUnreadable) }
        do {
            let file = root.appendingPathComponent("thread_history_1.sqlite")
            let history = try Reader(FileManager.default.fileExists(atPath: file.path)
                                     ? file : root.appendingPathComponent("state_5.sqlite"), report: &report)
            let columns = try history.rows("PRAGMA table_info(thread_turns)").compactMap { $0[1] }
            let end = columns.contains("rollout_end_ordinal") ? "rollout_end_ordinal" : "NULL"
            for r in try history.rows("SELECT thread_id,turn_id,rollout_ordinal,\(end) FROM thread_turns") {
                if let id = identifier(r[0]), let turn = identifier(r[1]), let n = r[2].flatMap(Int.init) {
                    let range = TurnRange(start: n, end: r[3].flatMap(Int.init))
                    if let prior = turns[id]?[turn], prior != range { disputedTurns.insert(turn) }
                    turns[id, default: [:]][turn] = range
                    turnOwners[turn, default: []].insert(id)
                }
            }
        } catch { report.note(.turnIndexUnreadable) }
    }

    func uniquelyIndexes(_ turn: String?, in stream: String?) -> Bool {
        guard let turn, let stream else { return false }
        return !disputedTurns.contains(turn) && turnOwners[turn] == [stream]
    }

    // The rollout filename can name both a registration and a distinct physical stream.
    // Never use its suffix as the Orca handle, or accept it without unique turn evidence.
    func stream(for file: Segment, owner: String?, sample: Sample) -> String? {
        guard let owner, byPath[file.pathKey] == owner, file.projection.stream.thread == owner,
              let suffix = suffixes[file.pathKey], suffix != owner, let turn = sample.turn.id,
              turnOwners[turn] == [suffix], let span = turns[suffix]?[turn], span.end != nil,
              span.matches(sample, base: file.projection.stream.ordinalBase ?? 0) else { return owner }
        return suffix
    }
}

private struct Bot: Hashable {
    let id: String
    let name: String?
    let chat: String?
}

private func folder(_ value: String?) -> String? {
    guard let value else { return nil }
    return identifier(value.hasPrefix("folder:") ? String(value.dropFirst(7)) : value)
}

/// Rebuilt from the current read-only snapshots. No names or dispatch records enter the cache.
private struct DispatchIndex {
    private struct Registration: Hashable {
        let sender: Agent.Dispatcher
        let workspace: String?
        let created: TimeInterval?
    }

    // A worker session can be reused. Every dispatch must independently agree.
    private var creators: [String: Set<String?>] = [:]
    private var earliest: [String: TimeInterval] = [:]
    private var registrations: [String: Set<Registration?>] = [:]
    private var chats: [String: Set<String?>] = [:]

    mutating func load(_ db: Reader) throws {
        let columns = try db.rows("PRAGMA table_info(dispatch_contexts)").compactMap { $0[1] }
        let start = columns.contains("dispatched_at") ? "unixepoch(d.dispatched_at)" : "NULL"
        // LEFT JOIN keeps a missing run as negative evidence, even alongside a valid run.
        for row in try db.rows("""
            SELECT d.assignee_orca_session_id, d.creator_orca_session_id,
                   r.coordinator_orca_session_id, \(start)
            FROM dispatch_contexts d LEFT JOIN runs r ON r.id = d.run_id AND d.run_id <> ''
            """) {
            guard let worker = identifier(row[0]) else { continue }
            let creator = identifier(row[1])
            let matches = creator != worker && creator == identifier(row[2])
            creators[worker, default: []].insert(matches ? creator : nil)
            if let timestamp = row[3].flatMap(TimeInterval.init) {
                earliest[worker] = min(earliest[worker] ?? timestamp, timestamp)
            }
        }
    }

    mutating func register(_ row: [String?]) {
        let id = identifier(row[0]), chat = identifier(row[3])
        if let id { chats[id, default: []].insert(chat) }
        guard let chat else { return }
        guard let id, let name = displayName(row[1]) else {
            registrations[chat, default: []].insert(nil)
            return
        }
        let created = row[4].flatMap(Int64.init).map { TimeInterval($0) / 1000 }
        if row[4] != nil && created == nil {
            registrations[chat, default: []].insert(nil)
            return
        }
        let registration = Registration(sender: .init(id: id, name: name), workspace: folder(row[2]), created: created)
        registrations[chat, default: []].insert(registration)
    }

    func dispatcher(for worker: String, at time: Date, submitted: TimeInterval?, workspaces: [String: String],
                    conflicts: Set<String>) -> Agent.Dispatcher? {
        guard let senders = creators[worker], senders.count == 1, let chat = senders.first ?? nil,
              let records = registrations[chat], records.count == 1, let record = records.first ?? nil,
              chats[record.sender.id] == [chat], !conflicts.contains(chat), !conflicts.contains(worker)
        else { return nil }
        // Workspace and timestamps may disprove a link, never establish one. Usage can
        // arrive after completion of the dispatch that submitted the turn.
        guard let current = record.workspace, workspaces[chat] == current else { return nil }
        let firstEvidence = min(time.timeIntervalSince1970, submitted ?? .infinity)
        if let start = earliest[worker], firstEvidence < start { return nil }
        if let created = record.created, created > firstEvidence || floor(created) > (earliest[worker] ?? firstEvidence) {
            return nil
        }
        return record.sender
    }
}

enum WorkerProof: Codable, Equatable {
    case bound(String)
    case conflicting

    static func merge(_ first: Self, _ second: Self) -> Self {
        first == second ? first : .conflicting
    }
}

// A session can be a verified assignee even while one submission is missing.
// Only exact journal entries can create a durable link to an individual turn.
struct WorkerHistory: Equatable {
    var session: WorkerProof?
    var turns: [String: WorkerProof] = [:]

    var isEmpty: Bool { session == nil && turns.isEmpty }

    mutating func merge(_ other: Self) {
        if let proof = other.session {
            session = session.map { WorkerProof.merge($0, proof) } ?? proof
        }
        turns.merge(other.turns, uniquingKeysWith: WorkerProof.merge)
    }
}

struct Ownership {
    private var sessions: [String: Set<String>] = [:]
    private var journal: [String: Set<String>] = [:]
    private var submissions: [String: Set<String>] = [:]
    private var submitted: [String: TimeInterval] = [:]
    private var conflicts: Set<String> = []
    private var workspaces: [String: String] = [:]
    private var bots: [String: Set<Bot>] = [:]
    private var workers: Set<String> = []
    private var dispatches = DispatchIndex()
    private var dispatchKnown = false
    var report = Coverage()

    private mutating func recordWorkspace(_ value: String?, for session: String) {
        guard let key = folder(value) else { return }
        if let existing = workspaces[session], existing != key { conflicts.insert(session) }
        else { workspaces[session] = key }
    }

    init(_ root: URL) {
        let records = root.appendingPathComponent("agent-session-domain.db")
        do {
            let store = try Reader(records, report: &report)
            report.files += 1
            report.availability = .available
            let handles = try store.rows("""
                SELECT r.session_id, json_extract(r.record_json,'$.location.workspaceId'),
                       json_extract(j.value,'$.handle.threadId')
                FROM agent_session_records r LEFT JOIN json_each(r.record_json,'$.providerHandleChain') j ON true
                """)
            for r in handles {
                // A creator need not own a Codex thread. Its location still constrains the label.
                guard let session = identifier(r[0]) else { continue }
                recordWorkspace(r[1], for: session)
                if let thread = identifier(r[2]) { sessions[thread, default: []].insert(session) }
            }
            report.matchedThreads = sessions.count
            for r in try store.rows("SELECT session_id,workspace_id FROM journal_chat_state") {
                if let session = identifier(r[0]) { recordWorkspace(r[1], for: session) }
            }
            let columns = try store.rows("PRAGMA table_info(journal_submission_attempts)").compactMap { $0[1] }
            let timestamp = columns.contains("submitted_at") ? "min(submitted_at)" : "NULL"
            for r in try store.rows("""
                SELECT session_id,codex_thread_id,codex_turn_id,\(timestamp)
                FROM journal_submission_attempts WHERE codex_thread_id IS NOT NULL
                GROUP BY session_id,codex_thread_id,codex_turn_id
                """) {
                guard let session = identifier(r[0]), let thread = identifier(r[1]) else { continue }
                journal[thread, default: []].insert(session)
                if let turn = identifier(r[2]) {
                    submissions[thread + turn, default: []].insert(session)
                    if let ms = r[3].flatMap(Int64.init) { submitted[thread + turn] = TimeInterval(ms) / 1000 }
                }
            }
        } catch {
            if report.files > 0 { report.note(.journalUnconfirmed) }
            else if FileManager.default.fileExists(atPath: records.path) {
                report.availability = .inaccessible
                report.note(.unreadable)
            }
        }

        do {
            let db = try Reader(root.appendingPathComponent("orchestration.db"), report: &report)
            // Dispatch assignees are workers. The creator and acts_for can refer to the caller.
            for r in try db.rows("SELECT DISTINCT assignee_orca_session_id FROM dispatch_contexts") {
                if let id = identifier(r[0]) { workers.insert(id) }
            }
            dispatchKnown = true
            report.files += 1
            // Older databases can establish the worker role without proving the sender.
            try? dispatches.load(db)
        } catch { report.note(.missingDispatch) }

        let profiles = root.appendingPathComponent("profiles")
        let roots = (try? FileManager.default.contentsOfDirectory(at: profiles,
            includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? []
        var registry = false
        for dir in roots where (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false {
            do {
                let db = try Reader(dir.appendingPathComponent("profile-state.db"), report: &report)
                for r in try db.rows("""
                    SELECT json_extract(b.value,'$.id'), json_extract(b.value,'$.name'),
                           json_extract(b.value,'$.folderWorkspaceId'),json_extract(b.value,'$.chatSessionId'),
                           json_extract(b.value,'$.createdAt')
                    FROM profile_state_documents p, json_each(p.payload) b WHERE p.domain='bots'
                    """) {
                    dispatches.register(r)
                    guard let id = identifier(r[0]), let key = folder(r[2]) else { continue }
                    bots[key, default: []].insert(Bot(id: id, name: displayName(r[1]), chat: identifier(r[3])))
                }
                registry = true
                report.files += 1
            } catch { report.note(.missingRegistry) }
        }
        if !registry { report.note(.missingRegistry) }
        if report.availability == .available && !report.issues.isEmpty { report.availability = .partial }
    }

    func isDirect(_ thread: String) -> Bool { sessions[thread]?.count == 1 }

    func confirms(_ thread: String, turn: String?) -> Bool {
        guard let turn, let session = sessions[thread], let proof = submissions[thread + turn] else { return false }
        return proof.count == 1 && session.intersection(proof).count == 1
    }

    private func turnProof(_ key: String, _ session: String) -> WorkerProof {
        .bound(opaque("worker:" + key + session))
    }

    private func sessionProof(_ thread: String, _ session: String) -> WorkerProof {
        .bound(opaque("assignee:" + thread + session))
    }

    func workerHistory(_ thread: String, declared: Bool, turns: Set<String>,
                       previous: WorkerHistory) -> WorkerHistory {
        let handles = sessions[thread] ?? []
        if previous.isEmpty && handles.isDisjoint(with: workers) { return previous }
        let trusted = dispatchKnown && report.issues[.unverifiedSnapshot] == nil
        var result = WorkerHistory(session: previous.session)
        // For legacy projections and shared handles, an exact saved turn can
        // independently prove the pair. No submission is inferred in reverse.
        if trusted, previous.session == nil, !previous.turns.isEmpty {
            for session in handles where previous.turns.contains(where: { $0.value == turnProof($0.key, session) }) {
                let current = sessionProof(thread, session)
                result.session = result.session.map { WorkerProof.merge($0, current) } ?? current
            }
        }
        if trusted, handles.count == 1, let session = handles.first {
            let current = sessionProof(thread, session)
            let dispatched = workers.contains(session) && declared && journal[thread]?.contains(session) != false
            if let prior = result.session, prior != current {
                // Never replace historical evidence on a handle change alone.
                if journal[thread] == [session], !turns.isEmpty,
                   turns.allSatisfy({ submissions[thread + $0] == [session] }),
                   previous.turns.keys.allSatisfy({ submissions[$0] == [session] }) {
                    result.session = dispatched ? current : nil
                }
            } else if dispatched {
                result.session = current
            }
        }
        for turn in turns {
            let key = thread + turn
            let prior = previous.turns[key]
            guard trusted, let ids = submissions[key], ids.count == 1,
                  let session = ids.first, handles.contains(session) else {
                result.turns[key] = prior
                continue
            }
            guard prior != nil || result.session != nil || workers.contains(session) else { continue }
            let evidence = turnProof(key, session)
            let sameRecipient = result.session == sessionProof(thread, session)
            if workers.contains(session) || sameRecipient {
                result.turns[key] = evidence
            } else if prior == evidence || prior == .conflicting {
                result.turns[key] = prior
            }
        }
        return result
    }

    func direct(_ thread: String, turn: String?, at time: Date, history: WorkerHistory,
                indexedTurn: @autoclosure () -> Bool, issues: inout Set<Issue>) -> Agent? {
        guard let candidates = sessions[thread] else {
            guard !history.isEmpty else { return nil }
            issues.insert(.inconsistentAttribution)
            return Agent(.orcaUnassigned, thread)
        }
        let proof = turn.flatMap { submissions[thread + $0] }
        let ids = proof.map { candidates.intersection($0) } ?? candidates
        guard ids.count == 1, let session = ids.first, journal[thread]?.contains(session) != false else {
            issues.insert(.inconsistentAttribution)
            return Agent(.orcaUnassigned, thread)
        }
        if proof == nil { issues.insert(.journalUnconfirmed) }
        guard dispatchKnown else {
            issues.insert(.missingDispatch)
            return Agent(.orcaUnassigned, session)
        }
        let live = workers.contains(session)
        if live, let turn, proof == [session], report.availability == .available,
           !issues.contains(.inconsistentAttribution) {
            let sender = dispatches.dispatcher(for: session, at: time, submitted: submitted[thread + turn],
                                               workspaces: workspaces, conflicts: conflicts)
            return Agent(.worker, session, dispatcher: sender)
        }
        if live || !history.isEmpty {
            let exact = turn.flatMap { history.turns[thread + $0] }
            let sameSession = history.session == sessionProof(thread, session)
            // A different owner needs its own exact submission before the workspace
            // fallback is safe. An ambiguous or incomplete snapshot cannot transfer it.
            let replaced = !live && proof == [session] && exact == nil && !sameSession &&
                history.session != .conflicting && report.issues[.unverifiedSnapshot] == nil &&
                !issues.contains(.inconsistentAttribution)
            if !replaced {
                if !live { issues.insert(.missingDispatch) }
                let linked: Bool
                if let exact, let turn {
                    linked = exact == turnProof(thread + turn, session) &&
                        (live || proof == nil || proof == [session])
                } else if let proof {
                    linked = live || (sameSession && proof == [session])
                } else {
                    // An indexed turn is a provisional link only. It cannot create
                    // a durable binding or authorize a sender label.
                    linked = sameSession && indexedTurn() && (journal[thread] == nil || journal[thread] == [session])
                }
                guard linked, !issues.contains(.inconsistentAttribution) else {
                    issues.insert(.inconsistentAttribution)
                    return Agent(.orcaUnassigned, session)
                }
                return Agent(.worker, session)
            }
        }
        guard !conflicts.contains(session), let key = workspaces[session],
              let registry = bots[key], registry.count == 1, let bot = registry.first else {
            issues.insert(conflicts.contains(session) ? .inconsistentAttribution : .identityUnknown)
            return Agent(.orcaUnassigned, session)
        }
        return Agent(.bot, bot.id, name: bot.name, current: bot.chat == session)
    }
}
