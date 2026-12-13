import SwiftUI
import AppKit
import ServiceManagement

@MainActor final class LauncherModel:ObservableObject {
    @Published var source = ""
    @Published var automaticPath = UserDefaults.standard.object(forKey:"automaticReleasePath") as? Bool ?? true
    @Published var release:ResolvedRelease?
    @Published var message = ""
    @Published var opening = false
    @Published var autoOpen = UserDefaults.standard.object(forKey:"autoOpenRelease") as? Bool ?? true
    /// False while opening MiniServe silently: the Launcher stays invisible unless it needs the user.
    @Published var showUI = !((UserDefaults.standard.object(forKey:"autoOpenRelease") as? Bool ?? true) && !NSEvent.modifierFlags.contains(.option))
    private let preferences = UserDefaults.standard
    private var launchTask:Task<Void,Never>?
    private var receiptURL:URL?
    private let storage = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MiniServe")
    init() {
        source = preferences.string(forKey:"releaseSource") ?? ""
        reload()
    }
    func reload() {
        release = nil
        do {
            if automaticPath {
                if let workspace = LauncherBootstrap.workspaceReleaseRoot(launcherBundle:Bundle.main.bundleURL) {
                    source = workspace.path
                } else if let patch = Bundle.main.object(forInfoDictionaryKey:"MiniServePatchPath") as? String, FileManager.default.fileExists(atPath:(patch as NSString).appendingPathComponent("current.json")) {
                    // patch/ folder recorded at build time: installed Launcher follows new builds on this Mac
                    source = patch
                } else {
                    let destination = storage.appendingPathComponent("updates")
                    if !FileManager.default.fileExists(atPath:destination.appendingPathComponent("current.json").path), let resources = Bundle.main.resourceURL {
                        try LauncherBootstrap.install(from:resources.appendingPathComponent("Bootstrap"),to:destination)
                    }
                    source = destination.path
                }
            }
            guard !source.isEmpty else { throw HostingError("เลือกโฟลเดอร์ release หรือ MiniServe.app ก่อน") }
            let candidate = try ReleasePath.resolve(URL(fileURLWithPath:(source as NSString).expandingTildeInPath))
            if preferences.string(forKey:"blockedRelease") == candidate.appURL.path, let good = preferences.string(forKey:"lastGoodRelease") {
                release = try ReleasePath.resolve(URL(fileURLWithPath:good))
                message = "รุ่นใหม่เปิดไม่สำเร็จครั้งก่อน จึงเลือกเวอร์ชันที่ตรวจผ่านแล้ว"
            } else { release = candidate; message = "พร้อมเปิดจาก path โดยไม่ต้องติดตั้ง" }
            preferences.set(source,forKey:"releaseSource")
        } catch { message = error.localizedDescription }
    }
    func choose() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = true
        panel.message = "เลือกโฟลเดอร์ที่มี current.json, ไฟล์ current.json หรือ MiniServe.app"
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { automaticPath = false; preferences.set(false,forKey:"automaticReleasePath"); source = url.path; preferences.removeObject(forKey:"blockedRelease"); reload() }
    }
    func retryLatest() { preferences.removeObject(forKey:"blockedRelease"); reload() }
    func selectPrevious() {
        guard let previous = preferences.string(forKey:"previousGoodRelease") else { message = "ยังไม่มีเวอร์ชันก่อนหน้าที่เคยเปิดผ่าน Launcher สำเร็จ"; return }
        do { release = try ReleasePath.resolve(URL(fileURLWithPath:previous)); automaticPath = false; preferences.set(false,forKey:"automaticReleasePath"); source = previous; preferences.set(source,forKey:"releaseSource"); message = "เลือกเวอร์ชันก่อนหน้าแล้ว Quit แอปปัจจุบันก่อนเปิด" } catch { message = error.localizedDescription }
    }
    func loginItem() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister(); message = "ปิดการเริ่มเมื่อเข้าสู่ระบบแล้ว" }
            else { try SMAppService.mainApp.register(); autoOpen = true; preferences.set(true,forKey:"autoOpenRelease"); message = "เปิด Launcher และโหลดเวอร์ชันล่าสุดเมื่อเข้าสู่ระบบแล้ว" }
        } catch { message = "ตั้ง Login Item ไม่สำเร็จ: " + error.localizedDescription }
    }
    func openRelease() {
        guard !opening else { return }
        reload(); guard let release else { showUI = true; return }
        if let active = NSRunningApplication.runningApplications(withBundleIdentifier:"local.miniserve.app").first {
            active.activate(options:[.activateIgnoringOtherApps])
            if !showUI && active.bundleURL?.standardizedFileURL == release.appURL.standardizedFileURL { NSApplication.shared.terminate(nil); return }
            showUI = true
            message = active.bundleURL?.standardizedFileURL == release.appURL.standardizedFileURL ? "เวอร์ชันนี้เปิดอยู่แล้ว" : "กรุณา Quit MiniServe รุ่นเดิมก่อนสลับเวอร์ชัน เว็บและ Tunnel จะหยุดชั่วคราว"
            return
        }
        opening = true
        launchTask = Task { await launch(release,rollback:false) }
    }
    private func launch(_ candidate:ResolvedRelease,rollback:Bool) async {
        do {
            let receipts = storage.appendingPathComponent("launch-receipts")
            try FileManager.default.createDirectory(at:receipts,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let token = UUID().uuidString, receipt = receipts.appendingPathComponent(UUID().uuidString+".json")
            receiptURL = receipt
            defer { try? FileManager.default.removeItem(at:receipt) }
            let options = NSWorkspace.OpenConfiguration(); options.activates = true
            options.environment = ["MINISERVE_LAUNCH_RECEIPT":receipt.path,"MINISERVE_LAUNCH_TOKEN":token]
            message = "กำลังเปิดและตรวจสุขภาพ MiniServe \(candidate.version)…"
            let app:NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
                NSWorkspace.shared.openApplication(at:candidate.appURL,configuration:options) { app,error in
                    if let error { continuation.resume(throwing:error) }
                    else if let app { continuation.resume(returning:app) }
                    else { continuation.resume(throwing:HostingError("macOS ไม่ได้ส่งสถานะแอปกลับมา")) }
                }
            }
            guard app.bundleURL?.resolvingSymlinksInPath().path == candidate.appURL.resolvingSymlinksInPath().path else { throw HostingError("macOS เปิดแอปคนละ path จึงไม่รับรอง release นี้") }
            if !candidate.managedLaunch {
                opening = false; showUI = true; message = "เปิดรุ่นเก่าแล้ว แต่รุ่นนี้ยังไม่มี startup health check จึงไม่บันทึกเป็นรุ่นสำหรับ rollback"; return
            }
            for _ in 0..<120 {
                if let data = try? Data(contentsOf:receipt), let result = try? JSONDecoder().decode(LaunchReceipt.self,from:data), result.token == token, result.version == candidate.version, result.pid == app.processIdentifier {
                    if let previous = preferences.string(forKey:"lastGoodRelease"), previous != candidate.appURL.path { preferences.set(previous,forKey:"previousGoodRelease") }
                    preferences.set(candidate.appURL.path,forKey:"lastGoodRelease")
                    release = candidate; opening = false
                    if rollback { showUI = true; message = "กลับมาใช้เวอร์ชันที่ตรวจผ่านแล้ว \(candidate.version)" }
                    else { NSApplication.shared.terminate(nil) }
                    return
                }
                if app.isTerminated { break }
                try await Task.sleep(nanoseconds:500_000_000)
            }
            if !app.isTerminated {
                _ = app.terminate()
                for _ in 0..<10 { if app.isTerminated { break }; try await Task.sleep(nanoseconds:500_000_000) }
            }
            guard app.isTerminated else { throw HostingError("รุ่นใหม่ยังไม่ผ่าน health check และยังไม่ปิด กรุณา Quit ด้วยตัวเองก่อนลอง rollback") }
            preferences.set(candidate.appURL.path,forKey:"blockedRelease")
            if !rollback, let good = preferences.string(forKey:"lastGoodRelease"), good != candidate.appURL.path {
                let previous = try ReleasePath.resolve(URL(fileURLWithPath:good))
                message = "รุ่นใหม่เริ่มไม่สำเร็จ กำลังกลับไปเวอร์ชันก่อนหน้า…"
                await launch(previous,rollback:true); return
            }
            throw HostingError("แอปไม่ผ่าน startup health check และยังไม่มีรุ่นก่อนหน้าที่ตรวจผ่าน เลือก path ใหม่หรือดู log ในโฟลเดอร์ข้อมูล")
        } catch { opening = false; showUI = true; message = error.localizedDescription }
    }
}
private let brandGreen = Color(red:0.09,green:0.39,blue:0.30)
private let brandDark = Color(red:0.04,green:0.20,blue:0.16)
private let brandMint = Color(red:0.71,green:0.88,blue:0.77)

struct LauncherView:View {
    @ObservedObject var model:LauncherModel
    @State private var showAdvanced = false
    var body:some View {
        VStack(spacing:0) {
            header
            VStack(alignment:.leading,spacing:18) {
                statusCard
                Button { model.openRelease() } label: {
                    HStack { if model.opening { ProgressView().controlSize(.small).tint(.white) }; Text(model.opening ? "กำลังเปิด MiniServe…" : "เปิด MiniServe").font(.headline) }
                        .frame(maxWidth:.infinity).padding(.vertical,6)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(brandGreen)
                .disabled(model.opening || model.release == nil).keyboardShortcut(.defaultAction)
                Toggle("เปิด MiniServe ให้อัตโนมัติทุกครั้งที่เปิดแอปนี้",isOn:$model.autoOpen)
                    .onChange(of:model.autoOpen) { UserDefaults.standard.set($0,forKey:"autoOpenRelease") }
                DisclosureGroup("ตั้งค่าขั้นสูง",isExpanded:$showAdvanced) { advanced.padding(.top,10) }
                Spacer(minLength:0)
                Text("กด Option ค้างไว้ตอนเปิดแอป เพื่อกลับมาหน้านี้โดยไม่เปิดอัตโนมัติ").font(.caption).foregroundStyle(.secondary)
            }.padding(24)
        }
        .frame(minWidth:520,minHeight:showAdvanced ? 640 : 430)
        .background(WindowVisibility(visible:model.showUI))
        .textFieldStyle(.roundedBorder)
        .onAppear { if model.autoOpen && !NSEvent.modifierFlags.contains(.option) { model.openRelease() } }
    }
    private var header:some View {
        HStack(spacing:16) {
            Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:64,height:64)
            VStack(alignment:.leading,spacing:4) {
                Text("MiniServe").font(.system(size:26,weight:.bold)).foregroundStyle(.white)
                Text("ติดตั้งครั้งเดียว อัปเดตอัตโนมัติจาก patch").font(.callout).foregroundStyle(brandMint)
            }
            Spacer()
        }
        .padding(.horizontal,24).padding(.top,34).padding(.bottom,22)
        .background(LinearGradient(colors:[brandGreen,brandDark],startPoint:.topLeading,endPoint:.bottomTrailing))
    }
    private var statusCard:some View {
        HStack(alignment:.top,spacing:14) {
            Image(systemName:model.opening ? "arrow.triangle.2.circlepath" : (model.release != nil ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"))
                .font(.system(size:26)).foregroundStyle(model.opening ? brandGreen : (model.release != nil ? Color.green : Color.orange))
            VStack(alignment:.leading,spacing:4) {
                if let release = model.release {
                    Text("เวอร์ชัน \(release.version) พร้อมใช้งาน").font(.title3.bold())
                    Text(release.buildID ?? release.version).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text("ยังไม่พบเวอร์ชันที่เปิดได้").font(.title3.bold())
                }
                if !model.message.isEmpty { Text(model.message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true) }
            }
            Spacer(minLength:0)
        }
        .padding(16).frame(maxWidth:.infinity,alignment:.leading)
        .background(RoundedRectangle(cornerRadius:14).fill(Color(nsColor:.controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius:14).stroke(Color.primary.opacity(0.08)))
    }
    private var advanced:some View {
        VStack(alignment:.leading,spacing:12) {
            Toggle("ติดตามรุ่นล่าสุดใน patch อัตโนมัติ",isOn:$model.automaticPath).onChange(of:model.automaticPath) { value in
                UserDefaults.standard.set(value,forKey:"automaticReleasePath"); model.reload()
            }
            HStack { TextField("โฟลเดอร์ patch / current.json / MiniServe.app",text:$model.source).disabled(model.automaticPath); Button("เลือก…") { model.choose() } }
            Text(model.automaticPath ? "อ่าน current.json ในโฟลเดอร์ patch ทุกครั้งที่เปิด (ถ้าไม่พบ ใช้รุ่นที่มากับตัวติดตั้ง)" : "ใช้ path ที่เลือกเอง เปิดตัวเลือกด้านบนเพื่อกลับไปติดตามรุ่นล่าสุด").font(.caption).foregroundStyle(.secondary)
            if let release = model.release { Text(release.appURL.path).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                Button("โหลดใหม่") { model.reload() }
                Button("ลองรุ่นล่าสุดอีกครั้ง") { model.retryLatest() }
                Button("ใช้เวอร์ชันก่อนหน้า") { model.selectPrevious() }
            }.disabled(model.opening)
            Button("เปิด / ปิด เริ่มเมื่อเข้าสู่ระบบ") { model.loginItem() }
            Text("ข้อมูลเว็บอยู่ที่ Library/Application Support/MiniServe ไม่เปลี่ยนเมื่ออัปเดต").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Hides the Launcher window (and Dock icon, via LSUIElement) while it silently opens MiniServe;
/// shows it and a Dock icon only when the user is needed (error, Option key, no release).
struct WindowVisibility:NSViewRepresentable {
    let visible:Bool
    final class Probe:NSView {
        var visible = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        func apply() {
            guard let window else { return }
            window.alphaValue = visible ? 1 : 0
            window.ignoresMouseEvents = !visible
            if visible {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps:true)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
    func makeNSView(context:Context) -> Probe { let probe = Probe(); probe.visible = visible; return probe }
    func updateNSView(_ probe:Probe,context:Context) { if probe.visible != visible { probe.visible = visible; probe.apply() } }
}

@main struct MiniServeLauncher:App {
    @StateObject private var model = LauncherModel()
    var body:some Scene {
        WindowGroup("MiniServe") { LauncherView(model:model) }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
            .defaultSize(width:540,height:430)
    }
}
