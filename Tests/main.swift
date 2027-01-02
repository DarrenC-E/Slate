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

let lp = Planner.plan(config: cfg, type: type("long-project"), medium: "video", date: d, name: "Harbour Documentary", client: "", job: "")!
check(lp.folderName == "2027-03 Harbour Documentary", "long project month-only")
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
put("PRIVATE/M4ROOT/CLIP/C0001M01.XML", 500, date: old)   // sidecar: travels with C0001.MP4
put("PRIVATE/M4ROOT/MEDIAPRO.XML", 700)                   // card-wide index: kept under _card/
put("PRIVATE/M4ROOT/THMBNL/C0001T01.JPG", 60)             // thumbnail: left behind
put("DCIM/100MSDCF/_A640002.XMP", 80)                     // sidecar of the JPG
put("PRIVATE/M4ROOT/SUB/C0001S03.MP4", 4_000)       // sony proxy: ignored
put("DCIM/100MSDCF/.hidden.ARW", 10)                // hidden: ignored
let files = Ingest.scan(cardPath: card.path)
check(files.count == 6, "scan finds 3 shots + 3 metadata (got \(files.map(\.relPath)))")
check(files.filter { $0.kind == .still }.count == 2 && files.filter { $0.kind == .video }.count == 1, "kinds split 2 stills 1 video")
check(files.first { $0.relPath.hasSuffix("C0001M01.XML") }?.follows?.hasSuffix("C0001.MP4") == true, "Sony XML follows its clip")
check(files.first { $0.relPath.hasSuffix("MEDIAPRO.XML") }?.follows == nil, "card index is card-wide")
check(Ingest.belongs(info: "DJI_0001.SRT", to: "DJI_0001.MP4") && !Ingest.belongs(info: "C0001M01.XML", to: "C0002.MP4"), "sidecar matching")

let proj = Planner.plan(config: cfg, type: type("event"), medium: "both", date: d, name: "Gig", client: "", job: "")!
_ = try Planner.create(proj)
let projects = Planner.projects(config: cfg, year: "2027")
check(projects.contains { $0.name == "2027-03-09 Gig" && $0.photo != nil && $0.video != nil }, "project list sees photo+video siblings")
try! fm.createDirectory(at: tmp.appendingPathComponent("Pictures/Photography/2027/Website pics"), withIntermediateDirectories: true)
check(Planner.projects(config: cfg, year: "2027").first?.name.hasPrefix("2027-") == true, "a folder without a date is never the default project")
let pbase = proj.targets[0].base, vbase = proj.targets[1].base
let opts = IngestOptions(photoDest: pbase.appendingPathComponent("Media/ARW"), videoDest: vbase.appendingPathComponent("Media/Camera"), verify: true)
let i1 = Ingest.run(files: files, options: opts, progress: { _ in }, cancelled: { false })
check(i1.copied == 6 && i1.infoCopied == 3 && i1.failed.isEmpty, "first ingest copied 6, 3 metadata (\(i1.copied)/\(i1.infoCopied)), failed \(i1.failed)")
let arw = pbase.appendingPathComponent("Media/ARW/_A640001.ARW")
let mod = (try! fm.attributesOfItem(atPath: arw.path))[.modificationDate] as! Date
check(abs(mod.timeIntervalSince(old)) < 1, "capture date carried over")
check(fm.fileExists(atPath: card.appendingPathComponent("DCIM/100MSDCF/_A640001.ARW").path), "card file untouched")
check(fm.fileExists(atPath: vbase.appendingPathComponent("Media/Camera/C0001M01.XML").path), "xml sidecar sits next to its clip")
check(fm.fileExists(atPath: vbase.appendingPathComponent("Media/Camera/_card/PRIVATE/M4ROOT/MEDIAPRO.XML").path), "card index kept with its folders")
check(fm.fileExists(atPath: pbase.appendingPathComponent("Media/ARW/_A640002.XMP").path), "photo sidecar next to photo")
let i2 = Ingest.run(files: files, options: opts, progress: { _ in }, cancelled: { false })
check(i2.copied == 0 && i2.skipped == 6, "re-run skips all 6 (copied \(i2.copied), skipped \(i2.skipped))")

// same name, different content: must not overwrite
let keep = Data("MY EDITED FILE".utf8)
try! keep.write(to: pbase.appendingPathComponent("Media/ARW/_A640002.JPG"))
let i3 = Ingest.run(files: files, options: opts, progress: { _ in }, cancelled: { false })
check(i3.conflicts == 1 && i3.copied == 2, "conflict goes aside, its sidecar with it (conflicts \(i3.conflicts), copied \(i3.copied))")
check(fm.fileExists(atPath: pbase.appendingPathComponent("Media/ARW/_conflicts/_A640002.XMP").path), "sidecar followed its photo into _conflicts")
check((try! Data(contentsOf: pbase.appendingPathComponent("Media/ARW/_A640002.JPG"))) == keep, "existing different file NOT overwritten")
check(fm.fileExists(atPath: pbase.appendingPathComponent("Media/ARW/_conflicts/_A640002.JPG").path), "card copy kept in _conflicts")

// stills only (no video dest)
let optsPhotoOnly = IngestOptions(photoDest: opts.photoDest, videoDest: nil, verify: false)
let i4 = Ingest.run(files: files, options: optsPhotoOnly, progress: { _ in }, cancelled: { false })
check(i4.unrouted == 2, "video and its XML counted as not routed (\(i4.unrouted))")
let leftovers = (fm.enumerator(atPath: tmp.path)!.allObjects as! [String]).filter { $0.hasSuffix(".slate-part") }
check(leftovers.isEmpty, "no temp files left behind")

// cancel
var n = 0
let i5 = Ingest.run(files: files, options: IngestOptions(photoDest: tmp.appendingPathComponent("cancel/a"), videoDest: tmp.appendingPathComponent("cancel/b"), verify: true),
                    progress: { _ in }, cancelled: { n += 1; return n > 2 })
check(i5.cancelled, "cancel stops the run")

// three different cards with the same clip number: all kept, each XML stays with its own clip
for (n, seed) in [(2, UInt8(11)), (3, UInt8(13))] {
    let c = tmp.appendingPathComponent("card\(n)/PRIVATE/M4ROOT/CLIP"); try! fm.createDirectory(at: c, withIntermediateDirectories: true)
    fm.createFile(atPath: c.appendingPathComponent("C0001.MP4").path, contents: Data(repeating: seed, count: 4_000 * n))
    fm.createFile(atPath: c.appendingPathComponent("C0001M01.XML").path, contents: Data(repeating: seed, count: 500))
    let r = Ingest.run(files: Ingest.scan(cardPath: tmp.appendingPathComponent("card\(n)").path), options: opts, progress: { _ in }, cancelled: { false })
    check(r.failed.isEmpty && r.copied == 2, "card \(n) with a clashing name copied (failed \(r.failed))")
}
let cam = vbase.appendingPathComponent("Media/Camera")
for (dir, seed) in [("_conflicts", UInt8(11)), ("_conflicts 2", UInt8(13))] {
    let xml = try? Data(contentsOf: cam.appendingPathComponent("\(dir)/C0001M01.XML"))
    check(xml == Data(repeating: seed, count: 500), "XML stays with its clip in \(dir)")
}

// big clips must not pile up in memory (2027-01-01: a 20 GB card grew Slate to 38 GB and macOS killed it mid-copy)
func footprintMB() -> Int {
    var info = task_vm_info_data_t(); var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
}
let bigClip = tmp.appendingPathComponent("bigcard/PRIVATE/M4ROOT/CLIP/C0001.MP4")
try! fm.createDirectory(at: bigClip.deletingLastPathComponent(), withIntermediateDirectories: true)
fm.createFile(atPath: bigClip.path, contents: nil)
let bigH = try! FileHandle(forWritingTo: bigClip); try! bigH.truncate(atOffset: 400 << 20); try! bigH.close()
let bigOpts = IngestOptions(photoDest: nil, videoDest: tmp.appendingPathComponent("bigdest"), verify: true)
let bigFiles = Ingest.scan(cardPath: tmp.appendingPathComponent("bigcard").path)
for label in ["copy + verify", "re-run check"] {        // the re-run hashes both files instead of copying
    let before = footprintMB(); var after = 0, ok = false
    let sem = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {   // same kind of worker thread the app uses
        let r = Ingest.run(files: bigFiles, options: bigOpts, progress: { _ in }, cancelled: { false })
        ok = r.failed.isEmpty && r.copied + r.skipped == 1; after = footprintMB(); sem.signal()
    }
    sem.wait()
    check(ok && before > 0 && after - before < 100, "400 MB clip, \(label): memory grew \(after - before) MB")
}

// Stop has to work while a big file is being checked, not only while it is copied
var asked = 0
let stopRun = Ingest.run(files: bigFiles, options: bigOpts, progress: { _ in }, cancelled: { asked += 1; return asked > 1 })
check(stopRun.cancelled && stopRun.skipped == 0, "Stop works during a checksum (asked \(asked)x)")

// checksum off: same name + same size but another day is a different photo (uncompressed RAWs are all one size)
func lone(_ dir: String, _ byte: UInt8, _ date: Date) -> [CardFile] {
    let u = tmp.appendingPathComponent("\(dir)/DCIM/100MSDCF/_A640001.ARW")
    try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: u.path, contents: Data(repeating: byte, count: 5_000))
    try! fm.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: u.path)
    return Ingest.scan(cardPath: tmp.appendingPathComponent(dir).path)
}
let quick = IngestOptions(photoDest: tmp.appendingPathComponent("quick"), videoDest: nil, verify: false)
_ = Ingest.run(files: lone("sameA", 1, old), options: quick, progress: { _ in }, cancelled: { false })
let sameB = Ingest.run(files: lone("sameB", 2, old.addingTimeInterval(86_400)), options: quick, progress: { _ in }, cancelled: { false })
check(sameB.copied == 1 && sameB.conflicts == 1, "checksum off: same-size different photo is kept (copied \(sameB.copied), called already there \(sameB.skipped))")
let sameA2 = Ingest.run(files: lone("sameA", 1, old), options: quick, progress: { _ in }, cancelled: { false })
check(sameA2.skipped == 1, "checksum off: the same photo is still skipped")

// anything unreadable has to be reported, never counted as copied or left out quietly
let locked = lone("locked", 4, old), lockOpts = IngestOptions(photoDest: tmp.appendingPathComponent("lockdest"), videoDest: nil, verify: true)
_ = Ingest.run(files: locked, options: lockOpts, progress: { _ in }, cancelled: { false })
let lockCopy = tmp.appendingPathComponent("lockdest/_A640001.ARW").path
for path in [locked[0].path, lockCopy] { try! fm.setAttributes([.posixPermissions: 0], ofItemAtPath: path) }
let lr = Ingest.run(files: locked, options: lockOpts, progress: { _ in }, cancelled: { false })
check(lr.failed.count == 1 && lr.skipped == 0, "unreadable file is a failure, not 'already there' (failed \(lr.failed.count), skipped \(lr.skipped))")
for path in [locked[0].path, lockCopy] { try! fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
_ = lone("badcard", 5, old)
let badDir = tmp.appendingPathComponent("badcard/DCIM/101MSDCF"); try! fm.createDirectory(at: badDir, withIntermediateDirectories: true)
fm.createFile(atPath: badDir.appendingPathComponent("_A640002.ARW").path, contents: Data(repeating: 6, count: 100))
try! fm.setAttributes([.posixPermissions: 0], ofItemAtPath: badDir.path)
let br = Ingest.run(files: Ingest.scan(cardPath: tmp.appendingPathComponent("badcard").path), options: quick, progress: { _ in }, cancelled: { false })
check(br.failed.contains { $0.hasPrefix("101MSDCF") }, "unreadable card folder is reported (failed \(br.failed))")
try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: badDir.path)

// a re-run where everything is already there still leaves a line in the log
check(Set(i2.destinations.map(\.lastPathComponent)) == ["ARW", "Camera"], "re-run knows both folders for the log (\(i2.destinations.count))")

// the window redraws 10x a second while copying, so splitting a full card by day has to be quick
let many = (0..<5_000).map { n in CardFile(path: "/x/\(n).ARW", relPath: "DCIM/\(n).ARW", size: 1, kind: .still, follows: nil, followsKind: nil,
                                           created: old, modified: old.addingTimeInterval(Double(n % 3) * 86_400)) }
let t0 = Date(); _ = Ingest.days(many); _ = Ingest.filter(many, skipping: [Ingest.day(old)]); let ms = Int(Date().timeIntervalSince(t0) * 1000)
check(ms < 60, "5,000 files split by day in \(ms) ms")

// audio recorder card (no DCIM)
let rec = tmp.appendingPathComponent("zoom/STEREO/FOLDER01"); try! fm.createDirectory(at: rec, withIntermediateDirectories: true)
fm.createFile(atPath: rec.appendingPathComponent("ZOOM0001.WAV").path, contents: Data(repeating: 1, count: 3_000))
fm.createFile(atPath: rec.appendingPathComponent("ZOOM0001.hprj").path, contents: Data(repeating: 2, count: 100))
let zoom = Ingest.scan(cardPath: tmp.appendingPathComponent("zoom").path)
let ar = Ingest.run(files: zoom, options: IngestOptions(photoDest: nil, videoDest: nil, audioDest: vbase.appendingPathComponent("Media/Audio"), verify: true), progress: { _ in }, cancelled: { false })
check(Ingest.hasAudio(tmp.appendingPathComponent("zoom")) && ar.copied == 2 && ar.unrouted == 0, "recorder audio + project file copied")
check(!ResolveApp.manifest(for: vbase).contains("/_card/"), "Resolve skips the _card folder")

Ingest.appendLog(result: i1, cardName: "NO NAME", verified: true)
var halted = i1; halted.cancelled = true; halted.unrouted = 3; Ingest.appendLog(result: halted, cardName: "NO NAME", verified: true)
let logText = (try? String(contentsOf: pbase.appendingPathComponent("Saves/Ingest Log.txt"), encoding: .utf8)) ?? ""
check(logText.split(separator: "\n").count == 2 && logText.hasSuffix("3 not copied (no folder for them), STOPPED before the end\n"), "a stopped run says so in the log")
check(fm.fileExists(atPath: pbase.appendingPathComponent("Saves/Ingest Log.txt").path), "ingest log written in Saves")
check(Planner.mediaSubfolders(base: pbase, medium: "photo").contains("ARW"), "media subfolder list")

// ---- mics ----
let mic = tmp.appendingPathComponent("mic"), micDir = mic.appendingPathComponent("DJI_Audio_001")
try fm.createDirectory(at: micDir, withIntermediateDirectories: true)
check(Ingest.isRecorder(mic, removable: false, ejectable: true, capacity: 8_000_000_000), "DJI mic found by its folder, also when empty")
for n in ["DJI_17_20270309_031017.WAV", "DJI_18_20270309_034017.WAV", "._DJI_17_20270309_031017.WAV"] {
    fm.createFile(atPath: micDir.appendingPathComponent(n).path, contents: Data(n.utf8))
}
let micRun = Ingest.run(files: Ingest.scan(cardPath: mic.path), options: IngestOptions(photoDest: nil, videoDest: nil, audioDest: tmp.appendingPathComponent("micdest/Media/Audio"), verify: true),
                        progress: { _ in }, cancelled: { false })
check(micRun.copied == 2 && micRun.failed.isEmpty && micRun.unrouted == 0, "mic recordings copied, macOS ._ files left (copied \(micRun.copied))")
let plain = tmp.appendingPathComponent("usb"); try fm.createDirectory(at: plain, withIntermediateDirectories: true)
fm.createFile(atPath: plain.appendingPathComponent("song.wav").path, contents: Data("x".utf8))
check(Ingest.isRecorder(plain, removable: false, ejectable: true, capacity: 32_000_000_000), "small USB recorder counts")
check(!Ingest.isRecorder(plain, removable: false, ejectable: true, capacity: 2_000_000_000_000), "big external drive with music is not a recorder")

// ---- notification text ----
var nr = IngestResult(); nr.copied = 35; nr.bytes = 21_400_000_000
let fine = Ingest.notice(nr, project: "Gig", verified: true, leftOnCard: 0)
check(fine?.problem == false && fine?.body == "Gig: 35 copied (21.4 GB), all checked.", "finished text -> \(fine?.body ?? "nil")")
check(Ingest.notice(nr, project: "Gig", verified: true, leftOnCard: 9)?.body.contains("9 files from unticked days") == true, "unticked days are mentioned")
nr.unrouted = 2; check(Ingest.notice(nr, project: "Gig", verified: true, leftOnCard: 0)?.problem == true, "files without a folder are a problem")
nr.failed = ["a: x"]; check(Ingest.notice(nr, project: "Gig", verified: true, leftOnCard: 0)?.body.contains("1 file failed") == true, "failed files are a problem")
nr.cancelled = true; check(Ingest.notice(nr, project: "Gig", verified: true, leftOnCard: 0) == nil, "Stop sends nothing")

// ---- import cut off by a crash ----
let mark = tmp.appendingPathComponent("marker/unfinished.json")
let cut = Unfinished(projectID: "2027/Gig", year: "2027", projectName: "Gig", cardName: "CARD", cardPath: "/Volumes/CARD", skippedDays: ["2027-03-08"], started: d)
check(Unfinished.load(from: mark) == nil, "no marker, nothing to report")
cut.save(to: mark); check(Unfinished.load(from: mark) == cut, "marker survives"); Unfinished.clear(mark)
check(Unfinished.load(from: mark) == nil, "marker gone after a normal end")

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

// ---- picking days ----
let multi = tmp.appendingPathComponent("multi/PRIVATE/M4ROOT"); try! fm.createDirectory(at: multi.appendingPathComponent("CLIP"), withIntermediateDirectories: true)
let day1 = Date(timeIntervalSince1970: 1_700_000_000), day2 = Date(timeIntervalSince1970: 1_700_000_000 + 3 * 86_400)
for (name, date) in [("CLIP/C0001.MP4", day1), ("CLIP/C0001M01.XML", day2), ("CLIP/C0002.MP4", day2), ("CLIP/C0002M01.XML", day2), ("MEDIAPRO.XML", day2)] {
    let u = multi.appendingPathComponent(name); fm.createFile(atPath: u.path, contents: Data(name.utf8))
    try! fm.setAttributes([.modificationDate: date], ofItemAtPath: u.path)
}
let mf = Ingest.scan(cardPath: tmp.appendingPathComponent("multi").path)
let ds = Ingest.days(mf)
check(ds.count == 2 && ds[0].id == Ingest.day(day2) && ds[0].shots == 1, "two days, newest first")
let only2 = Ingest.filter(mf, skipping: [Ingest.day(day1)]).map { ($0.relPath as NSString).lastPathComponent }
check(Set(only2) == ["C0002.MP4", "C0002M01.XML", "MEDIAPRO.XML"], "newest day only, with its sidecar and the card index \(only2)")
let only1 = Ingest.filter(mf, skipping: [Ingest.day(day2)]).map { ($0.relPath as NSString).lastPathComponent }
check(only1.contains("C0001M01.XML") && !only1.contains("C0002.MP4"), "a sidecar follows its clip even if dated later")
check(Ingest.filter(mf, skipping: [Ingest.day(day1), Ingest.day(day2)]).isEmpty, "no days, nothing to copy")

// ---- second copy on another drive ----
let oldConfig = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Defaults.make())) as! [String: Any]
check(oldConfig["backupRoot"] == nil, "a config from before the second copy has no such field")
check((try? JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: oldConfig)))?.types.count == cfg.types.count, "and still loads")
var bc = cfg
check(Planner.backupState(bc, cardPath: "/Volumes/CARD") == .off, "no second drive set up")
bc.backupRoot = tmp.path + "/Drive"
check(Planner.backupState(bc, cardPath: "/Volumes/CARD") == .missing, "second drive not connected")
check(!fm.fileExists(atPath: tmp.path + "/Drive"), "a missing drive's folder is never made on this Mac")
try fm.createDirectory(atPath: tmp.path + "/Drive", withIntermediateDirectories: true)
check(Planner.backupState(bc, cardPath: "/Volumes/CARD") == .sameDrive(URL(fileURLWithPath: tmp.path + "/Drive")), "same drive is noticed")
check(Planner.backupState(bc, cardPath: tmp.path) == .onCard, "a folder on the card itself is refused")
check(BackupState.ready(URL(fileURLWithPath: "/Volumes/My SSD/Backup")).name == "My SSD", "messages use the drive's name")
let pv = URL(fileURLWithPath: cfg.videoRoot + "/2027/Gig/Media/Camera")
check(Planner.backupURL(for: pv, bc)?.path == tmp.path + "/Drive/Videography/2027/Gig/Media/Camera", "same layout on the second drive")
check(Planner.backupURL(for: URL(fileURLWithPath: "/elsewhere/x"), bc) == nil, "nothing outside the project folders is mapped")
var sameNames = bc; sameNames.photoRoot = tmp.path + "/a/Work"; sameNames.videoRoot = tmp.path + "/b/Work"
check(Planner.backupURL(for: URL(fileURLWithPath: tmp.path + "/a/Work/x"), sameNames) != Planner.backupURL(for: URL(fileURLWithPath: tmp.path + "/b/Work/x"), sameNames), "two roots with one name stay apart")

let bcard = tmp.appendingPathComponent("BCARD")
func put(_ base: URL, _ rel: String, _ text: String) {
    let u = base.appendingPathComponent(rel); try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? fm.removeItem(at: u); fm.createFile(atPath: u.path, contents: Data(text.utf8))
}
for (rel, text) in [("DCIM/100MSDCF/A0001.ARW", "raw one"), ("PRIVATE/M4ROOT/CLIP/C0001.MP4", "clip one"), ("PRIVATE/M4ROOT/CLIP/C0001M01.XML", "side one"),
                    ("PRIVATE/M4ROOT/CLIP/C0002.MP4", "clip two"), ("PRIVATE/M4ROOT/MEDIAPRO.XML", "index"), ("TX01/DJI_01.WAV", "sound")] { put(bcard, rel, text) }
let gigP = URL(fileURLWithPath: cfg.photoRoot + "/2027/Gig/Media/ARW"), gigV = URL(fileURLWithPath: cfg.videoRoot + "/2027/Gig/Media/Camera")
let bo = IngestOptions(photoDest: gigP, videoDest: gigV, audioDest: gigV.deletingLastPathComponent().appendingPathComponent("Audio"), verify: true)
put(gigV, "C0002.MP4", "CLIP TWO")     // another clip with the same name and size is already there
let bf = Ingest.scan(cardPath: bcard.path)
let first = Ingest.run(files: bf, options: bo, progress: { _ in }, cancelled: { false })
check(first.failed.isEmpty && first.landed.count == bf.count && first.conflicts == 1, "every file's place on this Mac is known")
let hidden = tmp.appendingPathComponent("BCARD-out"); try fm.moveItem(at: bcard, to: hidden)     // the card can be gone by now
let b2 = Ingest.secondCopy(bf, from: first, options: Ingest.backupOptions(bo, bc), progress: { _ in }, cancelled: { false })
try fm.moveItem(at: hidden, to: bcard)
check(b2.copied == bf.count && b2.failed.isEmpty, "second copy is made from this Mac, not the card (\(b2.copied) of \(bf.count)) \(b2.failed)")
func read(_ p: String) -> String? { fm.contents(atPath: tmp.path + "/Drive/" + p).map { String(decoding: $0, as: UTF8.self) } }
check(read("Photography/2027/Gig/Media/ARW/A0001.ARW") == "raw one" && read("Videography/2027/Gig/Media/Audio/DJI_01.WAV") == "sound", "photos and sound land in the same layout")
check(read("Videography/2027/Gig/Media/Camera/C0001M01.XML") == "side one", "sidecars come along")
let b3 = Ingest.secondCopy(bf, from: first, options: Ingest.backupOptions(bo, bc), progress: { _ in }, cancelled: { false })
check(b3.copied == 0 && b3.skipped == bf.count, "a second run copies nothing")
check(Ingest.secondCopy(bf, from: first, options: Ingest.backupOptions(bo, bc), progress: { _ in }, cancelled: { true }).cancelled, "Stop works in the second copy")
var s2 = IngestResult(); s2.copied = 3
var fineR = IngestResult(); fineR.copied = 3
check(Ingest.notice(fineR, project: "Gig", verified: true, leftOnCard: 0, second: s2)?.body.contains("Second copy made") == true, "notification mentions the second copy")
check(Ingest.notice(fineR, project: "Gig", verified: true, leftOnCard: 0, driveMissing: true)?.body.contains("One copy only") == true, "and a drive that wasn't there")
s2.failed = ["x"]; check(Ingest.notice(fineR, project: "Gig", verified: true, leftOnCard: 0, second: s2)?.problem == true, "a failed second copy is a problem")

// ---- room on the drive ----
func sized(_ n: String, _ k: FileKind, _ s: Int64) -> CardFile { CardFile(path: "/c/" + n, relPath: n, size: s, kind: k, follows: nil, followsKind: nil, created: d, modified: d) }
let big = [sized("z1.MP4", .video, 9_000_000_000), sized("z2.ARW", .still, 2_000_000_000)]
check(Ingest.spaceProblem(big, bo, on: "this Mac", free: 12_000_000_000) != nil, "too little room is caught, photos and video added up")
check(Ingest.spaceProblem(big, bo, on: "this Mac", free: 14_000_000_000) == nil, "enough room is fine")
check(Ingest.spaceProblem(bf, bo, on: "this Mac", free: 0) == nil, "files already there need no room")
check((Planner.freeSpace(gigP.appendingPathComponent("not/made/yet")) ?? 0) > 0, "free space is known before the folder exists")

// ---- Safe to format? ----
let roots = [cfg.photoRoot, cfg.videoRoot].map { URL(fileURLWithPath: $0) }, drive = URL(fileURLWithPath: tmp.path + "/Drive")
func checkCard(_ backup: URL? = nil, stop: Bool = false) -> CardCheck { CardCheck.run(Ingest.scan(cardPath: bcard.path), roots: roots, backup: backup, progress: { _ in }, cancelled: { stop }) }
let k1 = checkCard(drive)
check(k1.ok && k1.total == 5 && k1.second == 5, "all on this Mac and on the second drive \(k1)")
check(k1.projects == ["Gig"] && k1.text(card: "CARD", second: "Drive").title == "Safe to format", "says yes, and where")
check(checkCard().text(card: "CARD", second: nil).body.contains("one copy"), "says so when there is only one copy")
put(bcard, "PRIVATE/M4ROOT/MEDIAPRO.XML", "INDEX")
let k2 = checkCard(); check(k2.ok && k2.otherInfo == 1, "a rewritten camera index doesn't block")
put(bcard, "PRIVATE/M4ROOT/CLIP/C0003.MP4", "clip three")
let k3 = checkCard(); check(!k3.ok && k3.missing == ["PRIVATE/M4ROOT/CLIP/C0003.MP4"], "a clip that was never copied blocks")
check(k3.text(card: "CARD", second: nil).title == "Don't format this card yet" && k3.text(card: "CARD", second: nil).body.contains("C0003.MP4"), "and is named")
try fm.removeItem(at: bcard.appendingPathComponent("PRIVATE/M4ROOT/CLIP/C0003.MP4"))
put(gigP, "A0001.ARW", "RAW ONE")
let k4 = checkCard(drive); check(!k4.ok && k4.missing.count == 1, "same name and size with other content is not a copy, and the second drive alone doesn't count")
put(gigP, "A0001.ARW", "raw one")
put(gigV, "C0001M01.XML", "side two"); check(!checkCard().ok, "a clip's own sidecar has to match too"); put(gigV, "C0001M01.XML", "side one")
let noRead = bcard.appendingPathComponent("DCIM/100MSDCF/A0001.ARW")
try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: noRead.path)
let k5 = checkCard(); check(!k5.ok && k5.unreadable.count == 1, "a file that can't be read blocks")
try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: noRead.path)
let k6 = checkCard(stop: true); check(!k6.ok && k6.text(card: "CARD", second: nil).title == "Check stopped", "a stopped check never says yes")
check(!CardCheck.run([], roots: roots, backup: nil, progress: { _ in }, cancelled: { false }).ok, "an empty card never says yes")
check(checkCard().ok, "and back to yes")

// ---- mic sync: the real script against a stand-in for Resolve ----
let sp = tmp.appendingPathComponent("Videography/2027/2027-03-10 Interview")
for (rel, text) in [("Media/Camera/C0001.MP4", "v"), ("Media/Camera/C0002.MP4", "v"), ("Media/Camera/silent.MP4", "v"), ("Media/Audio/DJI_01.WAV", "a"), ("Media/Audio/DJI_02.wav", "a"), ("Media/Audio/edited mix.wav", "a"), ("Media/Audio/notes.txt", "a")] { put(sp, rel, text) }
check(ResolveApp.micFiles(sp).map { ($0 as NSString).lastPathComponent } == ["DJI_01.WAV", "DJI_02.wav"], "the mic's own files are used, not an edited mix")
check(ResolveApp.micFiles(vp).isEmpty, "no mic files, nothing to line up")
if let lua = ["/opt/homebrew/bin/lua", "/usr/local/bin/lua", ResolveApp.fuscript].first(where: { fm.isExecutableFile(atPath: $0) }) {
    let mock = try String(contentsOfFile: "Tests/resolve-mock.lua", encoding: .utf8)
    let f = tmp.appendingPathComponent("sync.lua"), list = tmp.appendingPathComponent("m.tsv"), mics = tmp.appendingPathComponent("mics.txt")
    try (mock + ResolveApp.script).write(to: f, atomically: true, encoding: .utf8)
    func sync(_ action: String, _ extra: [String: String] = [:], project: URL = sp) throws -> String {
        try ResolveApp.manifest(for: project).write(to: list, atomically: true, encoding: .utf8)
        try ResolveApp.micFiles(project).joined(separator: "\n").write(to: mics, atomically: true, encoding: .utf8)
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: lua)
        p.arguments = lua.hasSuffix("fuscript") ? ["-l", "lua", f.path] : [f.path]
        p.environment = ["SLATE_ACTION": action, "SLATE_NAME": "Interview", "SLATE_YEAR": "2027", "SLATE_DIR": project.path, "SLATE_MANIFEST": list.path, "SLATE_MICS": mics.path].merging(extra) { $1 }
        p.standardOutput = out; p.standardError = out; try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit(); return text
    }
    let y1 = try sync("sync")
    check(y1.contains("video=2 audio=2 mode=waveform channel=-1 keep=true meta=true"), "clips with sound + both mics, camera sound kept -> \(y1)")
    check(y1.contains("SLATE_OK") && y1.contains("lined up with 2 of 2"), "result is counted")
    let y2 = try sync("sync", ["MOCK_USED": ResolveApp.manifest(for: sp).components(separatedBy: "\t").first { $0.contains("C0001.MP4") }!.components(separatedBy: "\n")[0]])
    check(y2.contains("video=1 audio=2") && y2.contains("1 clip(s) already in a timeline were left alone"), "a clip in a timeline is left alone -> \(y2)")
    check(try sync("sync", ["MOCK_NOMATCH": "1"]).contains("didn't match any clip"), "no match is said plainly")
    check(try !sync("import").contains("MOCK"), "a plain import never syncs")
    check(try sync("sync", project: vp).contains("No mic recordings found"), "no recordings, no sync")
} else { print("skip mic sync script: no Lua on this Mac") }

try? FileManager.default.removeItem(at: tmp)   // test scratch dir only
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
