import AVFoundation
import Foundation
import Observation
import Photos
import UIKit
import os

// MARK: - Video Model Catalog (OpenRouter /api/v1/videos)

struct VideoModelDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let shortName: String
    let providerLabel: String
    let priceLabel: String
    let badge: String
    let summary: String
    let supportsImageToVideo: Bool
    let supportsLastFrame: Bool
    let supportsAudio: Bool
    let defaultResolution: String
    let supportedResolutions: [String]
    let defaultDuration: Int
    let supportedDurations: [Int]
    let supportedAspectRatios: [String]
    var service: DomesticProvider {
        if id == "cogvideox-3" { return .zhipu }
        if id == "MiniMax-H3" { return .minimax }
        if id.hasPrefix("doubao-seedance-") { return .volcengine }
        return .dashscope
    }
}

enum VideoModelCatalog {
    private static let wan30Id = "wan3.0-video"

    static let defaultModelId = wan30Id
    static var defaultModel: VideoModelDescriptor { all.first { $0.id == defaultModelId }! }

    // The mainland China pickers and generation requests share this catalog.
    static let all: [VideoModelDescriptor] = [
        VideoModelDescriptor(id: "MiniMax-H3", displayName: "MiniMax H3", shortName: "H3", providerLabel: "MiniMax", priceLabel: "按 MiniMax 价格计费", badge: "首尾帧 · 含音效", summary: "支持文字和首尾帧生成视频", supportsImageToVideo: true, supportsLastFrame: true, supportsAudio: true, defaultResolution: "768p", supportedResolutions: ["768p", "2k"], defaultDuration: 5, supportedDurations: Array(4...15), supportedAspectRatios: ["16:9", "9:16", "1:1", "4:3", "3:4"]),
        VideoModelDescriptor(id: "doubao-seedance-2-5-260628", displayName: "火山方舟 Seedance 2.5", shortName: "Seedance 2.5", providerLabel: "火山方舟", priceLabel: "按火山方舟价格计费", badge: "首尾帧 · 含音效", summary: "支持文字和首尾帧生成视频", supportsImageToVideo: true, supportsLastFrame: true, supportsAudio: true, defaultResolution: "720p", supportedResolutions: ["720p", "1080p"], defaultDuration: 5, supportedDurations: [5, 10], supportedAspectRatios: ["16:9", "9:16", "1:1", "4:3", "3:4"]),
        VideoModelDescriptor(
            id: wan30Id,
            displayName: "通义万相 Wan 3.0",
            shortName: "Wan 3.0",
            providerLabel: "阿里通义",
            priceLabel: "按百炼价格计费",
            badge: "首尾帧 · 含音效",
            summary: "阿里通义视频生成模型，画面稳定且支持 480p/720p/1080p 与首尾帧控制",
            supportsImageToVideo: true,
            supportsLastFrame: true,
            supportsAudio: true,
            defaultResolution: "480p",
            supportedResolutions: ["480p", "720p", "1080p"],
            defaultDuration: 5,
            supportedDurations: [3, 4, 5, 6, 8, 10],
            supportedAspectRatios: ["16:9", "9:16", "1:1", "4:3", "3:4"]
        ),
        VideoModelDescriptor(id: "cogvideox-3", displayName: "智谱 CogVideoX-3", shortName: "CogVideoX-3",
            providerLabel: "智谱", priceLabel: "按智谱价格计费", badge: "首尾帧 · 含音效",
            summary: "支持文字、首帧和首尾帧视频生成", supportsImageToVideo: true, supportsLastFrame: true, supportsAudio: true,
            defaultResolution: "720p", supportedResolutions: ["720p", "1080p"], defaultDuration: 5, supportedDurations: [5, 10],
            supportedAspectRatios: ["16:9", "9:16", "1:1"]),
    ]

    static func model(for id: String) -> VideoModelDescriptor? {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonicalID = switch normalized {
        case "wan", "qwen", "alibaba": wan30Id
        default: normalized
        }
        return all.first { $0.id.lowercased() == canonicalID }
    }
}

// MARK: - Persisted Record & Active Job State

struct GeneratedVideoRecord: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let prompt: String
    let modelId: String
    let modelName: String
    let aspectRatio: String
    let resolution: String
    let durationSeconds: Int
    let width: Int
    let height: Int
    let createdAt: Date
    let fileExtension: String

    var numericAspectRatio: CGFloat {
        if width > 0 && height > 0 {
            return min(1.9, max(0.52, CGFloat(width) / CGFloat(height)))
        }
        return GeneratedImageRecord.parseAspectRatio(aspectRatio)
    }

    func markdownFence() -> String {
        let payload: [String: Any] = [
            "id": id,
            "prompt": prompt,
            "model": modelName,
            "modelId": modelId,
            "aspectRatio": aspectRatio,
            "resolution": resolution,
            "duration": durationSeconds,
            "width": width,
            "height": height,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return "```italk-video\n{\"id\":\"\(id)\"}\n```"
        }
        return "```italk-video\n\(json)\n```"
    }
}

struct ActiveVideoJob: Identifiable, Equatable, Sendable {
    let id: UUID // turnId
    let prompt: String
    let modelId: String
    let modelName: String
    let aspectRatio: String
    let durationSeconds: Int
    let statusText: String
    let startedAt: Date
}

// MARK: - Local Disk Store (Application Support/iTalk/GeneratedVideos)

@MainActor @Observable final class GeneratedVideoStore {
    static let shared = GeneratedVideoStore()

    private(set) var activeJobs: [UUID: ActiveVideoJob] = [:]
    private(set) var turnVideos: [UUID: [String]] = [:]

    @ObservationIgnored private var records: [String: GeneratedVideoRecord] = [:]
    @ObservationIgnored private var revealedIds: Set<String> = []
    @ObservationIgnored private let posterCache = NSCache<NSString, UIImage>()

    func hasRevealed(_ id: String) -> Bool { revealedIds.contains(id) }
    func markRevealed(_ id: String) { revealedIds.insert(id) }
    @ObservationIgnored private let rootDir: URL
    @ObservationIgnored private let indexURL: URL

    private struct IndexPayload: Codable {
        var turnVideos: [String: [String]]
    }

    private init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        rootDir = base.appendingPathComponent("iTalk/GeneratedVideos", isDirectory: true)
        indexURL = rootDir.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        posterCache.countLimit = 24
        loadIndex()
    }

    func setActiveJob(_ job: ActiveVideoJob) { activeJobs[job.id] = job }
    func clearActiveJob(for turnId: UUID) { activeJobs[turnId] = nil }

    func videoURL(for record: GeneratedVideoRecord) -> URL {
        rootDir.appendingPathComponent("\(record.id).\(record.fileExtension)")
    }

    func videoURL(for id: String) -> URL? {
        if let rec = record(for: id) {
            let u = videoURL(for: rec)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        let mp4 = rootDir.appendingPathComponent("\(id).mp4")
        return FileManager.default.fileExists(atPath: mp4.path) ? mp4 : nil
    }

    func posterURL(for id: String) -> URL {
        rootDir.appendingPathComponent("\(id).poster.jpg")
    }

    func record(for id: String) -> GeneratedVideoRecord? {
        if let cached = records[id] { return cached }
        let metaURL = rootDir.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: metaURL),
              let decoded = try? JSONDecoder().decode(GeneratedVideoRecord.self, from: data) else { return nil }
        records[id] = decoded
        return decoded
    }

    func posterImage(for id: String) -> UIImage? {
        if let cached = posterCache.object(forKey: id as NSString) { return cached }
        let url = posterURL(for: id)
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else { return nil }
        posterCache.setObject(img, forKey: id as NSString)
        return img
    }

    func records(forTurn turnId: UUID) -> [GeneratedVideoRecord] {
        (turnVideos[turnId] ?? []).compactMap { record(for: $0) }
    }

    func save(
        videoData: Data,
        prompt: String,
        model: VideoModelDescriptor,
        aspectRatio: String,
        resolution: String,
        durationSeconds: Int,
        turnId: UUID?
    ) async throws -> GeneratedVideoRecord {
        let id = UUID().uuidString.lowercased()
        let fileURL = rootDir.appendingPathComponent("\(id).mp4")
        try videoData.write(to: fileURL, options: .atomic)

        let probe = await Self.extractPosterAndSize(from: fileURL)
        if let poster = probe.poster, let jpg = poster.jpegData(compressionQuality: 0.85) {
            try? jpg.write(to: posterURL(for: id), options: .atomic)
            posterCache.setObject(poster, forKey: id as NSString)
        }
        let width = probe.width > 0 ? probe.width : 854
        let height = probe.height > 0 ? probe.height : 480
        let actualDuration = probe.duration > 0 ? Int(round(probe.duration)) : durationSeconds

        let record = GeneratedVideoRecord(
            id: id,
            prompt: prompt,
            modelId: model.id,
            modelName: model.displayName,
            aspectRatio: aspectRatio,
            resolution: resolution,
            durationSeconds: actualDuration,
            width: width,
            height: height,
            createdAt: .now,
            fileExtension: "mp4"
        )
        let metaData = try JSONEncoder().encode(record)
        try metaData.write(to: rootDir.appendingPathComponent("\(id).json"), options: .atomic)
        records[id] = record
        if let turnId {
            var list = turnVideos[turnId] ?? []
            if !list.contains(id) { list.append(id) }
            turnVideos[turnId] = list
        }
        saveIndex()
        return record
    }

    func saveToPhotoLibrary(videoURL: URL) async throws {
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            throw VideoServiceError.fileMissing
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw VideoServiceError.photoPermissionDenied
        }
        try await Self.commitVideoToPhotoLibrary(at: videoURL)
        RuntimeLogStore.shared.log(.info, category: "video", "视频已保存到系统相册", detail: videoURL.lastPathComponent)
    }

    private nonisolated static func commitVideoToPhotoLibrary(at videoURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .video, fileURL: videoURL, options: options)
            }) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(throwing: VideoServiceError.photoSaveFailed("系统相册未完成保存，请重试。"))
                }
            }
        }
    }

    private static func extractPosterAndSize(from url: URL) async -> (poster: UIImage?, width: Int, height: Int, duration: Double) {
        let asset = AVURLAsset(url: url)
        var width = 0
        var height = 0
        var durationSec = 0.0
        if let tracks = try? await asset.loadTracks(withMediaType: .video), let first = tracks.first {
            if let natural = try? await first.load(.naturalSize),
               let transform = try? await first.load(.preferredTransform) {
                let rect = CGRect(origin: .zero, size: natural).applying(transform)
                width = Int(abs(rect.width).rounded())
                height = Int(abs(rect.height).rounded())
            }
        }
        if let dur = try? await asset.load(.duration), dur.isNumeric {
            durationSec = max(0, CMTimeGetSeconds(dur))
        }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        var poster: UIImage?
        if let cg = try? await gen.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image {
            poster = UIImage(cgImage: cg)
            if width == 0 { width = cg.width }
            if height == 0 { height = cg.height }
        }
        return (poster, width, height, durationSec)
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let payload = try? JSONDecoder().decode(IndexPayload.self, from: data) else { return }
        var turns: [UUID: [String]] = [:]
        for (k, v) in payload.turnVideos {
            if let uuid = UUID(uuidString: k) { turns[uuid] = v }
        }
        turnVideos = turns
    }

    private func saveIndex() {
        let payload = IndexPayload(
            turnVideos: Dictionary(uniqueKeysWithValues: turnVideos.map { ($0.key.uuidString, $0.value) })
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

// MARK: - OpenRouter Asynchronous Video Generation Service

enum VideoServiceError: LocalizedError {
    case missingApiKey
    case unavailableModel
    case invalidResponse(String)
    case httpError(Int, String)
    case generationFailed(String)
    case timedOut
    case fileMissing
    case photoPermissionDenied
    case photoSaveFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingApiKey:
            "视频生成服务尚未开放，开放后需登录 iTalk 账号。"
        case .unavailableModel:
            "所选视频模型未在当前服务区开放，请从模型中心选择可用模型。"
        case .invalidResponse(let detail):
            "视频服务返回异常：\(detail)"
        case .httpError(let code, let detail):
            "视频生成失败（HTTP \(code)）：\(detail)"
        case .generationFailed(let detail):
            "视频生成失败：\(detail)"
        case .timedOut:
            "视频生成等待超时，请稍后重试。"
        case .fileMissing:
            "本地视频文件不存在，无法保存到相册。"
        case .photoPermissionDenied:
            "没有相册写入权限，请在系统「设置 › iTalk › 照片」中允许添加照片和视频。"
        case .photoSaveFailed(let detail):
            "保存视频失败：\(detail)"
        }
    }
}

@MainActor final class VideoGenerationService {
    static let shared = VideoGenerationService()
    static let defaultAspectRatioKey = "italk.video.aspectRatio"
    static let defaultResolutionKey = "italk.video.resolution"
    static let defaultDurationKey = "italk.video.duration"
    static let defaultAudioKey = "italk.video.audio"
    static let linkPreviousKey = "italk.video.linkPrevious"

    private let log = Logger(subsystem: "com.italk.assistant", category: "video-gen")
    private let baseOrigin = "https://dashscope.aliyuncs.com"
    private let submitURL = URL(string: "https://dashscope.aliyuncs.com/api/v1/services/aigc/video-generation/video-synthesis")!
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    var isConfigured: Bool { ImageGenerationService.shared.isConfigured }

    var defaultAspectRatio: String {
        get { UserDefaults.standard.string(forKey: Self.defaultAspectRatioKey) ?? "16:9" }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultAspectRatioKey) }
    }

    var defaultResolution: String {
        get { UserDefaults.standard.string(forKey: Self.defaultResolutionKey) ?? "480p" }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultResolutionKey) }
    }

    var defaultDuration: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: Self.defaultDurationKey)
            return v > 0 ? v : 5
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultDurationKey) }
    }

    var defaultAudioEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.defaultAudioKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.defaultAudioKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultAudioKey) }
    }

    func generate(
        prompt: String,
        requestedModelId: String? = nil,
        aspectRatio: String? = nil,
        resolution: String? = nil,
        durationSeconds: Int? = nil,
        generateAudio: Bool? = nil,
        referenceImages: [Data] = [],
        turnId: UUID? = nil,
        jobUpdate: (@MainActor (String?, String) -> Void)? = nil
    ) async throws -> GeneratedVideoRecord {
        guard let model = VideoModelCatalog.model(for: requestedModelId ?? VideoModelCatalog.defaultModelId) else {
            throw VideoServiceError.unavailableModel
        }
        guard let authorize = ImageGenerationService.shared.authorize else { throw VideoServiceError.missingApiKey }
        let key = try await authorize(model.service)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { throw VideoServiceError.invalidResponse("缺少视频画面描述") }

        let ratio = Self.pickAllowed(aspectRatio ?? defaultAspectRatio, allowed: model.supportedAspectRatios, fallback: "16:9")
        let res = Self.pickAllowed(resolution ?? defaultResolution, allowed: model.supportedResolutions, fallback: model.defaultResolution)
        let dur = Self.pickDuration(durationSeconds ?? defaultDuration, allowed: model.supportedDurations, fallback: model.defaultDuration)
        let startedAt = Date.now

        func updateStatus(_ text: String) {
            jobUpdate?(nil, text)
            guard let turnId else { return }
            GeneratedVideoStore.shared.setActiveJob(
                ActiveVideoJob(
                    id: turnId,
                    prompt: trimmedPrompt,
                    modelId: model.id,
                    modelName: model.displayName,
                    aspectRatio: ratio,
                    durationSeconds: dur,
                    statusText: text,
                    startedAt: startedAt
                )
            )
        }

        updateStatus("正在提交视频任务")
        defer {
            if let turnId { GeneratedVideoStore.shared.clearActiveJob(for: turnId) }
        }

        var input: [String: Any] = ["prompt": trimmedPrompt]
        if !referenceImages.isEmpty && model.supportsImageToVideo {
            var frames: [[String: Any]] = []
            if let first = Self.encodeFrameJPEG(referenceImages[0]) {
                frames.append([
                    "type": "first_frame",
                    "url": "data:image/jpeg;base64,\(first.base64EncodedString())",
                ])
            }
            if referenceImages.count >= 2 && model.supportsLastFrame,
               let second = Self.encodeFrameJPEG(referenceImages[1]) {
                frames.append([
                    "type": "last_frame",
                    "url": "data:image/jpeg;base64,\(second.base64EncodedString())",
                ])
            }
            if !frames.isEmpty { input["media"] = frames }
        }
        var body: [String: Any] = ["model": model.id, "input": input,
            "parameters": ["ratio": referenceImages.isEmpty ? ratio : "adaptive", "resolution": res.uppercased(), "duration": dur, "audio": generateAudio ?? defaultAudioEnabled]]
        if model.service == .zhipu {
            let dimensions = ratio == "1:1" ? "1024x1024" : (ratio == "9:16" ? (res == "1080p" ? "1080x1920" : "720x1280") : (res == "1080p" ? "1920x1080" : "1280x720"))
            body = ["model": model.id, "prompt": String(trimmedPrompt.suffix(512)), "size": dimensions, "duration": dur, "with_audio": generateAudio ?? defaultAudioEnabled]
            let frames = referenceImages.prefix(2).compactMap { Self.encodeFrameJPEG($0)?.base64EncodedString() }
            if frames.count == 1 { body["image_url"] = frames[0] }
            if frames.count == 2 { body["image_url"] = frames }
        }
        if model.service == .minimax || model.service == .volcengine {
            var content: [[String: Any]] = [["type": "text", "text": trimmedPrompt]]
            for (index, frame) in referenceImages.prefix(2).enumerated() {
                guard let jpeg = Self.encodeFrameJPEG(frame) else { throw VideoServiceError.invalidResponse("无法读取参考帧") }
                content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"], "role": index == 0 ? "first_frame" : "last_frame"])
            }
            body = ["model": model.id, "content": content, "ratio": referenceImages.isEmpty ? ratio : "adaptive", "resolution": model.service == .minimax ? res.uppercased() : res.lowercased(), "duration": dur, "generate_audio": generateAudio ?? defaultAudioEnabled]
        }
        let endpoint: URL
        switch model.service {
        case .zhipu: endpoint = URL(string: "https://open.bigmodel.cn/api/paas/v4/videos/generations")!
        case .volcengine: endpoint = model.service.baseURL.appending(path: "contents/generations/tasks")
        case .minimax: endpoint = URL(string: "https://api.minimax.cn/v2/video_generation")!
        default: endpoint = submitURL
        }
        var submitReq = makeRequest(url: endpoint, key: key, method: "POST")
        if model.service == .dashscope { submitReq.setValue("enable", forHTTPHeaderField: "X-DashScope-Async") }
        submitReq.httpBody = try JSONSerialization.data(withJSONObject: body)

        RuntimeLogStore.shared.log(.info, category: "video", "提交视频生成任务（\(model.displayName)）", detail: "model=\(model.id) res=\(res) dur=\(dur)s ratio=\(ratio) frames=\(referenceImages.count)")

        let (submitData, submitResp) = try await session.data(for: submitReq)
        guard let http = submitResp as? HTTPURLResponse else {
            throw VideoServiceError.invalidResponse("无 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let errText = Self.extractErrorMessage(from: submitData) ?? String(data: submitData.prefix(240), encoding: .utf8) ?? "未知错误"
            RuntimeLogStore.shared.log(.error, category: "video", "提交视频任务失败 HTTP \(http.statusCode)", detail: errText)
            throw VideoServiceError.httpError(http.statusCode, errText)
        }
        guard let submitObj = try? JSONSerialization.jsonObject(with: submitData) as? [String: Any] else { throw VideoServiceError.invalidResponse("返回缺少任务 ID") }
        let taskID: String?
        switch model.service {
        case .zhipu, .volcengine: taskID = submitObj["id"] as? String
        case .minimax: taskID = submitObj["task_id"] as? String
        default: taskID = (submitObj["output"] as? [String: Any])?["task_id"] as? String
        }
        guard let jobId = taskID, jobId.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil else {
            throw VideoServiceError.invalidResponse("返回缺少任务 ID")
        }

        jobUpdate?(jobId, "供应商已接受任务")
        let pollingURL: URL
        switch model.service {
        case .zhipu: pollingURL = URL(string: "https://open.bigmodel.cn/api/paas/v4/async-result/\(jobId)")!
        case .volcengine: pollingURL = model.service.baseURL.appending(path: "contents/generations/tasks/\(jobId)")
        case .minimax: pollingURL = URL(string: "https://api.minimax.cn/v2/query/video_generation/\(jobId)")!
        default: pollingURL = resolveURL("/api/v1/tasks/\(jobId)")
        }
        updateStatus("正在生成视频")

        let deadline = Date.now.addingTimeInterval(1200)
        var videoURL: URL?

        while Date.now < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(model.service == .minimax ? 10 : 4))
            try Task.checkCancellation()

            let pollReq = makeRequest(url: pollingURL, key: key, method: "GET")
            let (pollData, pollResp) = try await session.data(for: pollReq)
            guard let pollHTTP = pollResp as? HTTPURLResponse else { continue }
            guard (200..<300).contains(pollHTTP.statusCode) else {
                if pollHTTP.statusCode >= 500 || pollHTTP.statusCode == 429 { continue }
                let msg = Self.extractErrorMessage(from: pollData) ?? "轮询失败"
                throw VideoServiceError.httpError(pollHTTP.statusCode, msg)
            }
            guard let pollObj = try? JSONSerialization.jsonObject(with: pollData) as? [String: Any] else { continue }
            let output = model.service == .minimax ? (pollObj["task"] as? [String: Any] ?? [:]) : (model.service == .zhipu || model.service == .volcengine ? pollObj : (pollObj["output"] as? [String: Any] ?? [:]))
            let status = ((output["task_status"] as? String) ?? (output["status"] as? String) ?? "").lowercased()

            if status == "completed" || status == "succeeded" || status == "success" {
                let raw: String?
                switch model.service {
                case .zhipu: raw = (output["video_result"] as? [[String: Any]])?.first?["url"] as? String
                case .minimax: raw = (output["content"] as? [String: Any])?["url"] as? String
                case .volcengine: raw = (output["content"] as? [String: Any])?["video_url"] as? String
                default: raw = output["video_url"] as? String
                }
                if let raw, let url = URL(string: raw), url.scheme == "https" { videoURL = url }
                break
            }
            if status == "failed" || status == "fail" || status == "cancelled" || status == "expired" {
                let err = (output["message"] as? String) ?? "状态为 \(status)"
                throw VideoServiceError.generationFailed(err)
            }
            if let pct = pollObj["progress"] as? Double, pct > 0 {
                let percent = pct <= 1.0 ? Int((pct * 100).rounded()) : Int(pct.rounded())
                updateStatus("正在生成视频 · \(min(99, max(1, percent)))%")
            } else if status == "pending" || status == "queued" {
                updateStatus("视频排队中")
            } else {
                updateStatus("正在渲染视频")
            }
        }

        guard let videoURL else { throw Date.now >= deadline ? VideoServiceError.timedOut : VideoServiceError.invalidResponse("返回缺少视频地址") }

        updateStatus("正在下载视频")
        let (videoData, downloadResponse) = try await session.data(from: videoURL)
        guard let downloadHTTP = downloadResponse as? HTTPURLResponse, (200..<300).contains(downloadHTTP.statusCode), videoData.count > 1024 else { throw VideoServiceError.invalidResponse("视频下载失败") }
        let record = try await GeneratedVideoStore.shared.save(
            videoData: videoData,
            prompt: trimmedPrompt,
            model: model,
            aspectRatio: ratio,
            resolution: res,
            durationSeconds: dur,
            turnId: turnId
        )
        RuntimeLogStore.shared.log(.info, category: "video", "视频生成完成（\(model.displayName)）", detail: "id=\(record.id.prefix(8)) \(record.width)x\(record.height) \(record.durationSeconds)s")
        return record
    }

    private func makeRequest(url: URL, key: String, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://italk.app", forHTTPHeaderField: "HTTP-Referer")
        req.setValue("iTalk", forHTTPHeaderField: "X-Title")
        return req
    }

    private func resolveURL(_ raw: String) -> URL {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://"), let u = URL(string: raw) {
            return u
        }
        let path = raw.hasPrefix("/") ? raw : "/\(raw)"
        return URL(string: baseOrigin + path) ?? submitURL
    }

    private static func encodeFrameJPEG(_ raw: Data) -> Data? {
        guard let image = UIImage(data: raw) else { return raw }
        let maxSide: CGFloat = 1280
        let scale = min(1.0, maxSide / max(image.size.width, image.size.height, 1))
        let target = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.86) ?? raw
    }

    private static func pickAllowed(_ raw: String, allowed: [String], fallback: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowed.contains(cleaned) { return cleaned }
        return allowed.contains(fallback) ? fallback : (allowed.first ?? fallback)
    }

    private static func pickDuration(_ raw: Int, allowed: [Int], fallback: Int) -> Int {
        if allowed.contains(raw) { return raw }
        if let nearest = allowed.min(by: { abs($0 - raw) < abs($1 - raw) }) { return nearest }
        return fallback
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty { return msg }
        if let err = obj["error"] as? String, !err.isEmpty { return err }
        if let msg = obj["message"] as? String, !msg.isEmpty { return msg }
        return nil
    }
}
