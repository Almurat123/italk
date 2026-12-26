import Foundation

/// Durable task progress, stored in the existing RunSnapshot checkpoint. Tool evidence is
/// created by the runtime, never by the model. The model may link actual evidence to criteria.
/// Source pattern: smolagents final_answer_checks, Ralph PRD acceptance criteria,
/// LangGraph checkpoints. Linking evidence is not an independent semantic verifier.
public struct TaskProgress: Codable, Sendable, Equatable {
    public struct Criterion: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public var requirement: String
        public var evidenceIds: [String] = []
        public var verified: Bool?
    }
    public enum EvidencePhase: String, Codable, Sendable {
        case preflightRejected, executionResult
    }
    public struct Evidence: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let tool: String
        public let succeeded: Bool
        public let code: String?
        public let externalId: String?
        public let fingerprint: String
        /// The runtime, not the model, stores the exact returned value when available.
        public var output: JSONValue?
        public var dataClass: DataClass?
        /// Actual invocation parameters, not a model's subsequent description of them.
        public var arguments: JSONValue? = nil
        /// Captured from the registry, not decided by the model. Legacy
        /// checkpoints without this field stay conservative.
        public var permission: PermissionClass? = nil
        public var summary: String? = nil
        /// A rejection before execution is not a failed or uncertain external effect.
        public var phase: EvidencePhase? = nil
        // IT-1224-ORDER (ReplyLayout.swift). Retain only the local binding even
        // when a large observation cannot be retained in the model context.
        public var replyAttachment: ReplyAttachment? = nil

        // IT-1224-TRACE (RareAIComponents.swift). Discovery is a valid result on
        // its own, but does not prove progress on a subsequent failed action.
        var isComputerDiscovery: Bool {
            tool == "remote_list_devices" || (tool == "remote_tool_call" && arguments?["name"]?.string == "list_tools")
        }
    }
    /// Goal disposition is separate from RunState and from the immutable attempt ledger.
    public enum GoalStatus: String, Codable, Sendable {
        case notApplicable, completed, partial, incomplete, pending, unassessed
    }
    public struct Conclusion: Codable, Sendable, Equatable {
        public let status: GoalStatus
        public let evidenceIds: [String]
        public let reason: String
    }
    public var conclusion: Conclusion?
    public var requiresExplicitVerification: Bool?
    /// A process interruption ended inference, not the user goal.
    public var interruptionPending: Bool?
    public let id: UUID
    public let goal: String
    public var criteria: [Criterion] = []
    public var evidence: [Evidence] = []
    public var resolvedFailures: [String: String] = [:]
    public var completionRejections = 0
    /// A second rejection with unchanged evidence cannot make progress merely by asking again.
    public var lastCompletionRejectionSignature: String?
    public var continuedFrom: UUID?
    public var invalidationReason: String?
    public mutating func invalidate(reason: String) {
        invalidationReason = String(reason.prefix(400)); conclusion = nil
        for i in criteria.indices { criteria[i].verified = false; criteria[i].evidenceIds = [] }
    }

    public init(id: UUID = UUID(), goal: String) { self.id = id; self.goal = goal }

    public mutating func record(_ item: Evidence) {
        guard !evidence.contains(where: { $0.id == item.id }) else { return }
        evidence.append(item)
        conclusion = nil // new execution evidence requires a fresh assessment
        if item.succeeded {
            for failure in evidence where !failure.succeeded && resolvedFailures[failure.id] == nil && Self.isRecoverable(failure) {
                if matchesRetry(failure, item) { resolvedFailures[failure.id] = item.id }
            }
        }
    }

    private static func isRecoverable(_ failure: Evidence) -> Bool {
        !["user_declined", "outcome_unknown", "computer_input_outcome_unknown", "job_failed", "computer_cancelled_before_dispatch"].contains(failure.code ?? "")
    }
    private static func isForegroundDeferral(_ evidence: Evidence) -> Bool {
        ["computer_foreground_required","computer_foreground_deferred","computer_resume_observation_required"].contains(evidence.code ?? "") && evidence.phase == .preflightRejected
    }

    private struct ComputerScope: Equatable {
        var device: String
        var app: String
        var window: Double
        var element: JSONValue?
    }
    private func computerArgs(_ e: Evidence) -> (device: String,args: [String:JSONValue])? {
        if e.tool == "computer_use",let args=e.arguments?.object {return ("local",args)}
        if e.tool == "remote_tool_action",e.arguments?["name"]?.string=="computer_use",
           let device=e.arguments?["device"]?.string,let args=e.arguments?["arguments"]?.object {return (device,args)}
        return nil
    }
    private func computerOutput(_ e: Evidence)->JSONValue? {
        guard e.succeeded,let value=e.output else{return nil}
        let raw=value["output"] ?? value
        let decoded=raw.string.flatMap(JSONValue.parse) ?? raw
        return decoded["ok"]?.bool==true ? decoded:nil
    }
    private func boundComputerScope(_ entry: Evidence)->ComputerScope? {
        guard let call=computerArgs(entry),let app=call.args["app"]?.string,
              let snapshot=call.args["snapshot"]?.string,
              let at=evidence.firstIndex(where:{$0.id==entry.id}) else{return nil}
        for observation in evidence[..<at].reversed() {
            guard let observed=computerArgs(observation),observed.device==call.device,
                  let value=computerOutput(observation) else{continue}
            let candidate=value["postObservation"] ?? value
            guard candidate["ok"]?.bool==true,candidate["application"]?.string==app,
                  candidate["snapshot"]?.string==snapshot,let window=candidate["window"]?.number else{continue}
            if let id=call.args["element"]?.string {
                let rows=candidate["elements"]?.array ?? []
                guard let row=rows.first(where:{$0["element"]?.string==id}),row["contextOnly"]?.bool != true,
                      let role=row["role"]?.string,let label=row["label"]?.string,let bounds=row["bounds"] else{return nil}
                // Ephemeral IDs may change, but a unique real control identity
                // from each independent observation must match exactly.
                let matches=rows.filter{$0["role"]?.string==role && $0["label"]?.string==label && $0["bounds"]==bounds}
                guard matches.count==1 else{return nil}
                return .init(device:call.device,app:app,window:window,element:.object(["role":.string(role),"label":.string(label),"bounds":bounds]))
            }
            // A screenshot coordinate alone is not a stable semantic target.
            guard call.args["x"]==nil,call.args["y"]==nil else{return nil}
            return .init(device:call.device,app:app,window:window,element:nil)
        }
        return nil
    }
    /// Reconcile only an explicitly continued, definitely non-dispatched
    /// operation, using two real observations and the exact same semantic
    /// action. Uncertain/declined attempts and arbitrary new coordinates
    /// cannot be cleared. Unverified driver receipts require a later
    /// deterministic task criterion on the same actual window.
    private func matchesForegroundRetry(_ failure: Evidence,_ success: Evidence)->Bool {
        // IT-1222-CU-ROUTE (ComputerInputRouting.swift). Only a separate
        // continuation can reconcile a definite deferral through the other
        // delivery mode. Preserve the actual action in each receipt.
        func operation(_ args: [String:JSONValue]) -> [String:JSONValue] {
            var value = args.filter { !["snapshot","element"].contains($0.key) }
            if let action = value["action"]?.string, let base = ComputerInputRoute.foregroundName(action),
               ["click", "scroll"].contains(base) {
                value["action"] = .string(base)
            }
            return value
        }
        guard Self.isForegroundDeferral(failure),let prior=continuedFrom,
              failure.id.hasPrefix(prior.uuidString+"/"),!success.id.hasPrefix(prior.uuidString+"/"),
              let old=computerArgs(failure),let new=computerArgs(success),old.device==new.device,
              operation(old.args) == operation(new.args),
              old.args["action"] == new.args["action"] ||
                (failure.tool == "remote_tool_action" && failure.arguments?["background_only"]?.bool != true &&
                 failure.output?["executionState"]?.string == "not_dispatched" &&
                 failure.output?["device"]?.string == old.device && failure.externalId != nil &&
                 failure.output?["jobId"]?.string == failure.externalId &&
                 success.output?["device"]?.string == new.device && success.externalId != nil &&
                 success.output?["jobId"]?.string == success.externalId && success.output?["completed"]?.bool == true &&
                 old.args["element"]?.string != nil && new.args["element"]?.string != nil),
              old.args["snapshot"] != new.args["snapshot"],
              let oldScope=boundComputerScope(failure),let newScope=boundComputerScope(success),oldScope==newScope,
              let receipt=computerOutput(success),receipt["application"]?.string==newScope.app,
              receipt["action"]==new.args["action"],receipt["foregroundPreserved"]?.bool != false else{return false}
        if receipt["effect"]?.string=="verified"{return true}
        guard let index=evidence.firstIndex(where:{$0.id==success.id}) else{return false}
        return criteria.contains { criterion in
            guard criterion.verified==true else{return false}
            return evidence.dropFirst(index+1).contains { observed in
                guard criterion.evidenceIds.contains(observed.id),let args=computerArgs(observed),args.device==newScope.device,
                      ["observe","observe_window","find_controls","capture"].contains(args.args["action"]?.string ?? ""),
                      let result=computerOutput(observed),result["application"]?.string==newScope.app,
                      result["window"]?.number==newScope.window else{return false}
                return true
            }
        }
    }
    private func matchesRetry(_ failure: Evidence, _ success: Evidence) -> Bool {
        guard failure.tool == success.tool else { return false }
        if Self.isForegroundDeferral(failure){return matchesForegroundRetry(failure,success)}
        if failure.fingerprint == success.fingerprint { return true }
        // A rejected schema never executed. Automatic recovery still requires
        // the same read operation or identical action arguments.
        if MapRouteGrounding.sameOperation(failure, success) { return true }
        if MapPlaceIdentity.reconcilesNavigationPreflight(failure, success) { return true }
        if failure.code == "invalid_arguments" && failure.permission != .confirmBeforeAction && failure.permission != .lowRiskAction {
            // Do not blanket-clear unrelated reads when the operation has a
            // meaningful target; preserve the old arithmetic recovery contract.
            if failure.tool == "maps_route" || failure.tool == "maps_search" { return false }
            if failure.arguments == nil || failure.tool == "calculate" { return true }
        }
        return false
    }

    /// Conversation delivery and goal verification are different. An ordinary
    /// query may honestly deliver partial data; failed/unknown effects, denied
    /// permissions and explicit criteria remain blocking.
    public var canDeliverPartialRead: Bool {
        criteria.isEmpty && invalidationReason == nil && pendingJobs.isEmpty && !unresolved.isEmpty &&
        evidence.contains { $0.succeeded && $0.permission == .readOnly && $0.output != nil } &&
        unresolved.allSatisfy { $0.permission == .readOnly && Self.isRecoverable($0) &&
            !($0.code ?? "").hasPrefix("permission_") && $0.code != "needs_recovery" && $0.code != "skill_disabled" }
    }
    public var unresolvedReadTools: [String] {
        Array(Set(unresolved.filter { $0.permission == .readOnly }.map(\.tool))).sorted()
    }

    public mutating func plan(_ requirements: [String]) -> Bool {
        guard criteria.isEmpty, !requirements.isEmpty, requirements.count <= 16,
              requirements.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 500 }) else { return false }
        conclusion = nil
        criteria = requirements.enumerated().map { Criterion(id: "c\($0.offset + 1)", requirement: $0.element) }
        return true
    }

    public mutating func verify(criterionId: String, evidenceIds: [String]) -> Bool {
        guard let index = criteria.firstIndex(where: { $0.id == criterionId }),
              !evidenceIds.isEmpty, evidenceIds.allSatisfy({ id in evidence.contains { $0.id == id && $0.succeeded } }) else { return false }
        conclusion = nil
        criteria[index].evidenceIds = Array(Set(evidenceIds)).sorted()
        criteria[index].verified = nil
        return true
    }

    /// Deterministic checks evaluate a JSON pointer against the runtime's actual output.
    /// Never accept model-supplied values as tool evidence.
    public mutating func verifyValue(criterionId: String, evidenceId: String, path: String, expected: JSONValue) -> Bool {
        guard let item = evidence.first(where: { $0.id == evidenceId && $0.succeeded }),
              let output = item.output, let actual = Self.value(at: path, in: output), actual == expected,
              let index = criteria.firstIndex(where: { $0.id == criterionId }) else { return false }
        conclusion = nil
        criteria[index].evidenceIds = [evidenceId]
        criteria[index].verified = true
        return true
    }

    public static func value(at pointer: String, in root: JSONValue) -> JSONValue? {
        if pointer.isEmpty { return root }
        guard pointer.first == "/" else { return nil }
        var value = root
        for raw in pointer.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let key = raw.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let child = value.object?[key] { value = child }
            else if let i = Int(key), let a = value.array, a.indices.contains(i) { value = a[i] }
            else { return nil }
        }
        return value
    }

    /// Carry evidence into another run without allowing call-ID collisions or replaying
    /// previous side effects. Unknown outcomes and declines stay unresolved.
    public func continuing(from runId: UUID) -> TaskProgress {
        var copy = self
        let prefix = runId.uuidString + "/"
        copy.continuedFrom = runId
        copy.interruptionPending = nil
        copy.completionRejections = 0
        copy.lastCompletionRejectionSignature = nil
        copy.invalidationReason = nil
        copy.conclusion = nil
        copy.evidence = evidence.map { item in
            Evidence(id: prefix + item.id, tool: item.tool, succeeded: item.succeeded, code: item.code,
                     externalId: item.externalId, fingerprint: item.fingerprint, output: item.output, dataClass: item.dataClass, arguments: item.arguments, permission: item.permission, summary: item.summary, phase: item.phase)
        }
        copy.criteria = criteria.map { item in
            var item = item; item.evidenceIds = item.evidenceIds.map { prefix + $0 }; return item
        }
        copy.resolvedFailures = Dictionary(uniqueKeysWithValues: resolvedFailures.map { (prefix + $0.key, prefix + $0.value) })
        return copy
    }

    public mutating func resolve(failureId: String, evidenceId: String) -> Bool {
        guard let failure = evidence.firstIndex(where: { $0.id == failureId && !$0.succeeded && Self.isRecoverable($0) }),
              let success = evidence.firstIndex(where: { $0.id == evidenceId && $0.succeeded }), success > failure else { return false }
        let failed = evidence[failure], succeeded = evidence[success]
        // Cross-tool substitutions for effects or mismatched route modes are not proof.
        if Self.isForegroundDeferral(failed) || failed.permission == .lowRiskAction || failed.permission == .confirmBeforeAction {
            guard matchesRetry(failed, succeeded) else { return false }
        }
        if failed.tool == "maps_route", !matchesRetry(failed, succeeded) { return false }
        if failed.tool != succeeded.tool { return false }
        conclusion = nil
        resolvedFailures[failureId] = evidenceId
        return true
    }

    /// A trusted status tool is scoped to the original task in the journal.
    /// Bind the terminal outcome to the original input, rather than treating
    /// a failed status lookup as an unrelated read-only failure.
    func bindingComputerJobStatus(_ entry: Evidence) -> Evidence {
        guard ["remote_job_status", "desktop_job_status"].contains(entry.tool),
              let id = entry.externalId, let output = entry.output,
              output["jobId"]?.string == id, let device = output["device"]?.string,
              let origin = evidence.first(where: { candidate in
                  candidate.externalId == id && candidate.code == "job_pending" &&
                  candidate.output?["device"]?.string == device &&
                  computerArgs(candidate) != nil
              }) else { return entry }
        let pending = output["completed"]?.bool == false && output["ok"]?.bool != false
        let terminal = output["completed"]?.bool == true && output["ok"]?.bool == true && entry.succeeded
        let negative = output["completed"]?.bool == false && output["ok"]?.bool == false && !entry.succeeded
        guard pending || terminal || negative else { return entry }
        // A delayed pending reply must not overwrite a later terminal receipt.
        if pending && evidence.contains(where: { item in
            item.externalId == id && item.tool == origin.tool && item.fingerprint == origin.fingerprint &&
            item.output?["device"]?.string == device && item.code != "job_pending"
        }) { return entry }
        let code: String?
        let phase: EvidencePhase
        if pending { code = "job_pending"; phase = .executionResult }
        else if terminal { code = nil; phase = .executionResult }
        else if output["executionState"]?.string == "not_dispatched" {
            code = output["code"]?.string ?? "job_failed"; phase = .preflightRejected
        } else {
            code = "outcome_unknown"; phase = .executionResult
        }
        return Evidence(id: entry.id, tool: origin.tool, succeeded: entry.succeeded && !pending,
                        code: code, externalId: id, fingerprint: origin.fingerprint,
                        output: output, dataClass: origin.dataClass, arguments: origin.arguments,
                        permission: origin.permission, summary: entry.summary, phase: phase)
    }

    public var pendingJobs: [Evidence] {
        let computerJobs = Set(evidence.compactMap { item -> String? in
            guard item.code == "job_pending", computerArgs(item) != nil else { return nil }
            return item.externalId
        })
        var seen = Set<String>()
        return evidence.reversed().filter { item in
            // Unbound status reads (wrong device, malformed or stale receipts)
            // are not evidence of the original computer job's terminal state.
            if let id = item.externalId, computerJobs.contains(id),
               ["remote_job_status", "desktop_job_status"].contains(item.tool) { return false }
            guard let id = item.externalId, seen.insert(id).inserted else { return false }
            return item.code == "job_pending"
        }.reversed()
    }
    public var unresolved: [Evidence] { evidence.filter { !$0.succeeded && $0.code != "job_pending" && resolvedFailures[$0.id] == nil } }
    /// A Mac foreground deferral is a definite non-dispatch. It is not a
    /// running remote job, unknown effect, or failed user goal. The next
    /// explicit continuation inherits receipts and must observe afresh.
    public var foregroundDeferrals: [Evidence] {
        unresolved.filter(Self.isForegroundDeferral)
    }
    public var missing: [Criterion] { criteria.filter { criterion in
        criterion.verified == false || criterion.evidenceIds.isEmpty ||
            !criterion.evidenceIds.allSatisfy { id in evidence.contains { $0.id == id && $0.succeeded } }
    } }
    public var ready: Bool { interruptionPending != true && invalidationReason == nil && unresolved.isEmpty && missing.isEmpty && pendingJobs.isEmpty }
    /// Model judgment is a statement about the user's goal, not a mutation of
    /// execution evidence. The runtime validates IDs and hard safety boundaries.
    public mutating func conclude(status: GoalStatus, evidenceIds: [String], reason: String) -> Bool {
        guard [.completed, .partial, .incomplete, .pending].contains(status),
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 500,
              Set(evidenceIds).count == evidenceIds.count,
              evidenceIds.allSatisfy({ id in evidence.contains { $0.id == id && ($0.succeeded || (status == .pending && ($0.code == "job_pending" || foregroundDeferrals.contains(where: { $0.id == id })))) } }) else { return false }
        let selected = evidence.filter { evidenceIds.contains($0.id) && $0.succeeded }
        if status == .completed {
            guard interruptionPending != true, !selected.isEmpty, pendingJobs.isEmpty, invalidationReason == nil,
                  requiresExplicitVerification != true || missing.isEmpty else { return false }
            // Unknown effects and denied actions cannot disappear via a semantic label.
            // A rejected proposal may be irrelevant after a real success of the same tool;
            // the model judges goal equivalence, not whether the rejected proposal ran.
            for failure in unresolved where failure.permission != .readOnly {
                guard failure.phase == .preflightRejected,
                      ["invalid_arguments", "destination_unverified", "destination_changed"].contains(failure.code ?? ""),
                      selected.contains(where: { $0.tool == failure.tool && $0.permission == failure.permission }) else { return false }
            }
        } else if status == .partial {
            guard !selected.isEmpty else { return false }
        } else if status == .pending {
            guard (pendingJobs + foregroundDeferrals).contains(where: { evidenceIds.contains($0.id) }) else { return false }
        }
        conclusion = .init(status: status, evidenceIds: evidenceIds, reason: reason)
        return true
    }

    /// No forced model bookkeeping for simple tasks; absent a conclusion,
    /// use conservative observable facts, never infer success from a failure.
    public var goalStatus: GoalStatus {
        if invalidationReason != nil { return .incomplete }
        if interruptionPending == true || !pendingJobs.isEmpty { return .pending }
        if let conclusion { return conclusion.status }
        if !foregroundDeferrals.isEmpty && unresolved.count == foregroundDeferrals.count { return .pending }
        if evidence.isEmpty { return criteria.isEmpty ? .notApplicable : .unassessed }
        if ready { return .completed }
        if unresolved.contains(where: {
            AgentRunner.isComputerInvocation(.init(id: $0.id, name: $0.tool, arguments: $0.arguments ?? .null))
        }) {
            return evidence.contains { $0.succeeded && !$0.isComputerDiscovery } ? .partial : .incomplete
        }
        return evidence.contains(where: \.succeeded) ? .partial : .incomplete
    }
    public var goalNeedsFollowUp: Bool { [.partial, .incomplete, .pending, .unassessed].contains(goalStatus) }

    public var completionRejectionSignature: String {
        let e = unresolved.map { "\($0.id):\($0.code ?? "")" }.sorted()
        let c = missing.map { "\($0.id):\($0.verified == false):\($0.evidenceIds.sorted().joined(separator: ","))" }.sorted()
        let successes = evidence.filter(\.succeeded).map(\.id).sorted()
        return (e + ["criteria"] + c + ["successes"] + successes + [invalidationReason == nil ? "valid" : "invalidated"]).joined(separator: "|")
    }
    /// Goal already exists in user history; do not duplicate it in every request.
    public var compactPrompt: String {
        let c = criteria.map { "\($0.id): \($0.requirement) [\($0.evidenceIds.isEmpty ? "未验收" : "证据已关联")]"}
        let e = evidence.map { "\($0.id) \($0.tool) \($0.succeeded ? "成功" : ($0.code == "job_pending" ? "已提交，待结果" : (resolvedFailures[$0.id] == nil ? "未解决" : "已恢复"))) \($0.code ?? "")" }
        return (c + e + (conclusion.map { ["模型目标判断：\($0.status.rawValue)；执行证据保持不变"] } ?? [])).joined(separator: "\n")
    }
    public var prompt: String {
        let c = criteria.map { "\($0.id): \($0.requirement) [\($0.evidenceIds.isEmpty ? "未验收" : "证据已关联")]"}
        let e = evidence.map { "\($0.id) \($0.tool) \($0.succeeded ? "成功" : ($0.code == "job_pending" ? "已提交，待结果" : (resolvedFailures[$0.id] == nil ? "未解决" : "已恢复"))) \($0.code ?? "")" }
        return (["任务: \(goal)", "完成条件:"] + c + ["执行证据:"] + e).joined(separator: "\n")
    }
}
