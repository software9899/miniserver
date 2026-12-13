import Foundation
import Security

struct ReleaseManifest:Codable {
    let version:String
    let appPath:String
    var buildID:String? = nil
}
struct ResolvedRelease {
    let version:String
    let appURL:URL
    var buildID:String?
    var managedLaunch:Bool
}
enum ReleasePath {
    static func resolve(_ source:URL,verifySignature:Bool = true) throws -> ResolvedRelease {
        let fm = FileManager.default
        var app:URL
        var expected:String?
        var expectedBuild:String?
        if source.pathExtension == "app" { app = source }
        else {
            var directory:ObjCBool = false
            let manifestURL = fm.fileExists(atPath:source.path,isDirectory:&directory) && directory.boolValue ? source.appendingPathComponent("current.json") : source
            let manifest = try JSONDecoder().decode(ReleaseManifest.self,from:Data(contentsOf:manifestURL))
            let relative = manifest.appPath as NSString
            guard !relative.isAbsolutePath, !relative.pathComponents.contains(".."), manifest.appPath.hasSuffix(".app") else { throw HostingError("appPath ต้องเป็น path ของ .app ภายในโฟลเดอร์ release") }
            let root = manifestURL.deletingLastPathComponent().resolvingSymlinksInPath()
            app = root.appendingPathComponent(manifest.appPath).resolvingSymlinksInPath()
            guard app.path.hasPrefix(root.path+"/") else { throw HostingError("Path ของแอปอยู่นอกโฟลเดอร์ release") }
            expected = manifest.version
            expectedBuild = manifest.buildID
        }
        let infoURL = app.appendingPathComponent("Contents/Info.plist")
        guard let info = try PropertyListSerialization.propertyList(from:Data(contentsOf:infoURL),format:nil) as? [String:Any], info["CFBundleIdentifier"] as? String == "local.miniserve.app", let version = info["CFBundleShortVersionString"] as? String, info["CFBundleExecutable"] as? String == "MiniServe" else { throw HostingError("ไม่ใช่แอป MiniServe ที่รองรับ") }
        if let expectedBuild, info["MiniServeBuildID"] as? String != expectedBuild { throw HostingError("Build ID ไม่ตรงกับ manifest") }
        guard expected == nil || expected == version else { throw HostingError("เวอร์ชันใน current.json ไม่ตรงกับตัวแอป") }
        guard fm.isExecutableFile(atPath:app.appendingPathComponent("Contents/MacOS/MiniServe").path) else { throw HostingError("ไม่พบ executable ของ MiniServe") }
        if verifySignature {
            var code:SecStaticCode?
            guard SecStaticCodeCreateWithPath(app as CFURL,[],&code) == errSecSuccess, let code, SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSCheckAllArchitectures | kSecCSStrictValidate),nil) == errSecSuccess else { throw HostingError("ตรวจความสมบูรณ์ของลายเซ็นแอปไม่ผ่าน กรุณา build/download release ใหม่") }
        }
        return ResolvedRelease(version:version,appURL:app,buildID:info["MiniServeBuildID"] as? String,managedLaunch:info["MiniServeManagedLaunch"] as? Bool ?? false)
    }
}


enum LauncherBootstrap {
    /// Release root for a Launcher run from the repo: the nearest `patch/` with current.json
    /// in up to three parent folders (`app/mac/dist/Launcher.app` -> `patch/`), else the
    /// Launcher's own folder (older flat layout). Nil when none has current.json.
    static func workspaceReleaseRoot(launcherBundle:URL) -> URL? {
        let fm = FileManager.default
        let folder = launcherBundle.deletingLastPathComponent()
        var candidates:[URL] = []
        var ancestor = folder
        for _ in 0..<3 { ancestor = ancestor.deletingLastPathComponent(); candidates.append(ancestor.appendingPathComponent("patch")) }
        for candidate in candidates + [folder] where fm.fileExists(atPath:candidate.appendingPathComponent("current.json").path) {
            return candidate.standardizedFileURL
        }
        return nil
    }
    static func install(from bootstrap:URL,to destination:URL) throws {
        let source = try ReleasePath.resolve(bootstrap)
        let fm = FileManager.default
        let relative = "releases/" + (source.buildID ?? source.version) + "/MiniServe.app"
        guard !(relative as NSString).pathComponents.contains("..") else { throw HostingError("Invalid bootstrap path") }
        let target = destination.appendingPathComponent(relative)
        try fm.createDirectory(at:destination,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        if !fm.fileExists(atPath:target.path) {
            let stage = destination.appendingPathComponent(".install-"+UUID().uuidString)
            defer { try? fm.removeItem(at:stage) }
            try fm.createDirectory(at:stage,withIntermediateDirectories:true)
            let copied = stage.appendingPathComponent("MiniServe.app")
            try fm.copyItem(at:source.appURL,to:copied)
            _ = try ReleasePath.resolve(copied)
            try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.moveItem(at:copied,to:target)
        }
        let installed = try ReleasePath.resolve(target)
        guard installed.version == source.version, installed.buildID == source.buildID else { throw HostingError("Bootstrap target ไม่ตรงกับ build ที่กำลังติดตั้ง") }
        let pointer = ReleaseManifest(version:source.version,appPath:relative,buildID:source.buildID)
        try JSONEncoder().encode(pointer).write(to:destination.appendingPathComponent("current.json"),options:.atomic)
    }
}
