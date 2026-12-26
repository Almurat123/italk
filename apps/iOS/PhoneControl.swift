#if ITALK_SOLO
import Foundation
import UIKit
import AgentRuntime
import PhoneKit


actor SoloPhoneSession {
    let targets: [String]
    let link: PhoneLink
    private struct Observation {
        let id = UUID().uuidString
        let run: UUID
        let target: String
        let pid: Int64
        let rows: [PhoneLaunch.Control]
        let date = ContinuousClock.now
    }
    private var pending: Observation?
    private var stopped = false
    private var busy = false
    private var uncertain = false
    init(targets:[String], link:PhoneLink) {
        self.targets=targets
        self.link=link
    }
    private func screen(_ pid:Int64, size:CGSize) async throws -> [PhoneLaunch.Control] {
        let data = try await link.read(pid:pid)
        let raw = try JSONDecoder().decode([PhoneLaunch.Control].self, from:data)
        guard let valid = PhoneLaunch.validControls(raw, size:size) else {throw PhoneIssue.invalid}
        return valid
    }
    private func check(_ end:ContinuousClock.Instant) throws {
        guard !stopped, !Task.isCancelled, ContinuousClock.now < end else {throw PhoneIssue.invalid}
    }
    func run(_ name:String, _ args:JSONValue, runId:UUID) async throws -> ToolOutput {
        if name == "phone_stop" {
            stopped=true;pending=nil
            guard await link.stop() else {
                throw ToolFailure("输入已停止，请检查系统屏幕共享和 VPN 是否已结束。",retryable:false)
            }
            return .init(value:.object(["stopped":.bool(true)]),summary:"手机操作已停止")
        }
        guard !busy,!stopped,!uncertain,let target=args["app"]?.string,targets.contains(target),
              name=="phone_observe" || name=="phone_use" else {
            throw ToolFailure("目标未获授权或会话不可用。",retryable:false)
        }
        busy=true
        defer {busy=false}
        let end=ContinuousClock.now + .seconds(17)
        let previous=pending
        pending=nil
        let input=name=="phone_use"
        if input {
            guard let previous, previous.target==target,previous.run==runId,
                  previous.id==args["frame"]?.string, ContinuousClock.now-previous.date < .seconds(60) else {
                throw ToolFailure("请重新观察当前 App。",retryable:false)
            }
        }
        let size = await MainActor.run { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen.bounds.size ?? .zero }
        guard size.width>0,size.height>size.width else {throw ToolFailure("请竖屏使用手机操作。",retryable:false)}
        var active:Int64?
        var dispatched=false
        do {
            try check(end)
            let pid=try await link.visit(target)
            active=pid
            try await Task.sleep(for:.milliseconds(540))
            var rows=try await screen(pid,size:size)
            try check(end)
            if input {
                guard let previous,previous.pid==pid,previous.rows==rows,
                      let action=args["action"]?.string,let index=args["element"]?.number.flatMap(Int.init(exactly:)),
                      rows.indices.contains(index),args["control"]?.string==rows[index].key,
                      ContinuousClock.now-previous.date < .seconds(60),
                      let move=rows[index].move(action,text:args["text"]?.string,size:size) else {throw PhoneIssue.invalid}
                dispatched=true
                try await link.perform(action,x:move.0,y:move.1,endX:move.2,endY:move.3,pid:pid,text:args["text"]?.string)
                try await Task.sleep(for:.milliseconds(480))
                rows=try await screen(pid,size:size)
            }
            try check(end)
            let next=Observation(run:runId,target:target,pid:pid,rows:rows)
            active=nil
            guard await link.back(from:pid) else {throw PhoneIssue.uncertain}
            try check(end)
            pending=next
            let elements:[JSONValue]=rows.enumerated().map { i,row in
                .object(["index":.string(String(i)),"id":.string(row.key),"label":.string(row.label),
                         "role":.string(row.kind),"enabled":.bool(row.enabled),"selected":.bool(row.selected),
                         "emptyFocusedField":.bool(row.blank && row.focused)])
            }
            return .init(value:.object(["frame":.string(next.id),"target":.string(target),"elements":.array(elements),
                "dispatched":.bool(input),"changed":.bool(input && previous?.rows != rows)]),
                summary:input ? "已派发，请核验新界面" : "已观察手机界面")
        } catch {
            if let active {await link.back(from:active)}
            if dispatched || (error as? PhoneIssue) == .uncertain {
                uncertain=true
                throw ToolFailure("手机操作结果未知，禁止重放。",retryable:false,outcomeUnknown:true)
            }
            throw ToolFailure("应用、界面或共享状态未通过检查，未派发输入。",retryable:false)
        }
    }
}
#endif
