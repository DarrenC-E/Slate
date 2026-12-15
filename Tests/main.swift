// Run with ./test.sh — uses a scratch folder, never your real Photography/Videography.
import Foundation
var failed = 0
func check(_ ok: Bool, _ msg: String) { if ok { print("ok   \(msg)") } else { print("FAIL \(msg)"); failed += 1 } }

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("slate-test-\(UUID().uuidString)")
var cfg = Defaults.make(); cfg.photoRoot = tmp.path + "/Pictures/Photography"; cfg.videoRoot = tmp.path + "/Movies/Videography"
var comps = DateComponents(); comps.year = 2027; comps.month = 3; comps.day = 9; comps.hour = 12
let d = Calendar(identifier: .gregorian).date(from: comps)!
func type(_ id: String) -> LayoutType { cfg.types.first { $0.id == id }! }

let p1 = Planner.plan(config: cfg, type: type("photo-shoot"), medium: "photo", date: d, name: "  Dance   Recital/Night: ", client: "", job: "")!
check(p1.folderName == "2027-03-09 Dance Recital-Night", "photo name cleaned -> \(p1.folderName)")
let p2 = Planner.plan(config: cfg, type: type("photo-shoot"), medium: "photo", date: d, name: "Dance Recital", client: "", job: "")!
check(p2.folderName == "2027-03-09 Dance Recital", "photo name")
check(p2.exportPrefix == "2027-03-09_Dance-Recital_", "export prefix -> \(p2.exportPrefix)")
check(p2.targets.count == 1 && p2.targets[0].base.path.hasSuffix("Pictures/Photography/2027/2027-03-09 Dance Recital"), "photo path")

let cj = Planner.plan(config: cfg, type: type("client-job"), medium: "both", date: d, name: "", client: "Acme Co", job: "Spring Shoot")!
check(cj.folderName == "2027-03-09 Acme Co - Spring Shoot", "client job name")
check(cj.exportPrefix == "2027-03-09_Acme-Co_Spring-Shoot_", "client export prefix -> \(cj.exportPrefix)")
check(cj.targets.count == 2, "client job both = 2 targets")

let lp = Planner.plan(config: cfg, type: type("long-project"), medium: "video", date: d, name: "Ethan Documentary", client: "", job: "")!
check(lp.folderName == "2027-03 Ethan Documentary", "long project month-only")
check(Planner.plan(config: cfg, type: type("photo-shoot"), medium: "photo", date: d, name: "   ", client: "", job: "") == nil, "empty name -> no plan")

// create, then prove a second run never touches existing files
let r1 = try Planner.create(cj)
check(r1.created > 0, "created \(r1.created) folders")
let sentinel = cj.targets[0].base.appendingPathComponent("Media/ARW/_A640001.ARW")
FileManager.default.createFile(atPath: sentinel.path, contents: Data("raw".utf8))
let r2 = try Planner.create(cj)
check(r2.created == 0, "second run creates nothing")
check(FileManager.default.fileExists(atPath: sentinel.path), "existing file survived second run")
let vid = cj.targets[1].base
check(FileManager.default.fileExists(atPath: vid.appendingPathComponent("Media/Camera").path) &&
      FileManager.default.fileExists(atPath: vid.appendingPathComponent("Saves").path) &&
      FileManager.default.fileExists(atPath: vid.appendingPathComponent("Exports").path), "video layout built")
check(!(Naming.safeSubfolder("../../etc") ?? "").contains(".."), "path escape neutralised")
check(Naming.safeSubfolder("Media/B-roll") == "Media/B-roll", "nested subfolder ok")

// config round trip
let cf = tmp.appendingPathComponent("cfg/config.json"); Persistence.save(cfg, to: cf)
check(Persistence.load(from: cf).types.count == 5, "config round trip")

// ---- Ingest ----
let fm = FileManager.default
let card = tmp.appendingPathComponent("card/NO NAME")
func put(_ rel: String, _ n: Int, seed: UInt8 = 7, date: Date? = nil) {
    let u = card.appendingPathComponent(rel); try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: u.path, contents: Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* Int(seed)) }))
    if let date { try! fm.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: u.path) }
}
let old = Date(timeIntervalSince1970: 1_700_000_000)
put("DCIM/100MSDCF/_A640001.ARW", 5_000_000, date: old)
put("DCIM/100MSDCF/_A640002.JPG", 900_000, seed: 3, date: old)
put("PRIVATE/M4ROOT/CLIP/C0001.MP4", 9_000_000, seed: 5, date: old)
put("PRIVATE/M4ROOT/CLIP/C0001M01.XML", 500)        // sidecar: ignored
put("PRIVATE/M4ROOT/SUB/C0001S03.MP4", 4_000)       // sony proxy: ignored
put("DCIM/100MSDCF/.hidden.ARW", 10)                // hidden: ignored
let files = Ingest.scan(cardPath: card.path)
check(files.count == 3, "scan finds 3 real files (got \(files.count))")
check(files.filter { $0.kind == .still }.count == 2 && files.filter { $0.kind == .video }.count == 1, "kinds split 2 stills 1 video")

let proj = Planner.plan(config: cfg, type: type("event"), medium: "both", date: d, name: "Gig", client: "", job: "")!
_ = try Planner.create(proj)
let projects = Planner.projects(config: cfg, year: "2027")
check(projects.contains { $0.name == "2027-03-09 Gig" && $0.photo != nil && $0.video != nil }, "project list sees photo+video siblings")
let pbase = proj.targets[0].base, vbase = proj.targets[1].base
let opts = IngestOptions(photoDest: pbase.appendingPathComponent("Media/ARW"), videoDest: vbase.appendingPathComponent("Media/Camera"), verify: true)
let i1 = Ingest.run(files: files, options: opts, progress: { _ in }, cancelled: { false })
check(i1.copied == 3 && i1.failed.isEmpty && i1.skipped == 0, "first ingest copied 3 (\(i1.copied)), failed \(i1.failed)")
let arw = pbase.appendingPathComponent("Media/ARW/_A640001.ARW")
let mod = (try! fm.attributesOfItem(atPath: arw.path))[.modificationDate] as! Date
check(abs(mod.timeIntervalSince(old)) < 1, "capture date carried over")
check(fm.fileExists(atPath: card.appendingPathComponent("DCIM/100MSDCF/_A640001.ARW").path), "card file untouched")
check(!fm.fileExists(atPath: vbase.appendingPathComponent("Media/Camera/C0001M01.XML").path), "xml sidecar not copied")
let i2 = Ingest.run(files: files, options: opts, progress: { _ in }, cancelled: { false })
check(i2.copied == 0 && i2.skipped == 3, "re-run skips all 3 (copied \(i2.copied), skipped \(i2.skipped))")

// same name, different content: must not overwrite
let keep = Data("MY EDITED FILE".utf8)
try! keep.write(to: pbase.appendingPathComponent("Media/ARW/_A640002.JPG"))
let i3 = Ingest.run(files: files, options: opts, progress: { _ in }, cancelled: { false })
check(i3.conflicts == 1 && i3.copied == 1, "conflict goes aside (conflicts \(i3.conflicts))")
check((try! Data(contentsOf: pbase.appendingPathComponent("Media/ARW/_A640002.JPG"))) == keep, "existing different file NOT overwritten")
check(fm.fileExists(atPath: pbase.appendingPathComponent("Media/ARW/_conflicts/_A640002.JPG").path), "card copy kept in _conflicts")

// stills only (no video dest)
let optsPhotoOnly = IngestOptions(photoDest: opts.photoDest, videoDest: nil, verify: false)
let i4 = Ingest.run(files: files, options: optsPhotoOnly, progress: { _ in }, cancelled: { false })
check(i4.unrouted == 1, "video counted as not routed")
let leftovers = (fm.enumerator(atPath: tmp.path)!.allObjects as! [String]).filter { $0.hasSuffix(".slate-part") }
check(leftovers.isEmpty, "no temp files left behind")

// cancel
var n = 0
let i5 = Ingest.run(files: files, options: IngestOptions(photoDest: tmp.appendingPathComponent("cancel/a"), videoDest: tmp.appendingPathComponent("cancel/b"), verify: true),
                    progress: { _ in }, cancelled: { n += 1; return n > 2 })
check(i5.cancelled, "cancel stops the run")

Ingest.appendLog(result: i1, cardName: "NO NAME", verified: true)
check(fm.fileExists(atPath: pbase.appendingPathComponent("Saves/Ingest Log.txt").path), "ingest log written in Saves")
check(Planner.mediaSubfolders(base: pbase, medium: "photo").contains("ARW"), "media subfolder list")

// ---- Capture One catalog choice (no Capture One needed) ----
let shoot = tmp.appendingPathComponent("2027-03-09 Dance Recital")
try fm.createDirectory(at: shoot.appendingPathComponent("Saves"), withIntermediateDirectories: true)
let c1 = CaptureOne.catalog(for: shoot)
check(!c1.exists && c1.url.lastPathComponent == "2027-03-09 Dance Recital.cocatalog", "new catalog is named after the folder")
try fm.createDirectory(at: shoot.appendingPathComponent("Saves/old CAT.cocatalog"), withIntermediateDirectories: true)
let c2 = CaptureOne.catalog(for: shoot)
check(c2.exists && c2.url.lastPathComponent == "old CAT.cocatalog", "an existing catalog is reused, not duplicated")
check(CaptureOne.jobName(for: shoot) == "2027-03-09_Dance-Recital", "job name")

// ---- Resolve helpers (no Resolve needed) ----
let vp = tmp.appendingPathComponent("Videography/2027/2027-03-09 Gig")
try fm.createDirectory(at: vp.appendingPathComponent("Media/Camera"), withIntermediateDirectories: true)
try fm.createDirectory(at: vp.appendingPathComponent("Media/Audio"), withIntermediateDirectories: true)
try fm.createDirectory(at: vp.appendingPathComponent("Saves"), withIntermediateDirectories: true)
fm.createFile(atPath: vp.appendingPathComponent("Media/Camera/C0001.MP4").path, contents: Data("v".utf8))
fm.createFile(atPath: vp.appendingPathComponent("Media/Camera/C0001M01.XML").path, contents: Data("x".utf8))
let man = ResolveApp.manifest(for: vp).components(separatedBy: "\n")
check(man.contains("Audio\t") && man.contains { $0.hasPrefix("Camera\t") && $0.hasSuffix("C0001.MP4") }, "manifest lists bins and clips")
check(!man.contains { $0.hasSuffix(".XML") }, "manifest skips sidecars")
check(ResolveApp.year(of: vp) == "2027", "year from path")
let d1 = ResolveApp.drpURL(for: vp); check(d1.lastPathComponent == "2027-03-09 Gig.drp", "first .drp name")
fm.createFile(atPath: d1.path, contents: Data())
check(ResolveApp.drpURL(for: vp).lastPathComponent != d1.lastPathComponent, "never overwrites an earlier .drp")

try? FileManager.default.removeItem(at: tmp)   // test scratch dir only
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
