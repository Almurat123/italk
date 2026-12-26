import Foundation
import AgentRuntime

/// Built-in video generation skill and tool so text models can create short videos directly during chat.
enum VideoGenerationSkill {
    static let skill = Skill(
        id: "video_generation",
        name: "AI 视频生成",
        summary: "当用户要求生成短视频、把图片做成动画或镜头片段时，调用 generate_video 工具生成可播放视频（长任务异步提交，可查询进度）",
        instructions: instructions,
        toolNames: ["generate_video", "video_job_status"],
        category: nil,
        brief: brief
    )

    static let brief = #"""
    用途：当用户明确要求“生成一段视频 / 做个短视频 / 让这张图动起来”时使用。
    工具：
    - generate_video(prompt, duration?, aspect_ratio?, resolution?, use_latest_image?, model?)：文生视频或图生视频。默认生成 480p、5 秒的视频。
    提交后告知正在处理，不要重复调用；使用 video_job_status(job_id) 查询。成功后把本轮视频结果标记放在对应说明旁。
    """#

    static let instructions = #"""
    用途：在对话中根据画面与镜头描述生成原生短视频，支持文生视频和基于对话最新图片的图生视频。

    何时调用：
    - 用户明确要求生成视频、动画片段、让某张图片动起来 → 调用 `generate_video`。
    - 只是讨论视频脚本、分镜或拍摄建议时不要调用。

    参数建议：
    - `prompt`：描述清晰的主体动作、镜头运动（如缓缓推进、航拍环绕）、光线与氛围。
    - `duration`：默认 `5` 秒（省费且出片快），也可按需设 `4`、`5`、`8`、`10`。
    - `aspect_ratio`：横屏 `"16:9"`、竖屏短视频 `"9:16"`、方形 `"1:1"`。
    - `resolution`：默认 `"480p"`，要求高清时再传 `"720p"`。
    - `use_latest_image`：若用户要求“让刚才那张图动起来”，设为 `true`。
    - `model`：不传时使用当前选中的视频模型；也可传 `"wan"`。
    """#

    static func tools(
        preferredModelId: @escaping @Sendable () async -> String?,
        latestAttachmentData: @escaping @Sendable (UUID) async -> Data?
    ) -> [any AgentTool] {
        [GenerateVideoTool(preferredModelId: preferredModelId, latestAttachmentData: latestAttachmentData), VideoJobStatusTool()]
    }
}

struct GenerateVideoTool: AgentTool {
    let spec = ToolSpec(
        name: "generate_video",
        description: "异步提交短视频生成任务；可能产生费用，完成后在原聊天播放，返回可查询的 jobId",
        parameters: [
            "prompt": ParamSpec(.string, "详细的镜头与动态画面描述", maxLength: 2000),
            "duration": ParamSpec(.integer, "时长（秒），默认 5 秒", required: false),
            "aspect_ratio": ParamSpec(.string, "画幅比例：16:9、9:16、1:1、4:3、3:4", required: false, enumValues: ["16:9", "9:16", "1:1", "4:3", "3:4"]),
            "resolution": ParamSpec(.string, "清晰度：480p（最省钱，默认）、720p", required: false, enumValues: ["480p", "720p"]),
            "use_latest_image": ParamSpec(.boolean, "是否使用本对话最近的图片作为首帧进行图生视频", required: false),
            "model": ParamSpec(.string, "可选模型：wan（通义万相）", required: false),
        ],
        permission: .confirmBeforeAction,
        capability: .web,
        timeoutSeconds: 30
    )

    let preferredModelId: @Sendable () async -> String?
    let latestAttachmentData: @Sendable (UUID) async -> Data?

    func execute(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput {
        guard let prompt = arguments["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
            throw ToolFailure("缺少视频描述 prompt", retryable: false)
        }
        let duration = arguments["duration"]?.number.map { Int($0) }
        let ratio = arguments["aspect_ratio"]?.string
        let resolution = arguments["resolution"]?.string
        let useImage = arguments["use_latest_image"]?.bool ?? false
        let requestedModel = arguments["model"]?.string
        let fallbackModel = await preferredModelId()
        let scope = await AgentPlatform.shared.runScope(for: context.runId)

        var refs: [Data] = []
        if useImage, let convId = scope.conversationId {
            if let genBytes = await MainActor.run(body: { () -> Data? in
                guard let rec = GeneratedImageStore.shared.latestRecord(forConversation: convId) else { return nil }
                return GeneratedImageStore.shared.imageData(for: rec.id)
            }) {
                refs.append(genBytes)
            } else if let att = await latestAttachmentData(convId) {
                refs.append(att)
            }
        }

        guard let conversation = context.conversationId else { throw ToolFailure("缺少视频所属对话", retryable: false) }
        if useImage && refs.isEmpty { throw ToolFailure("没有可用的参考图片，未提交视频任务", retryable: false, code: "not_found") }
        return try await VideoAgentJobs.shared.submit(key: context.idempotencyKey, conversation: conversation, turn: scope.turnId,
                                                       prompt: prompt, model: requestedModel ?? fallbackModel, ratio: ratio,
                                                       resolution: resolution, duration: duration, refs: refs)
    }

    func reconcile(idempotencyKey: String) async -> ToolOutput? {
        await VideoAgentJobs.shared.receipt(key: idempotencyKey)
    }
}

private struct VideoJobStatusTool: AgentTool {
    let spec = ToolSpec(name: "video_job_status", description: "查询本对话已提交的视频任务，返回真实进度、结果或中断状态",
                        parameters: ["job_id": .init(.string, "generate_video 返回的 jobId")],
                        permission: .readOnly, capability: .web, dataClass: .personal)
    func execute(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput {
        guard let conversation = context.conversationId, let id = arguments["job_id"]?.string else {
            throw ToolFailure("缺少视频任务 ID", retryable: false, code: "invalid_arguments")
        }
        return try await VideoAgentJobs.shared.status(id: id, conversation: conversation)
    }
}

/// The local receipt survives model interruption and app relaunch. Provider polling is performed by the existing
/// service, not by the model. A killed process leaves an interrupted receipt; it must never resubmit a paid request.
@MainActor private final class VideoAgentJobs {
    static let shared = VideoAgentJobs()
    private struct Entry: Codable {
        var id: String
        var key: String
        var conversation: UUID
        var turn: UUID?
        var state: String
        var progress: String
        var providerId: String?
        var videoId: String?
    }
    private var entries: [Entry] = []
    private var tasks: [String: Task<Void, Never>] = [:]
    private let url: URL
    private init() {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iTalk", isDirectory: true)
        url = root.appendingPathComponent("video-agent-jobs.json")
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
            for i in entries.indices where entries[i].state == "running" {
                entries[i].state = "interrupted"
                entries[i].progress = "应用进程已中断，供应商结果未知，不自动重新提交"
            }
        }
    }
    private func persist(_ next: [Entry]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        entries = next
    }
    private func update(_ id: String, _ body: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var next = entries; body(&next[index])
        // In-memory progress still reflects the provider. Failure to persist must not trigger a second submission.
        do { try persist(next) } catch { entries = next }
    }
    private func output(_ entry: Entry) -> ToolOutput {
        var fields: [String: JSONValue] = ["jobId": .string(entry.id), "state": .string(entry.state), "progress": .string(entry.progress),
                                            "completed": .bool(entry.state == "completed")]
        if let providerId = entry.providerId { fields["providerJobId"] = .string(providerId) }
        if let videoId = entry.videoId, let record = GeneratedVideoStore.shared.record(for: videoId), GeneratedVideoStore.shared.videoURL(for: videoId) != nil {
            fields["video_id"] = .string(videoId)
            fields["markdown_block"] = .string(record.markdownFence())
        } else {
            fields["completed"] = .bool(false)
            if entry.state == "completed" { fields["state"] = .string("result_unavailable") }
        }
        if ["failed", "interrupted", "result_unavailable"].contains(fields["state"]?.string ?? "") { fields["ok"] = .bool(false) }
        return ToolOutput(value: .object(fields), summary: entry.progress, externalId: entry.id)
    }
    func receipt(key: String) -> ToolOutput? { entries.first(where: { $0.key == key }).map(output) }
    func status(id: String, conversation: UUID) throws -> ToolOutput {
        guard let entry = entries.first(where: { $0.id == id && $0.conversation == conversation }) else {
            throw ToolFailure("没有本对话的视频任务", retryable: false, code: "not_found")
        }
        return output(entry)
    }
    func submit(key: String, conversation: UUID, turn: UUID?, prompt: String, model: String?, ratio: String?, resolution: String?, duration: Int?, refs: [Data]) throws -> ToolOutput {
        if let prior = entries.first(where: { $0.key == key && $0.conversation == conversation }) { return output(prior) }
        if let pending = entries.first(where: { $0.conversation == conversation && $0.state == "running" }) { return output(pending) }
        guard tasks.count < 4 else { throw ToolFailure("视频生成队列已满", retryable: false) }
        let id = UUID().uuidString
        let entry = Entry(id: id, key: key, conversation: conversation, turn: turn, state: "running", progress: "视频任务已在本机排队，尚未确认供应商接受")
        let active = entries.filter { $0.state == "running" }
        let terminal = entries.filter { $0.state != "running" }
        try persist(active + Array(terminal.suffix(199 - active.count)) + [entry])
        tasks[id] = Task { @MainActor in
            defer { tasks[id] = nil }
            do {
                let record = try await VideoGenerationService.shared.generate(prompt: prompt, requestedModelId: model, aspectRatio: ratio,
                    resolution: resolution, durationSeconds: duration, referenceImages: refs, turnId: turn,
                    jobUpdate: { providerId, progress in
                        self.update(id) { if let providerId { $0.providerId = providerId }; $0.progress = progress }
                    })
                self.update(id) { $0.state = "completed"; $0.progress = "视频已生成并保存"; $0.videoId = record.id }
            } catch {
                self.update(id) { $0.state = "failed"; $0.progress = "视频任务未取得结果；可能已经提交，请勿自动重试" }
            }
        }
        return output(entry)
    }
}
