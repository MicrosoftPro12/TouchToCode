import Foundation
import Network

/// A tiny HTTP/1.1 server for collectors. One request per connection.
///   POST /v1/report  → 204, body handed to `onReport`
///   GET  /v1/health  → 200 {"ok":true,"app":"TouchToCode","v":1}
///   POST /v1/ask     → held open until `onAsk` answers (long poll), then 200 with its JSON
/// Binds to loopback only unless told otherwise. Bodies over 64 KB are rejected.
public final class HTTPServer {
    public struct Config {
        public var host: String = "127.0.0.1"
        public var port: UInt16 = 47800
        /// When set, requests must carry `X-TTC-Token: <token>`.
        public var token: String?
        public var maxBody = 64 * 1024
        public init() {}
    }

    public enum State: Equatable { case starting, ready(UInt16), failed(String) }

    private let config: Config
    private let queue = DispatchQueue(label: "touchtocode.http")
    private var listener: NWListener?
    public var onReport: ((Data) -> Void)?
    /// Backs `GET /v1/state` (used by `ttc doctor` and tests). Called on the server queue.
    public var stateProvider: (() -> Data)?
    /// A permission ask arrived. Call `respond` once with the JSON body to send back. Called on
    /// the server queue; `respond` may be called from any thread.
    public var onAsk: ((_ body: Data, _ id: String, _ respond: @escaping (String) -> Void) -> Void)?
    /// The hook stopped waiting (its connection closed) before an answer was sent.
    public var onAskGone: ((_ id: String) -> Void)?
    /// Development only (set when TTC_DEBUG is on): answers the current ask via
    /// `POST /v1/debug/answer/<allow|deny|terminal>`.
    public var debugAnswer: ((String) -> Bool)?
    /// Longest a held ask may stay open.
    public var maxAskWait: TimeInterval = 125
    public var onStateChange: ((State) -> Void)?

    public init(config: Config = Config()) {
        self.config = config
    }

    public func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(config.host),
                                                 port: NWEndpoint.Port(rawValue: config.port) ?? 47800)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.onStateChange?(.ready(listener.port?.rawValue ?? self.config.port))
            case .failed(let err): self.onStateChange?(.failed(err.localizedDescription))
            case .waiting(let err): self.onStateChange?(.failed(err.localizedDescription))
            default: break
            }
        }
        onStateChange?(.starting)
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: Connection handling

    private final class ConnState {
        var longPoll = false
        var answered = false
        var askID: String?
    }

    private var states: [ObjectIdentifier: ConnState] = [:]

    private func handle(_ conn: NWConnection) {
        let state = ConnState()
        let id = ObjectIdentifier(conn)
        states[id] = state
        conn.stateUpdateHandler = { [weak self] st in
            switch st {
            case .cancelled, .failed:
                guard let self else { return }
                if let ask = state.askID, !state.answered {
                    state.answered = true
                    self.onAskGone?(ask)
                }
                self.states[id] = nil
            default: break
            }
        }
        conn.start(queue: queue)
        // Give up on slow or idle clients; a held ask gets longer.
        queue.asyncAfter(deadline: .now() + 5) { [weak conn] in
            if !state.longPoll { conn?.cancel() }
        }
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if error != nil { conn.cancel(); return }

            switch Self.parse(buf, maxBody: self.config.maxBody) {
            case .incomplete:
                if done { conn.cancel() } else { self.receive(conn, buffer: buf) }
            case .tooLarge:
                self.respond(conn, status: "413 Payload Too Large")
            case .bad:
                self.respond(conn, status: "400 Bad Request")
            case .request(let req):
                self.route(req, conn)
            }
        }
    }

    private func route(_ req: Request, _ conn: NWConnection) {
        if let token = config.token, req.headers["x-ttc-token"] != token {
            respond(conn, status: "401 Unauthorized")
            return
        }
        switch (req.method, req.path) {
        case ("POST", "/v1/report"):
            respond(conn, status: "204 No Content")
            onReport?(req.body)
        case ("GET", "/v1/health"):
            respond(conn, status: "200 OK", body: #"{"ok":true,"app":"TouchToCode","v":1}"#)
        case ("POST", "/v1/ask"):
            guard let onAsk else { respond(conn, status: "404 Not Found"); return }
            let state = states[ObjectIdentifier(conn)]
            let askID = UUID().uuidString
            state?.longPoll = true
            state?.askID = askID
            queue.asyncAfter(deadline: .now() + maxAskWait) { [weak conn] in conn?.cancel() }
            watchForClose(conn)
            onAsk(req.body, askID) { [weak self] json in
                self?.queue.async {
                    guard let self, let state, !state.answered else { return }
                    state.answered = true
                    self.respond(conn, status: "200 OK", body: json)
                }
            }
        case ("POST", let path) where path.hasPrefix("/v1/debug/answer/") && debugAnswer != nil:
            let ok = debugAnswer?(String(path.dropFirst("/v1/debug/answer/".count))) ?? false
            respond(conn, status: ok ? "204 No Content" : "404 Not Found")
        case ("GET", "/v1/state"):
            let body = stateProvider.map { String(decoding: $0(), as: UTF8.self) } ?? "{}"
            respond(conn, status: "200 OK", body: body)
        default:
            respond(conn, status: "404 Not Found")
        }
    }

    /// Keeps a read open on a held ask so a client that gives up (closes) is noticed at once.
    private func watchForClose(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            if done || error != nil { conn.cancel() } else { self?.watchForClose(conn) }
        }
    }

    private func respond(_ conn: NWConnection, status: String, body: String = "") {
        var head = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        conn.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in conn.cancel() })
    }

    // MARK: Parsing (internal for tests)

    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    enum ParseResult {
        case incomplete, tooLarge, bad
        case request(Request)
    }

    static func parse(_ buf: Data, maxBody: Int) -> ParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let headEnd = buf.range(of: separator) else {
            return buf.count > 16 * 1024 ? .bad : .incomplete
        }
        guard let head = String(data: buf[buf.startIndex..<headEnd.lowerBound], encoding: .utf8) else { return .bad }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .bad }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .bad }
        guard length <= maxBody else { return .tooLarge }

        let bodyStart = headEnd.upperBound
        guard buf.count - (bodyStart - buf.startIndex) >= length else { return .incomplete }
        let body = buf[bodyStart..<(bodyStart + length)]
        let path = String(requestLine[1]).split(separator: "?").first.map(String.init) ?? "/"
        return .request(Request(method: String(requestLine[0]), path: path, headers: headers, body: Data(body)))
    }
}
