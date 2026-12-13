import Foundation
import SQLite3

enum SQLValue {
    case text(String), number(Double), integer(Int), null
    static func optional(_ value:String?) -> SQLValue { value.map{.text($0)} ?? .null }
    static func date(_ value:Date?) -> SQLValue { value.map{.number($0.timeIntervalSince1970)} ?? .null }
}

// SQLite is the authoritative store. All customer-controlled values use bound parameters.
final class PortalDatabase {
    private var handle:OpaquePointer?
    let url:URL
    private let transient = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
    deinit { sqlite3_close_v2(handle) }
    init(url:URL,readOnly:Bool = false) throws {
        self.url = url
        let flags = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path,&handle,flags,nil) == SQLITE_OK else { sqlite3_close_v2(handle); handle = nil; throw HostingError("เปิดฐานข้อมูล SQLite ไม่สำเร็จ") }
        if !readOnly { try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path) }
        sqlite3_busy_timeout(handle,5000)
        try execute("PRAGMA foreign_keys=ON")
        if !readOnly { try execute("PRAGMA journal_mode=WAL") }
        try execute("PRAGMA synchronous=FULL")
        let version = try rows("PRAGMA user_version").first?["user_version"] as? Int ?? 0
        guard [0,1].contains(version) else { throw HostingError("ฐานข้อมูลเป็นรุ่นใหม่กว่าแอปนี้") }
        if version == 0 {
            guard !readOnly else { throw HostingError("Uninitialized database") }
            try execute("BEGIN IMMEDIATE")
            do {
                try execute("CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                try execute("CREATE TABLE plans (id TEXT PRIMARY KEY, name TEXT NOT NULL, price_satang INTEGER NOT NULL CHECK(price_satang>=0), site_limit INTEGER NOT NULL, storage_bytes INTEGER NOT NULL)")
                try execute("CREATE TABLE users (id TEXT PRIMARY KEY, email TEXT NOT NULL UNIQUE COLLATE NOCASE, password_hash TEXT NOT NULL, recovery_hash TEXT NOT NULL, is_admin INTEGER NOT NULL CHECK(is_admin IN (0,1)), suspended INTEGER NOT NULL CHECK(suspended IN (0,1)), created_at REAL NOT NULL)")
                try execute("CREATE TABLE sessions (token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, expires_at REAL NOT NULL)")
                try execute("CREATE TABLE orders (id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, plan_id TEXT NOT NULL REFERENCES plans(id), idempotency_key TEXT NOT NULL, amount_satang INTEGER NOT NULL CHECK(amount_satang>=0), status TEXT NOT NULL, created_at REAL NOT NULL, receiving_account TEXT, transfer_report TEXT, review TEXT, kind TEXT, basis_plan TEXT, basis_expires REAL, basis_order_id TEXT, UNIQUE(user_id,idempotency_key))")
                try execute("CREATE TABLE subscriptions (user_id TEXT PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE, plan_id TEXT NOT NULL REFERENCES plans(id), order_id TEXT NOT NULL REFERENCES orders(id), expires_at REAL NOT NULL, cancel_at_period_end INTEGER NOT NULL DEFAULT 0, next_plan TEXT REFERENCES plans(id), next_order_id TEXT REFERENCES orders(id), next_starts_at REAL, next_expires_at REAL)")
                try execute("CREATE TABLE sites (id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, name TEXT NOT NULL, slug TEXT NOT NULL UNIQUE, enabled INTEGER NOT NULL, spa INTEGER NOT NULL, current_revision TEXT, domain TEXT NOT NULL, domain_token TEXT NOT NULL, domain_verified INTEGER NOT NULL)")
                try execute("CREATE UNIQUE INDEX sites_unique_domain ON sites(domain) WHERE domain <> ''")
                try execute("CREATE TABLE deployments (id TEXT PRIMARY KEY, site_id TEXT NOT NULL REFERENCES sites(id) ON DELETE CASCADE, bytes INTEGER NOT NULL CHECK(bytes>=0), created_at REAL NOT NULL)")
                try execute("CREATE TABLE audit_events (id INTEGER PRIMARY KEY, created_at REAL NOT NULL, actor_id TEXT NOT NULL, action TEXT NOT NULL, subject TEXT NOT NULL)")
                try execute("CREATE INDEX orders_customer_status ON orders(user_id,status)")
                try execute("CREATE INDEX sites_customer ON sites(user_id)")
                try execute("CREATE INDEX deployments_site ON deployments(site_id)")
                try execute("CREATE INDEX sessions_expiry ON sessions(expires_at)")
                try execute("PRAGMA user_version=1")
                try execute("COMMIT")
            } catch { try? execute("ROLLBACK"); throw error }
        }
        try integrityCheck()
    }
    private func statement(_ sql:String,_ values:[SQLValue]) throws -> OpaquePointer {
        var statement:OpaquePointer?
        guard sqlite3_prepare_v2(handle,sql,-1,&statement,nil) == SQLITE_OK, let statement else { throw failure() }
        do {
            for (i,value) in values.enumerated() {
                let at = Int32(i+1), status:Int32
                switch value {
                case .text(let string): status = string.withCString{sqlite3_bind_text(statement,at,$0,-1,transient)}
                case .number(let number): status = sqlite3_bind_double(statement,at,number)
                case .integer(let integer): status = sqlite3_bind_int64(statement,at,sqlite3_int64(integer))
                case .null: status = sqlite3_bind_null(statement,at)
                }
                guard status == SQLITE_OK else { throw failure() }
            }
            return statement
        } catch { sqlite3_finalize(statement); throw error }
    }
    private func failure() -> HostingError { HostingError("SQLite: "+String(cString:sqlite3_errmsg(handle))) }
    func execute(_ sql:String,_ values:[SQLValue] = []) throws {
        let statement = try statement(sql,values); defer { sqlite3_finalize(statement) }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW { status = sqlite3_step(statement) }
        guard status == SQLITE_DONE else { throw failure() }
    }
    func rows(_ sql:String,_ values:[SQLValue] = []) throws -> [[String:Any]] {
        let statement = try statement(sql,values); defer { sqlite3_finalize(statement) }
        var result = [[String:Any]](), status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            var row = [String:Any]()
            for i in 0..<sqlite3_column_count(statement) {
                let name = String(cString:sqlite3_column_name(statement,i))
                switch sqlite3_column_type(statement,i) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(statement,i))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement,i)
                case SQLITE_TEXT: row[name] = String(cString:sqlite3_column_text(statement,i))
                default: row[name] = NSNull()
                }
            }
            result.append(row); status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw failure() }
        return result
    }
    func integrityCheck() throws {
        guard try rows("PRAGMA quick_check").first?["quick_check"] as? String == "ok", try rows("PRAGMA foreign_key_check").isEmpty else { throw HostingError("ฐานข้อมูลไม่ผ่าน integrity/foreign-key check") }
    }
    var initialized:Bool { get throws { try !rows("SELECT value FROM metadata WHERE key='initialized' AND value='1'").isEmpty } }
    private func encoded<T:Encodable>(_ value:T?) throws -> SQLValue {
        guard let value else { return .null }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return .text(String(decoding:try encoder.encode(value),as:UTF8.self))
    }
    private func decoded<T:Decodable>(_ value:Any?,as:T.Type) throws -> T? {
        guard let string = value as? String else { return nil }
        return try JSONDecoder().decode(T.self,from:Data(string.utf8))
    }
    private func date(_ value:Any?) throws -> Date {
        guard let number = value as? NSNumber else { throw HostingError("วันที่ในฐานข้อมูลไม่ถูกต้อง") }
        return Date(timeIntervalSince1970:number.doubleValue)
    }
    func load() throws -> PortalState {
        guard try initialized else { throw HostingError("ฐานข้อมูลยังย้ายข้อมูลไม่ครบ") }
        var state = PortalState(); state.schema = 4
        state.bankAccount = try decoded(rows("SELECT value FROM metadata WHERE key='bank_account'").first?["value"],as:PortalBankAccount.self)
        state.users = try rows("SELECT * FROM users ORDER BY created_at,id").map { row in
            PortalUser(id:row["id"] as! String,email:row["email"] as! String,password:row["password_hash"] as! String,recovery:row["recovery_hash"] as! String,admin:row["is_admin"] as! Int == 1,suspended:row["suspended"] as! Int == 1,created:try date(row["created_at"]))
        }
        state.sessions = try rows("SELECT * FROM sessions ORDER BY expires_at").map { PortalSession(hash:$0["token_hash"] as! String,userID:$0["user_id"] as! String,expires:try date($0["expires_at"])) }
        state.orders = try rows("SELECT * FROM orders ORDER BY created_at,id").map { row in
            PortalOrder(id:row["id"] as! String,userID:row["user_id"] as! String,plan:row["plan_id"] as! String,key:row["idempotency_key"] as! String,amount:row["amount_satang"] as! Int,status:row["status"] as! String,created:try date(row["created_at"]),account:try decoded(row["receiving_account"],as:PortalBankAccount.self),transfer:try decoded(row["transfer_report"],as:PortalTransfer.self),review:try decoded(row["review"],as:PortalPaymentReview.self),kind:row["kind"] as? String,basisPlan:row["basis_plan"] as? String,basisExpires:row["basis_expires"] is NSNumber ? try date(row["basis_expires"]) : nil,basisOrderID:row["basis_order_id"] as? String)
        }
        state.subscriptions = try rows("SELECT * FROM subscriptions ORDER BY user_id").map { row in
            var next:PortalNextTerm?
            if let plan = row["next_plan"] as? String, let order = row["next_order_id"] as? String {
                next = PortalNextTerm(plan:plan,orderID:order,startsAt:try date(row["next_starts_at"]),expires:try date(row["next_expires_at"]))
            }
            return PortalSubscription(userID:row["user_id"] as! String,plan:row["plan_id"] as! String,orderID:row["order_id"] as! String,expires:try date(row["expires_at"]),cancelAtPeriodEnd:row["cancel_at_period_end"] as! Int == 1,nextTerm:next)
        }
        let deployments = try rows("SELECT * FROM deployments ORDER BY created_at,id")
        state.sites = try rows("SELECT * FROM sites ORDER BY id").map { row in
            let id = row["id"] as! String
            let revisions = try deployments.filter{$0["site_id"] as? String == id}.map { PortalRevision(id:$0["id"] as! String,bytes:$0["bytes"] as! Int,created:try date($0["created_at"])) }
            return PortalSite(id:id,userID:row["user_id"] as! String,name:row["name"] as! String,slug:row["slug"] as! String,enabled:row["enabled"] as! Int == 1,spa:row["spa"] as! Int == 1,current:row["current_revision"] as? String,revisions:revisions,domain:row["domain"] as! String,domainToken:row["domain_token"] as! String,domainVerified:row["domain_verified"] as! Int == 1)
        }
        state.audit = try rows("SELECT * FROM audit_events ORDER BY id").map { PortalAudit(date:try date($0["created_at"]),userID:$0["actor_id"] as! String,action:$0["action"] as! String,subject:$0["subject"] as! String) }
        return state
    }
    private func upsert(_ table:String,_ columns:[String],_ keys:[String],_ values:[SQLValue]) throws {
        let updates = columns.filter{!keys.contains($0)}.map{"\($0)=excluded.\($0)"}.joined(separator:",")
        let sql = "INSERT INTO \(table)(\(columns.joined(separator:","))) VALUES(\(columns.map{_ in "?"}.joined(separator:","))) ON CONFLICT(\(keys.joined(separator:","))) DO UPDATE SET \(updates)"
        try execute(sql,values)
    }
    private func changed<T:Encodable>(_ a:T,_ b:T?) throws -> Bool {
        guard let b else { return true }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return try encoder.encode(a) != encoder.encode(b)
    }
    func save(_ state:PortalState,previous:PortalState?) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("PRAGMA defer_foreign_keys=ON")
            for plan in PortalPlan.all {
                try upsert("plans",["id","name","price_satang","site_limit","storage_bytes"],["id"],[.text(plan.id),.text(plan.name),.integer(plan.price),.integer(plan.sites),.integer(plan.storage)])
            }
            func remove(_ table:String,_ key:String,_ old:[String],_ new:[String]) throws {
                let keep = Set(new)
                for value in old where !keep.contains(value) { try execute("DELETE FROM \(table) WHERE \(key)=?",[.text(value)]) }
            }
            if let old = previous {
                try remove("sessions","token_hash",old.sessions.map{$0.hash},state.sessions.map{$0.hash})
                try remove("subscriptions","user_id",old.subscriptions.map{$0.userID},state.subscriptions.map{$0.userID})
                try remove("deployments","id",old.sites.flatMap{$0.revisions.map{$0.id}},state.sites.flatMap{$0.revisions.map{$0.id}})
                try remove("sites","id",old.sites.map{$0.id},state.sites.map{$0.id})
                try remove("orders","id",old.orders.map{$0.id},state.orders.map{$0.id})
                try remove("users","id",old.users.map{$0.id},state.users.map{$0.id})
            }
            for u in state.users where try changed(u,previous?.users.first{$0.id == u.id}) {
                try upsert("users",["id","email","password_hash","recovery_hash","is_admin","suspended","created_at"],["id"],[.text(u.id),.text(u.email),.text(u.password),.text(u.recovery),.integer(u.admin ? 1 : 0),.integer(u.suspended ? 1 : 0),.date(u.created)])
            }
            for o in state.orders where try changed(o,previous?.orders.first{$0.id == o.id}) {
                try upsert("orders",["id","user_id","plan_id","idempotency_key","amount_satang","status","created_at","receiving_account","transfer_report","review","kind","basis_plan","basis_expires","basis_order_id"],["id"],[.text(o.id),.text(o.userID),.text(o.plan),.text(o.key),.integer(o.amount),.text(o.status),.date(o.created),try encoded(o.account),try encoded(o.transfer),try encoded(o.review),.optional(o.kind),.optional(o.basisPlan),.date(o.basisExpires),.optional(o.basisOrderID)])
            }
            for sub in state.subscriptions where try changed(sub,previous?.subscriptions.first{$0.userID == sub.userID}) {
                try upsert("subscriptions",["user_id","plan_id","order_id","expires_at","cancel_at_period_end","next_plan","next_order_id","next_starts_at","next_expires_at"],["user_id"],[.text(sub.userID),.text(sub.plan),.text(sub.orderID),.date(sub.expires),.integer(sub.cancelAtPeriodEnd == true ? 1 : 0),.optional(sub.nextTerm?.plan),.optional(sub.nextTerm?.orderID),.date(sub.nextTerm?.startsAt),.date(sub.nextTerm?.expires)])
            }
            for site in state.sites {
                let prior = previous?.sites.first{$0.id == site.id}
                if try changed(site,prior) {
                    try upsert("sites",["id","user_id","name","slug","enabled","spa","current_revision","domain","domain_token","domain_verified"],["id"],[.text(site.id),.text(site.userID),.text(site.name),.text(site.slug),.integer(site.enabled ? 1 : 0),.integer(site.spa ? 1 : 0),.optional(site.current),.text(site.domain),.text(site.domainToken),.integer(site.domainVerified ? 1 : 0)])
                }
                for r in site.revisions where try changed(r,prior?.revisions.first{$0.id == r.id}) {
                    try upsert("deployments",["id","site_id","bytes","created_at"],["id"],[.text(r.id),.text(site.id),.integer(r.bytes),.date(r.created)])
                }
            }
            for session in state.sessions where try changed(session,previous?.sessions.first{$0.hash == session.hash}) {
                try upsert("sessions",["token_hash","user_id","expires_at"],["token_hash"],[.text(session.hash),.text(session.userID),.date(session.expires)])
            }
            try execute("DELETE FROM audit_events")
            for (index,event) in state.audit.enumerated() {
                try execute("INSERT INTO audit_events(id,created_at,actor_id,action,subject) VALUES(?,?,?,?,?)",[.integer(index),.date(event.date),.text(event.userID),.text(event.action),.text(event.subject)])
            }
            if state.bankAccount != nil { try upsert("metadata",["key","value"],["key"],[.text("bank_account"),try encoded(state.bankAccount)]) }
            else { try execute("DELETE FROM metadata WHERE key='bank_account'") }
            try upsert("metadata",["key","value"],["key"],[.text("initialized"),.text("1")])
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    func customers(at now:Date) throws -> [[String:Any]] {
        try rows("""
        SELECT u.id,u.email,u.is_admin AS admin,u.suspended,u.created_at AS registeredAt,
          CASE WHEN s.next_starts_at<=? THEN s.next_plan ELSE s.plan_id END AS plan,
          CASE WHEN s.next_starts_at<=? THEN s.next_expires_at ELSE s.expires_at END AS expiresAt,
          s.cancel_at_period_end AS cancelAtPeriodEnd,
          s.next_plan AS scheduledPlan,s.next_starts_at AS scheduledAt,
          (SELECT COUNT(*) FROM sites w WHERE w.user_id=u.id) AS siteCount,
          COALESCE((SELECT SUM(d.bytes) FROM deployments d JOIN sites w ON w.id=d.site_id WHERE w.user_id=u.id),0) AS storageUsed,
          (SELECT plan_id FROM orders o WHERE o.user_id=u.id ORDER BY created_at DESC,id DESC LIMIT 1) AS latestOrderPlan,
          (SELECT status FROM orders o WHERE o.user_id=u.id ORDER BY created_at DESC,id DESC LIMIT 1) AS latestOrderStatus
        FROM users u LEFT JOIN subscriptions s ON s.user_id=u.id ORDER BY u.created_at DESC,u.email
        """,[.date(now),.date(now)]).map { row in
            var result = row
            result["admin"] = (row["admin"] as? Int) == 1
            result["suspended"] = (row["suspended"] as? Int) == 1
            let cancelled = (row["cancelAtPeriodEnd"] as? Int) == 1
            let end = (row["expiresAt"] as? NSNumber)?.doubleValue
            result["status"] = result["suspended"] as? Bool == true ? "suspended" : end.map { $0 <= now.timeIntervalSince1970 ? (cancelled ? "cancelled" : "expired") : (cancelled ? "cancel_scheduled" : "active") } ?? "none"
            return result
        }
    }
    func backup(to destination:URL) throws {
        var output:OpaquePointer?
        guard sqlite3_open_v2(destination.path,&output,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,nil) == SQLITE_OK else { sqlite3_close_v2(output); throw HostingError("สร้างสำเนา SQLite ไม่สำเร็จ") }
        defer { sqlite3_close_v2(output) }
        guard let copy = sqlite3_backup_init(output,"main",handle,"main") else { throw HostingError("เริ่มสำรอง SQLite ไม่สำเร็จ") }
        let result = sqlite3_backup_step(copy,-1), finished = sqlite3_backup_finish(copy)
        guard result == SQLITE_DONE, finished == SQLITE_OK else { throw HostingError("สำรอง SQLite ไม่ครบ") }
        guard sqlite3_exec(output,"DELETE FROM sessions; PRAGMA wal_checkpoint(TRUNCATE); PRAGMA journal_mode=DELETE;",nil,nil,nil) == SQLITE_OK else { throw HostingError("ล้าง session ในสำเนาไม่สำเร็จ") }
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
    }
}
