//
//  MochiLocalServer.swift
//  MochiLoad
//
//  A tiny web server inside MochiLoad that hands one signed .ipa to iPhone's own installer
//  (the same way Feather installs apps with a paid certificate). Plain HTTP, GET/HEAD, Range support,
//  streams the file in chunks. Lives only while an install is running.
//

import Foundation
import Network

private final class MochiListenerOutcome: @unchecked Sendable
{
    var error: Error?
}

final class MochiLocalServer: @unchecked Sendable
{
    struct State
    {
        var payloadRequested = false
        var bytesSent: Int64 = 0
        var payloadFinished = false
        var lastActivity = Date()
        var failure: String?
    }

    let fileURL: URL
    let fileSize: Int64
    let token: String
    private(set) var port: UInt16 = 0

    private let queue = DispatchQueue(label: "MochiLocalServer")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let lock = NSLock()
    private var _state = State()
    private let images: [String: Data]

    var state: State {
        self.lock.lock(); defer { self.lock.unlock() }
        return self._state
    }

    var payloadPath: String { "/\(self.token).ipa" }

    init(fileURL: URL, images: [String: Data] = [:]) throws
    {
        self.fileURL = fileURL
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        self.fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        self.token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        self.images = images
    }

    /// Starts listening on a free port between 4000 and 8999.
    func start() throws
    {
        var lastError: Error?
        for _ in 0 ..< 12
        {
            let candidate = UInt16.random(in: 4000 ... 8999)
            guard let port = NWEndpoint.Port(rawValue: candidate) else { continue }
            do
            {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                let listener = try NWListener(using: parameters, on: port)
                let outcome = MochiListenerOutcome()
                let ready = DispatchSemaphore(value: 0)
                listener.stateUpdateHandler = { state in
                    switch state
                    {
                    case .ready: ready.signal()
                    case .failed(let error): outcome.error = error; ready.signal()
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                listener.start(queue: self.queue)
                if ready.wait(timeout: .now() + 3) == .timedOut, outcome.error == nil { outcome.error = URLError(.timedOut) }
                if let startError = outcome.error
                {
                    listener.cancel()
                    lastError = startError
                    continue
                }
                self.listener = listener
                self.port = candidate
                debugLog("[MochiLocalServer] Listening on port \(candidate) for \(self.fileURL.lastPathComponent) (\(self.fileSize) bytes)")
                return
            }
            catch
            {
                lastError = error
            }
        }
        throw lastError ?? URLError(.cannotConnectToHost)
    }

    func stop()
    {
        self.queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.connections.values.forEach { $0.cancel() }
            self.connections.removeAll()
        }
    }

    // MARK: - Connections

    private func update(_ change: (inout State) -> Void)
    {
        self.lock.lock()
        change(&self._state)
        self._state.lastActivity = Date()
        self.lock.unlock()
    }

    private func accept(_ connection: NWConnection)
    {
        let id = ObjectIdentifier(connection)
        self.connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state
            {
            case .failed, .cancelled: self?.queue.async { self?.connections[id] = nil }
            default: break
            }
        }
        connection.start(queue: self.queue)
        self.readRequest(on: connection, buffer: Data())
    }

    private func readRequest(on connection: NWConnection, buffer: Data)
    {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }

            if let end = buffer.range(of: Data("\r\n\r\n".utf8))
            {
                let head = String(decoding: buffer[buffer.startIndex ..< end.lowerBound], as: UTF8.self)
                self.respond(to: head, on: connection)
            }
            else if error != nil || isComplete || buffer.count > 32 * 1024
            {
                connection.cancel()
            }
            else
            {
                self.readRequest(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection)
    {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return self.sendSimple(400, on: connection) }
        let method = String(parts[0]).uppercased()
        var path = String(parts[1])
        if let query = path.firstIndex(of: "?") { path = String(path[..<query]) }

        var headers: [String: String] = [:]
        for line in lines.dropFirst()
        {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        debugLog("[MochiLocalServer] \(method) \(path) range=\(headers["range"] ?? "-") from \(headers["user-agent"] ?? "?")")

        guard method == "GET" || method == "HEAD" else { return self.sendSimple(405, on: connection) }

        if let image = self.images[path]
        {
            return self.send(status: 200, headers: ["Content-Type": "image/png", "Content-Length": "\(image.count)"],
                             body: method == "HEAD" ? nil : image, on: connection)
        }

        guard path == self.payloadPath else { return self.sendSimple(404, on: connection) }
        self.update { $0.payloadRequested = true }

        // Range: bytes=start-end
        var start: Int64 = 0
        var end: Int64 = self.fileSize - 1
        var isPartial = false
        if let range = headers["range"], range.hasPrefix("bytes=")
        {
            let spec = range.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map { String($0) }
            if bounds.count == 2
            {
                if bounds[0].isEmpty, let suffix = Int64(bounds[1]) { start = max(0, self.fileSize - suffix) }
                else
                {
                    start = Int64(bounds[0]) ?? 0
                    if let last = Int64(bounds[1]) { end = min(last, self.fileSize - 1) }
                }
                isPartial = true
            }
        }
        guard start <= end, start < self.fileSize else
        {
            return self.send(status: 416, headers: ["Content-Range": "bytes */\(self.fileSize)", "Content-Length": "0"], body: nil, on: connection)
        }

        let length = end - start + 1
        var responseHeaders = [
            "Content-Type": "application/octet-stream",
            "Content-Length": "\(length)",
            "Accept-Ranges": "bytes",
        ]
        if isPartial { responseHeaders["Content-Range"] = "bytes \(start)-\(end)/\(self.fileSize)" }

        if method == "HEAD"
        {
            return self.send(status: isPartial ? 206 : 200, headers: responseHeaders, body: nil, on: connection)
        }

        guard let handle = try? FileHandle(forReadingFrom: self.fileURL) else
        {
            self.update { $0.failure = "The app file disappeared." }
            return self.sendSimple(500, on: connection)
        }
        do { try handle.seek(toOffset: UInt64(start)) }
        catch
        {
            try? handle.close()
            return self.sendSimple(500, on: connection)
        }

        let head = self.headerData(status: isPartial ? 206 : 200, headers: responseHeaders)
        connection.send(content: head, completion: .contentProcessed { [weak self] error in
            guard let self else { try? handle.close(); return }
            if let error
            {
                try? handle.close()
                debugLog("[MochiLocalServer] Header send failed: \(error)")
                connection.cancel()
                return
            }
            self.stream(handle: handle, from: start, through: end, on: connection)
        })
    }

    private func stream(handle: FileHandle, from offset: Int64, through end: Int64, on connection: NWConnection)
    {
        let remaining = end - offset + 1
        guard remaining > 0 else
        {
            try? handle.close()
            if end >= self.fileSize - 1
            {
                self.update { $0.payloadFinished = true; $0.bytesSent = max($0.bytesSent, self.fileSize) }
                debugLog("[MochiLocalServer] Sent the whole app.")
            }
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }

        let chunkSize = Int(min(remaining, 512 * 1024))
        let chunk: Data
        do { chunk = try handle.read(upToCount: chunkSize) ?? Data() }
        catch
        {
            try? handle.close()
            connection.cancel()
            return
        }
        guard !chunk.isEmpty else
        {
            try? handle.close()
            connection.cancel()
            return
        }

        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { try? handle.close(); return }
            if let error
            {
                try? handle.close()
                debugLog("[MochiLocalServer] Stopped sending at \(offset): \(error)")
                connection.cancel()
                return
            }
            let next = offset + Int64(chunk.count)
            self.update { $0.bytesSent = max($0.bytesSent, next) }
            self.stream(handle: handle, from: next, through: end, on: connection)
        })
    }

    // MARK: - Responses

    private func headerData(status: Int, headers: [String: String]) -> Data
    {
        let reason: String = {
            switch status
            {
            case 200: return "OK"
            case 206: return "Partial Content"
            case 400: return "Bad Request"
            case 404: return "Not Found"
            case 405: return "Method Not Allowed"
            case 416: return "Range Not Satisfiable"
            default: return "Internal Server Error"
            }
        }()
        var text = "HTTP/1.1 \(status) \(reason)\r\n"
        var all = headers
        all["Connection"] = "close"
        all["Cache-Control"] = "no-store"
        for (key, value) in all { text += "\(key): \(value)\r\n" }
        text += "\r\n"
        return Data(text.utf8)
    }

    private func send(status: Int, headers: [String: String], body: Data?, on connection: NWConnection)
    {
        var data = self.headerData(status: status, headers: headers)
        if let body { data.append(body) }
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func sendSimple(_ status: Int, on connection: NWConnection)
    {
        self.send(status: status, headers: ["Content-Length": "0"], body: nil, on: connection)
    }
}
