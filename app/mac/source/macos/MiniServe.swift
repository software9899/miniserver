import SwiftUI
import AppKit
import ServiceManagement
import Security
import UniformTypeIdentifiers
import Darwin

@MainActor final class HostingModel: ObservableObject {
    @Published var config = HostingConfig()
    @Published var running = false
    @Published var starting = false
    @Published var busy = false
    @Published var status = "หยุดทำงาน"
    @Published var message = ""
    @Published var logs: [String] = []
    @Published var publicIP = ""
    @Published var backups: [URL] = []
    @Published var requests = 0
    @Published var tunnelPreferences = TunnelPreferences()
    @Published var maintenance = MaintenancePreferences()
    @Published var update: ResolvedRelease?
    var updateTimer: Timer?
    var pendingPreviousConfig:HostingConfig?
    lazy var diagnostics = DiagnosticLog(root:root)
    @Published var cpuPercent = 0.0
    @Published var peakMemoryMB = 0
    var metricsTimer: Timer?
    var previousCPU = 0.0
    var previousSample = ProcessInfo.processInfo.systemUptime
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MiniServe")
    var root: URL { base.appendingPathComponent("native-v2") }
    var configURL: URL { root.appendingPathComponent("config.json") }
    var version: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.4.0" }
    let tunnel = TunnelController()
    let portal = PortalController()
    var server: NativeHostingServer?
    var timer: Timer?
    var loadFailed = false
    init() {
        tunnel.onRoute = { [weak self] route in self?.server?.setPublicTunnel(route) }
        tunnel.onEvent = { [weak self] text in self?.addLog(text) }
        do {
            try FileManager.default.createDirectory(at:root.appendingPathComponent("backups"),withIntermediateDirectories:true)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:root.path)
            if FileManager.default.fileExists(atPath:configURL.path) { config = try HostingStorage.load(configURL); try HostingValidation.config(config,checkFolders:false) }
            else { try initialize() }
            if let data = try? Data(contentsOf:root.appendingPathComponent("maintenance.json")), let saved = try? JSONDecoder().decode(MaintenancePreferences.self,from:data) { maintenance = saved }
            if let data = try? Data(contentsOf:root.appendingPathComponent("tunnel-settings.json")), let saved = try? JSONDecoder().decode(TunnelPreferences.self,from:data) { tunnelPreferences = saved }
            logs = diagnostics.recent()
            refreshBackups()
            metricsTimer = Timer.scheduledTimer(withTimeInterval:2,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.sampleResources() }
            }
            if config.autoStart { start() } else { ManagedLaunch.acknowledge(version:version,serverReady:false) }
            checkForUpdate()
            updateTimer = Timer.scheduledTimer(withTimeInterval:300,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.checkForUpdate() }
            }
            timer = Timer.scheduledTimer(withTimeInterval:60,repeats:true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.config.dailyBackup, !self.busy else { return }
                    let last = self.maintenance.lastBackup ?? .distantPast
                    if Date().timeIntervalSince(last) > 86400 && Date() >= self.maintenance.retryDate { self.backup() }
                }
            }
        } catch { loadFailed = true; message = "เปิด configuration ไม่สำเร็จ: \(error.localizedDescription) ข้อมูลเดิมไม่ได้ถูกเขียนทับ" }
    }
    func confirmStartup(_ instance:NativeHostingServer,proof:String) {
        let port = config.httpPort
        Task {
            let session = URLSession(configuration:.ephemeral); defer { session.invalidateAndCancel() }
            for _ in 0..<8 {
                guard server === instance, running else { return }
                do {
                    var request = URLRequest(url:URL(string:"http://127.0.0.1:\(port)/.well-known/miniserve-start-"+proof)!)
                    request.timeoutInterval = 2
                    let (data,response) = try await session.data(for:request)
                    if (response as? HTTPURLResponse)?.statusCode == 200 && data == Data(proof.utf8) {
                        ManagedLaunch.acknowledge(version:version,serverReady:true)
                        pendingPreviousConfig = nil
                        if tunnelPreferences.autoStart { startSavedTunnel() }
                        return
                    }
                } catch { }
                try? await Task.sleep(nanoseconds:1_000_000_000)
            }
            message = "พอร์ตเปิดแล้ว แต่การตรวจ HTTP ภายในยังไม่ผ่าน"
            recoverNetworkChange()
        }
    }
    func recoverNetworkChange() {
        guard let previous = pendingPreviousConfig else { return }
        pendingPreviousConfig = nil; stop()
        do {
            try HostingStorage.save(previous,at:configURL); config = previous
            message = "การตั้งค่าใหม่เริ่มไม่สำเร็จ กลับไปใช้พอร์ตและค่าเดิมแล้ว"; start()
        } catch { message = "คืนการตั้งค่าเดิมไม่สำเร็จ: " + error.localizedDescription }
    }
    func persistMaintenance() {
        do { try JSONEncoder().encode(maintenance).write(to:root.appendingPathComponent("maintenance.json"),options:.atomic) }
        catch { message = "บันทึกสถานะ backup ไม่สำเร็จ: " + error.localizedDescription }
    }
    func saveTunnelPreferences(_ preferences:TunnelPreferences,token:String) throws {
        let validated = try preferences.validated()
        if validated.mode == .named && !token.isEmpty {
            guard token.count >= 20, !token.contains(where:{$0.isWhitespace}) else { throw HostingError("Tunnel token ไม่ถูกต้อง ใส่เฉพาะ token ไม่ใช่ทั้งคำสั่ง") }
            try SecretStore.write(token,account:"named-tunnel")
        }
        try JSONEncoder().encode(validated).write(to:root.appendingPathComponent("tunnel-settings.json"),options:.atomic)
        tunnelPreferences = validated
    }
    func startSavedTunnel() {
        guard running, !tunnel.active else { return }
        guard config.sites.contains(where:{$0.id == tunnelPreferences.siteID && $0.enabled}) else { message = "เลือกเว็บที่เปิดใช้งานใน Public URL ก่อน"; return }
        if tunnelPreferences.mode == .named, let other = config.sites.first(where:{$0.domains.contains(tunnelPreferences.hostname) && $0.id != tunnelPreferences.siteID}) { message = "โดเมนนี้ถูกผูกกับเว็บ " + other.name; return }
        tunnel.start(port:config.httpPort,preferences:tunnelPreferences,root:root)
    }
    func recoverConfig() {
        do {
            let previous = try HostingStorage.load(configURL.appendingPathExtension("previous"))
            try HostingValidation.config(previous)
            if FileManager.default.fileExists(atPath:configURL.path) { try FileManager.default.copyItem(at:configURL,to:root.appendingPathComponent("config-before-recovery-"+UUID().uuidString+".json")) }
            try HostingStorage.save(previous,at:configURL); config = previous; loadFailed = false
            message = "คืนค่า configuration ก่อนหน้าแล้ว กด Start Server เพื่อเริ่ม"
        } catch { message = "กู้ config ไม่สำเร็จ: " + error.localizedDescription }
    }
    func sampleResources() {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF,&usage) == 0 else { return }
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        let now = ProcessInfo.processInfo.systemUptime
        if previousCPU > 0 { cpuPercent = max(0,(cpu-previousCPU)/max(0.001,now-previousSample)*100) }
        previousCPU = cpu; previousSample = now
        peakMemoryMB = Int(usage.ru_maxrss / 1_048_576)
    }
    func initialize() throws {
        let welcome = base.appendingPathComponent("projects/welcome")
        if !FileManager.default.fileExists(atPath:welcome.path) {
            try FileManager.default.createDirectory(at:welcome,withIntermediateDirectories:true)
            let source = Bundle.main.url(forResource:"welcome",withExtension:"html")
            if let source { try FileManager.default.copyItem(at:source,to:welcome.appendingPathComponent("index.html")) }
        }
        var imported: [HostingSite] = []
        let legacy = base.appendingPathComponent("state/sites.json")
        if let data = try? Data(contentsOf:legacy), let rows = try? JSONSerialization.jsonObject(with:data) as? [[String:Any]] {
            for row in rows where row["kind"] as? String == "static" {
                guard let project = row["project"] as? String else { continue }
                let folder = base.appendingPathComponent("projects").appendingPathComponent(project).resolvingSymlinksInPath()
                guard folder.path.hasPrefix(base.appendingPathComponent("projects").path+"/"), FileManager.default.fileExists(atPath:folder.path) else { continue }
                let name = row["name"] as? String ?? project
                let domain = (row["domain"] as? String).flatMap { try? HostingValidation.domain($0) }
                let uniqueDomain = domain.flatMap { value in imported.contains(where: { $0.domains.contains(value) }) ? nil : value }
                imported.append(HostingSite(name:name,folder:folder.path,domains:uniqueDomain.map{[$0]} ?? []))
            }
            message = "นำเข้าเว็บ Static จากรุ่นเดิม \(imported.count) เว็บ รุ่นนี้ไม่เริ่มหรือหยุด containers เดิม"
        }
        if imported.isEmpty { imported = [HostingSite(name:"Welcome",folder:welcome.path)] }
        config.sites = imported; config.defaultSiteID = imported.first?.id
        try HostingStorage.save(config,at:configURL)
    }
    func start() {
        guard !starting, !running, !loadFailed else { return }
        do {
            try HostingValidation.config(config)
            var identity: SecIdentity?
            if config.tlsEnabled { identity = try NativeTLS.identity(data:Data(contentsOf:root.appendingPathComponent("certificate.p12")),password:NativeTLS.password()) }
            let instance = NativeHostingServer(config:config)
            let startupProof = UUID().uuidString
            instance.setLocalProof(startupProof)
            instance.onState = { [weak self, weak instance] ready,text in
                Task { @MainActor in
                    guard let self, let instance, self.server === instance else { return }
                    self.running = ready; self.starting = false; self.status = text
                    self.addLog(text)
                    if ready { self.confirmStartup(instance,proof:startupProof) }
                    else { self.tunnel.stop(); self.message = text; self.recoverNetworkChange() }
                }
            }
            instance.onEvent = { [weak self] text in Task { @MainActor in self?.requests += 1; self?.addLog(text) } }
            server = instance; starting = true; status = "กำลังเปิดพอร์ต…"
            try instance.start(identity:identity)
        } catch { server?.stop(); server = nil; starting = false; running = false; status = "เริ่มไม่สำเร็จ"; message = error.localizedDescription; recoverNetworkChange() }
    }
    func stop() { portal.stop(); tunnel.stop(); server?.stop(); server = nil; running = false; starting = false; status = "หยุดทำงาน"; addLog("หยุดเซิร์ฟเวอร์แล้ว") }
    func save(_ changed:HostingConfig,restart:Bool = false) throws {
        guard !loadFailed else { throw HostingError("แก้ไขไฟล์ configuration เดิมให้ถูกต้องก่อน") }
        try HostingValidation.config(changed)
        try HostingStorage.save(changed,at:configURL)
        let wasRunning = running || starting
        if restart && wasRunning { pendingPreviousConfig = config; stop() }
        config = changed
        if let id = tunnel.siteID, !changed.sites.contains(where:{$0.id == id && $0.enabled}) { tunnel.stop() }
        if restart && wasRunning { start() } else { server?.update(changed) }
    }
    func saveSite(_ site:HostingSite,asDefault:Bool? = nil) throws {
        var changed = config
        if let index = changed.sites.firstIndex(where:{$0.id == site.id}) { changed.sites[index] = site }
        else { changed.sites.append(site) }
        if let asDefault {
            if asDefault { changed.defaultSiteID = site.id }
            else if changed.defaultSiteID == site.id { changed.defaultSiteID = nil }
        }
        try save(changed)
    }
    func toggle(_ site:HostingSite) {
        do { var changed = site; changed.enabled.toggle(); try saveSite(changed) }
        catch { message = error.localizedDescription }
    }
    func remove(_ site:HostingSite) {
        let alert = NSAlert(); alert.messageText = "นำ \(site.name) ออกจากรายการ Hosting?"
        alert.informativeText = "ไฟล์เว็บไซต์จะยังอยู่บน Mac ตามเดิม"
        alert.addButton(withTitle:"นำออก"); alert.addButton(withTitle:"ยกเลิก")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            var changed = config; changed.sites.removeAll{$0.id == site.id}
            if changed.defaultSiteID == site.id { changed.defaultSiteID = changed.sites.first?.id }
            try save(changed)
        } catch { message = error.localizedDescription }
    }
    func addLog(_ text:String) {
        let entry = Date().formatted(date:.omitted,time:.standard)+"  "+DiagnosticPrivacy.clean(text)
        logs.append(entry); diagnostics.append(entry)
        if logs.count > 500 { logs.removeFirst(logs.count-500) }
    }
    func openSite(_ site:HostingSite) {
        let host = config.defaultSiteID == site.id ? "127.0.0.1" : site.domains.first
        guard let host, let url = URL(string:"http://\(host):\(config.httpPort)") else { message = "ตั้งโดเมนหรือเลือกเป็นเว็บหลักก่อน"; return }
        NSWorkspace.shared.open(url)
    }
    func fetchPublicIP() {
        Task {
            do {
                var request = URLRequest(url:URL(string:"https://api.ipify.org?format=json")!); request.timeoutInterval = 10
                let (data,response) = try await URLSession.shared.data(for:request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, let json = try JSONSerialization.jsonObject(with:data) as? [String:String], let ip = json["ip"], HostRouter.isAddress(ip) else { throw HostingError("ตรวจ Public IP ไม่สำเร็จ") }
                publicIP = ip
                message = "พบ Public IP \(ip) — ยังไม่ได้ยืนยันว่าเข้าจากภายนอกได้ เปรียบเทียบกับ WAN IP ในเราเตอร์"
            } catch { message = error.localizedDescription }
        }
    }
    func testSite(_ site:HostingSite) {
        guard running else { message = "กด Start Server ก่อนทดสอบ"; return }
        Task {
            do {
                var request = URLRequest(url:URL(string:"http://127.0.0.1:\(config.httpPort)/")!)
                request.timeoutInterval = 10
                request.setValue(site.domains.first ?? "127.0.0.1",forHTTPHeaderField:"Host")
                let (_,response) = try await URLSession.shared.data(for:request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                message = "ทดสอบบนเครื่อง: \(site.name) ตอบ HTTP \(code) — ไม่ใช่ผลทดสอบจากอินเทอร์เน็ต"
            } catch { message = "ทดสอบไม่สำเร็จ: \(error.localizedDescription)" }
        }
    }
    func refreshBackups() {
        backups = ((try? FileManager.default.contentsOfDirectory(at:root.appendingPathComponent("backups"),includingPropertiesForKeys:nil)) ?? []).filter{$0.pathExtension == "miniservebackup"}.sorted{$0.lastPathComponent > $1.lastPathComponent}
    }
    func backup() {
        guard !busy else { return }; busy = true
        maintenance.lastAttempt = Date(); persistMaintenance()
        let keep = maintenance.backupKeep
        let snapshot = config, folder = root.appendingPathComponent("backups")
        Task {
            do {
                let result = try await Task.detached {
                    let saved = try HostingStorage.snapshot(snapshot,under:folder)
                    try BackupPolicy.prune(under:folder,keep:keep)
                    return saved
                }.value
                maintenance.lastBackup = Date(); maintenance.failures = 0; maintenance.lastError = ""; persistMaintenance()
                message = "สำรองแล้ว: \(result.lastPathComponent)"; refreshBackups()
            } catch { message = error.localizedDescription; maintenance.failures += 1; maintenance.lastError = message; persistMaintenance(); addLog("Backup failed: " + message) }
            busy = false
        }
    }
    func restore(_ url:URL) {
        guard !busy else { return }
        let alert = NSAlert(); alert.messageText = "กู้คืนการตั้งค่าและเว็บไซต์จาก backup นี้?"
        alert.informativeText = "ระบบจะสำรองค่าปัจจุบันก่อน ไฟล์ที่กู้คืนจะอยู่ในโฟลเดอร์ใหม่ ไม่เขียนทับไฟล์ต้นฉบับ เซิร์ฟเวอร์จะหยุดจนกว่าคุณกด Start อีกครั้ง"
        alert.addButton(withTitle:"กู้คืน"); alert.addButton(withTitle:"ยกเลิก")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let original = config, backupRoot = root.appendingPathComponent("backups"), restoredRoot = root.appendingPathComponent("restored")
        busy = true; stop()
        Task {
            do {
                let recovered = try await Task.detached {
                    _ = try HostingStorage.snapshot(original,under:backupRoot)
                    return try HostingStorage.restore(url,under:restoredRoot)
                }.value
                try save(recovered); refreshBackups(); message = "กู้คืนแล้ว ตรวจค่าก่อนกด Start Server"
            } catch { message = "กู้คืนไม่สำเร็จ ค่าเดิมยังอยู่: \(error.localizedDescription)" }
            busy = false
        }
    }
    func importCertificate() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(filenameExtension:"p12"),UTType(filenameExtension:"pfx")].compactMap{$0}; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let alert = NSAlert(); alert.messageText = "รหัสผ่านไฟล์ certificate .p12"
        let field = NSSecureTextField(frame:NSRect(x:0,y:0,width:320,height:26)); alert.accessoryView = field
        alert.addButton(withTitle:"นำเข้า"); alert.addButton(withTitle:"ยกเลิก"); alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let data = try Data(contentsOf:url)
            _ = try NativeTLS.identity(data:data,password:field.stringValue)
            try NativeTLS.savePassword(field.stringValue)
            let certificateURL = root.appendingPathComponent("certificate.p12")
            try data.write(to:certificateURL,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:certificateURL.path)
            message = "นำเข้า certificate แล้ว เปิด HTTPS และกดบันทึก ใช้ certificate ที่ครอบคลุมโดเมนทั้งหมดที่ให้บริการ"
        } catch { message = error.localizedDescription }
    }
    func checkForUpdate() { update = SelfUpdate.available() }
    /// VS Code-style: confirm, stop the sites, hand over to the updater and quit; the new build reopens itself.
    func installUpdate() {
        guard let update, let build = update.buildID else { return }
        let alert = NSAlert(); alert.messageText = "อัปเดตเป็น MiniServe \(update.version) และเปิดใหม่?"
        alert.informativeText = "เว็บทุกเว็บจะหยุดชั่วคราวระหว่างอัปเดต (ปกติไม่ถึงหนึ่งนาที) ถ้ารุ่นใหม่เปิดไม่สำเร็จ ระบบจะกลับไปใช้รุ่นปัจจุบันให้เอง"
        alert.addButton(withTitle:"อัปเดตและเปิดใหม่"); alert.addButton(withTitle:"ไว้ทีหลัง")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        restart { try SelfUpdate.start(newApp:update.appURL,build:build) }
    }
    func rollbackUpdate() {
        let alert = NSAlert(); alert.messageText = "กลับไปใช้เวอร์ชันก่อนหน้า?"
        alert.informativeText = "แอปจะปิดและเปิดใหม่เป็นรุ่นก่อนหน้า (\(SelfUpdate.previousBuild ?? "-")) รุ่นปัจจุบันจะไม่ถูกเสนอให้อัปเดตอีก"
        alert.addButton(withTitle:"กลับไปรุ่นก่อนหน้า"); alert.addButton(withTitle:"ยกเลิก")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        restart { try SelfUpdate.startRollback() }
    }
    private func restart(_ handOver:() throws -> Void) {
        do {
            try handOver()
            stop()
            AppDelegate.updating = true
            NSApplication.shared.terminate(nil)
        } catch { message = error.localizedDescription }
    }
    func loginItem() {
        let launcher = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("MiniServe Launcher.app")
        if FileManager.default.fileExists(atPath:launcher.path) {
            message = "โหมดโหลด path: ตั้ง Login Item ที่ MiniServe Launcher เพื่อให้เปิดเวอร์ชันล่าสุดทุกครั้ง กด Option ค้างขณะเปิด Launcher หากเปิดอัตโนมัติอยู่"
            NSWorkspace.shared.activateFileViewerSelecting([launcher])
            return
        }
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister(); message = "ปิดการเริ่มเมื่อเข้าสู่ macOS แล้ว" }
            else { try SMAppService.mainApp.register(); message = "เปิดการเริ่มเมื่อเข้าสู่ macOS แล้ว" }
        } catch { message = error.localizedDescription }
    }
    func power() {
        let alert = NSAlert(); alert.messageText = "ตั้งค่า Mac ไม่ให้หลับและเปิดกลับหลังไฟดับ?"
        alert.informativeText = "macOS จะขอสิทธิ์ผู้ดูแล หลังรีบูตต้องเข้าสู่บัญชี macOS เพื่อเริ่มแอป"
        alert.addButton(withTitle:"ตั้งค่า"); alert.addButton(withTitle:"ยกเลิก")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var error:NSDictionary?
        NSAppleScript(source:"do shell script \"/usr/bin/pmset -a sleep 0 autorestart 1\" with administrator privileges")?.executeAndReturnError(&error)
        message = error == nil ? "ตั้งค่าพลังงานแล้ว" : "ตั้งค่าไม่สำเร็จหรือถูกยกเลิก"
    }
    static func lanAddresses() -> [String] {
        var pointer:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0 else { return [] }; defer { freeifaddrs(pointer) }
        var result:[String] = [], current = pointer
        while let item = current {
            defer { current = item.pointee.ifa_next }
            guard let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating:0,count:Int(NI_MAXHOST))
            if getnameinfo(address,socklen_t(address.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST) == 0 {
                let text = String(cString:host)
                if text != "127.0.0.1" { result.append(text) }
            }
        }
        return Array(Set(result)).sorted()
    }
}


struct SiteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: HostingModel
    @State var site: HostingSite
    @State var domainText: String
    @State var asDefault: Bool
    @State private var error = ""
    init(model:HostingModel,site:HostingSite) {
        self.model = model; _site = State(initialValue:site)
        _domainText = State(initialValue:site.domains.joined(separator:", "))
        _asDefault = State(initialValue:model.config.sites.isEmpty || model.config.defaultSiteID == site.id)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text("ตั้งค่า Hosting").font(.title.bold())
            TextField("ชื่อเว็บไซต์",text:$site.name)
            HStack {
                TextField("โฟลเดอร์ไฟล์เว็บ",text:$site.folder)
                Button("เลือกโฟลเดอร์") {
                    let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url { site.folder = url.path }
                }
            }
            Text("เลือกโฟลเดอร์ที่มี index.html เช่น dist หรือ build ไฟล์ในโฟลเดอร์นี้จะเปิดให้ผู้เข้าชมอ่านได้").font(.callout).foregroundStyle(.secondary)
            TextField("โดเมน เช่น example.com, www.example.com",text:$domainText)
            Text("แยกโดเมนด้วย comma ต้องตั้ง DNS ให้ชี้ Public IP ของคุณด้วย").font(.callout).foregroundStyle(.secondary)
            Toggle("ใช้เป็นเว็บไซต์หลักเมื่อเข้าผ่าน IP",isOn:$asDefault)
            Toggle("เปิดให้บริการเว็บไซต์นี้",isOn:$site.enabled)
            Toggle("SPA fallback: เส้นทางที่ไม่มีนามสกุลใช้ index.html",isOn:$site.spa)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack { Spacer(); Button("ยกเลิก") { dismiss() }; Button("บันทึก Hosting") {
                do {
                    site.domains = try domainText.split(whereSeparator:{$0 == "," || $0 == "\n"}).map{try HostingValidation.domain(String($0))}
                    try model.saveSite(site,asDefault:asDefault); dismiss()
                } catch { self.error = error.localizedDescription }
            }.buttonStyle(.borderedProminent) }
        }.padding(28).frame(width:620).textFieldStyle(.roundedBorder)
    }
}

struct TunnelPanel:View {
    @ObservedObject var model:HostingModel
    @ObservedObject var tunnel:TunnelController
    @State private var preferences = TunnelPreferences()
    @State private var token = ""
    @State private var showDetails = false
    var body:some View {
        GroupBox("ลิงก์สำหรับคนทั่วไป · Public URL") {
            VStack(alignment:.leading,spacing:14) {
                Picker("รูปแบบ",selection:$preferences.mode) { Text("ลิงก์ชั่วคราว ไม่ต้องมีบัญชี").tag(TunnelMode.quick); Text("โดเมนถาวร / Named Tunnel").tag(TunnelMode.named) }.pickerStyle(.segmented).disabled(tunnel.active)
                Picker("เว็บไซต์ที่ต้องการแชร์",selection:$preferences.siteID) {
                    Text("เลือกเว็บไซต์").tag("")
                    ForEach(model.config.sites.filter{$0.enabled}) { site in Text(site.name).tag(site.id) }
                }.disabled(tunnel.active)
                if preferences.mode == .named {
                    TextField("โดเมน เช่น www.example.com",text:$preferences.hostname).disabled(tunnel.active)
                    SecureField("Tunnel token (บันทึกใน Keychain; เว้นว่างเพื่อใช้ตัวเดิม)",text:$token).disabled(tunnel.active)
                    Text("ใน Cloudflare สร้าง Tunnel และ Published hostname ให้ Service ชี้ http://127.0.0.1:\(model.config.httpPort) จากนั้นใส่ token ที่นี่ DNS/โดเมนยังต้องตั้งในบัญชี Cloudflare ของคุณ").font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("เปิด Cloudflare") { NSWorkspace.shared.open(URL(string:"https://dash.cloudflare.com/")!) }
                        Button("ลบ token ที่บันทึก",role:.destructive) { do { try SecretStore.delete("named-tunnel"); model.message = "ลบ token แล้ว" } catch { model.message = error.localizedDescription } }.disabled(tunnel.active)
                    }
                }
                Toggle("ลองเชื่อมต่อใหม่อัตโนมัติเมื่อหลุด (สูงสุด 5 ครั้ง)",isOn:$preferences.reconnect).disabled(tunnel.active)
                Toggle("เปิด Tunnel นี้เมื่อ Server เริ่มสำเร็จ",isOn:$preferences.autoStart).disabled(tunnel.active)
                HStack {
                    Button("บันทึกการตั้งค่า") { save() }.disabled(tunnel.active)
                    Button(tunnel.active ? "ปิดการแชร์" : "เปิดแชร์และสร้าง URL") {
                        if tunnel.active { tunnel.stop() }
                        else if save() { model.startSavedTunnel() }
                    }.buttonStyle(.borderedProminent).disabled(!tunnel.active && (!model.running || preferences.siteID.isEmpty))
                    if !model.running { Text("กด Start Server ก่อน").foregroundStyle(.secondary) }
                }
                Label(tunnel.status,systemImage:tunnel.verified ? "checkmark.circle.fill" : "network").foregroundStyle(tunnel.verified ? .green : .secondary)
                if let url = tunnel.publicURL {
                    Text(url.absoluteString).font(.system(size:18,weight:.semibold,design:.monospaced)).textSelection(.enabled)
                    HStack {
                        Button("คัดลอกลิงก์ให้คนอื่น") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString,forType:.string) }.disabled(!tunnel.verified)
                        Button("เปิดทดสอบ") { NSWorkspace.shared.open(url) }
                    }
                    if let date = tunnel.checkedAt { Text("ตรวจผ่านล่าสุด: " + date.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary) }
                }
                Text(preferences.mode == .quick ? "ลิงก์ชั่วคราวจะเปลี่ยนเมื่อเชื่อมต่อ Tunnel ใหม่ เหมาะกับทดลองและแชร์ชั่วคราว" : "Named Tunnel ใช้โดเมนเดิมได้เมื่อเชื่อมต่อใหม่ ไม่ต้องเปิดพอร์ตเราเตอร์").font(.callout).foregroundStyle(.secondary)
                Text("ครั้งแรกดาวน์โหลดตัวเชื่อมต่ออัตโนมัติ ผู้ที่มี URL เข้าชมเว็บที่เลือกได้ ปิดเฉพาะหน้าต่างยังให้บริการต่อ; Stop Server หรือ Quit จะหยุดแชร์").font(.callout).foregroundStyle(.secondary)
                DisclosureGroup("รายละเอียดการเชื่อมต่อ",isExpanded:$showDetails) { ScrollView { Text(tunnel.details.isEmpty ? "ยังไม่มีรายละเอียด" : tunnel.details).font(.system(size:11,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(height:150) }
            }.padding(12)
        }.onAppear {
            preferences = model.tunnelPreferences
            if preferences.siteID.isEmpty { preferences.siteID = model.config.defaultSiteID ?? model.config.sites.first(where:{$0.enabled})?.id ?? "" }
        }
    }
    @discardableResult func save() -> Bool {
        do { try model.saveTunnelPreferences(preferences,token:token); token = ""; model.message = "บันทึกการตั้งค่า Tunnel แล้ว"; return true }
        catch { model.message = error.localizedDescription; return false }
    }
}

struct PublicURLSummary:View {
    @ObservedObject var tunnel:TunnelController
    var body:some View {
        GroupBox {
            VStack(alignment:.leading,spacing:10) {
                Label(tunnel.verified ? "ลิงก์ที่คนทั่วไปเปิดได้" : "ยังไม่มีลิงก์สาธารณะที่ตรวจผ่าน",systemImage:tunnel.verified ? "globe" : "network").font(.headline)
                if let url = tunnel.publicURL {
                    Text(url.absoluteString).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                    Button("คัดลอก URL") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString,forType:.string) }.disabled(!tunnel.verified)
                }
                Text(tunnel.active ? tunnel.status : "เปิด Network & Domains แล้วเลือก เปิดแชร์และสร้าง URL ใช้ได้ผ่านฮอตสปอต").font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
        }
    }
}

struct NetworkSettings: View {
    @ObservedObject var model:HostingModel
    @State private var httpPort = "8088"
    @State private var httpsPort = "8443"
    @State private var lan = true
    @State private var tls = false
    @State private var automatic = true
    var body: some View {
        VStack(alignment:.leading,spacing:22) {
            Text("Network & Domains").font(.largeTitle.bold())
            TunnelPanel(model:model,tunnel:model.tunnel)
            Text("ทุกโดเมนเข้า IP เดียวกัน แล้ว MiniServe เลือก Hosting จากชื่อโดเมนที่ผู้เข้าชมเรียก").foregroundStyle(.secondary)
            GroupBox("Server configuration") {
                VStack(alignment:.leading,spacing:16) {
                    HStack { Text("HTTP port").frame(width:130,alignment:.leading); TextField("8088",text:$httpPort).frame(width:120); Text("HTTPS port"); TextField("8443",text:$httpsPort).frame(width:120) }
                    Toggle("รับการเชื่อมต่อจาก LAN / Router (ทุก IPv4 interface)",isOn:$lan)
                    Toggle("เปิด HTTPS ด้วย certificate ของคุณ",isOn:$tls)
                    Toggle("Start Server อัตโนมัติเมื่อเปิดแอป",isOn:$automatic)
                    HStack {
                        Button("นำเข้า certificate .p12") { model.importCertificate() }
                        Spacer()
                        Button("บันทึกและใช้การตั้งค่า") {
                            var changed = model.config
                            changed.httpPort = Int(httpPort) ?? 0; changed.httpsPort = Int(httpsPort) ?? 0
                            changed.allowLAN = lan; changed.tlsEnabled = tls; changed.autoStart = automatic
                            do { try model.save(changed,restart:true); model.message = "บันทึกการตั้งค่าแล้ว" }
                            catch { model.message = error.localizedDescription }
                        }.buttonStyle(.borderedProminent)
                    }
                    Text("HTTPS ใช้ certificate เดียวที่ครอบคลุมโดเมนทั้งหมด (SAN / wildcard) ยังไม่มีระบบออกหรือต่ออายุ certificate อัตโนมัติ").font(.callout).foregroundStyle(.secondary)
                }.padding(12)
            }
            GroupBox("ทางเลือก: Public IP / Router — ไม่ต้องตั้งเมื่อใช้ Tunnel") {
                VStack(alignment:.leading,spacing:14) {
                    Text("LAN IP ของ Mac: \(HostingModel.lanAddresses().joined(separator:", "))").textSelection(.enabled)
                    HStack { TextField("Public IPv4 ของคุณ",text:$model.publicIP); Button("ตรวจ Public IP") { model.fetchPublicIP() } }
                    Text("1. จอง LAN IP ให้ Mac ในเราเตอร์ และอนุญาต MiniServe ใน macOS Firewall")
                    Text("2. ตั้ง Port Forward: TCP 80 → Mac:\(model.config.httpPort) และ TCP 443 → Mac:\(model.config.httpsPort) เมื่อเปิด HTTPS")
                    Text("3. ที่ผู้ให้บริการ DNS สร้าง A record ของแต่ละโดเมน → \(model.publicIP.isEmpty ? "Public IPv4" : model.publicIP)")
                    Text("4. ใช้มือถือปิด Wi-Fi แล้วลอง http://PUBLIC-IP และโดเมนของคุณ")
                    Text("Public IP ที่ตรวจพบไม่ได้ยืนยันว่าเราเตอร์รับจากภายนอกได้ หาก WAN IP เป็น private IP / CGNAT ใช้ Public URL ผ่าน Tunnel ด้านบนได้ หรือขอ Public IP จาก ISP หากต้องการเชื่อมตรง").foregroundStyle(.orange)
                    Text("สถานะภายนอก: ยังไม่ได้ยืนยัน · แอปไม่เปลี่ยน DNS หรือ Port Forward ของเราเตอร์ให้อัตโนมัติ").font(.callout).foregroundStyle(.secondary)
                }.padding(12)
            }
            GroupBox("Domain mappings") {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(model.config.sites) { site in
                        HStack { Text(site.domains.isEmpty ? "ยังไม่มีโดเมน" : site.domains.joined(separator:", ")).frame(maxWidth:.infinity,alignment:.leading); Image(systemName:"arrow.right"); Text(site.name).frame(width:160,alignment:.leading) }
                        Divider()
                    }
                    Text("โดเมนที่ไม่ได้ตั้งไว้จะตอบ 404 ส่วนการเข้าผ่าน IP จะใช้เว็บหลักที่เลือกไว้").font(.callout).foregroundStyle(.secondary)
                }.padding(12)
            }
        }.textFieldStyle(.roundedBorder).onAppear {
            httpPort = String(model.config.httpPort); httpsPort = String(model.config.httpsPort)
            lan = model.config.allowLAN; tls = model.config.tlsEnabled; automatic = model.config.autoStart
        }
    }
}

struct HostingDashboard: View {
    @ObservedObject var model:HostingModel
    @State private var selection = "hosting"
    @State private var editing: HostingSite?
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:24) {
                HStack { Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:44,height:44); VStack(alignment:.leading) { Text("MiniServe").font(.title2.bold()); Text("NATIVE HOSTING").font(.caption).tracking(2) } }.padding(.bottom,25)
                sidebar("Hosting",icon:"square.stack.3d.up",id:"hosting")
                sidebar("Network & Domains",icon:"network",id:"network")
                sidebar("Customer Portal",icon:"person.2",id:"portal")
                sidebar("Backups",icon:"externaldrive",id:"backups")
                sidebar("Access logs",icon:"text.alignleft",id:"logs")
                Spacer()
                Text("v\(model.version) · Apple Silicon").font(.caption).foregroundStyle(.secondary)
                Text("ปิดหน้าต่างแล้วเว็บยังทำงาน\nQuit แอปจะหยุดทุกเว็บ").font(.callout)
                if model.loadFailed { Button("กู้ configuration ก่อนหน้า") { model.recoverConfig() } }
                Menu("การตั้งค่า Mac") {
                    Button("เปิด / ปิด เริ่มเมื่อเข้าสู่ระบบ") { model.loginItem() }
                    Button("ตั้งค่าเครื่องไม่ให้หลับ…") { model.power() }
                    Divider()
                    Button("ตรวจหาอัปเดต") { model.checkForUpdate(); if model.update == nil { model.message = "ใช้เวอร์ชันล่าสุดอยู่แล้ว" } }
                    if SelfUpdate.hasPrevious { Button("กลับไปเวอร์ชันก่อนหน้า…") { model.rollbackUpdate() } }
                }
            }.padding(24).frame(width:245).frame(maxHeight:.infinity).background(LinearGradient(colors:[Color(red:0.09,green:0.39,blue:0.30),Color(red:0.04,green:0.20,blue:0.16)],startPoint:.top,endPoint:.bottom)).foregroundStyle(.white)
            VStack(spacing:0) {
                HStack {
                    Circle().fill(model.running ? Color.green : Color.gray).frame(width:8,height:8)
                    Text(model.status).font(.callout)
                    Spacer()
                    if model.starting { ProgressView().controlSize(.small) }
                    Button(model.running || model.starting ? "Stop Server" : "Start Server") {
                        if model.running || model.starting { model.stop() } else { model.start() }
                    }.buttonStyle(.borderedProminent).tint(model.running ? .orange : .green).disabled(model.busy)
                }.padding(20).background(.bar)
                Divider()
                if let update = model.update {
                    HStack(spacing:12) {
                        Image(systemName:"arrow.down.circle.fill").font(.title2).foregroundStyle(.white)
                        VStack(alignment:.leading,spacing:2) {
                            Text("มีเวอร์ชันใหม่พร้อมแล้ว · \(update.version)").font(.headline).foregroundStyle(.white)
                            Text(SelfUpdate.canReplaceSelf ? "build \(update.buildID ?? "-") · อัปเดตแล้วแอปจะเปิดใหม่เอง" : "ต้องติดตั้ง MiniServe-Latest.pkg ใหม่หนึ่งครั้งเพื่อเปิดการอัปเดตในตัว").font(.caption).foregroundStyle(.white.opacity(0.85))
                        }
                        Spacer()
                        Button("อัปเดตและเปิดใหม่") { model.installUpdate() }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(Color(red:0.09,green:0.39,blue:0.30)).disabled(!SelfUpdate.canReplaceSelf || model.busy)
                    }
                    .padding(.horizontal,20).padding(.vertical,12)
                    .background(LinearGradient(colors:[Color(red:0.09,green:0.39,blue:0.30),Color(red:0.13,green:0.50,blue:0.38)],startPoint:.leading,endPoint:.trailing))
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:24) {
                        switch selection {
                        case "network": NetworkSettings(model:model)
                        case "portal": CustomerPortalView(controller:model.portal)
                        case "backups": backupsView
                        case "logs": logsView
                        default: hostingView
                        }
                    }.padding(30).frame(maxWidth:.infinity,alignment:.leading)
                }
                if !model.message.isEmpty {
                    Divider()
                    HStack(alignment:.top) { Image(systemName:"info.circle"); Text(model.message).textSelection(.enabled); Spacer(); Button("ปิด") { model.message = "" } }.font(.callout).padding(14).background(Color.green.opacity(0.07))
                }
            }
        }.sheet(item:$editing) { SiteEditor(model:model,site:$0) }
    }
    func sidebar(_ title:String,icon:String,id:String) -> some View {
        Button { selection = id } label: {
            Label(title,systemImage:icon).frame(maxWidth:.infinity,alignment:.leading).padding(12).background(selection == id ? Color.white.opacity(0.13) : .clear).cornerRadius(9)
        }.buttonStyle(.plain)
    }
    var hostingView: some View {
        VStack(alignment:.leading,spacing:24) {
            HStack {
                VStack(alignment:.leading,spacing:8) { Text("Your Mac. Your hosting.").font(.largeTitle.bold()); Text("หลายเว็บไซต์ หลายโดเมน จัดการได้ในแอปเดียว").foregroundStyle(.secondary) }
                Spacer()
                Button("เพิ่ม Hosting") { editing = HostingSite(name:"",folder:"") }.buttonStyle(.borderedProminent).disabled(model.busy || model.loadFailed)
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:170))],spacing:16) {
                metric("เว็บไซต์ที่เปิด",value:"\(model.config.sites.filter{$0.enabled}.count)")
                metric("HTTP port",value:"\(model.config.httpPort)")
                metric("HTTPS",value:model.config.tlsEnabled ? "\(model.config.httpsPort)" : "ยังไม่เปิด")
                metric("Requests",value:"\(model.requests)")
                metric("CPU ของ MiniServe",value:String(format:"%.1f%%",model.cpuPercent))
                metric("RAM สูงสุดของแอป",value:"\(model.peakMemoryMB) MB")
            }
            PublicURLSummary(tunnel:model.tunnel)
            Text("Static hosting สำหรับ HTML / CSS / JS รวมถึงเว็บที่ build แล้ว เช่น React และ Vue").font(.callout).foregroundStyle(.secondary)
            ForEach(model.config.sites) { site in
                GroupBox {
                    VStack(alignment:.leading,spacing:15) {
                        HStack {
                            Image(systemName:"globe").font(.title2).foregroundStyle(.green)
                            Text(site.name).font(.title2.bold())
                            if model.config.defaultSiteID == site.id { Text("IP DEFAULT").font(.caption.bold()).padding(5).background(Color.green.opacity(0.1)).cornerRadius(4) }
                            Spacer()
                            Text(!site.enabled ? "Paused" : model.running ? "Serving" : "Server stopped").foregroundStyle(site.enabled && model.running ? .green : .secondary)
                        }
                        Text(site.domains.isEmpty ? "ยังไม่ผูกโดเมน" : site.domains.joined(separator:"  ·  ")).font(.headline).textSelection(.enabled)
                        Text(site.folder).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        HStack {
                            Button("เปิดเว็บ") { model.openSite(site) }.disabled(!model.running || !site.enabled)
                            Button("ทดสอบ route") { model.testSite(site) }.disabled(!model.running)
                            Button("แก้ไข / Domain") { editing = site }.disabled(model.busy)
                            Button(site.enabled ? "พักเว็บ" : "เปิดเว็บ") { model.toggle(site) }.disabled(model.busy)
                            Spacer()
                            Button("นำออก",role:.destructive) { model.remove(site) }.disabled(model.busy)
                        }
                    }.padding(16)
                }
            }
            if model.config.sites.isEmpty { Text("เพิ่ม Hosting แล้วเลือกโฟลเดอร์เว็บเพื่อเริ่มต้น").padding(40) }
            Text("เข้าผ่าน IP บนเครื่อง: http://127.0.0.1:\(model.config.httpPort)\nเข้าจากนอกบ้าน: เปิด Tunnel ในหน้า Network & Domains เพื่อรับ URL สาธารณะ").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
    func metric(_ label:String,value:String) -> some View {
        VStack(alignment:.leading,spacing:12) { Text(label).foregroundStyle(.secondary).font(.callout); Text(value).font(.title.bold()) }.frame(maxWidth:.infinity,alignment:.leading).padding(20).background(Color(nsColor:.controlBackgroundColor)).cornerRadius(12)
    }
    var backupsView: some View {
        VStack(alignment:.leading,spacing:20) {
            HStack { Text("Backups").font(.largeTitle.bold()); Spacer(); if model.busy { ProgressView().controlSize(.small) }; Button("สำรองตอนนี้") { model.backup() }.disabled(model.busy).buttonStyle(.borderedProminent) }
            Toggle("สำรองทุก 24 ชั่วโมงขณะแอปเปิดอยู่",isOn:Binding(get:{model.config.dailyBackup},set:{ value in var config = model.config; config.dailyBackup = value; do { try model.save(config) } catch { model.message = error.localizedDescription } }))
            Text("สำรองไฟล์เว็บทุกโฟลเดอร์และ domain mappings บน Mac เครื่องนี้ ควรคัดลอกไปอีกดิสก์ด้วย ไฟล์ .p12 และรหัสผ่าน Keychain ไม่รวมใน backup").foregroundStyle(.secondary)
            HStack {
                Text("เก็บ backup ล่าสุด (0 = ไม่ลบอัตโนมัติ)")
                Stepper("\(model.maintenance.backupKeep)",value:$model.maintenance.backupKeep,in:0...100).onChange(of:model.maintenance.backupKeep) { _ in model.persistMaintenance() }
            }
            if !model.maintenance.lastError.isEmpty { Text("สำรองครั้งล่าสุดไม่สำเร็จ: " + model.maintenance.lastError).foregroundStyle(.orange) }
            Text("ตรวจพื้นที่และ checksum ก่อนกู้คืน ลบ backup เก่าตามจำนวนที่เลือกเฉพาะหลังสร้างชุดใหม่สำเร็จ ระหว่างสำรองควรหยุดแก้ไขไฟล์ต้นฉบับ ไม่รองรับ symlink").font(.callout).foregroundStyle(.secondary)
            ForEach(model.backups,id:\.path) { backup in
                HStack { Text(backup.lastPathComponent).textSelection(.enabled); Spacer(); Button("เปิดโฟลเดอร์") { NSWorkspace.shared.open(backup) }; Button("กู้คืน") { model.restore(backup) }.disabled(model.busy) }.padding(14).background(Color(nsColor:.controlBackgroundColor)).cornerRadius(8)
            }
            if model.backups.isEmpty { Text("ยังไม่มีข้อมูลสำรอง").foregroundStyle(.secondary).padding(.top,30) }
        }
    }
    var logsView: some View {
        VStack(alignment:.leading,spacing:20) {
            HStack { Text("Access logs").font(.largeTitle.bold()); Spacer(); Button("ล้างเฉพาะหน้าจอ") { model.logs.removeAll() } }
            Text("แสดง 500 รายการล่าสุด · เก็บ log ลงดิสก์และหมุนไฟล์อัตโนมัติ").foregroundStyle(.secondary)
            Text(model.logs.isEmpty ? "ยังไม่มีคำขอ" : model.logs.reversed().joined(separator:"\n")).font(.system(size:13,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(18).background(Color(nsColor:.textBackgroundColor)).cornerRadius(10)
        }
    }
}

final class AppDelegate:NSObject,NSApplicationDelegate {
    static var onExit:(()->Void)?
    static var updating = false
    func applicationWillTerminate(_ notification:Notification) { AppDelegate.onExit?() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if AppDelegate.updating { return .terminateNow }
        if ProcessInfo.processInfo.environment["MINISERVE_LAUNCH_TOKEN"] != nil && !ManagedLaunch.completed { return .terminateNow }
        let alert = NSAlert(); alert.messageText = "Quit MiniServe และหยุดให้บริการทุกเว็บไซต์?"
        alert.informativeText = "หากต้องการซ่อนแอปและให้เว็บทำงานต่อ ให้ปิดเฉพาะหน้าต่าง"
        alert.addButton(withTitle:"Quit และหยุดเว็บ"); alert.addButton(withTitle:"ยกเลิก")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}

@main struct MiniServeApp:App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = HostingModel()
    var body:some Scene {
        WindowGroup("MiniServe") { HostingDashboard(model:model).frame(minWidth:1060,minHeight:720).onAppear { AppDelegate.onExit = { model.stop() } } }.defaultSize(width:1280,height:860)
        .commands { CommandGroup(replacing:.appInfo) { Button("About MiniServe") { NSApplication.shared.orderFrontStandardAboutPanel() } } }
    }
}
