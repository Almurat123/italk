import Foundation

/// A browsing taxonomy, independent of permission state or install source.
public enum SkillDirectoryCategory: String, CaseIterable, Identifiable, Sendable {
    case everyday, mapsTravel, localLife, logistics, shopping, workspace, communication, socialContent, music, creativity, health, devices, research, developer, other
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .everyday: "日常与效率"
        case .mapsTravel: "地图与出行"
        case .localLife: "本地生活"
        case .logistics: "快递与物流"
        case .shopping: "购物与支付"
        case .workspace: "办公与文档"
        case .communication: "通信与联系人"
        case .socialContent: "社交与内容"
        case .music: "音乐与娱乐"
        case .creativity: "创作与设计"
        case .health: "健康与运动"
        case .devices: "设备与智能家居"
        case .research: "搜索与学习"
        case .developer: "开发与电脑"
        case .other: "其他"
        }
    }
    public static func category(for skill: SkillInfo) -> Self {
        if let service = DomesticService(rawValue: skill.id) { return service.directoryCategory }
        // Explicit semantic domains for shipped capabilities, not their privacy switches.
        switch skill.id {
        case "core", "calendar", "reminders", "notifications", "alarms", "memory", "conversations", "clipboard", "shortcuts": return .everyday
        case "maps", "location", "weather": return .mapsTravel
        case "files", "pdf": return .workspace
        case "contacts", "communication": return .communication
        case "music": return .music
        case "photos", "camera", "vision", "audio", "image_generation", "video_generation", "web_design_taste", "web_artifact", "remotion_video", "motion_design": return .creativity
        case "health", "watch": return .health
        case "home", "device", "bluetooth", "nfc", "widgets", "live_activities", "apps": return .devices
        case "web", "translation", "language", "spotlight": return .research
        case "remote_devices": return .developer
        default: break
        }
        switch skill.category {
        case .productivity: return .workspace
        case .communication: return .communication
        case .travel: return .mapsTravel
        case .health: return .health
        case .home: return .devices
        case .learning: return .research
        case .entertainment: return .music
        case .developer: return .developer
        case .other, nil: return .other
        }
    }
}

public extension DomesticService {
    var directoryCategory: SkillDirectoryCategory {
        switch self {
        case .amap, .baidu, .tencent: .mapsTravel
        case .kuaidi: .logistics
        case .taobao: .shopping
        case .feishu, .dingtalk: .workspace
        case .douyin: .socialContent
        }
    }

    /// These descriptions describe the shipped adapter, not the provider's entire API.
    var unlockedFeatures: [String] {
        switch self {
        case .amap, .baidu:
            ["按指定城市或区县及关键词搜索餐厅、医院、商店等地点（每次最多展示 8 项）。",
             "在对话中直接查看接口返回的名称、地址和所在行政区，不必先打开地图。",
             "对有有效坐标的结果，点击「在地图查看」打开原地图 App 的对应地点标注。"]
        case .tencent:
            ["按指定城市或区县及关键词检索商户、景点、公共设施等地点。",
             "在对话中展示接口返回的最多 8 项地点名称、地址及城市信息。"]
        case .kuaidi:
            ["按快递公司和运单号查询受支持的物流轨迹，包含顺丰、中通等。",
             "在对话中展示接口返回的最新最多 8 条物流事件及时间，可了解最近运输进度。"]
        case .taobao:
            ["用关键词查询淘宝联盟覆盖的商品，每次最多展示 8 项。",
             "查看接口返回的商品名、店铺、折扣价及优惠券条件；对比同次查询的商品信息。"]
        case .feishu:
            ["列出你有权限访问的飞书云空间指定文件夹中第一页、最多 8 项文件。",
             "在对话中查看返回的文件名称、类型，并提示是否还有后续文件。"]
        case .douyin:
            ["读取你已授权的抖音账号作品列表，最多展示第一页 8 项。",
             "查看接口实际返回的作品标题、播放量、点赞量和评论量。"]
        case .dingtalk:
            ["读取已配置授权用户的企业待办，最多展示第一页 8 项。",
             "查看接口返回的任务标题与完成状态（有相应字段时）。"]
        }
    }
    var usageExamples: [String] {
        switch self {
        case .amap, .baidu:
            ["用\(name)查喀什市的水果店。", "用\(name)搜索天山区的医院，列出地址。"]
        case .tencent:
            ["用腾讯地图查喀什市的咖啡店。", "用腾讯地图找天山区的药店。"]
        case .kuaidi:
            ["帮我查这张顺丰运单的物流进度。", "查询我提供的中通运单，告诉我最新一条物流记录。"]
        case .taobao:
            ["用淘宝联盟查无线耳机的价格和优惠。", "用淘宝联盟找充电宝，比较返回的折扣价。"]
        case .feishu:
            ["查看这个飞书文件夹里的文件（附文件夹 token）。", "列出该飞书文件夹的文件名称和类型。"]
        case .douyin:
            ["查看我授权的抖音账号作品。", "列出这些作品返回的播放量和点赞数。"]
        case .dingtalk:
            ["查看我授权的钉钉企业待办。", "告诉我这批待办中哪些尚未完成。"]
        }
    }
    var usageRequirements: String {
        switch self {
        case .amap, .baidu, .tencent: "在对话中说明要查的城市或区县及关键词。附近定位、路线耗时请使用内置地图技能。"
        case .kuaidi: "查询时提供快递公司和运单号；顺丰、中通等还需提供关联手机号后四位。不要把运单资料填进密钥字段。"
        case .taobao: "在对话中说明想找的商品关键词；查询只覆盖已授权的联盟物料。"
        case .feishu: "在对话中提供有权限的文件夹 token（标识符，不是登录密钥）。"
        case .douyin: "直接询问已授权账号的作品，不需要在聊天中发送访问密钥。"
        case .dingtalk: "直接询问已配置的企业用户待办，不能用对话参数替换成其他用户。"
        }
    }
    var credentialLabels: [String: String] {
        switch self {
        case .amap: ["AMAP_KEY": "Web 服务 Key"]
        case .baidu: ["BAIDU_AK": "Web 服务 AK"]
        case .tencent: ["TENCENT_KEY": "WebService Key"]
        case .kuaidi: ["KUAIDI_KEY": "实时查询 Key", "KUAIDI_CUSTOMER": "授权客户编码 Customer"]
        case .taobao: ["TAOBAO_APP_KEY": "淘宝客应用 App Key", "TAOBAO_APP_SECRET": "应用签名 App Secret", "TAOBAO_ADZONE_ID": "推广位 ID"]
        case .feishu: ["FEISHU_ACCESS_TOKEN": "云空间访问凭证 Access Token"]
        case .douyin: ["DOUYIN_ACCESS_TOKEN": "账号访问凭证 Access Token", "DOUYIN_OPEN_ID": "同一授权账号 Open ID"]
        case .dingtalk: ["DINGTALK_ACCESS_TOKEN": "企业应用 Access Token", "DINGTALK_UNION_ID": "授权用户 Union ID"]
        }
    }
}


/// Examples for the standard shipped skills. Imported skills use their own
/// manifest description and actual registered tool descriptions instead.
public enum SkillDirectoryUsage {
    public static func example(for id: String) -> String? {
        switch id {
        case "core": "纽约现在几点？帮我算一下 128 乘以 36。"
        case "calendar": "查一下我明天的日程，帮我安排下午三点的会议。"
        case "reminders": "把买牛奶加入我的提醒事项。"
        case "notifications": "十分钟后提醒我休息。"
        case "memory": "记住我喜欢喝无糖咖啡。"
        case "conversations": "找一下以前我们聊过的旅行计划。"
        case "clipboard": "读取我刚才复制的文字。"
        case "maps": "找附近的医院，估算去那里的路线耗时。"
        case "location": "我现在在哪个位置？"
        case "weather": "查一下我这里今天的天气。"
        case "files": "列出 iTalk 文件夹里的文件。"
        case "pdf": "阅读我导入的 PDF，搜索其中提到的关键词。"
        case "contacts": "在通讯录里找一下这个联系人的电话号码。"
        case "communication": "帮我起草短信给这个联系人，在系统编辑页让我确认。"
        case "photos": "查找昨天拍摄的照片。"
        case "camera": "打开相机，拍一张照片并识别其中的内容。"
        case "vision": "识别这张图片里的文字。"
        case "audio": "把我导入的录音转成文字。"
        case "music": "看看我的 Apple Music 资料库，播放我收藏的歌。"
        case "health": "查询我今天的步数和昨晚的睡眠记录。"
        case "watch": "看看 Apple Watch 是否已连接。"
        case "home": "查看我的 Apple 家庭中有哪些设备。"
        case "device": "手机还剩多少电量和存储空间？"
        case "bluetooth": "扫描附近正在广播的蓝牙设备。"
        case "nfc": "帮我读取这个 NFC 标签。"
        case "widgets": "刷新 iTalk 的桌面小组件。"
        case "apps": "打开微信扫一扫，或者在淘宝搜索无线耳机。"
        case "web": "联网搜索这个问题的资料，并告诉我来源。"
        case "translation": "把这段文字翻译成英文。"
        case "language": "识别这段文字的语言和其中的机构名称。"
        case "image_generation": "生成一张海报，或者修改我提供的图片（需要可用的图像模型）。"
        case "video_generation": "让这张图片动起来，生成短视频（需要可用的视频模型）。"
        case "web_design_taste": "设计一个简洁、适合手机的网页布局。"
        case "web_artifact": "做一个可以交互的计算器网页。"
        case "remotion_video": "按 Remotion 规范编写一段产品介绍动画的代码；渲染需要相应环境。"
        case "motion_design": "为这段产品演示设计文字入场和转场动效。"
        case "remote_devices": "列出已配对的电脑，查看指定目录的文件。"
        default: nil
        }
    }
}
