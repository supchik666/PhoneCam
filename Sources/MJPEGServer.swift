import Foundation
import Network

/// Serves http://<phone>:8080/video?pin=<pin> as multipart MJPEG.
final class MJPEGServer {
    private final class Client {
        let connection: NWConnection
        var streaming = false
        var busy = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    var onStatus: ((String) -> Void)?
    private let pin: String
    private let queue = DispatchQueue(label: "mjpeg.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]

    init(pin: String) { self.pin = pin }

    var hasClients: Bool { queue.sync { clients.values.contains { $0.streaming } } }

    func start() {
        queue.async {
            guard self.listener == nil else { return }
            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                let listener = try NWListener(using: parameters, on: 8080)
                listener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: self?.report()
                    case .failed(let error):
                        self?.onStatus?("Server error: \(error.localizedDescription)")
                        self?.listener = nil
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                self.listener = listener
                listener.start(queue: self.queue)
            } catch {
                self.onStatus?("Server error: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.clients.values.forEach { $0.connection.cancel() }
            self.clients.removeAll()
        }
    }

    /// Clients still sending the previous frame skip this one, which keeps latency low.
    func send(_ jpeg: Data) {
        queue.async {
            var packet = Data("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
            packet.append(jpeg)
            packet.append(Data("\r\n".utf8))
            for client in self.clients.values where client.streaming && !client.busy {
                client.busy = true
                client.connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                    client.busy = false
                    if error != nil { self?.drop(client) }
                })
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard clients.count < 4 else { connection.cancel(); return }
        let client = Client(connection)
        clients[ObjectIdentifier(client)] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.drop(client)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(client, Data())
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            if !client.streaming { self?.drop(client) }
        }
    }

    private func receive(_ client: Client, _ buffer: Data) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if error != nil || done || buffer.count > 8192 {
                self.drop(client)
            } else if buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
                self.receive(client, buffer)
            } else {
                self.respond(client, String(decoding: buffer, as: UTF8.self))
            }
        }
    }

    private func respond(_ client: Client, _ request: String) {
        let line = request.components(separatedBy: "\r\n")[0]
        guard line.hasPrefix("GET /video?pin=\(pin) ") else {
            let reply = Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            client.connection.send(content: reply, completion: .contentProcessed { [weak self] _ in self?.drop(client) })
            return
        }
        let header = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        client.connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in })
        client.streaming = true
        watchForClose(client)
        report()
    }

    private func watchForClose(_ client: Client) {
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            if done || error != nil { self?.drop(client) } else { self?.watchForClose(client) }
        }
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        client.connection.cancel()
        report()
    }

    private func report() {
        let count = clients.values.filter { $0.streaming }.count
        onStatus?(count == 0 ? "Ready, waiting for computer" : "Streaming")
    }
}
