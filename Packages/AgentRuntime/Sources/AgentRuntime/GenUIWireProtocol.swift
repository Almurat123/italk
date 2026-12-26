import Foundation

/// Presentation-only protocol. A model proposes a typed JSON document through
/// the provider's tool-call transport; the runtime validates and serializes it.
/// No device tool is registered or executed for this presentation operation.
public enum GenUIWireProtocol {
    public static let name = "present_ui"
    // IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). One presentation
    // transport, independent of the provider and of the answer's subject.
    public static let spec = ToolSpec(name: name,
        description: "提交由你编写的交互界面，可和正文逐段穿插。每次一份完整文档。只负责呈现，不执行设备操作。",
        parameters: [
            "document": ParamSpec(.object, "原生 {id,state?,theme?,root:{type,...}} 或 {format:'html'|'svg',source:完整源码字符串}。视觉和交互由你定义。"),
            "dry_run": ParamSpec(.boolean, "只检查不发布。支持预览的客户端可回报初始布局；以 rendered 和 errors 为准。", required: false),
            "independent": ParamSpec(.boolean, "同批只提交不依赖未返回工具数据的独立界面；实际结果界面仍须等待", required: false)
        ], permission: .readOnly, capability: .runtime)

    // IT-1224-CARDS (GenUIProjection.swift). Use one source for computed labels and totals.
    public static let instruction = """
    用 present_ui(document:对象) 提交原生视图树，或 {format:"html"或"svg",source:"完整源码"}。也可直接在正文中写相应围栏。每个界面只交付一次。数据要等真实工具返回；同批独立的界面可 independent:true。需要检验复杂界面时可先 dry_run:true，根据 errors 修订再提交；rendered:false 仅代表结构检查或无法测量，不声称已运行。衍生数值与文字使用同一数据源，区分未知、演示、实测和用户选择。
    """

    public static let layoutInstruction = """
    自己设计每条回答的内容顺序、视觉和交互。纯文字足够时直接作答。需要探索或操作时，在相关段落之间直接写可用的界面，按需混合多种形式。让交互改变对应的图形、计算或选择。避免重复标题、固定面板和装饰性工具栏。不把授权或设备结果画成已确认。
    从上下文判断用户要操作的对象，让对象本身成为主要操作区，布局体现它们的空间、顺序或依赖关系。不要把不同任务都套进一组卡片。连续操作时，后续步骤基于前面的选择，能回头修改、撤销和处理无解，所有相关视图同步更新。追问只改需要改变的部分。手机上尽量给小图形留足不重叠的触控热区（约 44pt），必要时另提供容易点按的入口。
    用户需要看懂形状、关系或运动时，即使没点名要图，也可以直接在解释中自绘。用路径、曲线、图层和标注画出关键对象，优先让图本身说明问题，避免用字符画、图标或纵向清单代替图。画关系时用空间位置和连线表达层次，细节可按需展开，保留全局方位。手绘风格落实到轮廓和笔触。交互变化时从同一状态推导几何、箭头和读数，检查两端和中间位置的连接、遮挡与标签可读性。
    • italk-ui 围栏写 JSON {id,state?,theme?,root}，原生视图可渐进显示。可组合 stack、row、flow、grid、layers、canvas 自绘、pressable、控件；布局 spacing、align，theme 或局部 appearance 可设 accent、series、background、foreground、padding、radius、border、borderWidth；颜色可用 #RRGGBB、{light,dark}、{{表达式}}。默认内联。state、bind、visible、action 实现本地联动。下一轮复用 id，按需用 inheritState:["x"] 继承已编辑的同类数值滑块、步进或开关。scale(min,max,unit,markers:[{label,value,color}])、metric(style:hero|inline)、comparison(items,bind?,showScale?,showDifference?) 均可选，显式设计标尺与颜色。保留零值和未知值。
    • italk-html 围栏直接写自包含 HTML/CSS/JS，可自行编写任意布局、事件、局部算法、图形与动画。italk-svg 围栏放矢量图。内容在聊天中按可用宽度展示，自然高度，窄屏不横向溢出。界面直接融入聊天，画布以外优先透明背景，不必套卡。HTML 用 :root{color-scheme:light dark} 和 CanvasText，若自定填色或文字色，用 @media(prefers-color-scheme:dark) 同时适配背景、文字、控件和图表。不要依赖联网、外部脚本或直接系统权限。
    连续编辑的 HTML 离屏后可能被重建。为作品选唯一的 <html data-italk-id="…">（1–64 位英数字、减号或下划线），初始化先读 window.italkBridge?.getState?.()，校验后恢复，缺失才用默认值。用户每次修改后立即用 window.italkBridge?.setState?.({...}) 存完整非敏感进度（JSON 对象，16 KiB 以内），初次绘制不要覆盖旧进度。连续拖动或动画只在关键变化、暂停和结束时保存，不逐帧写入。修订同一作品沿用 id、字段和已有选择，按新规则重新计算。状态仅在本机临时可用，不假设你能读到用户未发来的操作。
    """

    public static func canonical(_ value: JSONValue) -> String? {
        guard value.compactString.utf8.count <= 200_000 else { return nil }
        if let web = AuthoredWebDocument(value) { return web.encoded }
        if AuthoredWebDocument.isWeb(value) { return nil }
        let canonicalValue = normalizeDocument(value)
        let raw = canonicalValue.compactString
        guard raw.utf8.count <= 200_000,
              let ui = try? JSONDecoder().decode(UIValue.self, from: Data(raw.utf8)),
              let doc = GenUIDocument(ui, fallbackId: GenUIDocument.stableId(raw)) else { return nil }
        guard permitsInteraction(ui, document: doc) else { return nil }
        // Preserve authored data and all component properties. The renderer's
        // existing normalizer remains the source of truth for aliases.
        return raw
    }

    // IT1225-UIReality (apps/UITests/AssistantUITests.swift). A saved or nested
    // fence can reach a renderer without going through the latest Runner.
    // Check the source tree too, before normalization can discard invalid nodes.
    public static func permitsInteraction(_ ui: UIValue, document doc: GenUIDocument) -> Bool {
        if let array = ui.array {
            guard !array.isEmpty, array.allSatisfy({ validateTree($0) }) else { return false }
        } else {
            let original = ui["type"] != nil ? ui : (ui["root"] ?? ui["view"] ?? ui["body"])
            guard let original, validateTree(original) else { return false }
        }
        let report = GenUIValidator.audit(doc)
        guard GenUIProjection.issue(doc.root) == nil, report.nodeCount > 0, report.nodeCount <= GenUIDocument.maxNodes,
              report.unknownTypes.isEmpty, report.unknownFunctions.isEmpty else { return false }
        return true
    }

    /// The wire protocol and renderer share a deterministic compatibility pass.
    /// Only known data-row aliases are normalized; real children/actions are
    /// never discarded to turn an invalid actionable tree into a valid one.
    public static func normalizeDocument(_ value: JSONValue) -> JSONValue {
        func node(_ value: JSONValue, depth: Int = 0) -> JSONValue {
            guard depth < 18, var object = value.object, let type = object["type"]?.string else { return value }
            let kind = GenUINormalizer.canonicalType(type)
            let dataRows: Set<String> = ["steps", "list", "keyvalue"]
            if dataRows.contains(kind), object["items"] == nil,
               let children = object["children"]?.array, !children.isEmpty,
               children.allSatisfy({ item in
                   item.object != nil && item["type"] == nil && item["children"] == nil && item["template"] == nil &&
                   item["action"] == nil && item["onTap"] == nil
               }) {
                object["items"] = .array(children); object["children"] = nil
            }
            if let rows = object["items"]?.array, dataRows.contains(kind) {
                object["items"] = .array(rows.map { item in
                    guard var row = item.object else { return item }
                    func alias(_ old: String, _ new: String) {
                        if row[new] == nil { row[new] = row[old] }
                    }
                    if kind == "keyvalue" { alias("key", "label") }
                    if kind == "steps" { alias("description", "detail"); alias("label", "title") }
                    return .object(row)
                })
            }
            if let children = object["children"]?.array { object["children"] = .array(children.map { node($0, depth: depth + 1) }) }
            if let template = object["template"] { object["template"] = node(template, depth: depth + 1) }
            if kind == "tabs" {
                for key in ["tabs", "items"] {
                    if let tabs = object[key]?.array {
                        object[key] = .array(tabs.map { tab in
                            guard var fields = tab.object else { return tab }
                            if let children = fields["children"]?.array { fields["children"] = .array(children.map { node($0, depth: depth + 1) }) }
                            return .object(fields)
                        })
                    }
                }
            }
            if kind == "table", let rows = object["rows"]?.array {
                object["rows"] = .array(rows.map { row in
                    guard let cells = row.array else { return row }
                    return .array(cells.map { node($0, depth: depth + 1) })
                })
            }
            return .object(object)
        }
        if let array = value.array { return .array(array.map { node($0) }) }
        guard var doc = value.object else { return value }
        if doc["type"] != nil { return node(value) }
        for key in ["root", "view", "body"] where doc[key] != nil {
            doc[key] = node(doc[key]!)
        }
        return .object(doc)
    }

    private static func validateTree(_ value: UIValue, depth: Int = 0) -> Bool {
        guard depth < 18, case .object(let node) = value,
              let type = node["type"]?.string,
              GenUINormalizer.canonicalTypes.contains(GenUINormalizer.canonicalType(type)) else { return false }
        if let children = node["children"] {
            guard let list = children.array, list.count <= 500,
                  list.allSatisfy({ validateTree($0, depth: depth + 1) }) else { return false }
        }
        if let template = node["template"], !validateTree(template, depth: depth + 1) { return false }
        // IT1225-COMPOSE. Embedded table controls are ordinary child nodes.
        if GenUINormalizer.canonicalType(type) == "table", let rows = node["rows"]?.array {
            for row in rows {
                for cell in row.array ?? [] where cell["type"] != nil {
                    guard validateTree(cell, depth: depth + 1) else { return false }
                }
            }
        }
        for key in ["action", "onTap"] {
            if let action = node[key], !validateAction(action) { return false }
        }
        if ["steps", "keyvalue", "list"].contains(GenUINormalizer.canonicalType(type)), let rows = node["items"] {
            guard let items = rows.array, items.count <= 500 else { return false }
            for item in items {
                guard case .object = item else { return false }
                for key in ["action", "onTap"] {
                    if let action = item[key], !validateAction(action) { return false }
                }
            }
        }
        if GenUINormalizer.canonicalType(type) == "tabs", let tabs = (node["items"] ?? node["tabs"])?.array {
            for tab in tabs {
                if let children = tab["children"] {
                    guard let list = children.array, list.allSatisfy({ validateTree($0, depth: depth + 1) }) else { return false }
                }
            }
        }
        return true
    }

    private static func validateAction(_ value: UIValue) -> Bool {
        if let list = value.array { return list.count <= 10 && list.allSatisfy(validateAction) }
        guard case .object(let fields) = value else { return false }
        let aliases = ["send", "set", "tool", "toggle", "open"]
        let kind = fields["type"]?.string.lowercased() ?? aliases.first(where: { fields[$0] != nil }) ?? ""
        return ["set", "increment", "toggle", "append", "remove", "toggleitem", "toggle_item", "updateitem", "update_item", "send", "tool", "open", "copy", "reset"].contains(kind)
    }

    public static func validateOnly(_ arguments: JSONValue) -> JSONValue {
        func result(_ ok: Bool, _ errors: [String]) -> JSONValue {
            .object(["ok": .bool(ok), "code": .string(ok ? "valid_ui" : "invalid_ui"), "rendered": .bool(false), "errors": .array(errors.map(JSONValue.string))])
        }
        guard let value = arguments["document"], value.object != nil else { return result(false, ["document 必须是完整 JSON 对象"]) }
        if canonical(value) != nil { return result(true, []) }
        if AuthoredWebDocument.isWeb(value) {
            return result(false, ["请检查 format、source、文档闭合和大小；源码内独立行的 Markdown 围栏需转义。"])
        }
        let raw = value.compactString
        guard raw.utf8.count <= 200_000, let ui = try? JSONDecoder().decode(UIValue.self, from: Data(raw.utf8)), let doc = GenUIDocument(ui, fallbackId: "validation") else { return result(false, ["缺少 root 或文档格式不合法"]) }
        let report = GenUIValidator.audit(doc)
        var errors = report.unknownTypes.map { "未知组件: " + $0 } + report.unknownFunctions.map { "未知表达式函数: " + $0 }
        if let issue = GenUIProjection.issue(doc.root) { errors.append(issue) }
        if report.nodeCount > GenUIDocument.maxNodes { errors.append("组件数量超出上限") }
        if errors.isEmpty { errors.append("组件树、children 数组或 action 参数不合法") }
        return result(false, errors)
    }

    public static func document(from arguments: JSONValue) -> String? {
        guard arguments["dry_run"]?.bool != true, (try? spec.validate(arguments)) != nil, let document = arguments["document"] else { return nil }
        return canonical(document)
    }

    public static func fence(_ canonical: String) -> String {
        if let value = JSONValue.parse(canonical), let web = AuthoredWebDocument(value) { return web.fence }
        return "```italk-ui\n" + canonical + "\n```"
    }

    /// An explicitly noninteractive compatibility envelope. The renderer must
    /// never interpret its contents as a validated, actionable document.
    public static func recoveryFence(_ source: String) -> String {
        fence(JSONValue.object(["_italkReadOnlyPresentation": .string(source)]).compactString)
    }

    public static func recoverySource(_ source: String) -> String? {
        JSONValue.parse(source)?["_italkReadOnlyPresentation"]?.string
    }

    public struct Block: Sendable {
        public let range: Range<String.Index>
        public let source: String
        public let closed: Bool
    }

    /// Legacy text-only adapters still work; find whole fenced blocks without
    /// touching unrelated Markdown, code examples or quoted JSON strings.
    public static func blocks(in text: String) -> [Block] {
        GenUIFence.blocks(in: text).compactMap { block in
            guard block.kind == .card else { return nil }
            return Block(range: block.range, source: block.source, closed: block.closed)
        }
    }
    /// The only malformed tool arguments accepted by adapters are UI-only
    /// proposals. Never use this recovery to execute actual device tools.
    public static func argumentsFromProvider(_ source: String, name: String) -> JSONValue? {
        if let value = JSONValue.parse(source) { return value }
        guard name == Self.name, source.utf8.count <= 200_000 else { return nil }
        return .object(["_malformedPresentation": .string(source)])
    }

    public static func recoverArguments(_ source: String) -> String? {
        guard let value = PartialJSON.parse(source, complete: true),
              let data = try? JSONEncoder().encode(value),
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        let document = decoded["document"] ?? decoded
        // A truncated script cannot become executable through partial JSON repair.
        return AuthoredWebDocument.isWeb(document) ? nil : canonical(document)
    }

    public static func recover(_ source: String) -> String? {
        if let value = JSONValue.parse(source), let result = canonical(value) { return result }
        guard let value = PartialJSON.parse(source, complete: true),
              let data = try? JSONEncoder().encode(value),
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return AuthoredWebDocument.isWeb(decoded) ? nil : canonical(decoded)
    }
}
