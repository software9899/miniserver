import SwiftUI
import AppKit

@MainActor final class PortalController:ObservableObject {
    @Published var running = false
    @Published var starting = false
    @Published var busy = false
    @Published var status = "ยังไม่เปิด Customer Portal"
    @Published var message = ""
    @Published var settings = PortalSettings()
    @Published var recoveryCode = ""
    @Published var receivingAccount = PortalBankAccount(bank:"",name:"",number:"")
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MiniServe")
    var root:URL { base.appendingPathComponent("customer-portal") }
    var store:PortalStore?
    let panelTunnel = TunnelController()
    let sitesTunnel = TunnelController()
    private var exposure:PortalExposure?
    private var panel:NativeHostingServer?, sites:NativeHostingServer?
    private var generation = UUID()
    private var ready = Set<String>()
    private var activeSettings:PortalSettings?
    private var proofs:[PortalLocalProof] = []
    private var verification:Task<Void,Never>?
    @Published private(set) var checking = false
    var localPanelOrigin:String { (activeSettings ?? settings).localPanelOrigin }
    var localSitesOrigin:String { (activeSettings ?? settings).localSitesOrigin }
    init() {
        if let data = try? Data(contentsOf:base.appendingPathComponent("portal-settings.json")), let saved = try? JSONDecoder().decode(PortalSettings.self,from:data) { settings = saved }
    }
    func start() {
        guard !running, !starting else { return }
        do {
            try settings.validate()
            try JSONEncoder().encode(settings).write(to:base.appendingPathComponent("portal-settings.json"),options:.atomic)
            let ports = settings
            activeSettings = ports
            let panelProof = PortalLocalProof(port:ports.panelPort,role:"portal")
            let sitesProof = PortalLocalProof(port:ports.sitesPort,role:"customer-sites")
            proofs = [panelProof,sitesProof]
            let store = try PortalStore(root:root)
            receivingAccount = store.bankAccount() ?? PortalBankAccount(bank:"",name:"",number:"")
            guard let web = Bundle.main.resourceURL?.appendingPathComponent("portal"), FileManager.default.fileExists(atPath:web.appendingPathComponent("index.html").path) else { throw HostingError("ไม่พบไฟล์ Customer Portal ในแอปรุ่นนี้") }
            let api = PortalAPI(store:store,web:web,port:ports.panelPort,publicOrigin:ports.panelOrigin,previewOrigin:ports.sitesOrigin.isEmpty ? ports.localSitesOrigin : ports.sitesOrigin)
            var config = HostingConfig(); config.allowLAN = false; config.httpPort = ports.panelPort; config.httpsPort = ports.panelPort == 65535 ? 65534 : 65535
            let panel = NativeHostingServer(config:config); panel.maxRequestBody = 10_000_000; panel.connectionLimit = 8; panel.allowEndpointReuse = false; panel.requestHandler = { panelProof.respond($0) ?? api.handle($0) }
            config.httpPort = ports.sitesPort; config.httpsPort = ports.sitesPort == 65535 ? 65534 : 65535
            let sites = NativeHostingServer(config:config); sites.allowEndpointReuse = false; sites.requestHandler = { request in
                let exposed = api.exposure.snapshot()
                return sitesProof.respond(request) ?? PortalExposure.proof(request,exposed.3) ?? store.serve(request,previewHost:URL(string:exposed.1)?.host)
            }
            exposure = api.exposure
            panelTunnel.onRoute = { [weak exposure = api.exposure] in exposure?.setPanel($0) }
            sitesTunnel.onRoute = { [weak exposure = api.exposure] in exposure?.setSites($0) }
            self.store = store; self.panel = panel; self.sites = sites
            let token = UUID(); generation = token; ready = []; starting = true; status = "กำลังเปิด Portal…"
            for (name,server) in [("panel",panel),("sites",sites)] {
                server.onState = { [weak self] success,text in
                    Task { @MainActor in
                        guard let self, self.generation == token else { return }
                        if success {
                            self.ready.insert(name)
                            if self.ready.count == 2 { self.verifyLocal() }
                        } else {
                            let port = name == "panel" ? ports.panelPort : ports.sitesPort
                            self.stop(); self.message = "เริ่ม \(name) ที่พอร์ต \(port) ไม่สำเร็จ: \(text) หากมีบริการอื่นใช้พอร์ตนี้ ให้เปลี่ยนพอร์ตในหน้านี้แล้วเริ่มใหม่"
                        }
                    }
                }
                try server.start()
            }
        } catch { stop(); message = error.localizedDescription }
    }
    func verifyLocal(openBrowser:Bool = false) {
        guard activeSettings != nil, proofs.count == 2, !checking else { return }
        let token = generation, pending = proofs, destination = localPanelOrigin
        checking = true
        status = "กำลังยืนยันว่า URL ทั้งสองเป็นของ MiniServe…"
        verification = Task { [weak self] in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [:]
            configuration.timeoutIntervalForRequest = 2
            configuration.timeoutIntervalForResource = 3
            let session = URLSession(configuration:configuration)
            defer { session.invalidateAndCancel() }
            var valid = false
            for _ in 0..<3 {
                if Task.isCancelled { return }
                do {
                    for proof in pending {
                        var request = URLRequest(url:proof.url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:2)
                        request.setValue("no-cache",forHTTPHeaderField:"Cache-Control")
                        let (body,response) = try await session.data(for:request)
                        guard let http = response as? HTTPURLResponse, http.url == proof.url, proof.matches(status:http.statusCode,body:body) else { throw HostingError("URL ไม่ได้ตอบจาก MiniServe ตัวนี้") }
                    }
                    valid = true; break
                } catch { }
                try? await Task.sleep(nanoseconds:300_000_000)
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.checking = false
            if valid {
                self.running = true; self.starting = false
                self.status = "Customer Portal พร้อมใช้งาน · ตรวจยืนยัน URL แล้ว"
                self.message = ""
                if openBrowser, let url = URL(string:destination) { NSWorkspace.shared.open(url) }
            } else {
                self.stop()
                self.message = "ตรวจยืนยัน MiniServe ที่ \(destination) ไม่ผ่าน จึงไม่เปิดเบราว์เซอร์หรือแชร์ URL กรุณาเปลี่ยนพอร์ตถ้ามีแอปอื่นใช้อยู่ แล้วกดเริ่มใหม่"
            }
        }
    }
    func openPortal() { guard running, !checking else { return }; verifyLocal(openBrowser:true) }
    func stopSharing() {
        panelTunnel.stop(); sitesTunnel.stop(); exposure?.useQuick(false)
    }
    func shareQuick() {
        guard running, !checking, let ports = activeSettings, ports.panelOrigin.isEmpty else { return }
        exposure?.useQuick(true)
        panelTunnel.start(port:ports.panelPort,siteID:UUID().uuidString,root:base.appendingPathComponent("portal-tools/panel"))
        sitesTunnel.start(port:ports.sitesPort,siteID:UUID().uuidString,root:base.appendingPathComponent("portal-tools/sites"))
    }
    func stop() {
        verification?.cancel(); verification = nil; checking = false
        stopSharing(); exposure = nil; proofs = []; activeSettings = nil
        generation = UUID(); panel?.stop(); sites?.stop(); panel = nil; sites = nil; store = nil
        ready = []; running = false; starting = false; status = "Customer Portal หยุดทำงาน"
    }
    func saveSettings() {
        guard !running, !starting else { message = "หยุด Portal ก่อนเปลี่ยนโดเมน"; return }
        do { try settings.validate(); try JSONEncoder().encode(settings).write(to:base.appendingPathComponent("portal-settings.json"),options:.atomic); message = "บันทึกโดเมนแล้ว ต้องตั้ง Named Tunnel และ DNS ให้ตรงกันก่อนเข้าจากภายนอก" }
        catch { message = error.localizedDescription }
    }
    func saveReceivingAccount() {
        guard let store else { message = "เปิด Portal ก่อนตั้งบัญชีรับโอน"; return }
        do { try store.configureBank(receivingAccount); message = "บันทึกบัญชีรับโอนแล้ว คำสั่งซื้อใหม่จะใช้บัญชีนี้" }
        catch let error as PortalFailure { message = error.message }
        catch { message = error.localizedDescription }
    }
    func resetTestAccount(email:String) {
        guard let store, !busy else { message = "เปิด Portal ก่อนล้างบัญชีลูกค้า"; return }
        let address = email.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        let alert = NSAlert()
        alert.messageText = "ลบบัญชีลูกค้า \(address)?"
        alert.informativeText = "ลบจากระบบที่กำลังใช้ รวม session คำสั่งซื้อ แพ็กเกจและเว็บไซต์ โดยสำรองไว้ก่อน บัญชีที่แอดมินเคยรับรองยอดจริงจะลบด้วยวิธีนี้ไม่ได้"
        alert.addButton(withTitle:"ลบบัญชีลูกค้า"); alert.addButton(withTitle:"ยกเลิก")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy = true
        Task {
            do {
                try await Task.detached { try store.resetTestAccount(email:address) }.value
                message = "ลบบัญชีลูกค้า \(address) แล้ว สมัครด้วยอีเมลเดิมและเริ่มซื้อแพ็กเกจใหม่ได้ สำเนาก่อนลบอยู่ข้างโฟลเดอร์ customer-portal"
            } catch let failure as PortalFailure { message = failure.message }
            catch { message = error.localizedDescription }
            busy = false
        }
    }
    func createAdmin(email:String,password:String) {
        guard let store, !busy else { message = "เปิด Portal ก่อนสร้างบัญชีผู้ดูแล"; return }
        busy = true; recoveryCode = ""
        Task {
            do {
                let result = try await Task.detached { try store.register(email:email,password:password,admin:true) }.value
                recoveryCode = result["recoveryCode"] as? String ?? ""; message = "สร้างบัญชีผู้ดูแลแล้ว ใช้อีเมลและรหัสผ่านนี้เข้าสู่เว็บ เก็บรหัสกู้คืนไว้"
            } catch let error as PortalFailure { message = error.message }
            catch { message = error.localizedDescription }
            busy = false
        }
    }
    func backup() {
        guard let store, !busy else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "MiniServe-Portal-"+String(Int(Date().timeIntervalSince1970))+".miniserveportalbackup"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            do { try await Task.detached { try store.snapshot(to:url) }.value; message = "สำรองบัญชี แพ็กเกจ และไฟล์เว็บครบแล้ว ไม่รวม session ที่ล็อกอินอยู่" }
            catch { message = error.localizedDescription }
            busy = false
        }
    }
    func restore() {
        guard !busy, !running, !starting else { message = "หยุด Portal ก่อนกู้คืน"; return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.message = "เลือกโฟลเดอร์ .miniserveportalbackup"
        guard panel.runModal() == .OK, let source = panel.url else { return }
        let alert = NSAlert(); alert.messageText = "กู้ข้อมูล Customer Portal จากสำเนานี้?"; alert.informativeText = "ข้อมูลปัจจุบันจะถูกเก็บไว้ในโฟลเดอร์ก่อนกู้คืน ลูกค้าต้องเข้าสู่ระบบใหม่"; alert.addButton(withTitle:"กู้คืน"); alert.addButton(withTitle:"ยกเลิก")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy = true; let target = root
        Task {
            do { try await Task.detached { try PortalStore.restore(from:source,to:target) }.value; message = "กู้ข้อมูลแล้ว เปิด Portal เพื่อตรวจสอบก่อนใช้งานต่อ" }
            catch { message = error.localizedDescription }
            busy = false
        }
    }
}

struct CustomerPortalView:View {
    @ObservedObject var controller:PortalController
    @State private var email = ""
    @State private var password = ""
    @State private var resetEmail = ""
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            Text("Customer Portal").font(.largeTitle.bold())
            Text("เว็บสมัครสมาชิก เลือกแพ็กเกจ แจ้งโอนเงิน รอผู้ดูแลอนุมัติ และจัดการ Static Hosting").foregroundStyle(.secondary)
            GroupBox("เปิดเว็บทดลอง") {
                VStack(alignment:.leading,spacing:14) {
                    Label(controller.status,systemImage:controller.running ? "checkmark.circle.fill" : "circle").foregroundStyle(controller.running ? .green : .secondary)
                    HStack {
                        Text("พอร์ต Portal")
                        TextField("18090",value:$controller.settings.panelPort,format:.number.grouping(.never)).frame(width:110)
                        Text("พอร์ตเว็บลูกค้า")
                        TextField("18091",value:$controller.settings.sitesPort,format:.number.grouping(.never)).frame(width:110)
                    }.disabled(controller.running || controller.starting)
                    if controller.running {
                        Text("หน้าเว็บลูกค้า: \(controller.localPanelOrigin)\nเว็บที่ลูกค้าเผยแพร่: \(controller.localSitesOrigin)/sites/<ชื่อเว็บ>/").textSelection(.enabled)
                    } else {
                        Text("กดเริ่มและรอตรวจยืนยัน URL ก่อนเปิดเว็บ พอร์ต 8090 อาจเป็นของบริการอื่นในเครื่อง").font(.callout).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(controller.running || controller.starting ? "หยุด Portal" : "เริ่ม Customer Portal") { if controller.running || controller.starting { controller.stop() } else { controller.start() } }.buttonStyle(.borderedProminent).disabled(controller.busy)
                        Button("เปิดเว็บ Customer Portal") { controller.openPortal() }.disabled(!controller.running || controller.checking)
                        if controller.busy || controller.starting { ProgressView().controlSize(.small) }
                    }
                    Text("ผู้ดูแลต้องตรวจยอดจากบัญชีธนาคารก่อน Activate ระบบไม่ตรวจเงินเข้าให้อัตโนมัติ").font(.callout).foregroundStyle(.orange)
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            }
            PortalShareView(controller:controller,panel:controller.panelTunnel,sites:controller.sitesTunnel)
            GroupBox("บัญชีรับโอนเงิน") {
                VStack(alignment:.leading,spacing:12) {
                    TextField("ธนาคาร",text:$controller.receivingAccount.bank)
                    TextField("ชื่อบัญชี",text:$controller.receivingAccount.name)
                    TextField("เลขบัญชี",text:$controller.receivingAccount.number)
                    TextField("คำแนะนำเพิ่มเติม",text:$controller.receivingAccount.instructions)
                    Button("บันทึกบัญชีรับโอน") { controller.saveReceivingAccount() }.disabled(!controller.running || controller.busy)
                    Text("ระบบจะเปิดรับคำสั่งซื้อหลังตั้งบัญชีรับโอนและสร้างบัญชีผู้ดูแลแล้วเท่านั้น").font(.callout).foregroundStyle(.secondary)
                }.padding(12)
            }
            GroupBox("บัญชีผู้ดูแล — สร้างจาก Mac เท่านั้น") {
                VStack(alignment:.leading,spacing:12) {
                    TextField("อีเมลผู้ดูแล",text:$email)
                    SecureField("รหัสผ่านอย่างน้อย 12 ตัวอักษร",text:$password)
                    Button("สร้างบัญชีผู้ดูแล") { controller.createAdmin(email:email,password:password); password = "" }.disabled(!controller.running || controller.busy)
                    Text("การสมัครผ่านเว็บให้สิทธิ์ลูกค้าเสมอ ผู้ดูแลตรวจยอด อนุมัติเปิดแพ็กเกจ และระงับบัญชีได้").font(.callout).foregroundStyle(.secondary)
                    if !controller.recoveryCode.isEmpty {
                        Text("รหัสกู้คืน — เก็บไว้ในที่ปลอดภัย").font(.headline)
                        Text(controller.recoveryCode).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                        Button("ซ่อนรหัสกู้คืน") { controller.recoveryCode = "" }
                    }
                }.padding(12)
            }
            GroupBox("เข้าเว็บทดลองจากภายนอกผ่าน Named Tunnel") {
                VStack(alignment:.leading,spacing:12) {
                    TextField("Portal origin เช่น https://panel.example.com",text:$controller.settings.panelOrigin)
                    TextField("Customer sites origin เช่น https://sites.example.net",text:$controller.settings.sitesOrigin)
                    Button("บันทึกโดเมน") { controller.saveSettings() }.disabled(controller.running || controller.starting)
                    Text("ตั้ง Published hostname ของ Portal → \(controller.localPanelOrigin) และของเว็บลูกค้า → \(controller.localSitesOrigin) ใช้คนละ hostname แนะนำคนละโดเมนหลัก\nกำหนดบัญชีรับโอนและสร้างผู้ดูแลก่อนรับคำสั่งซื้อ").font(.callout).foregroundStyle(.secondary)
                }.padding(12)
            }.disabled(controller.running || controller.starting)
            GroupBox("สำรองและกู้ข้อมูลลูกค้า") {
                HStack {
                    Button("สำรอง Portal ทั้งชุด…") { controller.backup() }.disabled(!controller.running || controller.busy)
                    Button("กู้คืน Portal…") { controller.restore() }.disabled(controller.running || controller.starting || controller.busy)
                    Text("สำรองแยกจาก Static Hosting เดิม รวมบัญชีและไฟล์ทุกเวอร์ชัน").font(.callout).foregroundStyle(.secondary)
                }.padding(12)
            }
            GroupBox("ล้างบัญชีลูกค้าเพื่อสมัครใหม่") {
                VStack(alignment:.leading,spacing:12) {
                    TextField("อีเมลบัญชีลูกค้าที่จะลบ",text:$resetEmail)
                    Button("ล้างบัญชีลูกค้า…",role:.destructive) { controller.resetTestAccount(email:resetEmail) }.disabled(!controller.running || controller.busy || resetEmail.isEmpty)
                    Text("สำหรับเจ้าของ Mac เท่านั้น ไม่เปิดให้ลูกค้าเรียกผ่าน API และไม่ใช้ลบบัญชีที่มีรายการรับรองยอดเงินจริง").font(.callout).foregroundStyle(.secondary)
                }.padding(12)
            }
            if !controller.message.isEmpty { Text(controller.message).textSelection(.enabled).padding(14).background(Color.green.opacity(0.07)).cornerRadius(8) }
        }.textFieldStyle(.roundedBorder)
    }
}

struct PortalShareView:View {
    @ObservedObject var controller:PortalController
    @ObservedObject var panel:TunnelController
    @ObservedObject var sites:TunnelController
    var body:some View {
        GroupBox("แชร์เว็บทดลองให้คนอื่นผ่านฮอตสปอต") {
            VStack(alignment:.leading,spacing:12) {
                Text("สร้าง URL ชั่วคราว 2 เส้นทาง แยก Portal กับเว็บไซต์ลูกค้า ไม่ต้องมีโดเมน URL เปลี่ยนเมื่อเปิด Tunnel ใหม่").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(panel.active || sites.active ? "หยุดแชร์ Portal" : "สร้าง Public URL ทดลอง") { if panel.active || sites.active { controller.stopSharing() } else { controller.shareQuick() } }.disabled(!controller.running || !controller.settings.panelOrigin.isEmpty)
                    Button("เปิด Public Portal") { if let url = panel.publicURL { NSWorkspace.shared.open(url) } }.disabled(!panel.verified || !sites.verified)
                    Button("คัดลอก Public URL") { if let url = panel.publicURL { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.absoluteString,forType:.string) } }.disabled(!panel.verified || !sites.verified)
                }
                Text("Portal: "+panel.status+"\nCustomer sites: "+sites.status).font(.callout)
                if let url = panel.publicURL { Text(url.absoluteString).textSelection(.enabled) }
                Text("ผู้ที่เข้าลิงก์สามารถสมัครและแจ้งโอน แพ็กเกจจะเปิดหลังผู้ดูแลอนุมัติเท่านั้น ครั้งแรกต้องมีอินเทอร์เน็ตเพื่อดาวน์โหลดตัวเชื่อมต่อ").font(.callout).foregroundStyle(.orange)
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}
