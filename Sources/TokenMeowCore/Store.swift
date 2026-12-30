import Foundation
import CryptoKit
import CUsage
import Darwin

struct Stamp: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanos: Int
    let changed: Int
    let changeNanos: Int

    init(_ value: stat) {
        device = value.st_dev
        inode = value.st_ino
        size = value.st_size
        seconds = value.st_mtimespec.tv_sec
        nanos = value.st_mtimespec.tv_nsec
        changed = value.st_ctimespec.tv_sec
        changeNanos = value.st_ctimespec.tv_nsec
    }
}

struct Segment: Codable {
    let key: String
    let source: Source
    let pathKey: String
    let compressed: Bool
    let stamp: Stamp
    let anchor: Data
    let offset: Int64
    let partial: Bool
    var projection: Projection
    // Origin at capture time. A reused path must not relabel a previous generation.
    var registered: String?
    // Optional for older projections. Keys are the existing thread and turn digests.
    var workerTurns: [String: WorkerProof]?
    var workerSession: WorkerProof?

    var workerHistory: WorkerHistory {
        get { WorkerHistory(session: workerSession, turns: workerTurns ?? [:]) }
        set {
            workerSession = newValue.session
            workerTurns = newValue.turns.isEmpty ? nil : newValue.turns
        }
    }
}

struct Input {
    let url: URL
    let key: String
    let pathKey: String
    let source: Source
    let compressed: Bool

    init(_ url: URL, source: Source) {
        self.url = url
        self.source = source
        key = opaque(source.rawValue + ":" + url.path)
        pathKey = normalizedLog(url)
        compressed = url.pathExtension == "zst"
    }
}

private enum ReadError: Error { case inaccessible, corrupt, changed }

// Validate head and boundary even if a copy-truncate has already grown past the cursor.
private func anchor(_ fd: Int32, _ size: Int64) throws -> Data {
    var buffer = [UInt8](repeating: 0, count: 4096)
    var hash = SHA256()
    for position in [0, max(0, size - 4096)] {
        let count = Int(min(4096, size - position))
        guard pread(fd, &buffer, count, position) == count else { throw ReadError.changed }
        hash.update(data: buffer.prefix(count))
    }
    return Data(hash.finalize())
}

private func scan(_ file: Input, old: Segment?, report: inout Coverage) throws -> (Segment, Bool) {
    let fd = open(file.url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw ReadError.inaccessible }
    defer { close(fd) }
    var attrs = stat()
    guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG else { throw ReadError.inaccessible }
    let stamp = Stamp(attrs)
    if let old, stamp == old.stamp {
        report.filesReused += 1
        return (old, true)
    }

    var previous = Projection()
    var start: Int64 = 0
    var continued = false
    if let old, !file.compressed, stamp.device == old.stamp.device, stamp.inode == old.stamp.inode,
       stamp.size > old.stamp.size, try anchor(fd, old.stamp.size) == old.anchor {
        start = old.offset
        previous = old.projection
        continued = true
    }
    guard lseek(fd, start, SEEK_SET) == start else { throw ReadError.inaccessible }
    let parser = Projector(file.source, previous: previous, subagent: file.url.pathComponents.contains("subagents"))
    var complete: Int64 = 0
    var decoded: UInt64 = 0
    let result = tm_scan(fd, file.compressed, stamp.size - start, { ptr, bytes, count, oversized in
        guard let ptr, let bytes else { return }
        Unmanaged<Projector>.fromOpaque(ptr).takeUnretainedValue().line(bytes, size: count, oversized: oversized)
    }, Unmanaged.passUnretained(parser).toOpaque(), &complete, &decoded)
    report.bytesRead += stamp.size - start
    report.decodedBytes += decoded
    if result == 2 { throw ReadError.corrupt }
    if result != 0 { throw ReadError.inaccessible }
    let digest = try anchor(fd, stamp.size)
    guard fstat(fd, &attrs) == 0, (Stamp(attrs) == stamp || (!file.compressed && attrs.st_size > stamp.size))
    else { throw ReadError.changed }
    let segment = Segment(key: file.key, source: file.source, pathKey: file.pathKey,
                          compressed: file.compressed, stamp: stamp, anchor: digest,
                          offset: start + complete, partial: UInt64(complete) < decoded,
                          projection: parser.projection)
    return (segment, continued)
}

struct FileSet {
    var live: [Segment] = []
    var stale: [Segment] = []
}

// A disposable directory per configuration, with atomic, owner-only records per input.
// Cache failure is reported separately; it must never prevent a live read.
private final class Disk {
    let url: URL
    let fd: Int32
    init(_ url: URL) throws {
        self.url = url
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let file = open(url.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY)
        var attrs = stat()
        guard file >= 0, fstat(file, &attrs) == 0, attrs.st_uid == geteuid(), attrs.st_mode & 0o077 == 0,
              flock(file, LOCK_EX | LOCK_NB) == 0 else {
            if file >= 0 { close(file) }
            throw ReadError.inaccessible
        }
        fd = file
    }

    deinit { close(fd) }

    func load(damaged: inout Bool) throws -> [String: Segment] {
        let decoder = JSONDecoder()
        var result: [String: Segment] = [:]
        for path in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            where path.pathExtension == "projection" {
            let key = path.deletingPathExtension().lastPathComponent
            var attrs = stat()
            guard lstat(path.path, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG,
                  attrs.st_uid == geteuid(), attrs.st_mode & 0o077 == 0,
                  let data = try? Data(contentsOf: path),
                  var record = try? decoder.decode(Segment.self, from: data),
                  record.offset >= 0, record.compressed || record.offset <= record.stamp.size,
                  record.key == key || key.hasPrefix(record.key + "-") else {
                damaged = true
                continue
            }
            if record.projection.sanitizeModels() { try save(record, as: key) }
            result[key] = record
        }
        return result
    }

    func save(_ segment: Segment, as key: String) throws {
        let data = try JSONEncoder().encode(segment)
        let scratch = UUID().uuidString
        let file = openat(fd, scratch, O_WRONLY | O_NOFOLLOW | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw ReadError.inaccessible }
        defer { close(file); unlinkat(fd, scratch, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < data.count {
                let n = write(file, bytes.baseAddress!.advanced(by: offset), data.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ReadError.inaccessible }
                offset += n
            }
        }
        guard renameat(fd, scratch, fd, key + ".projection") == 0 else { throw ReadError.inaccessible }
    }

    func discard(_ key: String) throws {
        guard unlinkat(fd, key + ".projection", 0) == 0 || errno == ENOENT else { throw ReadError.inaccessible }
    }
}

final class Store {
    private var disk: Disk?
    private var entries: [String: Segment] = [:]
    private var cacheFailure: Issue?

    init(locations: Locations) {
        guard let cache = locations.cache else { return }
        do {
            let disk = try Disk(locations.cacheDirectory(in: cache))
            var damaged = false
            entries = try disk.load(damaged: &damaged)
            self.disk = disk
            if damaged { cacheFailure = .cacheDamaged }
            // Upgrade earlier caches and recover an interrupted replacement before
            // any newer rotation can displace the evidence for a correction.
            for key in entries.keys.sorted() {
                if let old = entries[key], old.key != key, let newer = entries[old.key] {
                    reconcile(old, with: newer, as: key)
                }
            }
        } catch { cacheFailure = .cacheUnavailable }
    }

    private func remember(_ segment: Segment, as key: String) {
        entries[key] = segment
        do { try disk?.save(segment, as: key) }
        catch { cacheFailure = .cacheUnavailable }
    }

    private func reconcile(_ old: Segment, with replacement: Segment, as key: String) {
        var retired = old
        if retired.projection.retire(against: replacement.projection) {
            if entries[key] == nil || retired.projection.superseded != old.projection.superseded ||
                retired.projection.claude.count != old.projection.claude.count {
                remember(retired, as: key)
            }
        } else if entries.removeValue(forKey: key) != nil {
            do { try disk?.discard(key) } catch { cacheFailure = .cacheUnavailable }
        }
    }

    func read(_ roots: [URL], source: Source, report: inout Coverage,
              registrations: [String: String] = [:],
              ownership: Ownership? = nil) -> FileSet {
        let fm = FileManager.default
        var files: [Input] = []
        var denied = false
        for root in roots {
            var st = stat()
            guard lstat(root.path, &st) == 0 else {
                if errno != ENOENT { denied = true }
                continue
            }
            guard st.st_mode & S_IFMT == S_IFDIR,
                  let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: .skipsHiddenFiles, errorHandler: { _, _ in denied = true; return true }) else {
                denied = true
                continue
            }
            report.availability = .available
            for case let url as URL in walk {
                guard url.pathExtension == "jsonl" || url.lastPathComponent.hasSuffix(".jsonl.zst") else { continue }
                guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      info.isSymbolicLink != true, info.isRegularFile == true else { denied = true; continue }
                files.append(Input(url, source: source))
            }
        }
        var result = FileSet()
        var current: Set<String> = []
        var generations: [String: [String]] = [:]
        var previous: [String: WorkerHistory] = [:]
        for (key, entry) in entries where entry.source == source {
            if key != entry.key { generations[entry.key, default: []].append(key) }
            // All files of one thread see the same prior evidence regardless of scan order.
            if entry.workerTurns != nil || entry.workerSession != nil,
               let thread = entry.projection.stream.thread ?? entry.registered {
                previous[thread, default: WorkerHistory()].merge(entry.workerHistory)
            }
        }
        func refreshRoles(_ segment: inout Segment, registered: String?) {
            let declared = segment.projection.stream.thread
            guard let ownership, let thread = registered ?? declared,
                  declared == nil || declared == thread else { return }
            segment.workerHistory = ownership.workerHistory(thread, declared: declared != nil,
                turns: Set(segment.projection.codex.compactMap(\.turn.id)),
                previous: previous[thread] ?? WorkerHistory())
        }
        for file in files.sorted(by: { $0.key < $1.key }) {
            do {
                let old = entries[file.key]
                var (segment, continued) = try scan(file, old: old, report: &report)
                segment.registered = (continued ? old?.registered : nil) ?? registrations[file.pathKey]
                refreshRoles(&segment, registered: registrations[file.pathKey])
                if old?.stamp != segment.stamp || old?.registered != segment.registered ||
                    old?.workerHistory != segment.workerHistory {
                    if let old, !continued {
                        let generation = opaque("\(old.stamp.inode):\(old.stamp.changed):\(old.stamp.changeNanos)")
                        reconcile(old, with: segment, as: old.key + "-" + generation)
                    }
                    remember(segment, as: file.key)
                    for key in generations[file.key] ?? [] {
                        if let earlier = entries[key] { reconcile(earlier, with: segment, as: key) }
                    }
                }
                current.insert(file.key)
                result.live.append(segment)
                report.files += 1
                if file.compressed { report.compressedFiles += 1 }
                if segment.partial { report.note(.incompleteLine) }
                for (issue, count) in segment.projection.issues { report.note(issue, count) }
            } catch ReadError.corrupt { report.note(.corruptArchive) }
            catch ReadError.changed { report.note(.fileChanged) }
            catch { denied = true }
        }
        for key in entries.keys.sorted() where !current.contains(key) {
            guard var old = entries[key], old.source == source else { continue }
            // The journal may be restored while the original log is still offline.
            // A later occupant of this path cannot supply the retired thread ID.
            refreshRoles(&old, registered: old.registered)
            if old.workerHistory != entries[key]?.workerHistory { remember(old, as: key) }
            result.stale.append(old)
        }
        if denied {
            if result.live.isEmpty { report.availability = .inaccessible }
            report.note(.unreadable)
        }
        if let cacheFailure { report.note(cacheFailure) }
        return result
    }
}
