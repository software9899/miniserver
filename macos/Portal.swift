import Foundation
import CryptoKit
import CommonCrypto
import Security
import zlib
import Darwin

struct PortalSettings:Codable {
    static let defaultPanelPort = 18090
    static let defaultSitesPort = 18091
    var panelPort = defaultPanelPort
    var sitesPort = defaultSitesPort
    var panelOrigin = ""
    var sitesOrigin = ""
    enum CodingKeys:String,CodingKey { case panelPort, sitesPort, panelOrigin, sitesOrigin }
    init() {}
    init(from decoder:Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        panelPort = try values.decodeIfPresent(Int.self,forKey:.panelPort) ?? Self.defaultPanelPort
        sitesPort = try values.decodeIfPresent(Int.self,forKey:.sitesPort) ?? Self.defaultSitesPort
        panelOrigin = try values.decodeIfPresent(String.self,forKey:.panelOrigin) ?? ""
        sitesOrigin = try values.decodeIfPresent(String.self,forKey:.sitesOrigin) ?? ""
    }
    var localPanelOrigin:String { "http://127.0.0.1:\(panelPort)" }
    var localSitesOrigin:String { "http://127.0.0.1:\(sitesPort)" }
    func validate() throws {
        guard (1024...65535).contains(panelPort), (1024...65535).contains(sitesPort), panelPort != sitesPort else { throw HostingError("พอร์ต Portal และเว็บไซต์ลูกค้าต้องต่างกัน และอยู่ระหว่าง 1024–65535") }
        for value in [panelOrigin,sitesOrigin] where !value.isEmpty {
            guard let url = URL(string:value), url.scheme == "https", let host = url.host, (try? HostingValidation.domain(host)) != nil,
                  url.port == nil, url.user == nil, url.password == nil, url.path.isEmpty, url.query == nil, url.fragment == nil else { throw HostingError("ใช้ URL รูปแบบ https://panel.example.com โดยไม่มี / ต่อท้าย") }
        }
        guard panelOrigin.isEmpty == sitesOrigin.isEmpty else { throw HostingError("กำหนดทั้งโดเมน Portal และโดเมนเว็บลูกค้า หรือเว้นว่างทั้งคู่เพื่อทดลองเฉพาะเครื่อง") }
        if !panelOrigin.isEmpty {
            let a = URL(string:panelOrigin)!.host!, b = URL(string:sitesOrigin)!.host!
            guard a != b else { throw HostingError("Portal และเว็บลูกค้าต้องใช้คนละ hostname") }
        }
    }
}

struct PortalLocalProof {
    let port:Int
    let role:String
    let nonce:String
    init(port:Int,role:String) { self.port = port; self.role = role; nonce = UUID().uuidString }
    var url:URL { URL(string:"http://127.0.0.1:\(port)"+path)! }
    var path:String { "/.well-known/miniserve-local-"+nonce }
    var expected:Data { Data(("MiniServe:"+role+":"+nonce).utf8) }
    func respond(_ request:HTTPRequest) -> HTTPResponse? {
        guard request.method == "GET", request.host == "127.0.0.1:\(port)", request.target == path else { return nil }
        var response = HTTPResponse.text(200,String(decoding:expected,as:UTF8.self))
        response.extraHeaders["Cache-Control"] = "no-store"
        return response
    }
    func matches(status:Int,body:Data) -> Bool { status == 200 && body == expected }
}

struct PortalFailure: Error { let status:Int; let message:String; init(_ status:Int,_ message:String) { self.status = status; self.message = message } }
struct PortalPlan: Codable {
    let id:String, name:String
    let price:Int, sites:Int, storage:Int
    static let all = [PortalPlan(id:"starter",name:"Starter",price:9900,sites:1,storage:500_000_000), PortalPlan(id:"pro",name:"Pro",price:29900,sites:5,storage:2_000_000_000)]
    static func get(_ id:String) throws -> PortalPlan { guard let p = all.first(where:{$0.id == id}) else { throw PortalFailure(400,"ไม่พบแพ็กเกจ") }; return p }
}
struct PortalUser: Codable {
    var id = UUID().uuidString
    var email:String, password:String, recovery:String
    var admin = false, suspended = false
    var created = Date()
}
struct PortalSession: Codable { var hash:String, userID:String; var expires:Date }
struct PortalBankAccount:Codable,Equatable {
    var bank:String, name:String, number:String
    var instructions = ""
    func validate() throws {
        guard !bank.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, bank.count <= 100,
              !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.count <= 150,
              number.range(of:#"^[0-9 -]{6,40}$"#,options:.regularExpression) != nil, instructions.count <= 500 else { throw PortalFailure(400,"กรอกธนาคาร ชื่อบัญชี และเลขบัญชีรับโอนให้ครบ") }
    }
}
struct PortalTransfer:Codable,Equatable {
    var amount:Int, paidAt:Date, reference:String, note:String
    var reportedAt:Date
}
struct PortalPaymentReview:Codable {
    var adminID:String, decision:String, note:String, bankReference:String
    var amount:Int, reviewedAt:Date
}
struct PortalOrder: Codable {
    var id = UUID().uuidString
    var userID:String, plan:String, key:String
    var amount:Int
    var status = "awaiting_transfer"
    var created = Date()
    var account:PortalBankAccount? = nil
    var transfer:PortalTransfer? = nil
    var review:PortalPaymentReview? = nil
    var kind:String? = nil
    var basisPlan:String? = nil
    var basisExpires:Date? = nil
    var basisOrderID:String? = nil
}
struct PortalNextTerm:Codable { var plan:String, orderID:String; var startsAt:Date, expires:Date }
struct PortalSubscription: Codable {
    var userID:String, plan:String, orderID:String
    var expires:Date
    var cancelAtPeriodEnd:Bool? = nil
    var nextTerm:PortalNextTerm? = nil
}
struct PortalPlanQuote {
    var kind:String, amount:Int
    var basis:PortalSubscription?
}
struct PortalRevision: Codable { var id:String; var bytes:Int; var created = Date() }
struct PortalSite: Codable {
    var id = UUID().uuidString
    var userID:String, name:String, slug:String
    var enabled = true, spa = false
    var current:String? = nil
    var revisions:[PortalRevision] = []
    var domain = "", domainToken = "", domainVerified = false
}
struct PortalAudit: Codable { var date = Date(); var userID:String, action:String, subject:String }
struct PortalState: Codable {
    var schema = 4
    var bankAccount:PortalBankAccount? = nil
    var users:[PortalUser] = [], sessions:[PortalSession] = [], orders:[PortalOrder] = []
    var subscriptions:[PortalSubscription] = [], sites:[PortalSite] = [], audit:[PortalAudit] = []
}
enum PortalCrypto {
    static func token() -> String {
        var bytes = [UInt8](repeating:0,count:32)
        precondition(SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes) == errSecSuccess)
        return Data(bytes).base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    static func hash(_ value:String) -> String { SHA256.hash(data:Data(value.utf8)).map{String(format:"%02x",$0)}.joined() }
    static func password(_ value:String,salt:String = token()) -> String {
        var result = [UInt8](repeating:0,count:32)
        let bytes = Array(salt.utf8)
        value.withCString { pointer in
            _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),pointer,value.utf8.count,bytes,bytes.count,CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),600_000,&result,32)
        }
        return salt+":"+Data(result).base64EncodedString()
    }
    static func equal(_ a:String,_ b:String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x,y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    static func verify(_ value:String,_ encoded:String) -> Bool {
        guard let salt = encoded.split(separator:":").first else { return false }
        return equal(password(value,salt:String(salt)),encoded)
    }
}

// Only stored/deflated ordinary files; no shell extraction, symlinks, ZIP64, or archive paths.
enum PortalZIP {
    static let maxExpanded = 50_000_000
    static func extract(_ data:Data,to root:URL) throws -> Int {
        func fail() -> PortalFailure { PortalFailure(400,"ZIP ไม่ปลอดภัยหรือไม่รองรับ ใช้ ZIP ปกติที่มี index.html และไฟล์ static ไม่เกิน 50 MB") }
        func u16(_ at:Int) throws -> Int { guard at >= 0, at+2 <= data.count else { throw fail() }; return Int(data[at]) | Int(data[at+1]) << 8 }
        func u32(_ at:Int) throws -> Int { try u16(at) | (u16(at+2) << 16) }
        guard data.count >= 22, data.count <= 10_000_000 else { throw fail() }
        var end:Int?
        for i in stride(from:data.count-22,through:max(0,data.count-65557),by:-1) {
            if try u32(i) == 0x06054b50, i+22+(try u16(i+20)) == data.count { end = i; break }
        }
        guard let end, try u16(end+4) == 0, try u16(end+6) == 0 else { throw fail() }
        let entries = try u16(end+10), central = try u32(end+16), centralSize = try u32(end+12)
        guard entries > 0, entries <= 2000, try u16(end+8) == entries, central+centralSize == end else { throw fail() }
        var at = central, total = 0, names = Set<String>()
        let fm = FileManager.default
        for _ in 0..<entries {
            guard try u32(at) == 0x02014b50 else { throw fail() }
            let flags = try u16(at+8), method = try u16(at+10), crc = try u32(at+16)
            let compressed = try u32(at+20), expanded = try u32(at+24)
            let n = try u16(at+28), extra = try u16(at+30), comment = try u16(at+32)
            let attributes = try u32(at+38), offset = try u32(at+42)
            guard at+46+n+extra+comment <= end, try u16(at+34) == 0, flags & 1 == 0, [0,8].contains(method), expanded <= maxExpanded-total,
                  let name = String(data:data[(at+46)..<(at+46+n)],encoding:.utf8) else { throw fail() }
            at += 46+n+extra+comment
            let parts = name.split(separator:"/",omittingEmptySubsequences:false)
            guard !name.isEmpty, name.utf8.count <= 240, !name.hasPrefix("/"), !name.contains("\\"), !name.contains(":"), !name.unicodeScalars.contains(where:{$0.value < 32}),
                  !parts.dropLast(name.hasSuffix("/") ? 1 : 0).contains(where:{$0.isEmpty || $0.hasPrefix(".")}),
                  names.insert(name.trimmingCharacters(in:CharacterSet(charactersIn:"/")).lowercased()).inserted else { throw fail() }
            let fileType = (attributes >> 16) & 0xf000
            guard fileType == 0 || fileType == 0x8000 || (fileType == 0x4000 && name.hasSuffix("/")) else { throw fail() }
            guard try u32(offset) == 0x04034b50, try u16(offset+8) == method, try u16(offset+6) == flags else { throw fail() }
            let localN = try u16(offset+26), localExtra = try u16(offset+28), start = offset+30+localN+localExtra
            guard offset+30+localN <= central, start+compressed <= central,
                  String(data:data[(offset+30)..<(offset+30+localN)],encoding:.utf8) == name else { throw fail() }
            if name.hasSuffix("/") { guard expanded == 0 else { throw fail() }; continue }
            let packed = Data(data[start..<(start+compressed)])
            var unpacked:Data
            if method == 0 { guard compressed == expanded else { throw fail() }; unpacked = packed }
            else {
                var stream = z_stream()
                guard inflateInit2_(&stream,-MAX_WBITS,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw fail() }
                defer { inflateEnd(&stream) }
                unpacked = Data(count:max(1,expanded))
                let result = packed.withUnsafeBytes { input in unpacked.withUnsafeMutableBytes { output -> Int32 in
                    stream.next_in = UnsafeMutablePointer<UInt8>(mutating:input.bindMemory(to:UInt8.self).baseAddress)
                    stream.avail_in = uInt(compressed); stream.next_out = output.bindMemory(to:UInt8.self).baseAddress; stream.avail_out = uInt(max(1,expanded))
                    return inflate(&stream,Z_FINISH)
                } }
                guard result == Z_STREAM_END, stream.total_out == expanded, stream.total_in == compressed else { throw fail() }
                unpacked.count = expanded
            }
            let actualCRC = unpacked.withUnsafeBytes { crc32(0,$0.bindMemory(to:UInt8.self).baseAddress,uInt(expanded)) }
            guard actualCRC == crc else { throw fail() }
            let target = root.appendingPathComponent(name)
            try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try unpacked.write(to:target,options:.withoutOverwriting)
            total += expanded
        }
        guard at == end, fm.fileExists(atPath:root.appendingPathComponent("index.html").path) else { throw PortalFailure(400,"ZIP ต้องมี index.html ที่ระดับบนสุด ไม่ครอบด้วยโฟลเดอร์ build/dist") }
        return total
    }
}

final class PortalStore {
    let root:URL
    private let lock = NSRecursiveLock()
    private(set) var state:PortalState
    private var authAttempts:[Date] = []
    private var fileLock:Int32 = -1
    private(set) var database:PortalDatabase!
    deinit { if fileLock >= 0 { flock(fileLock,LOCK_UN); Darwin.close(fileLock) } }
    var now:()->Date = { Date() }
    let maxDiskBytes = 5_000_000_000
    init(root:URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let url = root.appendingPathComponent("portal.json")
        state = PortalState()
        let descriptor = Darwin.open(root.appendingPathComponent(".lock").path,O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard descriptor >= 0 else { throw HostingError("เปิด lock ของ Customer Portal ไม่ได้") }
        guard flock(descriptor,LOCK_EX | LOCK_NB) == 0 else { Darwin.close(descriptor); throw HostingError("Customer Portal ใช้ข้อมูลชุดนี้อยู่ในแอปอีกตัว กรุณาปิดตัวเดิมก่อน") }
        fileLock = descriptor
        database = try PortalDatabase(url:root.appendingPathComponent("portal.sqlite"))
        if try database.initialized {
            state = try database.load()
            try Self.validate(state)
        } else {
            if FileManager.default.fileExists(atPath:url.path) {
                let data = try Data(contentsOf:url)
                state = try JSONDecoder().decode(PortalState.self,from:data)
                try Self.validate(state)
                var names = ["portal-before-sqlite.json"]
                if state.schema == 1 { names.append("portal-before-manual-payments.json") }
                if state.schema <= 2 { names.append("portal-before-subscription-lifecycle.json") }
                for name in names {
                    let backup = root.appendingPathComponent(name)
                    if !FileManager.default.fileExists(atPath:backup.path) { try data.write(to:backup,options:.withoutOverwriting) }
                    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:backup.path)
                }
                if state.schema == 1 {
                    for i in state.orders.indices { state.orders[i].status = "legacy_simulation" }
                    state.subscriptions = []
                    audit("system","manual-payment-migration","เก็บบัญชีและไฟล์เดิม ยกเลิกสิทธิ์จากการจ่ายเงินจำลอง")
                }
            }
            state.schema = 4
            try database.save(state,previous:nil)
            try database.integrityCheck()
        }
        // Older releases must fail closed rather than reopen stale customer records.
        let marker = Data(#"{"schema":4,"storage":"sqlite","database":"portal.sqlite"}"#.utf8)
        try marker.write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }

    static func validate(_ state:PortalState) throws {
        let users = Set(state.users.map{$0.id}), sites = Set(state.sites.map{$0.id})
        guard [1,2,3,4].contains(state.schema), users.count == state.users.count, sites.count == state.sites.count,
              state.users.allSatisfy({UUID(uuidString:$0.id) != nil}),
              Set(state.sites.map{$0.slug}).count == state.sites.count,
              state.sites.allSatisfy({ site in
                  UUID(uuidString:site.id) != nil && users.contains(site.userID) && site.slug.range(of:#"^[a-z0-9][a-z0-9-]{2,39}$"#,options:.regularExpression) != nil &&
                  (site.domain.isEmpty || (try? HostingValidation.domain(site.domain)) == site.domain) &&
                  site.revisions.count <= 5 && Set(site.revisions.map{$0.id}).count == site.revisions.count &&
                  site.revisions.allSatisfy{UUID(uuidString:$0.id) != nil && $0.bytes >= 0 && $0.bytes <= PortalZIP.maxExpanded} &&
                  (site.current == nil || site.revisions.contains{$0.id == site.current})
              }) else { throw HostingError("ข้อมูล Customer Portal ไม่ถูกต้อง หยุดเปิดเพื่อป้องกันข้อมูลเดิม") }
    }
    func locked<T>(_ block:() throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try block() }
    func transaction<T>(_ block:() throws -> T) throws -> T {
        try locked {
            let before = state
            do {
                let value = try block()
                state.sessions.removeAll{$0.expires <= now()}
                if state.audit.count > 2000 { state.audit.removeFirst(state.audit.count-2000) }
                try database.save(state,previous:before)
                return value
            } catch { state = before; throw error }
        }
    }
    private func audit(_ user:String,_ action:String,_ subject:String) { state.audit.append(PortalAudit(userID:user,action:action,subject:subject)) }
    private func passwordCheck(_ password:String) throws {
        guard password.count >= 12, password.utf8.count <= 128 else { throw PortalFailure(400,"ใช้รหัสผ่านอย่างน้อย 12 ตัวอักษร และไม่เกิน 128 bytes") }
    }
    private func email(_ value:String) throws -> String {
        let email = value.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard email.count <= 254, email.range(of:#"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}$"#,options:.regularExpression) != nil else { throw PortalFailure(400,"อีเมลไม่ถูกต้อง") }
        return email
    }
    private func throttle() throws {
        authAttempts = authAttempts.filter{now().timeIntervalSince($0) < 60}
        guard authAttempts.count < 20 else { throw PortalFailure(429,"ลองใหม่ภายในหนึ่งนาที") }
        authAttempts.append(now())
    }
    func register(email value:String,password:String,admin:Bool = false) throws -> [String:Any] {
        try transaction {
            try throttle(); let address = try email(value); try passwordCheck(password)
            guard state.users.count < 200, !state.users.contains(where:{$0.email == address}) else { throw PortalFailure(409,"ไม่สามารถสมัครด้วยอีเมลนี้ได้") }
            let recovery = PortalCrypto.token()
            let user = PortalUser(email:address,password:PortalCrypto.password(password),recovery:PortalCrypto.hash(recovery),admin:admin)
            state.users.append(user); audit(user.id,"register",admin ? "admin" : "customer")
            return ["token":session(user.id),"recoveryCode":recovery,"user":publicUser(user)]
        }
    }
    private func session(_ id:String) -> String {
        let token = PortalCrypto.token()
        state.sessions.removeAll{$0.userID == id && $0.expires <= now()}
        let existing = state.sessions.filter{$0.userID == id}
        if existing.count >= 5, let first = existing.first { state.sessions.removeAll{$0.hash == first.hash} }
        state.sessions.append(PortalSession(hash:PortalCrypto.hash(token),userID:id,expires:now().addingTimeInterval(86400)))
        return token
    }
    func login(email value:String,password:String) throws -> [String:Any] {
        try transaction {
            try throttle(); let address = try email(value)
            guard password.utf8.count <= 128 else { throw PortalFailure(401,"อีเมลหรือรหัสผ่านไม่ถูกต้อง") }
            let user = state.users.first{$0.email == address}
            let valid = PortalCrypto.verify(password,user?.password ?? ("dummy:"+String(repeating:"0",count:44)))
            guard let user, valid, !user.suspended else { throw PortalFailure(401,"อีเมลหรือรหัสผ่านไม่ถูกต้อง") }
            audit(user.id,"login",user.id); return ["token":session(user.id),"user":publicUser(user)]
        }
    }
    func reset(email value:String,code:String,password:String) throws -> [String:Any] {
        try transaction {
            try throttle(); try passwordCheck(password)
            let address = try email(value)
            guard let index = state.users.firstIndex(where:{$0.email == address}), !code.isEmpty, PortalCrypto.equal(state.users[index].recovery,PortalCrypto.hash(code)) else { throw PortalFailure(400,"อีเมลหรือรหัสกู้คืนไม่ถูกต้อง") }
            let recovery = PortalCrypto.token(), id = state.users[index].id
            state.users[index].password = PortalCrypto.password(password); state.users[index].recovery = PortalCrypto.hash(recovery)
            state.sessions.removeAll{$0.userID == id}; audit(id,"password-reset",id)
            return ["recoveryCode":recovery]
        }
    }
    func authenticate(_ token:String) throws -> PortalUser {
        try locked {
            guard !token.isEmpty, let session = state.sessions.first(where:{$0.hash == PortalCrypto.hash(token) && $0.expires > now()}), let user = state.users.first(where:{$0.id == session.userID && !$0.suspended}) else { throw PortalFailure(401,"กรุณาเข้าสู่ระบบใหม่") }
            return user
        }
    }
    func logout(_ token:String) throws { try transaction { state.sessions.removeAll{$0.hash == PortalCrypto.hash(token)} } }
    func publicUser(_ user:PortalUser) -> [String:Any] { ["id":user.id,"email":user.email,"admin":user.admin,"suspended":user.suspended] }
    private func owned(_ id:String,_ user:PortalUser) throws -> Int {
        guard let index = state.sites.firstIndex(where:{$0.id == id && $0.userID == user.id}) else { throw PortalFailure(404,"ไม่พบเว็บไซต์") }; return index
    }
    private func effectiveSubscription(_ userID:String) -> PortalSubscription? {
        guard var subscription = state.subscriptions.first(where:{$0.userID == userID}) else { return nil }
        if let next = subscription.nextTerm, now() >= next.startsAt {
            subscription.plan = next.plan; subscription.orderID = next.orderID; subscription.expires = next.expires; subscription.nextTerm = nil
        }
        return subscription
    }
    private func materialize(_ userID:String) {
        if let index = state.subscriptions.firstIndex(where:{$0.userID == userID}), let current = effectiveSubscription(userID) { state.subscriptions[index] = current }
    }
    private func entitlement(_ userID:String) throws -> PortalPlan {
        guard state.users.contains(where:{$0.id == userID && !$0.suspended}), let subscription = effectiveSubscription(userID), subscription.expires > now() else { throw PortalFailure(402,"แพ็กเกจยังไม่เปิดใช้งานหรือหมดอายุแล้ว") }
        return try PortalPlan.get(subscription.plan)
    }
    private func allocation(_ userID:String) throws -> PortalPlan {
        let current = try entitlement(userID)
        if let next = effectiveSubscription(userID)?.nextTerm { return try PortalPlan.get(next.plan) }
        return current
    }
    private func fits(_ userID:String,_ plan:PortalPlan) -> Bool {
        let sites = state.sites.filter{$0.userID == userID}
        return sites.count <= plan.sites && storage(userID) <= plan.storage && (plan.id == "pro" || !sites.contains{!$0.domain.isEmpty})
    }
    private func quote(_ userID:String,_ plan:PortalPlan) throws -> PortalPlanQuote {
        guard let current = effectiveSubscription(userID), current.expires > now() else { return PortalPlanQuote(kind:"purchase",amount:plan.price,basis:nil) }
        guard current.cancelAtPeriodEnd != true else { throw PortalFailure(409,"ยกเลิกการตั้งหยุดแพ็กเกจก่อนซื้อหรือต่ออายุ") }
        guard current.nextTerm == nil else { throw PortalFailure(409,"มีแพ็กเกจรอบถัดไปที่ชำระแล้ว กรุณารอให้เริ่มรอบนั้นก่อนเปลี่ยนอีกครั้ง") }
        let old = try PortalPlan.get(current.plan)
        if plan.id == old.id { return PortalPlanQuote(kind:"renewal",amount:plan.price,basis:current) }
        if plan.price > old.price {
            let amount = max(1,Int(ceil(Double(plan.price-old.price)*current.expires.timeIntervalSince(now())/(30*86400))))
            return PortalPlanQuote(kind:"upgrade",amount:amount,basis:current)
        }
        return PortalPlanQuote(kind:"downgrade",amount:plan.price,basis:current)
    }
    func subscriptionAction(_ user:PortalUser,action:String) throws {
        try transaction {
            materialize(user.id)
            guard let index = state.subscriptions.firstIndex(where:{$0.userID == user.id}), state.subscriptions[index].expires > now() else { throw PortalFailure(409,"ไม่มีแพ็กเกจที่ยังใช้งานอยู่ หากหมดอายุให้ซื้อแพ็กเกจใหม่") }
            guard ["cancel","resume"].contains(action) else { throw PortalFailure(400,"Unsupported subscription action") }
            if action == "cancel" {
                guard !state.orders.contains(where:{$0.userID == user.id && $0.status == "pending_review"}) else { throw PortalFailure(409,"มีรายการโอนรอตรวจ ให้ผู้ดูแลตรวจหรือส่งกลับก่อนยกเลิก") }
                for i in state.orders.indices where state.orders[i].userID == user.id && ["awaiting_transfer","rejected"].contains(state.orders[i].status) { state.orders[i].status = "cancelled" }
                state.subscriptions[index].cancelAtPeriodEnd = true
            } else { state.subscriptions[index].cancelAtPeriodEnd = false }
            audit(user.id,"subscription-"+action,state.subscriptions[index].orderID)
        }
    }
    func cancelOrder(_ user:PortalUser,id:String) throws {
        try transaction {
            guard let index = state.orders.firstIndex(where:{$0.id == id && $0.userID == user.id}) else { throw PortalFailure(404,"ไม่พบคำสั่งซื้อ") }
            if state.orders[index].status == "cancelled" { return }
            guard ["awaiting_transfer","rejected"].contains(state.orders[index].status) else { throw PortalFailure(409,"ยกเลิกรายการที่รอตรวจยอดหรืออนุมัติแล้วไม่ได้ กรุณาติดต่อผู้ดูแล") }
            state.orders[index].status = "cancelled"; audit(user.id,"order-cancelled",id)
        }
    }
    private func storage(_ userID:String? = nil) -> Int { state.sites.filter{userID == nil || $0.userID == userID}.flatMap{$0.revisions}.reduce(0){$0+$1.bytes} }
    func dashboard(_ user:PortalUser) throws -> [String:Any] {
        try locked {
            let subscription = effectiveSubscription(user.id)
            let used = storage(user.id), limit = (try? PortalPlan.get(subscription?.plan ?? "").storage) ?? 0
            let usage:[String:Any] = ["used":used,"limit":limit,"remaining":max(0,limit-used),"percent":limit > 0 ? Double(used)/Double(limit)*100 : 0,"active":subscription.map{$0.expires > now()} ?? false,"sites":state.sites.filter{$0.userID == user.id}.map { site -> [String:Any] in
                let total = site.revisions.reduce(0){$0+$1.bytes}, current = site.revisions.first{$0.id == site.current}?.bytes ?? 0
                return ["id":site.id,"name":site.name,"used":total,"published":current,"history":total-current,"revisions":site.revisions.count]
            }]
            return ["user":publicUser(user),"plans":try object(PortalPlan.all),"subscription":try subscription.map{try object($0)} ?? NSNull(),"storageUsed":storage(user.id),"sites":try object(state.sites.filter{$0.userID == user.id}),"orders":try object(state.orders.filter{$0.userID == user.id}.reversed()),"now":now().timeIntervalSince1970,"subscriptionStatus":subscription.map { $0.expires <= now() ? ($0.cancelAtPeriodEnd == true ? "cancelled" : "expired") : ($0.cancelAtPeriodEnd == true ? "cancel_scheduled" : "active") } ?? "none","paymentMode":"manual_transfer","bankConfigured":state.bankAccount != nil,"usage":usage]
        }
    }
    func order(_ user:PortalUser,plan:String,key:String) throws -> [String:Any] {
        try transaction {
            guard state.users.contains(where:{$0.id == user.id && !$0.suspended}) else { throw PortalFailure(401,"กรุณาเข้าสู่ระบบใหม่") }
            let package = try PortalPlan.get(plan)
            guard UUID(uuidString:key) != nil else { throw PortalFailure(400,"Invalid idempotency key") }
            if let old = state.orders.first(where:{$0.userID == user.id && $0.key == key}) {
                guard old.plan == plan else { throw PortalFailure(409,"คำสั่งซื้อเดิมใช้กับแพ็กเกจอื่นแล้ว") }; return try object(old) as! [String:Any]
            }
            guard let account = state.bankAccount else { throw PortalFailure(409,"ผู้ให้บริการยังไม่ได้ตั้งบัญชีรับโอน กรุณาติดต่อผู้ดูแล") }
            try account.validate()
            guard state.users.contains(where:{$0.admin && !$0.suspended}) else { throw PortalFailure(409,"ยังไม่มีผู้ดูแลสำหรับตรวจยอด กรุณาติดต่อผู้ให้บริการ") }
            guard state.orders.filter({$0.userID == user.id}).count < 500 else { throw PortalFailure(429,"เกินจำนวนคำสั่งซื้อทดลอง") }
            guard state.sites.filter({$0.userID == user.id}).count <= package.sites, storage(user.id) <= package.storage else { throw PortalFailure(409,"แพ็กเกจเล็กกว่าทรัพยากรที่ใช้อยู่") }
            materialize(user.id)
            guard !state.orders.contains(where:{$0.userID == user.id && ["awaiting_transfer","pending_review","rejected"].contains($0.status)}) else { throw PortalFailure(409,"มีคำสั่งซื้อที่ยังไม่เสร็จ กรุณาดำเนินการหรือยกเลิกคำสั่งซื้อเดิมก่อน") }
            guard fits(user.id,package) else { throw PortalFailure(409,"ลดจำนวนเว็บ พื้นที่ และนำโดเมน Pro ออกให้ตรงแพ็กเกจก่อน ระบบจะไม่ลบข้อมูลให้เอง") }
            let quoted = try quote(user.id,package)
            let order = PortalOrder(userID:user.id,plan:plan,key:key,amount:quoted.amount,account:account,kind:quoted.kind,basisPlan:quoted.basis?.plan,basisExpires:quoted.basis?.expires,basisOrderID:quoted.basis?.orderID)
            state.orders.append(order); audit(user.id,"checkout-created",order.id)
            return try object(order) as! [String:Any]
        }
    }
    func configureBank(_ account:PortalBankAccount) throws {
        try transaction { try account.validate(); state.bankAccount = account; audit("local-owner","bank-account-updated",account.bank) }
    }
    func bankAccount() -> PortalBankAccount? { locked { state.bankAccount } }
    static func satang(_ value:String) throws -> Int {
        guard value.range(of:#"^[0-9]{1,7}(?:\.[0-9]{1,2})?$"#,options:.regularExpression) != nil else { throw PortalFailure(400,"ยอดเงินต้องเป็นตัวเลขทศนิยมไม่เกิน 2 ตำแหน่ง") }
        let parts = value.split(separator:"."); let fraction = parts.count == 2 ? String(parts[1]).padding(toLength:2,withPad:"0",startingAt:0) : "00"
        guard let whole = Int(parts[0]), let cents = Int(fraction), whole*100+cents > 0 else { throw PortalFailure(400,"ยอดเงินไม่ถูกต้อง") }
        return whole*100+cents
    }
    func reportTransfer(_ user:PortalUser,orderID:String,amount:Int,paidAt:Date,reference:String,note:String) throws {
        try transaction {
            guard let index = state.orders.firstIndex(where:{$0.id == orderID && $0.userID == user.id}) else { throw PortalFailure(404,"ไม่พบคำสั่งซื้อ") }
            let order = state.orders[index]
            guard order.account != nil, amount > 0, amount <= 999_999_999, reference.count >= 4, reference.count <= 120, note.count <= 500,
                  paidAt <= now().addingTimeInterval(300), paidAt >= order.created.addingTimeInterval(-86400) else { throw PortalFailure(400,"ตรวจยอด วันเวลา และเลขอ้างอิงการโอน") }
            if order.status == "pending_review", let old = order.transfer, old.amount == amount, old.paidAt == paidAt, old.reference == reference, old.note == note { return }
            guard ["awaiting_transfer","rejected"].contains(order.status) else { throw PortalFailure(409,"รายการนี้ส่งตรวจหรืออนุมัติแล้ว") }
            state.orders[index].transfer = PortalTransfer(amount:amount,paidAt:paidAt,reference:reference,note:note,reportedAt:now())
            state.orders[index].review = nil; state.orders[index].status = "pending_review"
            audit(user.id,"transfer-reported",orderID)
        }
    }
    func reviewTransfer(_ reviewer:PortalUser,orderID:String,decision:String,amount:Int,bankReference:String,note:String) throws {
        try transaction {
            guard state.users.contains(where:{$0.id == reviewer.id && $0.admin && !$0.suspended}) else { throw PortalFailure(403,"เฉพาะผู้ดูแลที่มีสิทธิ์ตรวจยอด") }
            guard let index = state.orders.firstIndex(where:{$0.id == orderID}) else { throw PortalFailure(404,"ไม่พบคำสั่งซื้อ") }
            let order = state.orders[index]
            guard ["approve","reject"].contains(decision), note.count <= 500 else { throw PortalFailure(400,"คำสั่งตรวจยอดไม่ถูกต้อง") }
            if order.status == "paid", decision == "approve", let prior = order.review,
               prior.amount == amount, prior.bankReference == bankReference { return }
            guard order.status == "pending_review", let transfer = order.transfer, order.account != nil else { throw PortalFailure(409,"รายการนี้ยังไม่ได้แจ้งโอนหรือประมวลผลแล้ว") }
            if decision == "reject" {
                guard !note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw PortalFailure(400,"ระบุเหตุผลที่ไม่อนุมัติ") }
                state.orders[index].status = "rejected"
            } else {
                guard amount == order.amount, transfer.amount == amount, bankReference.count >= 4, bankReference.count <= 120 else { throw PortalFailure(409,"ยอดรับจริงต้องตรงกับคำสั่งซื้อและยอดแจ้งโอน พร้อมเลขอ้างอิงจากธนาคาร") }
                let normalized = bankReference.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
                guard !state.orders.contains(where:{$0.id != orderID && $0.status == "paid" && $0.review?.bankReference.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() == normalized}) else { throw PortalFailure(409,"รายการเดินบัญชีนี้ถูกใช้อนุมัติคำสั่งซื้ออื่นแล้ว") }
                guard state.users.contains(where:{$0.id == order.userID && !$0.suspended}) else { throw PortalFailure(409,"บัญชีลูกค้าถูกระงับ") }
                let plan = try PortalPlan.get(order.plan)
                guard storage(order.userID) <= plan.storage, state.sites.filter({$0.userID == order.userID}).count <= plan.sites else { throw PortalFailure(409,"โควตาแพ็กเกจไม่พอกับเว็บที่มีอยู่ ยังไม่เปิดสิทธิ์") }
                materialize(order.userID)
                let previous = effectiveSubscription(order.userID)
                let kind = order.kind ?? "legacy"
                if let basis = order.basisExpires {
                    guard let previous, previous.expires == basis, previous.plan == order.basisPlan, previous.orderID == order.basisOrderID,
                          previous.nextTerm == nil, previous.cancelAtPeriodEnd != true else { throw PortalFailure(409,"แพ็กเกจเปลี่ยนหลังออกคำสั่งซื้อ กรุณาตรวจรายการใหม่ก่อนรับรองยอด") }
                }
                guard fits(order.userID,plan) else { throw PortalFailure(409,"ทรัพยากรเกินแพ็กเกจ กรุณาให้ลูกค้าปรับก่อนอนุมัติ") }
                var activated:PortalSubscription
                if kind == "upgrade" {
                    guard var existing = previous, existing.expires > now() else { throw PortalFailure(409,"รอบเดิมหมดอายุแล้ว ไม่สามารถใช้อัปเกรดราคาเดิม กรุณาติดต่อจัดการยอดกับลูกค้า") }
                    existing.plan = plan.id; existing.orderID = order.id; activated = existing
                } else if kind == "downgrade", var existing = previous, existing.expires > now() {
                    existing.nextTerm = PortalNextTerm(plan:plan.id,orderID:order.id,startsAt:existing.expires,expires:existing.expires.addingTimeInterval(30*86400))
                    activated = existing
                } else {
                    if kind == "purchase", let previous, previous.expires > now() { throw PortalFailure(409,"บัญชีมีแพ็กเกจเปิดใช้งานแล้ว กรุณาตรวจคำสั่งซื้อใหม่") }
                    let expires = max(now(),previous?.expires ?? now()).addingTimeInterval(30*86400)
                    activated = PortalSubscription(userID:order.userID,plan:plan.id,orderID:order.id,expires:expires)
                }
                state.subscriptions.removeAll{$0.userID == order.userID}; state.subscriptions.append(activated)
                if !state.sites.contains(where:{$0.userID == order.userID}) { state.sites.append(PortalSite(userID:order.userID,name:"My first website",slug:"site-"+String(UUID().uuidString.prefix(8)).lowercased())) }
                state.orders[index].status = "paid"
            }
            state.orders[index].review = PortalPaymentReview(adminID:reviewer.id,decision:decision,note:note,bankReference:bankReference,amount:amount,reviewedAt:now())
            audit(reviewer.id,"transfer-"+decision,orderID)
        }
    }
    func createSite(_ user:PortalUser,name:String,slug:String) throws {
        try transaction {
            let plan = try allocation(user.id)
            guard state.sites.filter({$0.userID == user.id}).count < plan.sites else { throw PortalFailure(409,"ครบจำนวนเว็บไซต์ในแพ็กเกจแล้ว") }
            guard !name.isEmpty, name.count <= 80, slug.range(of:#"^[a-z0-9][a-z0-9-]{2,39}$"#,options:.regularExpression) != nil else { throw PortalFailure(400,"ใช้ชื่อ URL ภาษาอังกฤษ ตัวเลข และขีดกลาง 3–40 ตัว") }
            guard !state.sites.contains(where:{$0.slug == slug}) else { throw PortalFailure(409,"ชื่อ URL นี้ถูกใช้แล้ว") }
            let site = PortalSite(userID:user.id,name:name,slug:slug); state.sites.append(site); audit(user.id,"site-created",site.id)
        }
    }
    func updateSite(_ user:PortalUser,id:String,action:String,value:String) throws {
        if action == "delete-revision" {
            try locked {
                let index = try owned(id,user)
                guard state.sites[index].current != value, state.sites[index].revisions.contains(where:{$0.id == value}) else { throw PortalFailure(409,"ลบเวอร์ชันที่ใช้อยู่ไม่ได้") }
                let original = releaseURL(id,value), trash = root.appendingPathComponent(".trash-"+UUID().uuidString)
                try FileManager.default.moveItem(at:original,to:trash)
                do {
                    try transaction { state.sites[index].revisions.removeAll{$0.id == value}; audit(user.id,action,id) }
                } catch { try? FileManager.default.moveItem(at:trash,to:original); throw error }
                try? FileManager.default.removeItem(at:trash)
            }
            return
        }
        try transaction {
            let index = try owned(id,user)
            if action == "enabled" { _ = try entitlement(user.id); state.sites[index].enabled = value == "true" }
            else if action == "spa" { _ = try entitlement(user.id); state.sites[index].spa = value == "true" }
            else if action == "rollback" {
                _ = try entitlement(user.id)
                guard state.sites[index].revisions.contains(where:{$0.id == value}) else { throw PortalFailure(404,"ไม่พบเวอร์ชัน") }
                state.sites[index].current = value
            } else if action == "remove-domain" {
                state.sites[index].domain = ""; state.sites[index].domainToken = ""; state.sites[index].domainVerified = false
            } else if action == "domain" {
                let plan = try allocation(user.id); guard plan.id == "pro" else { throw PortalFailure(403,"โดเมนของตัวเองใช้ได้ใน Pro") }
                let domain = try HostingValidation.domain(value)
                guard !domain.hasSuffix(".localhost"), !HostRouter.isAddress(domain), !state.sites.contains(where:{$0.id != id && $0.domain == domain}) else { throw PortalFailure(409,"โดเมนนี้ไม่พร้อมใช้งาน") }
                state.sites[index].domain = domain; state.sites[index].domainToken = PortalCrypto.token(); state.sites[index].domainVerified = false
            } else { throw PortalFailure(400,"Unsupported action") }
            audit(user.id,action,id)
        }
    }
    func deleteSite(_ user:PortalUser,id:String) throws {
        try locked {
            let index = try owned(id,user), source = root.appendingPathComponent("sites/"+id)
            let trash = root.appendingPathComponent(".trash-site-"+UUID().uuidString), fm = FileManager.default
            let exists = fm.fileExists(atPath:source.path)
            if exists { try fm.moveItem(at:source,to:trash) }
            do { try transaction { state.sites.remove(at:index); audit(user.id,"site-deleted",id) } }
            catch { if exists { try? fm.moveItem(at:trash,to:source) }; throw error }
            if exists { try fm.removeItem(at:trash) }
        }
    }
    // Local Mac owner command only; never exposed through the customer API.
    func resetTestAccount(email address:String) throws {
        try locked {
            guard let user = state.users.first(where:{$0.email == address.lowercased()}), !user.admin else { throw PortalFailure(404,"ไม่พบบัญชีลูกค้าทดลอง") }
            guard !state.orders.contains(where:{$0.userID == user.id && $0.review?.decision == "approve"}) else { throw PortalFailure(409,"บัญชีมีรายการที่แอดมินรับรองยอดจริงแล้ว ไม่อนุญาตให้ล้างเป็นบัญชีทดลอง") }
            let ownedSites = state.sites.filter{$0.userID == user.id}
            let backup = root.deletingLastPathComponent().appendingPathComponent("portal-before-account-reset-"+UUID().uuidString+".miniserveportalbackup")
            try snapshot(to:backup)
            try transaction {
                state.sessions.removeAll{$0.userID == user.id}
                state.subscriptions.removeAll{$0.userID == user.id}
                state.orders.removeAll{$0.userID == user.id}
                state.sites.removeAll{$0.userID == user.id}
                state.audit.removeAll{$0.userID == user.id}
                state.users.removeAll{$0.id == user.id}
                audit("local-owner","test-account-reset",user.id)
            }
            for site in ownedSites {
                let folder = root.appendingPathComponent("sites/"+site.id)
                if FileManager.default.fileExists(atPath:folder.path) { try FileManager.default.removeItem(at:folder) }
            }
        }
    }
    func deploy(_ user:PortalUser,id:String,archive:Data) throws {
        try locked {
            let index = try owned(id,user), plan = try allocation(user.id)
            guard state.sites[index].revisions.count < 5 else { throw PortalFailure(409,"เก็บได้ 5 เวอร์ชัน ลบเวอร์ชันเก่าก่อน") }
            let revision = UUID().uuidString, target = releaseURL(id,revision)
            let stage = root.appendingPathComponent("staging/"+revision)
            let fm = FileManager.default
            try fm.createDirectory(at:stage,withIntermediateDirectories:true)
            defer { try? fm.removeItem(at:stage) }
            let free = (try fm.attributesOfFileSystem(forPath:root.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            guard free > 150_000_000 else { throw PortalFailure(409,"พื้นที่เครื่องไม่เพียงพอ") }
            let bytes = try PortalZIP.extract(archive,to:stage)
            guard storage(user.id)+bytes <= plan.storage, storage()+bytes <= maxDiskBytes else { throw PortalFailure(409,"พื้นที่แพ็กเกจหรือเครื่องทดลองเต็ม") }
            try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try fm.moveItem(at:stage,to:target)
            do {
                try transaction {
                    state.sites[index].revisions.append(PortalRevision(id:revision,bytes:bytes))
                    state.sites[index].current = revision; audit(user.id,"deploy",id)
                }
            } catch { try? fm.removeItem(at:target); throw error }
        }
    }
    func verifyDomain(_ user:PortalUser,id:String) throws {
        let pending:(String,String) = try locked {
            let site = state.sites[try owned(id,user)]; _ = try entitlement(user.id)
            guard !site.domain.isEmpty else { throw PortalFailure(400,"บันทึกโดเมนก่อน") }
            return (site.domain,site.domainToken)
        }
        var components = URLComponents(string:"https://cloudflare-dns.com/dns-query")!
        components.queryItems = [URLQueryItem(name:"name",value:"_miniserve."+pending.0),URLQueryItem(name:"type",value:"TXT")]
        var request = URLRequest(url:components.url!); request.setValue("application/dns-json",forHTTPHeaderField:"Accept"); request.timeoutInterval = 8
        let box = PortalDNSResult(), done = DispatchSemaphore(value:0)
        let session = URLSession(configuration:.ephemeral); defer { session.invalidateAndCancel() }
        let task = session.dataTask(with:request) { data,response,_ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data, data.count < 65536,
               let json = try? JSONSerialization.jsonObject(with:data) as? [String:Any], let answers = json["Answer"] as? [[String:Any]] {
                box.valid = answers.contains { ($0["type"] as? Int) == 16 && ($0["data"] as? String)?.replacingOccurrences(of:"\"",with:"") == pending.1 }
            }
            done.signal()
        }
        task.resume()
        guard done.wait(timeout:.now()+10) == .success, box.valid else { task.cancel(); throw PortalFailure(409,"ยังไม่พบ TXT ที่ตรงกัน หรือ DNS ติดต่อไม่ได้ ลองใหม่ภายหลัง") }
        try transaction {
            let index = try owned(id,user)
            guard state.sites[index].domain == pending.0, state.sites[index].domainToken == pending.1 else { throw PortalFailure(409,"โดเมนเปลี่ยนระหว่างตรวจ") }
            state.sites[index].domainVerified = true; audit(user.id,"domain-verified",id)
        }
    }
    static func restore(from source:URL,to target:URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath:source.appendingPathComponent("integrity.json").path) else { throw HostingError("Portal backup ต้องมี checksum") }
        try BackupIntegrity.verify(source)
        var targetLock:Int32 = -1
        defer { if targetLock >= 0 { flock(targetLock,LOCK_UN); Darwin.close(targetLock) } }
        if fm.fileExists(atPath:target.path) {
            targetLock = Darwin.open(target.appendingPathComponent(".lock").path,O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC,0o600)
            guard targetLock >= 0, flock(targetLock,LOCK_EX | LOCK_NB) == 0 else { throw HostingError("Stop Customer Portal before restoring its database") }
        }
        let stage = target.deletingLastPathComponent().appendingPathComponent("portal-restore-"+UUID().uuidString)
        defer { try? fm.removeItem(at:stage) }
        try fm.copyItem(at:source,to:stage)
        try BackupIntegrity.verify(stage)
        do {
            let staged = try PortalStore(root:stage)
            try staged.transaction { staged.state.sessions = [] }
        }
        try? fm.removeItem(at:stage.appendingPathComponent("integrity.json"))
        let previous = target.deletingLastPathComponent().appendingPathComponent("portal-before-restore-"+UUID().uuidString)
        let exists = fm.fileExists(atPath:target.path)
        if exists { try fm.moveItem(at:target,to:previous) }
        do { try fm.moveItem(at:stage,to:target) }
        catch { if exists { try? fm.moveItem(at:previous,to:target) }; throw error }
    }
    func releaseURL(_ site:String,_ revision:String) -> URL { root.appendingPathComponent("sites/"+site+"/"+revision) }
    func serve(_ request:HTTPRequest,previewHost:String? = nil) -> HTTPResponse {
        locked {
            let host = HostRouter.hostname(request.host)
            var target = request.target, selected:PortalSite?
            if HostRouter.isAddress(host) || host == previewHost {
                let parts = request.target.split(separator:"/",maxSplits:3,omittingEmptySubsequences:false)
                guard parts.count >= 3, parts[1] == "sites" else { return .text(404,"Website not found") }
                let slug = String(parts[2]); selected = state.sites.first{$0.slug == slug}
                if parts.count == 3 {
                    var response = HTTPResponse.text(308,""); response.extraHeaders["Location"] = "/sites/"+slug+"/"; return response
                }
                target = "/"+parts[3]
            } else { selected = state.sites.first{$0.domainVerified && $0.domain == host} }
            guard let site = selected, site.enabled, let package = try? entitlement(site.userID), let current = site.current,
                  HostRouter.isAddress(host) || host == previewHost || package.id == "pro" else { return .text(404,"Website unavailable or subscription expired") }
            var config = HostingConfig()
            let native = HostingSite(id:site.id,name:site.name,folder:releaseURL(site.id,current).path,domains:HostRouter.isAddress(host) ? [] : [host],spa:site.spa)
            config.sites = [native]; config.defaultSiteID = native.id
            let routed = HTTPRequest(method:request.method,target:target,host:request.host)
            var response = HostRouter.route(routed,config:config)
            // Uploaded content receives an opaque origin, even in local path previews.
            response.extraHeaders["Content-Security-Policy"] = "sandbox allow-scripts; base-uri 'none'; form-action 'none'"
            response.extraHeaders["Access-Control-Allow-Origin"] = "*"
            response.extraHeaders["Referrer-Policy"] = "no-referrer"
            response.extraHeaders["Cache-Control"] = "no-store"
            return response
        }
    }
    func admin(_ user:PortalUser) throws -> [String:Any] {
        try locked {
            guard user.admin else { throw PortalFailure(403,"เฉพาะผู้ดูแล") }
            return ["customers":try database.customers(at:now()),"database":"SQLite","users":state.users.map{publicUser($0)},"orders":try object(state.orders.reversed()),"sites":try object(state.sites),"audit":try object(state.audit.reversed()),"storageUsed":storage(),"capacity":maxDiskBytes,"confirmedRevenue":state.orders.filter{$0.status == "paid"}.reduce(0){$0+$1.amount}]
        }
    }
    func administer(_ admin:PortalUser,userID:String,action:String) throws -> [String:Any] {
        try transaction {
            guard admin.admin, let i = state.users.firstIndex(where:{$0.id == userID}), userID != admin.id else { throw PortalFailure(403,"ไม่สามารถดำเนินการกับบัญชีนี้") }
            if action == "suspend" { state.users[i].suspended = true; state.sessions.removeAll{$0.userID == userID} }
            else if action == "resume" { state.users[i].suspended = false }
            else if action == "expire" { for n in state.subscriptions.indices where state.subscriptions[n].userID == userID { state.subscriptions[n].expires = now().addingTimeInterval(-1); state.subscriptions[n].nextTerm = nil } }
            else { throw PortalFailure(400,"Unsupported action") }
            audit(admin.id,action,userID); return ["ok":true]
        }
    }
    func snapshot(to destination:URL) throws {
        try locked {
            let fm = FileManager.default
            guard !destination.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path+"/") else { throw HostingError("เลือกโฟลเดอร์สำรองภายนอกข้อมูล Portal") }
            let stage = destination.appendingPathExtension("partial")
            defer { try? fm.removeItem(at:stage) }
            try fm.createDirectory(at:stage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let sites = root.appendingPathComponent("sites")
            if fm.fileExists(atPath:sites.path) { try fm.copyItem(at:sites,to:stage.appendingPathComponent("sites")) }
            try database.backup(to:stage.appendingPathComponent("portal.sqlite"))
            try BackupIntegrity.write(stage); try fm.moveItem(at:stage,to:destination)
        }
    }
    func object<T:Encodable>(_ value:T) throws -> Any {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        return try JSONSerialization.jsonObject(with:encoder.encode(value),options:.fragmentsAllowed)
    }
}

final class PortalExposure {
    private let lock = NSLock()
    private var panel:PublicTunnelRoute?, sites:PublicTunnelRoute?
    private var quick = false
    let configuredPanel:String, configuredSites:String
    init(panel:String = "",sites:String = "http://127.0.0.1:18091") { configuredPanel = panel; configuredSites = sites }
    func setPanel(_ route:PublicTunnelRoute?) { lock.lock(); defer { lock.unlock() }; panel = route }
    func setSites(_ route:PublicTunnelRoute?) { lock.lock(); defer { lock.unlock() }; sites = route }
    func useQuick(_ value:Bool) { lock.lock(); defer { lock.unlock() }; quick = value; if !value { panel = nil; sites = nil } }
    func snapshot() -> (String,String,PublicTunnelRoute?,PublicTunnelRoute?) {
        lock.lock(); defer { lock.unlock() }
        return (quick ? panel.map{"https://"+$0.host} ?? "" : configuredPanel,quick ? sites.map{"https://"+$0.host} ?? "" : configuredSites,panel,sites)
    }
    static func proof(_ request:HTTPRequest,_ route:PublicTunnelRoute?) -> HTTPResponse? {
        guard let route, request.method == "GET", HostRouter.hostname(request.host) == route.host,
              request.target == "/.well-known/miniserve-verify-"+route.proof else { return nil }
        var response = HTTPResponse.text(200,route.proof); response.extraHeaders["Cache-Control"] = "no-store"; return response
    }
}

final class PortalAPI {
    let store:PortalStore, web:URL
    let origin:String
    let exposure:PortalExposure
    var publicOrigin:String { exposure.snapshot().0 }
    var previewOrigin:String { exposure.snapshot().1 }
    init(store:PortalStore,web:URL,port:Int = PortalSettings.defaultPanelPort,publicOrigin:String = "",previewOrigin:String = "http://127.0.0.1:18091") {
        self.store = store; self.web = web; origin = "http://127.0.0.1:\(port)"; exposure = PortalExposure(panel:publicOrigin,sites:previewOrigin)
    }
    func handle(_ request:HTTPRequest) -> HTTPResponse {
        do {
            if let proof = PortalExposure.proof(request,exposure.snapshot().2) { return secure(proof) }
            let allowedHost = request.host == String(origin.dropFirst(7)) || (!publicOrigin.isEmpty && request.host == URL(string:publicOrigin)?.host)
            guard allowedHost else { throw PortalFailure(403,"Portal hostname ไม่ตรงกับการตั้งค่า") }
            let path = String(request.target.split(separator:"?",maxSplits:1).first ?? "")
            if !path.hasPrefix("/api/") {
                guard request.method == "GET" || request.method == "HEAD" else { throw PortalFailure(405,"Method not allowed") }
                let allowed = ["/":"index.html","/app.js":"app.js","/style.css":"style.css","/starter.zip":"starter.zip"]
                guard let file = allowed[path] else { throw PortalFailure(404,"Not found") }
                var config = HostingConfig(); let host = HostRouter.hostname(request.host); let site = HostingSite(name:"Portal",folder:web.path,domains:HostRouter.isAddress(host) ? [] : [host]); config.sites = [site]; config.defaultSiteID = site.id
                return secure(HostRouter.route(HTTPRequest(method:request.method,target:"/"+file,host:request.host),config:config))
            }
            guard ["GET","POST"].contains(request.method) else { throw PortalFailure(405,"Method not allowed") }
            if request.method == "POST" {
                guard request.headers["origin"] == origin || (!publicOrigin.isEmpty && request.headers["origin"] == publicOrigin) else { throw PortalFailure(403,"Origin mismatch") }
                guard request.headers["x-miniserve-client"] == "portal-v1" else { throw PortalFailure(403,"Missing client header") }
            }
            let isZip = path.hasSuffix("/deploy")
            var body = [String:Any]()
            if request.method == "POST", !isZip {
                guard request.body.count <= 16384, request.headers["content-type"]?.hasPrefix("application/json") == true,
                      let parsed = try JSONSerialization.jsonObject(with:request.body) as? [String:Any] else { throw PortalFailure(400,"Invalid JSON body") }
                body = parsed
            }
            func value(_ key:String) -> String { body[key] as? String ?? "" }
            if path == "/api/register", request.method == "POST" { return json(201,try store.register(email:value("email"),password:value("password"))) }
            if path == "/api/login", request.method == "POST" { return json(200,try store.login(email:value("email"),password:value("password"))) }
            if path == "/api/reset", request.method == "POST" { return json(200,try store.reset(email:value("email"),code:value("code"),password:value("password"))) }
            let auth = request.headers["authorization"] ?? ""
            guard auth.hasPrefix("Bearer ") else { throw PortalFailure(401,"กรุณาเข้าสู่ระบบ") }
            let token = String(auth.dropFirst(7)), user = try store.authenticate(token)
            if path == "/api/dashboard", request.method == "GET" {
                var dashboard = try store.dashboard(user); dashboard["previewOrigin"] = previewOrigin
                return json(200,dashboard)
            }
            if path == "/api/admin", request.method == "GET" { return json(200,try store.admin(user)) }
            guard request.method == "POST" else { throw PortalFailure(404,"Not found") }
            switch path {
            case "/api/logout": try store.logout(token)
            case "/api/subscription-action":
                guard body["confirmed"] as? Bool == true else { throw PortalFailure(400,"กรุณายืนยันการเปลี่ยนแพ็กเกจ") }
                try store.subscriptionAction(user,action:value("action"))
            case "/api/cancel-order": try store.cancelOrder(user,id:value("orderID"))
            case "/api/delete-site":
                guard body["confirmed"] as? Bool == true else { throw PortalFailure(400,"กรุณายืนยันการลบเว็บไซต์") }
                try store.deleteSite(user,id:value("id"))
            case "/api/orders": return json(201,try store.order(user,plan:value("plan"),key:value("key")))
            case "/api/simulate-payment": throw PortalFailure(410,"ระบบจำลองชำระเงินถูกปิดแล้ว กรุณาแจ้งโอนและรอแอดมินตรวจยอด")
            case "/api/report-transfer":
                guard let date = ISO8601DateFormatter().date(from:value("paidAt")) else { throw PortalFailure(400,"วันเวลาโอนไม่ถูกต้อง") }
                try store.reportTransfer(user,orderID:value("orderID"),amount:PortalStore.satang(value("amount")),paidAt:date,reference:value("reference"),note:value("note"))
            case "/api/review-transfer":
                guard body["confirmed"] as? Bool == true else { throw PortalFailure(400,"ยืนยันว่าได้ตรวจรายการเดินบัญชีแล้ว") }
                try store.reviewTransfer(user,orderID:value("orderID"),decision:value("decision"),amount:value("decision") == "reject" ? 0 : PortalStore.satang(value("amount")),bankReference:value("bankReference"),note:value("note"))
            case "/api/sites": try store.createSite(user,name:value("name"),slug:value("slug"))
            case "/api/verify-domain": try store.verifyDomain(user,id:value("id"))
            case "/api/site-action":
                if value("action") == "domain", [URL(string:publicOrigin)?.host,URL(string:previewOrigin)?.host].compactMap({$0}).contains(value("value").lowercased()) { throw PortalFailure(409,"โดเมนนี้สงวนไว้สำหรับระบบ") }
                try store.updateSite(user,id:value("id"),action:value("action"),value:value("value"))
            case "/api/admin-action": return json(200,try store.administer(user,userID:value("userID"),action:value("action")))
            default:
                let pieces = path.split(separator:"/")
                guard pieces.count == 4, pieces[0] == "api", pieces[1] == "sites", pieces[3] == "deploy", UUID(uuidString:String(pieces[2])) != nil,
                      request.headers["content-type"] == "application/zip" else { throw PortalFailure(404,"Not found") }
                try store.deploy(user,id:String(pieces[2]),archive:request.body)
            }
            return json(200,["ok":true])
        } catch let failure as PortalFailure { return json(failure.status,["error":failure.message]) }
        catch { return json(400,["error":"ดำเนินการไม่สำเร็จ ตรวจข้อมูลหรือพื้นที่จัดเก็บ แล้วลองใหม่"]) }
    }
    func json(_ status:Int,_ value:Any) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject:value,options:.sortedKeys)) ?? Data("{}".utf8)
        return secure(HTTPResponse(status:status,mime:"application/json; charset=utf-8",data:data,count:UInt64(data.count)))
    }
    func secure(_ response:HTTPResponse) -> HTTPResponse {
        var result = response
        result.extraHeaders["Cache-Control"] = "no-store"
        result.extraHeaders["Content-Security-Policy"] = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
        result.extraHeaders["Referrer-Policy"] = "no-referrer"
        result.extraHeaders["X-Frame-Options"] = "DENY"
        return result
    }
}

private final class PortalDNSResult: @unchecked Sendable { var valid = false }
