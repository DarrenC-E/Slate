// DaVinci Resolve Studio automation through its scripting API, run with Resolve's own `fuscript` (no Python needed).
// SAFETY: an existing project is only loaded. Nothing is deleted or replaced, and clips are referenced, never moved.
import Foundation

enum ResolveApp {
    static let app = "/Applications/DaVinci Resolve/DaVinci Resolve.app"
    static let fuscript = app + "/Contents/Libraries/Fusion/fuscript"
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: fuscript) }

    enum Action: String { case open, importMedia = "import", drp, sync }   // sync = import + line up mic audio
    struct Failure: Error { var message: String }

    static func year(of project: URL) -> String { project.deletingLastPathComponent().lastPathComponent }

    /// One line per bin / file under Media: "bin<TAB>path" (path empty = just make the bin).
    static func manifest(for project: URL) -> String {
        let fm = FileManager.default
        let media = project.appendingPathComponent("Media")
        var lines: [String] = []
        let bins = ((try? fm.contentsOfDirectory(atPath: media.path)) ?? []).sorted()
        for bin in bins where !bin.hasPrefix(".") {
            var isDir: ObjCBool = false
            let dir = media.appendingPathComponent(bin)
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            lines.append("\(bin)\t")
            for f in clips(in: dir) { lines.append("\(bin)\t\(f.path)") }
        }
        return lines.joined(separator: "\n")
    }
    /// Everything that finds files for Resolve goes through here, so one file always has one spelling of its path.
    private static func clips(in dir: URL) -> [URL] {
        let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? []
        return all.filter { wanted.contains($0.pathExtension.lowercased()) && !$0.path.contains("/_card/") }.sorted { $0.path < $1.path }
    }
    static let wanted: Set<String> = ["mp4", "mov", "mts", "m2ts", "mxf", "avi", "braw", "wav", "mp3", "aif", "aiff", "m4a", "png", "jpg", "jpeg"]

    /// Mic recordings in Media/Audio. Edited versions often sit next to them, so files named by the mic itself win.
    static func micFiles(_ project: URL) -> [String] {
        let all = clips(in: project.appendingPathComponent("Media/Audio")).filter { $0.pathExtension.lowercased() == "wav" }
        let raw = all.filter { let n = $0.lastPathComponent.uppercased(); return n.hasPrefix("DJI_") || n.hasPrefix("TX") }
        return (raw.isEmpty ? all : raw).map(\.path)
    }

    /// A .drp name in Saves/ that doesn't exist yet (never overwrite an earlier copy).
    static func drpURL(for project: URL, date: Date = Date()) -> URL {
        let saves = project.appendingPathComponent("Saves")
        let base = project.lastPathComponent
        var u = saves.appendingPathComponent(base + ".drp")
        if FileManager.default.fileExists(atPath: u.path) {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
            u = saves.appendingPathComponent("\(base) \(f.string(from: date)).drp")
        }
        return u
    }

    static func run(_ action: Action, project: URL, startIfNeeded: Bool = true) throws -> String {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("slate-resolve-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }   // our own temp folder: the script and file list
        let lua = work.appendingPathComponent("slate.lua"), list = work.appendingPathComponent("media.tsv")
        let mics = work.appendingPathComponent("mics.txt")
        try script.write(to: lua, atomically: true, encoding: .utf8)
        try (action == .importMedia || action == .sync ? manifest(for: project) : "").write(to: list, atomically: true, encoding: .utf8)
        try (action == .sync ? micFiles(project).joined(separator: "\n") : "").write(to: mics, atomically: true, encoding: .utf8)
        if action != .drp { try fm.createDirectory(at: project.appendingPathComponent("Exports"), withIntermediateDirectories: true) }
        try fm.createDirectory(at: project.appendingPathComponent("Saves"), withIntermediateDirectories: true)

        var env = ProcessInfo.processInfo.environment
        env["SLATE_ACTION"] = action.rawValue
        env["SLATE_NAME"] = project.lastPathComponent
        env["SLATE_YEAR"] = year(of: project)
        env["SLATE_DIR"] = project.path
        env["SLATE_MANIFEST"] = list.path
        env["SLATE_MICS"] = mics.path
        env["SLATE_DRP"] = drpURL(for: project).path

        var started = false
        for _ in 0..<60 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: fuscript)
            p.arguments = ["-l", "lua", lua.path]
            p.environment = env
            let out = Pipe(); p.standardOutput = out; p.standardError = out
            try p.run()
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            p.waitUntilExit()
            if let ok = line(text, "SLATE_OK") { return ok }
            let err = line(text, "SLATE_ERR")
            if let err, err != "NOT_RUNNING" { throw Failure(message: "Resolve: \(err)") }
            if err == nil { throw Failure(message: "Resolve: \(text.suffix(300))") }
            if !startIfNeeded { break }
            if !started {
                let o = Process(); o.executableURL = URL(fileURLWithPath: "/usr/bin/open"); o.arguments = [app]; try o.run(); started = true
            }
            Thread.sleep(forTimeInterval: 2)
        }
        throw Failure(message: "Resolve didn't answer. It needs DaVinci Resolve Studio with Preferences > System > General > External scripting using: Local.")
    }

    private static func line(_ text: String, _ tag: String) -> String? {
        text.split(separator: "\n").first { $0.hasPrefix(tag + "\t") }.map { String($0.dropFirst(tag.count + 1)) }
    }

    static let script = #"""
    local env = os.getenv
    local action, name, year, dir = env("SLATE_ACTION"), env("SLATE_NAME"), env("SLATE_YEAR"), env("SLATE_DIR")
    local function fail(m) print("SLATE_ERR\t" .. m) os.exit(1) end
    local r = (Resolve and Resolve()) or (bmd and bmd.scriptapp("Resolve"))
    if not r then fail("NOT_RUNNING") end
    local pm = r:GetProjectManager()
    if not pm then fail("NOT_RUNNING") end
    local cur = pm:GetCurrentProject()
    if cur and cur:IsRenderingInProgress() then fail("it is rendering. Try again when that finishes.") end
    local function has(list, n) for _, v in pairs(list or {}) do if v == n then return true end end return false end

    -- Find the project: top level first (where you made things by hand), then the year folder.
    pm:GotoRootFolder()
    local found = has(pm:GetProjectListInCurrentFolder(), name)
    if not found and has(pm:GetFolderListInCurrentFolder(), year) then
      pm:OpenFolder(year)
      found = has(pm:GetProjectListInCurrentFolder(), name)
    end

    if action == "drp" then
      if not found then fail("there is no project called " .. name .. " yet.") end
      if cur and cur:GetName() == name then pm:SaveProject() end
      if not pm:ExportProject(name, env("SLATE_DRP")) then fail("could not save the .drp copy.") end
      print("SLATE_OK\tSaved a project copy to Saves/.") os.exit(0)
    end

    local project, made = nil, false
    if cur and cur:GetName() == name then
      project = cur
    else
      if cur and cur:GetName() ~= "Untitled Project" then pm:SaveProject() end
      if found then
        project = pm:LoadProject(name)
      else
        pm:GotoRootFolder()
        if not has(pm:GetFolderListInCurrentFolder(), year) then pm:CreateFolder(year) end
        if not pm:OpenFolder(year) then fail("could not open the " .. year .. " folder.") end
        project = pm:CreateProject(name)
        made = true
      end
    end
    if not project then fail("could not open the project.") end
    if made then project:SetRenderSettings({ TargetDir = dir .. "/Exports" }) end

    local added, rates = 0, {}
    if action == "import" or action == "sync" then
      local mp = project:GetMediaPool()
      local root = mp:GetRootFolder()
      local have = {}
      local function walk(folder)
        for _, c in ipairs(folder:GetClipList() or {}) do have[c:GetClipProperty("File Path")] = true end
        for _, s in ipairs(folder:GetSubFolderList() or {}) do walk(s) end
      end
      walk(root)
      local order, wanted = {}, {}
      for row in io.lines(env("SLATE_MANIFEST")) do
        local bin, path = row:match("^([^\t]*)\t(.*)$")
        if bin then
          if not wanted[bin] then wanted[bin] = {} table.insert(order, bin) end
          if path ~= "" and not have[path] then table.insert(wanted[bin], path) end
        end
      end
      for _, bin in ipairs(order) do
        local target = nil
        for _, s in ipairs(root:GetSubFolderList() or {}) do if s:GetName() == bin then target = s end end
        target = target or mp:AddSubFolder(root, bin)
        if target and #wanted[bin] > 0 then
          mp:SetCurrentFolder(target)
          for _, clip in ipairs(mp:ImportMedia(wanted[bin]) or {}) do
            added = added + 1
            local kind, fps = clip:GetClipProperty("Type") or "", tonumber(clip:GetClipProperty("FPS"))
            if fps and kind:find("Video") then rates[string.format("%g", fps)] = true end
          end
        end
      end
      mp:SetCurrentFolder(root)
    end

    -- Line up mic recordings with the clips by sound. Camera sound stays as extra channels.
    -- Clips that are already in a timeline are left alone, so an edit in progress never changes.
    local synced = ""
    if action == "sync" then
      local isMic, mics, clips, used = {}, {}, {}, 0
      for path in io.lines(env("SLATE_MICS")) do isMic[path] = true end
      local mp = project:GetMediaPool()
      local function collect(folder)
        for _, c in ipairs(folder:GetClipList() or {}) do
          local kind = c:GetClipProperty("Type") or ""
          if isMic[c:GetClipProperty("File Path")] then
            table.insert(mics, c)
          elseif kind:find("Video") and kind:find("Audio") and (c:GetClipProperty("Synced Audio") or "") == "" then
            if (tonumber(c:GetClipProperty("Usage")) or 0) > 0 then used = used + 1 else table.insert(clips, c) end
          end
        end
        for _, s in ipairs(folder:GetSubFolderList() or {}) do collect(s) end
      end
      collect(mp:GetRootFolder())
      local left = used > 0 and (" " .. used .. " clip(s) already in a timeline were left alone.") or ""
      if #mics == 0 then synced = " No mic recordings found in Media/Audio."
      elseif #clips == 0 then synced = " No clips to line up." .. left
      else
        local all = {}
        for _, c in ipairs(clips) do table.insert(all, c) end
        for _, c in ipairs(mics) do table.insert(all, c) end
        local worked = mp:AutoSyncAudio(all, {
          [r.AUDIO_SYNC_MODE] = r.AUDIO_SYNC_WAVEFORM,
          [r.AUDIO_SYNC_CHANNEL_NUMBER] = r.AUDIO_SYNC_CHANNEL_AUTOMATIC,
          [r.AUDIO_SYNC_RETAIN_EMBEDDED_AUDIO] = true,
          [r.AUDIO_SYNC_RETAIN_VIDEO_METADATA] = true,
        })
        local n = 0
        for _, c in ipairs(clips) do if (c:GetClipProperty("Synced Audio") or "") ~= "" then n = n + 1 end end
        if n > 0 then synced = " Mic audio lined up with " .. n .. " of " .. #clips .. " clip(s), camera sound kept." .. left
        else synced = " Mic audio didn't match any clip by sound" .. (worked and "." or " (Resolve could not sync them).") .. left end
      end
    end
    pm:SaveProject()

    local msg = made and ("Resolve project made in the " .. year .. " folder, renders set to Exports/.") or "Opened the project in Resolve."
    if action == "import" or action == "sync" then
      msg = msg .. " Added " .. added .. " new clip(s)."
      local list, projectRate = {}, tonumber(project:GetSetting("timelineFrameRate"))
      local differs = false
      for k in pairs(rates) do table.insert(list, k) if projectRate and math.abs(tonumber(k) - projectRate) > 0.01 then differs = true end end
      if differs and project:GetTimelineCount() == 0 then
        msg = msg .. " Footage is " .. table.concat(list, "/") .. " fps but the project is " .. projectRate .. ": set it before your first timeline."
      end
    end
    print("SLATE_OK\t" .. msg .. synced)
    """#
}
