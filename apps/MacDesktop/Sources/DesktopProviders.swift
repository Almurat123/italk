import Foundation
import SwiftUI
import AgentRuntime
import CryptoKit

enum DesktopDomesticProvider: String, CaseIterable, Identifiable, Codable {
    case deepseek, dashscope, zhipu, moonshot, volcengine, minimax
    var id: String { rawValue }
    var name: String {
        switch self { case .deepseek: "DeepSeek"; case .dashscope: "阿里云百炼"; case .zhipu: "智谱"; case .moonshot: "月之暗面"; case .volcengine: "火山方舟"; case .minimax: "MiniMax" }
    }
    var baseURL: URL {
        switch self {
        case .deepseek: URL(string: "https://api.deepseek.com")!
        case .dashscope: URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1")!
        case .zhipu: URL(string: "https://open.bigmodel.cn/api/paas/v4")!
        case .moonshot: URL(string: "https://api.moonshot.cn/v1")!
        case .volcengine: URL(string: "https://ark.cn-beijing.volces.com/api/v3")!
        case .minimax: URL(string: "https://api.minimax.cn/v1")!
        }
    }
    var modelListURL: URL? {
        switch self {
        case .deepseek: URL(string: "https://api.deepseek.com/models")
        case .moonshot: URL(string: "https://api.moonshot.cn/v1/models")
        case .volcengine: URL(string: "https://ark.cn-beijing.volces.com/api/v3/models")
        case .dashscope, .zhipu, .minimax: nil
        }
    }
}

struct DesktopProviderMetadata: Codable {
    var contextWindow: Int?
    var maxOutput: Int?
    var reasoningMode: String
    var effortLevels: [String]
}


extension DesktopDomesticProvider {
    static func knownReasoningConfig(provider: DesktopDomesticProvider, modelID: String) -> (mode: String, levels: [String])? {
        let lower = modelID.lowercased()
        switch provider {
        case .deepseek:
            if lower == "deepseek-flash" || lower == "deepseek-v4-pro" || lower.hasPrefix("deepseek-v4") {
                return ("deepseek", ["low", "high", "max"])
            }
            if lower == "deepseek-reasoner" || lower.contains("deepseek-r1") {
                return ("always", [])
            }
            if lower == "deepseek-chat" || lower.hasPrefix("deepseek-v3") {
                return ("moonshot_thinking", [])
            }
        case .moonshot:
            if lower == "kimi-k3" || lower.hasPrefix("kimi-k3.") {
                return ("moonshot_effort", ["low", "high", "max"])
            }
            if lower.hasPrefix("kimi-k2.7-code") || lower.contains("thinking") {
                return ("always", [])
            }
            if lower.hasPrefix("kimi-k2.6") || lower.hasPrefix("kimi-k2.5") {
                return ("moonshot_thinking", [])
            }
        case .dashscope:
            if lower.hasPrefix("qwen4") {
                return ("qwen_effort", ["low", "high", "xhigh"])
            }
            if lower.hasPrefix("qwen3.8-max-preview") {
                return ("qwen_always_effort", ["low", "medium", "xhigh"])
            }
            if lower.hasPrefix("qwen3.8-2.4t") || lower.hasPrefix("qwen3.7-max-preview") || lower.hasPrefix("qwq") {
                return ("always", [])
            }
            if lower.hasPrefix("qwen3.8") {
                return ("qwen_effort", ["low", "medium", "xhigh"])
            }
            if ["qwen3.5", "qwen3.6", "qwen3.7", "qwen3-", "qwen-plus", "qwen-flash"].contains(where: { lower.hasPrefix($0) }) {
                return ("qwen", [])
            }
        case .zhipu:
            if lower.hasPrefix("glm-5.3") {
                return ("zhipu_effort", ["low", "high", "max"])
            }
            if lower.hasPrefix("glm-5.2") {
                return ("zhipu_hybrid_effort", ["high", "max"])
            }
            if lower.hasPrefix("glm-5") || lower.hasPrefix("glm-4.7") || lower.hasPrefix("glm-4.6v") || lower.hasPrefix("glm-4.5") {
                return ("zhipu", [])
            }
        case .minimax:
            if lower.hasPrefix("minimax-m3.1") {
                return ("minimax_effort", ["low", "medium", "high", "xhigh", "max"])
            }
            if lower == "minimax-m3" || lower.hasPrefix("minimax-m2") {
                return ("minimax_toggle", [])
            }
        case .volcengine:
            if lower.hasPrefix("doubao-seed-2") || lower.hasPrefix("seed-2") {
                return ("volcengine_effort", ["minimal", "low", "medium", "high", "xhigh", "max"])
            }
            if lower.hasPrefix("doubao-seed") || lower.hasPrefix("doubao-1-5-thinking") {
                return ("volcengine_effort", ["minimal", "low", "medium", "high"])
            }
            if lower.hasPrefix("deepseek-v4") || lower == "deepseek-flash" {
                return ("volcengine_effort", ["low", "high", "max"])
            }
            if lower.contains("deepseek-r1") {
                return ("always", [])
            }
            if lower.hasPrefix("glm-5") || lower.hasPrefix("kimi-k2") {
                return ("zhipu", [])
            }
        }
        return nil
    }
}

struct DesktopProviderConfig: Codable {
    var workspace = ""
    var modelIDs: [String] = []
    var metadata: [String: DesktopProviderMetadata] = [:]
    var vision: Set<String> = []
    var catalogOnly = false
}
extension DesktopDomesticProvider {
    var keyAccount: String { "byok.device-local-v1." + rawValue }
    var curated: [String]? {
        switch self {
        case .minimax: ["MiniMax-M3.1-Flash", "MiniMax-M3"]
        case .zhipu: ["glm-5.3", "glm-5.3-flash", "glm-5.3-flashx", "glm-5v-turbo", "glm-4.6v", "glm-4.6v-flash", "glm-4.7-flash"]
        default: nil
        }
    }
}
extension DesktopCloudLibrary {
    func configured(_ p: DesktopDomesticProvider) -> Bool {
        configuredProviders.contains(p)
    }
    func config(_ p: DesktopDomesticProvider) -> DesktopProviderConfig { configurations[p] ?? .init() }
    func parseProvider(_ id: String) -> (DesktopDomesticProvider, String)? {
        let parts = id.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let p = DesktopDomesticProvider(rawValue: String(parts[0])) else { return nil }
        return (p, String(parts[1]))
    }
    var providerChoices: [DesktopModelChoice] {
        DesktopDomesticProvider.allCases.filter { configured($0) }.flatMap { p in
            config(p).modelIDs.map { DesktopModelChoice(backend: "byok", name: p.rawValue + ":" + $0) }
        }
    }
    func providerEntry(_ id: String) -> DesktopCloudEndpoint? {
        guard let (p,m) = parseProvider(id), configured(p), config(p).modelIDs.contains(m) else { return nil }
        let meta = config(p).metadata[m]
        let label = p == .deepseek ? DeepSeekOfficialCatalog.displayName(m) ?? m : m
        let context = p == .deepseek ? DeepSeekOfficialCatalog.contextLimit(m, reported: meta?.contextWindow) : meta?.contextWindow
        return DesktopCloudEndpoint(service: p.rawValue, endpoint: p.baseURL.absoluteString, model: m, label: label, context: context ?? 32768, reasoningMode: meta?.reasoningMode ?? "unknown")
    }
    func providerKey(_ p: DesktopDomesticProvider, supplied: String = "") throws -> String {
        let entered = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = entered.isEmpty ? DesktopSecret.read(p.keyAccount) ?? "" : entered
        guard !key.isEmpty, key.count <= 1024, !key.contains(where: { $0.isWhitespace }) else { throw AgentConnectionError.protocolError("请填写有效的 API Key。") }
        return key
    }
    static func validID(_ id: String) -> Bool {
        id.count <= 128 && id.range(of: "^[A-Za-z0-9._/-]+$", options: .regularExpression) != nil
    }
    static func validWorkspace(_ ws: String) -> Bool {
        ws.range(of: "^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$", options: .regularExpression) != nil
    }
    func saveProvider(_ p: DesktopDomesticProvider, secret: String, value: DesktopProviderConfig) throws {
        let key = try providerKey(p, supplied: secret)
        guard value.modelIDs.allSatisfy(Self.validID),
              value.workspace.isEmpty || Self.validWorkspace(value.workspace) else { throw AgentConnectionError.protocolError("模型 ID 或业务空间格式无效。") }
        var next = configurations
        next[p] = value
        let encoded = try JSONEncoder().encode(next)
        if !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try DesktopSecret.write(key, id: p.keyAccount) }
        configurations = next
        configuredProviders.insert(p)
        defaults.set(encoded, forKey: "italk.desktop.providerConfigurations")
        onChanged?()
    }
    func removeProvider(_ p: DesktopDomesticProvider) throws {
        try DesktopSecret.delete(p.keyAccount)
        configurations.removeValue(forKey: p)
        configuredProviders.remove(p)
        defaults.set(try JSONEncoder().encode(configurations), forKey: "italk.desktop.providerConfigurations")
        onChanged?()
    }
    // The UI and actual request must resolve the same capability contract.
    // Older saved selections may lack metadata; fall back to the known provider contract.
    func reasoningConfig(_ id:String)->(mode:String,levels:[String]){
        if let (p,m)=parseProvider(id){
            let meta=config(p).metadata[m]
            let known=DesktopDomesticProvider.knownReasoningConfig(provider:p,modelID:m)
            let mode=meta.flatMap{$0.reasoningMode=="unknown" ? nil:$0.reasoningMode} ?? known?.mode ?? "unknown"
            let levels=meta.flatMap{$0.effortLevels.isEmpty ? nil:$0.effortLevels} ?? known?.levels ?? []
            return (mode,levels)
        }
        if let entry=entries.first(where:{$0.id.uuidString==id}){
            let known=DesktopDomesticProvider(rawValue:entry.service).flatMap{DesktopDomesticProvider.knownReasoningConfig(provider:$0,modelID:entry.model)}
            return (known?.mode ?? entry.reasoningMode,known?.levels ?? [])
        }
        return ("unknown",[])
    }
    func directProvider(_ p: DesktopDomesticProvider, _ m: String, effort: String) throws -> DirectDeepSeekProvider {
        let c = config(p)
        guard c.modelIDs.contains(m) else { throw AgentConnectionError.protocolError("未选择此模型。") }
        let key = try providerKey(p)
        let meta = c.metadata[m]
        let reasoning=reasoningConfig(p.rawValue+":"+m)
        let normalized=ReasoningEffortPolicy.selection(mode:reasoning.mode,levels:reasoning.levels,stored:effort)
        let label = p == .deepseek ? DeepSeekOfficialCatalog.displayName(m) ?? m : m
        let context = p == .deepseek ? DeepSeekOfficialCatalog.contextLimit(m, reported: meta?.contextWindow) : meta?.contextWindow
        return DirectDeepSeekProvider(apiKey: key, modelName: label, modelId: m, reasoningEffort: normalized, baseURL: p.baseURL, contextWindow: context ?? 32768, vision: false, reasoningMode: reasoning.mode, maxOutputTokens: meta?.maxOutput, session: session)
    }
    func effortLevels(_ id: String) -> [String] {
        let config=reasoningConfig(id)
        return ReasoningEffortPolicy.choices(mode:config.mode,levels:config.levels)
    }
    func selectedEffort(_ id: String, stored: String?) -> String {
        let config=reasoningConfig(id)
        return ReasoningEffortPolicy.selection(mode:config.mode,levels:config.levels,stored:stored)
    }
    func usageScope(_ id: String) -> String? {
        guard let (p,_) = parseProvider(id), let key = try? providerKey(p) else { return nil }
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return "italk.desktop.providerUsage." + p.rawValue + "." + hash
    }
    func recordUsage(_ entries: [Usage], model: String, scope: String?) {
        guard let scope, usageScope(model) == scope, let (_,m) = parseProvider(model) else { return }
        var records = (defaults.data(forKey: scope).flatMap { try? JSONDecoder().decode([DesktopProviderUsage].self, from: $0) }) ?? []
        for entry in entries where entry.promptTokens > 0 || entry.completionTokens > 0 {
            records.append(.init(date: Date(), model: m, input: entry.promptTokens, output: entry.completionTokens))
        }
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: scope) }
    }
    func usage(_ p: DesktopDomesticProvider) -> [DesktopProviderUsage] {
        guard let scope = usageScope(p.rawValue + ":_"), let data = defaults.data(forKey: scope) else { return [] }
        return (try? JSONDecoder().decode([DesktopProviderUsage].self, from: data)) ?? []
    }
    private func providerJSON(_ url: URL, key: String) async throws -> [String:Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (data,response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw AgentConnectionError.protocolError(status == 401 || status == 403 ? "服务商未接受 API Key，请检查权限。" : "获取服务商数据失败（\(status)）。")
        }
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw AgentConnectionError.protocolError("服务商返回无法识别的数据。") }
        return body
    }
    func balance(_ supplied: String) async throws -> [String] {
        let key = try providerKey(.deepseek, supplied: supplied)
        let body = try await providerJSON(URL(string:"https://api.deepseek.com/user/balance")!, key:key)
        guard let rows = body["balance_infos"] as? [[String:Any]], !rows.isEmpty else { throw AgentConnectionError.protocolError("余额未返回。") }
        return rows.compactMap { r in
            guard let currency = r["currency"] as? String, let total = r["total_balance"] as? String else { return nil }
            return currency + " " + total
        }
    }
    func discover(_ p: DesktopDomesticProvider, supplied: String, workspace: String) async throws -> DesktopProviderConfig {
        let key = try providerKey(p, supplied: supplied)
        let ws = workspace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = DesktopProviderConfig(workspace: ws)
        func add(_ id: String, context: Int?, output: Int?, levels: [String] = [], vision: Bool = false) {
            guard Self.validID(id) else { return }
            let known = DesktopDomesticProvider.knownReasoningConfig(provider: p, modelID: id)
            result.modelIDs.append(id)
            result.metadata[id] = .init(contextWindow: context, maxOutput: output, reasoningMode: known?.mode ?? "unknown", effortLevels: levels.isEmpty ? known?.levels ?? [] : levels)
            if vision { result.vision.insert(id) }
        }
        if let ids = p.curated {
            result.catalogOnly = true
            for id in ids {
                let c = p == .minimax || id.hasPrefix("glm-5.3") ? 1_000_000 : id.hasPrefix("glm-5v") || id.hasPrefix("glm-4.7") ? 200_000 : 128_000
                add(id, context: c, output: nil, vision: p == .minimax || ["glm-5.3-flash","glm-5.3-flashx","glm-5v-turbo","glm-4.6v","glm-4.6v-flash"].contains(id))
            }
        } else if p == .dashscope {
            guard Self.validWorkspace(ws) else { throw AgentConnectionError.protocolError("请填写有效的百炼业务空间 ID。") }
            var count = 0
            for page in 1...100 {
                let url = URL(string: "https://\(ws).cn-beijing.maas.aliyuncs.com/api/v1/models?page_no=\(page)&page_size=100&capabilities=TG")!
                let body = try await providerJSON(url, key: key)
                guard let output = body["output"] as? [String:Any], let total = output["total"] as? Int, let models = output["models"] as? [[String:Any]] else { throw AgentConnectionError.protocolError("百炼模型列表格式无效。") }
                count += models.count
                for m in models {
                    guard let id = m["model"] as? String else { continue }
                    let info = m["model_info"] as? [String:Any] ?? [:]
                    let inputs = (m["inference_metadata"] as? [String:Any])?["request_modality"] as? [String] ?? []
                    add(id, context: info["context_window"] as? Int, output: info["max_output_tokens"] as? Int, vision: (m["capabilities"] as? [String] ?? []).contains("VU") || inputs.contains("Image"))
                }
                if count >= total { break }
                guard !models.isEmpty, page < 100 else { throw AgentConnectionError.protocolError("模型列表未完整返回。") }
            }
        } else if let url = p.modelListURL {
            let body = try await providerJSON(url, key: key)
            guard let rows = body["data"] as? [[String:Any]] else { throw AgentConnectionError.protocolError("模型列表格式无效。") }
            for m in rows {
                guard let id = m["id"] as? String else { continue }
                let modalities = m["modalities"] as? [String:Any] ?? [:]
                if let outputs = (m["output_modalities"] ?? modalities["output_modalities"]) as? [String], !outputs.contains("text") { continue }
                if p == .volcengine, let domain = m["domain"] as? String, !["LLM","VLM"].contains(domain) { continue }
                let limits = m["token_limits"] as? [String:Any] ?? [:]
                let levels = (m["effort"] as? [String:Any])?["supported_levels"] as? [String] ?? []
                let inputs = (m["input_modalities"] ?? modalities["input_modalities"]) as? [String] ?? []
                add(id, context: (m["context_window"] ?? limits["context_window"]) as? Int, output: (m["max_output_tokens"] ?? limits["max_output_token_length"]) as? Int, levels: levels, vision: inputs.contains("image"))
            }
        }
        result.modelIDs = Array(Set(result.modelIDs)).sorted()
        guard !result.modelIDs.isEmpty else { throw AgentConnectionError.protocolError("服务商没有返回文本模型。") }
        return result
    }
}

struct DesktopProviderUsage: Codable {
    let date: Date
    let model: String
    let input: Int
    let output: Int
}

struct DesktopProviderEditor: View {
    @ObservedObject var cloud: DesktopCloudLibrary
    let provider: DesktopDomesticProvider
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var workspace = ""
    @State private var available = DesktopProviderConfig()
    @State private var selected = Set<String>()
    @State private var search = ""
    @State private var issue = ""
    @State private var busy = false
    @State private var consent = false
    @State private var remove = false
    @State private var discovered = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(provider.name).font(.title2.bold())
            Text(provider.baseURL.host ?? "").font(.caption).foregroundStyle(.secondary)
            SecureField(cloud.configured(provider) ? "已保存，输入新 Key 可替换" : "粘贴 API Key", text: $key)
                .onChange(of: key) { _,_ in discovered = false }
            if provider == .dashscope {
                TextField("北京业务空间 ID", text: $workspace)
                    .onChange(of: workspace) { _,_ in discovered = false }
            }
            HStack {
                Button(busy ? "处理中…" : "获取模型列表") { fetch() }
                if provider == .deepseek { Button("查询余额") { fetchBalance() } }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }.disabled(busy)
            if available.catalogOnly { Text("官方目录，不代表当前 Key 已验证模型访问权限。").font(.caption).foregroundStyle(.secondary) }
            DesktopSettingsSearchField(placeholder: "搜索模型", text: $search).frame(height: 25)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(available.modelIDs.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { id in
                        Toggle(isOn: Binding(get: { selected.contains(id) }, set: { if $0 { selected.insert(id) } else { selected.remove(id) } })) {
                            Text(id).font(.system(size: 12))
                        }.toggleStyle(.checkbox).padding(.vertical, 3)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 190)
            if cloud.configured(provider) {
                let usage = cloud.usage(provider)
                Text("本机已记录：输入 \(usage.reduce(0) { $0 + $1.input }) · 输出 \(usage.reduce(0) { $0 + $1.output }) tokens").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("选择云端模型后，对话将直连服务商并可能产生费用。", isOn: $consent).font(.caption)
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if cloud.configured(provider) { Button("移除 Key", role: .destructive) { remove = true }.disabled(busy) }
                Spacer()
                Button("取消") { key = ""; dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(busy || !consent)
            }
        }.padding(22).frame(width: 470).textFieldStyle(.roundedBorder)
        .onAppear {
            available = cloud.config(provider)
            selected = Set(available.modelIDs)
            workspace = available.workspace
        }
        .onDisappear { key = "" }
        .confirmationDialog("移除此服务商的本机 Key 和模型配置？", isPresented: $remove) {
            Button("移除", role: .destructive) {
                do { try cloud.removeProvider(provider); key = ""; dismiss() } catch { issue = error.localizedDescription }
            }
        }
    }
    private func refresh() async throws {
        let entered = key, ws = workspace
        let result = try await cloud.discover(provider, supplied: entered, workspace: ws)
        guard key == entered, workspace == ws else { throw AgentConnectionError.protocolError("配置已修改，请重新获取列表。") }
        let old = Set(available.modelIDs)
        let new = Set(result.modelIDs)
        let previous = selected
        let oldMeta = available.metadata, oldVision = available.vision
        available = result
        for id in previous.subtracting(new) { available.metadata[id] = oldMeta[id]; if oldVision.contains(id) { available.vision.insert(id) } }
        available.modelIDs = Array(new.union(previous)).sorted()
        selected = old.isEmpty ? new : previous
        discovered = true
        issue = result.catalogOnly ? "目录已载入，尚未验证 Key 的访问权限。" : "已获取服务商模型列表。"
    }
    private func fetch() {
        busy = true; issue = ""
        Task { defer { busy = false }; do { try await refresh() } catch { issue = error.localizedDescription } }
    }
    private func fetchBalance() {
        busy = true; issue = ""
        let entered = key
        Task {
            defer { busy = false }
            do { let values = try await cloud.balance(entered); if key == entered { issue = "余额：" + values.joined(separator: " · ") } }
            catch { issue = error.localizedDescription }
        }
    }
    private func save() {
        busy = true; issue = ""
        Task {
            defer { busy = false }
            do {
                if !discovered && (!key.isEmpty || !cloud.configured(provider) || workspace != cloud.config(provider).workspace) {
                    try await refresh()
                }
                var value = available
                value.workspace = workspace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                value.modelIDs = selected.sorted()
                try cloud.saveProvider(provider, secret: key, value: value)
                key = ""; dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
