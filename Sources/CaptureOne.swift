// Capture One automation through its AppleScript dictionary (no clicking).
// Values are passed as script arguments, never pasted into the script text.
// SAFETY: an existing catalog is only opened. A new one is made only when Saves/ has none.
import Foundation
import CoreServices

enum CaptureOne {
    static var isInstalled: Bool {
        ["/Applications/Capture One.app", NSHomeDirectory() + "/Applications/Capture One.app"]
            .contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// May Slate control Capture One? nil = can't tell, because macOS only answers while it is running.
    /// With `ask`, macOS shows its question if it hasn't yet; that waits for the answer, so call it off the main thread.
    static func access(ask: Bool) -> OSStatus? {
        guard let path = ["/Applications/Capture One.app", NSHomeDirectory() + "/Applications/Capture One.app"]
            .first(where: { FileManager.default.fileExists(atPath: $0) }), let id = Bundle(path: path)?.bundleIdentifier else { return nil }
        var target = AEAddressDesc()
        let made = id.withCString { AECreateDesc(typeApplicationBundleID, $0, id.utf8.count, &target) }
        guard made == noErr else { return nil }
        defer { AEDisposeDesc(&target) }
        let s = AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, ask)
        return s == OSStatus(procNotFound) ? nil : s
    }

    /// The project's catalog: the one already in Saves/ (preferring the folder's name), else where a new one goes.
    static func catalog(for project: URL) -> (url: URL, exists: Bool) {
        let saves = project.appendingPathComponent("Saves")
        let wanted = project.lastPathComponent + ".cocatalog"
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: saves.path)) ?? [])
            .filter { $0.hasSuffix(".cocatalog") && !$0.hasPrefix(".") }.sorted()
        if let name = found.contains(wanted) ? wanted : found.first {
            return (saves.appendingPathComponent(name), true)
        }
        return (saves.appendingPathComponent(wanted), false)
    }

    static func jobName(for project: URL) -> String {
        String(Naming.exportPrefix(folderName: project.lastPathComponent).dropLast())
    }

    struct Failure: Error { var message: String }

    /// Create (or open) the project's catalog. New ones get output = project folder (so exports land in Exports/),
    /// the Job Name, and import set to "add in place". `importMedia` also imports everything new in Media/.
    static func openOrCreate(project: URL, importMedia: Bool) throws -> String {
        let cat = catalog(for: project)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Saves"), withIntermediateDirectories: true)
        let name = cat.url.deletingPathExtension().lastPathComponent
        let media = importMedia ? project.appendingPathComponent("Media").path : ""
        try run(script, [cat.exists ? "open" : "make", name, cat.url.path,
                         cat.url.deletingLastPathComponent().path, project.path, jobName(for: project), media])
        var msg = cat.exists ? "Opened the catalog in Capture One." : "Capture One catalog made, Job Name set to \(jobName(for: project))."
        if importMedia { msg += " New photos from Media are importing." }
        return msg
    }

    private static let script = """
    on run argv
        set {sAction, sName, sCatPath, sSaves, sOutDir, sJob, sMedia} to argv
        set sCatFile to POSIX file sCatPath
        set sOutFile to POSIX file sOutDir
        set sWasRunning to application "Capture One" is running
        tell application "Capture One"
            activate
            if not sWasRunning then delay 8
            if sAction is "make" then
                make new document with properties {kind:catalog, name:sName, path:sSaves}
            else
                open sCatFile
            end if
            set sReady to false
            repeat 45 times
                try
                    if (name of current document) is sName then set sReady to true
                end try
                if sReady then exit repeat
                delay 1
            end repeat
            if not sReady then error "Capture One did not open the catalog."
            set d to current document
            if sAction is "make" then set output of d to sOutFile
            -- Capture One carries the last Job Name into a new catalog, so a new one is always set.
            if sAction is "make" or (output job name token of d) is "" then set output job name token of d to sJob
            if sAction is "make" or sMedia is not "" then
                set destination type of import settings of d to current location
                set exclude duplicates of import settings of d to true
                set include subfolders of import settings of d to true
            end if
            if sMedia is not "" then import d source sMedia
        end tell
    end run
    """

    static func run(_ source: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-"] + args
        let input = Pipe(), errors = Pipe()
        p.standardInput = input; p.standardError = errors; p.standardOutput = Pipe()
        try p.run()
        input.fileHandleForWriting.write(Data(source.utf8))
        try input.fileHandleForWriting.close()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let text = String(data: err, encoding: .utf8) ?? "unknown error"
            if text.contains("-1743") {
                throw Failure(message: "Allow Slate to control Capture One: System Settings > Privacy & Security > Automation.")
            }
            throw Failure(message: "Capture One: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}
