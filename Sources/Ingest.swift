// Ingest: copy a camera card into a project's Media folder, verified, never moving or deleting anything on the card.
// SAFETY: nothing is ever overwritten. A same-named different file goes to Media/<x>/_conflicts/.
// The only file this ever removes is its own half-written ".slate-part" temp copy.
import Foundation
import CryptoKit

enum FileKind { case still, video }

struct CardFile: Hashable {
    var path: String
    var size: Int64
    var kind: FileKind
    var created: Date
    var modified: Date
    var url: URL { URL(fileURLWithPath: path) }
}

struct Card: Identifiable, Hashable {
    var name: String
    var path: String
    var id: String { path }
}

struct IngestOptions {
    var photoDest: URL?     // Media/ARW etc. nil = don't copy stills
    var videoDest: URL?
    var verify: Bool        // SHA-256 the copy against what was read from the card
}

struct IngestProgress {
    var filesDone = 0, filesTotal = 0
    var bytesDone: Int64 = 0, bytesTotal: Int64 = 0
    var current = ""
}

struct IngestResult {
    var copied = 0, skipped = 0, conflicts = 0, unrouted = 0
    var failed: [String] = []
    var bytes: Int64 = 0
    var cancelled = false
    var destinations: [URL] = []
}

enum Ingest {
    static let stillExt: Set<String> = ["arw", "jpg", "jpeg", "hif", "heic", "dng", "raf", "cr2", "cr3", "nef", "orf", "rw2"]
    static let videoExt: Set<String> = ["mp4", "mov", "mts", "m2ts", "mxf", "avi", "srt"]
    static let skipDirs: Set<String> = ["SUB", "THMBNL", "GENERAL"]   // Sony proxies and thumbnails

    static func detectCards() -> [Card] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.volumeIsRootFileSystemKey, .volumeIsInternalKey]
        guard let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else { return [] }
        return vols.compactMap { u in
            let rv = try? u.resourceValues(forKeys: Set(keys))
            if rv?.volumeIsRootFileSystem == true || rv?.volumeIsInternal == true { return nil }
            let isCard = fm.fileExists(atPath: u.appendingPathComponent("DCIM").path)
                || fm.fileExists(atPath: u.appendingPathComponent("PRIVATE/M4ROOT").path)
            return isCard ? Card(name: u.lastPathComponent, path: u.path) : nil
        }
    }

    static func scan(cardPath: String) -> [CardFile] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: cardPath)
        var out: [CardFile] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        for sub in ["DCIM", "PRIVATE/M4ROOT"] {
            let dir = root.appendingPathComponent(sub)
            guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in en {
                if skipDirs.contains(u.lastPathComponent) { en.skipDescendants(); continue }
                guard let rv = try? u.resourceValues(forKeys: Set(keys)), rv.isRegularFile == true else { continue }
                let ext = u.pathExtension.lowercased()
                let kind: FileKind
                if stillExt.contains(ext) { kind = .still } else if videoExt.contains(ext) { kind = .video } else { continue }
                out.append(CardFile(path: u.path, size: Int64(rv.fileSize ?? 0), kind: kind,
                                    created: rv.creationDate ?? Date(), modified: rv.contentModificationDate ?? Date()))
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    // MARK: copy engine

    struct Cancelled: Error {}
    struct Mismatch: Error {}

    static func sha256(of url: URL) throws -> [UInt8] {
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var hasher = SHA256()
        while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { hasher.update(data: d) }
        return Array(hasher.finalize())
    }

    private static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// Copies one file to `dst` via a temp name, verifying if asked. Dates are carried over from the card.
    private static func copyOne(_ f: CardFile, to dst: URL, verify: Bool, cancelled: () -> Bool,
                                chunk: (Int64) -> Void) throws {
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).slate-part")
        try? fm.removeItem(at: tmp)   // our own leftover from an earlier interrupted run
        fm.createFile(atPath: tmp.path, contents: nil)
        let inH = try FileHandle(forReadingFrom: f.url)
        let outH = try FileHandle(forWritingTo: tmp)
        var hasher = SHA256()
        func abort() { try? inH.close(); try? outH.close(); try? fm.removeItem(at: tmp) }
        do {
            while let d = try inH.read(upToCount: 4 << 20), !d.isEmpty {
                if cancelled() { throw Cancelled() }
                if verify { hasher.update(data: d) }
                try outH.write(contentsOf: d)
                chunk(Int64(d.count))
            }
            try outH.synchronize()
            try outH.close(); try inH.close()
            if verify, try sha256(of: tmp) != Array(hasher.finalize()) { throw Mismatch() }
            try fm.setAttributes([.creationDate: f.created, .modificationDate: f.modified], ofItemAtPath: tmp.path)
            try fm.moveItem(at: tmp, to: dst)
        } catch {
            abort(); throw error
        }
    }

    static func run(files: [CardFile], options: IngestOptions,
                    progress: (IngestProgress) -> Void, cancelled: () -> Bool) -> IngestResult {
        let fm = FileManager.default
        var res = IngestResult()
        let routed = files.filter { ($0.kind == .still ? options.photoDest : options.videoDest) != nil }
        res.unrouted = files.count - routed.count
        var p = IngestProgress(filesDone: 0, filesTotal: routed.count, bytesDone: 0,
                               bytesTotal: routed.reduce(0) { $0 + $1.size }, current: "")
        var dests = Set<URL>()

        for f in routed {
            if cancelled() { res.cancelled = true; break }
            let destDir = (f.kind == .still ? options.photoDest : options.videoDest)!
            let name = f.url.lastPathComponent
            p.current = name; progress(p)
            do {
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                var target = destDir.appendingPathComponent(name)
                var isConflict = false
                if fm.fileExists(atPath: target.path) {
                    var same = size(of: target) == f.size
                    if same && options.verify { same = (try? sha256(of: target)) == (try? sha256(of: f.url)) }
                    if same { res.skipped += 1; p.filesDone += 1; p.bytesDone += f.size; progress(p); continue }
                    // Different file with the same name: keep both, never overwrite.
                    let cdir = destDir.appendingPathComponent("_conflicts")
                    try fm.createDirectory(at: cdir, withIntermediateDirectories: true)
                    target = cdir.appendingPathComponent(name)
                    isConflict = true
                    if fm.fileExists(atPath: target.path) {
                        if size(of: target) == f.size { res.skipped += 1; p.filesDone += 1; p.bytesDone += f.size; progress(p); continue }
                        res.failed.append("\(name): a different copy is already in _conflicts"); p.filesDone += 1; continue
                    }
                }
                let before = p.bytesDone
                try copyOne(f, to: target, verify: options.verify, cancelled: cancelled) { n in
                    p.bytesDone += n; progress(p)
                }
                p.bytesDone = before + f.size
                res.copied += 1; res.bytes += f.size
                if isConflict { res.conflicts += 1 }
                dests.insert(destDir)
            } catch is Cancelled {
                res.cancelled = true; break
            } catch is Mismatch {
                res.failed.append("\(name): copy did not match the card (not kept)")
            } catch {
                res.failed.append("\(name): \(error.localizedDescription)")
            }
            p.filesDone += 1; progress(p)
        }
        res.destinations = dests.sorted { $0.path < $1.path }
        return res
    }

    /// Append-only note in the project's Saves folder: proof of what came from which card.
    static func appendLog(result: IngestResult, cardName: String, verified: Bool, date: Date = Date()) {
        let fm = FileManager.default
        for dest in result.destinations {
            let base = dest.deletingLastPathComponent().lastPathComponent == "Media"
                ? dest.deletingLastPathComponent().deletingLastPathComponent() : dest
            let saves = base.appendingPathComponent("Saves")
            try? fm.createDirectory(at: saves, withIntermediateDirectories: true)
            let log = saves.appendingPathComponent("Ingest Log.txt")
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
            let line = "\(f.string(from: date))  card \"\(cardName)\" -> \(dest.lastPathComponent)/: " +
                "\(result.copied) copied, \(result.skipped) already there, \(result.conflicts) conflicts, " +
                "\(result.failed.count) failed, \(verified ? "checksum verified" : "size only")\n"
            if let h = try? FileHandle(forWritingTo: log) {
                _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close()
            } else {
                try? line.write(to: log, atomically: true, encoding: .utf8)
            }
        }
    }
}
