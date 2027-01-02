// Slate — menu bar + full window project-folder builder for photo and video shoots.
import SwiftUI
import AppKit

@main
struct SlateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()
    var body: some Scene {
        Window("Slate", id: "main") {
            MainView().environmentObject(store).frame(minWidth: 860, minHeight: 560)
        }
        MenuBarExtra {
            MenuView().environmentObject(store)
        } label: {
            MenuIcon().environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu bar icon is always there, so it also holds the way to open the window from a notification.
struct MenuIcon: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: "folder.badge.plus").accessibilityLabel("Slate")
            .onAppear { store.showWindow = { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) } }
    }
}

// MARK: - Liquid Glass helpers (macOS 26+), with plain fallbacks for macOS 14-15

extension View {
    /// The one main action on a screen: prominent glass.
    @ViewBuilder func primaryAction() -> some View {
        if #available(macOS 26.0, *) { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.borderedProminent) }
    }
    /// Everything else: regular glass.
    @ViewBuilder func secondaryAction() -> some View {
        if #available(macOS 26.0, *) { self.buttonStyle(.glass) } else { self.buttonStyle(.bordered) }
    }
}

// MARK: - Quitting

/// Quitting during a copy asks first, then stops cleanly (no half file left, and the log says it stopped).
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var store: Store?
    func applicationDidFinishLaunching(_ n: Notification) { Notifier.shared.start(); Self.store?.tellUnfinished() }
    func applicationDidBecomeActive(_ n: Notification) { Notifier.shared.refresh() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = Self.store, store.running, !store.checking else { return .terminateNow }   // a check writes nothing
        let a = NSAlert()
        a.messageText = "Slate is still copying the card"
        a.informativeText = "If you quit now, the rest stays only on the card. Start ingest again later to finish it."
        a.addButton(withTitle: "Keep copying"); a.addButton(withTitle: "Quit anyway")
        guard a.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        guard store.running else { return .terminateNow }   // it finished while the question was open
        store.quitWhenStopped = true; store.cancelIngest()
        return .terminateLater
    }
}

// MARK: - State

final class CancelFlag {
    private let lock = NSLock(); private var v = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
    func reset() { lock.lock(); v = false; lock.unlock() }
}

final class Store: ObservableObject {
    @Published var config: Config { didSet { Persistence.save(config) } }
    @Published var typeID: String
    @Published var name = ""
    @Published var client = ""
    @Published var job = ""
    @Published var date = Date()
    @Published var medium = "photo"
    @Published var message = ""
    @Published var lastPrefix = ""

    // Ingest
    @Published var page: Page = .new
    @Published var cards: [Card] = []
    @Published var cardPath = ""
    @Published var cardFiles: [CardFile] = []
    @Published var skippedDays: Set<String> = []
    @Published var scanning = false
    @Published var year = Naming.year(Date())
    @Published var projectID = ""
    @Published var photoSub = "ARW"
    @Published var videoSub = "Camera"
    @Published var verify = true
    @Published var ejectAfter = false
    @Published var running = false
    @Published var progress = IngestProgress()
    @Published var phase = ""
    @Published var checking = false          // "Safe to format?" is running
    @Published var checkTitle = ""
    @Published var checkBody = ""
    @Published var checkOK = false
    @Published var secondCopy = UserDefaults.standard.object(forKey: "secondCopy") as? Bool ?? true {
        didSet { UserDefaults.standard.set(secondCopy, forKey: "secondCopy") }
    }
    @Published var syncMics = UserDefaults.standard.object(forKey: "syncMics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(syncMics, forKey: "syncMics") }
    }
    @Published var ingestMessage = ""
    @Published var lastDest: [URL] = []
    private let cancelFlag = CancelFlag()
    @Published var unfinished: Unfinished?   // an import that was cut off by a crash
    @Published var cardBlocked = false       // macOS doesn't let Slate read the card
    var showWindow: () -> Void = {}
    @Published var notifyFinished = UserDefaults.standard.object(forKey: "notifyFinished") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notifyFinished, forKey: "notifyFinished") }
    }
    @Published var notifyCard = UserDefaults.standard.object(forKey: "notifyCard") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notifyCard, forKey: "notifyCard") }
    }
    var quitWhenStopped = false
    private var scanID = 0                   // only the newest scan may fill the list
    private var today = Date()

    // Capture One
    let hasCaptureOne = CaptureOne.isInstalled
    @Published var makeCatalog = UserDefaults.standard.object(forKey: "makeCatalog") as? Bool ?? true {
        didSet { UserDefaults.standard.set(makeCatalog, forKey: "makeCatalog") }
    }
    @Published var openAfterIngest = UserDefaults.standard.object(forKey: "openAfterIngest") as? Bool ?? true {
        didSet { UserDefaults.standard.set(openAfterIngest, forKey: "openAfterIngest") }
    }
    @Published var importAll = false          // off: he culls in Capture One's Import window
    @Published var catalogMessage = ""

    // DaVinci Resolve (Studio)
    let hasResolve = ResolveApp.isInstalled
    @Published var makeResolve = UserDefaults.standard.object(forKey: "makeResolve") as? Bool ?? true {
        didSet { UserDefaults.standard.set(makeResolve, forKey: "makeResolve") }
    }
    @Published var resolveAfterIngest = UserDefaults.standard.object(forKey: "resolveAfterIngest") as? Bool ?? true {
        didSet { UserDefaults.standard.set(resolveAfterIngest, forKey: "resolveAfterIngest") }
    }
    @Published var resolveMessage = ""
    private let resolveQueue = DispatchQueue(label: "slate.resolve", qos: .userInitiated)   // one Resolve job at a time

    func resolve(_ project: URL, _ action: ResolveApp.Action) {
        resolveMessage = "Talking to DaVinci Resolve… (it can take a minute to start)"
        resolveQueue.async { [weak self] in
            let text: String
            var ok = false
            do { text = try ResolveApp.run(action, project: project); ok = true }
            catch let f as ResolveApp.Failure { text = f.message }
            catch { text = "Resolve: \(error.localizedDescription)" }
            DispatchQueue.main.async { self?.resolveMessage = text; if !ok { Notifier.shared.send(id: "resolve", title: "Resolve step didn't work", body: text, problem: true) } }
        }
    }

    /// Runs off the main thread: Capture One can take a few seconds to start.
    func captureOne(_ project: URL, importMedia: Bool) {
        catalogMessage = "Talking to Capture One…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text: String
            var ok = false
            do { text = try CaptureOne.openOrCreate(project: project, importMedia: importMedia); ok = true }
            catch let f as CaptureOne.Failure { text = f.message }
            catch { text = "Capture One: \(error.localizedDescription)" }
            DispatchQueue.main.async { self?.catalogMessage = text; if !ok { Notifier.shared.send(id: "captureone", title: "Capture One step didn't work", body: text, problem: true) } }
        }
    }

    init() {
        let c = Persistence.load()
        config = c
        typeID = c.types.first?.id ?? ""
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in self?.cardsChanged() }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in self?.cardsChanged() }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.rollDate() }
        AppDelegate.store = self
        if let u = Unfinished.load() { unfinished = u; year = u.year; projectID = u.projectID; page = .ingest }
        Notifier.shared.clicked = { [weak self] path in
            guard let self else { return }
            self.page = .ingest
            if let path, !self.running, self.cards.contains(where: { $0.path == path }) { self.cardPath = path }
            self.showWindow()
        }
        refreshCards()
    }

    func tellUnfinished() {
        guard let u = unfinished else { return }
        Notifier.shared.send(id: "unfinished", title: "Last import didn't finish", body: u.message, problem: true)
    }
    func dismissUnfinished() { unfinished = nil; Unfinished.clear(); Notifier.shared.remove(id: "unfinished") }

    /// A volume came or went: say so when it is a card, and take the message away again when it leaves.
    func cardsChanged() {
        let before = cards
        refreshCards()
        for c in before where !cards.contains(c) { Notifier.shared.remove(id: "card-" + c.path) }
        guard notifyCard && !running else { return }
        for c in cards where !before.contains(c) {
            Notifier.shared.send(id: "card-" + c.path, title: c.recorder ? "Mic or recorder found" : "Camera card found",
                                 body: "“\(c.name)” is ready. Click to import it.", cardPath: c.path)
        }
    }

    /// Slate can stay open in the menu bar for weeks: keep "today" today, unless another date was picked.
    func rollDate(now: Date = Date()) {
        guard !Calendar.current.isDate(now, inSameDayAs: today) else { return }
        if Calendar.current.isDate(date, inSameDayAs: today) { date = now }
        if projectID.isEmpty && year == Naming.year(today) { year = Naming.year(now) }
        today = now
    }

    // MARK: ingest
    var card: Card? { cards.first { $0.path == cardPath } }
    var projects: [Project] { Planner.projects(config: config, year: year) }
    var project: Project? { projects.first { $0.id == projectID } ?? projects.first }
    var pickedFiles: [CardFile] { Ingest.filter(cardFiles, skipping: skippedDays) }
    var stills: [CardFile] { pickedFiles.filter { $0.kind == .still } }
    var videos: [CardFile] { pickedFiles.filter { $0.kind == .video } }
    var audios: [CardFile] { pickedFiles.filter { $0.kind == .audio } }
    var cardSummary: String {
        let gb = Double(pickedFiles.reduce(0) { $0 + $1.size }) / 1_000_000_000
        var parts = ["\(stills.count) photos", "\(videos.count) videos"]
        if !audios.isEmpty { parts.append("\(audios.count) audio") }
        parts.append("\(pickedFiles.filter { $0.kind == .info }.count) metadata files")
        return parts.joined(separator: ", ") + String(format: ", %.1f GB", gb)
    }

    func refreshCards() {
        cards = Ingest.detectCards()
        if !cards.contains(where: { $0.path == cardPath }) { cardPath = cards.first?.path ?? ""; cardFiles = []; resetDays(); clearCheck() }
        if cardPath.isEmpty || cardFiles.isEmpty { scanCard() }
    }

    var backupState: BackupState { Planner.backupState(config, cardPath: cardPath) }
    /// The answer is about one card, so it goes away with that card.
    func clearCheck() { checkTitle = ""; checkBody = ""; checkOK = false; Notifier.shared.remove(id: "check") }

    func startCheck() {
        guard let card, !running, !cardFiles.isEmpty else { return }
        clearCheck()
        let files = cardFiles, name = card.name, path = card.path
        let roots = [config.photoRoot, config.videoRoot].map(Planner.expand)
        // A folder on the same drive isn't a real second copy, so it doesn't count as one here.
        let drive: URL? = if case .ready(let u) = backupState { u } else { nil }
        running = true; checking = true; phase = "Checking the card against your projects"; progress = IngestProgress(); cancelFlag.reset()
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Checking a camera card")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let c = CardCheck.run(files, roots: roots, backup: drive, progress: self.reporter(), cancelled: { self.cancelFlag.value })
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(awake)
                self.running = false; self.checking = false; self.phase = ""
                guard self.cardPath == path else { return }      // the card was pulled out meanwhile
                let t = c.text(card: name, second: drive.map(BackupState.driveName))
                self.checkTitle = t.title; self.checkBody = t.body; self.checkOK = c.ok
                if !c.cancelled && (!c.ok || self.notifyFinished) { Notifier.shared.send(id: "check", title: t.title, body: t.body, problem: !c.ok) }
            }
        }
    }

    /// Passes progress on to the window, at most 10 times a second.
    private func reporter() -> (IngestProgress) -> Void {
        var last = Date.distantPast
        return { pr in if Date().timeIntervalSince(last) > 0.1 { last = Date(); DispatchQueue.main.async { self.progress = pr } } }
    }

    /// All days on, except when picking up an import that was cut off: then the same days as last time.
    func resetDays() { skippedDays = unfinished.map { $0.cardPath == cardPath ? Set($0.skippedDays) : [] } ?? [] }

    func scanCard() {
        let path = cardPath
        scanID += 1; let id = scanID
        guard !path.isEmpty else { cardFiles = []; scanning = false; cardBlocked = false; return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let files = Ingest.scan(cardPath: path)
            let blocked = files.isEmpty && (try? FileManager.default.contentsOfDirectory(atPath: path)) == nil
            DispatchQueue.main.async { guard let self, self.scanID == id else { return }; self.cardFiles = files; self.scanning = false; self.cardBlocked = blocked }
        }
    }

    /// The chosen Media sub-folder, or the project's first one if the choice came from another project.
    func photoFolder(_ p: Project) -> String { Self.pick(photoSub, Planner.mediaSubfolders(base: p.photo, medium: "photo")) }
    func videoFolder(_ p: Project) -> String { Self.pick(videoSub, Planner.mediaSubfolders(base: p.video, medium: "video")) }
    private static func pick(_ wanted: String, _ all: [String]) -> String { all.contains(wanted) ? wanted : all.first ?? wanted }

    func startIngest() {
        guard let card, let p = project, !running else { return }
        let photoDest = (!stills.isEmpty ? p.photo : nil).map { $0.appendingPathComponent("Media/\(photoFolder(p))") }
        let videoDest = (!videos.isEmpty ? p.video : nil).map { $0.appendingPathComponent("Media/\(videoFolder(p))") }
        let audioDest = (!audios.isEmpty ? p.video : nil).map { $0.appendingPathComponent("Media/Audio") }
        let opts = IngestOptions(photoDest: photoDest, videoDest: videoDest, audioDest: audioDest, verify: verify)
        let files = pickedFiles, name = card.name, cardURL = URL(fileURLWithPath: card.path)
        let eject = ejectAfter, verified = verify
        let leftOnCard = cardFiles.count - files.count
        let catalogProject = (hasCaptureOne && openAfterIngest && photoDest != nil) ? p.photo : nil
        let importEverything = importAll
        let resolveProject = (hasResolve && resolveAfterIngest && (videoDest != nil || audioDest != nil)) ? p.video : nil
        let resolveAction: ResolveApp.Action = syncMics && (audioDest != nil || p.video.map { !ResolveApp.micFiles($0).isEmpty } == true) ? .sync : .importMedia
        let backup = secondCopy ? backupState : .off
        let backupOpts = backup.url.map { _ in Ingest.backupOptions(opts, config) }
        if let problem = Ingest.spaceProblem(files, opts, on: "this Mac")
            ?? backupOpts.flatMap({ Ingest.spaceProblem(files, $0, on: backup.name) }).map({ $0 + " Make room there, or untick the second copy." }) {
            ingestMessage = problem; lastDest = []; return
        }
        clearCheck()
        catalogMessage = ""; resolveMessage = ""
        Unfinished(projectID: p.id, year: p.year, projectName: p.name, cardName: name, cardPath: card.path, skippedDays: skippedDays.sorted(), started: Date()).save()
        unfinished = nil
        Notifier.shared.remove(id: "card-" + card.path); Notifier.shared.remove(id: "unfinished")
        running = true; phase = "Copying to this Mac"; ingestMessage = ""; progress = IngestProgress(); cancelFlag.reset()
        // Keeps the Mac from falling asleep halfway through a long copy.
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Copying a camera card")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let r = Ingest.run(files: files, options: opts, progress: self.reporter(), cancelled: { self.cancelFlag.value })
            Ingest.appendLog(result: r, cardName: name, verified: verified)
            // Runs once, as soon as the files are on the Mac: editing can start while the second copy is still being made.
            let openApps = {
                guard !r.cancelled, r.failed.isEmpty, r.copied + r.skipped > 0 else { return }
                if let catalogProject { self.captureOne(catalogProject, importMedia: importEverything) }
                if let resolveProject { self.resolve(resolveProject, resolveAction) }
            }
            var second: IngestResult?
            if let backupOpts, !r.cancelled, !r.landed.isEmpty {
                let drive = backup.name
                DispatchQueue.main.async { self.phase = "Second copy to \(drive). The files are on this Mac, you can start editing."; self.progress = IngestProgress(); openApps() }
                let s = Ingest.secondCopy(files, from: r, options: backupOpts, progress: self.reporter(), cancelled: { self.cancelFlag.value })
                Ingest.appendLog(result: s, cardName: name, verified: verified)
                second = s
            }
            Unfinished.clear()
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(awake)
                self.running = false; self.phase = ""; self.lastDest = r.destinations
                if self.quitWhenStopped { NSApp.reply(toApplicationShouldTerminate: true); return }
                let gb = String(format: "%.1f GB", Double(r.bytes) / 1_000_000_000)
                var m = r.cancelled ? "Stopped. " : ""
                m += "Copied \(r.copied) files (\(gb))\(verified ? ", checksum verified" : "")."
                if r.infoCopied > 0 { m += " \(r.infoCopied) of those are metadata files." }
                m += " \(r.skipped) were already there, \(r.conflicts) kept aside as conflicts, \(r.failed.count) failed."
                if r.unrouted > 0 { m += " \(r.unrouted) files were not copied (this project has no folder for them)." }
                if !r.failed.isEmpty { m += "\n" + r.failed.prefix(5).joined(separator: "\n") }
                if leftOnCard > 0 { m += " \(leftOnCard) files from unticked days were not copied here: don't format the card until those are safe too." }
                if let s = second {
                    m += "\nSecond copy on \(backup.name): \(s.copied) copied, \(s.skipped) already there, \(s.failed.count) failed\(s.cancelled ? ", stopped early" : "")."
                    if !s.failed.isEmpty, let u = backup.url, !FileManager.default.fileExists(atPath: u.path) { m += " The drive was disconnected. Plug it in and press Start ingest again to finish it." }
                    else if !s.failed.isEmpty { m += "\n" + s.failed.prefix(5).joined(separator: "\n") }
                } else if backup == .missing { m += "\nNo second copy: that drive isn't connected. Plug it in and press Start ingest again to add it." }
                m += "\nThe card was not changed."
                self.ingestMessage = m
                if let n = Ingest.notice(r, project: p.name, verified: verified, leftOnCard: leftOnCard, second: second, driveMissing: backup == .missing), n.problem || self.notifyFinished {
                    Notifier.shared.send(id: "import", title: n.title, body: n.body, problem: n.problem)
                }
                if second == nil { openApps() }
                if eject && second?.cancelled != true && second?.failed.isEmpty != false && !r.cancelled && r.failed.isEmpty && r.unrouted == 0 && leftOnCard == 0 {
                    do { try NSWorkspace.shared.unmountAndEjectDevice(at: cardURL) }
                    catch { self.ingestMessage += " It could not be ejected, so eject it in Finder." }
                }
            }
        }
    }
    func cancelIngest() { cancelFlag.set() }

    var type: LayoutType? { config.types.first { $0.id == typeID } }

    func currentPlan() -> Plan? {
        guard let t = type else { return nil }
        return Planner.plan(config: config, type: t, medium: medium, date: date, name: name, client: client, job: job)
    }

    func create() {
        guard let plan = currentPlan(), let t = type else { return }
        do {
            let r = try Planner.create(plan)
            message = r.created == 0 ? "Already existed. Nothing changed."
                                     : "Created \(r.created) folder\(r.created == 1 ? "" : "s") in \(plan.folderName). Job Name copied for Capture One."
            lastPrefix = String(plan.exportPrefix.dropLast())
            copy(lastPrefix)
            selectForIngest(plan)
            for b in r.bases {
                config.recent.insert(Recent(id: UUID(), path: b.path, date: Date(), typeName: t.name), at: 0)
            }
            config.recent = Array(config.recent.prefix(30))
            NSWorkspace.shared.activateFileViewerSelecting(r.bases)
            name = ""; client = ""; job = ""
            catalogMessage = ""
            if hasCaptureOne && makeCatalog, let photo = plan.targets.first(where: { $0.medium == "photo" }) {
                captureOne(photo.base, importMedia: false)
            }
            resolveMessage = ""
            if hasResolve && makeResolve, let video = plan.targets.first(where: { $0.medium == "video" }) {
                resolve(video.base, .open)
            }
        } catch {
            message = "Could not create: \(error.localizedDescription)"
        }
    }

    /// The project just made is the one the card most likely belongs to.
    func selectForIngest(_ plan: Plan) {
        guard !running, let t = plan.targets.first else { return }
        year = t.base.deletingLastPathComponent().lastPathComponent; projectID = year + "/" + plan.folderName
    }

    func copy(_ s: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    }
    func open(_ path: String) { NSWorkspace.shared.open(Planner.expand(path)) }
}

// MARK: - Shared pieces

struct PreviewTree: View {
    var plan: Plan?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let plan {
                ForEach(plan.targets, id: \.self) { t in
                    Text(shortPath(t.base) + "/").fontWeight(.semibold)
                    ForEach(t.subfolders, id: \.self) { s in Text("   \(s)/").foregroundStyle(.secondary) }
                    if t.exists { Text("   already exists, only missing folders get added").foregroundStyle(.orange) }
                }
            } else {
                Text("Type a name to see exactly what will be made.").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
    private func shortPath(_ u: URL) -> String { u.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
}

struct NewProjectForm: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Type", selection: $store.typeID) {
                ForEach(store.config.types) { Text($0.name).tag($0.id) }
            }
            if let t = store.type {
                if !t.note.isEmpty { Text(t.note).font(.caption).foregroundStyle(.secondary) }
                if t.makes == "choose" {
                    Picker("Media", selection: $store.medium) {
                        Text("Photo").tag("photo"); Text("Video").tag("video"); Text("Both").tag("both")
                    }.pickerStyle(.segmented)
                }
                if t.clientJob {
                    TextField("Client", text: $store.client)
                    TextField("Job", text: $store.job)
                } else {
                    TextField("Short name", text: $store.name)
                }
                DatePicker("Date", selection: $store.date, displayedComponents: .date)
                PreviewTree(plan: store.currentPlan())
                if store.hasCaptureOne && t.makes != "video" && !(t.makes == "choose" && store.medium == "video") {
                    Toggle("Make a Capture One catalog and set its Job Name", isOn: $store.makeCatalog)
                }
                if store.hasResolve && (t.makes == "video" || t.makes == "both" || (t.makes == "choose" && store.medium != "photo")) {
                    Toggle("Make a DaVinci Resolve project", isOn: $store.makeResolve)
                }
                HStack {
                    Button("Create folders") { store.create() }
                        .primaryAction()
                        .keyboardShortcut(.defaultAction)
                        .disabled(store.currentPlan() == nil)
                    Button("Copy Job Name") {
                        if let p = store.currentPlan() { let j = String(p.exportPrefix.dropLast()); store.copy(j); store.message = "Copied \(j) (paste into Capture One > Export > Job Name)" }
                    }.secondaryAction().disabled(store.currentPlan() == nil)
                }
                if !store.message.isEmpty { Text(store.message).font(.caption).foregroundStyle(.secondary) }
                if !store.catalogMessage.isEmpty { Text(store.catalogMessage).font(.caption).foregroundStyle(.secondary) }
                if !store.resolveMessage.isEmpty { Text(store.resolveMessage).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .onAppear { store.rollDate() }
    }
}

// MARK: - Menu bar

struct MenuView: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NewProjectForm()
            if let c = store.card {
                Divider()
                Button("Ingest card “\(c.name)” (\(store.cardSummary))…") {
                    store.page = .ingest; openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true)
                }
            }
            Divider()
            HStack {
                Button("Photography") { store.open(store.config.photoRoot) }
                Button("Videography") { store.open(store.config.videoRoot) }
                if FileManager.default.fileExists(atPath: Planner.expand("~/Pictures/Photography/Finals - All.savedSearch").path) {
                    Button("Finals") { store.open("~/Pictures/Photography/Finals - All.savedSearch") }
                }
            }
            HStack {
                Button("Open Slate window") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }.secondaryAction()
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14).frame(width: 380)
    }
}

// MARK: - Main window

enum Page: String, CaseIterable, Identifiable {
    case new = "New project", ingest = "Ingest card", layouts = "Layouts", recent = "Recent", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self { case .new: "plus.rectangle.on.folder"; case .ingest: "sdcard"; case .layouts: "square.grid.3x1.folder.badge.plus"
                      case .recent: "clock"; case .settings: "gearshape" }
    }
}

struct MainView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: $store.page) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            ScrollView {
                Group {
                    switch store.page {
                    case .new: NewProjectForm().frame(maxWidth: 520)
                    case .ingest: IngestView()
                    case .layouts: LayoutsEditor()
                    case .recent: RecentList()
                    case .settings: SettingsView()
                    }
                }.padding(24).frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

struct RecentList: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent").font(.title2.bold())
            if !store.catalogMessage.isEmpty { Text(store.catalogMessage).font(.caption).foregroundStyle(.secondary) }
            if !store.resolveMessage.isEmpty { Text(store.resolveMessage).font(.caption).foregroundStyle(.secondary) }
            if store.config.recent.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
            ForEach(store.config.recent) { r in
                HStack {
                    VStack(alignment: .leading) {
                        Text((r.path as NSString).lastPathComponent)
                        Text(r.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + " · " + r.typeName)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.hasCaptureOne && r.path.hasPrefix(Planner.expand(store.config.photoRoot).path + "/") {
                        Button("Capture One") { store.captureOne(URL(fileURLWithPath: r.path), importMedia: false) }.secondaryAction()
                    }
                    if store.hasResolve && r.path.hasPrefix(Planner.expand(store.config.videoRoot).path + "/") {
                        Button("Resolve") { store.resolve(URL(fileURLWithPath: r.path), .open) }.secondaryAction()
                        Button("Save .drp") { store.resolve(URL(fileURLWithPath: r.path), .drp) }.secondaryAction()
                        if !ResolveApp.micFiles(URL(fileURLWithPath: r.path)).isEmpty {
                            Button("Sync mic") { store.resolve(URL(fileURLWithPath: r.path), .sync) }.secondaryAction()
                                .help("Lines up the recordings in Media/Audio with the clips, by sound. Clips already in a timeline are left alone.")
                        }
                    }
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)]) }
                }
                Divider()
            }
            if !store.config.recent.isEmpty {
                Button("Clear this list") { store.config.recent = [] }   // list only, never touches folders
            }
        }
    }
}

struct LinesEditor: View {
    var title: String
    @Binding var lines: [String]
    @State private var text = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .frame(height: 170)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.2)))
            Text("One folder per line. Use / for subfolders.").font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { text = lines.joined(separator: "\n") }
        .onChange(of: text) {
            lines = text.split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }
}

struct LayoutsEditor: View {
    @EnvironmentObject var store: Store
    @State private var sel: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Layouts").font(.title2.bold())
            Text("These are the project types in the picker. Changes only affect new projects; nothing on disk is touched.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading) {
                    ForEach(store.config.types) { t in
                        Button { sel = t.id } label: {
                            Text(t.name).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.bordered).tint(sel == t.id ? .accentColor : .gray)
                    }
                    Button("Add type") {
                        let t = LayoutType(id: UUID().uuidString, name: "New type", makes: "photo", clientJob: false, monthOnly: false,
                                           photoFolders: Defaults.photo, videoFolders: Defaults.video, note: "")
                        store.config.types.append(t); sel = t.id
                    }
                }.frame(width: 160)
                if let i = store.config.types.firstIndex(where: { $0.id == sel }) {
                    editor(i).id(sel)
                } else {
                    Text("Pick a type on the left.").foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { if sel.isEmpty { sel = store.config.types.first?.id ?? "" } }
    }

    @ViewBuilder private func editor(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $store.config.types[i].name)
            Picker("Makes", selection: $store.config.types[i].makes) {
                Text("Photo folder").tag("photo"); Text("Video folder").tag("video")
                Text("Photo + video").tag("both"); Text("Ask each time").tag("choose")
            }
            Toggle("Client + Job fields (Client - Job)", isOn: $store.config.types[i].clientJob)
            Toggle("Folder starts YYYY-MM (long projects)", isOn: $store.config.types[i].monthOnly)
            TextField("Note", text: $store.config.types[i].note)
            HStack(alignment: .top, spacing: 16) {
                LinesEditor(title: "Photo folders", lines: $store.config.types[i].photoFolders)
                LinesEditor(title: "Video folders", lines: $store.config.types[i].videoFolders)
            }
            Button("Remove this type from the picker") {
                store.config.types.remove(at: i); sel = store.config.types.first?.id ?? ""
                if store.type == nil { store.typeID = store.config.types.first?.id ?? "" }
            }.disabled(store.config.types.count <= 1)
        }.frame(maxWidth: 560)
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Settings").font(.title2.bold())
            row("Photography folder", $store.config.photoRoot)
            row("Videography folder", $store.config.videoRoot)
            Text("Projects go in <folder>/<year>/YYYY-MM-DD Name/. Year folders are created when needed.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("Second copy").font(.headline)
            row("Folder on another drive", Binding(get: { store.config.backupRoot ?? "" }, set: { store.config.backupRoot = $0.isEmpty ? nil : $0 }))
            Text(backupNote).font(.caption).foregroundStyle(.secondary)
            Divider()
            PermissionsView()
            Divider()
            Button("Reset layouts to defaults") {
                store.config.types = Defaults.make().types
                if store.type == nil { store.typeID = store.config.types.first?.id ?? "" }
            }
            Text("Config file: ~/Library/Application Support/Slate/config.json").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: 560)
    }
    private var backupNote: String {
        switch store.backupState {
        case .off: "Pick a folder on an external drive and every import is also copied there, checked the same way."
        case .ready: "Connected. Imports are also copied here, in the same Photography and Videography folders."
        case .sameDrive: "This folder is on the same drive as your projects, so it won't help if that drive fails."
        case .missing: "Not connected right now. Imports still work, with one copy."
        case .onCard: "This folder is on the card itself. Pick another drive."
        }
    }
    private func row(_ label: String, _ b: Binding<String>) -> some View {
        HStack {
            TextField(label, text: b, prompt: Text(label))
            Button("Choose…") {
                let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                if p.runModal() == .OK, let u = p.url { b.wrappedValue = u.path }
            }
        }
    }
}

/// What macOS lets Slate do, with the button that fixes each one.
struct PermissionsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var notifier = Notifier.shared
    @State private var captureOne: Access = .unknown
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notifications").font(.headline)
            Toggle("Tell me when an import finishes", isOn: $store.notifyFinished)
            Toggle("Tell me when a card or mic is plugged in", isOn: $store.notifyCard)
            Text("Problems are always reported.").font(.caption).foregroundStyle(.secondary)
            Text("Permissions").font(.headline).padding(.top, 6)
            row("Notifications", notifier.access, unknown: "Checking…") {
                if notifier.access == .notAsked { notifier.ask() } else { SettingsPage.notifications() }
            }
            row("Memory cards and mics", store.cards.isEmpty ? .unknown : store.cardBlocked ? .off : .on,
                unknown: "Put a card in to check. macOS asks the first time.") { SettingsPage.files() }
            if store.hasCaptureOne {
                row("Control Capture One", captureOne, unknown: "Open Capture One to check") {
                    if captureOne == .notAsked { check(ask: true) } else { SettingsPage.automation() }
                }
            }
        }
        .onAppear { notifier.refresh(); check(ask: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check(ask: false) }
    }
    private func check(ask: Bool) {
        guard store.hasCaptureOne else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let a: Access
            switch CaptureOne.access(ask: ask) {
            case nil: a = .unknown
            case noErr: a = .on
            case OSStatus(errAEEventWouldRequireUserConsent): a = .notAsked
            default: a = .off
            }
            DispatchQueue.main.async { captureOne = a }
        }
    }
    private func row(_ name: String, _ a: Access, unknown: String, _ fix: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: a == .on ? "checkmark.circle.fill" : a == .off ? "xmark.circle.fill" : "questionmark.circle")
                .foregroundStyle(a == .on ? Color.green : a == .off ? .red : .secondary)
            Text(name)
            Text(a == .on ? "Allowed" : a == .off ? "Off" : a == .notAsked ? "Not asked yet" : unknown).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if a != .on { Button(a == .notAsked ? "Allow…" : "Open System Settings", action: fix).secondaryAction() }
        }
    }
}

// MARK: - Ingest

struct IngestView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ingest card").font(.title2.bold())
            Text("Copies a camera card into a project's Media folder and checks every file. The card is never changed.")
                .font(.caption).foregroundStyle(.secondary)

            if let u = store.unfinished, !store.running {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(u.message).font(.callout)
                    Spacer()
                    Button("Dismiss") { store.dismissUnfinished() }.secondaryAction()
                }
                .padding(10).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.12)))
            }

            if store.cards.isEmpty {
                Text("No camera card or mic found. Plug it in and it shows up here.").foregroundStyle(.secondary)
                Button("Look again") { store.refreshCards() }.secondaryAction()
            } else {
                HStack {
                    Picker("Card", selection: $store.cardPath) {
                        ForEach(store.cards) { Text($0.name + ($0.recorder ? "  🎙️" : "")).tag($0.path) }
                    }
                    .onChange(of: store.cardPath) { store.cardFiles = []; store.resetDays(); store.clearCheck(); store.scanCard() }
                    Button("Rescan") { store.scanCard() }.secondaryAction()
                    Button("Safe to format?") { store.startCheck() }.secondaryAction()
                        .disabled(store.running || store.scanning || store.cardFiles.isEmpty)
                        .help("Looks for every file on the card in all your projects and compares them by checksum. Takes about as long as an import. Changes nothing.")
                }
                if !store.checkTitle.isEmpty {
                    HStack(alignment: .top) {
                        Image(systemName: store.checkOK ? "checkmark.seal.fill" : "exclamationmark.triangle.fill").foregroundStyle(store.checkOK ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) { Text(store.checkTitle).fontWeight(.semibold); Text(store.checkBody).font(.callout).fixedSize(horizontal: false, vertical: true) }
                        Spacer(minLength: 0)
                    }
                    .padding(10).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill((store.checkOK ? Color.green : .orange).opacity(0.12)))
                }
                Text(store.scanning ? "Reading the card…" : store.cardSummary).font(.callout)
                if store.cardBlocked {
                    HStack {
                        Text("macOS isn't letting Slate read this card.").foregroundStyle(.orange)
                        Button("Open System Settings") { SettingsPage.files() }.secondaryAction()
                    }
                }
                dayPicker

                Divider()
                HStack {
                    Picker("Year", selection: $store.year) {
                        ForEach(Planner.years(config: store.config) + (Planner.years(config: store.config).contains(store.year) ? [] : [store.year]), id: \.self) { Text($0).tag($0) }
                    }.frame(width: 160)
                }
                if store.projects.isEmpty {
                    Text("No projects in \(store.year) yet. Make one on the New project page first.").foregroundStyle(.secondary)
                    Button("New project…") { store.page = .new }
                } else {
                    // Shows the project that will really be used, also before one is picked.
                    Picker("Project", selection: Binding(get: { store.project?.id ?? "" }, set: { store.projectID = $0 })) {
                        ForEach(store.projects) { p in
                            Text(p.name + (p.photo != nil ? "  📷" : "") + (p.video != nil ? "  🎬" : "")).tag(p.id)
                        }
                    }
                    if let p = store.project { destinationPickers(p) }
                    Toggle("Check every file with a checksum (recommended, a bit slower)", isOn: $store.verify)
                    secondCopyRow
                    Toggle("Eject the card when it finishes cleanly", isOn: $store.ejectAfter)
                    if store.hasCaptureOne, store.project?.photo != nil {
                        Toggle("Then open the Capture One catalog", isOn: $store.openAfterIngest)
                        if store.openAfterIngest {
                            Toggle("Also import every new photo (leave off to pick in Capture One's Import window)", isOn: $store.importAll)
                        }
                    }
                    if store.hasResolve, store.project?.video != nil {
                        Toggle("Then open the Resolve project and add the new clips", isOn: $store.resolveAfterIngest)
                        if store.resolveAfterIngest && (!store.audios.isEmpty || store.project?.video.map { !ResolveApp.micFiles($0).isEmpty } == true) {
                            Toggle("Also line up the mic audio with the clips, by sound", isOn: $store.syncMics)
                        }
                    }
                    HStack {
                        Button("Start ingest") { store.startIngest() }
                            .primaryAction()
                            .keyboardShortcut(.defaultAction)
                            .disabled(store.running || store.scanning || store.pickedFiles.isEmpty)
                        if store.running && !store.checking { Button("Stop") { store.cancelIngest() }.secondaryAction() }
                    }
                }
            }
            // Outside the card check: the result has to stay on screen after the card is ejected or pulled out.
            Group {
                if store.running {
                    HStack {
                        Text(store.phase).font(.callout)
                        if store.checking { Button("Stop") { store.cancelIngest() }.secondaryAction() }
                    }
                    ProgressView(value: Double(store.progress.bytesDone), total: Double(max(store.progress.bytesTotal, 1)))
                    Text("\(store.progress.filesDone) of \(store.progress.filesTotal) · \(store.progress.current)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !store.catalogMessage.isEmpty { Text(store.catalogMessage).font(.callout) }
                if !store.resolveMessage.isEmpty { Text(store.resolveMessage).font(.callout) }
                if !store.ingestMessage.isEmpty {
                    Text(store.ingestMessage).font(.callout)
                    if !store.lastDest.isEmpty {
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting(store.lastDest) }.secondaryAction()
                    }
                }
            }
        }
        .onAppear { store.refreshCards() }
    }

    @ViewBuilder private var secondCopyRow: some View {
        switch store.backupState {
        case .off:
            HStack {
                Text("One copy, on this Mac.").foregroundStyle(.secondary)
                Button("Set up a second copy…") { store.page = .settings }.secondaryAction()
            }
        case .ready(let u), .sameDrive(let u): Toggle("Also make a second copy on \(u.path.replacingOccurrences(of: "/Volumes/", with: ""))", isOn: $store.secondCopy)
        case .missing: Text("The second drive isn't connected: this import makes one copy.").foregroundStyle(.orange)
        case .onCard: Text("The second-copy folder is on this card. Pick another drive in Settings.").foregroundStyle(.orange)
        }
    }

    /// Only shown when the card holds more than one day.
    @ViewBuilder private var dayPicker: some View {
        let days = Ingest.days(store.cardFiles)
        if days.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                Text("This card has \(days.count) days on it. Untick the ones that belong to another project.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(days) { d in
                    Toggle("\(d.id)  ·  \(d.shots) files  ·  " + String(format: "%.1f GB", Double(d.bytes) / 1_000_000_000),
                           isOn: Binding(get: { !store.skippedDays.contains(d.id) },
                                         set: { if $0 { store.skippedDays.remove(d.id) } else { store.skippedDays.insert(d.id) } }))
                }
                HStack {
                    Button("All") { store.skippedDays = [] }.secondaryAction()
                    Button("Newest day only") { store.skippedDays = Set(days.dropFirst().map(\.id)) }.secondaryAction()
                }
            }
        }
    }

    @ViewBuilder private func destinationPickers(_ p: Project) -> some View {
        Text("Metadata stays with its clip or photo. Other camera files go in a _card folder.")
            .font(.caption).foregroundStyle(.secondary)
        if !store.audios.isEmpty {
            if p.video != nil {
                Text("\(store.audios.count) audio files go to Media / Audio.")
            } else {
                Text("\(store.audios.count) audio files won't be copied: this project has no video folder.").foregroundStyle(.orange)
            }
        }
        if !store.stills.isEmpty {
            if p.photo != nil {
                Picker("Photos go to Media /", selection: Binding(get: { store.photoFolder(p) }, set: { store.photoSub = $0 })) {
                    ForEach(Planner.mediaSubfolders(base: p.photo, medium: "photo"), id: \.self) { Text($0).tag($0) }
                }
            } else {
                Text("\(store.stills.count) photos won't be copied: this project has no photo folder.").foregroundStyle(.orange)
            }
        }
        if !store.videos.isEmpty {
            if p.video != nil {
                Picker("Videos go to Media /", selection: Binding(get: { store.videoFolder(p) }, set: { store.videoSub = $0 })) {
                    ForEach(Planner.mediaSubfolders(base: p.video, medium: "video"), id: \.self) { Text($0).tag($0) }
                }
            } else {
                Text("\(store.videos.count) videos won't be copied: this project has no video folder.").foregroundStyle(.orange)
            }
        }
    }
}
