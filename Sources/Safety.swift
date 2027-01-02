// Second copy on another drive, and the "Safe to format?" check. Both only read the card.
// SAFETY: the second copy goes through the same engine as the import, so it never overwrites. The check writes nothing at all.
import Foundation

enum BackupState: Equatable {
    case off, missing, onCard
    case ready(URL), sameDrive(URL)       // sameDrive: works, but doesn't help when that drive dies
    var url: URL? { switch self { case .ready(let u), .sameDrive(let u): return u; default: return nil } }
    /// What people call it: the drive's name, or the folder when it isn't on its own drive.
    var name: String { url.map(Self.driveName) ?? "the second drive" }
    static func driveName(_ u: URL) -> String { u.pathComponents.count > 2 && u.pathComponents[1] == "Volumes" ? u.pathComponents[2] : u.lastPathComponent }
}

extension Planner {
    fileprivate static func volume(_ u: URL) -> NSObject? {
        (try? nearestFolder(u).resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }
    /// `u`, or the closest parent that exists (a project folder may still have to be made).
    private static func nearestFolder(_ u: URL) -> URL {
        var u = u
        while !FileManager.default.fileExists(atPath: u.path) && u.path != "/" { u.deleteLastPathComponent() }
        return u
    }

    static func backupState(_ c: Config, cardPath: String) -> BackupState {
        guard let b = c.backupRoot, !b.isEmpty else { return .off }
        let u = expand(b)
        if !cardPath.isEmpty && (u.path + "/").hasPrefix(cardPath + "/") { return .onCard }
        var isDir: ObjCBool = false
        // Never create this folder: with the drive unplugged that would quietly "back up" onto the Mac itself.
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else { return .missing }
        let same = [c.photoRoot, c.videoRoot].contains { volume(expand($0)) == volume(u) }
        return same ? .sameDrive(u) : .ready(u)
    }

    /// Same layout on the second drive: <backup>/Photography/2027/<project>/Media/...
    static func backupURL(for u: URL, _ c: Config) -> URL? {
        guard let b = c.backupRoot, !b.isEmpty else { return nil }
        let photo = expand(c.photoRoot), video = expand(c.videoRoot)
        let sameName = photo.lastPathComponent == video.lastPathComponent
        for (root, name) in [(photo, sameName ? "Photo" : photo.lastPathComponent), (video, sameName ? "Video" : video.lastPathComponent)]
        where u.path.hasPrefix(root.path + "/") {
            return expand(b).appendingPathComponent(name).appendingPathComponent(String(u.path.dropFirst(root.path.count + 1)))
        }
        return nil
    }

    static func freeSpace(_ u: URL) -> Int64? {
        let v = try? nearestFolder(u).resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let both = [v?.volumeAvailableCapacity.map(Int64.init), v?.volumeAvailableCapacityForImportantUsage].compactMap { $0 }
        return both.max()
    }
}

extension Ingest {
    /// The same routing as `o`, but on the second drive.
    static func backupOptions(_ o: IngestOptions, _ c: Config) -> IngestOptions {
        func b(_ u: URL?) -> URL? { u.flatMap { Planner.backupURL(for: $0, c) } }
        return IngestOptions(photoDest: b(o.photoDest), videoDest: b(o.videoDest), audioDest: b(o.audioDest), verify: o.verify)
    }

    /// Copies what just landed on the Mac (so the card is read only once), checked the same way.
    static func secondCopy(_ files: [CardFile], from first: IngestResult, options: IngestOptions,
                           progress: (IngestProgress) -> Void, cancelled: () -> Bool) -> IngestResult {
        let source = files.compactMap { f -> CardFile? in
            guard let here = first.landed[f.relPath] else { return nil }
            var g = f; g.path = here.path; return g
        }
        return run(files: source, options: options, progress: progress, cancelled: cancelled)
    }

    /// Bytes still to copy: files that are already there with the same size don't count.
    static func bytesNeeded(_ files: [CardFile], _ o: IngestOptions) -> Int64 {
        files.reduce(0) { sum, f in
            guard let d = destination(for: f, o) else { return sum }
            let there = (try? FileManager.default.attributesOfItem(atPath: d.dir.appendingPathComponent(f.url.lastPathComponent).path))?[.size] as? NSNumber
            return there?.int64Value == f.size ? sum : sum + f.size
        }
    }

    /// nil = there is room. Leaves 2 GB so the drive never fills up completely.
    /// Photos and video can live on different drives, so each drive is counted on its own.
    static func spaceProblem(_ files: [CardFile], _ o: IngestOptions, on name: String, free: Int64? = nil) -> String? {
        var drives: [(id: NSObject?, root: URL, files: [CardFile])] = []
        for root in Set([o.photoDest, o.videoDest, o.audioDest].compactMap { $0 }).sorted(by: { $0.path < $1.path }) {
            let id = Planner.volume(root), mine = files.filter { destination(for: $0, o)?.root == root }
            if let i = drives.firstIndex(where: { $0.id == id }) { drives[i].files += mine } else { drives.append((id, root, mine)) }
        }
        for d in drives {
            let need = bytesNeeded(d.files, o)
            guard need > 0, let free = free ?? Planner.freeSpace(d.root), need + 2_000_000_000 > free else { continue }
            return String(format: "Not enough space on %@: this needs %.1f GB plus 2 GB to spare, and %.1f GB is free. Nothing was copied.", name, Double(need) / 1e9, Double(free) / 1e9)
        }
        return nil
    }
}

// MARK: - Safe to format?

struct CardCheck {
    var total = 0, safe = 0, second = 0          // photos, clips, sound and their sidecars
    var missing: [String] = [], unreadable: [String] = []
    var otherInfo = 0                            // card-wide camera files that differ (the camera rewrites them all the time)
    var projects: [String] = []
    var cancelled = false
    var ok: Bool { !cancelled && total > 0 && safe == total && missing.isEmpty && unreadable.isEmpty }

    /// Looks for every file on the card in all projects, by content. `roots` = Photography + Videography.
    static func run(_ files: [CardFile], roots: [URL], backup: URL?,
                    progress: (IngestProgress) -> Void, cancelled: () -> Bool) -> CardCheck {
        var res = CardCheck()
        var p = IngestProgress(filesDone: 0, filesTotal: files.count, bytesDone: 0, bytesTotal: files.reduce(0) { $0 + $1.size }, current: "Looking through your projects…")
        progress(p)
        let wanted = Set(files.map(key))
        let here = roots.map { ($0, index($0, wanted, skip: backup, cancelled)) }
        let there = backup.map { index($0, wanted, skip: nil, cancelled) } ?? [:]
        var perProject: [String: Int] = [:]

        for f in files {
            if cancelled() { res.cancelled = true; break }
            let main = f.kind != .info || f.follows != nil
            if main { res.total += 1 }
            p.current = f.url.lastPathComponent; progress(p)
            let before = p.bytesDone
            do {
                let k = key(f)
                let places = here.flatMap { root, found in (found[k] ?? []).map { (root, $0) } }
                // Nothing with this name and size: no need to read the file to know it is missing. Opening it still tells if it is readable.
                if places.isEmpty {
                    if main { res.missing.append(f.relPath) } else { res.otherInfo += 1 }
                } else {
                    let hash = try Ingest.sha256(of: f.url, cancelled: cancelled) { p.bytesDone += $0; progress(p) }
                    func same(_ u: URL) throws -> Bool {
                        do { return try Ingest.sha256(of: u, cancelled: cancelled) == hash }
                        catch let c as Ingest.Cancelled { throw c } catch { return false }   // a copy that can't be read is no copy
                    }
                    if let hit = try places.first(where: { try same($0.1) }) {
                        if main {
                            res.safe += 1
                            perProject[projectName(hit.1, in: hit.0), default: 0] += 1
                            if try (there[k] ?? []).contains(where: { try same($0) }) { res.second += 1 }
                        }
                    } else if main { res.missing.append(f.relPath) } else { res.otherInfo += 1 }
                }
            } catch is Ingest.Cancelled { res.cancelled = true; break }
            catch { res.unreadable.append(f.relPath) }
            p.bytesDone = before + f.size; p.filesDone += 1; progress(p)
        }
        res.projects = perProject.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        return res
    }

    private static func key(_ f: CardFile) -> String { f.url.lastPathComponent.lowercased() + "|\(f.size)" }

    private static func index(_ root: URL, _ wanted: Set<String>, skip: URL?, _ cancelled: () -> Bool) -> [String: [URL]] {
        var out: [String: [URL]] = [:]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return out }
        for case let u as URL in en {
            if cancelled() { break }
            if ["cocatalog", "cosessiondb", "dra"].contains(u.pathExtension.lowercased()) || u.path == skip?.path { en.skipDescendants(); continue }
            guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
            let k = u.lastPathComponent.lowercased() + "|\(v.fileSize ?? -1)"
            if wanted.contains(k) { out[k, default: []].append(u) }
        }
        return out
    }

    /// Photography/2027/<project>/... -> <project>
    private static func projectName(_ u: URL, in root: URL) -> String {
        let parts = u.resolvingSymlinksInPath().path.dropFirst(root.resolvingSymlinksInPath().path.count).split(separator: "/").map(String.init)
        return parts.count > 2 ? parts[1] : parts.first ?? root.lastPathComponent
    }

    func text(card: String, second drive: String?) -> (title: String, body: String) {
        func list(_ a: [String]) -> String {
            a.prefix(5).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + (a.count > 5 ? " and \(a.count - 5) more" : "")
        }
        if cancelled { return ("Check stopped", "Not every file on “\(card)” was checked, so don't format it on this.") }
        if total == 0 { return ("Nothing to check", "There are no photos, clips or sound on “\(card)”.") }
        if !ok {
            var b = ""
            if !missing.isEmpty { b += "\(missing.count) of \(total) files on “\(card)” aren't in your project folders: \(list(missing)). " }
            if !unreadable.isEmpty { b += "\(unreadable.count) couldn't be read: \(list(unreadable)). " }
            return ("Don't format this card yet", b.trimmingCharacters(in: .whitespaces))
        }
        var b = "All \(total) files on “\(card)” are in your projects, compared by checksum (\(projects.prefix(4).joined(separator: ", "))\(projects.count > 4 ? " and \(projects.count - 4) more" : ""))."
        if let drive { b += second == total ? " All of them are on \(drive) too." : " \(second) of them are on \(drive) too." } else { b += " That is one copy, on this Mac." }
        if otherInfo > 0 { b += " \(otherInfo) camera index file\(otherInfo == 1 ? "" : "s") changed since; the camera makes those again." }
        return ("Safe to format", b)
    }
}
