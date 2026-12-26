import Foundation

public protocol ComputerInputRouting: HostApprovalTool {
    func usesAutomaticInputRouting(device: String) async -> Bool
}

public enum ComputerInputRoute {
    static let pairs = [
        "click": "click_background",
        "click_at": "click_background_at",
        "scroll": "scroll_background",
        "scroll_at": "scroll_background_at",
        "set_value": "set_value_background"
    ]

    static func foregroundName(_ action: String) -> String? {
        if pairs[action] != nil { return action }
        return pairs.first { $0.value == action }?.key
    }

    public static func allowsBackground(name: String, arguments: JSONValue) -> Bool {
        guard name == "computer_use", let action = arguments["action"]?.string else { return false }
        return pairs.values.contains(action) || action == "scroll_to_visible" ||
            AgentRunner.isFreshComputerObservation(.init(id: "scope", name: name, arguments: arguments))
    }

    // An explicit restriction follows this target for the task, including
    // continuation. Omission on the next model call cannot relax it.
    static func preservingScope(_ call: ToolCall, progress: TaskProgress?) -> ToolCall {
        guard call.name == "remote_tool_action", var outer = call.arguments.object,
              outer["name"]?.string == "computer_use", let device = outer["device"]?.string,
              outer["background_only"] == nil || outer["background_only"] == .bool(false),
              let progress else { return call }
        let app = outer["arguments"]?["app"]?.string
        let strict = progress.evidence.contains { entry in
            guard entry.tool == call.name, let args = entry.arguments,
                  args["device"]?.string == device, args["name"]?.string == "computer_use",
                  args["background_only"]?.bool == true else { return false }
            let target = args["arguments"]?["app"]?.string
            return target == nil || target == "*" || app == nil || app == "*" || app == target
        }
        guard strict else { return call }
        var constrained = call
        outer["background_only"] = .bool(true)
        constrained.arguments = .object(outer)
        return constrained
    }

    static func choice(for call: ToolCall, progress: TaskProgress?, run: RunSnapshot? = nil) -> ToolCall? {
        guard call.name == "remote_tool_action", var outer = call.arguments.object,
              outer["name"]?.string == "computer_use",
              let device = outer["device"]?.string, !device.isEmpty,
              var args = outer["arguments"]?.object, let requested = args["action"]?.string,
              let foreground = foregroundName(requested), let background = pairs[foreground],
              let app = args["app"]?.string, !app.isEmpty, app != "*",
              let snapshot = args["snapshot"]?.string, !snapshot.isEmpty,
              let progress, !AgentRunner.computerInputDeferredForTarget(call, progress: progress),
              !AgentRunner.computerInputNeedsReconciliation(call, evidence: progress.evidence),
              !AgentRunner.computerInputHasPendingJob(call, progress: progress) else { return nil }

        guard let bound=ComputerTarget.latest(call,progress:progress,run:run), bound.snapshot==snapshot,
              let front=bound.state["foreground"]?.bool else { return nil }
        let observation=bound.state, window=bound.window
        if foreground == "scroll_at" || foreground == "click_at" {
            guard observation["coordinateInputAvailable"]?.bool == true else { return nil }
        } else {
            guard let id = args["element"]?.string, !id.isEmpty,
                  let rows = observation["elements"]?.array?.filter({ $0["element"]?.string == id }),
                  rows.count == 1, rows[0]["contextOnly"]?.bool != true, rows[0]["enabled"]?.bool != false else { return nil }
            if foreground == "set_value" {
                // Never promote a background edit into the less restrictive
                // foreground edit policy. Absent value evidence on an exact editor
                // requires the same live empty check on Mac as an observed empty value.
                let row = rows[0]
                guard !front, row["valueIsEmpty"]?.bool == true ||
                    (row["valueIsEmpty"] == nil && row["setValue"]?.bool == true) else { return nil }
            }
        }
        if front {
            let keyboardReady = observation["focusedWindow"]?.number == window && observation["foregroundInputAvailable"]?.bool == true
            // IT-1223-CU-IDLE. On this exact post-action handle the Mac
            // holds the next dispatch until idle. Explicit scope still wins.
            let settling=observation["inputState"]?.string=="settling_after_input" && observation["focusedWindow"]?.number==window
            guard outer["background_only"] == nil || outer["background_only"] == .bool(false),
                  settling || (observation["pointerInputAvailable"]?.bool ?? keyboardReady) else { return nil }
        }
        let selected = front ? foreground : background
        guard requested != selected else { return nil }
        args["action"] = .string(selected)
        outer["arguments"] = .object(args)
        var routed = call
        routed.arguments = .object(outer)
        return routed
    }
}
