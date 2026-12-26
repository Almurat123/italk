import Foundation
import Observation
import Photos
import UIKit
import os

// MARK: - Image Model Catalog

struct ImageModelDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let shortName: String
    let providerLabel: String
    let badge: String
    let summary: String
    let supportsEditing: Bool
    let supportsStreaming: Bool
    let supportedAspectRatios: [String]
    var service: DomesticProvider {
        if id == "glm-image" { return .zhipu }
        if id == "MiniMax-H3-Image" { return .minimax }
        if id.hasPrefix("doubao-seedream-") { return .volcengine }
        return .dashscope
    }
}

enum ImageModelCatalog {
    private static let seedreamFlashId = "qwen-image-3.0"
    private static let qwenImageTurboId = "qwen-image-3.0-pro"

    static let defaultGenerationId = seedreamFlashId
    static let defaultEditId = seedreamFlashId
    static var defaultModel: ImageModelDescriptor { all.first { $0.id == defaultGenerationId }! }

    static let all: [ImageModelDescriptor] = [
        ImageModelDescriptor(id: "MiniMax-H3-Image", displayName: "MiniMax H3 Image", shortName: "H3 Image", providerLabel: "MiniMax", badge: "文生图 / 图生图", summary: "支持文字生成和参考图编辑", supportsEditing: true, supportsStreaming: false, supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]),
        ImageModelDescriptor(id: "doubao-seedream-4-0-260415", displayName: "火山方舟 Seedream 4.0", shortName: "Seedream 4.0", providerLabel: "火山方舟", badge: "文生图 / 图生图", summary: "支持文字生成和参考图编辑", supportsEditing: true, supportsStreaming: false, supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]),
        ImageModelDescriptor(
            id: seedreamFlashId,
            displayName: "通义千问 Qwen Image 3.0",
            shortName: "Qwen Image 3.0",
            providerLabel: "阿里云百炼",
            badge: "文生图 / 图生图",
            summary: "支持文字生成图片和参考图编辑",
            supportsEditing: true,
            supportsStreaming: false,
            supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]
        ),
        ImageModelDescriptor(id: "glm-image", displayName: "智谱 GLM-Image", shortName: "GLM-Image", providerLabel: "智谱",
            badge: "文生图", summary: "智谱图像生成模型", supportsEditing: false, supportsStreaming: false,
            supportedAspectRatios: ["1:1", "16:9", "9:16"]),
        ImageModelDescriptor(
            id: qwenImageTurboId,
            displayName: "通义千问 Qwen Image 3.0 Pro",
            shortName: "Qwen Image 3.0 Pro",
            providerLabel: "阿里通义",
            badge: "文生图 / 图生图",
            summary: "阿里通义极速图像模型，中文语义理解强，支持图生图与多轮编辑",
            supportsEditing: true,
            supportsStreaming: false,
            supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]
        ),
    ]

    static let editCapable: [ImageModelDescriptor] = all.filter(\.supportsEditing)

    static func model(for id: String) -> ImageModelDescriptor? {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonicalID = switch normalized {
        case "qwen-image-3.0": seedreamFlashId
        case "qwen", "qwen-image", "wanxiang": qwenImageTurboId
        default: normalized
        }
        return all.first { $0.id.lowercased() == canonicalID }
    }

    static func resolveModel(requestedId: String?, hasReferenceImages: Bool) throws -> ImageModelDescriptor {
        guard let chosen = model(for: requestedId ?? defaultGenerationId) else {
            throw ImageServiceError.unavailableModel
        }
        if hasReferenceImages && !chosen.supportsEditing {
            throw ImageServiceError.invalidResponse("当前图像模型暂不支持参考图编辑，请选择支持图生图的模型。")
        }
        return chosen
    }
}

// MARK: - Persisted Record & Active Job State

struct GeneratedImageRecord: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let prompt: String
    let modelId: String
    let modelName: String
    let aspectRatio: String
    let width: Int
    let height: Int
    let createdAt: Date
    let sourceImageId: String?
    let fileExtension: String

    var numericAspectRatio: CGFloat {
        if width > 0 && height > 0 {
            return min(1.85, max(0.55, CGFloat(width) / CGFloat(height)))
        }
        return Self.parseAspectRatio(aspectRatio)
    }

    static func parseAspectRatio(_ raw: String) -> CGFloat {
        let parts = raw.split(separator: ":").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return 1.0 }
        return min(1.85, max(0.55, CGFloat(parts[0] / parts[1])))
    }

    /// Compact `italk-image` markdown fence embedded in assistant replies so images survive storage & reload.
    func markdownFence() -> String {
        let payload: [String: Any] = [
            "id": id,
            "prompt": prompt,
            "model": modelName,
            "modelId": modelId,
            "aspectRatio": aspectRatio,
            "width": width,
            "height": height,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return "```italk-image\n\(json)\n```"
    }
}

struct ActiveImageJob: Identifiable, Equatable {
    enum Phase: Equatable {
        case preparing
        case generating
        case partial(Data, index: Int, total: Int)
        case saving
        case failed(String)
    }
    let id: UUID            // turnId
    let prompt: String
    let modelId: String
    let modelName: String
    let aspectRatio: String
    var phase: Phase
    let startedAt: Date
}

struct PendingImageEdit: Equatable {
    let sourceImageId: String?
    let sourceImageData: Data
    let markupCompositeData: Data?
    let hasMarkupStrokes: Bool
    let prompt: String
    let modelId: String
    let aspectRatio: String
}

// MARK: - Durable Local Image Store

@MainActor @Observable final class GeneratedImageStore {
    static let shared = GeneratedImageStore()

    private(set) var activeJobs: [UUID: ActiveImageJob] = [:]
    /// Images linked to each assistant `turnId` (guarantees display even if a small text model omits the markdown fence).
    private(set) var turnImages: [UUID: [String]] = [:]
    /// Latest generated image ID per conversation (for effortless multi-turn follow-up edits).
    private(set) var latestByConversation: [UUID: String] = [:]
    /// Loaded records cache (`id -> record`).
    private(set) var records: [String: GeneratedImageRecord] = [:]
    /// Pending edit submitted from `GeneratedImageEditorView`, consumed immediately by the next `LocalModelCenter.respond`.
    var pendingEdit: PendingImageEdit?

    @ObservationIgnored private let rootDir: URL
    @ObservationIgnored private let indexURL: URL
    @ObservationIgnored private let uiImageCache = NSCache<NSString, UIImage>()

    private struct IndexPayload: Codable {
        var turnImages: [String: [String]]
        var latestByConversation: [String: String]
    }

    private init() {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        rootDir = support.appendingPathComponent("iTalk/GeneratedImages", isDirectory: true)
        indexURL = rootDir.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        uiImageCache.countLimit = 48
        loadIndex()
    }

    @ObservationIgnored private var revealedIds: Set<String> = []

    func hasRevealed(_ id: String) -> Bool { revealedIds.contains(id) }
    func markRevealed(_ id: String) { revealedIds.insert(id) }

    func setActiveJob(_ job: ActiveImageJob) {
        activeJobs[job.id] = job
    }

    func clearActiveJob(for turnId: UUID) {
        activeJobs[turnId] = nil
    }

    func consumePendingEdit() -> PendingImageEdit? {
        let edit = pendingEdit
        pendingEdit = nil
        return edit
    }

    func imageURL(for record: GeneratedImageRecord) -> URL {
        rootDir.appendingPathComponent("\(record.id).\(record.fileExtension)")
    }

    func imageURL(for id: String) -> URL? {
        if let rec = record(for: id) {
            let u = imageURL(for: rec)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        for ext in ["png", "jpg", "webp"] {
            let u = rootDir.appendingPathComponent("\(id).\(ext)")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    func record(for id: String) -> GeneratedImageRecord? {
        if let cached = records[id] { return cached }
        let metaURL = rootDir.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: metaURL),
              let decoded = try? JSONDecoder().decode(GeneratedImageRecord.self, from: data) else { return nil }
        records[id] = decoded
        return decoded
    }

    func uiImage(for id: String) -> UIImage? {
        if let cached = uiImageCache.object(forKey: id as NSString) { return cached }
        guard let url = imageURL(for: id), let data = try? Data(contentsOf: url), let img = UIImage(data: data) else { return nil }
        uiImageCache.setObject(img, forKey: id as NSString)
        return img
    }

    func imageData(for id: String) -> Data? {
        guard let url = imageURL(for: id) else { return nil }
        return try? Data(contentsOf: url)
    }

    func records(forTurn turnId: UUID) -> [GeneratedImageRecord] {
        (turnImages[turnId] ?? []).compactMap { record(for: $0) }
    }

    func latestRecord(forConversation conversationId: UUID) -> GeneratedImageRecord? {
        guard let id = latestByConversation[conversationId] else { return nil }
        return record(for: id)
    }

    func save(
        imageData: Data,
        mediaType: String,
        prompt: String,
        model: ImageModelDescriptor,
        aspectRatio: String,
        sourceImageId: String?,
        turnId: UUID?,
        conversationId: UUID?
    ) throws -> GeneratedImageRecord {
        let id = UUID().uuidString.lowercased()
        // Normalize WebP / arbitrary image bytes to PNG or JPEG so Photos saving, ShareLink, and UIKit preview work reliably.
        let decoded = UIImage(data: imageData)
        let width = Int(decoded?.size.width ?? 0) * Int(decoded?.scale ?? 1)
        let height = Int(decoded?.size.height ?? 0) * Int(decoded?.scale ?? 1)
        let ext: String
        let finalData: Data
        if mediaType.lowercased().contains("png") {
            ext = "png"
            finalData = imageData
        } else if mediaType.lowercased().contains("jpeg") || mediaType.lowercased().contains("jpg") {
            ext = "jpg"
            finalData = imageData
        } else if let decoded, let png = decoded.pngData() {
            ext = "png"
            finalData = png
        } else {
            ext = "png"
            finalData = imageData
        }

        let record = GeneratedImageRecord(
            id: id,
            prompt: prompt,
            modelId: model.id,
            modelName: model.displayName,
            aspectRatio: aspectRatio,
            width: width,
            height: height,
            createdAt: .now,
            sourceImageId: sourceImageId,
            fileExtension: ext
        )
        let fileURL = rootDir.appendingPathComponent("\(id).\(ext)")
        try finalData.write(to: fileURL, options: .atomic)
        let metaURL = rootDir.appendingPathComponent("\(id).json")
        let metaData = try JSONEncoder().encode(record)
        try metaData.write(to: metaURL, options: .atomic)

        records[id] = record
        if let decoded { uiImageCache.setObject(decoded, forKey: id as NSString) }
        if let turnId {
            var list = turnImages[turnId] ?? []
            if !list.contains(id) { list.append(id) }
            turnImages[turnId] = list
        }
        if let conversationId {
            latestByConversation[conversationId] = id
        }
        saveIndex()
        return record
    }

    func saveToPhotoLibrary(_ image: UIImage) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ImageServiceError.photoPermissionDenied
        }
        try await Self.commitImageToPhotoLibrary(image)
    }

    private nonisolated static func commitImageToPhotoLibrary(_ image: UIImage) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(throwing: ImageServiceError.invalidResponse("系统相册未完成保存，请重试。"))
                }
            }
        }
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let payload = try? JSONDecoder().decode(IndexPayload.self, from: data) else { return }
        var turns: [UUID: [String]] = [:]
        for (k, v) in payload.turnImages {
            if let uuid = UUID(uuidString: k) { turns[uuid] = v }
        }
        var convs: [UUID: String] = [:]
        for (k, v) in payload.latestByConversation {
            if let uuid = UUID(uuidString: k) { convs[uuid] = v }
        }
        turnImages = turns
        latestByConversation = convs
    }

    private func saveIndex() {
        let payload = IndexPayload(
            turnImages: Dictionary(uniqueKeysWithValues: turnImages.map { ($0.key.uuidString, $0.value) }),
            latestByConversation: Dictionary(uniqueKeysWithValues: latestByConversation.map { ($0.key.uuidString, $0.value) })
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

// MARK: - OpenRouter Unified Image Service

enum ImageServiceError: LocalizedError {
    case missingApiKey
    case unavailableModel
    case invalidResponse(String)
    case httpError(Int, String)
    case emptyImageData
    case photoPermissionDenied

    var errorDescription: String? {
        switch self {
        case .missingApiKey:
            "图像生成服务尚未开放，开放后需登录 iTalk 账号。"
        case .unavailableModel:
            "所选图像模型未在当前服务区开放，请从模型中心选择可用模型。"
        case .invalidResponse(let detail):
            "图像服务返回异常：\(detail)"
        case .httpError(let code, let detail):
            "图像生成失败（HTTP \(code)）：\(detail)"
        case .emptyImageData:
            "模型没有返回有效图像数据，请更换提示词或模型重试。"
        case .photoPermissionDenied:
            "没有相册写入权限，请在系统「设置 › iTalk › 照片」中允许添加照片。"
        }
    }
}

/// Calls OpenRouter's Unified Image API for text-to-image and image editing via `input_references`.
@MainActor final class ImageGenerationService {
    static let shared = ImageGenerationService()
    static let customKeyDefaults = "italk.openrouter.api.key"
    static let defaultAspectRatioKey = "italk.image.aspectRatio"

    private let log = Logger(subsystem: "com.italk.assistant", category: "image-gen")
    private let endpoint = URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/images/generations")!
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 650
        cfg.timeoutIntervalForResource = 660
        return URLSession(configuration: cfg)
    }()

    var authorize: (@MainActor (DomesticProvider) async throws -> String)?
    var configured: (@MainActor (DomesticProvider) -> Bool)?
    var isConfigured: Bool { [.dashscope, .zhipu, .volcengine, .minimax].contains { configured?($0) == true } }

    var defaultAspectRatio: String {
        get { UserDefaults.standard.string(forKey: Self.defaultAspectRatioKey) ?? "1:1" }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultAspectRatioKey) }
    }

    func generate(
        prompt: String,
        aspectRatio: String? = nil,
        requestedModelId: String? = nil,
        referenceImages: [Data] = [],
        hasMarkupOverlay: Bool = false,
        sourceImageId: String? = nil,
        turnId: UUID? = nil,
        conversationId: UUID? = nil
    ) async throws -> GeneratedImageRecord {
        let model = try ImageModelCatalog.resolveModel(requestedId: requestedModelId, hasReferenceImages: !referenceImages.isEmpty)
        guard let authorize else { throw ImageServiceError.missingApiKey }
        let key = try await authorize(model.service)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { throw ImageServiceError.invalidResponse("缺少图像描述") }

        let ratio = Self.normalizedAspectRatio(aspectRatio ?? defaultAspectRatio, allowed: model.supportedAspectRatios)

        if let turnId {
            GeneratedImageStore.shared.setActiveJob(
                ActiveImageJob(
                    id: turnId,
                    prompt: trimmedPrompt,
                    modelId: model.id,
                    modelName: model.displayName,
                    aspectRatio: ratio,
                    phase: .generating,
                    startedAt: .now
                )
            )
        }
        defer {
            if let turnId { GeneratedImageStore.shared.clearActiveJob(for: turnId) }
        }

        let effectivePrompt: String
        if hasMarkupOverlay && referenceImages.count >= 2 {
            effectivePrompt = "\(trimmedPrompt)\n\n要求：参考第 1 张原图和第 2 张带红色半透明涂抹标记的引导图，只修改红色标记覆盖的区域，保持其他区域构图、人物和光影不变，并在最终成图中完全去除所有红色标记。"
        } else {
            effectivePrompt = trimmedPrompt
        }

        var body: [String: Any] = [
            "model": model.id,
            "prompt": effectivePrompt,
            "size": ["1:1": "1024x1024", "3:4": "768x1024", "4:3": "1024x768", "16:9": "1280x720", "9:16": "720x1280"][ratio] ?? "1024x1024",
            "n": 1,
            "response_format": "b64_json",
        ]
        if model.service == .zhipu {
            body = ["model": model.id, "prompt": effectivePrompt,
                    "size": ["1:1": "1280x1280", "16:9": "1728x960", "9:16": "960x1728"][ratio] ?? "1280x1280"]
        }
        if model.service == .minimax {
            body = ["model": model.id, "prompt": effectivePrompt, "size": "auto", "aspect_ratio": ratio, "area": "1K", "n": 1, "response_format": "b64_json"]
        } else if model.service == .volcengine {
            let sizes = ["1:1": "2048x2048", "3:4": "1728x2304", "4:3": "2304x1728", "16:9": "2560x1440", "9:16": "1440x2560"]
            body = ["model": model.id, "prompt": effectivePrompt, "size": sizes[ratio] ?? "2048x2048", "response_format": "b64_json", "watermark": false]
        }
        if !referenceImages.isEmpty {
            let refs: [String] = referenceImages.prefix(3).compactMap { raw in
                guard let jpeg = Self.encodeReferenceJPEG(raw) else { return nil }
                return "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
            }
            if !refs.isEmpty {
                if model.service == .minimax { body["images"] = refs.map { ["image_url": $0] } }
                else { body["image"] = refs }
            }
        }

        let serviceEndpoint: URL
        switch model.service {
        case .zhipu: serviceEndpoint = URL(string: "https://open.bigmodel.cn/api/paas/v4/images/generations")!
        case .volcengine: serviceEndpoint = model.service.baseURL.appending(path: "images/generations")
        case .minimax: serviceEndpoint = model.service.baseURL.appending(path: referenceImages.isEmpty ? "images/generations" : "images/edits")
        default: serviceEndpoint = endpoint
        }
        var req = URLRequest(url: serviceEndpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        RuntimeLogStore.shared.log(.info, category: "image", "开始生成图像（\(model.displayName)）", detail: "model=\(model.id) ratio=\(ratio) refs=\(referenceImages.count)")

        let (asyncBytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ImageServiceError.invalidResponse("无 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            var errData = Data()
            for try await byte in asyncBytes {
                errData.append(byte)
                if errData.count >= 4096 { break }
            }
            let errText = Self.extractErrorMessage(from: errData) ?? String(data: errData.prefix(240), encoding: .utf8) ?? "未知错误"
            RuntimeLogStore.shared.log(.error, category: "image", "图像生成失败 HTTP \(http.statusCode)", detail: errText)
            throw ImageServiceError.httpError(http.statusCode, errText)
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let imgBytes: Data
        let mediaType: String

        if contentType.contains("text/event-stream") {
            let streamed = try await consumeSSEStream(
                asyncBytes,
                turnId: turnId,
                prompt: trimmedPrompt,
                model: model,
                ratio: ratio
            )
            imgBytes = streamed.0
            mediaType = streamed.1
        } else {
            var buffered = Data()
            for try await byte in asyncBytes { buffered.append(byte) }
            guard let obj = try? JSONSerialization.jsonObject(with: buffered) as? [String: Any],
                  let items = obj["data"] as? [[String: Any]],
                  let first = items.first else {
                throw ImageServiceError.invalidResponse("响应缺少 data 图像项")
            }
            let decoded = try await Self.decodeResultItem(first, session: session)
            imgBytes = decoded.0
            mediaType = decoded.1
        }

        let record = try GeneratedImageStore.shared.save(
            imageData: imgBytes,
            mediaType: mediaType,
            prompt: trimmedPrompt,
            model: model,
            aspectRatio: ratio,
            sourceImageId: sourceImageId,
            turnId: turnId,
            conversationId: conversationId
        )
        RuntimeLogStore.shared.log(.info, category: "image", "图像生成完成（\(model.displayName)）", detail: "id=\(record.id.prefix(8)) \(record.width)x\(record.height)")
        return record
    }

    /// Consumes OpenRouter / OpenAI SSE partial-image frames (`image_generation.partial_image` / `completed`)
    /// so streaming-capable models render intermediate progressive frames live before landing the final image.
    private func consumeSSEStream(
        _ bytes: URLSession.AsyncBytes,
        turnId: UUID?,
        prompt: String,
        model: ImageModelDescriptor,
        ratio: String
    ) async throws -> (Data, String) {
        var finalBytes: Data?
        var finalMediaType = "image/png"
        var lastPartialBytes: Data?
        var lastPartialMediaType = "image/png"

        for try await rawLine in bytes.lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            if payload.isEmpty || payload == "[DONE]" { continue }
            guard let jsonData = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                continue
            }
            let eventType = (obj["type"] as? String) ?? ""
            if eventType == "error" || obj["error"] != nil {
                let msg = Self.extractErrorMessage(from: jsonData) ?? "流式图像生成失败"
                throw ImageServiceError.invalidResponse(msg)
            }
            if eventType.contains("partial_image") || obj["partial_image_index"] != nil {
                let idx = (obj["partial_image_index"] as? Int) ?? 0
                let mt = (obj["media_type"] as? String) ?? "image/png"
                let b64 = (obj["b64_json"] as? String) ?? (obj["partial_image_b64"] as? String)
                if let b64, !b64.isEmpty,
                   let decoded = Data(base64Encoded: b64.components(separatedBy: ",").last ?? b64, options: .ignoreUnknownCharacters),
                   !decoded.isEmpty {
                    lastPartialBytes = decoded
                    lastPartialMediaType = mt
                    if let turnId {
                        GeneratedImageStore.shared.setActiveJob(
                            ActiveImageJob(
                                id: turnId,
                                prompt: prompt,
                                modelId: model.id,
                                modelName: model.displayName,
                                aspectRatio: ratio,
                                phase: .partial(decoded, index: idx, total: 3),
                                startedAt: .now
                            )
                        )
                    }
                }
                continue
            }
            if eventType.contains("completed") || obj["data"] != nil {
                if let items = obj["data"] as? [[String: Any]], let first = items.first {
                    let (b, mt) = try await Self.decodeResultItem(first, session: session)
                    finalBytes = b; finalMediaType = mt
                } else if let b64 = (obj["b64_json"] as? String) ?? (obj["result"] as? String), !b64.isEmpty {
                    let mt = (obj["media_type"] as? String) ?? "image/png"
                    if let decoded = Data(base64Encoded: b64.components(separatedBy: ",").last ?? b64, options: .ignoreUnknownCharacters), !decoded.isEmpty {
                        finalBytes = decoded; finalMediaType = mt
                    }
                } else if obj["url"] is String {
                    let (b, mt) = try await Self.decodeResultItem(obj, session: session)
                    finalBytes = b; finalMediaType = mt
                }
            }
        }
        if let finalBytes { return (finalBytes, finalMediaType) }
        if let lastPartialBytes { return (lastPartialBytes, lastPartialMediaType) }
        throw ImageServiceError.emptyImageData
    }

    private static func decodeResultItem(_ item: [String: Any], session: URLSession) async throws -> (Data, String) {
        let mediaType = (item["media_type"] as? String) ?? "image/png"
        if let b64 = item["b64_json"] as? String, !b64.isEmpty {
            let clean = b64.components(separatedBy: ",").last ?? b64
            guard let bytes = Data(base64Encoded: clean, options: .ignoreUnknownCharacters), !bytes.isEmpty else {
                throw ImageServiceError.emptyImageData
            }
            return (bytes, mediaType)
        }
        if let urlStr = item["url"] as? String, let url = URL(string: urlStr) {
            if url.scheme == "data", let comma = urlStr.firstIndex(of: ",") {
                let b64 = String(urlStr[urlStr.index(after: comma)...])
                guard let bytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !bytes.isEmpty else {
                    throw ImageServiceError.emptyImageData
                }
                return (bytes, mediaType)
            }
            let (bytes, resp) = try await session.data(from: url)
            guard !bytes.isEmpty else { throw ImageServiceError.emptyImageData }
            let ct = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? mediaType
            return (bytes, ct)
        }
        throw ImageServiceError.emptyImageData
    }

    private static func encodeReferenceJPEG(_ raw: Data) -> Data? {
        guard let image = UIImage(data: raw) else { return raw }
        let maxSide: CGFloat = 1536
        let size = image.size
        let scale = min(1.0, maxSide / max(size.width, size.height, 1))
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.88) ?? raw
    }

    private static func normalizedAspectRatio(_ raw: String, allowed: [String]) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowed.contains(cleaned) { return cleaned }
        return allowed.contains("1:1") ? "1:1" : (allowed.first ?? "1:1")
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty { return msg }
        if let msg = obj["message"] as? String, !msg.isEmpty { return msg }
        return nil
    }
}
