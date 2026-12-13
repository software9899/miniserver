import Foundation

@main enum ReleaseTests {
    static var count = 0
    static func check(_ name:String,_ body:() throws -> Bool) throws {
        guard try body() else { throw HostingError("FAIL: " + name) }
        count += 1; print("PASS: " + name)
    }
    static func rejects(_ body:() throws -> Void) -> Bool { do { try body(); return false } catch { return true } }
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("miniserve-release-tests-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let app = root.appendingPathComponent("releases/0.3.1/MiniServe.app")
        try fm.createDirectory(at:app.appendingPathComponent("Contents/MacOS"),withIntermediateDirectories:true)
        let info:[String:Any] = ["CFBundleIdentifier":"local.miniserve.app","CFBundleShortVersionString":"0.3.1","CFBundleExecutable":"MiniServe"]
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:app.appendingPathComponent("Contents/Info.plist"))
        let executable = app.appendingPathComponent("Contents/MacOS/MiniServe")
        try Data("test-only".utf8).write(to:executable); try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
        let manifest = root.appendingPathComponent("current.json")
        func publish(_ version:String = "0.3.1",_ path:String = "releases/0.3.1/MiniServe.app") throws { try JSONEncoder().encode(ReleaseManifest(version:version,appPath:path)).write(to:manifest,options:.atomic) }
        try publish()
        try check("directory resolves current version") { try ReleasePath.resolve(root,verifySignature:false).version == "0.3.1" }
        try check("manifest file resolves application path") { try ReleasePath.resolve(manifest,verifySignature:false).appURL.path == app.resolvingSymlinksInPath().path }
        try check("direct app path works") { try ReleasePath.resolve(app,verifySignature:false).version == "0.3.1" }
        try check("unsigned executable rejected") { rejects { _ = try ReleasePath.resolve(root) } }
        try publish("9.9.9")
        try check("version mismatch rejected") { rejects { _ = try ReleasePath.resolve(root,verifySignature:false) } }
        try publish("0.3.1","../Outside.app")
        try check("parent traversal rejected") { rejects { _ = try ReleasePath.resolve(root,verifySignature:false) } }
        try publish("0.3.1","/Applications/MiniServe.app")
        try check("absolute manifest path rejected") { rejects { _ = try ReleasePath.resolve(root,verifySignature:false) } }
        try publish()
        try fm.removeItem(at:executable)
        try check("incomplete release rejected") { rejects { _ = try ReleasePath.resolve(root,verifySignature:false) } }
        try check("update offered for a different build") { SelfUpdate.shouldOffer(candidate:"0.8.0-b",current:"0.8.0-a",blocked:[]) }
        try check("no update for the running build") { !SelfUpdate.shouldOffer(candidate:"0.8.0-a",current:"0.8.0-a",blocked:[]) }
        try check("failed build is not offered again") { !SelfUpdate.shouldOffer(candidate:"0.8.0-b",current:"0.8.0-a",blocked:["0.8.0-b"]) }
        try check("missing build id is not offered") { !SelfUpdate.shouldOffer(candidate:nil,current:"0.8.0-a",blocked:[]) }
        try fm.createDirectory(at:root.appendingPathComponent("updater"),withIntermediateDirectories:true)
        try Data("0.8.0-x\n0.8.0-y\n".utf8).write(to:root.appendingPathComponent("updater/blocked-builds.txt"))
        try check("blocked builds file is read line by line") { SelfUpdate.blockedBuilds(in:root.appendingPathComponent("updater")) == ["0.8.0-x","0.8.0-y"] }
        let layout = root.appendingPathComponent("layout")
        let installDir = layout.appendingPathComponent("app/mac"), patchDir = layout.appendingPathComponent("patch")
        let launcher = installDir.appendingPathComponent("MiniServe Launcher.app")
        try fm.createDirectory(at:launcher,withIntermediateDirectories:true)
        try check("launcher without patch folder finds nothing") { LauncherBootstrap.workspaceReleaseRoot(launcherBundle:launcher) == nil }
        try fm.createDirectory(at:installDir,withIntermediateDirectories:true)
        try Data("{}".utf8).write(to:installDir.appendingPathComponent("current.json"))
        try check("flat layout still uses current.json beside Launcher") { LauncherBootstrap.workspaceReleaseRoot(launcherBundle:launcher)?.path == installDir.standardizedFileURL.path }
        try fm.createDirectory(at:patchDir,withIntermediateDirectories:true)
        try Data("{}".utf8).write(to:patchDir.appendingPathComponent("current.json"))
        try check("app/mac launcher finds top-level patch folder") { LauncherBootstrap.workspaceReleaseRoot(launcherBundle:launcher)?.path == patchDir.standardizedFileURL.path }
        if CommandLine.arguments.count > 1 {
            let real = URL(fileURLWithPath:CommandLine.arguments[1])
            try check("real signed release resolves") { try !ReleasePath.resolve(real).version.isEmpty }
            let verified = try ReleasePath.resolve(real)
            let bootstrap = root.appendingPathComponent("bootstrap")
            let bundled = bootstrap.appendingPathComponent("releases/bundled/MiniServe.app")
            try fm.createDirectory(at:bundled.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.copyItem(at:verified.appURL,to:bundled)
            let initial = ReleaseManifest(version:verified.version,appPath:"releases/bundled/MiniServe.app",buildID:verified.buildID)
            try JSONEncoder().encode(initial).write(to:bootstrap.appendingPathComponent("current.json"))
            let installed = root.appendingPathComponent("user-updates")
            try LauncherBootstrap.install(from:bootstrap,to:installed)
            try check("bootstrap installs a complete signed release") { try ReleasePath.resolve(installed).buildID == verified.buildID }
            try check("bootstrap pointer targets user storage") { try ReleasePath.resolve(installed).appURL.path.hasPrefix(installed.resolvingSymlinksInPath().path+"/") }
            try LauncherBootstrap.install(from:bootstrap,to:installed)
            try check("bootstrap repeated install preserves valid release") { try ReleasePath.resolve(installed).version == verified.version }
            let previousPointer = try Data(contentsOf:installed.appendingPathComponent("current.json"))
            try Data("invalid manifest".utf8).write(to:bootstrap.appendingPathComponent("current.json"))
            try check("failed bootstrap leaves previous pointer untouched") { rejects { try LauncherBootstrap.install(from:bootstrap,to:installed) } && (try? Data(contentsOf:installed.appendingPathComponent("current.json"))) == previousPointer }

        }
        print("\(count) release path tests passed")
    }
}
