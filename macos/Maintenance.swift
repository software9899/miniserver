import Foundation
import Security
import CryptoKit

struct MaintenancePreferences:Codable {
    var backupKeep = 0
    var lastBackup:Date?
    var lastAttempt:Date?
    var failures = 0
    var lastError = ""
    var retryDate:Date {
        guard let lastAttempt else { return .distantPast }
        return lastAttempt.addingTimeInterval(min(21600,pow(2,Double(min(failures,6)))*300))
    }
}

enum SecretStore {
    static func read(_ account:String) throws -> String {
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.miniserve.credentials",kSecAttrAccount as String:account,kSecReturnData as String:true]
        var result:CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&result)
        guard status == errSecSuccess, let data = result as? Data, let value = String(data:data,encoding:.utf8) else { throw HostingError("ไม่พบข้อมูลใน Keychain กรุณาบันทึก Tunnel token ก่อน") }
        return value
    }
    static func write(_ value:String,account:String) throws {
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.miniserve.credentials",kSecAttrAccount as String:account]
        let update:[String:Any] = [kSecValueData as String:Data(value.utf8)]
        let result = SecItemUpdate(query as CFDictionary,update as CFDictionary)
        if result == errSecItemNotFound {
            var attributes = query; attributes[kSecValueData as String] = Data(value.utf8)
            guard SecItemAdd(attributes as CFDictionary,nil) == errSecSuccess else { throw HostingError("บันทึก Keychain ไม่สำเร็จ") }
        } else if result != errSecSuccess { throw HostingError("อัปเดต Keychain ไม่สำเร็จ") }
    }
    static func delete(_ account:String) throws {
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.miniserve.credentials",kSecAttrAccount as String:account]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw HostingError("ลบ Keychain ไม่สำเร็จ") }
    }
}

enum DiagnosticPrivacy {
    static func clean(_ text:String,secrets:[String] = []) -> String {
        var result = text
        for secret in secrets where !secret.isEmpty { result = result.replacingOccurrences(of:secret,with:"[REDACTED]") }
        for pattern in [#"(?i)(token|password|secret|authorization)(\s*[=:]\s*|\s+)[^\s,]+"#, #"(?i)Bearer\s+[^\s,]+"#, #"(?<=\?)\S+"#] {
            result = result.replacingOccurrences(of:pattern,with:"[REDACTED]",options:.regularExpression)
        }
        return result
    }
}

final class DiagnosticLog {
    private let directory:URL
    private let queue = DispatchQueue(label:"local.miniserve.logs",qos:.utility)
    init(root:URL) { directory = root.appendingPathComponent("logs") }
    func append(_ text:String) {
        let safe = DiagnosticPrivacy.clean(text)
        queue.async {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at:self.directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let file = self.directory.appendingPathComponent("events.log")
                if let size = try? fm.attributesOfItem(atPath:file.path)[.size] as? NSNumber, size.intValue > 2_000_000 {
                    for n in stride(from:3,through:1,by:-1) {
                        let old = self.directory.appendingPathComponent(n == 1 ? "events.log" : "events.\(n-1).log")
                        let destination = self.directory.appendingPathComponent("events.\(n).log")
                        if fm.fileExists(atPath:destination.path) { try fm.removeItem(at:destination) }
                        if fm.fileExists(atPath:old.path) { try fm.moveItem(at:old,to:destination) }
                    }
                }
                if !fm.fileExists(atPath:file.path) { fm.createFile(atPath:file.path,contents:nil,attributes:[.posixPermissions:0o600]) }
                let handle = try FileHandle(forWritingTo:file); defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf:Data((safe+"\n").utf8))
            } catch { /* Logging must never interrupt serving. */ }
        }
    }
    func recent() -> [String] {
        queue.sync {
            guard let text = try? String(contentsOf:directory.appendingPathComponent("events.log"),encoding:.utf8) else { return [] }
            return text.split(separator:"\n").suffix(500).map(String.init)
        }
    }
    func export(to url:URL,summary:String) throws {
        let text = DiagnosticPrivacy.clean(summary) + "\n\n" + recent().joined(separator:"\n")
        try text.write(to:url,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
}

enum BackupPolicy {
    static func directoryBytes(_ root:URL) throws -> Int64 {
        var total:Int64 = 0
        guard let files = FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey],errorHandler:{_,_ in false}) else { throw HostingError("อ่านโฟลเดอร์ไม่ได้: \(root.lastPathComponent)") }
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
            if values.isSymbolicLink == true { throw HostingError("Backup ไม่รองรับ symlink: \(file.lastPathComponent)") }
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }
    static func checkSpace(config:HostingConfig,destination:URL) throws {
        var bytes:Int64 = 0
        for site in config.sites { bytes += try directoryBytes(URL(fileURLWithPath:site.folder)) }
        let attributes = try FileManager.default.attributesOfFileSystem(forPath:destination.path)
        guard let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value >= bytes + 256*1024*1024 else { throw HostingError("พื้นที่สำรองไม่พอ ต้องมีพื้นที่ว่างอย่างน้อย \(bytes/1_048_576+256) MB") }
    }
    static func prune(under root:URL,keep:Int) throws {
        guard keep >= 1 else { return }
        let fm = FileManager.default
        let snapshots = try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey]).filter { $0.lastPathComponent.hasPrefix("backup-") && $0.pathExtension == "miniservebackup" }.sorted{$0.lastPathComponent > $1.lastPathComponent}
        for old in snapshots.dropFirst(keep) {
            let values = try old.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            try fm.removeItem(at:old)
        }
    }
}

struct LaunchReceipt:Codable {
    let token:String
    let version:String
    let pid:Int32
    let serverReady:Bool
}
enum ManagedLaunch {
    static var completed = false
    static func acknowledge(version:String,serverReady:Bool) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MINISERVE_LAUNCH_RECEIPT"], let token = env["MINISERVE_LAUNCH_TOKEN"], !token.isEmpty else { completed = true; return }
        let receipt = LaunchReceipt(token:token,version:version,pid:getpid(),serverReady:serverReady)
        do { try JSONEncoder().encode(receipt).write(to:URL(fileURLWithPath:path),options:.atomic); completed = true } catch { }
    }
}

enum BackupIntegrity {
    static func hashes(_ root:URL) throws -> [String:String] {
        let fm = FileManager.default
        var result:[String:String] = [:]
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        guard let items = fm.enumerator(at:canonical,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { throw HostingError("อ่าน backup ไม่ได้") }
        for case let file as URL in items {
            let properties = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard properties.isSymbolicLink != true else { throw HostingError("Backup มี symlink") }
            guard properties.isRegularFile == true else { continue }
            let absolute = file.standardizedFileURL.path
            guard absolute.hasPrefix(canonical.path+"/") else { throw HostingError("Backup file outside root") }
            let name = String(absolute.dropFirst(canonical.path.count+1))
            if name == "integrity.json" { continue }
            let handle = try FileHandle(forReadingFrom:file); defer { try? handle.close() }
            var hash = SHA256()
            while let chunk = try handle.read(upToCount:65536), !chunk.isEmpty { hash.update(data:chunk) }
            result[name] = hash.finalize().map{String(format:"%02x",$0)}.joined()
        }
        return result
    }
    static func write(_ root:URL) throws { try JSONEncoder().encode(hashes(root)).write(to:root.appendingPathComponent("integrity.json"),options:.atomic) }
    @discardableResult static func verify(_ root:URL) throws -> Bool {
        let manifest = root.appendingPathComponent("integrity.json")
        guard FileManager.default.fileExists(atPath:manifest.path) else { return false }
        let properties = try manifest.resourceValues(forKeys:[.isSymbolicLinkKey])
        guard properties.isSymbolicLink != true else { throw HostingError("Checksum manifest เป็น symlink") }
        let saved = try JSONDecoder().decode([String:String].self,from:Data(contentsOf:manifest))
        guard saved == (try hashes(root)) else { throw HostingError("Backup มีไฟล์เปลี่ยนหรือไม่ครบ Checksum ไม่ผ่าน จึงไม่กู้คืน") }
        return true
    }
}
