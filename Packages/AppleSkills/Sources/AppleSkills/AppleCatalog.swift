import Foundation
import EventKit
import UserNotifications
import AgentRuntime

/// The Apple capability catalog: every advertised tool has a real executor in this package.
public enum AppleSkills {
    public static func skills() -> [Skill] {[
        Skill(id: "calendar", name: "日历", summary: "查询、创建、删除日程",
              instructions: "先查再用：查近期日程调 calendar_list_events（给出 start/end 的 ISO-8601 或 yyyy-MM-dd，默认今天起 7 天）；创建用 calendar_create_event，先把“明天下午三点”等相对时间结合系统提示里的当前时间换算成 ISO-8601，工具会直接拉起 iPhone 原生「日历」编辑弹窗供用户核对保存；删除先查 id 再用 calendar_delete_event。",
              toolNames: ["calendar_list_events", "calendar_create_event", "calendar_delete_event"],
              limitations: "订阅日历和他人共享的只读日历不能修改。"),
        Skill(id: "reminders", name: "提醒事项", summary: "查询、创建、完成提醒事项",
              instructions: "普通“提醒我做某事”、定时提醒和待办优先创建 Apple 原生提醒事项 create_reminder（due 为准确 ISO-8601，可省略），带时间会安排系统提醒，写入系统列表和小组件；查看待办/已完成或指定清单（list）调 reminders_list；标记完成或恢复用 reminders_complete。不要同时安排 iTalk 通知造成重复。",
              toolNames: ["reminders_list", "create_reminder", "reminders_complete"]),
        Skill(id: "notifications", name: "通知", summary: "查看与取消历史 iTalk 通知",
              instructions: "仅保留历史 iTalk 通知的查询和取消。禁止新建隐藏定时通知；普通提醒使用 Apple 原生 create_reminder，闹钟和倒计时必须使用原生时钟工具，不支持时如实告知。",
              toolNames: ["notification_list", "notification_cancel"],
              limitations: "只能查看或取消已有 iTalk 本地通知；不能读取其他 App 的通知，也不能给别人发消息。"),
        Skill(id: "health", name: "健康", summary: "读取步数、距离、活动能量、心率、HRV、血氧、呼吸、体重、睡眠与体能训练",
              instructions: "查日常指标用 health_query，查睡眠分期（深度/核心/快速眼动）用 health_sleep，查跑步等体能训练用 health_workouts。没有数据时务必如实说明“未读取到记录，可能尚未记录、未同步或在设置›健康中未勾选授权”，严禁把缺数据说成 0，也不做医学诊断。",
              toolNames: ["health_query", "health_sleep", "health_workouts"],
              limitations: "iOS 隐私机制下第三方无法区分“没数据”与“未勾选读取”，且 iTalk 不写入健康数据。"),
        Skill(id: "watch", name: "Apple Watch", summary: "查看手表配对/连接状态，配合健康与通知同步手表",
              instructions: "先调 watch_status 检查配对与连接。手表采集的心率、睡眠、体能训练通过 health 技能的 health_* 工具读取；通知是否转发至手表取决于系统设置。",
              toolNames: ["watch_status"],
              limitations: "第三方不能控制手表表盘、设置或其他手表 App。"),
        Skill(id: "location", name: "位置", summary: "获取 iPhone 当前真实 GPS 位置、城市与街道地址",
              instructions: "只要涉及“我这里/附近/当前位置”直接调 location_current，不要向用户反问你在哪；默认百米精度即可，精确导航才用 precise。不要把原始经纬度拼接到网页搜索关键词中。",
              toolNames: ["location_current"]),
        Skill(id: "maps", name: "地图", summary: "搜索附近地点与商户、估算路线耗时、打开 Apple 地图/高德/百度导航",
              instructions: "找附近商户用 maps_search，默认 nearMe=true；可传入 location_current 的 latitude 和 longitude。外地搜索用 nearMe=false 且 query 写城市。问耗时用 maps_route；导航必须先在本轮 maps_search 找到准确地点，原样传 name 为 destination、latitude、longitude，不能用同名地点或邻近商户替代。maps_open 支持 apple / amap / baidu，navigate=true 打开路线规划，用户确认后才调起；没有真实坐标就继续查或询问，不猜测。地图 POI 不代表实时库存或价格。",
              toolNames: ["maps_search", "maps_route", "maps_open"],
              limitations: "实时拥堵细节与完整公交分段换乘方案需在地图 App 内查看。"),
        Skill(id: "weather", name: "天气", summary: "实时天气、逐日预报与空气质量",
              instructions: "直接调 weather_forecast（不传 place 即查当前位置天气，已支持多气象源自动回退）。不要猜测气温或反问用户所在城市，回答时可简要注明数据来源。",
              toolNames: ["weather_forecast"],
              limitations: "极端天气预警以当地气象部门发布为准。"),
        Skill(id: "contacts", name: "通讯录", summary: "查找联系人电话/邮箱/单位、新建联系人",
              instructions: "先调 contacts_search 按姓名、昵称、单位或号码检索；发短信/邮件/打电话前务必先查到真实号码或邮箱。新建用 contacts_create（会直接拉起 iPhone 原生「通讯录」新建弹窗供用户核对保存）。",
              toolNames: ["contacts_search", "contacts_create"]),
        Skill(id: "communication", name: "通信", summary: "填写短信/iMessage、邮件、发起电话或 FaceTime 呼叫",
              instructions: "先用 contacts 技能找到号码或邮箱。发短信/iMessage 调 message_compose，发邮件调 mail_compose（两者都会打开系统编辑界面并预填收件人、主题与正文，由用户亲自点发送）；打电话或 FaceTime 调 phone_call（需用户确认）。",
              toolNames: ["message_compose", "mail_compose", "phone_call"],
              limitations: "Apple 不允许第三方 App 后台静默发短信、读短信或查通话记录；微信消息需用 app_open 打开微信由用户发送。"),
        Skill(id: "photos", name: "照片", summary: "查找相册照片/视频（含收藏、自拍、截图）、识图看内容、存图进相册",
              instructions: "按时间、类型（photo/video/screenshot/selfie/live）或只看收藏（favorites: true）调 photos_search（会展示原生照片网格卡片）；要看懂照片里有什么，紧接着调 vision_analyze_image(source: \"photo:<id>\")；保存文件到相册用 photos_save。",
              toolNames: ["photos_search", "photos_save", "vision_analyze_image"],
              limitations: "系统相册的“人物/地点”智能相簿不对第三方开放；按画面内容检索需先缩小范围再设备端逐张识别。"),
        Skill(id: "camera", name: "相机", summary: "打开 iPhone 相机拍照并设备端识图",
              instructions: "调 camera_take_photo 打开相机，用户拍完后会自动保存并在设备端识别文字、物体、人脸或二维码。",
              toolNames: ["camera_take_photo"]),
        Skill(id: "vision", name: "图像识别", summary: "设备端离线识别图片文字（OCR）、物体场景、二维码条码、人脸数量",
              instructions: "对话附件图片用 source: \"attachment:<id>\"；相册用 \"photo:<id>\"；iTalk 文件用 \"file:<路径>\"。OCR、版面和分类始终在设备端处理。语义理解提供 question；对话附件遵循用户设置的本地或云端视觉模型，相册与文件仍仅在本地处理。",
              toolNames: ["vision_analyze_image"]),
        Skill(id: "files", name: "文件", summary: "查看、读写、导入、分享与删除「文件 App › iTalk」里的文档",
              instructions: "iTalk 专属目录对应“文件 › 我的 iPhone › iTalk”。先用 files_list 查看目录，读取用 files_read，新建/改写用 files_write（需确认），外部文件请调用 files_import 让用户挑选导入，对外发送用 files_share，删除用 files_delete（进最近删除可恢复）。",
              toolNames: ["files_list", "files_read", "files_write", "files_import", "files_share", "files_delete"],
              limitations: "iOS 沙盒限制不能直接扫描其他 App 私有文件夹，需用户通过 files_import 选择。"),
        Skill(id: "pdf", name: "PDF 与文档", summary: "分页读取 PDF、搜索 PDF 内容、把文字排版导出为 PDF",
              instructions: "读长文档先看总页数再分段用 pdf_read（fromPage/toPage），检索关键词用 pdf_search，需要生成文档并用系统面板分享时用 pdf_create + files_share。",
              toolNames: ["pdf_read", "pdf_search", "pdf_create", "files_share"]),
        Skill(id: "audio", name: "音频", summary: "设备端离线把录音/音频转写成文字",
              instructions: "支持 iTalk 文件夹内的 m4a/mp3/wav/caf 音频，调用 audio_transcribe 转写。“语音备忘录”里的录音需引导用户先分享到 iTalk 或调用 files_import 导入后再转写。",
              toolNames: ["audio_transcribe", "files_import"],
              limitations: "系统“语音备忘录”数据库不对第三方 App 直接开放。"),
        Skill(id: "music", name: "音乐与媒体", summary: "查看 Apple Music 歌单/喜爱收藏/资料库歌曲专辑歌手、播放与切歌控制",
              instructions: "查看用户的“喜爱的歌曲/收藏歌单”、所有播放列表、资料库歌曲/专辑/歌手时，优先调用 music_library（例 kind=\"favorites\" 或 kind=\"playlists\"，可带 query 过滤）；不要声称访问不了！播放歌曲/歌手/专辑/歌单调用 music_play；暂停/继续/上一首/下一首用 music_control；看当前正在播放用 music_now_playing。若某首歌未加入用户 Apple Music 资料库（仅在线曲库），调用 app_open(app: \"music\", action: \"search\", query: \"歌名\") 打开“音乐”App 搜索。QQ 音乐/网易云可 via app_open 打开。",
              toolNames: ["music_library", "music_play", "music_control", "music_now_playing"],
              limitations: "可读取并播放已加入/同步到用户“音乐”App 资料库的歌单（含“喜爱的歌曲”）、歌曲、专辑和歌手；若用户未开启“同步资料库”或曲目未加入资料库，需通过 app_open 打开音乐 App 在线搜索。QQ 音乐/网易云歌单与播控不对第三方开放。"),
        Skill(id: "home", name: "家庭", summary: "查看并控制 HomeKit 智能家居配件与场景",
              instructions: "先调 home_list 获取房间、配件 id 与场景 id。灯/开关/插座/空调调 home_control，门锁/车库门/安防调 home_control_secure（需确认），场景调 home_run_scene（需确认）。即使怀疑未开通能力也应先调用 home_list，由系统给出准确状态说明。",
              toolNames: ["home_list", "home_control", "home_control_secure", "home_run_scene"],
              limitations: "仅支持接入 Apple“家庭”的配件，且需当前签名包含 HomeKit 权限（未开通时会明确提示）。"),
        Skill(id: "device", name: "设备与传感器", summary: "查看电量/存储/温度状态、步数与运动状态、调节屏幕亮度、手电筒与网络状态",
              instructions: "按需直接调用：device_status（电量、可用空间、系统版本）、motion_activity（今日步数、里程、楼层、当前运动状态）、screen_brightness（读写亮度，带交互滑块卡片）、flashlight（开关闪光灯，带交互开关卡片）、network_status（联网类型与低数据模式）。",
              toolNames: ["device_status", "motion_activity", "screen_brightness", "flashlight", "network_status"],
              limitations: "系统 Wi-Fi/蓝牙总开关、系统音量与专注模式开关不对第三方开放。"),
        Skill(id: "bluetooth", name: "蓝牙", summary: "扫描附近广播中的低功耗蓝牙（BLE）设备与信号强度",
              instructions: "直接调用 bluetooth_scan（默认 5 秒），会渲染附近设备及 RSSI 卡片。",
              toolNames: ["bluetooth_scan"],
              limitations: "只能发现正在广播的 BLE 外设；已配对耳机/音箱等经典蓝牙设备电量与开关不对第三方开放。"),
        Skill(id: "nfc", name: "NFC", summary: "弹出系统扫一扫读取 NFC 标签中的网址或文本",
              instructions: "直接调用 nfc_read_tag（会触发系统提示，未开通 NFC 签名能力时工具会如实返回提示）。",
              toolNames: ["nfc_read_tag"],
              limitations: "加密门禁卡、银行卡、交通卡与 Apple Pay 无法读取；需当前签名已开通 NFC Tag Reading 权限。"),
        Skill(id: "clipboard", name: "剪贴板", summary: "读取或拷贝文字到系统剪贴板",
              instructions: "拷贝文字到剪贴板调 clipboard_write，读取剪贴板调 clipboard_read（iOS 会弹出允许粘贴确认）。",
              toolNames: ["clipboard_read", "clipboard_write"]),
        Skill(id: "apps", name: "其他 App 与链接", summary: "打开微信/支付宝/高德/百度/淘宝/B站/小红书/Apple Music 等 App 与网址",
              instructions: "打开 App、扫一扫或站内搜索用 app_open（微信/支付宝支持 scan，高德/百度/B站/小红书/知乎/淘宝/Apple Music 支持 search）；打开网页用 open_link（需确认）。",
              toolNames: ["app_open", "open_link"],
              limitations: "只能拉起目标 App 或其公开搜索/扫一扫入口，无法读取微信等第三方 App 聊天记录或代替完成支付下单。"),
        Skill(id: "translation", name: "翻译", summary: "Apple 系统级设备端离线翻译",
              instructions: "直接调用 translate_text 翻译文本；若返回未下载语言包错误，提示用户前往「设置 › App › 翻译」下载对应语言。",
              toolNames: ["translate_text"]),
        Skill(id: "language", name: "文本分析", summary: "设备端识别语种、分词、情感倾向与人名/地名/机构名抽取",
              instructions: "调 text_analyze 进行离线 NLP 分析。",
              toolNames: ["text_analyze"]),
        Skill(id: "conversations", name: "对话记录", summary: "搜索之前在 iTalk 中的历史对话",
              instructions: "调 conversations_search 按关键词找回历史聊天记录。",
              toolNames: ["conversations_search"],
              limitations: "只能检索 iTalk 自身历史对话，系统 Spotlight 中其他 App 内容不对第三方开放。"),
        Skill(id: "widgets", name: "小组件", summary: "立即刷新 iTalk 桌面小组件与控制中心控件",
              instructions: "调 widgets_refresh 刷新桌面小组件数据。", toolNames: ["widgets_refresh"]),
    ]}

    /// Registers every Apple tool into `registry` and every Apple skill into `catalog`.
    public static func install(into registry: inout ToolRegistry, catalog: inout SkillCatalog, context ctx: AppleSkillContext) {
        let tools: [any AgentTool] = [
            CalendarSkills.listEvents, CalendarSkills.createEvent(ctx), CalendarSkills.deleteEvent,
            CalendarSkills.listReminders, CalendarSkills.completeReminder, CreateReminderTool(store: EventKitReminderStore()),
            AlarmSkills.listNotifications, AlarmSkills.cancelNotification,
            HealthSkills.query, HealthSkills.sleep, HealthSkills.workouts,
            PlaceSkills.currentLocation, PlaceSkills.search(ctx), PlaceSkills.route(ctx), PlaceSkills.openMaps(ctx), PlaceSkills.weather,
            PeopleSkills.search, PeopleSkills.create(ctx), PeopleSkills.message(ctx), PeopleSkills.mail(ctx), PeopleSkills.call(ctx),
            PhotoSkills.search, PhotoSkills.saveToLibrary(ctx), PhotoSkills.vision(ctx), PhotoSkills.camera(ctx),
            FileSkills.list(ctx), FileSkills.readText(ctx), FileSkills.write(ctx), FileSkills.importFile(ctx), FileSkills.share(ctx), FileSkills.delete(ctx),
            PDFSkills.extract(ctx), PDFSkills.search(ctx), PDFSkills.create(ctx), AudioSkills.transcribe(ctx),
            MusicSkills.library, MusicSkills.play, MusicSkills.control, MusicSkills.nowPlaying,
            HomeSkills.list, HomeSkills.control, HomeSkills.controlSecure, HomeSkills.scene,
            DeviceSkills.info, DeviceSkills.steps, DeviceSkills.brightness(ctx), DeviceSkills.flashlight, DeviceSkills.network,
            DeviceSkills.bluetoothScan, DeviceSkills.nfcRead, DeviceSkills.clipboardRead, DeviceSkills.clipboardWrite,
            AppLinks.open(ctx), AppLinks.openURL(ctx),
            LanguageSkills.translate, LanguageSkills.analyze,
            MiscSkills.conversations(ctx), MiscSkills.widgets, MiscSkills.watch,
        ]
        for t in tools { registry.register(t) }
        catalog.add(skills())
    }

    /// Capabilities Apple does not expose to third-party apps (documented to people and models; never faked).
    public static let unsupported: [String] = [
        "自动发送短信/iMessage、读取短信、通话记录、语音信箱",
        "读取或发送微信/QQ 等第三方 App 的消息，代替用户在其他 App 内付款或下单",
        "设置或修改系统“时钟”App 中的闹钟与倒计时",
        "开关 Wi-Fi、蓝牙、蜂窝数据、飞行模式、个人热点，调节系统音量，设置勿扰/专注模式",
        "读取其他 App 的通知、屏幕使用时间、其他 App 的使用情况",
        "读取交通卡/银行卡/门禁卡，使用 Apple Pay 付款",
        "系统“聚焦”中其他 App 的内容",
        "控制 Apple Watch 表盘或其他手表 App",
        "连接/管理系统已配对的经典蓝牙设备",
        "在后台持续监听麦克风（App 退到后台后由系统决定可运行时间）",
    ]
}


/// Native compensation for journaled actions only. Caller verifies user confirmation and original record scope.
public enum AppleActionUndo {
    public static func capability(_ kind: String) -> Capability? {
        switch kind { case "notification": .notifications; case "calendar_created": .calendar; case "reminder_status", "reminder_created": .reminders; case "file_deleted": .files; default: nil }
    }
    public static func execute(_ undo: ActionUndo, filesRoot: URL, authority: any PermissionAuthority) async throws {
        guard let cap = capability(undo.kind) else { throw ToolFailure("此操作没有安全撤销方式", retryable: false) }
        let permission: SystemPermission = cap == .calendar ? .calendar : cap == .reminders ? .reminders : cap == .notifications ? .notifications : .none
        let verdict = await PermissionGate.evaluate(ToolSpec(name: "action_undo", description: "撤销", permission: .confirmBeforeAction, capability: cap, systemPermission: permission), authority: authority, mayRequest: false)
        guard verdict.allowed else { throw ToolFailure(verdict.message, retryable: false) }
        let a = undo.payload
        switch undo.kind {
        case "notification":
            guard let id = a["id"]?.string, id.hasPrefix("italk-") else { throw ToolFailure("通知凭证无效", retryable: false) }
            let center = UNUserNotificationCenter.current()
            guard await center.pendingNotificationRequests().contains(where: { $0.identifier == id }) else { throw ToolFailure("通知已送达或已取消，不能撤回", retryable: false) }
            center.removePendingNotificationRequests(withIdentifiers: [id])
            guard !(await center.pendingNotificationRequests().contains { $0.identifier == id }) else { throw ToolFailure("通知撤销未核实", retryable: false, outcomeUnknown: true) }
        case "calendar_created":
            let store = EventStoreBox.shared.refreshed()
            guard let expected = a["event"], let id = expected["id"]?.string, let e = store.calendarItem(withIdentifier: id) as? EKEvent, !e.hasRecurrenceRules, !e.hasAttendees, CalendarSkills.eventJSON(e) == expected, e.lastModifiedDate?.timeIntervalSince1970 == a["modified"]?.number else { throw ToolFailure("日程已变化或不存在，不能安全撤销", retryable: false) }
            try store.remove(e, span: .thisEvent, commit: true)
            guard store.calendarItem(withIdentifier: id) == nil else { throw ToolFailure("日程撤销未核实", retryable: false, outcomeUnknown: true) }
        case "reminder_created":
            let store = EventStoreBox.shared.refreshed()
            guard let expected = a["reminder"], let id = expected["id"]?.string, let r = store.calendarItem(withIdentifier: id) as? EKReminder,
                  !r.hasRecurrenceRules, !r.isCompleted, CalendarSkills.reminderJSON(r) == expected, r.lastModifiedDate?.timeIntervalSince1970 == a["modified"]?.number else { throw ToolFailure("新建提醒已修改、完成或不存在，不能安全撤销", retryable: false) }
            try store.remove(r, commit: true)
            guard store.calendarItem(withIdentifier: id) == nil else { throw ToolFailure("提醒删除未核实", retryable: false, outcomeUnknown: true) }
        case "reminder_status":
            let store = EventStoreBox.shared.refreshed()
            guard let expected = a["reminder"], let id = expected["id"]?.string, let r = store.calendarItem(withIdentifier: id) as? EKReminder, CalendarSkills.reminderJSON(r) == expected, r.lastModifiedDate?.timeIntervalSince1970 == a["modified"]?.number, let before = a["before"]?.bool else { throw ToolFailure("提醒事项已变化或不存在", retryable: false) }
            r.isCompleted = before; try store.save(r, commit: true)
            guard let actual = store.calendarItem(withIdentifier: id) as? EKReminder, actual.isCompleted == before else { throw ToolFailure("提醒撤销未核实", retryable: false, outcomeUnknown: true) }
        case "file_deleted":
            guard let from = a["from"]?.string, from.hasPrefix("最近删除/"), let to = a["to"]?.string else { throw ToolFailure("文件恢复凭证无效", retryable: false) }
            let src = try FileSkills.resolve(from, root: filesRoot), dst = try FileSkills.resolve(to, root: filesRoot)
            guard FileManager.default.fileExists(atPath: src.path), !FileManager.default.fileExists(atPath: dst.path), FileManager.default.fileExists(atPath: dst.deletingLastPathComponent().path) else { throw ToolFailure("原路径已占用或文件不存在，不能覆盖恢复", retryable: false) }
            try FileManager.default.moveItem(at: src, to: dst)
            guard FileManager.default.fileExists(atPath: dst.path), !FileManager.default.fileExists(atPath: src.path) else { throw ToolFailure("文件恢复未核实", retryable: false, outcomeUnknown: true) }
        default: throw ToolFailure("不支持撤销", retryable: false)
        }
    }
}
