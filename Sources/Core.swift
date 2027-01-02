// Slate core: layouts, naming, planning, creating. No UI here so it can be tested alone.
// SAFETY: this file only ever CREATES folders. There is no delete / move / rename call anywhere.
import Foundation

struct LayoutType: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var makes: String          // "photo" | "video" | "both" | "choose" (asked at creation)
    var clientJob: Bool        // two fields: Client + Job -> "Client - Job"
    var monthOnly: Bool        // folder starts YYYY-MM instead of YYYY-MM-DD
    var photoFolders: [String] // relative paths, one per line in the editor
    var videoFolders: [String]
    var note: String
}

struct Recent: Codable, Identifiable, Hashable {
    var id: UUID
    var path: String
    var date: Date
    var typeName: String
}

struct Config: Codable {
    var photoRoot: String
    var videoRoot: String
    var types: [LayoutType]
    var recent: [Recent]
    var backupRoot: String?    // second copy goes here; nil = not set up
}

enum Defaults {
    // Unified: every project is Media / Saves / Exports. Only the inside of Media differs.
    static let photo = ["Media/ARW", "Media/Drone", "Media/Phone", "Saves", "Exports"]
    static let video = ["Media/Camera", "Media/Drone", "Media/Audio", "Media/B-roll",
                        "Media/Music", "Media/Graphics", "Saves", "Exports"]

    static func make() -> Config {
        Config(
            photoRoot: "~/Pictures/Photography",
            videoRoot: "~/Movies/Videography",
            types: [
                LayoutType(id: "photo-shoot", name: "Photo shoot", makes: "photo", clientJob: false, monthOnly: false,
                           photoFolders: photo, videoFolders: video, note: "Folder: YYYY-MM-DD Short Name"),
                LayoutType(id: "client-job", name: "Client job", makes: "choose", clientJob: true, monthOnly: false,
                           photoFolders: photo, videoFolders: video, note: "Folder: YYYY-MM-DD Client - Job. Keep contracts and invoices outside the media folder."),
                LayoutType(id: "video-project", name: "Video project", makes: "video", clientJob: false, monthOnly: false,
                           photoFolders: photo, videoFolders: video, note: "Folder: YYYY-MM-DD Short Name"),
                LayoutType(id: "long-project", name: "Long project", makes: "video", clientJob: false, monthOnly: true,
                           photoFolders: photo, videoFolders: video, note: "Documentary or anything over a month. Folder starts YYYY-MM."),
                LayoutType(id: "event", name: "Event or gig", makes: "both", clientJob: false, monthOnly: false,
                           photoFolders: photo, videoFolders: video, note: "Makes the photo AND the video folder with the same name."),
            ],
            recent: [])
    }
}

enum Persistence {
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Slate/config.json")
    }
    static func load(from file: URL = url) -> Config {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { let c = Defaults.make(); save(c, to: file); return c }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: file), let c = try? dec.decode(Config.self, from: data) { return c }
        // Unreadable config: set it aside (never overwrite it) and start fresh.
        let aside = file.deletingLastPathComponent()
            .appendingPathComponent("config.broken-\(Int(Date().timeIntervalSince1970)).json")
        try? fm.moveItem(at: file, to: aside)
        let c = Defaults.make(); save(c, to: file); return c
    }
    static func save(_ c: Config, to file: URL = url) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? enc.encode(c) { try? d.write(to: file, options: .atomic) }
    }
}

/// Written when an import starts, removed when it ends. Still there at launch = Slate was killed halfway.
struct Unfinished: Codable, Equatable {
    var projectID: String, year: String, projectName: String
    var cardName: String, cardPath: String
    var skippedDays: [String]
    var started: Date

    static var url: URL { Persistence.url.deletingLastPathComponent().appendingPathComponent("unfinished-import.json") }
    func save(to file: URL = url) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: file, options: .atomic) }
    }
    static func load(from file: URL = url) -> Unfinished? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Unfinished.self, from: $0) }
    }
    static func clear(_ file: URL = url) { try? FileManager.default.removeItem(at: file) }   // our own marker file
    var message: String {
        "The last import into \(projectName) didn't finish. Put the card (\(cardName)) in and press Start ingest: it skips what is already there."
    }
}

struct Target: Hashable {
    var medium: String      // "photo" | "video"
    var base: URL           // the project folder
    var subfolders: [String]
    var exists: Bool
}

struct Plan {
    var folderName: String
    var exportPrefix: String   // e.g. 2026-10-08_Dance-Recital_  (paste into Capture One / Resolve naming)
    var targets: [Target]
}

enum Naming {
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        t = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while t.hasPrefix(".") { t.removeFirst() }
        return t.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-")))
    }
    static func dateString(_ d: Date, monthOnly: Bool) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = monthOnly ? "yyyy-MM" : "yyyy-MM-dd"; return f.string(from: d)
    }
    static func year(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy"; return f.string(from: d)
    }
    /// "2026-10-08 Dance Recital" -> "2026-10-08_Dance-Recital_" ; "2026-10-08 Acme - Shoot" -> "2026-10-08_Acme_Shoot_"
    static func exportPrefix(folderName: String) -> String {
        let parts = folderName.components(separatedBy: " ")
        guard let date = parts.first else { return folderName + "_" }
        let rest = parts.dropFirst().joined(separator: " ")
        let fields = rest.components(separatedBy: " - ").map { clean($0).replacingOccurrences(of: " ", with: "-") }
        return ([date] + fields.filter { !$0.isEmpty }).joined(separator: "_") + "_"
    }
    static func safeSubfolder(_ s: String) -> String? {
        let comps = s.split(separator: "/").map { clean(String($0)) }.filter { !$0.isEmpty }
        if comps.isEmpty || comps.contains("..") || comps.contains(".") { return nil }
        return comps.joined(separator: "/")
    }
}

enum Planner {
    static func expand(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }

    static func mediums(for t: LayoutType, choice: String) -> [String] {
        switch t.makes {
        case "photo": return ["photo"]
        case "video": return ["video"]
        case "both":  return ["photo", "video"]
        default:      return choice == "both" ? ["photo", "video"] : [choice == "video" ? "video" : "photo"]
        }
    }

    static func plan(config: Config, type t: LayoutType, medium choice: String, date: Date,
                     name: String, client: String, job: String) -> Plan? {
        let label: String
        if t.clientJob {
            let c = Naming.clean(client), j = Naming.clean(job)
            if c.isEmpty { return nil }
            label = j.isEmpty ? c : "\(c) - \(j)"
        } else {
            label = Naming.clean(name)
            if label.isEmpty { return nil }
        }
        let folderName = "\(Naming.dateString(date, monthOnly: t.monthOnly)) \(label)"
        let fm = FileManager.default
        var targets: [Target] = []
        for m in mediums(for: t, choice: choice) {
            let root = expand(m == "photo" ? config.photoRoot : config.videoRoot)
            let base = root.appendingPathComponent(Naming.year(date)).appendingPathComponent(folderName)
            let subs = (m == "photo" ? t.photoFolders : t.videoFolders).compactMap(Naming.safeSubfolder)
            targets.append(Target(medium: m, base: base, subfolders: subs, exists: fm.fileExists(atPath: base.path)))
        }
        return Plan(folderName: folderName, exportPrefix: Naming.exportPrefix(folderName: folderName), targets: targets)
    }

    struct Result { var created: Int; var alreadyThere: Int; var bases: [URL] }

    /// Creates missing folders only. Existing folders and the files in them are never touched.
    static func create(_ plan: Plan) throws -> Result {
        let fm = FileManager.default
        var created = 0, there = 0
        for t in plan.targets {
            for dir in [t.base] + t.subfolders.map({ t.base.appendingPathComponent($0) }) {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: dir.path, isDirectory: &isDir) { there += 1; continue }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                created += 1
            }
        }
        return Result(created: created, alreadyThere: there, bases: plan.targets.map { $0.base })
    }
}

// MARK: - Existing projects (for Ingest)

struct Project: Identifiable, Hashable {
    var name: String
    var year: String
    var photo: URL?
    var video: URL?
    var id: String { year + "/" + name }
}

extension Planner {
    static func years(config: Config) -> [String] {
        var ys = Set<String>()
        for root in [config.photoRoot, config.videoRoot] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: expand(root).path)) ?? []
            for n in names where n.count == 4 && Int(n) != nil { ys.insert(n) }
        }
        return ys.sorted(by: >)
    }

    static func projects(config: Config, year: String) -> [Project] {
        let fm = FileManager.default
        var byName: [String: Project] = [:]
        for (medium, root) in [("photo", config.photoRoot), ("video", config.videoRoot)] {
            let yearDir = expand(root).appendingPathComponent(year)
            let names = (try? fm.contentsOfDirectory(atPath: yearDir.path)) ?? []
            for n in names where !n.hasPrefix(".") && n != "tmp" {
                var isDir: ObjCBool = false
                let u = yearDir.appendingPathComponent(n)
                guard fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else { continue }
                var p = byName[n] ?? Project(name: n, year: year, photo: nil, video: nil)
                if medium == "photo" { p.photo = u } else { p.video = u }
                byName[n] = p
            }
        }
        func dated(_ p: Project) -> Bool { p.name.hasPrefix(year + "-") }
        return byName.values.sorted { dated($0) != dated($1) ? dated($0) : $0.name > $1.name }   // dated names first, newest on top
    }

    /// Folders inside <project>/Media: the ones that exist, plus the layout defaults, so a new card type can pick one.
    static func mediaSubfolders(base: URL?, medium: String) -> [String] {
        let defaults = (medium == "photo" ? Defaults.photo : Defaults.video)
            .filter { $0.hasPrefix("Media/") }.map { String($0.dropFirst(6)) }
        guard let base else { return defaults }
        let existing = ((try? FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("Media").path)) ?? [])
            .filter { !$0.hasPrefix(".") && !$0.hasPrefix("_") }
        var out = defaults
        for e in existing.sorted() where !out.contains(e) { out.append(e) }
        return out
    }
}
