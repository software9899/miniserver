import SwiftUI
import AppKit
import ServiceManagement

@MainActor final class LauncherModel:ObservableObject {
    @Published var source = ""
    @Published var automaticPath = UserDefaults.standard.object(forKey:"automaticReleasePath") as? Bool ?? true
    @Published var release:ResolvedRelease?
    @Published var message = ""
    @Published var opening = false
    @Published var autoOpen = UserDefaults.standard.bool(forKey:"autoOpenRelease")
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
                let adjacent = Bundle.main.bundleURL.deletingLastPathComponent()
                if FileManager.default.fileExists(atPath:adjacent.appendingPathComponent("current.json").path) {
                    source = adjacent.path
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
        reload(); guard let release else { return }
        if let active = NSRunningApplication.runningApplications(withBundleIdentifier:"local.miniserve.app").first {
            active.activate(options:[.activateIgnoringOtherApps])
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
                opening = false; message = "เปิดรุ่นเก่าแล้ว แต่รุ่นนี้ยังไม่มี startup health check จึงไม่บันทึกเป็นรุ่นสำหรับ rollback"; return
            }
            for _ in 0..<120 {
                if let data = try? Data(contentsOf:receipt), let result = try? JSONDecoder().decode(LaunchReceipt.self,from:data), result.token == token, result.version == candidate.version, result.pid == app.processIdentifier {
                    if let previous = preferences.string(forKey:"lastGoodRelease"), previous != candidate.appURL.path { preferences.set(previous,forKey:"previousGoodRelease") }
                    preferences.set(candidate.appURL.path,forKey:"lastGoodRelease")
                    release = candidate; opening = false
                    if rollback { message = "กลับมาใช้เวอร์ชันที่ตรวจผ่านแล้ว \(candidate.version)" }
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
        } catch { opening = false; message = error.localizedDescription }
    }
}
@main struct MiniServeLauncher:App {
    @StateObject private var model = LauncherModel()
    var body:some Scene {
        WindowGroup("MiniServe Launcher") {
            VStack(alignment:.leading,spacing:20) {
                Label("MiniServe Launcher",systemImage:"server.rack").font(.largeTitle.bold())
                Text("เปิดเวอร์ชันใหม่จาก path เดิม ไม่ต้องติดตั้ง .pkg ซ้ำ").foregroundStyle(.secondary)
                Toggle("เลือก Path รุ่นล่าสุดอัตโนมัติ",isOn:$model.automaticPath).onChange(of:model.automaticPath) { value in
                    UserDefaults.standard.set(value,forKey:"automaticReleasePath"); model.reload()
                }
                HStack { TextField("โฟลเดอร์ release / current.json / MiniServe.app",text:$model.source).disabled(model.automaticPath); Button("เลือก Path เอง") { model.choose() } }
                Text(model.automaticPath ? "ติดตาม current.json ข้าง Launcher หรือในโฟลเดอร์อัปเดตของผู้ใช้ทุกครั้งที่เปิด" : "ใช้ Path ที่เลือกเอง เปิดตัวเลือกด้านบนเพื่อกลับไปติดตามรุ่นล่าสุด").font(.caption).foregroundStyle(.secondary)
                if let release = model.release {
                    Text("พร้อมใช้เวอร์ชัน \(release.version)").font(.title2.bold()).foregroundStyle(.green)
                    Text((release.buildID ?? release.version) + "\n" + release.appURL.path).font(.system(size:12,design:.monospaced)).textSelection(.enabled)
                }
                Text(model.message).textSelection(.enabled)
                HStack { Button("โหลด Path ใหม่") { model.reload() }; Spacer(); Button("เปิด MiniServe") { model.openRelease() }.buttonStyle(.borderedProminent).disabled(model.opening) }
                HStack { Button("ลองรุ่นล่าสุดอีกครั้ง") { model.retryLatest() }; Button("เลือกเวอร์ชันก่อนหน้า") { model.selectPrevious() } }.disabled(model.opening)
                Toggle("เปิดเวอร์ชันล่าสุดอัตโนมัติเมื่อเปิด Launcher",isOn:$model.autoOpen).onChange(of:model.autoOpen) { UserDefaults.standard.set($0,forKey:"autoOpenRelease") }
                Button("เปิด / ปิด เริ่มเมื่อเข้าสู่ระบบ") { model.loginItem() }
                Divider()
                Text("ข้อมูลเว็บยังอยู่ที่ Library/Application Support/MiniServe ตามเดิม ตัว Launcher โหลดแอปที่คอมไพล์แล้ว ไม่ใช่ hot reload ระหว่างเซิร์ฟเวอร์ทำงาน").font(.callout).foregroundStyle(.secondary)
            }.padding(30).frame(minWidth:700,minHeight:350).textFieldStyle(.roundedBorder).onAppear {
                if model.autoOpen && !NSEvent.modifierFlags.contains(.option) { model.openRelease() }
            }
        }.defaultSize(width:760,height:400)
    }
}
