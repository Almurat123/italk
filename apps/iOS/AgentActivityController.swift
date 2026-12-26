import Foundation
import ActivityKit
import Observation
import UIKit
import os
import AssistantCore

/// Keeps one Live Activity in sync with the voice session and running agent tasks. It only reflects real state; it does
/// not extend how long iOS lets the app run.
@MainActor final class AgentActivityController {
    private weak var model: AppModel?
    private weak var platform: AgentPlatform?
    private weak var library: ConversationLibrary?
    private weak var localModels: LocalModelCenter?
    private var activity: Activity<AgentActivityAttributes>?
    private var last: AgentActivityAttributes.ContentState?
    private var lastConversationId: String?
    private let log = Logger(subsystem: "com.italk.assistant", category: "live-activity")

    func track(model: AppModel, platform: AgentPlatform, library: ConversationLibrary, localModels: LocalModelCenter) {
        self.model = model; self.platform = platform; self.library = library; self.localModels = localModels
        // Activities left over from a previous process (crash, update) are ended, never shown stale.
        for a in Activity<AgentActivityAttributes>.activities {
            nonisolated(unsafe) let old = a      // Activity is not Sendable in this SDK; it is only used for this one call
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        observe()
    }

    private func observe() {
        guard let model, let platform else { return }
        withObservationTracking {
            _ = model.sessionPhase; _ = model.voice.state; _ = platform.activeConversations; _ = platform.traces; _ = platform.statusLine; _ = platform.isAppBackgrounded; _ = platform.backgroundPausedConversations; _ = library?.currentId; _ = localModels?.usesCloud; _ = localModels?.usesImageModel; _ = localModels?.usesVideoModel; _ = GeneratedImageStore.shared.activeJobs; _ = GeneratedVideoStore.shared.activeJobs
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh(); self?.observe() }
        }
        refresh()
    }

    private func activeConversationId() -> String? {
        if let current = library?.currentId, platform?.activeConversations.contains(current) == true {
            return current.uuidString
        }
        if let active = platform?.activeConversations.first {
            return active.uuidString
        }
        if let current = library?.currentId {
            return current.uuidString
        }
        return lastConversationId
    }

    private func desired() -> AgentActivityAttributes.ContentState? {
        guard let model, let platform else { return nil }
        let waiting = platform.pendingApprovalCount > 0
        let now = Date.now
        let cid = activeConversationId()
        let activeImageJob = GeneratedImageStore.shared.activeJobs.values.first
        let activeVideoJob = GeneratedVideoStore.shared.activeJobs.values.first
        let usesCloud = (localModels?.usesCloud ?? false)
            || (localModels?.usesImageModel ?? false)
            || (localModels?.usesVideoModel ?? false)
            || activeImageJob != nil
            || activeVideoJob != nil
        let localPausedInBackground = !usesCloud && (platform.isAppBackgrounded || (!platform.backgroundPausedConversations.isEmpty && platform.activeConversations.isSubset(of: platform.backgroundPausedConversations)))
        if waiting { return .init(phase: .waitingForYou, detail: "回到 iTalk 确认后继续", progress: nil, conversationId: cid, updatedAt: now) }
        if activeVideoJob != nil {
            return .init(phase: .working, detail: "正在生成视频", progress: nil, conversationId: cid, updatedAt: now)
        }
        if activeImageJob != nil {
            return .init(phase: .working, detail: "正在生成图片", progress: nil, conversationId: cid, updatedAt: now)
        }
        if model.voice.isActive {
            switch model.sessionPhase {
            case .listening, .preparing, .idle: return .init(phase: .listening, detail: "直接说话即可", progress: nil, conversationId: cid, updatedAt: now)
            case .finalizing, .thinking:
                if localPausedInBackground {
                    return .init(phase: .paused, detail: "本地模型切回后继续", progress: nil, conversationId: cid, updatedAt: now)
                }
                return .init(phase: platform.statusLine == nil ? .thinking : .working, detail: platform.statusLine ?? "正在思考", progress: nil, conversationId: cid, updatedAt: now)
            case .speaking, .synthesizing: return .init(phase: .speaking, detail: "说话即可打断", progress: nil, conversationId: cid, updatedAt: now)
            default: return .init(phase: .paused, detail: "点按继续", progress: nil, conversationId: cid, updatedAt: now)
            }
        }
        if !platform.activeConversations.isEmpty {
            if localPausedInBackground {
                return .init(phase: .paused, detail: "本地模型切回后继续", progress: nil, conversationId: cid, updatedAt: now)
            }
            let n = platform.activeConversations.count
            return .init(phase: platform.statusLine == nil ? .thinking : .working, detail: platform.statusLine ?? (n > 1 ? "\(n) 个任务进行中" : "正在回答"), progress: nil, conversationId: cid, updatedAt: now)
        }
        // Start the Live Activity as soon as the foreground turn enters thinking/speaking (before MLX finishes loading),
        // because iOS forbids Activity.request() once the app has already left the foreground.
        switch model.sessionPhase {
        case .thinking:
            if localPausedInBackground {
                return .init(phase: .paused, detail: "本地模型切回后继续", progress: nil, conversationId: cid, updatedAt: now)
            }
            return .init(phase: .thinking, detail: platform.statusLine ?? "正在思考", progress: nil, conversationId: cid, updatedAt: now)
        case .synthesizing, .speaking:
            return .init(phase: .speaking, detail: "正在朗读回答", progress: nil, conversationId: cid, updatedAt: now)
        default:
            return nil
        }
    }

    private func refresh() {
        let next = desired()
        if let cid = next?.conversationId { lastConversationId = cid }
        if var n = next, var l = last { n.updatedAt = .distantPast; l.updatedAt = .distantPast; if n == l { return } }
        last = next
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let state = next {
            let content = ActivityContent(state: state, staleDate: Date.now.addingTimeInterval(15 * 60))
            if let activity { nonisolated(unsafe) let a = activity; Task { await a.update(content) } }
            else {
                do { activity = try Activity.request(attributes: AgentActivityAttributes(title: model?.voice.isActive == true ? "语音对话" : "iTalk 任务", startedAt: .now), content: content) }
                catch { log.error("live activity request failed: \(error.localizedDescription, privacy: .public)") }
            }
        } else if let activity {
            let finishedConversationId = lastConversationId ?? library?.currentId?.uuidString
            let dismissalSeconds: TimeInterval = UIApplication.shared.applicationState == .active ? 3 : 60
            self.activity = nil
            self.lastConversationId = nil
            nonisolated(unsafe) let a = activity
            Task {
                await a.end(
                    ActivityContent(
                        state: .init(phase: .done, detail: "已结束", progress: nil, conversationId: finishedConversationId, updatedAt: .now),
                        staleDate: nil
                    ),
                    dismissalPolicy: .after(.now.addingTimeInterval(dismissalSeconds))
                )
            }
        }
    }
}
