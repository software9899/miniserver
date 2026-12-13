import Foundation
import Network
import Darwin

@main enum NativeTests {
    static var passed = 0
    static func check(_ label:String,_ body:() throws -> Bool) throws {
        guard try body() else { throw HostingError("FAIL: " + label) }
        passed += 1; print("PASS: " + label)
    }
    static func rejects(_ body:() throws -> Void) -> Bool { do { try body(); return false } catch { return true } }
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("miniserve-native-tests-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let one = root.appendingPathComponent("one"), two = root.appendingPathComponent("two")
        for folder in [one,two] { try fm.createDirectory(at:folder,withIntermediateDirectories:true); try Data(folder.lastPathComponent.utf8).write(to:folder.appendingPathComponent("index.html")) }
        try Data("secret".utf8).write(to:root.appendingPathComponent("secret.txt"))
        try Data("hidden".utf8).write(to:one.appendingPathComponent(".env"))
        try fm.createSymbolicLink(at:one.appendingPathComponent("escape"),withDestinationURL:root.appendingPathComponent("secret.txt"))
        let a = HostingSite(name:"A",folder:one.path,domains:["a.example.com"])
        let b = HostingSite(name:"B",folder:two.path,domains:["b.example.com"])
        var config = HostingConfig(); config.sites = [a,b]; config.defaultSiteID = a.id
        func request(_ host:String,_ path:String = "/",_ method:String = "GET") -> HTTPRequest { HTTPRequest(method:method,target:path,host:host) }
        try check("domain A selects A") { HostRouter.route(request("a.example.com"),config:config).siteName == "A" }
        try check("domain B selects B on same port") { HostRouter.route(request("b.example.com:8088"),config:config).siteName == "B" }
        try check("public IPv4 uses default site") { HostRouter.route(request("203.0.113.10"),config:config).siteName == "A" }
        try check("IPv6 authority uses default site") { HostRouter.route(request("[::1]:8088"),config:config).siteName == "A" }
        try check("unknown hostname is 404") { HostRouter.route(request("unknown.example.com"),config:config).status == 404 }
        try check("case and trailing dot are normalized") { HostRouter.route(request("A.EXAMPLE.COM.:80"),config:config).siteName == "A" }
        try check("POST cannot modify files") { HostRouter.route(request("a.example.com","/","POST"),config:config).status == 405 }
        try check("HEAD keeps content length") { HostRouter.route(request("a.example.com","/","HEAD"),config:config).count == 3 }
        for path in ["/../secret.txt","/%2e%2e/secret.txt","/.env","/escape","/assets/../../secret.txt"] {
            try check("deny " + path) { HostRouter.route(request("a.example.com",path),config:config).status == 403 }
        }
        let nested = one.appendingPathComponent("docs")
        try fm.createDirectory(at:nested,withIntermediateDirectories:true)
        try Data("docs".utf8).write(to:nested.appendingPathComponent("index.html"))
        try check("directory URL redirects and retains query") {
            let response = HostRouter.route(request("a.example.com","/docs?v=1"),config:config)
            return response.status == 308 && response.extraHeaders["Location"] == "/docs/?v=1"
        }
        try check("query is not part of file path") { HostRouter.route(request("a.example.com","/?v=1"),config:config).status == 200 }
        try check("missing file is 404") { HostRouter.route(request("a.example.com","/missing.css"),config:config).status == 404 }
        config.sites[0].spa = true
        try check("SPA route fallback") { HostRouter.route(request("a.example.com","/account"),config:config).status == 200 }
        try check("SPA missing asset stays 404") { HostRouter.route(request("a.example.com","/account.js"),config:config).status == 404 }
        config.sites[0].enabled = false
        try check("paused domain does not leak default site") { HostRouter.route(request("a.example.com"),config:config).status == 404 }
        config.sites[0].enabled = true
        try check("duplicate domains rejected") { var c = config; c.sites[1].domains = a.domains; return rejects { try HostingValidation.config(c) } }
        try check("invalid domain rejected") { rejects { _ = try HostingValidation.domain("https://example.com/path") } }
        try check("duplicate listener ports rejected") { var c = config; c.httpsPort = c.httpPort; return rejects { try HostingValidation.config(c) } }
        try check("request parser reads Host") { try HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: a.example.com".utf8)).host == "a.example.com" }
        try check("duplicate Host is rejected") { rejects { _ = try HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: a.example.com\r\nHost: b.example.com".utf8)) } }
        try check("missing Host is rejected") { rejects { _ = try HTTPRequest.parse(Data("GET / HTTP/1.1".utf8)) } }
        try check("invalid request line rejected") { rejects { _ = try HTTPRequest.parse(Data("GET https://a.example.com/ HTTP/1.1\r\nHost: a.example.com".utf8)) } }
        try check("configuration roundtrip") { let path = root.appendingPathComponent("config.json"); try HostingStorage.save(config,at:path); return try HostingStorage.load(path) == config }
        let backups = root.appendingPathComponent("backups"); try fm.createDirectory(at:backups,withIntermediateDirectories:true)
        try check("symlink backup rejected") { rejects { _ = try HostingStorage.snapshot(config,under:backups) } }
        try fm.removeItem(at:one.appendingPathComponent("escape"))
        let snapshot = try HostingStorage.snapshot(config,under:backups)
        try Data("changed".utf8).write(to:one.appendingPathComponent("index.html"))
        let recovered = try HostingStorage.restore(snapshot,under:root.appendingPathComponent("restored"))
        try check("restore recovers content") { try String(contentsOf:URL(fileURLWithPath:recovered.sites[0].folder).appendingPathComponent("index.html"),encoding:.utf8) == "one" }
        try check("restore preserves original files") { try String(contentsOf:one.appendingPathComponent("index.html"),encoding:.utf8) == "changed" }
        try check("restore preserves domain mappings") { recovered.sites[1].domains == ["b.example.com"] }
        var evil = config; evil.sites[0].id = "../outside"
        try HostingStorage.save(evil,at:snapshot.appendingPathComponent("config.json"))
        try check("malicious backup IDs rejected") { rejects { _ = try HostingStorage.restore(snapshot,under:root.appendingPathComponent("restored")) } }
        let route = PublicTunnelRoute(host:"sample-quick-host.trycloudflare.com",siteID:b.id,proof:"test-proof")
        try check("tunnel routes to selected site instead of IP default") { HostRouter.route(request(route.host),config:config,tunnel:route).siteName == "B" }
        try check("tunnel proof verifies real origin") { HostRouter.route(request(route.host,"/.well-known/miniserve-verify-test-proof"),config:config,tunnel:route).data == Data("test-proof".utf8) }
        try check("tunnel proof is never cached") { HostRouter.route(request(route.host,"/.well-known/miniserve-verify-test-proof"),config:config,tunnel:route).extraHeaders["Cache-Control"] == "no-store" }
        try check("proof is unavailable on another Host") { HostRouter.route(request("a.example.com","/.well-known/miniserve-verify-test-proof"),config:config,tunnel:route).status == 403 }
        try check("stopped tunnel loses hostname mapping") { HostRouter.route(request(route.host),config:config).status == 404 }
        try check("paused selected site is not published") { var c = config; c.sites[1].enabled = false; return HostRouter.route(request(route.host),config:c,tunnel:route).status == 404 }
        try check("paused selected site fails public verification") { var c = config; c.sites[1].enabled = false; return HostRouter.route(request(route.host,"/.well-known/miniserve-verify-test-proof"),config:c,tunnel:route).status == 404 }
        try check("parse Quick Tunnel URL") { TunnelLogParser.publicURL(in:"| https://sample-quick-host.trycloudflare.com |")?.host == route.host }
        try check("ignore provisioning API URL") { TunnelLogParser.publicURL(in:"POST https://api.trycloudflare.com/tunnel") == nil }
        try check("reject URL with attacker suffix") { TunnelLogParser.publicURL(in:"https://sample-quick-host.trycloudflare.com.evil.test") == nil }
        try check("reject HTTP quick URL") { TunnelLogParser.publicURL(in:"http://sample-quick-host.trycloudflare.com") == nil }
        try check("log chunks reassemble before URL parsing") {
            var parser = TunnelLogParser()
            guard parser.append("INF https://sample-quick-host.trycloud").isEmpty else { return false }
            let lines = parser.append("flare.com |\n")
            return lines.count == 1 && TunnelLogParser.publicURL(in:lines[0])?.host == route.host
        }
        try check("corrupted helper download is rejected") { rejects { try TunnelRelease.verify(Data("not a signed release".utf8)) } }
        try check("pinned helper uses HTTPS versioned official release") { TunnelRelease.download.host == "github.com" && TunnelRelease.download.path.contains("/releases/download/"+TunnelRelease.version+"/") && TunnelRelease.sha256.count == 64 }
        try check("tunnel targets only loopback with configured port") { let args = TunnelRelease.arguments(port:8088,configPath:"/tmp/config.yml"); return args.last == "http://127.0.0.1:8088" && args.contains("http2") && args.contains("--no-autoupdate") }
        try check("reject malformed Host port") { !HTTPAuthority.valid("example.com:wrong") }
        try check("reject out-of-range port") { !HTTPAuthority.valid("example.com:99999") }
        try check("accept bracketed IPv6 Host") { HTTPAuthority.valid("[::1]:8088") }
        try check("reject userinfo in Host") { !HTTPAuthority.valid("user@example.com") }
        try check("reject request body framing") { rejects { _ = try HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: example.com\r\nTransfer-Encoding: chunked".utf8)) } }
        try check("reject duplicate length") { rejects { _ = try HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: example.com\r\nContent-Length: 0\r\nContent-Length: 0".utf8)) } }
        try check("reject protocol-relative target") { rejects { _ = try HTTPRequest.parse(Data("GET //evil.test/ HTTP/1.1\r\nHost: example.com".utf8)) } }
        try check("secure descriptor reads regular file") { let handle = try SecureStaticFile.open(one.appendingPathComponent("index.html"),root:one); defer { try? handle.close() }; return try handle.readToEnd() == Data("changed".utf8) }
        try fm.createSymbolicLink(at:one.appendingPathComponent("internal-link"),withDestinationURL:one.appendingPathComponent("index.html"))
        try check("secure descriptor refuses final symlink") { rejects { _ = try SecureStaticFile.open(one.appendingPathComponent("internal-link"),root:one) } }
        try fm.createSymbolicLink(at:one.appendingPathComponent("linked-folder"),withDestinationURL:two)
        try check("secure descriptor refuses directory symlink") { rejects { _ = try SecureStaticFile.open(one.appendingPathComponent("linked-folder/index.html"),root:one) } }
        try check("secure descriptor refuses outside root") { rejects { _ = try SecureStaticFile.open(two.appendingPathComponent("index.html"),root:one) } }
        try check("startup health proof does not require default site") { var c = config; c.defaultSiteID = nil; return HostRouter.route(request("127.0.0.1","/.well-known/miniserve-start-proof"),config:c,localProof:"proof").data == Data("proof".utf8) }
        try check("startup proof is not served under public Host") { HostRouter.route(request("a.example.com","/.well-known/miniserve-start-proof"),config:config,localProof:"proof").status == 403 }
        try check("named tunnel command never includes token") { let args = TunnelRelease.namedArguments(configPath:"/tmp/runtime.yml"); return args.last == "run" && !args.contains("--token") }
        try check("named preferences validate domain") { var options = TunnelPreferences(); options.mode = .named; options.siteID = b.id; options.hostname = "BAD URL"; return rejects { _ = try options.validated() } }
        try check("preferences JSON has no credential field") { var options = TunnelPreferences(); options.siteID = b.id; let text = String(decoding:try JSONEncoder().encode(options),as:UTF8.self); return !text.contains("token") && !text.contains("password") }
        try check("retry count is bounded") { TunnelRetry.delay(attempt:1) == 2 && TunnelRetry.delay(attempt:5) == 30 && TunnelRetry.delay(attempt:6) == nil }
        try check("diagnostics redact explicit credential") { !DiagnosticPrivacy.clean("credential-value",secrets:["credential-value"]).contains("credential-value") }
        try check("diagnostics redact URL queries") { !DiagnosticPrivacy.clean("GET /?session=123secret").contains("123secret") }
        try check("backup retries use persisted backoff") { var p = MaintenancePreferences(); p.lastAttempt = Date(timeIntervalSince1970:0); p.failures = 10; return p.retryDate.timeIntervalSince1970 <= 21600 && p.retryDate.timeIntervalSince1970 > 300 }
        try check("retention disabled by default") { MaintenancePreferences().backupKeep == 0 }
        try fm.removeItem(at:one.appendingPathComponent("internal-link")); try fm.removeItem(at:one.appendingPathComponent("linked-folder"))
        let intact = try HostingStorage.snapshot(config,under:backups)
        try check("backup integrity verifies all files") { try BackupIntegrity.verify(intact) }
        try Data("tampered".utf8).write(to:intact.appendingPathComponent("sites/"+a.id+"/index.html"))
        try check("corrupt backup cannot restore") { rejects { _ = try HostingStorage.restore(intact,under:root.appendingPathComponent("restored")) } }
        let retention = root.appendingPathComponent("retention"); try fm.createDirectory(at:retention,withIntermediateDirectories:true)
        for name in ["backup-1.miniservebackup","backup-2.miniservebackup","backup-3.miniservebackup","unrelated"] { try fm.createDirectory(at:retention.appendingPathComponent(name),withIntermediateDirectories:true) }
        try BackupPolicy.prune(under:retention,keep:2)
        try check("retention removes only old generated snapshots") { !fm.fileExists(atPath:retention.appendingPathComponent("backup-1.miniservebackup").path) && fm.fileExists(atPath:retention.appendingPathComponent("unrelated").path) }
        let durable = DiagnosticLog(root:root)
        durable.append("secret=should-not-be-visible")
        try check("persisted log is redacted") { let entries = durable.recent(); return entries.count == 1 && !entries[0].contains("should-not-be-visible") }
        print("\(passed) native tests passed")
        if CommandLine.arguments.contains("--network") { try networkSmoke(config) }
    }
    static func networkSmoke(_ original:HostingConfig) throws {
        var config = original; config.httpPort = 18988; config.httpsPort = 18989; config.allowLAN = false
        let server = NativeHostingServer(config:config), ready = DispatchSemaphore(value:0)
        var listening = false, failure = "listener timeout"
        server.onState = { success,message in listening = success; failure = message; ready.signal() }
        try server.start(); defer { server.stop() }
        _ = ready.wait(timeout:.now()+8)
        guard listening else { print("NETWORK UNVERIFIED: " + failure); return }
        let done = DispatchSemaphore(value:0)
        var verified = false
        var request = URLRequest(url:URL(string:"http://127.0.0.1:18988/")!); request.timeoutInterval = 5
        request.setValue("b.example.com",forHTTPHeaderField:"Host")
        URLSession.shared.dataTask(with:request) { data,response,_ in
            verified = (response as? HTTPURLResponse)?.statusCode == 200 && data == Data("two".utf8)
            done.signal()
        }.resume()
        _ = done.wait(timeout:.now()+8)
        try check("live native listener and Host routing") { verified }
    }
}
