import Foundation

/// VS Code-style updates: the installed MiniServe.app checks patch/current.json and,
/// when the user agrees, hands over to apply-update.sh which swaps the app in place,
/// reopens it and rolls back if the new build does not confirm startup.
enum SelfUpdate {
    static var support:URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MiniServe/updater") }
    static var previousApp:URL { support.appendingPathComponent("previous/MiniServe.app") }
    static var currentBuild:String? { Bundle.main.object(forInfoDictionaryKey:"MiniServeBuildID") as? String }
    /// patch/ folder recorded at build time (empty or placeholder means updates are not configured).
    static var patchURL:URL? {
        guard let path = Bundle.main.object(forInfoDictionaryKey:"MiniServePatchPath") as? String, !path.isEmpty, !path.hasPrefix("__") else { return nil }
        return URL(fileURLWithPath:path)
    }
    static func blockedBuilds(in folder:URL = support) -> Set<String> {
        let text = (try? String(contentsOf:folder.appendingPathComponent("blocked-builds.txt"),encoding:.utf8)) ?? ""
        return Set(text.split(whereSeparator:\.isNewline).map(String.init))
    }
    /// Offer a build only if it differs from the running one and has not failed before.
    static func shouldOffer(candidate:String?,current:String?,blocked:Set<String>) -> Bool {
        guard let candidate, !candidate.isEmpty else { return false }
        return candidate != current && !blocked.contains(candidate)
    }
    static func available() -> ResolvedRelease? {
        guard let patch = patchURL, let release = try? ReleasePath.resolve(patch),
              release.appURL.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL,
              shouldOffer(candidate:release.buildID,current:currentBuild,blocked:blockedBuilds()) else { return nil }
        return release
    }
    /// The app replaces itself, so it must own its bundle and be able to write its folder.
    static var canReplaceSelf:Bool {
        let fm = FileManager.default, bundle = Bundle.main.bundleURL
        return fm.isWritableFile(atPath:bundle.path) && fm.isWritableFile(atPath:bundle.deletingLastPathComponent().path)
    }
    static var hasPrevious:Bool { FileManager.default.fileExists(atPath:previousApp.appendingPathComponent("Contents/Info.plist").path) }
    static var previousBuild:String? {
        (NSDictionary(contentsOf:previousApp.appendingPathComponent("Contents/Info.plist")) as? [String:Any])?["MiniServeBuildID"] as? String
    }
    /// Starts the updater; the caller must quit the app right after this returns.
    static func start(newApp:URL,build:String) throws {
        guard canReplaceSelf else { throw HostingError("แอปนี้ติดตั้งแบบที่อัปเดตตัวเองไม่ได้ กรุณาติดตั้ง MiniServe-Latest.pkg รุ่นใหม่หนึ่งครั้ง") }
        guard let bundled = Bundle.main.url(forResource:"apply-update",withExtension:"sh") else { throw HostingError("ไม่พบตัวอัปเดตในแอป") }
        let fm = FileManager.default
        try fm.createDirectory(at:support,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        // Run a copy: the bundle that holds the original is about to be moved.
        let script = support.appendingPathComponent("apply-update.sh")
        try? fm.removeItem(at:script)
        try fm.copyItem(at:bundled,to:script)
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/bin/bash")
        process.arguments = [script.path,String(getpid()),Bundle.main.bundleURL.path,newApp.path,support.path,build]
        try process.run()
    }
    /// Going back to the previous build also stops the current build from being offered again.
    static func startRollback() throws {
        guard hasPrevious, let previous = previousBuild else { throw HostingError("ยังไม่มีเวอร์ชันก่อนหน้า") }
        if let current = currentBuild {
            try FileManager.default.createDirectory(at:support,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let blocked = support.appendingPathComponent("blocked-builds.txt")
            let line = Data((current+"\n").utf8)
            if let handle = try? FileHandle(forWritingTo:blocked) { handle.seekToEndOfFile(); handle.write(line); try? handle.close() } else { try line.write(to:blocked) }
        }
        try start(newApp:previousApp,build:previous)
    }
}
