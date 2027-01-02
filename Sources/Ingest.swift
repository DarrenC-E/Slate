// Ingest: copy a camera card (or audio recorder) into a project's Media folder, verified, never moving or deleting on the card.
// Everything on the card is kept, metadata included. Only low-res previews and thumbnails are left behind.
// SAFETY: nothing is ever overwritten. A same-named different file goes to <folder>/_conflicts/.
// The only file this ever removes is its own half-written ".slate-part" temp copy.
import Foundation
import CryptoKit

enum FileKind { case still, video, audio, info }   // info = sidecars and camera metadata

struct CardFile: Hashable {
    var path: String
    var relPath: String            // path inside the card
    var size: Int64
    var kind: FileKind
    var follows: String?           // info file that belongs to a clip/photo: that file's relPath
    var followsKind: FileKind?
    var created: Date
    var modified: Date
    var url: URL { URL(fileURLWithPath: path) }
}

struct Card: Identifiable, Hashable {
    var name: String
    var path: String
    var recorder = false           // a mic or audio recorder instead of a camera
    var id: String { path }
}

struct IngestOptions {
    var photoDest: URL?     // Media/ARW etc. nil = don't copy stills
    var videoDest: URL?
    var audioDest: URL? = nil
    var verify: Bool        // SHA-256 the copy against what was read from the card
}

struct IngestProgress {
    var filesDone = 0, filesTotal = 0
    var bytesDone: Int64 = 0, bytesTotal: Int64 = 0
    var current = ""
}

struct IngestResult {
    var copied = 0, skipped = 0, conflicts = 0, unrouted = 0
    var infoCopied = 0                  // how many of `copied` were metadata files
    var failed: [String] = []
    var bytes: Int64 = 0
    var cancelled = false
    var destinations: [URL] = []
    var landed: [String: URL] = [:]     // relPath on the card -> where that file is now
}

enum Ingest {
    static let stillExt: Set<String> = ["arw", "jpg", "jpeg", "hif", "heic", "dng", "raf", "cr2", "cr3", "nef", "orf", "rw2",
                                        "gpr", "pef", "srw", "3fr", "png", "tif", "tiff", "insp"]
    static let videoExt: Set<String> = ["mp4", "mov", "mts", "m2ts", "mxf", "avi", "braw", "r3d", "crm", "mkv", "insv", "360"]
    static let audioExt: Set<String> = ["wav", "bwf", "mp3", "aif", "aiff", "m4a", "flac"]
    // Left behind on purpose: low-res copies and thumbnails, plus folders the OS puts on cards. Everything else is copied.
    static let skipDirs: Set<String> = ["SUB", "THMBNL", "System Volume Information", "$RECYCLE.BIN", "LOST.DIR"]
    static let skipExt: Set<String> = ["thm", "lrv", "lrf"]

    static func detectCards() -> [Card] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.volumeIsRootFileSystemKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeTotalCapacityKey]
        guard let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else { return [] }
        return vols.compactMap { u in
            let rv = try? u.resourceValues(forKeys: Set(keys))
            if rv?.volumeIsRootFileSystem == true { return nil }
            // The built-in SD slot reports "internal", so a removable card must still count.
            let removable = rv?.volumeIsRemovable == true || rv?.volumeIsEjectable == true
            if rv?.volumeIsInternal == true && !removable { return nil }
            let camera = fm.fileExists(atPath: u.appendingPathComponent("DCIM").path)
                || fm.fileExists(atPath: u.appendingPathComponent("PRIVATE/M4ROOT").path)
            let recorder = !camera && isRecorder(u, removable: rv?.volumeIsRemovable == true, ejectable: rv?.volumeIsEjectable == true,
                                                 capacity: rv?.volumeTotalCapacity ?? .max)
            return camera || recorder ? Card(name: u.lastPathComponent, path: u.path, recorder: recorder) : nil
        }
    }

    /// Wireless mics with their own storage (DJI Mic 2: 8 GB, folder DJI_Audio_001) plug in over USB and may not call themselves
    /// "removable". Small ejectable drives with sound on them count too; a big external drive with music on it doesn't.
    static func isRecorder(_ root: URL, removable: Bool, ejectable: Bool, capacity: Int) -> Bool {
        let top = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        if top.contains(where: { $0.uppercased().hasPrefix("DJI_AUDIO") }) { return true }
        return (removable || (ejectable && capacity <= 64_000_000_000)) && hasAudio(root)
    }

    /// Audio recorders have no DCIM folder; look a few levels down for sound files.
    static func hasAudio(_ root: URL) -> Bool {
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return false }
        var seen = 0
        for case let u as URL in en {
            if en.level > 3 { en.skipDescendants(); continue }
            if audioExt.contains(u.pathExtension.lowercased()) { return true }
            seen += 1; if seen > 2000 { break }
        }
        return false
    }

    static func kind(ofExtension e: String) -> FileKind {
        let e = e.lowercased()
        return stillExt.contains(e) ? .still : videoExt.contains(e) ? .video : audioExt.contains(e) ? .audio : .info
    }

    /// True when `info` names the same shot as `media`: C0001M01.XML / C0001.MP4 (Sony), DJI_0001.SRT, IMG.XMP, C0001.MP4.xmp
    static func belongs(info: String, to media: String) -> Bool {
        let i = (info as NSString).deletingPathExtension.lowercased()
        let m = (media as NSString).deletingPathExtension.lowercased()
        if i == m || i == media.lowercased() { return true }
        guard i.hasPrefix(m + "m") else { return false }
        let tail = i.dropFirst(m.count + 1)
        return !tail.isEmpty && tail.allSatisfy(\.isNumber)
    }

    static func scan(cardPath: String) -> [CardFile] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: cardPath)
        var out: [CardFile] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        // Path strings from the enumerator can differ from `root` by a symlink (/var vs /private/var), so build them ourselves.
        guard let en = fm.enumerator(atPath: cardPath) else { return [] }
        while let rel = en.nextObject() as? String {
            let name = (rel as NSString).lastPathComponent
            if name.hasPrefix(".") || skipDirs.contains(name) {
                // Only skip inside folders: calling this on a file would also skip the files after it.
                if en.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { en.skipDescendants() }
                continue
            }
            if skipExt.contains((name as NSString).pathExtension.lowercased()) { continue }
            let u = root.appendingPathComponent(rel)
            // A damaged card can have a file or folder that won't open. Keep it in the list so the copy reports it as failed.
            func addUnreadable(_ k: FileKind) {
                out.append(CardFile(path: u.path, relPath: rel, size: 0, kind: k, follows: nil, followsKind: nil, created: Date(), modified: Date()))
            }
            if en.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                if (try? fm.contentsOfDirectory(atPath: u.path)) == nil { addUnreadable(.info) }
                continue
            }
            guard let rv = try? u.resourceValues(forKeys: Set(keys)) else { addUnreadable(kind(ofExtension: u.pathExtension)); continue }
            guard rv.isRegularFile == true else { continue }
            out.append(CardFile(path: u.path, relPath: rel, size: Int64(rv.fileSize ?? 0),
                                kind: kind(ofExtension: u.pathExtension), follows: nil, followsKind: nil,
                                created: rv.creationDate ?? Date(), modified: rv.contentModificationDate ?? Date()))
        }
        // Tie each sidecar to its shot in the same folder.
        let media = Dictionary(grouping: out.filter { $0.kind != .info }) { ($0.relPath as NSString).deletingLastPathComponent }
        for i in out.indices where out[i].kind == .info {
            let dir = (out[i].relPath as NSString).deletingLastPathComponent
            if let m = media[dir]?.first(where: { belongs(info: out[i].url.lastPathComponent, to: $0.url.lastPathComponent) }) {
                out[i].follows = m.relPath; out[i].followsKind = m.kind
            }
        }
        return out.sorted { $0.relPath < $1.relPath }
    }

    // MARK: picking days (a card often holds more than one shoot)

    private static let dayFormat: DateFormatter = {      // shared: this runs for every file each time the window redraws
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .autoupdatingCurrent; f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static func day(_ d: Date) -> String { dayFormat.string(from: d) }

    struct Day: Identifiable, Hashable { var id: String; var shots: Int; var bytes: Int64 }

    /// Days that have photos, video or audio on them, newest first.
    static func days(_ files: [CardFile]) -> [Day] {
        var out: [String: Day] = [:]
        for f in files where f.kind != .info {
            let id = day(f.modified)
            var d = out[id] ?? Day(id: id, shots: 0, bytes: 0)
            d.shots += 1; d.bytes += f.size; out[d.id] = d
        }
        return out.values.sorted { $0.id > $1.id }
    }

    /// Drops the unticked days. A sidecar stays with its shot; card-wide metadata comes along whenever anything does.
    static func filter(_ files: [CardFile], skipping: Set<String>) -> [CardFile] {
        if skipping.isEmpty { return files }
        let shots = files.filter { $0.kind != .info && !skipping.contains(day($0.modified)) }
        if shots.isEmpty { return [] }
        let kept = Set(shots.map(\.relPath))
        return files.filter { f in
            if f.kind != .info { return kept.contains(f.relPath) }
            if let shot = f.follows { return kept.contains(shot) }
            return true
        }
    }

    // MARK: copy engine

    struct Cancelled: Error {}
    struct Mismatch: Error {}

    /// Reads the next 4 MB and hands it to `use`; false at the end of the file.
    /// The autoreleasepool matters: without it every chunk stays in memory until the whole card is done,
    /// and on a big card macOS runs out of swap and kills the app mid-copy.
    private static func nextChunk(_ h: FileHandle, _ use: (Data) throws -> Void) throws -> Bool {
        try autoreleasepool {
            guard let d = try h.read(upToCount: 4 << 20), !d.isEmpty else { return false }
            try use(d)
            return true
        }
    }

    static func sha256(of url: URL, cancelled: () -> Bool = { false }, chunk: (Int64) -> Void = { _ in }) throws -> [UInt8] {
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var hasher = SHA256()
        while try nextChunk(h, { d in
            if cancelled() { throw Cancelled() }
            hasher.update(data: d); chunk(Int64(d.count))
        }) {}
        return Array(hasher.finalize())
    }

    private static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// Copies carry the card's date, so a different date means it may be a different shot (cards store dates in 2-second steps).
    private static func sameDate(_ url: URL, _ d: Date) -> Bool {
        guard let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return false }
        return abs(m.timeIntervalSince(d)) <= 2
    }

    /// Copies one file to `dst` via a temp name, verifying if asked. Dates are carried over from the card.
    private static func copyOne(_ f: CardFile, to dst: URL, verify: Bool, cancelled: () -> Bool,
                                chunk: (Int64) -> Void) throws {
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).slate-part")
        try? fm.removeItem(at: tmp)   // our own leftover from an earlier interrupted run
        let inH = try FileHandle(forReadingFrom: f.url)
        fm.createFile(atPath: tmp.path, contents: nil)
        let outH = try FileHandle(forWritingTo: tmp)
        var hasher = SHA256()
        func abort() { try? inH.close(); try? outH.close(); try? fm.removeItem(at: tmp) }
        do {
            while try nextChunk(inH, { d in
                if cancelled() { throw Cancelled() }
                if verify { hasher.update(data: d) }
                try outH.write(contentsOf: d)
                chunk(Int64(d.count))
            }) {}
            try outH.synchronize()
            try outH.close(); try inH.close()
            if verify, try sha256(of: tmp, cancelled: cancelled) != Array(hasher.finalize()) { throw Mismatch() }
            try fm.setAttributes([.creationDate: f.created, .modificationDate: f.modified], ofItemAtPath: tmp.path)
            try fm.moveItem(at: tmp, to: dst)
        } catch {
            abort(); throw error
        }
    }

    /// Where a file goes: `root` is the Media sub-folder chosen for it, `dir` the folder it lands in.
    static func destination(for f: CardFile, _ o: IngestOptions) -> (root: URL, dir: URL)? {
        func chosen(_ k: FileKind) -> URL? {
            switch k { case .still: return o.photoDest; case .video: return o.videoDest; case .audio: return o.audioDest; case .info: return nil }
        }
        if f.kind != .info { return chosen(f.kind).map { ($0, $0) } }
        if let k = f.followsKind { return chosen(k).map { ($0, $0) } }        // travels with its shot
        // Card-wide metadata keeps its folder structure under _card/.
        let videoFirst = f.relPath.uppercased().hasPrefix("PRIVATE/")
        guard let r = (videoFirst ? o.videoDest ?? o.photoDest : o.photoDest ?? o.videoDest) ?? o.audioDest else { return nil }
        let sub = (f.relPath as NSString).deletingLastPathComponent
        let card = r.appendingPathComponent("_card")
        return (r, sub.isEmpty ? card : card.appendingPathComponent(sub))
    }

    static func run(files: [CardFile], options: IngestOptions,
                    progress: (IngestProgress) -> Void, cancelled: () -> Bool) -> IngestResult {
        let fm = FileManager.default
        var res = IngestResult()
        // Shots first, so a sidecar can follow its shot (also into _conflicts).
        let routed = files.filter { destination(for: $0, options) != nil }
            .sorted { ($0.follows == nil ? 0 : 1, $0.relPath) < ($1.follows == nil ? 0 : 1, $1.relPath) }
        res.unrouted = files.count - routed.count
        var p = IngestProgress(filesDone: 0, filesTotal: routed.count, bytesDone: 0,
                               bytesTotal: routed.reduce(0) { $0 + $1.size }, current: "")
        var dests = Set<URL>()
        var landed: [String: URL] = [:]     // shot relPath -> folder it ended up in

        for f in routed {
            if cancelled() { res.cancelled = true; break }
            var (root, dir) = destination(for: f, options)!
            if let shot = f.follows, let d = landed[shot] { dir = d }
            let name = f.url.lastPathComponent
            p.current = name; progress(p)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                dests.insert(root)
                var target = dir.appendingPathComponent(name)
                var copyNumber = 0, alreadyThere = false
                while fm.fileExists(atPath: target.path) {
                    var same = size(of: target) == f.size
                    // Metadata is small and can change without changing size, so it is always compared by content.
                    // So is a shot with another date: many cameras make every RAW exactly the same size.
                    if same && (options.verify || f.kind == .info || !sameDate(target, f.modified)) {
                        same = try sha256(of: target, cancelled: cancelled) == sha256(of: f.url, cancelled: cancelled)
                    }
                    if same { alreadyThere = true; break }
                    // Different file with the same name: keep both, never overwrite.
                    copyNumber += 1
                    if copyNumber > 99 { throw Mismatch() }
                    let aside = dir.appendingPathComponent(copyNumber == 1 ? "_conflicts" : "_conflicts \(copyNumber)")
                    try fm.createDirectory(at: aside, withIntermediateDirectories: true)
                    target = aside.appendingPathComponent(name)
                }
                if f.kind != .info { landed[f.relPath] = target.deletingLastPathComponent() }
                if alreadyThere { res.landed[f.relPath] = target; res.skipped += 1; p.filesDone += 1; p.bytesDone += f.size; progress(p); continue }
                let before = p.bytesDone
                try copyOne(f, to: target, verify: options.verify, cancelled: cancelled) { n in
                    p.bytesDone += n; progress(p)
                }
                p.bytesDone = before + f.size
                res.landed[f.relPath] = target
                res.copied += 1; res.bytes += f.size
                if f.kind == .info { res.infoCopied += 1 }
                if copyNumber > 0 { res.conflicts += 1 }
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

    /// What the "import finished" notification says. nil = nothing to tell (Stop was pressed).
    static func notice(_ r: IngestResult, project: String, verified: Bool, leftOnCard: Int,
                       second: IngestResult? = nil, driveMissing: Bool = false) -> (title: String, body: String, problem: Bool)? {
        if r.cancelled || second?.cancelled == true { return nil }
        if !r.failed.isEmpty {
            return ("Import had problems", "\(project): \(r.failed.count) file\(r.failed.count == 1 ? "" : "s") failed. Don't format the card, open Slate to see which.", true)
        }
        if r.unrouted > 0 {
            return ("Some files were not copied", "\(project) has no folder for \(r.unrouted) file\(r.unrouted == 1 ? "" : "s"). They are only on the card.", true)
        }
        if let s = second, !s.failed.isEmpty {
            return ("Second copy had problems", "\(project) is on this Mac, but \(s.failed.count) file\(s.failed.count == 1 ? "" : "s") didn't reach the second drive. Open Slate to see which.", true)
        }
        var b = "\(project): \(r.copied) copied" + String(format: " (%.1f GB)", Double(r.bytes) / 1_000_000_000)
        if r.skipped > 0 { b += ", \(r.skipped) already there" }
        b += verified ? ", all checked." : ". Checksum was off."
        if second != nil { b += " Second copy made." } else if driveMissing { b += " One copy only: the second drive isn't connected." }
        if leftOnCard > 0 { b += " \(leftOnCard) file\(leftOnCard == 1 ? "" : "s") from unticked days \(leftOnCard == 1 ? "was" : "were") not copied here." }
        return ("Import finished", b, false)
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
                "\(result.copied) copied (\(result.infoCopied) metadata), \(result.skipped) already there, \(result.conflicts) conflicts, " +
                "\(result.failed.count) failed, \(verified ? "checksum verified" : "size only")" +
                "\(result.unrouted > 0 ? ", \(result.unrouted) not copied (no folder for them)" : "")\(result.cancelled ? ", STOPPED before the end" : "")\n"
            if let h = try? FileHandle(forWritingTo: log) {
                _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close()
            } else {
                try? line.write(to: log, atomically: true, encoding: .utf8)
            }
        }
    }
}
