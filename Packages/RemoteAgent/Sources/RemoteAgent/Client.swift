import Foundation
import CryptoKit
import Network
import AgentRuntime

public struct PairingError: Error, Sendable, Equatable { public let failure: PairingFailure }

public enum RemotePairing {
    public enum Stage: Sendable, Equatable {
        case connecting
        /// The request reached the computer; the person has to allow this phone there. `phoneFingerprint` is what the computer shows.
        case awaitingApprovalOnComputer(phoneFingerprint: String)
    }

    /// Pairs with the computer that displayed `link`. Succeeds only if the computer proves it holds the key from the QR code.
    public static func pair(link: RemotePairingLink, identity: PhoneIdentity, phoneName: String, progress: @escaping @Sendable (Stage) -> Void = { _ in }) async throws -> AgentRecord {
        let transport = PinnedSession(pin: link.certificatePin)
        defer { transport.invalidate() }
        progress(.connecting)
        let nonce = Data((0..<12).map { _ in UInt8.random(in: 0...255) }).base64URLString
        let phoneKey = identity.publicKey.base64URLString
        let mac = HMAC<SHA256>.authenticationCode(for: Data("pair|\(link.pairingId)|\(phoneKey)|\(nonce)".utf8), using: SymmetricKey(data: Data(link.secret.utf8)))
        let body = try JSONSerialization.data(withJSONObject: ["pairingId": link.pairingId, "phonePublicKey": phoneKey, "phoneName": phoneName, "nonce": nonce, "proof": Data(mac).base64URLString])
        var sawMismatch = false
        for endpoint in link.endpoints {
            guard let helloURL = URL(string: "https://\(endpoint)/v1/hello") else { continue }
            var hello = URLRequest(url: helloURL); hello.timeoutInterval = 3
            do {
                let (_, response) = try await transport.session.data(for: hello)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
            } catch let error as URLError {
                if transport.takeMismatch() { sawMismatch = true; continue }
                if error.code == .cancelled { throw PairingError(failure: .cancelled) }
                continue
            } catch { continue }
            guard let url = URL(string: "https://\(endpoint)/v1/pair") else { continue }
            var request = URLRequest(url: url); request.httpMethod = "POST"; request.httpBody = body; request.timeoutInterval = 150
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            let waiting = Task { try? await Task.sleep(for: .seconds(1.5)); if !Task.isCancelled { progress(.awaitingApprovalOnComputer(phoneFingerprint: identity.fingerprint)) } }
            do {
                let (data, response) = try await transport.session.data(for: request)
                waiting.cancel()
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode != 200 {
                    let code = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error.code ?? "unknown"
                    switch (http.statusCode, code) {
                    case (410, _): throw PairingError(failure: .expired)
                    case (403, "rejected_by_computer"): throw PairingError(failure: .rejectedByComputer)
                    case (403, _), (400, _): throw PairingError(failure: .invalidCode)
                    case (429, _): throw PairingError(failure: .unreachable)
                    default: throw PairingError(failure: .protocolMismatch)
                    }
                }
                struct Reply: Decodable { var phoneId: String; var agentId: String; var signature: String }
                guard let reply = try? JSONDecoder().decode(Reply.self, from: data), let signature = Data(base64URL: reply.signature),
                      reply.agentId == link.agentId,
                      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: link.agentKey),
                      key.isValidSignature(signature, for: Data("italk-pairing-v1|\(link.pairingId)|\(phoneKey)|\(link.agentId)|\(nonce)".utf8)) else { throw PairingError(failure: .identityMismatch) }
                return AgentRecord(id: link.agentId, name: link.name, publicKey: link.agentKey, certificatePin: link.certificatePin, endpoints: link.endpoints, phoneId: reply.phoneId, pairedAt: Date())
            } catch let error as PairingError { waiting.cancel(); throw error }
            catch let error as URLError {
                waiting.cancel()
                if transport.takeMismatch() { sawMismatch = true; continue }
                if error.code == .cancelled { throw PairingError(failure: .cancelled) }
                continue
            } catch { waiting.cancel(); continue }
        }
        throw PairingError(failure: sawMismatch ? .identityMismatch : .unreachable)
    }
}

struct ErrorEnvelope: Decodable { struct Body: Decodable { var code: String; var detail: String? }; var error: Body }

/// A definite host-side argument rejection, before any action was submitted.
public struct RemoteToolArgumentError: Error, Sendable {
    public let detail: String
}

public enum RemoteConnectionStatus: Sendable, Equatable { case connected, reconnecting(attempt: Int) }

/// Talks to one paired computer. Every request after pairing is signed with the phone's key; the certificate is pinned.
public actor RemoteAgentClient {
    public nonisolated let record: AgentRecord
    private let identity: PhoneIdentity
    private let transport: PinnedSession
    private var preferred: String?
    private var endpoints: [String]
    private var preferPrivateNetwork=false
    private var cellularOnly=false
    private var networkGeneration: UInt64=0
    private var eventReaders: [UUID: URLSessionDataTask] = [:]
    private var lastFailedProbe: Date?
    private var relayURL: String?
    private var relayTunnel: RelayTunnel?
    private var irohRoute: IrohRoute?
    private var irohTunnel: IrohTunnel?
    private static let relayRoute = "italk-relay"
    private static let p2pRoute = "italk-iroh"
    private var clockOffsetMs: Double = 0
    private var clockSyncedAt: Date?

    public init(record: AgentRecord, identity: PhoneIdentity, cellularOnly: Bool = false) {
        self.cellularOnly = cellularOnly
        self.preferPrivateNetwork = cellularOnly
        self.record = record; self.identity = identity; self.transport = PinnedSession(pin: record.certificatePin); self.endpoints = record.endpoints; self.relayURL = RelayTunnel.validatedURL(record.relayURL); self.irohRoute=IrohTunnel.validated(record.irohRoute)
    }

    deinit { transport.invalidate(); relayTunnel?.close();irohTunnel?.close() }
    public nonisolated func invalidate() { transport.invalidate(); Task { await self.closeRelay();await self.closeIroh() } }
    private func closeRelay(){relayTunnel?.close();relayTunnel=nil}
    private func closeIroh(){irohTunnel?.close();irohTunnel=nil}

    // MARK: Requests

    public struct Hello: Decodable, Sendable { public struct Agent: Decodable, Sendable { public var id: String; public var name: String; public var version: String }; public var agent: Agent; public var time: Double }

    /// Unsigned reachability check; also learns the computer's clock so signatures are accepted even if the phone clock is a little off.
    public func hello() async throws -> Hello {
        if let failed=lastFailedProbe,Date().timeIntervalSince(failed)<3 {throw RemoteError.unreachable}
        let generation=networkGeneration
        let data:Data,http:HTTPURLResponse
        do {
            (data,http) = try await perform { base in
                // The local proxy can spend ten seconds establishing the remote hop.
                try self.plainRequest("GET", "/v1/hello", base: base, timeout: base.hasPrefix("127.0.0.1:") ? 12 : 6)
            }
        } catch RemoteError.unreachable {
            if generation == networkGeneration, preferred == nil { lastFailedProbe = Date() }
            throw RemoteError.unreachable
        }
        guard generation==networkGeneration else{throw RemoteError.unreachable}
        guard http.statusCode == 200, let hello = try? JSONDecoder().decode(Hello.self, from: data) else { throw try mapError(http, data) }
        guard hello.agent.id == record.id else { throw RemoteError.identityMismatch }
        clockOffsetMs = hello.time - Date().timeIntervalSince1970 * 1000; clockSyncedAt = Date()
        lastFailedProbe=nil
        return hello
    }

    public func pairedContent(domain: String, action: String, body: JSONValue) async throws -> Data {
        guard ["skills","history"].contains(domain), ["status","request","list","get","put"].contains(action) else { throw RemoteError.malformedResponse }
        return try await raw("POST", "/v1/paired-content/\(domain)/\(action)", body: JSONEncoder().encode(body), idempotencyKey: nil)
    }
    public func sharedProfile() async throws -> PairedProfileState { try await get("/v1/shared-profile") }
    public func sharedProfileIntent(wanted: Bool, historyWanted: Bool, activate: Bool = false) async throws -> PairedProfileState {
        try await signed("POST", "/v1/shared-profile/intent", body: JSONEncoder().encode(["wanted": wanted, "historyWanted": historyWanted, "activate": activate]))
    }
    public func exchangeSharedProfile(_ exchange: PairedProfileExchange) async throws -> PairedProfileState {
        try await signed("POST", "/v1/shared-profile", body: JSONEncoder().encode(exchange))
    }
    /// Only a response received over the existing pinned, authenticated
    /// session can update routes. Never replace the paired identity/key.
    public func status() async throws -> AgentStatus {
        let generation = networkGeneration
        let status: AgentStatus = try await get("/v1/status")
        guard generation == networkGeneration else { throw RemoteError.unreachable }
        guard status.agent.id == record.id else { throw RemoteError.identityMismatch }
        if let info=status.connection {
            if let relay=info.relay {
                let nextRelay=RelayTunnel.validatedURL(relay.url)
                if nextRelay != relayURL {closeRelay();relayURL=nextRelay}
            }
            if let iroh=info.iroh {
                let next=IrohTunnel.validated(iroh.route)
                if !iroh.enabled {closeIroh();irohRoute=nil}
                else if let next {if irohRoute != next{irohRoute=next}}
            }
            let next=Self.validEndpoints(info.endpoints)
            if !next.isEmpty {
                endpoints=next
                if let preferred,preferred != Self.relayRoute,preferred != Self.p2pRoute,!endpoints.contains(preferred),Self.validEndpoints(["https://"+preferred]).count==1 { endpoints.append(preferred) }
            }
        }
        return status
    }
    public func currentEndpoints() -> [String] { endpoints }
    public func currentRoute() -> String? { preferred }
    public func currentRelayURL() -> String? { relayURL }
    public func currentIrohRoute() -> IrohRoute? {irohRoute}
    nonisolated public static func validEndpoints(_ advertised: [String]) -> [String] {
        var seen=Set<String>()
        return advertised.prefix(16).compactMap { raw in
            guard raw.count<=300,let c=URLComponents(string:raw),c.scheme=="https",let host=c.host,!host.isEmpty,
                  c.user==nil,c.password==nil,c.query==nil,c.fragment==nil,(c.path.isEmpty||c.path=="/"),
                  (1...65535).contains(c.port ?? 443) else{return nil}
            let authority: String
            if host.hasPrefix("["), host.hasSuffix("]") {
                let literal=String(host.dropFirst().dropLast())
                guard !literal.contains("%"),IPv6Address(literal) != nil else{return nil}
                authority=host
            } else {
                guard host.range(of:"^[A-Za-z0-9.-]+$",options:.regularExpression) != nil else{return nil}
                authority=host
            }
            let endpoint=authority+":"+String(c.port ?? 443)
            return seen.insert(endpoint.lowercased()).inserted ? endpoint:nil
        }
    }
    nonisolated public static func isPrivateNetworkRoute(_ endpoint:String)->Bool {
        guard let host=URLComponents(string:"https://"+endpoint)?.host else{return false}
        let parts=host.split(separator:".").compactMap{Int($0)}
        return parts.count==4 && parts.allSatisfy{(0...255).contains($0)} && parts[0]==100 && (64...127).contains(parts[1])
    }
    public func setPreferPrivateNetwork(_ value:Bool){if preferPrivateNetwork != value {preferred=nil};preferPrivateNetwork=value}
    public func setNetworkPreference(preferPrivateNetwork value:Bool,cellularOnly:Bool){if preferPrivateNetwork != value || self.cellularOnly != cellularOnly {networkDidChange(preferPrivateNetwork:value,cellularOnly:cellularOnly)}}
    public func networkDidChange(preferPrivateNetwork value: Bool, cellularOnly: Bool = false) {
        networkGeneration &+= 1
        preferred = nil
        clockSyncedAt = nil
        lastFailedProbe = nil
        preferPrivateNetwork = value
        self.cellularOnly = cellularOnly
        // Accepted streams retain their own tunnel until they finish. New calls
        // must bind a fresh endpoint on the new interface.
        // The only requests interrupted here are resumable GET subscriptions.
        for reader in eventReaders.values { reader.cancel() }
        eventReaders.removeAll()
        irohTunnel?.retire()
        relayTunnel?.retire()
        irohTunnel = nil
        relayTunnel = nil
    }
    /// Home LAN and loopback addresses are not valid off-LAN destinations.
    /// Do not remove explicitly configured CGNAT/private-overlay routes.
    nonisolated static func isLANOnlyRoute(_ endpoint:String)->Bool {
        guard let host=URLComponents(string:"https://"+endpoint)?.host?.lowercased() else{return true}
        if host=="localhost" || host.hasSuffix(".local") || host.hasSuffix(".local."){return true}
        if host.hasPrefix("[") {return !isGlobalIPv6Route(endpoint)}
        let p=host.split(separator:".").compactMap{Int($0)}
        guard p.count==4,p.allSatisfy({(0...255).contains($0)}) else{return false}
        return p[0]==0 || p[0]==10 || p[0]==127 || (p[0]==169 && p[1]==254) || (p[0]==172 && (16...31).contains(p[1])) || (p[0]==192 && p[1]==168) || (p[0]==198 && (18...19).contains(p[1]))
    }
    nonisolated static func isGlobalIPv6Route(_ endpoint:String)->Bool {
        guard let host=URLComponents(string:"https://"+endpoint)?.host,host.hasPrefix("["),host.hasSuffix("]") else{return false}
        let literal=String(host.dropFirst().dropLast())
        guard let first=literal.split(separator:":",omittingEmptySubsequences:false).first,first.count==4 else{return false}
        return IPv6Address(literal) != nil && (first.first == "2" || first.first == "3")
    }
    private func orderedEndpoints()->[String] {
        let candidates=cellularOnly ? endpoints.filter{!Self.isLANOnlyRoute($0)}:endpoints
        let ordered: [String]
        if let preferred,candidates.contains(preferred) {ordered=[preferred]+candidates.filter{$0 != preferred}}
        else {ordered=candidates}
        let wan=ordered.filter(Self.isGlobalIPv6Route)
        let direct=preferPrivateNetwork ? wan+ordered.filter(Self.isPrivateNetworkRoute)+ordered.filter{!Self.isPrivateNetworkRoute($0) && !Self.isGlobalIPv6Route($0)}:ordered
        let fallback=(irohRoute != nil ? [Self.p2pRoute]:[])+(relayURL != nil ? [Self.relayRoute]:[])
        let choices = preferPrivateNetwork ? fallback + direct : direct + fallback
        if let preferred, choices.contains(preferred) {
            return [preferred] + choices.filter { $0 != preferred }
        }
        return choices
    }
    private func endpoint(for route:String) async throws -> String {
        let generation = networkGeneration
        if route == Self.p2pRoute {
            guard let info=irohRoute else{throw RemoteError.unreachable}
            if let existing=irohTunnel,existing.route==info{return existing.endpoint}
            let next:IrohTunnel
            do{next=try await IrohTunnel.open(route:info,identity:identity)}catch is CancellationError{throw CancellationError()}catch{throw RemoteError.unreachable}
            guard generation == networkGeneration, irohRoute==info else{next.close();throw RemoteError.unreachable}
            if let existing=irohTunnel,existing.route==info{next.close();return existing.endpoint}
            closeIroh();irohTunnel=next;return next.endpoint
        }
        guard route == Self.relayRoute else{return route}
        guard let url=relayURL else{throw RemoteError.unreachable}
        if let tunnel=relayTunnel,tunnel.url==url{return tunnel.endpoint}
        let tunnel=try await RelayTunnel.open(url:url,record:record,identity:identity)
        // Another actor call may have created a tunnel while this one opened.
        guard generation == networkGeneration, relayURL==url else{tunnel.close();throw RemoteError.unreachable}
        if let existing=relayTunnel,existing.url==url{tunnel.close();return existing.endpoint}
        closeRelay();relayTunnel=tunnel;return tunnel.endpoint
    }
    public func computerApprovalMode() async throws -> PairedComputerApprovalMode {
        try await get("/v1/computer-approval-mode")
    }
    /// Visual activity only; never grants permission or creates a task.
    public func setComputerSession(_ session: UUID, active: Bool) async throws -> Bool {
        let body: [String:JSONValue] = ["session":.string(session.uuidString.lowercased()),"active":.bool(active)]
        let response: JSONValue = try await signed("POST", "/v1/computer-use/session", body: JSONEncoder().encode(body))
        return response["active"]?.bool == true
    }
    public func setComputerApprovalMode(_ full: Bool, basedOn state: PairedComputerApprovalMode, remember: Bool = false, personalAccess: Bool = false) async throws -> PairedComputerApprovalMode {
        guard state.available, let generation = state.generation else { throw RemoteError.http(status:403,code:"computer_share_required") }
        let body: [String:JSONValue] = ["fullPermissions":.bool(full),"generation":.string(generation),"revision":.number(Double(state.revision)),"remember":.bool(remember),"personalAccess":.bool(full && remember && personalAccess)]
        return try await signed("POST", "/v1/computer-approval-mode", body: JSONEncoder().encode(body))
    }
    public func tasks(limit: Int = 30) async throws -> [RemoteTaskSnapshot] {
        struct R: Decodable { var tasks: [RemoteTaskSnapshot] }
        return (try await get("/v1/tasks?limit=\(limit)") as R).tasks
    }
    public func task(_ id: String) async throws -> RemoteTaskSnapshot {
        struct R: Decodable { var task: RemoteTaskSnapshot }
        return (try await get("/v1/tasks/\(id)") as R).task
    }

    /// Idempotent: resubmitting with the same key returns the same task (nothing runs twice), so a retry after a timeout is always safe.
    public func createTask(_ task: NewRemoteTask, idempotencyKey: String) async throws -> RemoteTaskSnapshot {
        struct R: Decodable { var task: RemoteTaskSnapshot }
        let body = try JSONEncoder().encode(task)
        return (try await signed("POST", "/v1/tasks", body: body, idempotencyKey: idempotencyKey) as R).task
    }
    public func cancel(taskId: String) async throws -> RemoteTaskSnapshot {
        struct R: Decodable { var task: RemoteTaskSnapshot }
        return (try await signed("POST", "/v1/tasks/\(taskId)/cancel", body: Data("{}".utf8)) as R).task
    }
    public func deleteTask(_ id: String) async throws { _ = try await raw("DELETE", "/v1/tasks/\(id)", body: nil, idempotencyKey: nil) }

    public func approvals() async throws -> [RemoteApproval] {
        struct R: Decodable { var approvals: [RemoteApproval] }
        return (try await get("/v1/approvals") as R).approvals
    }
    /// `scope`: "once" or "task" (the rest of this task). The computer clamps it to what the action's risk allows.
    @discardableResult public func resolveApproval(id: String, approve: Bool, scope: String = "once") async throws -> RemoteApproval {
        struct R: Decodable { var approval: RemoteApproval? }
        let body = try JSONSerialization.data(withJSONObject: ["decision": approve ? "approve" : "decline", "scope": scope])
        let response: R = try await signed("POST", "/v1/approvals/\(id)", body: body)
        guard let approval = response.approval, approval.id == id else { throw RemoteError.malformedResponse }
        return approval
    }
    // MARK: Model access and discovery

    /// Hands this computer a credential for iTalk's gateway (a scoped session of the person's own account) and returns the computer's own check of it.
    /// The credential travels only over the pinned, signed channel and is never sent back.
    public func provisionCloud(gateway: String, token: String, expiresAt: Double?, accountHint: String?, sessionName: String?) async throws -> CloudState {
        var body: [String: Any] = ["gateway": gateway, "token": token]
        if let expiresAt { body["expiresAt"] = expiresAt }
        if let accountHint { body["accountHint"] = accountHint }
        if let sessionName { body["sessionName"] = sessionName }
        return try await signed("PUT", "/v1/cloud", body: JSONSerialization.data(withJSONObject: body))
    }
    public func cloud() async throws -> CloudState { try await get("/v1/cloud") }
    /// A fresh round trip from the computer to the gateway: credential accepted, subscription active, which models may run.
    public func verifyCloud() async throws -> CloudState { try await signed("POST", "/v1/cloud/verify", body: Data("{}".utf8)) }
    public func clearCloud() async throws { _ = try await raw("DELETE", "/v1/cloud", body: nil, idempotencyKey: nil) }
    public func capabilities(cwd: String? = nil) async throws -> AgentCapabilities {
        struct R: Decodable { var capabilities: AgentCapabilities }
        let q = cwd.flatMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) }.map { "?cwd=\($0)" } ?? ""
        return (try await get("/v1/capabilities\(q)") as R).capabilities
    }
    public func directTools() async throws -> JSONValue {
        // The signed native catalog includes live sharing/permission status.
        // MCP tools/list exposes schemas but does not guarantee readiness.
        do { return try await get("/v1/tools") }
        catch RemoteError.http(let status, _) where status == 404 { }
        do {
            _ = try await mcpRequest("initialize", params: .object(["protocolVersion": .string("2025-11-25"), "capabilities": .object([:]), "clientInfo": .object(["name": .string("iTalk"), "version": .string("2")])]))
            let notice: JSONValue = .object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")])
            _ = try await raw("POST", "/v1/mcp", body: JSONEncoder().encode(notice), idempotencyKey: nil)
            return try await mcpRequest("tools/list", params: .object([:]))
        } catch RemoteError.http(let status, _) where status == 404 {
            // An old paired host can still use the legacy signed directory.
            return try await get("/v1/tools")
        }
    }
    public func callDirectTool(name: String, arguments: JSONValue, cwd: String? = nil) async throws -> JSONValue {
        guard ["list_directory", "read_file"].contains(name) else { throw RemoteError.http(status: 403, code: "approval_required") }
        // IT1225-EXEC (AgentRuntime/Runner.swift). Keep the signed MCP and native
        // routes on the same path contract. Never discard a conflicting target.
        let listing = name == "list_directory"
        let arguments = listing && arguments.object?.isEmpty == true ? JSONValue.object(["path": .string(".")]) : arguments
        let keys: Set<String> = listing ? ["path"] : ["path", "offset", "limit"]
        guard let fields = arguments.object, keys.isSuperset(of: fields.keys),
              let path = fields["path"]?.string, !path.isEmpty else {
            throw RemoteToolArgumentError(detail: listing
                ? "list_directory 使用 arguments:{\"path\":\".\"} 列出工作目录，或指定实际目录路径。"
                : "read_file 必须在 arguments.path 指定文件路径，可传 offset 和 limit。")
        }
        if cwd == nil {
            do {
                let response = try await mcpRequest("tools/call", params: .object(["name": .string(name), "arguments": arguments]))
                guard response["isError"]?.bool != true, let content = response["structuredContent"] else {
                    throw RemoteError.http(status: 400, code: response["structuredContent"]?["error"]?.string ?? "mcp_tool_failed")
                }
                return content
            } catch RemoteError.http(let status, _) where status == 404 { /* old host */ }
        }
        var body: [String: JSONValue] = ["name": .string(name), "arguments": arguments]
        if let cwd { body["cwd"] = .string(cwd) }
        return try await signed("POST", "/v1/tools/call", body: JSONEncoder().encode(body))
    }
    private func mcpRequest(_ method: String, params: JSONValue) async throws -> JSONValue {
        let id = UUID().uuidString
        let body: JSONValue = .object(["jsonrpc": .string("2.0"), "id": .string(id), "method": .string(method), "params": params])
        let response: JSONValue = try await signed("POST", "/v1/mcp", body: JSONEncoder().encode(body))
        guard response["id"]?.string == id, let result = response["result"] else { throw RemoteError.malformedResponse }
        return result
    }
    private nonisolated static func directKey(_ key: String) -> String {
        "direct-" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public func createDirectTask(name: String, arguments: JSONValue, cwd: String? = nil, idempotencyKey: String, fullPermissions: Bool = false) async throws -> RemoteTaskSnapshot {
        struct R: Decodable { var task: RemoteTaskSnapshot }
        var body: [String: JSONValue] = ["name": .string(name), "arguments": arguments]
        if fullPermissions && name == "computer_use" { body["fullPermissions"] = .bool(true) }
        if let cwd { body["cwd"] = .string(cwd) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let r: R = try await signed("POST", "/v1/tools/tasks", body: encoder.encode(body), idempotencyKey: Self.directKey(idempotencyKey))
        return r.task
    }
    public func directTask(idempotencyKey: String) async throws -> RemoteTaskSnapshot {
        struct R: Decodable { var task: RemoteTaskSnapshot }
        let r: R = try await get("/v1/tools/tasks?key=\(Self.directKey(idempotencyKey))")
        return r.task
    }
    public func screenshot(taskId: String) async throws -> Data {
        guard UUID(uuidString: taskId) != nil else { throw RemoteError.malformedResponse }
        let data = try await raw("GET", "/v1/tasks/\(taskId)/screenshot", body: nil, idempotencyKey: nil)
        guard data.count >= 4, data.count <= 1_250_000, data.starts(with: [0xff, 0xd8]), data.suffix(2).elementsEqual([0xff, 0xd9]) else { throw RemoteError.malformedResponse }
        return data
    }
    /// Inference only, bound to an already-approved screenshot owned by this pairing.
    public func pairedImageVision(model: String, jpeg: Data, question: String, realtime: Bool) async throws -> String {
        guard jpeg.count <= 1_250_000, !jpeg.isEmpty, !question.isEmpty, question.count <= 4000 else { throw RemoteError.malformedResponse }
        let body: [String:JSONValue] = ["model":.string(model),"image":.string(jpeg.base64EncodedString()),"question":.string(question),"realtime":.bool(realtime)]
        let bytes=try await raw("POST","/v1/models/image-vision",body:JSONEncoder().encode(body),idempotencyKey:nil,timeout:165)
        let result=try JSONDecoder().decode(JSONValue.self,from:bytes)
        guard result["status"]?.string == "ok",result["modelId"]?.string == model,result["executionDevice"]?.string == "mac",let answer=result["answer"]?.string,!answer.isEmpty else{throw RemoteError.malformedResponse}
        return answer
    }
    public func screenVision(taskId:String,target:String?) async throws -> JSONValue {
        guard UUID(uuidString:taskId) != nil else{throw RemoteError.malformedResponse}
        var body:[String:String]=[:]
        if let target{body["target"]=String(target.prefix(240))}
        let data=try await raw("POST","/v1/tasks/\(taskId)/screen-vision",body:JSONEncoder().encode(body),idempotencyKey:nil,timeout:165)
        return try JSONDecoder().decode(JSONValue.self,from:data)
    }
    public func directResult(taskId: String) async throws -> ToolOutput? {
        let (events, task) = try await pollEvents(taskId: taskId, after: 0)
        guard task.state == "completed", let result = events.last(where: { $0.type == "tool_result" }),
              result.data["ok"]?.bool == true else { return nil }
        return ToolOutput(value: result.data, summary: result.data["preview"]?.string ?? "电脑操作已完成", externalId: taskId)
    }
    /// Answers a question the agent asked (`question_requested` in the event log).
    public func answer(questionId: String, text: String) async throws {
        struct R: Decodable { var ok: Bool? }
        let _: R = try await signed("POST", "/v1/questions/\(questionId)", body: JSONSerialization.data(withJSONObject: ["answer": text]))
    }

    public func folders(path: String) async throws -> RemoteFolders {
        let q = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
        return try await get("/v1/folders?path=\(q)")
    }
    public func pollEvents(taskId: String, after: Int) async throws -> (events: [RemoteEvent], task: RemoteTaskSnapshot) {
        struct Raw: Decodable { struct E: Decodable { var seq: Int; var type: String; var data: JSONValue }; var events: [E]; var task: RemoteTaskSnapshot }
        let r: Raw = try await get("/v1/tasks/\(taskId)/events?after=\(after)&limit=1000")
        return (r.events.map { RemoteEvent(seq: $0.seq, type: $0.type, data: $0.data) }, r.task)
    }
    /// Removes this phone from the computer. The pairing record on the phone should be deleted by the caller afterwards.
    public func unpair() async throws { _ = try await raw("DELETE", "/v1/device", body: nil, idempotencyKey: nil) }

    // MARK: Event stream (resumes by itself)

    /// Server-Sent Events from `after`. Reconnects with the last sequence it applied, so nothing is repeated or skipped; finishes after the terminal
    /// event, and throws only for errors that retrying cannot fix (revoked, unknown task, wrong certificate).
    public nonisolated func events(taskId: String, after: Int = 0, onConnection: (@Sendable (RemoteConnectionStatus) -> Void)? = nil) -> AsyncThrowingStream<RemoteEvent, Error> {
        AsyncThrowingStream { continuation in
            let pump = Task { await self.pump(taskId: taskId, after: after, continuation: continuation, onConnection: onConnection) }
            continuation.onTermination = { _ in pump.cancel() }
        }
    }

    private func pump(taskId: String, after: Int, continuation: AsyncThrowingStream<RemoteEvent, Error>.Continuation, onConnection: (@Sendable (RemoteConnectionStatus) -> Void)?) async {
        var last = after, attempt = 0
        let reader = UUID()
        while !Task.isCancelled {
            let path = networkGeneration
            do {
                let bytes = try await openStream("/v1/tasks/\(taskId)/stream?after=\(last)")
                guard path == networkGeneration else { bytes.task.cancel(); continue }
                eventReaders[reader] = bytes.task
                defer { eventReaders[reader] = nil }
                attempt = 0; onConnection?(.connected)
                var parser = SSEParser()
                for try await byte in bytes {
                    guard let e = parser.feed(byte), let seq = e.id, seq > last, let data = e.data.data(using: .utf8), let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { continue }
                    last = seq
                    let event = RemoteEvent(seq: seq, type: e.name, data: json)
                    continuation.yield(event)
                    if event.isTerminal { continuation.finish(); return }
                }
                guard path == networkGeneration else { continue }
                // The connection ended without a terminal event: ask the computer where the task stands.
                let polled = try await pollEvents(taskId: taskId, after: last)
                for event in polled.events where event.seq > last { last = event.seq; continuation.yield(event); if event.isTerminal { continuation.finish(); return } }
                if polled.task.isFinished && last >= polled.task.lastSeq { continuation.finish(); return }
            } catch is CancellationError {
                if path != networkGeneration, !Task.isCancelled { continue }
                continuation.finish(); return
            }
            catch let error as RemoteError {
                switch error {
                case .unreachable, .clockSkew: break
                default: continuation.finish(throwing: error); return
                }
            } catch let error as URLError where error.code == .cancelled {
                if path != networkGeneration, !Task.isCancelled { continue }
                continuation.finish(); return
            }
            catch { /* transient transport error */ }
            if Task.isCancelled { break }
            if path != networkGeneration { continue }
            attempt += 1; onConnection?(.reconnecting(attempt: attempt))
            try? await Task.sleep(for: .seconds(min(15, 0.5 * pow(2, Double(min(attempt - 1, 5))))))
        }
        continuation.finish()
    }

    // MARK: Plumbing

    private func get<T: Decodable>(_ target: String) async throws -> T { try await signed("GET", target, body: nil) }

    private func signed<T: Decodable>(_ method: String, _ target: String, body: Data?, idempotencyKey: String? = nil) async throws -> T {
        let data = try await raw(method, target, body: body, idempotencyKey: idempotencyKey)
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw RemoteError.malformedResponse }
    }

    private func raw(_ method: String, _ target: String, body: Data?, idempotencyKey: String?, timeout:TimeInterval=25) async throws -> Data {
        // IT-1222-CU-RESULT (apps/iOS/RemoteTaskView.swift). A transient
        // tunnel failure gets one fresh signed read. Never resubmit a mutation,
        // revive a stale status across generations or retry an identity failure.
        let generation = networkGeneration
        let started = ContinuousClock.now
        do {
            return try await requestOnce(method, target, body: body, idempotencyKey: idempotencyKey, timeout: timeout)
        } catch RemoteError.unreachable where method == "GET" && !orderedEndpoints().isEmpty && generation == networkGeneration {
            guard started.duration(to: .now) < .seconds(13) else { throw RemoteError.unreachable }
            try await Task.sleep(for: .milliseconds(350))
            guard generation == networkGeneration else { throw RemoteError.unreachable }
            lastFailedProbe = nil
            return try await requestOnce(method, target, body: body, idempotencyKey: nil, timeout: timeout)
        }
    }

    private func requestOnce(_ method: String, _ target: String, body: Data?, idempotencyKey: String?, timeout: TimeInterval) async throws -> Data {
        try Task.checkCancellation()
        // An offline probe is not permission to submit the actual mutation.
        // In particular a 165-second vision timeout must not become a second
        // round of connection attempts after the safe hello probe failed.
        if clockSyncedAt == nil || preferred == nil { _ = try await hello() }
        try Task.checkCancellation()
        var (data, http) = try await perform(allowAmbiguousRetry: method == "GET" || idempotencyKey != nil) { base in try self.signedRequest(method, target, body: body, base: base, idempotencyKey: idempotencyKey,timeout:timeout) }
        if http.statusCode == 401, (try? mapError(http, data)) as RemoteError? == .clockSkew || errorCode(data) == "stale_request" {
            _ = try await hello()
            (data, http) = try await perform(allowAmbiguousRetry: method == "GET" || idempotencyKey != nil) { base in try self.signedRequest(method, target, body: body, base: base, idempotencyKey: idempotencyKey,timeout:timeout) }
        }
        guard (200..<300).contains(http.statusCode) else {
            if method == "POST", target == "/v1/tools/tasks", http.statusCode == 400,
               let rejection = try? JSONDecoder().decode(ErrorEnvelope.self, from: data).error,
               rejection.code == "invalid_arguments", let detail = rejection.detail {
                throw RemoteToolArgumentError(detail: String(detail.prefix(600)))
            }
            throw try mapError(http, data)
        }
        return data
    }

    private func openStream(_ target: String) async throws -> URLSession.AsyncBytes {
        let generation = networkGeneration
        var sawMismatch = false
        for endpoint in orderedEndpoints() {
            guard generation == networkGeneration else { throw RemoteError.unreachable }
            do {
                let base=try await self.endpoint(for:endpoint)
                guard generation == networkGeneration else { throw RemoteError.unreachable }
                let request=try signedRequest("GET", target, body:nil, base:base, idempotencyKey:nil, timeout:20)
                let (bytes, response) = try await transport.session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else { throw RemoteError.malformedResponse }
                if http.statusCode != 200 {
                    var body = Data(); for try await b in bytes { body.append(b); if body.count > 4096 { break } }
                    throw try mapError(http, body)
                }
                guard generation == networkGeneration else { throw RemoteError.unreachable }
                preferred = endpoint
                return bytes
            } catch let error as URLError {
                if generation == networkGeneration, preferred==endpoint{preferred=nil}
                if transport.takeMismatch() { sawMismatch = true; continue }
                if error.code == .cancelled { throw CancellationError() }
                continue
            } catch RemoteError.unreachable { continue } catch let error as NWError { _ = error; continue }
        }
        throw sawMismatch ? RemoteError.identityMismatch : RemoteError.unreachable
    }

    private func perform(allowAmbiguousRetry:Bool = true,_ build: (String) throws -> URLRequest) async throws -> (Data, HTTPURLResponse) {
        let generation = networkGeneration
        var sawMismatch = false
        for endpoint in orderedEndpoints() {
            guard generation == networkGeneration else { throw RemoteError.unreachable }
            var attemptedBase: String?
            do {
                let base=try await self.endpoint(for:endpoint)
                attemptedBase = base
                guard generation == networkGeneration else { throw RemoteError.unreachable }
                let (data, response) = try await transport.session.data(for: try build(base))
                guard let http = response as? HTTPURLResponse else { throw RemoteError.malformedResponse }
                if generation == networkGeneration { preferred = endpoint }
                return (data, http)
            } catch let error as URLError {
                if generation == networkGeneration, preferred==endpoint{preferred=nil}
                if transport.takeMismatch() { sawMismatch = true; continue }
                if error.code == .cancelled { throw CancellationError() }
                // Retire only the listener used by this failed request. Other
                // requests can still finish and a newly opened listener survives.
                if generation == networkGeneration, let attemptedBase {
                    if endpoint == Self.p2pRoute, irohTunnel?.endpoint == attemptedBase {
                        irohTunnel?.retire()
                        irohTunnel = nil
                    }
                    if endpoint == Self.relayRoute, relayTunnel?.endpoint == attemptedBase {
                        relayTunnel?.retire()
                        relayTunnel = nil
                    }
                }
                // A non-idempotent request may already have reached the Mac.
                // Only definite pre-connection failures permit a new route.
                if !allowAmbiguousRetry && ![URLError.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet].contains(error.code) {throw RemoteError.unreachable}
                continue
            } catch RemoteError.unreachable { continue } catch let error as NWError { _ = error; continue }
        }
        throw sawMismatch ? RemoteError.identityMismatch : RemoteError.unreachable
    }

    private nonisolated func plainRequest(_ method: String, _ target: String, base: String, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: "https://\(base)\(target)") else { throw RemoteError.malformedResponse }
        var request = URLRequest(url: url); request.httpMethod = method; request.timeoutInterval = timeout
        return request
    }

    private func signedRequest(_ method: String, _ target: String, body: Data?, base: String, idempotencyKey: String?, timeout: TimeInterval = 25) throws -> URLRequest {
        var request = try plainRequest(method, target, base: base, timeout: timeout)
        let bytes = body ?? Data()
        let time = Int((Date().timeIntervalSince1970 * 1000 + clockOffsetMs).rounded())
        let nonce = Data((0..<12).map { _ in UInt8.random(in: 0...255) }).base64URLString
        let signature = try identity.sign(Data("\(method)\n\(target)\n\(time)\n\(nonce)\n\(bytes.sha256Hex)".utf8)).base64URLString
        request.setValue(record.phoneId, forHTTPHeaderField: "x-italk-key"); request.setValue(String(time), forHTTPHeaderField: "x-italk-time")
        request.setValue(nonce, forHTTPHeaderField: "x-italk-nonce"); request.setValue(signature, forHTTPHeaderField: "x-italk-sig")
        if body != nil { request.httpBody = bytes; request.setValue("application/json", forHTTPHeaderField: "content-type") }
        if target == "/v1/mcp" {
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("2025-11-25", forHTTPHeaderField: "MCP-Protocol-Version")
        }
        if let idempotencyKey { request.setValue(idempotencyKey, forHTTPHeaderField: "idempotency-key") }
        return request
    }

    private nonisolated func errorCode(_ data: Data) -> String? { (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error.code }

    private nonisolated func mapError(_ http: HTTPURLResponse, _ data: Data) throws -> RemoteError {
        let code = errorCode(data) ?? "http_\(http.statusCode)"
        switch (http.statusCode, code) {
        case (_, "revoked"): return .revoked
        case (_, "stale_request"): return .clockSkew
        case (401, "unknown_device"): return .revoked
        default: return .http(status: http.statusCode, code: code)
        }
    }
}
