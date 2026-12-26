import Foundation
import AgentRuntime
import NaturalLanguage
import Translation
import WidgetKit
#if os(iOS)
import HomeKit
import WatchConnectivity
#endif

enum HomeSkills {
    #if os(iOS)
    // IT-1222 (SearchEvidence.swift): translate service types only. Accessory
    // names, rooms and automation identifiers belong to the user.
    static let chineseServiceTypes = [
        HMServiceTypeLightbulb: "灯", HMServiceTypeSwitch: "开关", HMServiceTypeOutlet: "插座",
        HMServiceTypeThermostat: "温控器", HMServiceTypeTemperatureSensor: "温度传感器",
        HMServiceTypeLockMechanism: "门锁", HMServiceTypeGarageDoorOpener: "车库门",
        HMServiceTypeSecuritySystem: "安防系统", HMServiceTypeDoor: "门", HMServiceTypeWindow: "窗户",
        HMServiceTypeAirPurifier: "空气净化器", HMServiceTypeWindowCovering: "窗帘"
    ]
    static let secureTypes: Set<String> = [HMServiceTypeLockMechanism, HMServiceTypeGarageDoorOpener, HMServiceTypeSecuritySystem, HMServiceTypeDoor, HMServiceTypeWindow]
    static func find(_ id: String, in homes: [HMHome]) -> HMAccessory? { homes.flatMap(\.accessories).first { $0.uniqueIdentifier.uuidString == id } }
    @MainActor static func describe(_ a: HMAccessory) -> JSONValue {
        let services = a.services.filter { $0.isUserInteractive }.map { s -> JSONValue in
            let label = ToolLanguage.current.hasPrefix("zh") ? chineseServiceTypes[s.serviceType] : nil
            var o: [String: JSONValue] = ["type": .string(label ?? s.localizedDescription), "name": .string(s.name)]
            for c in s.characteristics where c.properties.contains(HMCharacteristicPropertyReadable) {
                switch c.characteristicType {
                case HMCharacteristicTypePowerState: o["on"] = (c.value as? Bool).map(JSONValue.bool) ?? .null
                case HMCharacteristicTypeBrightness: o["brightness"] = (c.value as? NSNumber).map { .number($0.doubleValue) } ?? .null
                case HMCharacteristicTypeCurrentTemperature: o["temperature"] = (c.value as? NSNumber).map { .number($0.doubleValue) } ?? .null
                case HMCharacteristicTypeTargetTemperature: o["targetTemperature"] = (c.value as? NSNumber).map { .number($0.doubleValue) } ?? .null
                case HMCharacteristicTypeCurrentLockMechanismState: o["locked"] = (c.value as? NSNumber).map { .bool($0.intValue == 1) } ?? .null
                default: break
                }
            }
            return .object(o)
        }
        return .object(["id": .string(a.uniqueIdentifier.uuidString), "name": .string(a.name), "room": .string(a.room?.name ?? ""),
                        "reachable": .bool(a.isReachable), "services": .array(services),
                        "secure": .bool(a.services.contains { secureTypes.contains($0.serviceType) })])
    }
    @MainActor static func write(_ a: HMAccessory, characteristic: String, value: Any) async throws {
        guard let c = a.services.flatMap(\.characteristics).first(where: { $0.characteristicType == characteristic && $0.properties.contains(HMCharacteristicPropertyWritable) })
        else { throw fail("「\(a.name)」不支持这个操作") }
        try await c.writeValue(value)
    }
    @MainActor static func apply(_ args: JSONValue, secure: Bool) async throws -> ToolOutput {
        let homes = await HomeAccess.shared.homes()
        guard let id = args.str("accessoryId"), let a = find(id, in: homes) else { throw fail("找不到这个设备，请先用 home_list 查看") }
        let isSecure = a.services.contains { secureTypes.contains($0.serviceType) }
        if isSecure && !secure { throw fail("门锁、车库门、安防设备需用 home_control_secure（会请用户确认）") }
        guard a.isReachable else { throw fail("「\(a.name)」当前无响应", retry: true) }
        if let on = args.flag("on") { try await write(a, characteristic: HMCharacteristicTypePowerState, value: on) }
        if let b = args.num("brightness") { try await write(a, characteristic: HMCharacteristicTypeBrightness, value: Int(b)) }
        if let t = args.num("targetTemperature") { try await write(a, characteristic: HMCharacteristicTypeTargetTemperature, value: t) }
        if let lock = args.flag("lock") { try await write(a, characteristic: HMCharacteristicTypeTargetLockMechanismState, value: lock ? 1 : 0) }
        if let open = args.flag("open") { try await write(a, characteristic: HMCharacteristicTypeTargetDoorState, value: open ? 0 : 1) }
        let isOn = a.services.flatMap(\.characteristics)
            .first(where: { $0.characteristicType == HMCharacteristicTypePowerState })
            .flatMap { $0.value as? Bool } ?? (args.flag("on") ?? true)
        let name = a.name.replacingOccurrences(of: "|", with: " ")
        let room = (a.room?.name ?? "").replacingOccurrences(of: "|", with: " ")
        return ToolOutput(
            value: .object(["accessory": describe(a)]),
            summary: "已控制「\(a.name)」",
            facts: [
                .init("__card", "home"),
                .init("homeName", homes.first(where: { $0.accessories.contains { $0.uniqueIdentifier == a.uniqueIdentifier } })?.name ?? "家庭"),
                .init("h0", "\(name)|\(room)|\(isOn ? "1" : "0")"),
            ]
        )
    }
    #endif

    static let list = FnTool(ToolSpec(name: "home_list", description: "列出“家庭”App 中的家、房间、配件及其状态（灯、开关、插座、空调、门锁等）和场景", permission: .readOnly,
                                      capability: .home, systemPermission: .homeKit, dataClass: .personal, timeoutSeconds: 15)) { _, _ in
        #if os(iOS)
        return await MainActor.run { () -> Task<ToolOutput, Never> in Task { @MainActor in
            let homes = await HomeAccess.shared.homes()
            let list: [JSONValue] = homes.map { h in .object(["name": .string(h.name), "primary": .bool(h.isPrimary),
                "accessories": .array(h.accessories.map(describe)),
                "scenes": .array(h.actionSets.map { .object(["id": .string($0.uniqueIdentifier.uuidString), "name": .string($0.name)]) })]) }
            var facts: [ToolOutput.Fact] = [.init("__card", "home")]
            if let primary = homes.first(where: \.isPrimary) ?? homes.first {
                facts.append(.init("homeName", primary.name))
                for (idx, acc) in primary.accessories.prefix(4).enumerated() {
                    let name = acc.name.replacingOccurrences(of: "|", with: " ")
                    let room = (acc.room?.name ?? "").replacingOccurrences(of: "|", with: " ")
                    let isOn = acc.services.flatMap(\.characteristics)
                        .first(where: { $0.characteristicType == HMCharacteristicTypePowerState })
                        .flatMap { $0.value as? Bool } ?? false
                    facts.append(.init("h\(idx)", "\(name)|\(room)|\(isOn ? "1" : "0")"))
                }
            }
            return ToolOutput(value: .object(["homes": .array(list)]),
                              summary: homes.isEmpty ? "没有可用的家庭（或尚未授权）" : "\(homes.count) 个家庭",
                              facts: homes.isEmpty ? nil : facts)
        } }.value
        #else
        throw fail("此平台不支持“家庭”")
        #endif
    }

    static let control = FnTool(ToolSpec(name: "home_control", description: "控制灯、开关、插座、风扇、空调等（开关、亮度、目标温度）；门锁和车库门请用 home_control_secure", parameters: [
        "accessoryId": ParamSpec(.string, "home_list 返回的 id", maxLength: 60),
        "on": ParamSpec(.boolean, "开/关", required: false),
        "brightness": ParamSpec(.integer, "亮度 0–100", required: false, minimum: 0, maximum: 100),
        "targetTemperature": ParamSpec(.number, "目标温度 °C", required: false, minimum: 10, maximum: 38)
    ], permission: .lowRiskAction, capability: .home, systemPermission: .homeKit, dataClass: .personal, timeoutSeconds: 20)) { a, _ in
        #if os(iOS)
        return try await MainActor.run { Task { @MainActor in try await apply(a, secure: false) } }.value
        #else
        throw fail("此平台不支持“家庭”")
        #endif
    }

    static let controlSecure = FnTool(ToolSpec(name: "home_control_secure", description: "开锁/上锁、开关车库门等安全相关操作（需要用户确认）", parameters: [
        "accessoryId": ParamSpec(.string, "home_list 返回的 id", maxLength: 60),
        "lock": ParamSpec(.boolean, "true 上锁 / false 开锁", required: false),
        "open": ParamSpec(.boolean, "true 打开 / false 关闭（车库门）", required: false)
    ], permission: .confirmBeforeAction, capability: .home, systemPermission: .homeKit, dataClass: .personal, timeoutSeconds: 20),
    describe: { a in "\(a.flag("lock").map { $0 ? "上锁" : "开锁" } ?? a.flag("open").map { $0 ? "打开" : "关闭" } ?? "控制") 设备 \(a.str("accessoryId") ?? "")" }) { a, _ in
        #if os(iOS)
        return try await MainActor.run { Task { @MainActor in try await apply(a, secure: true) } }.value
        #else
        throw fail("此平台不支持“家庭”")
        #endif
    }

    static let scene = FnTool(ToolSpec(name: "home_run_scene", description: "执行“家庭”场景（需要用户确认）", parameters: [
        "sceneId": ParamSpec(.string, "home_list 返回的场景 id", maxLength: 60)
    ], permission: .confirmBeforeAction, capability: .home, systemPermission: .homeKit, dataClass: .personal, timeoutSeconds: 30),
    describe: { a in "执行家庭场景 \(a.str("sceneId") ?? "")" }) { a, _ in
        #if os(iOS)
        return try await MainActor.run { Task { @MainActor in
            let homes = await HomeAccess.shared.homes()
            guard let id = a.str("sceneId"), let (home, set) = homes.lazy.compactMap({ h in h.actionSets.first { $0.uniqueIdentifier.uuidString == id }.map { (h, $0) } }).first
            else { throw fail("找不到这个场景") }
            try await home.executeActionSet(set)
            return ToolOutput(
                value: .object(["scene": .string(set.name)]),
                summary: "已执行场景「\(set.name)」",
                facts: [.init("__card", "home_scene"), .init("homeName", home.name), .init("scene", set.name)]
            )
        } }.value
        #else
        throw fail("此平台不支持“家庭”")
        #endif
    }
}

enum AppLinks {
    struct App { let id: String; let name: String; let open: String; let search: String?; let scan: String? }
    /// Public URL schemes of common apps in China. Opening another app is the only supported integration path; their data
    /// and in-app actions are not readable by iTalk.
    static let apps: [App] = [
        .init(id: "wechat", name: "微信", open: "weixin://", search: nil, scan: "weixin://scanqrcode"),
        .init(id: "alipay", name: "支付宝", open: "alipay://", search: nil, scan: "alipays://platformapi/startapp?saId=10000007"),
        .init(id: "amap", name: "高德地图", open: "iosamap://", search: "iosamap://poi?sourceApplication=iTalk&name=%@", scan: nil),
        .init(id: "baidumap", name: "百度地图", open: "baidumap://", search: "baidumap://map/place/search?query=%@&src=ios.italk.assistant", scan: nil),
        .init(id: "taobao", name: "淘宝", open: "taobao://", search: "taobao://s.taobao.com/search?q=%@", scan: nil),
        .init(id: "jd", name: "京东", open: "openapp.jdmobile://", search: nil, scan: nil),
        .init(id: "meituan", name: "美团", open: "imeituan://", search: nil, scan: nil),
        .init(id: "dianping", name: "大众点评", open: "dianping://", search: nil, scan: nil),
        .init(id: "eleme", name: "饿了么", open: "eleme://", search: nil, scan: nil),
        .init(id: "didi", name: "滴滴出行", open: "diditaxi://", search: nil, scan: nil),
        .init(id: "douyin", name: "抖音", open: "snssdk1128://", search: nil, scan: nil),
        .init(id: "bilibili", name: "哔哩哔哩", open: "bilibili://", search: "bilibili://search?keyword=%@", scan: nil),
        .init(id: "weibo", name: "微博", open: "sinaweibo://", search: nil, scan: nil),
        .init(id: "xiaohongshu", name: "小红书", open: "xhsdiscover://", search: "xhsdiscover://search/result?keyword=%@", scan: nil),
        .init(id: "zhihu", name: "知乎", open: "zhihu://", search: "zhihu://search?q=%@", scan: nil),
        .init(id: "qq", name: "QQ", open: "mqq://", search: nil, scan: nil),
        .init(id: "qqmusic", name: "QQ 音乐", open: "qqmusic://", search: nil, scan: nil),
        .init(id: "neteasemusic", name: "网易云音乐", open: "orpheus://", search: nil, scan: nil),
        .init(id: "dingtalk", name: "钉钉", open: "dingtalk://", search: nil, scan: nil),
        .init(id: "feishu", name: "飞书", open: "lark://", search: nil, scan: nil),
        .init(id: "ctrip", name: "携程", open: "ctrip://", search: nil, scan: nil),
        .init(id: "pinduoduo", name: "拼多多", open: "pinduoduo://", search: nil, scan: nil),
        .init(id: "settings", name: "iTalk 设置", open: "app-settings:", search: nil, scan: nil),
        .init(id: "music", name: "音乐", open: "music://", search: "music://music.apple.com/search?term=%@", scan: nil),
        .init(id: "maps", name: "地图", open: "maps://", search: "maps://?q=%@", scan: nil),
        .init(id: "camera", name: "相机", open: "camera://", search: nil, scan: nil),
    ]
    /// For Info.plist `LSApplicationQueriesSchemes` (canOpenURL needs them declared).
    public static var querySchemes: [String] { apps.compactMap { URL(string: $0.open)?.scheme }.filter { !["app-settings", "music", "maps"].contains($0) } + ["alipays", "facetime-audio"] }

    static func open(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "app_open", description: "打开其他 App（可直接进入搜索或扫一扫）。支持：" + apps.map { "\($0.id)（\($0.name)）" }.joined(separator: "、"), parameters: [
            "app": ParamSpec(.string, "App id", enumValues: apps.map(\.id)),
            "action": ParamSpec(.string, "默认 open", required: false, enumValues: ["open", "search", "scan"]),
            "query": ParamSpec(.string, "搜索内容（action=search）", required: false, maxLength: 100)
        ], permission: .lowRiskAction, capability: .apps)) { a, _ in
            guard let app = apps.first(where: { $0.id == a.str("app") }) else { throw fail("不支持这个 App") }
            var link = app.open
            switch a.str("action") ?? "open" {
            case "search":
                guard let tpl = app.search else { throw fail("\(app.name) 不提供公开的搜索入口，只能打开 App") }
                link = String(format: tpl, (a.str("query") ?? "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            case "scan":
                guard let s = app.scan else { throw fail("\(app.name) 不提供公开的扫一扫入口") }
                link = s
            default: break
            }
            let url = app.id == "settings" ? URL(string: "app-settings:")! : URL(string: link)!
            let builtIn = ["settings", "music", "maps", "camera"].contains(app.id)
            let installed = await ctx.presenter.canOpen(url)
            guard builtIn || installed else { throw fail("没有安装\(app.name)") }
            let ok = await ctx.presenter.open(url)
            return ToolOutput(
                value: .object(["opened": .bool(ok), "app": .string(app.name)]),
                summary: ok ? "已打开\(app.name)" : "未能打开\(app.name)",
                facts: [
                    .init("__card", "app_open"),
                    .init("appId", app.id),
                    .init("app", app.name),
                    .init("action", a.str("action") ?? "open"),
                    .init("query", a.str("query") ?? ""),
                    .init("url", url.absoluteString),
                ]
            )
        }
    }

    static func openURL(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "open_link", description: "在 Safari 或对应 App 中打开一个网址/通用链接（需要用户确认）", parameters: [
            "url": ParamSpec(.string, "https 网址", maxLength: 2000)
        ], permission: .confirmBeforeAction, capability: .apps),
        describe: { a in "打开链接 \(a.str("url") ?? "")" }) { a, _ in
            guard let s = a.str("url"), let url = URL(string: s), url.scheme == "https" || url.scheme == "http" else { throw fail("只能打开 http/https 链接") }
            if let why = WebSafety.check(url) { throw fail(why) }
            let ok = await ctx.presenter.open(url)
            return ToolOutput(
                value: .object(["opened": .bool(ok)]),
                summary: ok ? "已打开链接" : "未能打开",
                facts: [
                    .init("__card", "safari"),
                    .init("host", url.host ?? s),
                    .init("url", String(url.absoluteString.prefix(180))),
                    .init("opened", ok ? "1" : "0"),
                ]
            )
        }
    }

}

enum LanguageSkills {
    static let translate = FnTool(ToolSpec(name: "translate_text", description: "用 Apple 设备端翻译把文字译成目标语言（离线，需已下载对应语言）", parameters: [
        "text": ParamSpec(.string, "要翻译的文字", maxLength: 5000),
        "to": ParamSpec(.string, "目标语言代码，如 zh-Hans、en、ja、ko、fr、de、es", maxLength: 10),
        "from": ParamSpec(.string, "源语言代码，省略则自动识别", required: false, maxLength: 10)
    ], permission: .readOnly, capability: .translation, timeoutSeconds: 30)) { a, _ in
        guard let text = a.str("text"), let to = a.str("to") else { throw fail("需要文字和目标语言") }
        let source: Locale.Language
        if let f = a.str("from") { source = Locale.Language(identifier: f) }
        else {
            let r = NLLanguageRecognizer(); r.processString(text)
            guard let l = r.dominantLanguage else { throw fail("无法识别源语言，请指定 from") }
            source = Locale.Language(identifier: l.rawValue)
        }
        let target = Locale.Language(identifier: to)
        switch await LanguageAvailability().status(from: source, to: target) {
        case .unsupported: throw fail("Apple 翻译不支持 \(source.minimalIdentifier) → \(to)")
        case .supported: throw fail("需要先下载翻译语言：设置 › App › 翻译 › 下载语言（\(source.minimalIdentifier)、\(to)）。下载后离线可用。")
        default: break
        }
        let session = TranslationSession(installedSource: source, target: target)
        let r = try await session.translate(text)
        let facts: [ToolOutput.Fact] = [
            .init("__card", "translate"),
            .init("source", String(text.prefix(160))),
            .init("translation", String(r.targetText.prefix(240))),
            .init("from", r.sourceLanguage.minimalIdentifier),
            .init("to", r.targetLanguage.minimalIdentifier),
        ]
        return ToolOutput(value: .object(["translation": .string(r.targetText), "from": .string(r.sourceLanguage.minimalIdentifier), "to": .string(r.targetLanguage.minimalIdentifier)]),
                          summary: "已翻译", facts: facts)
    }

    static let analyze = FnTool(ToolSpec(name: "text_analyze", description: "设备端文本分析：识别语言、分词、情感倾向、人名/地名/机构名", parameters: [
        "text": ParamSpec(.string, "文字", maxLength: 10_000),
        "tasks": ParamSpec(.array, "language / tokens / sentiment / entities，默认全部", required: false)
    ], permission: .readOnly, capability: .language)) { a, _ in
        guard let text = a.str("text") else { throw fail("缺少文字") }
        let tasks = Set(a.strings("tasks").isEmpty ? ["language", "tokens", "sentiment", "entities"] : a.strings("tasks"))
        var o: [String: JSONValue] = [:]
        let rec = NLLanguageRecognizer(); rec.processString(text)
        if tasks.contains("language") {
            o["languages"] = .array(rec.languageHypotheses(withMaximum: 3).sorted { $0.value > $1.value }.map { .object(["language": .string($0.key.rawValue), "p": .number((Double($0.value) * 100).rounded() / 100)]) })
        }
        if tasks.contains("tokens") {
            let tok = NLTokenizer(unit: .word); tok.string = text
            o["tokens"] = .array(tok.tokens(for: text.startIndex..<text.endIndex).prefix(300).map { .string(String(text[$0])) })
        }
        if tasks.contains("sentiment") {
            let t = NLTagger(tagSchemes: [.sentimentScore]); t.string = text
            let (tag, _) = t.tag(at: text.startIndex, unit: .paragraph, scheme: .sentimentScore)
            o["sentiment"] = .number(Double(tag?.rawValue ?? "0") ?? 0)
        }
        if tasks.contains("entities") {
            let t = NLTagger(tagSchemes: [.nameType]); t.string = text
            if let l = rec.dominantLanguage { t.setLanguage(l, range: text.startIndex..<text.endIndex) }
            var ents: [JSONValue] = []
            t.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, r in
                if let tag, [NLTag.personalName, .placeName, .organizationName].contains(tag) {
                    ents.append(.object(["text": .string(String(text[r])), "type": .string(tag.rawValue)]))
                }
                return ents.count < 100
            }
            o["entities"] = .array(ents)
        }
        var facts: [ToolOutput.Fact] = [.init("__card", "language")]
        if let lang = rec.dominantLanguage?.rawValue { facts.append(.init("lang", lang)) }
        if let sVal = o["sentiment"]?.number { facts.append(.init("sentiment", String(format: "%.2f", sVal))) }
        if let entArr = o["entities"]?.array, !entArr.isEmpty {
            let names = entArr.prefix(6).compactMap { $0.object?["text"]?.string }.joined(separator: "·")
            if !names.isEmpty { facts.append(.init("entities", names)) }
        }
        return ToolOutput(value: .object(o), summary: "已分析文本", facts: facts)
    }
}

enum MiscSkills {
    static func conversations(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "conversations_search", description: "搜索用户以前在 iTalk 中的对话（标题与内容）", parameters: [
            "query": ParamSpec(.string, "关键词", maxLength: 100)
        ], permission: .readOnly, capability: .spotlight, dataClass: .personal)) { a, _ in
            guard let q = a.str("query") else { throw fail("缺少关键词") }
            let hits = await ctx.searchConversations(q)
            var facts: [ToolOutput.Fact] = [.init("__card", "spotlight"), .init("query", q), .init("count", "\(hits.count)")]
            for (idx, hit) in hits.prefix(4).enumerated() {
                let title = hit.title.replacingOccurrences(of: "|", with: " ")
                let snippet = hit.snippet.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " ")
                facts.append(.init("s\(idx)", "\(title)|\(String(snippet.prefix(70)))"))
            }
            return ToolOutput(value: .object(["results": .array(hits.prefix(10).map { .object(["id": .string($0.id.uuidString), "title": .string($0.title), "snippet": .string($0.snippet)]) }),
                        "note": .string("只能搜索 iTalk 自己的内容；系统“聚焦”中其他 App 的内容不对第三方开放。")]),
                              summary: "找到 \(hits.count) 段对话", facts: facts)
        }
    }

    static let widgets = FnTool(ToolSpec(name: "widgets_refresh", description: "刷新 iTalk 的小组件和控制中心控件", permission: .lowRiskAction, capability: .widgets)) { _, _ in
        WidgetCenter.shared.reloadAllTimelines()
        return ToolOutput(value: .object(["refreshed": .bool(true)]), summary: "已刷新小组件",
                          facts: [.init("__card", "widgets"), .init("status", "已同步最新数据")])
    }

    static let watch = FnTool(ToolSpec(name: "watch_status", description: "Apple Watch 状态：是否配对、是否安装 iTalk、当前能否连接", permission: .readOnly, capability: .watch)) { _, _ in
        #if os(iOS)
        guard WCSession.isSupported() else {
            return ToolOutput(value: .object(["supported": .bool(false)]), summary: "此设备不支持 Apple Watch",
                              facts: [.init("__card", "watch"), .init("supported", "0"), .init("paired", "0"), .init("installed", "0"), .init("reachable", "0")])
        }
        let s = WCSession.default
        return ToolOutput(
            value: .object(["paired": .bool(s.isPaired), "iTalkInstalled": .bool(s.isWatchAppInstalled), "reachable": .bool(s.isReachable),
                        // IT-1224-R (FileSkills.swift). Pairing does not guarantee notification delivery.
                        "note": .string("是否能收到 iPhone 通知取决于系统权限与手表通知设置。健康数据需另行授权。")]),
            summary: s.isPaired ? "已配对 Apple Watch" : "没有配对的 Apple Watch",
            facts: [
                .init("__card", "watch"),
                .init("supported", "1"),
                .init("paired", s.isPaired ? "1" : "0"),
                .init("installed", s.isWatchAppInstalled ? "1" : "0"),
                .init("reachable", s.isReachable ? "1" : "0"),
            ]
        )
        #else
        throw fail("此平台不支持")
        #endif
    }
}
