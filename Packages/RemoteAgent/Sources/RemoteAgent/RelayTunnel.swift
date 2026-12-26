import Foundation
import Network
import CryptoKit

/// Local TCP forwarding into an authenticated WSS relay. The bytes are the
/// original paired TLS connection; no HTTP body, API credential, or TLS key
/// is handed to the relay. Only bind loopback. The paired PinnedSession still
/// authenticates the remote Mac certificate after the tunnel is established.
final class RelayTunnel: @unchecked Sendable {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private final class Ready: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?
        init(_ c: CheckedContinuation<UInt16, Error>) { continuation = c }
        func finish(_ result: Result<UInt16, Error>) {
            let c = lock.withLock { let old=continuation;continuation=nil;return old }
            c?.resume(with: result)
        }
    }
    let url: String
    private let listener: NWListener
    private let session: URLSession
    private let identity: PhoneIdentity
    private let route: String
    private let queue = DispatchQueue(label:"italk.remote.relay.loopback")
    private let lock = NSLock()
    private var connections: [UUID: NWConnection] = [:]
    private var sockets: [UUID: URLSessionWebSocketTask] = [:]
    private var closed = false
    private(set) var port: UInt16 = 0
    var endpoint: String { "127.0.0.1:\(port)" }

    static func validatedURL(_ raw: String?) -> String? {
        guard let raw,raw.count<=300,let c=URLComponents(string:raw),c.scheme=="https",let host=c.host,!host.isEmpty,
              c.user==nil,c.password==nil,c.query==nil,c.fragment==nil,(c.path.isEmpty||c.path=="/"),(1...65535).contains(c.port ?? 443) else{return nil}
        var normalized=c;normalized.path="";return normalized.string
    }
    private init(url: String, record: AgentRecord, identity: PhoneIdentity) throws {
        self.url=url;self.identity=identity
        route=SHA256.hash(data:record.publicKey).map{String(format:"%02x",$0)}.joined()
        let parameters=NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener=try NWListener(using:parameters)
        let config=URLSessionConfiguration.ephemeral
        config.waitsForConnectivity=false;config.httpCookieStorage=nil;config.urlCache=nil;config.httpShouldSetCookies=false
        config.timeoutIntervalForRequest=15;config.timeoutIntervalForResource=24*3600
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        session=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
    }
    static func open(url:String,record:AgentRecord,identity:PhoneIdentity) async throws -> RelayTunnel {
        guard let valid=validatedURL(url) else{throw RemoteError.malformedResponse}
        let tunnel=try RelayTunnel(url:valid,record:record,identity:identity)
        do {
            let port: UInt16 = try await withTaskCancellationHandler(operation:{
                try await withCheckedThrowingContinuation { continuation in
                    let ready=Ready(continuation)
                    tunnel.listener.stateUpdateHandler={ [weak tunnel] state in
                        switch state {
                        case .ready:
                            if let port=tunnel?.listener.port?.rawValue {ready.finish(.success(port))}else{ready.finish(.failure(RemoteError.unreachable))}
                        case .failed(let error):ready.finish(.failure(error))
                        case .cancelled:ready.finish(.failure(CancellationError()))
                        default:break
                        }
                    }
                    tunnel.listener.newConnectionHandler={ [weak tunnel] connection in
                        guard let tunnel else{connection.cancel();return};tunnel.accept(connection)
                    }
                    tunnel.listener.start(queue:tunnel.queue)
                }
            },onCancel:{tunnel.close()})
            tunnel.port=port;return tunnel
        }catch{tunnel.close();throw error}
    }
    private func accept(_ connection:NWConnection) {
        guard var c=URLComponents(string:url) else{connection.cancel();return}
        c.scheme="wss";c.path="/v1/relay/connect"
        guard let target=c.url else{connection.cancel();return}
        let id=UUID()
        let ws=session.webSocketTask(with:target);ws.maximumMessageSize=65536
        let accepted=lock.withLock { ()->Bool in
            guard !closed,connections.count<8 else{return false}
            connections[id]=connection;sockets[id]=ws;return true
        }
        guard accepted else{ws.cancel();connection.cancel();return}
        connection.start(queue:queue);ws.resume()
        Task { [self] in
            defer{finish(id)}
            do {
                let watchdog=Task { try? await Task.sleep(for:.seconds(10));if !Task.isCancelled{ws.cancel(with:.goingAway,reason:nil)} }
                do {try await handshake(ws)} catch{watchdog.cancel();throw error}
                watchdog.cancel()
                await withTaskGroup(of:Void.self) { group in
                    group.addTask { do {while !Task.isCancelled {let (data,eof)=try await Self.read(connection);if let data,!data.isEmpty{try await ws.send(.data(data))};if eof{break}}}catch{} }
                    group.addTask { do {while !Task.isCancelled {let message=try await ws.receive();guard case .data(let data)=message else{break};try await Self.write(data,connection)}}catch{} }
                    _ = await group.next();connection.cancel();ws.cancel(with:.goingAway,reason:nil);group.cancelAll()
                }
            }catch{}
        }
    }
    private func handshake(_ ws:URLSessionWebSocketTask) async throws {
        guard case .string(let challenge)=try await ws.receive(),challenge.utf8.count<=1024,
              let value=try JSONSerialization.jsonObject(with:Data(challenge.utf8)) as? [String:Any],value["type"] as? String=="challenge",
              let nonce=value["nonce"] as? String,nonce.range(of:"^[A-Za-z0-9_-]{43}$",options:.regularExpression) != nil else{throw RemoteError.unreachable}
        let key=identity.publicKey.base64URLString
        let signature=try identity.sign(Data("italk-relay-v1\nphone\n\(nonce)\n\(route)\n\(key)".utf8)).base64URLString
        let proof=try JSONSerialization.data(withJSONObject:["type":"connect","route":route,"key":key,"signature":signature])
        try await ws.send(.string(String(decoding:proof,as:UTF8.self)))
        guard case .string(let response)=try await ws.receive(),response.utf8.count<=1024,
              let result=try JSONSerialization.jsonObject(with:Data(response.utf8)) as? [String:Any],result["type"] as? String=="attached" else{throw RemoteError.unreachable}
    }
    private static func read(_ c:NWConnection) async throws -> (Data?,Bool) {
        try await withCheckedThrowingContinuation { continuation in c.receive(minimumIncompleteLength:1,maximumLength:65536){ data,_,eof,error in
            if let error{continuation.resume(throwing:error)}else{continuation.resume(returning:(data,eof))}
        }}
    }
    private static func write(_ data:Data,_ c:NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in c.send(content:data,completion:.contentProcessed{error in
            if let error{continuation.resume(throwing:error)}else{continuation.resume()}
        })}
    }
    private func finish(_ id:UUID){let pair=lock.withLock{(connections.removeValue(forKey:id),sockets.removeValue(forKey:id))};pair.0?.cancel();pair.1?.cancel(with:.goingAway,reason:nil)}
    func close(){let all=lock.withLock{closed=true;let result=(Array(connections.values),Array(sockets.values));connections.removeAll();sockets.removeAll();return result};listener.cancel();all.0.forEach{$0.cancel()};all.1.forEach{$0.cancel(with:.goingAway,reason:nil)};session.invalidateAndCancel()}
    // IT-1222-HANDOFF (Client.swift). Let in-flight replies drain.
    func retire() { listener.cancel() }
    deinit{close()}
}
