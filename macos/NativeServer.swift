import Foundation
import Network
import Security
import Darwin

struct HostingSite: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var folder: String
    var domains: [String] = []
    var enabled = true
    var spa = false
}
struct HostingConfig: Codable, Equatable {
    var schema = 2
    var httpPort = 8088
    var httpsPort = 8443
    var allowLAN = true
    var tlsEnabled = false
    var autoStart = true
    var dailyBackup = false
    var defaultSiteID: String?
    var sites: [HostingSite] = []
}
struct HostingError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum HostingValidation {
    static func domain(_ text: String) throws -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        let pattern = #"^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#
        guard name.range(of: pattern, options: .regularExpression) != nil else {
            throw HostingError("โดเมนไม่ถูกต้อง: \(text) ใช้ example.com หรือ www.example.com โดยไม่ใส่ http:// หรือพอร์ต")
        }
        return name
    }
    static func config(_ config: HostingConfig, checkFolders: Bool = true) throws {
        guard config.schema == 2 else { throw HostingError("ไม่รองรับ configuration เวอร์ชันนี้") }
        guard (1024...65535).contains(config.httpPort), (1024...65535).contains(config.httpsPort), config.httpPort != config.httpsPort else {
            throw HostingError("พอร์ต HTTP / HTTPS ต้องต่างกันและอยู่ระหว่าง 1024–65535")
        }
        var domains = Set<String>(), ids = Set<String>()
        for site in config.sites {
            guard UUID(uuidString: site.id) != nil, ids.insert(site.id).inserted, !site.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw HostingError("ชื่อหรือ ID เว็บไซต์ไม่ถูกต้อง") }
            for value in site.domains {
                let name = try domain(value)
                guard value == name, domains.insert(name).inserted else { throw HostingError("โดเมนซ้ำ: \(name)") }
            }
            if checkFolders && site.enabled {
                var isDirectory: ObjCBool = false
                guard site.folder.hasPrefix("/"), FileManager.default.fileExists(atPath: site.folder, isDirectory: &isDirectory), isDirectory.boolValue else { throw HostingError("ไม่พบโฟลเดอร์เว็บ \(site.name): \(site.folder)") }
            }
        }
        if let id = config.defaultSiteID, !ids.contains(id) { throw HostingError("ไม่พบเว็บไซต์หลัก") }
    }
}

struct HTTPRequest {
    let method: String
    let target: String
    let host: String
    var headers: [String:String] = [:]
    var body = Data()
    var contentLength = 0
    static func parse(_ data: Data, maxBody: Int = 0) throws -> HTTPRequest {
        guard let text = String(data: data, encoding: .utf8) else { throw HostingError("Invalid request encoding") }
        let lines = text.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count == 3, ["HTTP/1.1", "HTTP/1.0"].contains(String(first[2])), first[1].hasPrefix("/") else { throw HostingError("Invalid HTTP request") }
        var hosts: [String] = []
        var framing = Set<String>()
        var headers = [String:String](), contentLength = 0
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":"), line.first != " ", line.first != "\t" else { throw HostingError("Invalid header") }
            let name = line[..<colon].lowercased()
            let value = String(line[line.index(after:colon)...]).trimmingCharacters(in:.whitespaces)
            guard headers[name] == nil, !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw HostingError("Invalid or repeated header") }
            headers[name] = value
            guard name.range(of:#"^[a-z0-9!#$%&'*+.^_`|~-]+$"#,options:.regularExpression) != nil else { throw HostingError("Invalid header name") }
            if name == "transfer-encoding" { throw HostingError("Request body encoding is unsupported") }
            if name == "content-length" {
                guard framing.insert(name).inserted, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }), let size = Int(value), size <= maxBody else { throw HostingError("Request body too large or unsupported") }
                contentLength = size
            }
            if name == "host" {
                hosts.append(String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
            }
        }
        guard hosts.count == 1, !hosts[0].isEmpty, !hosts[0].contains(where: { $0.isWhitespace || $0 == "/" || $0 == "@" }) else { throw HostingError("Exactly one valid Host header is required") }
        guard HTTPAuthority.valid(hosts[0]), !first[1].unicodeScalars.contains(where:{$0.value < 32 || $0.value == 127}), !first[1].hasPrefix("//") else { throw HostingError("Invalid Host or target") }
        return HTTPRequest(method: String(first[0]), target: String(first[1]), host: hosts[0], headers:headers, contentLength:contentLength)
    }
}

enum HTTPAuthority {
    static func valid(_ value:String) -> Bool {
        var host = value, port:String?
        if value.hasPrefix("[") {
            guard let end = value.firstIndex(of:"]") else { return false }
            host = String(value[value.index(after:value.startIndex)..<end])
            var address = in6_addr()
            guard inet_pton(AF_INET6,host,&address) == 1 else { return false }
            let suffix = String(value[value.index(after:end)...])
            if !suffix.isEmpty { guard suffix.hasPrefix(":") else { return false }; port = String(suffix.dropFirst()) }
        } else {
            let pieces = value.split(separator:":",omittingEmptySubsequences:false)
            guard pieces.count <= 2 else { return false }
            host = String(pieces[0]); if pieces.count == 2 { port = String(pieces[1]) }
            guard host.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9.\-]*\.?$"#,options:.regularExpression) != nil else { return false }
        }
        if let port { guard !port.isEmpty, port.allSatisfy({$0.isASCII && $0.isNumber}), let number = Int(port), (1...65535).contains(number) else { return false } }
        return !host.isEmpty
    }
}
enum SecureStaticFile {
    static func open(_ file:URL,root:URL) throws -> FileHandle {
        let rootPath = root.standardizedFileURL.path, filePath = file.standardizedFileURL.path
        guard filePath.hasPrefix(rootPath+"/") else { throw HostingError("File outside root") }
        let parts = filePath.dropFirst(rootPath.count+1).split(separator:"/").map(String.init)
        guard !parts.isEmpty, !parts.contains(where:{$0.hasPrefix(".")}) else { throw HostingError("Invalid file path") }
        var descriptor = Darwin.open(rootPath,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HostingError("Cannot open web root") }
        defer { Darwin.close(descriptor) }
        for part in parts.dropLast() {
            let next = openat(descriptor,part,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw HostingError("Unsafe or missing directory") }
            Darwin.close(descriptor); descriptor = next
        }
        let fileDescriptor = openat(descriptor,parts.last!,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fileDescriptor >= 0 else { throw HostingError("Unsafe or missing file") }
        var attributes = stat()
        guard fstat(fileDescriptor,&attributes) == 0, (attributes.st_mode & S_IFMT) == S_IFREG else { Darwin.close(fileDescriptor); throw HostingError("Not a regular file") }
        return FileHandle(fileDescriptor:fileDescriptor,closeOnDealloc:true)
    }
}

struct HTTPResponse {
    var status: Int
    var mime = "text/plain; charset=utf-8"
    var data = Data()
    var file: URL?
    var fileRoot: URL?
    var count: UInt64 = 0
    var extraHeaders: [String: String] = [:]
    var siteName = "—"
    static func text(_ status: Int, _ text: String) -> HTTPResponse {
        let data = Data(text.utf8)
        return HTTPResponse(status: status, data: data, count: UInt64(data.count))
    }
    func header() -> Data {
        let reason = [200:"OK",201:"Created",308:"Permanent Redirect",400:"Bad Request",401:"Unauthorized",402:"Payment Required",403:"Forbidden",404:"Not Found",405:"Method Not Allowed",409:"Conflict",410:"Gone",413:"Payload Too Large",414:"URI Too Long",429:"Too Many Requests",431:"Request Header Fields Too Large",500:"Internal Server Error",503:"Service Unavailable"][status] ?? "Error"
        var lines = ["HTTP/1.1 \(status) \(reason)", "Content-Type: \(mime)", "Content-Length: \(count)", "Connection: close", "X-Content-Type-Options: nosniff", "Server: MiniServe"]
        for (key,value) in extraHeaders { lines.append("\(key): \(value)") }
        return Data((lines.joined(separator:"\r\n") + "\r\n\r\n").utf8)
    }
}

struct PublicTunnelRoute {
    let host:String
    let siteID:String
    let proof:String
}

enum HostRouter {
    static func hostname(_ authority: String) -> String {
        let host = authority.lowercased()
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") { return String(host[host.index(after: host.startIndex)..<end]) }
        var name = String(host.split(separator: ":", maxSplits: 1).first ?? "")
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }
    static func isAddress(_ name: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return name == "localhost" || inet_pton(AF_INET, name, &v4) == 1 || inet_pton(AF_INET6, name, &v6) == 1
    }
    static func route(_ request: HTTPRequest, config: HostingConfig, tunnel:PublicTunnelRoute? = nil, localProof:String? = nil) -> HTTPResponse {
        guard request.method == "GET" || request.method == "HEAD" else {
            var response = HTTPResponse.text(405,"Only GET and HEAD are supported by static hosting.")
            response.extraHeaders["Allow"] = "GET, HEAD"
            return response
        }
        let host = hostname(request.host)
        if let localProof, host == "127.0.0.1", request.target == "/.well-known/miniserve-start-"+localProof {
            var response = HTTPResponse.text(200,localProof); response.extraHeaders["Cache-Control"] = "no-store"; return response
        }
        let alias = tunnel.flatMap { $0.host == host ? $0 : nil }
        let selected = alias.flatMap { route in config.sites.first { $0.id == route.siteID } }
        if let alias, selected?.enabled == true, request.target == "/.well-known/miniserve-verify-" + alias.proof {
            var response = HTTPResponse.text(200,alias.proof)
            response.extraHeaders["Cache-Control"] = "no-store"
            return response
        }
        let matched = selected ?? config.sites.first { $0.domains.contains(host) }
        let fallback = isAddress(host) ? config.sites.first { $0.id == config.defaultSiteID } : nil
        guard let site = matched ?? fallback, site.enabled else { return .text(404,"No website is configured for this hostname.") }
        var result = serve(request.target, site: site)
        result.siteName = site.name
        return result
    }
    static func serve(_ target: String, site: HostingSite) -> HTTPResponse {
        guard target.utf8.count < 8192 else { return .text(414,"URI too long") }
        let raw = String(target.split(separator:"?",maxSplits:1,omittingEmptySubsequences:false)[0])
        guard let decoded = raw.removingPercentEncoding, !decoded.contains("\0"), !decoded.contains("\\") else { return .text(400,"Invalid path") }
        let pieces = decoded.split(separator:"/",omittingEmptySubsequences:true)
        guard !pieces.contains(where: { $0.hasPrefix(".") }) else { return .text(403,"Hidden files and parent paths are not served.") }
        let root = URL(fileURLWithPath: site.folder).resolvingSymlinksInPath().standardizedFileURL
        var file = root
        for piece in pieces { file.appendPathComponent(String(piece)) }
        func contained(_ value: URL) -> Bool {
            let path = value.resolvingSymlinksInPath().standardizedFileURL.path
            return path == root.path || path.hasPrefix(root.path + "/")
        }
        guard contained(file) else { return .text(403,"Path outside website root") }
        var directory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath:file.path,isDirectory:&directory)
        if exists && directory.boolValue {
            if !raw.hasSuffix("/") {
                var redirect = HTTPResponse.text(308,"Redirecting to directory index")
                let query = target.contains("?") ? "?" + String(target.split(separator:"?",maxSplits:1,omittingEmptySubsequences:false)[1]) : ""
                guard !target.contains("\r"), !target.contains("\n") else { return .text(400,"Invalid URI") }
                redirect.extraHeaders["Location"] = raw + "/" + query
                return redirect
            }
            file.appendPathComponent("index.html")
        }
        if !FileManager.default.fileExists(atPath:file.path), site.spa, file.pathExtension.isEmpty { file = root.appendingPathComponent("index.html") }
        guard contained(file) else { return .text(403,"Path outside website root") }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path), attributes[.type] as? FileAttributeType == .typeRegular, let count = attributes[.size] as? NSNumber else { return .text(404,"File not found") }
        let types = ["html":"text/html; charset=utf-8","htm":"text/html; charset=utf-8","css":"text/css; charset=utf-8","js":"text/javascript; charset=utf-8","mjs":"text/javascript; charset=utf-8","json":"application/json","svg":"image/svg+xml","png":"image/png","jpg":"image/jpeg","jpeg":"image/jpeg","gif":"image/gif","webp":"image/webp","avif":"image/avif","ico":"image/x-icon","txt":"text/plain; charset=utf-8","xml":"application/xml","pdf":"application/pdf","wasm":"application/wasm","woff":"font/woff","woff2":"font/woff2","mp4":"video/mp4","webm":"video/webm"]
        return HTTPResponse(status:200,mime:types[file.pathExtension.lowercased()] ?? "application/octet-stream",file:file,fileRoot:root,count:count.uint64Value)
    }
}

final class NativeHostingServer {
    private let queue = DispatchQueue(label:"local.miniserve.http",qos:.userInitiated)
    private var config: HostingConfig
    private var listeners: [NWListener] = []
    private var clients: [UUID:NWConnection] = [:]
    private var generation = UUID()
    private var publicTunnel: PublicTunnelRoute?
    private var localProof:String?
    var onEvent: ((String)->Void)?
    var onState: ((Bool,String)->Void)?
    var requestHandler: ((HTTPRequest)->HTTPResponse)?
    var maxRequestBody = 0
    var connectionLimit = 64
    var allowEndpointReuse = true
    init(config: HostingConfig) { self.config = config }
    func setLocalProof(_ proof:String) { queue.async { self.localProof = proof } }
    func setPublicTunnel(_ route:PublicTunnelRoute?) { queue.async { self.publicTunnel = route } }
    func update(_ config: HostingConfig) { queue.async { self.config = config } }
    func start(identity: SecIdentity? = nil) throws {
        try HostingValidation.config(config)
        let http = NWParameters.tcp
        http.allowLocalEndpointReuse = allowEndpointReuse
        http.requiredLocalEndpoint = .hostPort(host:config.allowLAN ? "0.0.0.0" : "127.0.0.1",port:NWEndpoint.Port(rawValue:UInt16(config.httpPort))!)
        var created = [try NWListener(using:http)]
        if config.tlsEnabled {
            guard let identity, let tlsIdentity = sec_identity_create(identity) else { throw HostingError("เปิด HTTPS ต้องนำเข้า certificate .p12 ก่อน") }
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(options.securityProtocolOptions,tlsIdentity)
            sec_protocol_options_add_tls_application_protocol(options.securityProtocolOptions,"http/1.1")
            let tls = NWParameters(tls:options,tcp:NWProtocolTCP.Options())
            tls.allowLocalEndpointReuse = allowEndpointReuse
            tls.requiredLocalEndpoint = .hostPort(host:config.allowLAN ? "0.0.0.0" : "127.0.0.1",port:NWEndpoint.Port(rawValue:UInt16(config.httpsPort))!)
            created.append(try NWListener(using:tls))
        }
        let token = generation
        listeners = created
        var readyCount = 0
        for listener in created {
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, self.generation == token else { return }
                switch state {
                case .ready:
                    readyCount += 1
                    if readyCount == created.count { self.onState?(true,"พร้อมให้บริการ HTTP\(self.config.tlsEnabled ? " + HTTPS" : "")") }
                case .failed(let error), .waiting(let error):
                    self.onState?(false,"เปิดพอร์ตไม่ได้: \(error.localizedDescription)")
                    self.shutdownOnQueue()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue:queue)
        }
    }
    private func shutdownOnQueue() {
        generation = UUID()
        listeners.forEach { $0.stateUpdateHandler = nil; $0.newConnectionHandler = nil; $0.cancel() }; listeners.removeAll()
        awaitingHeaders.removeAll()
        Array(clients.values).forEach { $0.cancel() }; clients.removeAll()
    }
    func stop() { queue.sync { shutdownOnQueue() } }
    private func accept(_ connection: NWConnection) {
        guard clients.count < connectionLimit else { connection.cancel(); return }
        let id = UUID()
        clients[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state { self?.awaitingHeaders.remove(id); self?.clients.removeValue(forKey:id); connection.stateUpdateHandler = nil }
            if case .failed = state { connection.cancel(); self?.awaitingHeaders.remove(id); self?.clients.removeValue(forKey:id); connection.stateUpdateHandler = nil }
        }
        connection.start(queue:queue)
        queue.asyncAfter(deadline:.now()+120) { [weak connection] in connection?.cancel() }
        queue.asyncAfter(deadline:.now()+10) { [weak self, weak connection] in
            guard let self, let connection, self.awaitingHeaders.contains(id) else { return }
            connection.cancel(); self.awaitingHeaders.remove(id)
        }
        awaitingHeaders.insert(id)
        receive(connection,id:id,buffer:Data())
    }
    private var awaitingHeaders = Set<UUID>()
    private func receive(_ connection: NWConnection,id:UUID,buffer:Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:4096) { [weak self] data,_,complete,error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let boundary = buffer.range(of:Data("\r\n\r\n".utf8)) {
                self.awaitingHeaders.remove(id)
                guard boundary.upperBound <= 16384 else { self.reply(.text(431,"Headers too large"),to:connection,head:false); return }
                do {
                    let request = try HTTPRequest.parse(Data(buffer[..<boundary.lowerBound]),maxBody:self.maxRequestBody)
                    let received = Data(buffer[boundary.upperBound...])
                    self.receiveBody(connection, request:request, body:received, complete:complete || error != nil)
                } catch { self.reply(.text(400,"Invalid HTTP request"),to:connection,head:false) }
            } else if buffer.count > 16384 {
                self.awaitingHeaders.remove(id); self.reply(.text(431,"Headers too large"),to:connection,head:false)
            } else if complete || error != nil {
                self.awaitingHeaders.remove(id); connection.cancel()
            } else { self.receive(connection,id:id,buffer:buffer) }
        }
    }
    private func receiveBody(_ connection:NWConnection,request:HTTPRequest,body:Data,complete:Bool) {
        guard body.count <= request.contentLength else { self.reply(.text(400,"Unexpected request data"),to:connection,head:false); return }
        if body.count == request.contentLength {
                    var request = request; request.body = body
                    let response = self.requestHandler?(request) ?? HostRouter.route(request,config:self.config,tunnel:self.publicTunnel,localProof:self.localProof)
                    self.onEvent?("\(response.status) · \(response.siteName) · \(request.method) \(request.host) \(String(request.target.split(separator:"?",maxSplits:1).first?.prefix(200) ?? ""))")
                    self.reply(response,to:connection,head:request.method == "HEAD")
        } else if complete { connection.cancel() }
        else {
            connection.receive(minimumIncompleteLength:1,maximumLength:min(65536,request.contentLength-body.count)) { [weak self] data,_,done,error in
                var next = body; if let data { next.append(data) }
                self?.receiveBody(connection,request:request,body:next,complete:done || error != nil)
            }
        }
    }
    private func reply(_ response: HTTPResponse,to connection:NWConnection,head:Bool) {
        var response = response
        var handle: FileHandle?
        if let file = response.file, !head {
            do { handle = try SecureStaticFile.open(file,root:response.fileRoot ?? file.deletingLastPathComponent()) }
            catch { response = .text(404,"File unavailable") }
        }
        let finalResponse = response, fileHandle = handle
        connection.send(content:response.header(),completion:.contentProcessed { [weak self] error in
            if error != nil || head { try? fileHandle?.close(); connection.cancel(); return }
            if let fileHandle { self?.stream(fileHandle,remaining:finalResponse.count,to:connection) }
            else { connection.send(content:finalResponse.data,completion:.contentProcessed { _ in connection.cancel() }) }
        })
    }
    private func stream(_ file:FileHandle,remaining:UInt64,to connection:NWConnection) {
        guard remaining > 0 else { try? file.close(); connection.cancel(); return }
        do {
            guard let data = try file.read(upToCount:Int(min(65536,remaining))), !data.isEmpty else { try? file.close(); connection.cancel(); return }
            connection.send(content:data,completion:.contentProcessed { [weak self] error in
                if error != nil { try? file.close(); connection.cancel() }
                else { self?.stream(file,remaining:remaining-UInt64(data.count),to:connection) }
            })
        } catch { try? file.close(); connection.cancel() }
    }
}

enum HostingStorage {
    static func save(_ config:HostingConfig,at url:URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        if let old = try? Data(contentsOf:url), (try? JSONDecoder().decode(HostingConfig.self,from:old)) != nil {
            try old.write(to:url.appendingPathExtension("previous"),options:.atomic)
        }
        try encoder.encode(config).write(to:url,options:.atomic)
    }
    static func load(_ url:URL) throws -> HostingConfig { try JSONDecoder().decode(HostingConfig.self,from:Data(contentsOf:url)) }
    static func snapshot(_ config:HostingConfig,under root:URL) throws -> URL {
        let fm = FileManager.default
        let name = "backup-" + ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-") + "-" + String(UUID().uuidString.prefix(6))
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        try BackupPolicy.checkSpace(config:config,destination:root)
        let partial = root.appendingPathComponent(name+".partial")
        let destination = root.appendingPathComponent(name+".miniservebackup")
        try fm.createDirectory(at:partial.appendingPathComponent("sites"),withIntermediateDirectories:true)
        do {
            for site in config.sites {
                let source = URL(fileURLWithPath:site.folder).resolvingSymlinksInPath()
                let resolvedRoot = root.resolvingSymlinksInPath().path
                guard !resolvedRoot.hasPrefix(source.path+"/"), resolvedRoot != source.path else { throw HostingError("โฟลเดอร์เว็บครอบคลุมโฟลเดอร์ backup กรุณาเลือกเฉพาะโฟลเดอร์เว็บ") }
                if let files = fm.enumerator(at:source,includingPropertiesForKeys:[.isSymbolicLinkKey]) {
                    for case let file as URL in files {
                        if try file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == true { throw HostingError("สำรองไม่ได้: เว็บมี symlink \(file.lastPathComponent)") }
                    }
                }
                try fm.copyItem(at:source,to:partial.appendingPathComponent("sites").appendingPathComponent(site.id))
            }
            try save(config,at:partial.appendingPathComponent("config.json"))
            try BackupIntegrity.write(partial)
            try fm.moveItem(at:partial,to:destination)
            return destination
        } catch { try? fm.removeItem(at:partial); throw error }
    }
    static func restore(_ backup:URL,under root:URL) throws -> HostingConfig {
        try BackupIntegrity.verify(backup)
        var config = try load(backup.appendingPathComponent("config.json"))
        try HostingValidation.config(config,checkFolders:false)
        let fm = FileManager.default
        let destination = root.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:destination,withIntermediateDirectories:true)
        do {
            for index in config.sites.indices {
                let site = config.sites[index]
                let source = backup.appendingPathComponent("sites").appendingPathComponent(site.id)
                let resolved = source.resolvingSymlinksInPath().path
                guard resolved.hasPrefix(backup.resolvingSymlinksInPath().path+"/") else { throw HostingError("Backup มี path ไม่ปลอดภัย") }
                if let files = fm.enumerator(at:source,includingPropertiesForKeys:[.isSymbolicLinkKey]) {
                    for case let file as URL in files where try file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == true { throw HostingError("Backup มี symlink") }
                }
                let target = destination.appendingPathComponent(site.id)
                try fm.copyItem(at:source,to:target)
                config.sites[index].folder = target.path
            }
            try HostingValidation.config(config)
            return config
        } catch { try? fm.removeItem(at:destination); throw error }
    }
}

enum NativeTLS {
    static func identity(data:Data,password:String) throws -> SecIdentity {
        var items:CFArray?
        let status = SecPKCS12Import(data as CFData,[kSecImportExportPassphrase as String:password] as CFDictionary,&items)
        guard status == errSecSuccess, let first = (items as? [[String:Any]])?.first, let value = first[kSecImportItemIdentity as String] else { throw HostingError("อ่าน .p12 ไม่ได้ ตรวจรหัสผ่านและ certificate/private key (\(status))") }
        return value as! SecIdentity
    }
    static func password() throws -> String {
        var item:CFTypeRef?
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.miniserve.tls",kSecAttrAccount as String:"certificate",kSecReturnData as String:true]
        guard SecItemCopyMatching(query as CFDictionary,&item) == errSecSuccess, let data = item as? Data, let text = String(data:data,encoding:.utf8) else { throw HostingError("ไม่พบรหัสผ่าน certificate ใน Keychain กรุณานำเข้า .p12 อีกครั้ง") }
        return text
    }
    static func savePassword(_ value:String) throws {
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.miniserve.tls",kSecAttrAccount as String:"certificate"]
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query; add[kSecValueData as String] = data
            guard SecItemAdd(add as CFDictionary,nil) == errSecSuccess else { throw HostingError("บันทึก Keychain ไม่สำเร็จ") }
        } else if status != errSecSuccess { throw HostingError("แก้ไข Keychain ไม่สำเร็จ") }
    }
}
