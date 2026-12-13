import Foundation
import Combine
import CryptoKit
import Darwin

struct TunnelRelease {
    static let version = "2026.11.1"
    static let sha256 = "1cd7041838e5b0943378763ca86ddc0af896d1727875f36b29f5cc35eb2c4df7"
    static let download = URL(string:"https://github.com/cloudflare/cloudflared/releases/download/\(version)/cloudflared-darwin-arm64.tgz")!
    static func digest(_ data:Data) -> String { SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined() }
    static func verify(_ data:Data) throws {
        guard digest(data) == sha256 else { throw HostingError("ไฟล์ Tunnel ไม่ตรงกับ SHA256 ของ Cloudflare จึงไม่ได้ติดตั้ง กรุณาลองใหม่") }
    }
    static func namedArguments(configPath:String) -> [String] {
        ["tunnel","--config",configPath,"--no-autoupdate","--protocol","http2","run"]
    }
    static func arguments(port:Int,configPath:String) -> [String] {
        ["tunnel","--config",configPath,"--no-autoupdate","--protocol","http2","--url","http://127.0.0.1:\(port)"]
    }
}

struct TunnelLogParser {
    private var pending = ""
    mutating func append(_ text:String) -> [String] {
        pending += text
        if pending.utf8.count > 131072 { pending = String(pending.suffix(65536)) }
        let lines = pending.components(separatedBy:"\n")
        pending = lines.last ?? ""
        return Array(lines.dropLast())
    }
    static func publicURL(in line:String) -> URL? {
        let pattern = #"https://([a-z0-9](?:[a-z0-9-]*[a-z0-9])?)\.trycloudflare\.com(?![a-zA-Z0-9.\-])"#
        guard let regex = try? NSRegularExpression(pattern:pattern), let match = regex.firstMatch(in:line,range:NSRange(line.startIndex...,in:line)), let range = Range(match.range,in:line), let url = URL(string:String(line[range])), url.host != "api.trycloudflare.com" else { return nil }
        return url
    }
}

enum TunnelInstaller {
    static func executable(under root:URL) async throws -> URL {
        let fm = FileManager.default
        let directory = root.appendingPathComponent("tools/cloudflared-"+TunnelRelease.version)
        let binary = directory.appendingPathComponent("cloudflared")
        let marker = directory.appendingPathComponent("binary.sha256")
        if let recorded = try? String(contentsOf:marker,encoding:.utf8), let data = try? Data(contentsOf:binary), TunnelRelease.digest(data) == recorded, fm.isExecutableFile(atPath:binary.path) { return binary }
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 60; sessionConfig.timeoutIntervalForResource = 300
        let session = URLSession(configuration:sessionConfig)
        defer { session.invalidateAndCancel() }
        let (temporary,response) = try await session.download(from:TunnelRelease.download)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw HostingError("ดาวน์โหลดตัวเชื่อมต่อไม่ได้ ตรวจการเชื่อมต่ออินเทอร์เน็ตแล้วลองอีกครั้ง") }
        let data = try Data(contentsOf:temporary,options:.mappedIfSafe)
        guard data.count < 100*1024*1024 else { throw HostingError("ไฟล์ดาวน์โหลดใหญ่เกินที่กำหนด") }
        try TunnelRelease.verify(data)
        let stage = directory.appendingPathComponent("install-"+UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:stage) }
        let archive = stage.appendingPathComponent("release.tgz")
        try data.write(to:archive)
        try Task.checkCancellation()
        let installed = try await Task.detached(priority:.utility) { () throws -> URL in
            // Extract only the expected executable from a SHA256-verified official archive.
            let list = try command(["-tzf",archive.path])
            let candidates = list.split(separator:"\n").map(String.init).filter{$0 == "cloudflared" || $0 == "./cloudflared"}
            guard candidates.count == 1 else { throw HostingError("แพ็กเกจ Cloudflare ไม่มี executable ที่คาดไว้") }
            _ = try command(["-xzf",archive.path,"-C",stage.path,candidates[0]])
            let extracted = stage.appendingPathComponent("cloudflared")
            let properties = try extracted.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey])
            guard properties.isSymbolicLink != true, properties.isRegularFile == true else { throw HostingError("Executable ไม่ถูกต้อง") }
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:extracted.path)
            if fm.fileExists(atPath:binary.path) { try fm.removeItem(at:binary) }
            try fm.moveItem(at:extracted,to:binary)
            try TunnelRelease.digest(Data(contentsOf:binary)).write(to:marker,atomically:true,encoding:.utf8)
            return binary
        }.value
        try Task.checkCancellation()
        return installed
    }
    private static func command(_ args:[String]) throws -> String {
        let task = Process(), output = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/tar"); task.arguments = args
        task.standardOutput = output; task.standardError = FileHandle.nullDevice
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw HostingError("แตกไฟล์ตัวเชื่อมต่อ Tunnel ไม่สำเร็จ") }
        return String(decoding:data,as:UTF8.self)
    }
}

enum TunnelMode:String,Codable,CaseIterable { case quick, named }
struct TunnelPreferences:Codable {
    var mode = TunnelMode.quick
    var siteID = ""
    var hostname = ""
    var reconnect = true
    var autoStart = false
    func validated() throws -> TunnelPreferences {
        var result = self
        if mode == .named { result.hostname = try HostingValidation.domain(hostname) }
        guard UUID(uuidString:siteID) != nil else { throw HostingError("เลือกเว็บไซต์สำหรับ Tunnel ก่อน") }
        return result
    }
}
enum TunnelRetry {
    static func delay(attempt:Int) -> UInt64? {
        guard (1...5).contains(attempt) else { return nil }
        return UInt64(min(30,1 << attempt))
    }
}

@MainActor final class TunnelController:ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var verified = false
    @Published private(set) var publicURL:URL?
    @Published private(set) var status = "ยังไม่ได้เปิด Tunnel"
    @Published private(set) var details = ""
    @Published private(set) var checkedAt:Date?
    @Published private(set) var retryCount = 0
    private(set) var siteID:String?
    var onRoute:((PublicTunnelRoute?)->Void)?
    var onEvent:((String)->Void)?
    private var process:Process?
    private var startup:Task<Void,Never>?
    private var monitoring:Task<Void,Never>?
    private var retryTask:Task<Void,Never>?
    private var deadline:Task<Void,Never>?
    private var generation = UUID()
    private var parser = TunnelLogParser()
    private var proof = ""
    private var reader:FileHandle?
    private var launchPort = 8088
    private var launchRoot:URL?
    private var preferences = TunnelPreferences()
    private var credential = ""
    private var executable:URL?
    private let installer:(URL) async throws -> URL
    var helperPID:Int32? { process?.isRunning == true ? process?.processIdentifier : nil }
    init(installer:@escaping (URL) async throws -> URL = TunnelInstaller.executable) { self.installer = installer }

    func start(port:Int,siteID:String,root:URL) {
        var options = TunnelPreferences(); options.siteID = siteID
        start(port:port,preferences:options,root:root)
    }
    func start(port:Int,preferences:TunnelPreferences,root:URL) {
        guard !active else { return }
        do {
            self.preferences = try preferences.validated()
            credential = preferences.mode == .named ? try SecretStore.read("named-tunnel") : ""
        } catch { status = error.localizedDescription; return }
        let token = UUID(); generation = token; siteID = preferences.siteID
        launchPort = port; launchRoot = root; retryCount = 0
        active = true; verified = false; publicURL = nil; checkedAt = nil; details = ""
        status = "กำลังเตรียมตัวเชื่อมต่อ (ครั้งแรกดาวน์โหลดประมาณ 20 MB)…"
        let prepare = installer
        startup = Task { [weak self] in
            do {
                let binary = try await prepare(root)
                try Task.checkCancellation()
                guard let self, self.generation == token else { return }
                self.executable = binary
                try self.launch(token:token)
            } catch {
                guard let self, self.generation == token else { return }
                self.finishFailure(error.localizedDescription)
            }
        }
    }
    private func launch(token:UUID) throws {
        guard let executable, let root = launchRoot else { throw HostingError("ตัวเชื่อมต่อยังไม่พร้อม") }
        parser = TunnelLogParser(); proof = UUID().uuidString.replacingOccurrences(of:"-",with:"")
        let config = root.appendingPathComponent("tunnel-runtime.yml")
        try "{}\n".write(to:config,atomically:true,encoding:.utf8)
        let task = Process(), pipe = Pipe()
        task.executableURL = executable
        task.arguments = preferences.mode == .quick ? TunnelRelease.arguments(port:launchPort,configPath:config.path) : TunnelRelease.namedArguments(configPath:config.path)
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("TUNNEL_") && !$0.key.hasPrefix("CLOUDFLARE_") }
        if preferences.mode == .named { environment["TUNNEL_TOKEN"] = credential }
        task.environment = environment
        task.standardOutput = pipe; task.standardError = pipe
        reader = pipe.fileHandleForReading
        reader?.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            Task { @MainActor in
                guard let self, self.generation == token, self.process === task else { return }
                self.consume(String(decoding:data,as:UTF8.self),token:token)
            }
        }
        task.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                guard let self, self.generation == token, self.process === ended else { return }
                self.connectionFailed("ตัวเชื่อมต่อหยุด (exit \(ended.terminationStatus))",token:token)
            }
        }
        process = task
        do { try task.run() } catch { reader?.readabilityHandler = nil; reader = nil; process = nil; throw error }
        if preferences.mode == .named {
            assign(URL(string:"https://"+preferences.hostname)!,token:token)
        } else { status = "กำลังขอ URL สาธารณะ…" }
        deadline?.cancel()
        deadline = Task { [weak self, weak task] in
            do { try await Task.sleep(nanoseconds:90_000_000_000) } catch { return }
            guard let self, let task, self.generation == token, self.process === task, self.active, !self.verified else { return }
            self.connectionFailed("ยังตรวจ URL ไม่ผ่านภายใน 90 วินาที",token:token)
        }
    }
    private func consume(_ text:String,token:UUID) {
        for line in parser.append(text) {
            details += DiagnosticPrivacy.clean(line,secrets:[credential]) + "\n"
            if details.count > 16000 { details = String(details.suffix(12000)) }
            if preferences.mode == .quick, publicURL == nil, let url = TunnelLogParser.publicURL(in:line) { assign(url,token:token) }
        }
    }
    private func assign(_ url:URL,token:UUID) {
        guard let host = url.host, let siteID else { return }
        onRoute?(PublicTunnelRoute(host:host,siteID:siteID,proof:proof))
        publicURL = url; status = "กำลังตรวจ URL ว่าเปิดถึงเว็บไซต์ของคุณ…"
        monitor(url,token:token)
    }
    private func monitor(_ url:URL,token:UUID) {
        monitoring?.cancel()
        let expected = proof
        monitoring = Task { [weak self] in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 8; configuration.timeoutIntervalForResource = 10
            let session = URLSession(configuration:configuration)
            defer { session.invalidateAndCancel() }
            var failures = 0
            while !Task.isCancelled {
                guard let self, self.generation == token, self.active else { return }
                var success = false
                do {
                    var request = URLRequest(url:url.appendingPathComponent(".well-known/miniserve-verify-"+expected))
                    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                    let (data,response) = try await session.data(for:request)
                    success = (response as? HTTPURLResponse)?.statusCode == 200 && data == Data(expected.utf8)
                } catch { if Task.isCancelled { return } }
                guard self.generation == token, !Task.isCancelled else { return }
                let recovered = success && !self.verified
                self.verified = success
                if success {
                    failures = 0; self.retryCount = 0; self.checkedAt = Date(); self.deadline?.cancel()
                    self.status = "URL สาธารณะตอบจาก MiniServe แล้ว พร้อมแชร์"
                    if recovered { self.onEvent?("Tunnel ตรวจ URL ผ่านแล้ว") }
                } else {
                    failures += 1
                    self.status = "ยังเข้าถึง URL ไม่ได้ กำลังตรวจและเชื่อมต่อใหม่…"
                    if self.preferences.mode == .named { self.status += " ตรวจ DNS และ Service ใน Cloudflare ให้เป็น http://127.0.0.1:\(self.launchPort)" }
                    if failures >= 8 { self.connectionFailed("ตรวจ URL ไม่ผ่านต่อเนื่อง",token:token); return }
                }
                do { try await Task.sleep(nanoseconds:success ? 30_000_000_000 : 5_000_000_000) } catch { return }
            }
        }
    }
    private func connectionFailed(_ reason:String,token:UUID) {
        cleanupProcess(); verified = false; publicURL = nil; onRoute?(nil)
        retryCount += 1
        guard preferences.reconnect, let delay = TunnelRetry.delay(attempt:retryCount) else { finishFailure(reason+" — หยุดลองอัตโนมัติ กดเปิด Tunnel เพื่อลองใหม่"); return }
        status = "\(reason) · ลองใหม่ครั้งที่ \(retryCount)/5 ใน \(delay) วินาที"
        onEvent?(status)
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:delay*1_000_000_000) } catch { return }
            guard let self, self.generation == token, self.active else { return }
            do { try self.launch(token:token) } catch { self.connectionFailed(error.localizedDescription,token:token) }
        }
    }
    private func finishFailure(_ reason:String) {
        cleanupProcess(); retryTask?.cancel(); retryTask = nil
        active = false; verified = false; publicURL = nil; siteID = nil; onRoute?(nil)
        status = DiagnosticPrivacy.clean(reason,secrets:[credential]); credential = ""
        onEvent?(status)
    }
    private func cleanupProcess() {
        monitoring?.cancel(); monitoring = nil; deadline?.cancel(); deadline = nil
        reader?.readabilityHandler = nil; reader = nil
        if let task = process, task.isRunning {
            task.terminationHandler = nil; task.terminate()
            DispatchQueue.global().asyncAfter(deadline:.now()+3) { if task.isRunning { kill(task.processIdentifier,SIGKILL) } }
        }
        process = nil
    }
    func stop() {
        generation = UUID(); startup?.cancel(); startup = nil; retryTask?.cancel(); retryTask = nil
        cleanupProcess(); onRoute?(nil)
        active = false; verified = false; publicURL = nil; checkedAt = nil; siteID = nil; credential = ""
        status = "ปิด Tunnel แล้ว"
    }
}
