import Foundation

@main enum PortalTests {
    static var count = 0
    static func check(_ name:String,_ body:() throws -> Bool) throws {
        guard try body() else { throw HostingError("FAIL: "+name) }; count += 1; print("PASS: "+name)
    }
    static func rejected(_ status:Int? = nil,_ block:() throws -> Void) -> Bool {
        do { try block(); return false } catch let error as PortalFailure { return status == nil || error.status == status } catch { return status == nil }
    }
    static func main() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("miniserve-portal-test-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true); defer { try? fm.removeItem(at:root) }
        let legacySettings = try JSONDecoder().decode(PortalSettings.self,from:Data(#"{"panelOrigin":"","sitesOrigin":""}"#.utf8))
        try check("old portal settings migrate away from occupied legacy ports") { legacySettings.panelPort == 18090 && legacySettings.sitesPort == 18091 }
        var settings = PortalSettings(); settings.panelPort = 23450; settings.sitesPort = 23451
        let savedSettings = try JSONDecoder().decode(PortalSettings.self,from:JSONEncoder().encode(settings))
        try check("custom ports survive settings reload") { savedSettings.panelPort == 23450 && savedSettings.localSitesOrigin == "http://127.0.0.1:23451" }
        try check("valid custom ports accepted") { try savedSettings.validate(); return true }
        settings.sitesPort = settings.panelPort
        try check("duplicate portal and site ports refused") { rejected { try settings.validate() } }
        settings.sitesPort = 23451; settings.panelPort = 80
        try check("privileged portal port refused") { rejected { try settings.validate() } }
        settings.panelPort = 65536
        try check("out of range portal port refused") { rejected { try settings.validate() } }
        let localProof = PortalLocalProof(port:18090,role:"portal")
        let localRequest = HTTPRequest(method:"GET",target:localProof.path,host:"127.0.0.1:18090")
        try check("local identity endpoint returns per-instance proof") { localProof.respond(localRequest)?.data == localProof.expected }
        try check("Lotus or other HTML page cannot pass portal identity check") { !localProof.matches(status:200,body:Data("<html><title>Lotus</title></html>".utf8)) }
        try check("proof from another app launch is rejected") { !localProof.matches(status:200,body:PortalLocalProof(port:18090,role:"portal").expected) }
        try check("error status cannot pass identity check") { !localProof.matches(status:503,body:localProof.expected) }
        try check("correct response passes identity check") { localProof.matches(status:200,body:localProof.expected) }
        try check("local identity unavailable on public hostname") { localProof.respond(HTTPRequest(method:"GET",target:localProof.path,host:"panel.example.com")) == nil }
        try check("local identity is port-bound") { localProof.respond(HTTPRequest(method:"GET",target:localProof.path,host:"127.0.0.1:18091")) == nil }
        try check("local identity refuses guessed paths and POST") { localProof.respond(HTTPRequest(method:"GET",target:"/.well-known/miniserve-local-wrong",host:"127.0.0.1:18090")) == nil && localProof.respond(HTTPRequest(method:"POST",target:localProof.path,host:"127.0.0.1:18090")) == nil }
        let store = try PortalStore(root:root.appendingPathComponent("data"))
        try check("second process cannot open same portal database") { rejected { _ = try PortalStore(root:store.root) } }
        var invalidState = PortalState(); invalidState.sites = [PortalSite(id:"../outside",userID:"missing",name:"invalid",slug:"bad")]
        try check("unsafe persisted identifiers are refused") { rejected { try PortalStore.validate(invalidState) } }
        let aliceResult = try store.register(email:"alice@example.com",password:"Long Alice password 123")
        let bobResult = try store.register(email:"bob@example.com",password:"Long Bob password 123")
        let aliceToken = aliceResult["token"] as! String, bobToken = bobResult["token"] as! String
        let alice = try store.authenticate(aliceToken), bob = try store.authenticate(bobToken)
        let adminResult = try store.register(email:"owner@example.com",password:"Long Owner password 123",admin:true)
        let admin = try store.authenticate(adminResult["token"] as! String)
        try check("checkout closed before receiving account configured") { rejected(409) { _ = try store.order(alice,plan:"starter",key:UUID().uuidString) } }
        try store.configureBank(PortalBankAccount(bank:"TEST BANK - fixture only",name:"TEST ACCOUNT",number:"0000000000"))
        func report(_ user:PortalUser,_ id:String,_ amount:Int = 9900) throws { try store.reportTransfer(user,orderID:id,amount:amount,paidAt:store.now(),reference:"CUSTOMER-"+id,note:"") }
        func approve(_ id:String,_ amount:Int = 9900) throws { try store.reviewTransfer(admin,orderID:id,decision:"approve",amount:amount,bankReference:"BANK-"+id,note:"") }
        try check("public registration grants no admin rights") { !alice.admin }
        try check("passwords are salted and hashed") { !alice.password.contains("Long Alice password") && alice.password != bob.password }
        try check("plaintext session tokens are not stored") { try store.database.rows("SELECT token_hash FROM sessions WHERE token_hash=?",[.text(aliceToken)]).isEmpty }
        try check("money parser preserves exact satang") { try PortalStore.satang("99.50") == 9950 && PortalStore.satang("99.5") == 9950 }
        try check("money parser rejects rounding and negative amounts") { rejected(400) { _ = try PortalStore.satang("99.999") } && rejected(400) { _ = try PortalStore.satang("-99") } }
        try check("short passwords rejected") { rejected(400) { _ = try store.register(email:"short@example.com",password:"short") } }
        try check("duplicate normalized email rejected") { rejected(409) { _ = try store.register(email:"ALICE@example.com",password:"Long password 123") } }
        try check("wrong password cannot log in") { rejected(401) { _ = try store.login(email:"alice@example.com",password:"Wrong password 123") } }
        try check("valid credentials log in") { try store.login(email:"alice@example.com",password:"Long Alice password 123")["token"] is String }
        try check("anonymous session rejected") { rejected(401) { _ = try store.authenticate("invalid") } }
        try check("customer cannot inspect admin data") { rejected(403) { _ = try store.admin(alice) } }
        try check("unpaid account cannot create hosting") { rejected(402) { try store.createSite(alice,name:"Test",slug:"test") } }
        let key = UUID().uuidString
        let order = try store.order(alice,plan:"starter",key:key), orderID = order["id"] as! String
        try check("price is assigned by server") { order["amount"] as? Int == 9900 }
        try check("repeated checkout key returns same order") { try store.order(alice,plan:"starter",key:key)["id"] as? String == orderID }
        try check("idempotency key cannot change package") { rejected(409) { _ = try store.order(alice,plan:"pro",key:key) } }
        try check("payment cannot target another customer") { rejected(404) { try report(bob,orderID) } }
        try report(alice,orderID)
        try check("reported transfer alone does not activate customer") { !store.state.subscriptions.contains{$0.userID == alice.id} }
        try check("customer cannot approve own reported transfer") { rejected(403) { try store.reviewTransfer(alice,orderID:orderID,decision:"approve",amount:9900,bankReference:"forged",note:"") } }
        try check("mismatching confirmed amount cannot activate") { rejected(409) { try store.reviewTransfer(admin,orderID:orderID,decision:"approve",amount:1,bankReference:"BANK-check",note:"") } }
        try check("reporting transfer does not grant hosting permission") { rejected(402) { try store.createSite(alice,name:"Blocked",slug:"blocked") } }
        let originalAccount = store.state.orders.first{$0.id == orderID}!.account!
        try store.configureBank(PortalBankAccount(bank:"NEW TEST BANK",name:"NEW TEST ACCOUNT",number:"1111111111"))
        try check("existing checkout retains receiving account snapshot") { store.state.orders.first{$0.id == orderID}!.account == originalAccount }
        try approve(orderID)
        let expiry = store.state.subscriptions.first{$0.userID == alice.id}!.expires
        try approve(orderID)
        try check("duplicate successful payment does not extend subscription twice") { store.state.subscriptions.first{$0.userID == alice.id}!.expires == expiry }
        try check("successful payment provisions first website once") { store.state.sites.filter{$0.userID == alice.id}.count == 1 }
        try check("paid order cannot change to failed") { rejected(409) { try store.reviewTransfer(admin,orderID:orderID,decision:"reject",amount:0,bankReference:"",note:"not received") } }
        try check("Starter site count enforced") { rejected(409) { try store.createSite(alice,name:"Second",slug:"second") } }
        let siteID = store.state.sites.first{$0.userID == alice.id}!.id
        let slug = store.state.sites.first{$0.id == siteID}!.slug
        let zip = try Data(contentsOf:URL(fileURLWithPath:"portal/web/starter.zip"))
        try check("other tenant cannot upload to website") { rejected(404) { try store.deploy(bob,id:siteID,archive:zip) } }
        try check("other tenant cannot pause website") { rejected(404) { try store.updateSite(bob,id:siteID,action:"enabled",value:"false") } }
        try check("Starter cannot configure custom domain") { rejected(403) { try store.updateSite(alice,id:siteID,action:"domain",value:"www.example.com") } }
        try store.deploy(alice,id:siteID,archive:zip)
        let firstRevision = store.state.sites.first{$0.id == siteID}!.current!
        let request = HTTPRequest(method:"GET",target:"/sites/"+slug+"/",host:"127.0.0.1:18091")
        let response = store.serve(request)
        try check("published ZIP serves real index file") { response.status == 200 && response.file?.lastPathComponent == "index.html" }
        try check("customer documents have opaque sandbox origin") { response.extraHeaders["Content-Security-Policy"]?.contains("sandbox allow-scripts;") == true }
        try check("static module assets allow opaque preview origin") { response.extraHeaders["Access-Control-Allow-Origin"] == "*" }
        try check("unknown preview slug never falls back to another site") { store.serve(HTTPRequest(method:"GET",target:"/sites/unknown/",host:"127.0.0.1:18091")).status == 404 }
        try check("customer server exposes no account API") { store.serve(HTTPRequest(method:"GET",target:"/api/admin",host:"127.0.0.1:18091")).status == 404 }
        try check("site directory traversal rejected") { store.serve(HTTPRequest(method:"GET",target:"/sites/"+slug+"/../portal.json",host:"127.0.0.1:18091")).status != 200 }
        try check("failed archive never replaces published revision") { rejected { try store.deploy(alice,id:siteID,archive:Data("not zip".utf8)) } && store.state.sites.first{$0.id == siteID}!.current == firstRevision }
        let fixtures = URL(fileURLWithPath:"build/portal-fixtures")
        for name in ["traversal","symlink","hidden","no-index","duplicate","crc","zipbomb"] {
            try check("unsafe ZIP rejected: "+name) { rejected { try store.deploy(alice,id:siteID,archive:Data(contentsOf:fixtures.appendingPathComponent(name+".zip"))) } }
        }
        try check("failed uploads leave no staging directories") { ((try? fm.contentsOfDirectory(atPath:store.root.appendingPathComponent("staging").path)) ?? []).isEmpty }
        try store.deploy(alice,id:siteID,archive:zip)
        let secondRevision = store.state.sites.first{$0.id == siteID}!.current!
        try store.updateSite(alice,id:siteID,action:"rollback",value:firstRevision)
        try check("rollback switches only current revision") { store.state.sites.first{$0.id == siteID}!.current == firstRevision && store.state.sites.first{$0.id == siteID}!.revisions.count == 2 }
        let usageBefore = try store.dashboard(alice)["usage"] as! [String:Any]
        let rowsBefore = usageBefore["sites"] as! [[String:Any]]
        let firstBytes = store.state.sites.first{$0.id == siteID}!.revisions.first!.bytes
        try check("usage includes current and retained revisions") { usageBefore["used"] as? Int == firstBytes*2 && rowsBefore.first?["published"] as? Int == firstBytes && rowsBefore.first?["history"] as? Int == firstBytes }
        try check("usage remaining matches plan quota") { usageBefore["remaining"] as? Int == 500_000_000-firstBytes*2 }
        try check("customer usage does not expose another tenant") { (try store.dashboard(bob)["usage"] as! [String:Any])["used"] as? Int == 0 }
        try check("cannot delete active deployment") { rejected(409) { try store.updateSite(alice,id:siteID,action:"delete-revision",value:firstRevision) } }
        try store.updateSite(alice,id:siteID,action:"delete-revision",value:secondRevision)
        try check("deleting old deployment frees files and metadata") { !fm.fileExists(atPath:store.releaseURL(siteID,secondRevision).path) && store.state.sites.first{$0.id == siteID}!.revisions.count == 1 }
        try check("deleting revision decreases billed storage") { (try store.dashboard(alice)["usage"] as! [String:Any])["used"] as? Int == firstBytes }
        let diskBefore = store.state.sites.first{$0.id == siteID}!.current
        try store.database.execute("CREATE TRIGGER fail_deployment BEFORE INSERT ON deployments BEGIN SELECT RAISE(ABORT,'test failure'); END")
        try check("metadata write failure preserves active release") { rejected { try store.deploy(alice,id:siteID,archive:zip) } && store.state.sites.first{$0.id == siteID}!.current == diskBefore && store.state.sites.first{$0.id == siteID}!.revisions.count == 1 }
        try store.database.execute("DROP TRIGGER fail_deployment")
        try store.updateSite(alice,id:siteID,action:"enabled",value:"false")
        try check("paused site is unavailable") { store.serve(request).status == 404 }
        try store.updateSite(alice,id:siteID,action:"enabled",value:"true")
        let pro = try store.order(alice,plan:"pro",key:UUID().uuidString)
        try report(alice,pro["id"] as! String,pro["amount"] as! Int); try approve(pro["id"] as! String,pro["amount"] as! Int)
        try store.createSite(alice,name:"Second",slug:"second-site")
        try check("Pro expands site capacity") { store.state.sites.filter{$0.userID == alice.id}.count == 2 }
        try check("downgrade blocked when site quota exceeded") { rejected(409) { _ = try store.order(alice,plan:"starter",key:UUID().uuidString) } }
        try store.updateSite(alice,id:siteID,action:"domain",value:"www.example.com")
        try check("unverified custom domains do not serve content") { store.serve(HTTPRequest(method:"GET",target:"/",host:"www.example.com")).status == 404 }
        let failedOrder = try store.order(bob,plan:"starter",key:UUID().uuidString)
        try report(bob,failedOrder["id"] as! String); try store.reviewTransfer(admin,orderID:failedOrder["id"] as! String,decision:"reject",amount:0,bankReference:"",note:"not received")
        try check("failed payment never provisions package") { !store.state.subscriptions.contains{$0.userID == bob.id} }
        try report(bob,failedOrder["id"] as! String)
        try check("rejected report can be corrected and sent for review") { store.state.orders.first{$0.id == failedOrder["id"] as? String}!.status == "pending_review" }
        try check("same bank transaction cannot activate two orders") { rejected(409) { try store.reviewTransfer(admin,orderID:failedOrder["id"] as! String,decision:"approve",amount:9900,bankReference:"BANK-"+orderID,note:"") } }
        try store.reviewTransfer(admin,orderID:failedOrder["id"] as! String,decision:"reject",amount:0,bankReference:"",note:"not received")
        try store.cancelOrder(bob,id:failedOrder["id"] as! String)
        try check("unreported order cannot be approved") {
            let fresh = try store.order(bob,plan:"starter",key:UUID().uuidString)
            return rejected(409) { try store.reviewTransfer(admin,orderID:fresh["id"] as! String,decision:"approve",amount:9900,bankReference:"fresh",note:"") }
        }
        let legacyRoot = root.appendingPathComponent("legacy-data")
        try fm.createDirectory(at:legacyRoot,withIntermediateDirectories:true)
        var legacyState = store.state; legacyState.schema = 1
        let legacyURL = legacyRoot.appendingPathComponent("portal.json")
        try JSONEncoder().encode(legacyState).write(to:legacyURL)
        let migrated = try PortalStore(root:legacyRoot)
        try check("migration preserves customers and websites") { migrated.state.users.count == store.state.users.count && migrated.state.sites.count == store.state.sites.count }
        try check("migration removes simulated entitlements and labels old orders") { migrated.state.schema == 4 && migrated.state.subscriptions.isEmpty && migrated.state.orders.allSatisfy{$0.status == "legacy_simulation"} }
        try check("migration keeps original data for recovery") { fm.fileExists(atPath:legacyRoot.appendingPathComponent("portal-before-manual-payments.json").path) }
        let backup = root.appendingPathComponent("backup.miniserveportalbackup")
        try store.snapshot(to:backup)
        let backupState = try PortalDatabase(url:backup.appendingPathComponent("portal.sqlite"),readOnly:true).load()
        try check("backup excludes live sessions") { backupState.sessions.isEmpty }
        let restored = root.appendingPathComponent("restored")
        try PortalStore.restore(from:backup,to:restored)
        let restoredStore = try PortalStore(root:restored)
        try check("restore retains users, purchases and actual website files") { restoredStore.state.users.count == 3 && restoredStore.serve(request).status == 200 && restoredStore.state.sessions.isEmpty }
        try Data("corrupt".utf8).write(to:backup.appendingPathComponent("portal.sqlite"))
        try check("tampered backup refused without changing existing data") { rejected { try PortalStore.restore(from:backup,to:restored) } && restoredStore.serve(request).status == 200 }
        _ = try store.administer(admin,userID:alice.id,action:"suspend")
        try check("suspension revokes sessions and live hosting") { rejected(401) { _ = try store.authenticate(aliceToken) } && store.serve(request).status == 404 }
        _ = try store.administer(admin,userID:alice.id,action:"resume")
        _ = try store.administer(admin,userID:alice.id,action:"expire")
        try check("expiry stops hosting on every request") { store.serve(request).status == 404 }
        try check("expired package cannot deploy") { rejected(402) { try store.deploy(alice,id:siteID,archive:zip) } }
        let api = PortalAPI(store:store,web:URL(fileURLWithPath:"portal/web"))
        func call(_ method:String,_ path:String,_ token:String = bobToken,_ body:[String:Any] = [:],origin:String = "http://127.0.0.1:18090",host:String = "127.0.0.1:18090") throws -> HTTPResponse {
            let data = try JSONSerialization.data(withJSONObject:body)
            return api.handle(HTTPRequest(method:method,target:path,host:host,headers:["origin":origin,"content-type":"application/json","x-miniserve-client":"portal-v1","authorization":"Bearer "+token],body:data))
        }
        try check("DNS rebinding hostname is rejected") { try call("GET","/api/dashboard",host:"attacker.example").status == 403 }
        try check("cross-origin state changes rejected") { try call("POST","/api/orders",bobToken,["plan":"pro","key":UUID().uuidString],origin:"https://evil.example").status == 403 }
        try check("API customer dashboard excludes other accounts") { let r = try call("GET","/api/dashboard"); return r.status == 200 && !String(data:r.data,encoding:.utf8)!.contains(siteID) }
        try check("browser cannot self-promote to admin") { try call("POST","/api/admin-action",bobToken,["userID":alice.id,"action":"resume"]).status == 403 }
        try check("portal responses include CSP and no-store") { let r = try call("GET","/api/dashboard"); return r.extraHeaders["Content-Security-Policy"] != nil && r.extraHeaders["Cache-Control"] == "no-store" }
        try check("native static parser still refuses request bodies") { rejected { _ = try HTTPRequest.parse(Data("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 1".utf8)) } }
        try check("portal parser accepts bounded body length") { try HTTPRequest.parse(Data("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 100".utf8),maxBody:100).contentLength == 100 }
        try check("portal parser rejects oversized body") { rejected { _ = try HTTPRequest.parse(Data("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 101".utf8),maxBody:100) } }
        try check("portal parser rejects conflicting framing") { rejected { _ = try HTTPRequest.parse(Data("POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\nTransfer-Encoding: chunked".utf8),maxBody:100) } }
        let publicAPI = PortalAPI(store:store,web:URL(fileURLWithPath:"portal/web").standardizedFileURL,publicOrigin:"https://panel.example.com",previewOrigin:"https://sites.example.net")
        try check("public Portal hostname serves packaged frontend") { publicAPI.handle(HTTPRequest(method:"GET",target:"/",host:"panel.example.com")).status == 200 }
        try check("public origin accepts authenticated customer requests") { publicAPI.handle(HTTPRequest(method:"GET",target:"/api/dashboard",host:"panel.example.com",headers:["authorization":"Bearer "+bobToken])).status == 200 }
        publicAPI.exposure.useQuick(true)
        let panelRoute = PublicTunnelRoute(host:"panel-test.trycloudflare.com",siteID:UUID().uuidString,proof:"panel-proof")
        let siteRoute = PublicTunnelRoute(host:"sites-test.trycloudflare.com",siteID:UUID().uuidString,proof:"site-proof")
        publicAPI.exposure.setPanel(panelRoute); publicAPI.exposure.setSites(siteRoute)
        try check("Quick Tunnel updates trusted portal origin") { publicAPI.publicOrigin == "https://panel-test.trycloudflare.com" && publicAPI.previewOrigin == "https://sites-test.trycloudflare.com" }
        let proofRequest = HTTPRequest(method:"GET",target:"/.well-known/miniserve-verify-panel-proof",host:panelRoute.host)
        try check("public Portal provides origin proof for managed Tunnel") { publicAPI.handle(proofRequest).data == Data("panel-proof".utf8) }
        try check("origin proof is host-bound") { PortalExposure.proof(HTTPRequest(method:"GET",target:proofRequest.target,host:"wrong.example.com"),panelRoute) == nil }
        publicAPI.exposure.setSites(nil)
        try check("lost sites tunnel never publishes localhost to customers") { publicAPI.previewOrigin.isEmpty }
        publicAPI.exposure.useQuick(false)
        try check("stopping quick sharing removes ephemeral origin") { publicAPI.publicOrigin == "https://panel.example.com" && publicAPI.handle(proofRequest).status == 403 }
        let apiSignup = try call("POST","/api/register","",["email":"api@example.com","password":"API long password 123","admin":"true"])
        let apiResult = try JSONSerialization.jsonObject(with:apiSignup.data) as! [String:Any]
        let apiToken = apiResult["token"] as! String
        try check("registration endpoint ignores attempted admin escalation") { try apiSignup.status == 201 && !store.authenticate(apiToken).admin }
        let apiOrder = try call("POST","/api/orders",apiToken,["plan":"starter","key":UUID().uuidString,"amount":1])
        let apiOrderObject = try JSONSerialization.jsonObject(with:apiOrder.data) as! [String:Any]
        try check("checkout endpoint ignores client price manipulation") { apiOrderObject["amount"] as? Int == 9900 }
        let apiOrderID = apiOrderObject["id"] as! String
        try check("old simulator endpoint cannot activate any account") { try call("POST","/api/simulate-payment",apiToken,["orderID":apiOrderID,"result":"paid"]).status == 410 }
        let reported = try call("POST","/api/report-transfer",apiToken,["orderID":apiOrderID,"amount":"99.00","paidAt":ISO8601DateFormatter().string(from:store.now()),"reference":"API-REPORT","note":""])
        try check("customer can report transfer through API") { reported.status == 200 }
        let reviewBody:[String:Any] = ["orderID":apiOrderID,"decision":"approve","amount":"99.00","bankReference":"BANK-API-ORDER","note":"","confirmed":true]
        try check("customer cannot approve own payment through API") { try call("POST","/api/review-transfer",apiToken,reviewBody).status == 403 }
        try check("admin approval activates customer through API") { try call("POST","/api/review-transfer",adminResult["token"] as! String,reviewBody).status == 200 }
        let apiUser = try store.authenticate(apiToken), apiSite = store.state.sites.first{$0.userID == apiUser.id}!
        let zipRequest = HTTPRequest(method:"POST",target:"/api/sites/"+apiSite.id+"/deploy",host:"127.0.0.1:18090",headers:["origin":"http://127.0.0.1:18090","content-type":"application/zip","x-miniserve-client":"portal-v1","authorization":"Bearer "+apiToken],body:zip)
        try check("API ZIP upload publishes website end to end") { api.handle(zipRequest).status == 200 && store.serve(HTTPRequest(method:"GET",target:"/sites/"+apiSite.slug+"/",host:"127.0.0.1:18091")).status == 200 }
        try check("shared customer preview hostname maps requested site") { store.serve(HTTPRequest(method:"GET",target:"/sites/"+apiSite.slug+"/",host:"sites.example.net"),previewHost:"sites.example.net").status == 200 }
        let movedAPI = PortalAPI(store:store,web:URL(fileURLWithPath:"portal/web"),port:23450,previewOrigin:"http://127.0.0.1:23451")
        let movedResponse = movedAPI.handle(HTTPRequest(method:"GET",target:"/api/dashboard",host:"127.0.0.1:23450",headers:["authorization":"Bearer "+apiToken]))
        try check("custom port dashboard advertises matching customer origin") { movedResponse.status == 200 && String(data:movedResponse.data,encoding:.utf8)!.contains("23451") }
        try check("old origin is rejected after port change") { movedAPI.handle(HTTPRequest(method:"POST",target:"/api/logout",host:"127.0.0.1:23450",headers:["origin":"http://127.0.0.1:8090","content-type":"application/json","x-miniserve-client":"portal-v1","authorization":"Bearer "+apiToken],body:Data("{}".utf8))).status == 403 }
        let reset = try store.reset(email:bob.email,code:bobResult["recoveryCode"] as! String,password:"New Bob password 123")
        try check("password reset invalidates old sessions") { rejected(401) { _ = try store.authenticate(bobToken) } }
        try check("recovery codes rotate after use") { reset["recoveryCode"] as? String != bobResult["recoveryCode"] as? String && rejected(400) { _ = try store.reset(email:bob.email,code:bobResult["recoveryCode"] as! String,password:"Again Bob password 123") } }
        try check("reset account can log in with new password") { try store.login(email:bob.email,password:"New Bob password 123")["token"] is String }
        let oldClock = store.now; store.now = { Date().addingTimeInterval(2*86400) }
        try check("sessions expire without background jobs") { rejected(401) { _ = try store.authenticate(adminResult["token"] as! String) } }; store.now = oldClock
        for _ in 0..<25 { _ = try? store.login(email:"missing@example.com",password:"incorrect password") }
        try check("authentication rate limit enforced") { rejected(429) { _ = try store.login(email:"missing@example.com",password:"incorrect password") } }
        print("\(count) portal tests passed (API, storage, ZIP, multi-tenant; no live network)")
    }
}
