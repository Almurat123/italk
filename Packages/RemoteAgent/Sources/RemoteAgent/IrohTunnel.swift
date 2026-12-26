import Foundation
import Network
import IrohLib

/// Iroh transports the original paired HTTPS bytes, not arbitrary destinations.
/// The remote endpoint key comes only from a pinned and signed status response.
final class IrohTunnel: @unchecked Sendable {
    private final class Ready: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<UInt16, Error>?
        init(_ c: CheckedContinuation<UInt16, Error>) { self.c = c }
        func finish(_ result: Result<UInt16, Error>) { let old=lock.withLock{let x=c;c=nil;return x};old?.resume(with:result) }
    }
    private static let alpn=Data("italk-paired-tls/1".utf8)
    private static let domain=Data("italk-iroh-phone-v1\n".utf8)
    let route: IrohRoute
    private let identity: PhoneIdentity
    private let node: IrohLib.Endpoint
    private let target: EndpointAddr
    private let listener: NWListener
    private let queue=DispatchQueue(label:"italk.remote.iroh")
    private let lock=NSLock()
    private var sockets:[UUID:NWConnection]=[:]
    private var connections:[UUID:IrohLib.Connection]=[:]
    private var workers:[UUID:Task<Void,Never>]=[:]
    private var closed=false
    private var port:UInt16=0
    var endpoint:String{"127.0.0.1:\(port)"}

    static func validated(_ route:IrohRoute?) -> IrohRoute? {
        guard var r=route,let id=Data(base64URL:r.id),id.count==32, (try? EndpointId.fromBytes(bytes:id)) != nil else{return nil}
        r.addresses=Array(r.addresses.prefix(16)).filter{ raw in
            guard raw.count<=100,let c=URLComponents(string:"https://"+raw),let h=c.host,let p=c.port,(1...65535).contains(p),c.user==nil,c.password==nil,c.path.isEmpty,c.query==nil,c.fragment==nil else{return false}
            if h.hasPrefix("["),h.hasSuffix("]"){let ip=String(h.dropFirst().dropLast());return !ip.contains("%") && IPv6Address(ip) != nil}
            return IPv4Address(h) != nil
        }
        if let raw=r.relayUrl {
            guard r.publicNetwork,let c=URLComponents(string:raw),c.scheme=="https",let h=c.host?.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:".")),h.hasSuffix(".relay.n0.iroh.link"),c.user==nil,c.password==nil,c.query==nil,c.fragment==nil,(c.path.isEmpty||c.path=="/"),c.port==nil||c.port==443 else{r.relayUrl=nil;return r.publicNetwork || !r.addresses.isEmpty ? r:nil}
        }
        return r.publicNetwork || !r.addresses.isEmpty ? r:nil
    }
    private init(route:IrohRoute,identity:PhoneIdentity,node:IrohLib.Endpoint,target:EndpointAddr) throws {
        self.route=route;self.identity=identity;self.node=node;self.target=target
        let params=NWParameters.tcp;params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener=try NWListener(using:params)
    }
    static func open(route:IrohRoute,identity:PhoneIdentity) async throws -> IrohTunnel {
        guard let r=validated(route),let bytes=Data(base64URL:r.id) else{throw RemoteError.unreachable}
        let id=try EndpointId.fromBytes(bytes:bytes),b=EndpointBuilder()
        if r.publicNetwork{b.applyN0()}else{b.applyMinimal()}
        let ep=try await b.bind()
        do{
            let t=try IrohTunnel(route:r,identity:identity,node:ep,target:EndpointAddr(id:id,relayUrl:r.relayUrl,addresses:r.addresses))
            do{
                t.port=try await withTaskCancellationHandler(operation:{try await withCheckedThrowingContinuation{c in
                    let ready=Ready(c)
                    t.listener.stateUpdateHandler={ [weak t] state in
                        switch state {
                        case .ready:if let p=t?.listener.port?.rawValue{ready.finish(.success(p))}else{ready.finish(.failure(RemoteError.unreachable))}
                        case .failed(let e):ready.finish(.failure(e))
                        case .cancelled:ready.finish(.failure(CancellationError()))
                        default:break
                        }
                    }
                    t.listener.newConnectionHandler={ [weak t] socket in if let t{t.accept(socket)}else{socket.cancel()} }
                    t.listener.start(queue:t.queue)
                }},onCancel:{t.close()})
                return t
            }catch{t.close();throw error}
        }catch{try? await ep.close();throw error}
    }
    private func accept(_ socket:NWConnection){
        let id=UUID()
        guard lock.withLock({if closed||sockets.count>=8{return false};sockets[id]=socket;return true}) else{socket.cancel();return}
        socket.start(queue:queue)
        let worker=Task{[self] in
            defer{finish(id)}
            let watchdog=Task{[weak self] in
                try? await Task.sleep(for:.seconds(10));if !Task.isCancelled{self?.finish(id)}
            }
            defer{watchdog.cancel()}
            do{
                let conn=try await node.connect(addr:target,alpn:Self.alpn)
                guard lock.withLock({if closed||sockets[id]==nil{return false};connections[id]=conn;return true})else{try? conn.close(errorCode:0,reason:Data());return}
                guard conn.remoteId().toBytes()==target.id().toBytes() else{return}
                let stream=try await conn.openBi(),send=stream.send(),recv=stream.recv()
                try await send.writeAll(buf:Data([1]))
                let nonce=try await recv.readExact(size:32)
                let proof=try identity.sign(Self.domain+nonce+target.id().toBytes()+node.id().toBytes())
                try await send.writeAll(buf:identity.publicKey+proof)
                guard try await recv.readExact(size:1)==Data([1]) else{return}
                watchdog.cancel()
                await withTaskGroup(of:Void.self){group in
                    group.addTask{do{while !Task.isCancelled{let (data,eof)=try await Self.read(socket);if let data,!data.isEmpty{try await send.writeAll(buf:data)};if eof{try await send.finish();break}}}catch{}}
                    group.addTask{do{while !Task.isCancelled{let data=try await recv.read(sizeLimit:32768);if data.isEmpty{break};try await Self.write(data,socket)}}catch{}}
                    _=await group.next();socket.cancel();try? conn.close(errorCode:0,reason:Data());group.cancelAll()
                }
            }catch{}
        }
        let retained=lock.withLock{if closed||sockets[id]==nil{return false};workers[id]=worker;return true}
        if !retained{worker.cancel()}
    }
    private static func read(_ c:NWConnection) async throws ->(Data?,Bool){try await withCheckedThrowingContinuation{continuation in c.receive(minimumIncompleteLength:1,maximumLength:32768){data,_,eof,error in if let error{continuation.resume(throwing:error)}else{continuation.resume(returning:(data,eof))}}}}
    private static func write(_ data:Data,_ c:NWConnection) async throws {try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<Void,Error>) in c.send(content:data,completion:.contentProcessed{error in if let error{continuation.resume(throwing:error)}else{continuation.resume()}})}}
    private func finish(_ id:UUID){let all=lock.withLock{(sockets.removeValue(forKey:id),connections.removeValue(forKey:id),workers.removeValue(forKey:id))};all.0?.cancel();try? all.1?.close(errorCode:0,reason:Data());all.2?.cancel()}
    func close(){let all=lock.withLock{()->[UUID] in if closed{return []};closed=true;return Array(sockets.keys)};listener.cancel();all.forEach{finish($0)};let ep=node;Task{try? await ep.close()}}
    // IT-1222-HANDOFF (Client.swift). Active workers own their accepted sockets.
    func retire() { listener.cancel() }
    deinit{close()}
}
