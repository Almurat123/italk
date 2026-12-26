import Foundation

/// A visible step of a run, emitted as events so the UI can show skills, tools, approvals and failures as they happen.
public struct ToolActivity: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case skill, tool, approval, web }
    public enum State: String, Codable, Sendable { case running, succeeded, failed, needsPermission, awaitingApproval, declined, cancelled }
    public var callId: String
    public var name: String
    public var kind: Kind
    public var state: State
    public var title: String
    public var detail: String
    public var summary: String
    public var facts: [[String]]                // [label, value]
    public var sources: [UIComponent.SearchHit]
    public var recovery: PermissionRecovery
    public var permission: String?
    public var symbol: String
    /// What the tool really does, from its declared capability and side effect (companion signals). nil for steps recorded without it.
    public var operation: CompanionOperation? = nil
    public var foregroundDeferred: Bool? = nil
    /// Bound host job; its approval is owned by the host, not this trace row.
    public var hostJobID: String? = nil

    public init(callId: String, name: String, kind: Kind, state: State, title: String, detail: String, summary: String, facts: [[String]],
                sources: [UIComponent.SearchHit], recovery: PermissionRecovery, permission: String?, symbol: String, operation: CompanionOperation? = nil, foregroundDeferred: Bool? = nil, hostJobID: String? = nil) {
        self.callId = callId; self.name = name; self.kind = kind; self.state = state; self.title = title; self.detail = detail
        self.summary = summary; self.facts = facts; self.sources = sources; self.recovery = recovery; self.permission = permission
        self.symbol = symbol; self.operation = operation; self.foregroundDeferred = foregroundDeferred; self.hostJobID = hostJobID
    }
}

public extension Capability {
    var symbol: String {
        switch self {
        case .calendar: "calendar"; case .reminders: "checklist"; case .alarms: "alarm"; case .notifications: "bell"; case .health: "heart.text.square"
        case .watch: "applewatch"; case .maps: "map"; case .location: "location"; case .weather: "cloud.sun"; case .contacts: "person.crop.circle"
        case .communication: "message"; case .photos: "photo"; case .camera: "camera"; case .vision: "eye"; case .files: "folder"; case .documents: "doc.richtext"
        case .audio: "waveform"; case .media: "music.note"; case .home: "house"; case .sensors: "figure.walk"; case .device: "iphone"; case .bluetooth: "dot.radiowaves.left.and.right"
        case .nfc: "wave.3.right"; case .clipboard: "doc.on.clipboard"; case .apps: "arrow.up.forward.app"; case .shortcuts: "square.stack.3d.up"; case .thirdPartySkills: "puzzlepiece.extension"
        case .web: "globe"; case .translation: "character.bubble"; case .memory: "bookmark"; case .language: "text.magnifyingglass"; case .spotlight: "magnifyingglass"
        default: "gearshape"
        }
    }
}

public extension ToolSpec {
    /// IT-1225-PULSE (apps/iOS/RareAIComponents.swift). Visual tools start with
    /// conditions or OCR details. Give the UI an action, keep the model's full spec.
    var activityTitle: String {
        if name == "guide_video_frame" { return "标注画面" }
        if name == "vision_analyze_image" { return "识别图片" }
        let cut = description.firstIndex { "（(，,。；;".contains($0) } ?? description.endIndex
        return String(description[description.startIndex..<cut]).prefix(16).description
    }
}

enum ActivityText {
    /// One line describing the arguments: values only, long ones clipped.
    static func detail(_ args: JSONValue) -> String {
        guard let o = args.object else { return "" }
        let internalKeys: Set<String> = ["device", "deviceid", "peerid", "jobid", "taskid", "runid", "callid", "snapshot", "element", "id", "token", "apikey", "authorization", "idempotencykey"]
        let parts = o.sorted { $0.key < $1.key }.compactMap { key, v -> String? in
            guard !internalKeys.contains(key.lowercased().replacingOccurrences(of: "_", with: "")) else { return nil }
            switch v {
            case .string(let s): return s.isEmpty ? nil : String(s.prefix(36))
            case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
            case .bool(let b): return b ? "是" : "否"
            default: return nil
            }
        }
        return parts.joined(separator: " · ")
    }

    // IT1225-TRACE (apps/iOS/RareAIComponents.swift). A call's target can distinguish
    // adjacent operations without persisting shell arguments, typed text or device IDs.
    static func remoteDetail(_ call: ToolCall) -> String {
        guard ["remote_tool_call", "remote_tool_action"].contains(call.name),
              let args = call.arguments["arguments"] else { return "" }
        switch call.arguments["name"]?.string ?? call.arguments["tool"]?.string {
        case "run_command":
            return ToolActivity.commandHint(args["command"]?.string ?? "")
        case "list_directory", "read_file", "write_file", "edit_file", "search_text":
            guard let path = args["path"]?.string, !path.isEmpty, !path.contains("://") else { return "" }
            let name = (path as NSString).lastPathComponent
            return String(name.prefix(60).prefix { !$0.isNewline })
        case "list_tools":
            let tool = args["tool"]?.string ?? ""
            return ["run_command", "list_directory", "read_file", "write_file", "edit_file", "search_text",
                    "computer_use", "computer_screenshot", "open_url", "web_fetch", "browser_use"].contains(tool) ? tool : ""
        case "web_fetch", "open_url":
            return URL(string: args["url"]?.string ?? args["target"]?.string ?? "")?.host ?? ""
        default: return ""
        }
    }

    /// Remote protocol arguments (peer IDs, job IDs, action names, snapshots) are
    /// for execution, not the chat chrome. Describe the actual operation instead.
    static func remoteTitle(_ call: ToolCall) -> String? {
        let name = call.arguments["name"]?.string ?? call.arguments["tool"]?.string ?? ""
        let action = call.arguments["arguments"]?["action"]?.string ?? call.arguments["action"]?.string ?? ""
        switch call.name {
        case "remote_list_devices": return "检查电脑连接"
        case "remote_job_status": return "检查电脑任务进度"
        case "remote_tool_call", "remote_tool_action":
            switch name {
            case "list_tools": return "检查电脑可用功能"
            case "list_directory": return "查看电脑文件夹"
            case "read_file": return "读取电脑文件"
            case "computer_screenshot": return "截取电脑屏幕"
            case "write_file", "edit_file": return "修改电脑文件"
            case "run_command": return "执行电脑命令"
            case "open_url": return "打开网页"
            case "search_text": return "搜索电脑文件"
            case "web_fetch": return "读取网页"
            case "browser_use": return "操作电脑浏览器"
            case "computer_use":
                switch action {
                case "capture": return "截取电脑窗口"
                case "observe", "observe_window", "find_controls": return "查看电脑窗口"
                case "list_apps", "list_installed_apps": return "查看电脑应用"
                case "list_windows": return "查看电脑窗口"
                case "open_app": return "打开电脑应用"
                case "focus_app": return "切换电脑应用"
                case "click", "click_background", "click_at", "click_background_at", "double_click", "right_click": return "点击电脑控件"
                case "type", "set_value", "set_value_background": return "输入电脑内容"
                case "scroll", "scroll_background", "scroll_background_at", "scroll_at": return "滚动电脑页面"
                case "key", "global_key", "system_shortcut": return "执行电脑快捷键"
                case "system_status", "list_displays", "list_volumes", "audio_status": return "查看电脑状态"
                case "set_volume", "set_mute": return "调整电脑声音"
                case "open_settings": return "打开电脑设置"
                default: return "操作电脑"
                }
            default: return "调用电脑功能"
            }
        default: return nil
        }
    }

    /// Key figures for native visualization: tool-provided facts, else the first scalar fields of the result.
    static func facts(_ out: ToolOutput) -> [[String]] {
        if let f = out.facts, !f.isEmpty { return f.prefix(16).map { [$0.label, $0.value] } }
        guard let o = out.value.object else { return [] }
        let skip: Set<String> = ["note", "source", "verified", "ok", "id", "text", "more", "pageId"]
        var rows: [[String]] = []
        for (k, v) in o.sorted(by: { $0.key < $1.key }) where !skip.contains(k) {
            switch v {
            case .string(let s) where s.count <= 30: rows.append([k, s])
            case .number(let n): rows.append([k, n == n.rounded() ? String(Int(n)) : String(format: "%.1f", n)])
            default: break
            }
            if rows.count >= 4 { break }
        }
        return rows
    }
}

public extension ToolActivity {
    /// IT1225-TRACE. This is a label, never a shell parser or an authorization
    /// check. Keep the executable and known subcommand or source file only.
    /// Both a fresh invocation and an older paired host receipt use this projection.
    static func commandHint(_ command: String) -> String {
        var words = command.prefix(4000).split(whereSeparator: \.isWhitespace)[...]
        if words.first == "cd", words.count > 3, words[2] == "&&" { words = words.dropFirst(3) }
        guard let first = words.first else { return "" }
        let name = (String(first) as NSString).lastPathComponent
        let actions: [String: Set<String>] = [
            "git": ["status", "diff", "show", "log", "branch", "ls-files", "grep", "rev-parse", "blame"],
            "swift": ["build", "run", "test", "package"], "npm": ["run", "install", "test", "start", "build"]
        ]
        if let subcommands = actions[name] {
            if let next = words.dropFirst().first, subcommands.contains(String(next)) { return "\(name) \(next)" }
            return name
        }
        guard ["rg", "grep", "sed", "awk", "ls", "find", "cat", "tail", "head", "wc", "nl", "sort", "diff", "du",
               "pwd", "df", "stat", "xcodebuild", "xcrun", "make", "node", "python", "python3", "sh", "bash", "zsh"]
            .contains(name) else { return "" }
        let inputs = words.dropFirst().prefix { !["|", "||", "&&", ";"].contains($0) }
        let files = inputs.compactMap { word -> String? in
            let path = word.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            guard !path.contains(":"), !path.contains("="), !path.hasPrefix("-") else { return nil }
            let basename = (path as NSString).lastPathComponent
            guard ["swift","m","h","cpp","ts","tsx","js","mjs","py","rs","go","md","css","html"]
                .contains((basename as NSString).pathExtension.lowercased()) else { return nil }
            return String(basename.prefix(60))
        }
        if let file = files.first { return "\(name) · \(file)" }
        if name == "rg", inputs.first == "--files" { return "rg --files" }
        return name
    }
}

/// Phrases that say an action was completed. A final answer that claims one without any tool having run is not trusted.
public enum ActionClaims {
    public static func claimsCompletion(_ text: String) -> Bool {
        analyze(text).claimsCompletion
    }

    // IT1225-UIReality (apps/UITests/AssistantUITests.swift). Labels, examples
    // and CSS are not claims about real tools. Exclude only complete fenced
    // blocks, keeping prose on every side and all text after an unclosed fence.
    static func analyze(_ text: String) -> (prose: String, claimsCompletion: Bool) {
        var prose = text
        if text.contains("```") || text.contains("~~~") {
            var cursor = text.startIndex
            var visible = ""
            for block in GenUIFence.blocks(in: text, includeCode: true) where block.closed {
                visible += text[cursor..<block.range.lowerBound]
                cursor = block.range.upperBound
            }
            if cursor != text.startIndex { prose = visible + text[cursor...] }
        }
        let completed = prose.range(of: "已(经)?(成功)?(为你|帮你|给你)?(设置|设定|创建|新建|添加|删除|取消|发送|保存|打开|播放|拨打|安排|记录|写入|预约|订|开启|关闭)", options: .regularExpression) != nil
            || prose.range(of: "(设置|创建|添加|保存|发送|安排)(好|成功|完成)了", options: .regularExpression) != nil
        return (prose, completed)
    }
}
