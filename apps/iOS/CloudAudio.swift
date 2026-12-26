import Foundation
import AssistantCore
import NeuralSpeech

struct CloudAudioModel: Identifiable, Sendable {
    struct Voice: Identifiable, Sendable {
        let id: String
        let name: String
        init(_ id: String, _ name: String) { self.id = id; self.name = name }
    }
    let id: String
    let title: String
    let provider: DomesticProvider?
    let voices: [Voice]
    var vendor: String { provider?.name ?? "已配对的电脑" }
    var initial: String { id + "|" + voices[0].id }

    @MainActor func issue(_ models: LocalModelCenter) -> String? {
        guard let provider else { return "连接不可用" }
        guard models.configuredProviders.contains(provider) else { return "未配置 API Key" }
        if provider == .dashscope && OmniLiveProtocol.host(workspace: models.providerWorkspace(provider)) == nil {
            return "请填写北京地域的业务空间 ID"
        }
        return nil
    }
}

enum CallCatalog {
    typealias Tone = CloudAudioModel.Voice
    static let speechKey = "italk.audio.readout.v1"
    static let liveKey = "italk.audio.live.v1"
    static let defaultLive = omni.initial
    static let omni = CloudAudioModel(id: OmniLiveProtocol.model, title: "Qwen3.8 Omni Flash", provider: .dashscope,
        voices: [Tone("Tina","甜甜"), Tone("Serena","苏瑶"), Tone("Mia","舒然"),
                 Tone("Ryan","甜茶"), Tone("Raymond","林川野"), Tone("Zane","泽恩"), Tone("Cici","绵绵")])
    static let live: [CloudAudioModel] = [omni]
    static let standardVoices = [Tone("female-chengshu","成熟女声"), Tone("female-yujie","利落女声"),
        Tone("female-tianmei","甜美女声"), Tone("male-qn-qingse","清亮男声"),
        Tone("male-qn-jingying","沉稳男声"), Tone("male-qn-daxuesheng","青年男声")]
    static let readout: [CloudAudioModel] = [
        CloudAudioModel(id:"qwen3-tts-flash", title:"Qwen3 TTS Flash", provider:.dashscope,
            voices:[Tone("Cherry","芊悦"), Tone("Serena","苏瑶"), Tone("Ethan","晨煦"), Tone("Chelsie","千雪"),
                    Tone("Vivian","十三"), Tone("Kai","凯"), Tone("Ryan","甜茶"), Tone("Dylan","晓东 · 北京话")]),
        CloudAudioModel(id:"speech-2.8-hd", title:"Speech 2.8 HD", provider:.minimax, voices:standardVoices),
        CloudAudioModel(id:"speech-2.8-turbo", title:"Speech 2.8 Turbo", provider:.minimax, voices:standardVoices)
    ]
    struct Selection: Sendable {
        let model: CloudAudioModel
        let voice: Tone
        var key: String { model.id + "|" + voice.id }
        var title: String { model.title + " · " + voice.name }
    }
    static func resolve(_ value: String, in list: [CloudAudioModel]) -> Selection? {
        let parts = value.split(separator:"|", omittingEmptySubsequences:false)
        guard parts.count == 2, let model = list.first(where:{ $0.id == parts[0] }),
              let voice = model.voices.first(where:{ $0.id == parts[1] }) else { return nil }
        return Selection(model:model,voice:voice)
    }
    static var currentSpeech: String { UserDefaults.standard.string(forKey:speechKey) ?? "" }
    static var currentLive: String { UserDefaults.standard.string(forKey:liveKey) ?? defaultLive }
}

final class AudioNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct SpeechTransfer: Sendable {
    enum Wire: Sendable { case multimodal, minimax, pcm }
    let request: URLRequest
    let wire: Wire
    let delegate: any URLSessionTaskDelegate
    init(url: URL, bearer: String, payload: [String:Any], wire: Wire,
         delegate: any URLSessionTaskDelegate = AudioNoRedirect()) throws {
        var request = URLRequest(url:url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + bearer, forHTTPHeaderField:"Authorization")
        request.setValue("application/json", forHTTPHeaderField:"Content-Type")
        if wire == .multimodal { request.setValue("enable", forHTTPHeaderField:"X-DashScope-SSE") }
        request.httpBody = try JSONSerialization.data(withJSONObject:payload)
        self.request = request
        self.wire = wire
        self.delegate = delegate
    }
    static func direct(_ choice: CallCatalog.Selection, text: String, key: String, workspace: String) throws -> Self {
        switch choice.model.provider {
        case .dashscope:
            guard let host = OmniLiveProtocol.host(workspace: workspace),
                  let url = URL(string:"https://\(host)/api/v1/services/aigc/multimodal-generation/generation") else {
                throw AppFailure.message("请填写百炼北京地域的业务空间 ID。")
            }
            return try Self(url:url,bearer:key,payload:["model":choice.model.id,
                "input":["text":text,"voice":choice.voice.id,"language_type":"Auto"]],wire:.multimodal)
        case .minimax:
            return try Self(url:DomesticProvider.minimax.baseURL.appending(path:"t2a_v2"),bearer:key,
                payload:["model":choice.model.id,"text":text,"stream":true,
                         "stream_options":["exclude_aggregated_audio":true],
                         "voice_setting":["voice_id":choice.voice.id],"audio_setting":["sample_rate":24000,"format":"pcm","channel":1]],
                wire:.minimax)
        default: throw AppFailure.message("未配置所选语音服务。")
        }
    }
}

struct SpeechPackets {
    private var remainder = Data()
    private(set) var finished = false
    private(set) var count = 0
    mutating func consume(_ bytes: Data) throws -> [Float] {
        guard !finished, bytes.count <= 8_000_000, count + bytes.count <= 24_000_000 else { throw URLError(.cannotDecodeContentData) }
        count += bytes.count
        remainder.append(bytes)
        let n = remainder.count / 2
        let samples: [Float] = remainder.withUnsafeBytes { ptr in
            (0..<n).map { i in Float(Int16(littleEndian:ptr.loadUnaligned(fromByteOffset:i*2,as:Int16.self))) / 32768 }
        }
        remainder = remainder.count.isMultiple(of:2) ? Data() : Data(remainder.suffix(1))
        return samples
    }
    mutating func event(_ line: String, wire: SpeechTransfer.Wire) throws -> [Float] {
        let fail = URLError(.cannotDecodeContentData)
        guard !finished, line.utf8.count < 16_000_000,
              let obj = try JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Any] else { throw fail }
        switch wire {
        case .multimodal:
            guard let out = obj["output"] as? [String:Any] else { throw fail }
            let value = (out["audio"] as? [String:Any])?["data"] as? String ?? ""
            guard let data = Data(base64Encoded:value) else { throw fail }
            let samples = try consume(data)
            finished = out["finish_reason"] as? String == "stop"
            return samples
        case .minimax:
            if let status = (obj["base_resp"] as? [String:Any])?["status_code"] as? Int, status != 0 { throw fail }
            guard let data = obj["data"] as? [String:Any], let status = data["status"] as? Int else { throw fail }
            if status == 2 { finished = true; return [] }
            guard status == 1, let encoded = data["audio"] as? String, encoded.utf8.count.isMultiple(of:2) else { throw fail }
            var bytes = Data(capacity:encoded.utf8.count/2)
            var cursor = encoded.utf8.makeIterator()
            func nibble(_ byte: UInt8) throws -> UInt8 {
                switch byte {
                case 48...57: return byte - 48
                case 65...70: return byte - 55
                case 97...102: return byte - 87
                default: throw fail
                }
            }
            while let a = cursor.next(), let b = cursor.next() { bytes.append(try (nibble(a) << 4) | nibble(b)) }
            return try consume(bytes)
        case .pcm:
            guard let value = obj["audio"] as? String, let data = Data(base64Encoded:value),
                  let done = obj["done"] as? Bool else { throw fail }
            let samples = try consume(data)
            finished = done
            return samples
        }
    }
    func validate() throws {
        guard finished, count > 0, remainder.isEmpty else { throw URLError(.cannotDecodeContentData) }
    }
}

// IT-1225-CALL-MODELS. The existing player owns buffering, speed, metering and barge-in.
nonisolated struct CloudSpeaker: NeuralSynthesizer {
    let engineId: String
    let sampleRate = 24000.0
    let supportsNativeSpeed = false
    let makeTransfer: @MainActor @Sendable (String) async throws -> SpeechTransfer
    let authorized: @MainActor @Sendable () -> Bool
    func load(voice:String) async throws {}
    func unload() async {}
    func stream(_ text:String, voice:String, speed:Float, style:String?) -> AsyncThrowingStream<[Float],Error> {
        AsyncThrowingStream { sink in
            let task = Task {
                do {
                    let transfer = try await makeTransfer(text)
                    let cfg = URLSessionConfiguration.ephemeral
                    cfg.urlCredentialStorage = nil
                    cfg.urlCache = nil
                    cfg.httpShouldSetCookies = false
                    cfg.timeoutIntervalForRequest = 30
                    cfg.timeoutIntervalForResource = 100
                    if transfer.wire == .pcm { cfg.connectionProxyDictionary = [:]; cfg.allowsCellularAccess = false }
                    let session = URLSession(configuration:cfg,delegate:transfer.delegate,delegateQueue:nil)
                    defer { session.invalidateAndCancel() }
                    try Task.checkCancellation()
                    guard await authorized() else { throw AppFailure.message("云端朗读授权已变更。") }
                    let (body, response) = try await session.bytes(for:transfer.request,delegate:transfer.delegate)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        throw AppFailure.message("语音服务不可用，请检查模型权限、密钥和额度。")
                    }
                    var decoder = SpeechPackets()
                    for try await line in body.lines {
                        try Task.checkCancellation()
                        if line.isEmpty || line.hasPrefix(":") || line.hasPrefix("event:") || line.hasPrefix("id:") { continue }
                        let data = line.hasPrefix("data:") ? String(line.dropFirst(5)).trimmingCharacters(in:.whitespaces) : line
                        guard await authorized() else { throw AppFailure.message("云端朗读授权已变更。") }
                        let pcm = try decoder.event(data,wire:transfer.wire)
                        if !pcm.isEmpty { sink.yield(pcm) }
                        if decoder.finished { break }
                    }
                    try decoder.validate()
                    sink.finish()
                } catch is CancellationError { sink.finish(throwing:CancellationError()) }
                catch let e as AppFailure { sink.finish(throwing:e) }
                catch { sink.finish(throwing:AppFailure.message("云端语音未完整返回，请检查服务配置和网络。")) }
            }
            sink.onTermination = { _ in task.cancel() }
        }
    }
}
