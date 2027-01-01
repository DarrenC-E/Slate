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
        MenuBarExtra("Slate", systemImage: "folder.badge.plus") {
            MenuView().environmentObject(store)
        }
        .menuBarExtraStyle(.window)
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
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = Self.store, store.running else { return .terminateNow }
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
    @Published var ingestMessage = ""
    @Published var lastDest: [URL] = []
    private let cancelFlag = CancelFlag()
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
            do { text = try ResolveApp.run(action, project: project) }
            catch let f as ResolveApp.Failure { text = f.message }
            catch { text = "Resolve: \(error.localizedDescription)" }
            DispatchQueue.main.async { self?.resolveMessage = text }
        }
    }

    /// Runs off the main thread: Capture One can take a few seconds to start.
    func captureOne(_ project: URL, importMedia: Bool) {
        catalogMessage = "Talking to Capture One…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text: String
            do { text = try CaptureOne.openOrCreate(project: project, importMedia: importMedia) }
            catch let f as CaptureOne.Failure { text = f.message }
            catch { text = "Capture One: \(error.localizedDescription)" }
            DispatchQueue.main.async { self?.catalogMessage = text }
        }
    }

    init() {
        let c = Persistence.load()
        config = c
        typeID = c.types.first?.id ?? ""
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refreshCards() }
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.rollDate() }
        AppDelegate.store = self
        refreshCards()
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
        if !cards.contains(where: { $0.path == cardPath }) { cardPath = cards.first?.path ?? ""; cardFiles = []; skippedDays = [] }
        if cardPath.isEmpty || cardFiles.isEmpty { scanCard() }
    }

    func scanCard() {
        let path = cardPath
        scanID += 1; let id = scanID
        guard !path.isEmpty else { cardFiles = []; scanning = false; return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let files = Ingest.scan(cardPath: path)
            DispatchQueue.main.async { guard let self, self.scanID == id else { return }; self.cardFiles = files; self.scanning = false }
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
        catalogMessage = ""; resolveMessage = ""
        running = true; ingestMessage = ""; progress = IngestProgress(); cancelFlag.reset()
        // Keeps the Mac from falling asleep halfway through a long copy.
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Copying a camera card")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var last = Date.distantPast
            let r = Ingest.run(files: files, options: opts, progress: { pr in
                if Date().timeIntervalSince(last) > 0.1 { last = Date(); DispatchQueue.main.async { self.progress = pr } }
            }, cancelled: { self.cancelFlag.value })
            Ingest.appendLog(result: r, cardName: name, verified: verified)
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(awake)
                self.running = false; self.lastDest = r.destinations
                if self.quitWhenStopped { NSApp.reply(toApplicationShouldTerminate: true); return }
                let gb = String(format: "%.1f GB", Double(r.bytes) / 1_000_000_000)
                var m = r.cancelled ? "Stopped. " : ""
                m += "Copied \(r.copied) files (\(gb))\(verified ? ", checksum verified" : "")."
                if r.infoCopied > 0 { m += " \(r.infoCopied) of those are metadata files." }
                m += " \(r.skipped) were already there, \(r.conflicts) kept aside as conflicts, \(r.failed.count) failed."
                if r.unrouted > 0 { m += " \(r.unrouted) files were not copied (this project has no folder for them)." }
                if !r.failed.isEmpty { m += "\n" + r.failed.prefix(5).joined(separator: "\n") }
                if leftOnCard > 0 { m += " \(leftOnCard) files from unticked days were not copied here: don't format the card until those are safe too." }
                m += "\nThe card was not changed."
                self.ingestMessage = m
                if let catalogProject, !r.cancelled, r.failed.isEmpty, r.copied + r.skipped > 0 {
                    self.captureOne(catalogProject, importMedia: importEverything)
                }
                if let resolveProject, !r.cancelled, r.failed.isEmpty, r.copied + r.skipped > 0 {
                    self.resolve(resolveProject, .importMedia)
                }
                if eject && !r.cancelled && r.failed.isEmpty && r.unrouted == 0 && leftOnCard == 0 {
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
            Button("Reset layouts to defaults") {
                store.config.types = Defaults.make().types
                if store.type == nil { store.typeID = store.config.types.first?.id ?? "" }
            }
            Text("Config file: ~/Library/Application Support/Slate/config.json").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: 560)
    }
    private func row(_ label: String, _ b: Binding<String>) -> some View {
        HStack {
            TextField(label, text: b)
            Button("Choose…") {
                let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                if p.runModal() == .OK, let u = p.url { b.wrappedValue = u.path }
            }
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

            if store.cards.isEmpty {
                Text("No camera card found. Put the card in and it shows up here.").foregroundStyle(.secondary)
                Button("Look again") { store.refreshCards() }.secondaryAction()
            } else {
                HStack {
                    Picker("Card", selection: $store.cardPath) {
                        ForEach(store.cards) { Text($0.name).tag($0.path) }
                    }
                    .onChange(of: store.cardPath) { store.cardFiles = []; store.skippedDays = []; store.scanCard() }
                    Button("Rescan") { store.scanCard() }.secondaryAction()
                }
                Text(store.scanning ? "Reading the card…" : store.cardSummary).font(.callout)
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
                    Toggle("Eject the card when it finishes cleanly", isOn: $store.ejectAfter)
                    if store.hasCaptureOne, store.project?.photo != nil {
                        Toggle("Then open the Capture One catalog", isOn: $store.openAfterIngest)
                        if store.openAfterIngest {
                            Toggle("Also import every new photo (leave off to pick in Capture One's Import window)", isOn: $store.importAll)
                        }
                    }
                    if store.hasResolve, store.project?.video != nil {
                        Toggle("Then open the Resolve project and add the new clips", isOn: $store.resolveAfterIngest)
                    }
                    HStack {
                        Button("Start ingest") { store.startIngest() }
                            .primaryAction()
                            .keyboardShortcut(.defaultAction)
                            .disabled(store.running || store.scanning || store.pickedFiles.isEmpty)
                        if store.running { Button("Stop") { store.cancelIngest() }.secondaryAction() }
                    }
                }
            }
            // Outside the card check: the result has to stay on screen after the card is ejected or pulled out.
            Group {
                if store.running {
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
