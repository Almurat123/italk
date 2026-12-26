import Foundation

public enum ComputerTarget {
    public static let guidance = """
    settling_after_input 表示 Mac 正在等待上一动作后的短暂静默。当前窗口和编辑焦点已确认时直接用本次快照提交下一步一次。不要为等候而重复截图、点击或切换窗口。
    用户要求在屏幕上打开或操作当前浏览器时用 computer_use，按需 open_app，再核实窗口。已获授权且在前台时用 key(cmd+l) 定位地址栏，确认焦点后 type 搜索词，仅在用户要求执行搜索时 key(return)，核实页面。滚动前确认内容区，滚动后核对可见内容。允许独立浏览器时用 browser_use（远程传 name:"browser_use"），search(query) 在独立 Chrome 用百度搜索，navigate(url) 打开指定国内站点。按回执的 text、title、url、snapshot、elements 操作。scroll(direction:"down"或"up") 后查看 scroll.status 和可见文字，at_boundary 表示到边界。独立会话不代表用户屏幕上的浏览器已打开。遵循用户指定的浏览器和搜索引擎。
    电脑操作直接调用 remote_tool_action(device:设备ID,name:"computer_use",arguments:{action:"list_windows"})。未知 app 时传这一个 action，不传应用名或 *。拿到 app 和 window 后优先 observe_window，一次取得窗口图、控件和焦点；inspect_image 只放外层。已知控件可直接输入时不再找坐标。点击后的 postObservation 是同一窗口的新观察，核对 title、focusedControl、valueIsEmpty 和输入框。焦点已在目标编辑框就立即 type(app,snapshot,value)，snapshot 使用新观察的值，参数不带 window 或 element。只需写空白框时也可直接 set_value(app,snapshot,element,value)。观察已足够就执行下一步，不反复截图或查询目录。未派发且需继续时保留进度，勿尝试 focus_app 或其他输入路径。
    会话切换后以新页面为准。先看当前可编辑控件、nearEditor 相邻按钮与截图。新聊天占位符、灰色建议、历史消息、按钮名称均不能代替真实草稿。控件不完整时 find_controls(app,window,query:"AXTextArea") 按角色查找，再查 AXTextField。按当前布局区分聊天框与搜索框。发送、语音和停止按钮可能在同一位置随输入切换，输入后重新观察并识别。要求输入就只写草稿，不按 Tab 接受建议，不按回车或发送。
    完整窗口截图可直接用 click_at(app,snapshot,x,y) 点击当前图中明确可见的位置。上次查询的文字只是参照，不限制落点。像素坐标需要按宽高分别换算到 0–1000。不要因聊天框没有标题就滚动历史消息。同一目标定位无结果时换用控件角色或已获得的画面，不重复相同截图。
    精确窗口的 click 或 click_background 使用本次 snapshot 和 element 即可。clickRoute=window_point 表示 Mac 会核对落点并直接点击，无需 AXPress。只有控件快照时不要把 bounds 当截图坐标。若 targetMatch 为 incomplete_index，先对同一 window 用 find_controls 精查。操作后核对选中状态、标题或实际内容，再继续输入。
    如果当前窗口标题已经与目标会话完全相符，先核实当前内容，再继续处理输入框，无需重新点击侧栏。前台点击、滚动与键盘焦点分开判断。focus_unconfirmed 仅说明尚未确认键盘焦点，有当前窗口定位证据即可请求点击。仅在实际回执表明拒绝时停止该次输入，不要把观察结果说成系统拒绝。
    桌面操作：list_windows 确认 app 和窗口。找文字、会话、图标或输入框优先 locate(app,window,target)，target 写画面上的完整名称。它只定位，不点击。读取目标后用 click(app,target) 或 set_value(app,target,value)，后台使用 click_background 或 set_value_background；均可传 snapshot，不能混用 element 和 target。也可以用最新的 element。窗口外框、描述或近似名称不能证明位置。没有匹配时查 targetMatch、可见文字或请用户澄清，不反复截图、focus_app 或改截整屏。输入后先查 postObservation 和新画面，验证标题、选中项或草稿。completed 仅代表工具结束；结果不确定不要重复输入。明确要求截图时照常交付。
    """

    public static func native(_ receipt: JSONValue) -> JSONValue? {
        guard let raw = receipt["output"] else { return nil }
        return raw.string.flatMap(JSONValue.parse) ?? raw
    }

    public static func match(_ target: String, in observation: JSONValue, grounding: JSONValue? = nil) -> JSONValue {
        func result(_ status: String, _ extra: [String:JSONValue] = [:]) -> JSONValue {
            var fields = extra
            fields["status"] = .string(status)
            fields["target"] = .string(target)
            fields["snapshot"] = observation["snapshot"]
            fields["window"] = observation["window"]
            // IT-1222-CU-COMPOSER. A failed label match leaves the current
            // window usable. Return actual alternatives, never a guessed action.
            if ["unresolved","incomplete_index","needs_window_image"].contains(status) {
                let editors=(observation["elements"]?.array ?? []).filter {
                    $0["enabled"]?.bool != false && $0["contextOnly"]?.bool != true &&
                        ["AXTextArea","AXTextField","AXSearchField"].contains($0["role"]?.string ?? "")
                }.compactMap { $0["element"] }
                if !editors.isEmpty { fields["editorCandidates"] = .array(Array(editors.prefix(8))) }
                fields["hint"] = .string("仅名称未匹配。核对当前编辑控件与相邻按钮，或按当前窗口图用 click_at。不要重复查同一标签。")
            }
            return .object(fields)
        }
        guard !target.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, target.count <= 240,
              observation["ok"]?.bool == true, observation["snapshot"]?.string != nil,
              observation["window"]?.number != nil else { return result("not_bound") }
        // IT-1222-CU-ROW (DesktopNativeModelBridge.swift). A web row and its
        // text child can share a name. Prefer the control, then a single
        // host-verified pointer target. Never count a scroll action as press.
        let matches = (observation["elements"]?.array ?? []).filter { $0["label"]?.string == target }
        let controls = matches.filter { row in
            guard let role = row["role"]?.string,
                  !["AXWindow","AXMenuBar","AXMenuBarItem"].contains(role) else { return false }
            return row["actions"]?.array?.contains(.string("AXPress")) == true ||
                row["setValue"]?.bool == true || ["AXButton","AXLink","AXTextField","AXTextArea","AXSearchField"].contains(role)
        }
        let candidates = controls.isEmpty ? matches.filter { $0["clickRoute"]?.string == "window_point" } : controls
        if candidates.count > 1 { return result("ambiguous") }
        var clippedBox: [Double]?
        if let row = candidates.first {
            guard row["enabled"]?.bool != false, row["contextOnly"]?.bool != true,
                  let element = row["element"]?.string, !element.isEmpty else { return result("unavailable") }
            if observation["indexClipped"]?.bool == true {
                // A clipped tree alone cannot establish uniqueness. Permit
                // independent crop evidence only inside this row on this image.
                guard observation["coordinateInputAvailable"]?.bool == true,
                      row["clickRoute"]?.string == "window_point",row["setValue"]?.bool != true,
                      let box = row["windowBox"]?.array?.compactMap(\.number),box.count==4,
                      box.allSatisfy({(0...1000).contains($0)}),box[0]<box[2],box[1]<box[3] else {
                    return result("incomplete_index")
                }
                clippedBox=box
            } else {
                // IT-1222-CU-POINTER (ComputerInputRouting.swift). Electron may expose
                // the exact editor before its value. Only the host can confirm it live.
                var fields: [String:JSONValue] = ["element":.string(element),"role":row["role"] ?? .null]
                if row["setValue"]?.bool == true && row["valueIsEmpty"] == nil {
                    fields["requiresLiveEmptyCheck"] = .bool(true)
                }
                fields["editable"] = .bool(row["setValue"]?.bool == true && row["valueIsEmpty"]?.bool == true)
                fields["clickRoute"]=row["clickRoute"]
                return result("element", fields)
            }
        }
        guard observation["coordinateInputAvailable"]?.bool == true else { return result("needs_window_image") }
        let labels = (observation["ocr"]?.array ?? []).filter { $0["text"]?.string == target }
        if labels.count > 1 || grounding?["status"]?.string == "ambiguous" { return result("ambiguous") }
        guard grounding?["status"]?.string == "crop_checked", let rows = grounding?["targets"]?.array,
              rows.count == 1, let proof = rows.first?["evidence"]?.string,
              ["vlm_crop_checked","ocr_crop_checked"].contains(proof),
              let box = rows.first?["bbox_2d"]?.array, box.count == 4 else { return result("unresolved") }
        let n = box.compactMap(\.number)
        guard n.count == 4, n.allSatisfy({ (0...1000).contains($0) && $0.rounded() == $0 }),
              n[2] > n[0], n[3] > n[1], (n[2]-n[0])*(n[3]-n[1]) < 600_000 else { return result("unresolved") }
        let x=((n[0]+n[2])/2).rounded(),y=((n[1]+n[3])/2).rounded()
        if let b=clippedBox,!(b[0]..<b[2]).contains(x) || !(b[1]..<b[3]).contains(y) {return result("incomplete_index")}
        return result("point",["x":.number(x),"y":.number(y),"evidence":.string(proof)])
    }

    // Stop only consecutive failed lookups on identical pixels. A different
    // query or a newly available control means the model has new evidence.
    static func stalled(_ reads: [TaskProgress.Evidence], run: RunSnapshot? = nil) -> Bool {
        guard reads.count == 3, let first = reads.first, let target = first.arguments?["vision_target"]?.string,
              !target.isEmpty else { return false }
        var frame: String?
        for read in reads {
            let record = run.flatMap { $0.sideEffects["\($0.runId)/\(read.id)"] }
            guard read.succeeded, read.tool == first.tool, read.arguments == first.arguments,
                  let output = read.output ?? record?.output?.value, output["completed"]?.bool == true,
                  let id = read.externalId, output["jobId"]?.string == id,
                  output["targetMatch"]?["status"]?.string == "unresolved",
                  let next = native(output)?["frameID"]?.string, !next.isEmpty, frame == nil || frame == next else { return false }
            frame = next
        }
        return true
    }

    // Canonicalize before preparing, approval and journaling. A named read
    // is the existing combined capture, never a display-wide request.
    static func read(_ call: ToolCall) -> ToolCall {
        let remote = call.name == "remote_tool_action"
        guard var outer = call.arguments.object, remote ? outer["name"]?.string == "computer_use" : call.name == "computer_use",
              var args = remote ? outer["arguments"]?.object : outer,
              let action = args["action"]?.string, ["locate","observe_window","capture"].contains(action),
              let target = args["target"]?.string, !target.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              target.count <= 240, outer["vision_target"] == nil || outer["vision_target"]?.string == target else { return call }
        args.removeValue(forKey:"target")
        // A read creates a fresh handle. Never submit an old handle as a
        // parameter of a new named observation.
        if args["window"]?.number != nil { args.removeValue(forKey:"snapshot") }
        if action == "locate" { args["action"] = .string("observe_window") }
        if remote { outer["arguments"] = .object(args) } else { outer = args }
        outer["vision_target"] = .string(target)
        var named = call
        named.arguments = .object(outer)
        return named
    }

    // IT-1222-CU-FOCUS. Target resolution, routing and the dispatch gate
    // must use the same completed evidence, including oversized AX trees.
    struct BoundWindow {
        let state: JSONValue
        let receipt: JSONValue
        let target: String?
        let snapshot: String
        let window: Double
    }
    // IT-1223-CU-EDIT (DesktopNativeModelBridge.swift). Accept common literal
    // input spellings only on an exact receipt. Never invent a handle from a
    // title, use a past window, or replace an explicit snapshot.
    static func literalInput(_ call:ToolCall,progress:TaskProgress?,run:RunSnapshot?=nil)->ToolCall {
        let remote=call.name=="remote_tool_action"
        guard var outer=call.arguments.object,
              remote ? outer["name"]?.string=="computer_use" : call.name=="computer_use",
              var args=remote ? outer["arguments"]?.object : outer,
              let action=args["action"]?.string,["type_text","type","set_value","set_value_background"].contains(action),
              let literal=(args["value"] ?? args["text"])?.string,!literal.isEmpty,
              args["text"]==nil || args["text"] == .string(literal),
              let bound=latest(call,progress:progress,run:run) else{return call}
        let typing=action=="type" || action=="type_text"
        if args["snapshot"]==nil {
            guard typing,args["window"]?.number==bound.window,
                  bound.state["foreground"]?.bool==true,bound.state["focusedWindow"]?.number==bound.window,
                  let role=bound.state["focusedControl"]?["role"]?.string,
                  ["AXTextArea","AXTextField","AXSearchField","AXComboBox"].contains(role) else{return call}
            args["snapshot"] = .string(bound.snapshot)
        }
        if typing {args["action"] = .string("type")}
        args["value"] = .string(literal)
        args.removeValue(forKey:"text")
        args.removeValue(forKey:"window")
        if remote {outer["arguments"] = .object(args)} else {outer=args}
        var result=call
        result.arguments = .object(outer)
        return result
    }
    static func latest(_ call: ToolCall, progress: TaskProgress?, run: RunSnapshot? = nil) -> BoundWindow? {
        let remote = call.name == "remote_tool_action"
        guard let progress, let outer = call.arguments.object,
              remote ? outer["name"]?.string == "computer_use" : call.name == "computer_use",
              let device = remote ? outer["device"]?.string : "local",
              let args = remote ? outer["arguments"]?.object : outer,
              !device.isEmpty, let app = args["app"]?.string, !app.isEmpty, app != "*",
              let last = progress.evidence.last(where: { entry in
                  entry.tool == call.name && (!remote || (entry.arguments?["device"]?.string == device && entry.arguments?["name"]?.string == "computer_use"))
              }), last.succeeded, let job = last.externalId, !job.isEmpty,
              progress.continuedFrom.map({ !last.id.hasPrefix($0.uuidString + "/") }) ?? true,
              let source = remote ? last.arguments?["arguments"] : last.arguments, source["app"]?.string == app else { return nil }
        let record = run.flatMap { $0.sideEffects["\($0.runId)/\(last.id)"] }
        let original = record?.status == .completed && record?.toolName == last.tool ? record?.output : nil
        guard let receipt = last.output ?? (original?.externalId == job ? original?.value : nil),
              receipt["completed"]?.bool == true, receipt["ok"]?.bool == true,
              receipt["jobId"]?.string == job, receipt["device"]?.string == device,
              let native = native(receipt), native["ok"]?.bool == true, native["application"]?.string == app else { return nil }
        let read = ["observe","find_controls","observe_window","capture"].contains(source["action"]?.string ?? "")
        guard let state = read ? native : native["postObservation"], state["ok"]?.bool == true, state["application"]?.string == app,
              let snapshot = state["snapshot"]?.string, !snapshot.isEmpty,
              let window = state["window"]?.number, UInt32(exactly:window).map({ $0 > 0 }) == true,
              args["snapshot"] == nil || args["snapshot"]?.string == snapshot,
              args["window"] == nil || args["window"]?.number == window,
              source["window"] == nil || source["window"]?.number == window else { return nil }
        return BoundWindow(state:state,receipt:receipt,target:read ? last.arguments?["vision_target"]?.string : nil,snapshot:snapshot,window:window)
    }

    // IT-1222-CU-PIXELS (DesktopNativeModelBridge.swift). Some providers return
    // click(window,x,y) for a point. Resolve it against the current capture
    // before approval, without consuming a tool attempt or changing its scope.
    static func coordinateInput(_ call:ToolCall, progress:TaskProgress?, run:RunSnapshot? = nil) -> ToolCall {
        let remote = call.name == "remote_tool_action"
        guard let progress,var outer=call.arguments.object,
              remote ? outer["name"]?.string == "computer_use" : call.name=="computer_use",
              var args=remote ? outer["arguments"]?.object : outer,
              let action=args["action"]?.string,
              ["click","click_background","click_at","click_background_at","double_click","right_click","scroll_at","scroll_background_at","drag"].contains(action),
              args["target"] == nil,
              let snapshot=args["snapshot"]?.string,
              let bound=latest(call,progress:progress,run:run),snapshot==bound.snapshot else{return call}
        if let element=args["element"] {
            // The window is a constraint, never an extra argument for a token.
            // latest() checks it against the same device, receipt and snapshot.
            guard ["click","click_background"].contains(action),args["window"] != nil,
                  args["x"]==nil,args["y"]==nil,let id=element.string,!id.isEmpty,
                  let hits=bound.state["elements"]?.array?.filter({$0["element"] == element}),
                  hits.count==1,hits[0]["enabled"]?.bool != false,hits[0]["contextOnly"]?.bool != true else{return call}
        } else {
            guard let x=args["x"]?.number,let y=args["y"]?.number,
                  [x,y].allSatisfy({ (0...1000).contains($0) && $0.rounded()==$0 }),
                  bound.state["coordinateInputAvailable"]?.bool == true else{return call}
            if action=="click" || action=="click_background" { args["action"] = .string(action+"_at") }
        }
        args.removeValue(forKey:"window")
        if remote {outer["arguments"] = .object(args)} else {outer=args}
        var result=call
        result.arguments = .object(outer)
        return result
    }

    static func input(_ call: ToolCall, progress: TaskProgress?, run: RunSnapshot? = nil) -> ToolCall {
        let remote = call.name == "remote_tool_action"
        guard let progress, var outer = call.arguments.object,
              remote ? outer["name"]?.string == "computer_use" : call.name == "computer_use",
              var args = remote ? outer["arguments"]?.object : outer,
              let action = args["action"]?.string, ["click","click_background","set_value","set_value_background"].contains(action),
              let target = args["target"]?.string, let app = args["app"]?.string, !app.isEmpty, app != "*",
              args["element"] == nil, args["x"] == nil, args["y"] == nil,
              let bound = latest(call,progress:progress,run:run) else { return call }
        let snapshot = bound.snapshot, receipt = bound.receipt
        let visual = bound.target == target && receipt["screenObservation"]?["taskId"] == receipt["jobId"]
            ? receipt["screenObservation"]?["grounding"] : nil
        let hit = match(target, in:bound.state, grounding:visual)
        if let id = hit["element"], hit["status"]?.string == "element" {
            if action.hasPrefix("set_value") && hit["editable"]?.bool != true &&
                hit["requiresLiveEmptyCheck"]?.bool != true { return call }
            args["element"] = id
        } else if hit["status"]?.string == "point", action.hasPrefix("click") {
            args["action"] = .string(action == "click" ? "click_at" : "click_background_at")
            args["x"] = hit["x"]; args["y"] = hit["y"]
        } else { return call }
        args["snapshot"] = .string(snapshot)
        args.removeValue(forKey:"target")
        args.removeValue(forKey:"window")
        var resolved = call
        if remote { outer["arguments"] = .object(args); resolved.arguments = .object(outer) }
        else { resolved.arguments = .object(args) }
        return resolved
    }
}
