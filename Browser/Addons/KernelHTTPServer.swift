import Foundation
import Network

/// One request to a `kernel.http.serve` server, as the add-on's handler receives it.
struct KernelHTTPRequest: Sendable {
    var method: String
    var path: String
    var query: String
    var headers: [String: String]
    var body: Data

    var json: AnyJSON {
        [
            "method": .string(method),
            "path": .string(path),
            "query": .string(query),
            "headers": .object(headers.mapValues(AnyJSON.string)),
            "body": .string(String(decoding: body, as: UTF8.self)),
        ]
    }
}

struct KernelHTTPResponse: Sendable {
    var status: Int
    var headers: [String: String]
    var body: Data

    static func text(_ status: Int, _ text: String) -> KernelHTTPResponse {
        KernelHTTPResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data(text.utf8))
    }

    /// Reads `{ status, headers, body }` from an add-on handler (the JS side has already made `body` a string).
    init(json: AnyJSON) {
        let rawStatus = Int(json["status"]?.number ?? 200)
        status = (100...599).contains(rawStatus) ? rawStatus : 500
        var headers: [String: String] = [:]
        for (name, value) in json["headers"]?.object ?? [:] {
            if let text = value.string ?? value.number.map({ String(Int($0)) }) {
                headers[name] = text
            }
        }
        self.headers = headers
        body = Data((json["body"]?.string ?? "").utf8)
    }

    init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// The HTTP/1.1 server behind `kernel.http.serve`: bound to the loopback interface only, one request
/// per connection, `Content-Length` bodies up to 8 MB. Authentication and routing are the add-on's job.
final class KernelHTTPServer: @unchecked Sendable {
    enum State: Sendable {
        case ready
        case failed(String)
    }

    typealias Handler = @Sendable (KernelHTTPRequest) async -> KernelHTTPResponse

    private static let maxBodySize = 8 * 1024 * 1024
    private static let maxHeaderSize = 64 * 1024

    let port: UInt16
    private let handler: Handler
    private let onState: @Sendable (State) -> Void
    private let queue = DispatchQueue(label: "com.aria.browser.kernel-http", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?

    init(port: UInt16, handler: @escaping Handler, onState: @escaping @Sendable (State) -> Void) {
        self.port = port
        self.handler = handler
        self.onState = onState
    }

    func start() {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onState(.failed("Port \(port) isn't valid."))
            return
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            let port = self.port
            let onState = self.onState
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: onState(.ready)
                case .failed(let error): onState(.failed(Self.describe(error, port: port)))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            lock.lock()
            self.listener = listener
            lock.unlock()
            listener.start(queue: queue)
        } catch {
            onState(.failed(Self.describe(error, port: port)))
        }
    }

    func stop() {
        lock.lock()
        let listener = self.listener
        self.listener = nil
        lock.unlock()
        listener?.cancel()
    }

    private static func describe(_ error: Error, port: UInt16) -> String {
        if case NWError.posix(let code) = error, code == .EADDRINUSE {
            return "Port \(port) is already in use."
        }
        return error.localizedDescription
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch Self.parse(buffer) {
            case .complete(let request):
                let handler = self.handler
                Task.detached {
                    let response = await handler(request)
                    Self.send(response, on: connection)
                }
            case .invalid(let status, let message):
                Self.send(.text(status, message), on: connection)
            case .incomplete:
                if error != nil || isComplete {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private static func send(_ response: KernelHTTPResponse, on connection: NWConnection) {
        var head = "HTTP/1.1 \(response.status) \(reason(response.status))\r\n"
        var headers = response.headers.filter { name, _ in
            !["content-length", "connection", "transfer-encoding"].contains(name.lowercased())
        }
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            let clean = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            head += "\(name): \(clean)\r\n"
        }
        head += "\r\n"
        var payload = Data(head.utf8)
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: Parsing

    private enum ParseResult {
        case incomplete
        case complete(KernelHTTPRequest)
        case invalid(Int, String)
    }

    private static func parse(_ buffer: Data) -> ParseResult {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > maxHeaderSize ? .invalid(431, "Headers too large") : .incomplete
        }
        guard let headText = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid(400, "Bad request")
        }
        var lines = headText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid(400, "Bad request") }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return .invalid(411, "Send a Content-Length")
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .invalid(400, "Bad Content-Length") }
        guard length <= maxBodySize else { return .invalid(413, "Request too large") }

        let bodyStart = headerEnd.upperBound
        guard buffer.count - bodyStart >= length else { return .incomplete }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + length))

        let target = String(requestLine[1])
        let path: String
        let query: String
        if let mark = target.firstIndex(of: "?") {
            path = String(target[..<mark])
            query = String(target[target.index(after: mark)...])
        } else {
            path = target
            query = ""
        }
        return .complete(KernelHTTPRequest(
            method: String(requestLine[0]).uppercased(),
            path: path,
            query: query,
            headers: headers,
            body: body
        ))
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 413: "Payload Too Large"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        case 504: "Gateway Timeout"
        default: "Status"
        }
    }
}
