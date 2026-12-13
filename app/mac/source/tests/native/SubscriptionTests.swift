import Foundation
@main enum SubscriptionTests {
    static var count = 0
    static func check(_ name:String,_ body:() throws -> Bool) throws {
        guard try body() else { throw HostingError("FAIL: "+name) }; count += 1; print("PASS: "+name)
    }
    static func rejects(_ block:() throws -> Void) -> Bool { do { try block(); return false } catch { return true } }
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("miniserve-subscriptions-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true); defer { try? fm.removeItem(at:root) }
        let store = try PortalStore(root:root.appendingPathComponent("data"))
        var clock = Date(); store.now = { clock }
        let adminResult = try store.register(email:"admin@example.com",password:"Long Admin Password 123",admin:true)
        let a = try store.register(email:"a@example.com",password:"Long Customer Password 123")
        let b = try store.register(email:"b@example.com",password:"Long Other Password 123")
        let admin = try store.authenticate(adminResult["token"] as! String), user = try store.authenticate(a["token"] as! String), other = try store.authenticate(b["token"] as! String)
        try store.configureBank(PortalBankAccount(bank:"TEST ONLY",name:"TEST ONLY",number:"0000000000"))
        func buy(_ plan:String,_ who:PortalUser = user) throws -> [String:Any] { try store.order(who,plan:plan,key:UUID().uuidString) }
        func pay(_ order:[String:Any],_ who:PortalUser = user) throws {
            let id = order["id"] as! String, amount = order["amount"] as! Int
            try store.reportTransfer(who,orderID:id,amount:amount,paidAt:clock,reference:"customer-"+id,note:"")
            try store.reviewTransfer(admin,orderID:id,decision:"approve",amount:amount,bankReference:"bank-"+id,note:"")
        }
        func sub() throws -> [String:Any] { try store.dashboard(user)["subscription"] as! [String:Any] }
        let purchase = try buy("starter")
        try check("first checkout is full-price purchase") { purchase["kind"] as? String == "purchase" && purchase["amount"] as? Int == 9900 }
        try check("second unfinished order is blocked") { rejects { _ = try buy("starter") } }
        try check("other customer cannot cancel order") { rejects { try store.cancelOrder(other,id:purchase["id"] as! String) } }
        try pay(purchase)
        let initialEnd = store.state.subscriptions.first{$0.userID == user.id}!.expires
        let site = store.state.sites.first{$0.userID == user.id}!
        let zip = try Data(contentsOf:URL(fileURLWithPath:"portal/web/starter.zip"))
        try store.deploy(user,id:site.id,archive:zip)
        let request = HTTPRequest(method:"GET",target:"/sites/"+site.slug+"/",host:"127.0.0.1:18091")
        clock = clock.addingTimeInterval(15*86400)
        let upgrade = try buy("pro")
        try check("upgrade charges prorated difference for remaining half-month") { upgrade["kind"] as? String == "upgrade" && upgrade["amount"] as? Int == 10000 }
        try check("upgrade quote alone grants no higher quota") { try sub()["plan"] as? String == "starter" }
        try pay(upgrade)
        try check("approved upgrade preserves original expiry") { try sub()["plan"] as? String == "pro" && store.state.subscriptions.first{$0.userID == user.id}!.expires == initialEnd }
        let id = upgrade["id"] as! String
        try store.reviewTransfer(admin,orderID:id,decision:"approve",amount:10000,bankReference:"bank-"+id,note:"")
        try check("duplicate upgrade approval cannot extend time") { store.state.subscriptions.first{$0.userID == user.id}!.expires == initialEnd }
        try store.createSite(user,name:"Extra",slug:"extra-website")
        try check("downgrade blocked until excess websites removed") { rejects { _ = try buy("starter") } }
        let extra = store.state.sites.first{$0.slug == "extra-website"}!
        try check("other user cannot delete a website") { rejects { try store.deleteSite(other,id:extra.id) } }
        try store.deleteSite(user,id:extra.id)
        try store.updateSite(user,id:site.id,action:"domain",value:"customer.example.com")
        try check("downgrade blocked while Pro domain remains") { rejects { _ = try buy("starter") } }
        try store.updateSite(user,id:site.id,action:"remove-domain",value:"")
        let downgrade = try buy("starter")
        try check("downgrade quote covers next period at lower monthly price") { downgrade["kind"] as? String == "downgrade" && downgrade["amount"] as? Int == 9900 }
        try pay(downgrade)
        try check("approved downgrade leaves current Pro period intact") { try sub()["plan"] as? String == "pro" && sub()["nextTerm"] != nil }
        try check("scheduled lower quota prevents new excess sites") { rejects { try store.createSite(user,name:"Blocked",slug:"blocked-website") } }
        try check("scheduled downgrade prevents new Pro-only domains") { rejects { try store.updateSite(user,id:site.id,action:"domain",value:"new.example.com") } }
        try check("cannot queue overlapping paid plan changes") { rejects { _ = try buy("pro") } }
        try store.subscriptionAction(user,action:"cancel")
        try check("cancel preserves service until paid time ends") { try store.serve(request).status == 200 && (store.dashboard(user)["subscriptionStatus"] as? String) == "cancel_scheduled" }
        try check("cancellation retains prepaid next period") { try sub()["nextTerm"] != nil }
        try store.subscriptionAction(user,action:"resume")
        clock = initialEnd.addingTimeInterval(1)
        try check("downgrade takes effect at period boundary without background job") { try sub()["plan"] as? String == "starter" && sub()["nextTerm"] == nil && store.serve(request).status == 200 }
        let renewal = try buy("starter")
        try check("same-plan checkout is renewal") { renewal["kind"] as? String == "renewal" && renewal["amount"] as? Int == 9900 }
        let previousEnd = try sub()["expires"] as! Double
        try pay(renewal)
        try check("renewal adds exactly thirty days to paid expiry") { try sub()["expires"] as? Double == previousEnd+30*86400 }
        let pending = try buy("starter")
        try store.subscriptionAction(user,action:"cancel")
        try check("cancel marks unpaid renewal order cancelled") { store.state.orders.first{$0.id == pending["id"] as? String}!.status == "cancelled" }
        try check("cancelled order cannot receive a transfer report") { rejects { try store.reportTransfer(user,orderID:pending["id"] as! String,amount:9900,paidAt:clock,reference:"cancelled-ref",note:"") } }
        try check("renewal requires undoing cancellation first") { rejects { _ = try buy("starter") } }
        let end = Date(timeIntervalSince1970:try sub()["expires"] as! Double)
        clock = end.addingTimeInterval(1)
        try check("cancelled subscription stops serving at expiry") { try store.serve(request).status == 404 && (store.dashboard(user)["subscriptionStatus"] as? String) == "cancelled" }
        try check("cancellation does not delete website files") { fm.fileExists(atPath:store.releaseURL(site.id,store.state.sites.first{$0.id == site.id}!.current!).appendingPathComponent("index.html").path) }
        try check("expired subscription cannot be revived with resume alone") { rejects { try store.subscriptionAction(user,action:"resume") } }
        let restart = try buy("starter"); try pay(restart)
        try check("approved new purchase reactivates expired hosting") { store.serve(request).status == 200 }
        try check("reactivation starts a fresh thirty-day term") { store.state.subscriptions.first{$0.userID == user.id}!.expires == clock.addingTimeInterval(30*86400) }
        let reviewPending = try buy("starter")
        try store.reportTransfer(user,orderID:reviewPending["id"] as! String,amount:9900,paidAt:clock,reference:"pending-review",note:"")
        try check("pending transfer cannot be abandoned by cancelling subscription") { rejects { try store.subscriptionAction(user,action:"cancel") } }
        try check("pending transfer cannot be cancelled as unpaid order") { rejects { try store.cancelOrder(user,id:reviewPending["id"] as! String) } }
        try check("verified paid customer cannot be wiped with test reset") { rejects { try store.resetTestAccount(email:user.email) } }
        let otherOrder = try buy("starter",other)
        try store.resetTestAccount(email:other.email)
        try check("test reset removes active user session and all pending records") { !store.state.users.contains{$0.id == other.id} && !store.state.orders.contains{$0.id == otherOrder["id"] as? String} && rejects { _ = try store.authenticate(b["token"] as! String) } }
        try check("test reset writes a private backup") { try fm.contentsOfDirectory(atPath:root.path).contains{$0.hasPrefix("portal-before-account-reset-")} }
        try check("deleted test email can register anew") { try store.register(email:other.email,password:"New Test Password 456")["token"] is String }
        try check("test reset cannot remove an administrator") { rejects { try store.resetTestAccount(email:admin.email) } }
        let api = PortalAPI(store:store,web:URL(fileURLWithPath:"portal/web"))
        let token = try store.login(email:user.email,password:"Long Customer Password 123")["token"] as! String
        let call = HTTPRequest(method:"POST",target:"/api/subscription-action",host:"127.0.0.1:18090",headers:["authorization":"Bearer "+token,"origin":"http://127.0.0.1:18090","content-type":"application/json","x-miniserve-client":"portal-v1"],body:Data(#"{"action":"cancel"}"#.utf8))
        try check("API requires explicit destructive-action confirmation") { api.handle(call).status == 400 }
        let noReset = HTTPRequest(method:"POST",target:"/api/reset-test-account",host:call.host,headers:call.headers,body:Data("{}".utf8))
        try check("local test-account deletion is not exposed as web API") { api.handle(noReset).status == 404 }
        let legacyRoot = root.appendingPathComponent("legacy")
        try fm.createDirectory(at:legacyRoot,withIntermediateDirectories:true)
        var legacy = PortalState(); legacy.schema = 1; legacy.users = [other]
        let revision = UUID().uuidString
        var legacySite = PortalSite(userID:other.id,name:"Legacy website",slug:"legacy-site")
        legacySite.current = revision; legacySite.revisions = [PortalRevision(id:revision,bytes:7)]
        legacy.sites = [legacySite]; legacy.orders = [PortalOrder(userID:other.id,plan:"starter",key:UUID().uuidString,amount:9900,status:"paid")]
        let legacyFolder = legacyRoot.appendingPathComponent("sites/"+legacySite.id+"/"+revision)
        try fm.createDirectory(at:legacyFolder,withIntermediateDirectories:true)
        try Data("example".utf8).write(to:legacyFolder.appendingPathComponent("index.html"))
        try JSONEncoder().encode(legacy).write(to:legacyRoot.appendingPathComponent("portal.json"))
        let legacyStore = try PortalStore(root:legacyRoot)
        try legacyStore.resetTestAccount(email:other.email)
        try check("reset removes legacy simulated account and website records") { legacyStore.state.users.isEmpty && legacyStore.state.sites.isEmpty && legacyStore.state.orders.isEmpty }
        try check("reset removes legacy website files from active storage") { !fm.fileExists(atPath:legacyFolder.path) }
        let schema2Root = root.appendingPathComponent("schema2")
        try fm.createDirectory(at:schema2Root,withIntermediateDirectories:true)
        var schema2 = store.state; schema2.schema = 2
        try JSONEncoder().encode(schema2).write(to:schema2Root.appendingPathComponent("portal.json"))
        let migrated = try PortalStore(root:schema2Root)
        try check("schema 2 migration preserves manually approved subscriptions") { migrated.state.schema == 4 && migrated.state.subscriptions.count == schema2.subscriptions.count && migrated.state.subscriptions.first?.expires == schema2.subscriptions.first?.expires }
        try check("schema migration preserves confirmed payment history") { migrated.state.orders.filter{$0.status == "paid"}.count == schema2.orders.filter{$0.status == "paid"}.count }
        let sql = migrated.database!
        try check("SQL tables persist registered customers and password hashes") {
            let rows = try sql.rows("SELECT email,password_hash FROM users")
            return rows.count == schema2.users.count && rows.allSatisfy { ($0["password_hash"] as? String)?.isEmpty == false }
        }
        try check("database reload preserves approved orders and subscriptions") {
            let loaded = try sql.load()
            return loaded.orders.count == migrated.state.orders.count && loaded.subscriptions.count == migrated.state.subscriptions.count
        }
        try check("customer report joins registrations plans websites without credentials") {
            let rows = try sql.customers(at:migrated.now())
            return rows.count == schema2.users.count && rows.allSatisfy { $0["registeredAt"] != nil && $0["siteCount"] != nil && $0["status"] != nil && $0["password_hash"] == nil && $0["recovery_hash"] == nil }
        }
        try check("SQL foreign keys refuse orphan customer sessions") {
            rejects { try sql.execute("INSERT INTO sessions VALUES(?,?,?)",[.text("orphan"),.text("missing"),.number(1)]) }
        }
        try check("bound parameters do not execute customer SQL input") {
            try sql.rows("SELECT id FROM users WHERE email=?",[.text("' OR 1=1 --")]).isEmpty
        }
        try check("SQL unique email constraint rejects duplicates") {
            let user = schema2.users[0]
            return rejects { try sql.execute("UPDATE users SET email=? WHERE id<>?",[.text(user.email),.text(user.id)]) }
        }
        let beforeSQL = try sql.load()
        var broken = beforeSQL
        broken.users.append(PortalUser(email:"rollback@example.com",password:"hash",recovery:"hash"))
        broken.sessions.append(PortalSession(hash:"orphan",userID:"missing",expires:Date()))
        try check("failed multi-table commit rolls back newly inserted customer") {
            try rejects { try sql.save(broken,previous:beforeSQL) } && (sql.rows("SELECT id FROM users WHERE email='rollback@example.com'")).isEmpty
        }
        try check("migration leaves original JSON backup and rejects old reader") {
            fm.fileExists(atPath:schema2Root.appendingPathComponent("portal-before-sqlite.json").path) && rejects { _ = try JSONDecoder().decode(PortalState.self,from:Data(contentsOf:schema2Root.appendingPathComponent("portal.json"))) }
        }
        try sql.integrityCheck()
        print("\(count) subscription lifecycle tests passed")
    }
}
