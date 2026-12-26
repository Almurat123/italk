import Foundation
import AgentRuntime

/// Built-in creative skill and tools so text models (DeepSeek V4.1 Flash, local Qwen3.5) can generate and edit images
enum ImageGenerationSkill {
    static let skill = Skill(
        id: "image_generation",
        name: "AI 图像生成与编辑",
        summary: "当用户要求画图、生成配图、设计海报、或修改已有图片时，调用 generate_image 或 edit_image 工具生成原生图片（先 read_skill 看用法）",
        instructions: instructions,
        toolNames: ["generate_image", "edit_image"],
        category: nil,
        brief: brief
    )

    static let brief = #"""
    用途：当用户要求“画一张图 / 生成图片 / 做海报 / 修改刚才那张图 / 把图里某处改成……”时使用。
    工具：
    - generate_image(prompt, aspect_ratio?, model?)：文生图。prompt 写清楚主体、构图、光线与风格。
    - edit_image(prompt, image_id?, aspect_ratio?, model?)：图生图。自动读取本对话最近生成或用户发送的图片。
    把本轮结果标记单独一行放在对应的说明旁。不要复述提示词或另外附上相同图片。
    """#

    static let instructions = #"""
    用途：在对话里生成和展示图片，并通过多轮对话修改图片。

    何时调用：
    - 用户明确要求画图、生成插画/壁纸/头像/海报/示意图 → 调用 `generate_image`。
    - 用户要求修改本对话里刚生成的图片或用户刚发来的照片（如换背景、改颜色、换风格、增删元素）→ 调用 `edit_image`。
    - 仅询问概念或不需要出图时不要调用。

    参数建议：
    - `prompt`：写出清晰具体的视觉描述（主体、场景、光线、材质、构图、色调）；若画面中需要中文文字，把准确文案写进引号里。
    - `aspect_ratio`：按用途选择 `"1:1"`（头像/通用）、`"3:4"`（海报/人像）、`"9:16"`（手机壁纸）、`"16:9"`（横版封面/壁纸）、`"4:3"`（插画）。
    - `model`：不传时使用当前选中的图像模型；也可传 `"qwen"`。

    回复原则：
    - 图像卡片会自动在气泡中以渐进清晰动效呈现，并支持点击全屏查看、保存到相册和涂抹编辑。
    - 图片生成后把对应的结果标记单独放在相关说明旁。不要编造图片链接。
    """#

    static func tools(
        preferredModelId: @escaping @Sendable () async -> String?,
        latestAttachmentData: @escaping @Sendable (UUID) async -> Data?
    ) -> [any AgentTool] {
        [
            GenerateImageTool(preferredModelId: preferredModelId),
            EditImageTool(preferredModelId: preferredModelId, latestAttachmentData: latestAttachmentData),
        ]
    }
}

struct GenerateImageTool: AgentTool {
    let spec = ToolSpec(
        name: "generate_image",
        description: "用通义模型根据描述生成图片并在聊天中展示",
        parameters: [
            "prompt": ParamSpec(.string, "详细的画面描述（主体、构图、光线、风格、色彩）", maxLength: 2000),
            "aspect_ratio": ParamSpec(.string, "比例：1:1、3:4、4:3、16:9、9:16，默认 1:1", required: false, enumValues: ["1:1", "3:4", "4:3", "16:9", "9:16"]),
            "model": ParamSpec(.string, "可选模型：qwen（通义）", required: false),
        ],
        permission: .readOnly,
        capability: .web,
        timeoutSeconds: 120
    )

    let preferredModelId: @Sendable () async -> String?

    func execute(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput {
        guard let prompt = arguments["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
            throw ToolFailure("缺少图像描述 prompt", retryable: false)
        }
        let ratio = arguments["aspect_ratio"]?.string
        let requestedModel = arguments["model"]?.string
        let fallbackModel = await preferredModelId()
        let scope = await AgentPlatform.shared.runScope(for: context.runId)
        do {
            let record = try await ImageGenerationService.shared.generate(
                prompt: prompt,
                aspectRatio: ratio,
                requestedModelId: requestedModel ?? fallbackModel,
                turnId: scope.turnId,
                conversationId: scope.conversationId
            )
            let fence = record.markdownFence()
            return ToolOutput(
                value: .object([
                    "image_id": .string(record.id),
                    "model": .string(record.modelName),
                    "model_id": .string(record.modelId),
                    "aspect_ratio": .string(record.aspectRatio),
                    "width": .number(Double(record.width)),
                    "height": .number(Double(record.height)),
                    "markdown_block": .string(fence),
                    "note": .string("图片已生成。在对应说明旁插入本轮结果标记。"),
                ]),
                summary: "已用 \(record.modelName) 生成图片（\(record.width)×\(record.height)）"
            )
        } catch ImageServiceError.unavailableModel {
            throw ToolFailure(ImageServiceError.unavailableModel.localizedDescription, retryable: false)
        } catch {
            throw ToolFailure(error.localizedDescription, retryable: true)
        }
    }
}

struct EditImageTool: AgentTool {
    let spec = ToolSpec(
        name: "edit_image",
        description: "用豆包或通义模型修改当前对话生成或用户发送的图片",
        parameters: [
            "prompt": ParamSpec(.string, "具体修改说明（改什么、保留什么）", maxLength: 2000),
            "image_id": ParamSpec(.string, "可选：要修改的图片 ID，省略则自动选用本对话最新图片", required: false),
            "aspect_ratio": ParamSpec(.string, "比例：1:1、3:4、4:3、16:9、9:16", required: false, enumValues: ["1:1", "3:4", "4:3", "16:9", "9:16"]),
            "model": ParamSpec(.string, "可选图生图模型：qwen（通义）", required: false),
        ],
        permission: .readOnly,
        capability: .web,
        timeoutSeconds: 120
    )

    let preferredModelId: @Sendable () async -> String?
    let latestAttachmentData: @Sendable (UUID) async -> Data?

    func execute(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput {
        guard let prompt = arguments["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
            throw ToolFailure("缺少修改说明 prompt", retryable: false)
        }
        let requestedId = arguments["image_id"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ratioArg = arguments["aspect_ratio"]?.string
        let requestedModel = arguments["model"]?.string
        let fallbackModel = await preferredModelId()
        let scope = await AgentPlatform.shared.runScope(for: context.runId)

        var sourceId: String?
        var sourceData: Data?
        var fallbackRatio: String?

        if let id = requestedId, !id.isEmpty {
            let loaded = await MainActor.run { (GeneratedImageStore.shared.imageData(for: id), GeneratedImageStore.shared.record(for: id)?.aspectRatio) }
            sourceData = loaded.0
            fallbackRatio = loaded.1
            sourceId = id
        }
        if sourceData == nil, let convId = scope.conversationId {
            let latestGen = await MainActor.run { () -> (String, Data, String)? in
                guard let rec = GeneratedImageStore.shared.latestRecord(forConversation: convId),
                      let bytes = GeneratedImageStore.shared.imageData(for: rec.id) else { return nil }
                return (rec.id, bytes, rec.aspectRatio)
            }
            if let latestGen {
                sourceId = latestGen.0
                sourceData = latestGen.1
                fallbackRatio = latestGen.2
            }
        }
        if sourceData == nil, let convId = scope.conversationId {
            sourceData = await latestAttachmentData(convId)
        }
        guard let refBytes = sourceData else {
            throw ToolFailure("当前对话还没有可修改的图片，请先生成一张图片或上传照片。", retryable: false)
        }

        do {
            let record = try await ImageGenerationService.shared.generate(
                prompt: prompt,
                aspectRatio: ratioArg ?? fallbackRatio,
                requestedModelId: requestedModel ?? fallbackModel,
                referenceImages: [refBytes],
                sourceImageId: sourceId,
                turnId: scope.turnId,
                conversationId: scope.conversationId
            )
            let fence = record.markdownFence()
            return ToolOutput(
                value: .object([
                    "image_id": .string(record.id),
                    "model": .string(record.modelName),
                    "model_id": .string(record.modelId),
                    "aspect_ratio": .string(record.aspectRatio),
                    "width": .number(Double(record.width)),
                    "height": .number(Double(record.height)),
                    "markdown_block": .string(fence),
                    "note": .string("修改后的图片已生成。在对应说明旁插入本轮结果标记。"),
                ]),
                summary: "已用 \(record.modelName) 修改图片（\(record.width)×\(record.height)）"
            )
        } catch ImageServiceError.unavailableModel {
            throw ToolFailure(ImageServiceError.unavailableModel.localizedDescription, retryable: false)
        } catch {
            throw ToolFailure(error.localizedDescription, retryable: true)
        }
    }
}
