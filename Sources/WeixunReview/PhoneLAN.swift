import Foundation
import Network
import Security
import SystemConfiguration
import Darwin

private struct PhoneError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ text: String) { message = text }
}

private struct PhoneNetwork {
    let ip: IPv4Address
    let mask: UInt32
    var address: String { ip.rawValue.map(String.init).joined(separator: ".") }

    static func select(loopback: Bool) throws -> PhoneNetwork {
        #if REVIEW_QA
        if loopback { return PhoneNetwork(ip: .loopback, mask: .max) }
        #endif
        let unavailable = PhoneError("请将 Mac 和 iPhone 接入同一局域网后重试")
        var first: UnsafeMutablePointer<ifaddrs>?
        guard !loopback, getifaddrs(&first) == 0 else { throw unavailable }
        defer { freeifaddrs(first) }
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        let wifi = Set(interfaces.compactMap { iface -> String? in
            guard SCNetworkInterfaceGetInterfaceType(iface) == kSCNetworkInterfaceTypeIEEE80211 else { return nil }
            return SCNetworkInterfaceGetBSDName(iface) as String?
        })
        var fallback: PhoneNetwork?
        var node = first
        while let entry = node?.pointee {
            node = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en"), entry.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  let addr = entry.ifa_addr, addr.pointee.sa_family == AF_INET, let netmask = entry.ifa_netmask else { continue }
            func value(_ a: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            }
            var raw = value(addr)
            let mask = value(netmask)
            guard mask != 0, let ip = IPv4Address(Data(bytes: &raw, count: 4)), isPrivate(ip) else { continue }
            let network = PhoneNetwork(ip: ip, mask: mask)
            if wifi.contains(name) { return network }
            fallback = fallback ?? network
        }
        guard let fallback else { throw unavailable }
        return fallback
    }

    private static func isPrivate(_ ip: IPv4Address) -> Bool {
        let bytes = ip.rawValue
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168)
    }

    func contains(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(.ipv4(remote), _) = endpoint else { return false }
        if ip.isLoopback { return remote == ip }
        guard Self.isPrivate(remote) else { return false }
        func network(_ v: IPv4Address) -> UInt32 {
            v.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) & mask }
        }
        return network(ip) == network(remote)
    }
}

// Only the selected movie is opened. Read by offset on a pinned descriptor,
// so concurrent Safari seeks have independent positions and never follow a new file.
private final class PhoneMovie: Sendable {
    private let file: FileHandle
    private let initial: stat
    private let path: String
    let mime: String
    var size: Int64 { initial.st_size }

    init(_ url: URL) throws {
        let failure = PhoneError("无法读取当前视频，请重新选择本机视频")
        guard url.isFileURL else { throw failure }
        path = url.path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw failure }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var stamp = stat()
        guard fstat(fd, &stamp) == 0, stamp.st_mode & S_IFMT == S_IFREG, stamp.st_size > 0 else { throw failure }
        initial = stamp
        switch url.pathExtension.lowercased() {
        case "mov": mime = "video/quicktime"
        case "webm": mime = "video/webm"
        case "mp4", "m4v": mime = "video/mp4"
        default: throw PhoneError("手机审片请使用 MP4、M4V、MOV 或 WebM 视频")
        }
    }

    var unchanged: Bool {
        var now = stat()
        return lstat(path, &now) == 0 && now.st_dev == initial.st_dev && now.st_ino == initial.st_ino &&
            now.st_size == initial.st_size && now.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec &&
            now.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec
    }

    func read(_ start: Int64, until end: Int64) -> Data? {
        guard unchanged else { return nil }
        let count = Int(min(256 * 1024, end - start))
        var data = Data(count: count)
        let bytes = data.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress, count, start) }
        return bytes == count && unchanged ? data : nil
    }
}

struct PhoneRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
    static let maxHeader = 16 * 1024
    static let maxBody = 1024 * 1024
    private static let delimiter = Data("\r\n\r\n".utf8)

    enum Failure: Error { case invalid, forbidden, tooLarge }

    // A connection serves exactly one request. No pipelining or chunked uploads.
    static func parse(_ bytes: Data, authority: String) throws -> PhoneRequest? {
        guard let split = bytes.prefix(maxHeader).range(of: delimiter) else {
            if bytes.count >= maxHeader { throw Failure.tooLarge }
            return nil
        }
        let lines = String(decoding: bytes[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let fields = lines[0].components(separatedBy: " ")
        guard fields.count == 3, fields[2] == "HTTP/1.1", ["GET", "HEAD", "POST"].contains(fields[0]) else {
            throw Failure.invalid
        }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), !line.contains("\r"), !line.contains("\n") else { throw Failure.invalid }
            let key = line[..<colon].lowercased()
            guard !key.isEmpty, key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
                  headers[key] == nil else { throw Failure.invalid }
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let post = fields[0] == "POST"
        guard headers["host"] == authority,
              (!post && headers["origin"] == nil) || headers["origin"] == "https://" + authority else { throw Failure.forbidden }
        let length = headers["content-length"] ?? "0"
        guard headers["transfer-encoding"] == nil, length.utf8.allSatisfy({ (48...57).contains($0) }),
              let size = Int(length), post || size == 0 else { throw Failure.invalid }
        if post {
            guard headers["content-type"]?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "application/json",
                  size > 0 else { throw Failure.invalid }
        }
        guard size <= (fields[1] == "/pair" ? 2048 : maxBody) else { throw Failure.tooLarge }
        let received = bytes.count - split.upperBound
        guard received <= size else { throw Failure.invalid }
        guard received == size else { return nil }
        return PhoneRequest(method: fields[0], path: fields[1], headers: headers, body: Data(bytes[split.upperBound...]))
    }

    // Convert a single inclusive HTTP range to a bounded half-open file interval.
    static func interval(_ range: String?, size: Int64) -> Range<Int64>? {
        guard size > 0 else { return nil }
        guard let range else { return 0..<size }
        guard range.lowercased().hasPrefix("bytes=") else { return nil }
        let pieces = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.count == 2, pieces.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        if pieces[0].isEmpty {
            guard let count = Int64(pieces[1]), count > 0 else { return nil }
            return max(0, size - count)..<size
        }
        guard let first = Int64(pieces[0]), first < size else { return nil }
        if pieces[1].isEmpty { return first..<size }
        guard let last = Int64(pieces[1]), last >= first else { return nil }
        return first..<(min(last, size - 1) + 1)
    }
}

// All peer state is confined to the server queue, including socket callbacks.
private final class PhonePeer: @unchecked Sendable {
    let connection: NWConnection
    private let timeout: DispatchSourceTimer
    private var input = Data()
    private var closed = false
    private var headOnly = false
    let onClose: () -> Void

    init(_ connection: NWConnection, queue: DispatchQueue, onClose: @escaping () -> Void) {
        self.connection = connection
        self.onClose = onClose
        timeout = DispatchSource.makeTimerSource(queue: queue)
        timeout.setEventHandler { [weak self] in self?.close() }
        timeout.schedule(deadline: .now() + 15)
        timeout.resume()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func close(abort: Bool = true) {
        guard !closed else { return }
        closed = true
        timeout.cancel()
        if abort { connection.forceCancel() } else { connection.cancel() }
        onClose()
    }

    func receive(_ authority: String, dispatch: @escaping @Sendable (PhoneRequest, PhonePeer) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] bytes, _, complete, error in
            guard let self, !closed else { return }
            guard let bytes, !bytes.isEmpty, error == nil else { close(); return }
            input.append(bytes)
            do {
                if let request = try PhoneRequest.parse(input, authority: authority) {
                    input = Data()
                    headOnly = request.method == "HEAD"
                    timeout.schedule(deadline: .now() + 45)
                    dispatch(request, self)
                } else if complete { close() }
                else { receive(authority, dispatch: dispatch) }
            } catch PhoneRequest.Failure.forbidden { respond(403) }
            catch PhoneRequest.Failure.tooLarge { respond(413) }
            catch { respond(400) }
        }
    }

    private func header(_ status: Int, mime: String, length: Int64, extra: String) -> Data {
        let texts = [200:"OK", 206:"Partial Content", 400:"Bad Request", 401:"Unauthorized", 403:"Forbidden", 404:"Not Found",
                     409:"Conflict", 410:"Gone", 413:"Content Too Large", 416:"Range Not Satisfiable", 429:"Too Many Requests", 503:"Service Unavailable"]
        let policy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        let fields = [
            "HTTP/1.1 \(status) \(texts[status] ?? "Response")", "Content-Type: \(mime)", "Content-Length: \(length)",
            "Connection: close", "Cache-Control: private, no-store", "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff", "Cross-Origin-Resource-Policy: same-origin", "Content-Security-Policy: \(policy)"
        ]
        return Data((fields.joined(separator: "\r\n") + "\r\n" + extra + "\r\n").utf8)
    }

    func respond(_ status: Int, body: Data? = nil, mime: String = "application/json", extra: String = "") {
        guard !closed else { return }
        let data = body ?? Data("{\"ok\":false}".utf8)
        var response = header(status, mime: mime, length: Int64(data.count), extra: extra)
        if !headOnly { response.append(data) }
        connection.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.close(abort: false)
        })
    }

    func stream(_ movie: PhoneMovie, range: String?, head: Bool) {
        guard movie.unchanged else { respond(409); return }
        guard let interval = PhoneRequest.interval(range, size: movie.size) else {
            respond(416, extra: "Content-Range: bytes */\(movie.size)\r\n")
            return
        }
        var extra = "Accept-Ranges: bytes\r\n"
        if range != nil {
            extra += "Content-Range: bytes \(interval.lowerBound)-\(interval.upperBound-1)/\(movie.size)\r\n"
        }
        let data = header(range == nil ? 200 : 206, mime: movie.mime, length: interval.upperBound - interval.lowerBound, extra: extra)
        connection.send(content: data, contentContext: head ? .finalMessage : .defaultMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard let self, !closed else { return }
            if head || error != nil { close(abort: error != nil); return }
            sendChunk(movie, interval.lowerBound, interval.upperBound)
        })
    }

    private func sendChunk(_ movie: PhoneMovie, _ offset: Int64, _ end: Int64) {
        guard !closed, let chunk = movie.read(offset, until: end) else { close(); return }
        timeout.schedule(deadline: .now() + 30)
        let next = offset + Int64(chunk.count)
        connection.send(content: chunk, contentContext: next == end ? .finalMessage : .defaultMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard let self, !closed else { return }
            if error != nil || next == end { close(abort: error != nil) }
            else { sendChunk(movie, next, end) }
        })
    }
}

// Check the deadline at receipt even when the main window's timer is delayed.
// Requests without the QR secret cannot consume the owner's PIN attempts.
struct PhoneTicket {
    private var secret: String?
    private let pin: String
    private let deadline: ContinuousClock.Instant
    private var failures = 0

    init(token: String, pin: String, now: ContinuousClock.Instant = .now) {
        secret = token
        self.pin = pin
        deadline = now.advanced(by: .seconds(180))
    }

    mutating func consume(token: String, pin: String, now: ContinuousClock.Instant = .now) -> Int {
        guard failures < 5 else { return 429 }
        guard let secret, secret == token else { return 401 }
        guard now < deadline else { self.secret = nil; return 410 }
        guard pin == self.pin else {
            failures += 1
            if failures == 5 { self.secret = nil; return 429 }
            return 401
        }
        self.secret = nil
        return 200
    }
}

// The listener, ticket, clients and file reads share a private serial queue.
// Only the editor itself receives requests on the main actor.
private final class PhoneServer: @unchecked Sendable {
    let queue = DispatchQueue(label: "studio.weixun.review.phone", qos: .userInitiated)
    private let listener: NWListener
    private let network: PhoneNetwork
    private let host: String
    // Preview sessions start with no file. Never substitute the original
    // for a pending or failed transcode, including for range and HEAD requests.
    private var movie: PhoneMovie?
    private var ticket: PhoneTicket?
    private let locked: @MainActor () -> Void
    private var cookie: String?
    private var authority = ""
    private var startup: CheckedContinuation<String, Error>?
    private var stopped = false
    // Closing the session must also cut off queued TLS writes while a file
    // read is in flight. Do not block the editor waiting for a disk operation.
    private let gate = NSLock()
    private var accepting = true
    private var clients: [ObjectIdentifier: PhonePeer] = [:]
    private let handler: @MainActor (String, Data) async -> (Int, Data)
    private let paired: @MainActor () -> Void

    init(movie: URL?, token: String, identity: SecIdentity, pin: String, host: String, loopback: Bool,
         handler: @escaping @MainActor (String, Data) async -> (Int, Data),
         locked: @escaping @MainActor () -> Void, paired: @escaping @MainActor () -> Void) throws {
        network = try PhoneNetwork.select(loopback: loopback)
        let localName = host.hasSuffix(".local") && !loopback &&
            host.dropLast(6).range(of: #"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
        guard host == network.address || localName else { throw PhoneError("网络地址已改变，请重新开启手机审片") }
        guard token.utf8.count >= 24, pin.utf8.count == 6, pin.utf8.allSatisfy({ (48...57).contains($0) }),
              let identity = sec_identity_create(identity) else { throw PhoneError("无法初始化本次配对") }
        self.movie = try movie.map(PhoneMovie.init)
        self.ticket = PhoneTicket(token: token, pin: pin)
        self.locked = locked
        self.host = host
        self.handler = handler
        self.paired = paired
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_local_identity(options, identity)
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(network.ip), port: .any)
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
    }

    func bind() async throws -> String {
        try await withCheckedThrowingContinuation { pending in
            queue.async { [self] in
                guard !stopped else { pending.resume(throwing: CancellationError()); return }
                startup = pending
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self, !self.stopped else { return }
                    switch state {
                    case .ready:
                        guard let port = self.listener.port else { self.finish(); return }
                        self.authority = self.host + ":\(port.rawValue)"
                        self.startup?.resume(returning: "https://" + self.authority)
                        self.startup = nil
                    case .failed, .cancelled: self.finish()
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    guard let self else { connection.forceCancel(); return }
                    self.accept(connection)
                }
                listener.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                    if self?.startup != nil { self?.finish() }
                }
            }
        }
    }

    func publishPreview(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void,Error>) in
            queue.async { [self] in
                guard !stopped, movie == nil, gate.withLock({ accepting }) else {
                    reply.resume(throwing: CancellationError()); return
                }
                do {
                    movie = try PhoneMovie(url)
                    reply.resume()
                } catch { reply.resume(throwing:error) }
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, network.contains(connection.endpoint) else { connection.forceCancel(); return }
        let peer: PhonePeer? = gate.withLock {
            guard accepting, clients.count < 20 else { return nil }
            let id = ObjectIdentifier(connection)
            let peer = PhonePeer(connection, queue: queue) { [weak self] in
                self?.gate.withLock { self?.clients[id] = nil }
            }
            clients[id] = peer
            return peer
        }
        guard let peer else { connection.forceCancel(); return }
        peer.receive(authority) { [weak self] request, peer in self?.route(request, peer) }
    }

    func cancel() {
        let connections = gate.withLock {
            accepting = false
            return clients.values.map(\.connection)
        }
        listener.cancel()
        for c in connections { c.forceCancel() }
        queue.async { [self] in finish() }
    }

    private func finish() {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        ticket = nil
        cookie = nil
        let peers = gate.withLock { Array(clients.values) }
        for peer in peers { peer.close() }
        startup?.resume(throwing: PhoneError("无法开启手机审片，请检查局域网连接和系统权限"))
        startup = nil
    }

    private func route(_ r: PhoneRequest, _ peer: PhonePeer) {
        guard !stopped else { peer.close(); return }
        if r.method == "GET" {
            if r.path == "/drawing.js",let url = Bundle.main.url(forResource: "drawing", withExtension:"js"),let data = try? Data(contentsOf:url) {
                peer.respond(200, body:data, mime:"text/javascript; charset=utf-8")
                return
            }
            let resources = ["/": ("html", "text/html; charset=utf-8"), "/mobile.html": ("html", "text/html; charset=utf-8"),
                             "/mobile.css": ("css", "text/css; charset=utf-8"), "/mobile.js": ("js", "text/javascript; charset=utf-8")]
            if let (ext, type) = resources[r.path] {
                guard let url = Bundle.main.url(forResource: "mobile", withExtension: ext),
                      let data = try? Data(contentsOf: url) else { peer.respond(404); return }
                peer.respond(200, body: data, mime: type)
                return
            }
        }
        if r.method == "POST", r.path == "/pair" {
            struct Pair: Decodable { let token, pin: String }
            guard let pair = try? JSONDecoder().decode(Pair.self, from: r.body),
                  let code = ticket?.consume(token: pair.token, pin: pair.pin) else { peer.respond(401); return }
            if code == 429 {
                ticket = nil
                queue.asyncAfter(deadline: .now() + 0.5) { [locked] in Task { @MainActor in locked() } }
            }
            guard code == 200 else { peer.respond(code); return }
            ticket = nil
            let id = "__Host-ReviewPhone=" + UUID().uuidString + UUID().uuidString
            cookie = id
            // Publish the paired state before Safari can issue its first state request.
            Task { @MainActor [paired, queue] in
                paired()
                queue.async {
                    peer.respond(200, body: Data("{\"ok\":true}".utf8),
                                 extra: "Set-Cookie: \(id); Path=/; Secure; HttpOnly; SameSite=Strict\r\n")
                }
            }
            return
        }

        guard let cookie, r.headers["cookie"]?.split(separator: ";").contains(where: {
            $0.trimmingCharacters(in: .whitespaces) == cookie
        }) == true else { peer.respond(401); return }
        switch (r.method, r.path) {
        case ("GET", "/movie"), ("HEAD", "/movie"):
            guard let movie else { peer.respond(503); return }
            peer.stream(movie, range: r.headers["range"], head: r.method == "HEAD")
        case ("GET", "/state"), ("POST", "/action"):
            if let movie, !movie.unchanged { peer.respond(409); return }
            if r.method == "POST", (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] == nil {
                peer.respond(400)
                return
            }
            Task { @MainActor [weak peer, handler, queue] in
                guard let peer else { return }
                let (status, data) = await handler(r.path, r.body)
                queue.async { peer.respond(status, body: data) }
            }
        default: peer.respond(404)
        }
    }
}

@MainActor final class PhoneLAN {
    private var server: PhoneServer?
    private var generation = UUID()

    static func localAddress(loopback: Bool) throws -> String {
        try PhoneNetwork.select(loopback: loopback).address
    }

    func start(movie: URL?, token: String, identity: SecIdentity, pin: String, host: String, loopback: Bool,
               handler: @escaping @MainActor (String, Data) async -> (Int, Data),
               locked: @escaping @MainActor () -> Void,
               paired: @escaping @MainActor () -> Void) async throws -> String {
        stop()
        let id = generation
        let next = try PhoneServer(movie: movie, token: token, identity: identity, pin: pin, host: host, loopback: loopback,
                                   handler: { [weak self] path, body in
            guard self?.generation == id else { return (401, Data()) }
            return await handler(path, body)
        }, locked: { [weak self] in
            if self?.generation == id { locked() }
        }, paired: { [weak self] in
            if self?.generation == id { paired() }
        })
        server = next
        do {
            let url = try await next.bind()
            guard generation == id else { throw CancellationError() }
            return url
        } catch {
            if generation == id { stop() }
            throw error
        }
    }

    func publishPreview(_ url: URL) async throws {
        guard let server else { throw CancellationError() }
        try await server.publishPreview(url)
        guard self.server === server else { throw CancellationError() }
    }

    func stop() {
        generation = UUID()
        server?.cancel()
        server = nil
    }

    deinit { server?.cancel() }
}
