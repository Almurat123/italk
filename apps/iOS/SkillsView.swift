import SwiftUI
import AgentRuntime
import UniformTypeIdentifiers

/// Skills browser over the runtime's global registry (SkillRegistryCenter). Nothing here decides which skills a model may use;
/// the switch only hides a skill from every model and makes its tools refuse to run.
struct SkillsHubView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, enabled, attention, remote
        var id: String { rawValue }
        var title: String { switch self { case .all: "全部"; case .enabled: "已启用"; case .attention: "需处理"; case .remote: "来自电脑" } }
    }
    @Environment(SkillRegistryCenter.self) private var center
    @Environment(\.scenePhase) private var scenePhase
    enum Page: String, CaseIterable, Identifiable {
        case installed, market, tools
        var id: String { rawValue }
        var title: String { switch self { case .installed: "已安装"; case .market: "技能市场"; case .tools: "工具" } }
    }
    @State private var page = Page.installed
    @State private var query = ""
    @ObservedObject private var marketLibrary = AgentPlatform.shared.marketLibrary
    @State private var filter = Filter.all
    @State private var selectedCategory: SkillDirectoryCategory?

    private var skills: [SkillInfo] {
        center.skills.filter { skill in
            guard skill.id != "generative_ui", DomesticService(rawValue: skill.id) == nil else { return false }
            guard matchesSearch([skill.name, skill.summary, SkillDirectoryCategory.category(for: skill).title]) else { return false }
            switch filter {
            case .all: return true
            case .enabled: return center.isAvailable(skill)
            case .attention: return !center.isAvailable(skill)
            case .remote: if case .remote = skill.source { return true } else { return false }
            }
        }
    }

    private var domesticServices: [DomesticService] {
        DomesticService.allCases.filter { service in
            guard matchesSearch([service.name, service.summary, service.directoryCategory.title] + service.unlockedFeatures + service.usageExamples) else { return false }
            let ready = center.isAvailable(service)
            switch filter {
            case .all: return true
            case .enabled: return ready
            case .attention: return !ready
            case .remote: return false
            }
        }
    }
    private var pendingServices: [DomesticServiceDirectory.Entry] {
        guard filter == .all || filter == .attention else { return [] }
        return DomesticServiceDirectory.pending.filter {
            matchesSearch([$0.name, $0.summary, $0.directoryCategory.title, $0.requirements])
        }
    }
    private func matchesSearch(_ fields: [String]) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(term) }
    }
    private struct Group: Identifiable {
        let category: SkillDirectoryCategory
        let skills: [SkillInfo]
        let services: [DomesticService]
        let pending: [DomesticServiceDirectory.Entry]
        var id: String { category.id }
    }
    private var groups: [Group] {
        let built = Dictionary(grouping: skills, by: SkillDirectoryCategory.category(for:))
        let services = Dictionary(grouping: domesticServices, by: \.directoryCategory)
        let pending = Dictionary(grouping: pendingServices, by: \.directoryCategory)
        return SkillDirectoryCategory.allCases.compactMap { category in
            guard selectedCategory == nil || selectedCategory == category else { return nil }
            let native = (built[category] ?? []).sorted { a, b in
                let aReady = center.isAvailable(a), bReady = center.isAvailable(b)
                return aReady == bReady ? a.name.localizedStandardCompare(b.name) == .orderedAscending : aReady
            }
            let configured = services[category] ?? []
            let candidates = pending[category] ?? []
            guard !native.isEmpty || !configured.isEmpty || !candidates.isEmpty else { return nil }
            return Group(category: category, skills: native, services: configured, pending: candidates)
        }
    }
    var body: some View {
        List {
            Section {
                Picker("技能中心", selection: $page) {
                    ForEach(Page.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            }.listRowBackground(Color.clear)
            if page == .market {
                MobileSkillMarketRows(query: query, library: marketLibrary)
            } else if page == .tools {
                mobileTools
            } else {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("我的技能").font(.title3.weight(.semibold))
                        Text("\(center.enabledCount) 个已启用 · \(marketLibrary.installed.count) 个社区技能")
                            .font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("skills.count")
                    }
                    Spacer()
                }.padding(.vertical, 5)
                Picker("筛选", selection: $filter) { ForEach(Filter.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                Menu {
                    Button { selectedCategory = nil } label: {
                        if selectedCategory == nil { Label("全部分类", systemImage: "checkmark") }
                        else { Text("全部分类") }
                    }
                    ForEach(SkillDirectoryCategory.allCases) { category in
                        Button { selectedCategory = category } label: {
                            if selectedCategory == category { Label(category.title, systemImage: "checkmark") }
                            else { Text(category.title) }
                        }
                    }
                } label: {
                    HStack {
                        SettingsGlyph(symbol: "square.grid.2x2")
                        Text("分类").foregroundStyle(.primary)
                        Spacer()
                        Text(selectedCategory?.title ?? "全部分类").foregroundStyle(.secondary)
                        Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                    }
                }.tint(.primary).accessibilityIdentifier("skills.categoryPicker")
            }
            ForEach(groups.filter { !$0.skills.isEmpty || !$0.services.isEmpty }) { group in
                Section {
                    ForEach(group.skills) { skill in
                        NavigationLink { SkillDetailScreen(id: skill.id) } label: {
                            SkillDirectoryRow(symbol: skill.symbol, name: skill.name, summary: skill.summary) {
                                SkillPermissionBadge(skill: skill)
                            }
                        }.accessibilityIdentifier("skill.\(skill.id)")
                    }
                    ForEach(group.services) { service in
                        NavigationLink { DomesticServiceSettings(service: service) } label: {
                            DomesticServiceRow(service: service)
                        }.accessibilityIdentifier("skill.\(service.id)")
                    }
                } header: {
                    Text(group.category.title).accessibilityIdentifier("skills.category.\(group.id)")
                }
            }
            if groups.filter({ !$0.skills.isEmpty || !$0.services.isEmpty }).isEmpty {
                if center.isRefreshing && center.skills.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                else if query.isEmpty { ContentUnavailableView(filter == .all ? "没有可用的技能" : "没有符合条件的技能", systemImage: "sparkles") }
                else { ContentUnavailableView.search(text: query) }
            }
            Section {
                NavigationLink { AllowedActionsView() } label: { SettingsRow("已允许的操作", "checkmark.shield") }
                    .accessibilityIdentifier("settings.allowed")
            } header: { Text("管理") } footer: {
                Text("内置技能可能需要系统权限。第三方服务使用你的账户、凭据与配额。待接入服务不计入总技能。")
            }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: page == .tools ? "搜索工具" : "搜索技能")
        .navigationTitle("技能").navigationBarTitleDisplayMode(.inline)
        .onChange(of: page) { _, _ in query = "" }
        .task { await center.refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await center.refresh() } } }
        .refreshable { await center.refresh() }
    }
    @ViewBuilder private var mobileTools: some View {
        let rows = center.skills.flatMap(\.tools).reduce(into: [String: SkillToolInfo]()) { result, item in result[item.id] = item }
            .values.filter { matchesSearch([$0.id, $0.title, $0.summary]) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        Section {
            Text("\(rows.count) 个工具 · 开关不替代系统权限").font(.subheadline).foregroundStyle(.secondary)
        }
        Section {
            ForEach(rows) { tool in
                HStack(alignment: .center, spacing: 12) {
                    SettingsGlyph(symbol: "wrench.adjustable")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tool.title).font(.body).settingsSingleLine()
                        Text(tool.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(tool.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("", isOn: Binding(get: { AgentPlatform.shared.settings.isToolOn(tool.id) }, set: { AgentPlatform.shared.setToolEnabled(tool.id, $0) }))
                        .labelsHidden().accessibilityLabel(tool.title)
                }.padding(.vertical, 6)
            }
        }
        if rows.isEmpty { ContentUnavailableView.search(text: query) }
        Section { NavigationLink { AllowedActionsView() } label: { SettingsRow("已允许的操作", "checkmark.shield") } }
    }

}

/// Same signed-file catalog and installer as the Mac. No API credentials are imported.
private struct MobileSkillMarketRows: View {
    let query: String
    @ObservedObject var library: DesktopSkillLibrary
    @Environment(SkillRegistryCenter.self) private var center
    @Environment(\.openURL) private var openURL
    @AppStorage("italk.skills.marketSource") private var source = "auto"
    @State private var rows: [DesktopMarketSkill] = []
    @State private var loading = false
    @State private var issue: String?
    @State private var cursor: String?
    @State private var preview: DesktopSkillPreview?
    @State private var refresh = 0
    @State private var importing = false
    @State private var busy = false
    @State private var actualSource = "global"
    @State private var category = "all"
    @State private var sort = "trending"
    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("探索技能").font(.title3.weight(.semibold))
                    Text("发现社区技能，安装后即可在 iTalk 使用。").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button { importing = true } label: { Image(systemName: "square.and.arrow.down").font(.title3) }
                    .accessibilityLabel("导入完整技能文件夹").disabled(busy)
            }.padding(.vertical, 5)
            Picker("市场来源", selection: $source) {
                Text("自动").tag("auto"); Text("中国镜像").tag("china"); Text("国际站").tag("global")
            }
            Picker("分类", selection: $category) {
                Text("全部").tag("all"); Text("开发").tag("development"); Text("创意设计").tag("creative")
                Text("效率").tag("productivity"); Text("研究").tag("research"); Text("自动化").tag("automation")
            }.disabled(actualSource == "china")
            Picker("排序", selection: $sort) {
                Text("热门").tag("trending"); Text("推荐").tag("recommended"); Text("最近更新").tag("updated")
            }.disabled(actualSource == "china" || !query.isEmpty)
        }
        Section {
            if loading && rows.isEmpty { HStack { Spacer(); ProgressView(); Spacer() }.padding(12) }
            if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary); Button("重新加载") { refresh += 1 } }
            if actualSource == "china" {
                Text("中国镜像支持中文检索；请从镜像下载完整技能包，再通过导入按钮安装。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(rows) { item in
                let installed = library.installed.contains { $0.id == DesktopSkillMarket.identifier("clawhub:" + item.id.lowercased()) }
                HStack(alignment: .center, spacing: 12) {
                    SettingsGlyph(symbol: "shippingbox")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.displayName).font(.body).settingsSingleLine()
                        Text("@" + (item.ownerHandle ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(item.summary ?? "").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button(installed ? "详情" : item.source == "clawhub-cn" ? "查看" : "获取") {
                        if item.source == "clawhub-cn" { if let url = item.listing { openURL(url) }; return }
                        Task {
                            busy = true; defer { busy = false }
                            do { preview = try await DesktopSkillMarket.preview(item); issue = nil }
                            catch { issue = error.localizedDescription }
                        }
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(busy)
                }.padding(.vertical, 7)
            }
            if cursor != nil && query.isEmpty { Button("加载更多") { Task { await load(append: true) } }.disabled(loading) }
            if !loading && rows.isEmpty && issue == nil { Text("没有符合条件的技能").foregroundStyle(.secondary) }
        } header: { Text(query.isEmpty ? "社区技能" : "搜索结果") } footer: {
            Text("公开市场来自 ClawHub。社区技能不会自动执行附带脚本或取得系统权限。")
        }
        Section {
            NavigationLink { PendingServiceDirectoryPage(services: DomesticServiceDirectory.pending) } label: {
                SettingsRow("待接入服务", "square.stack", detail: "仅供了解，尚不可使用")
            }
        }
        .task(id: [query, source, category, sort, String(refresh)]) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            await load()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            do {
                let url = try result.get(); let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                preview = try DesktopSkillMarket.localPreview(url)
            } catch { issue = error.localizedDescription }
        }
        .sheet(item: $preview) { item in
            NavigationStack {
                List {
                    Section { Text(item.manifest.name).font(.title2.weight(.semibold)).settingsSingleLine(); Text(item.manifest.summary) }
                    Section("安装内容") {
                        LabeledContent("作者", value: item.manifest.owner)
                        LabeledContent("版本", value: item.manifest.version)
                        LabeledContent("文件", value: String(item.manifest.files.count))
                        Text("第三方内容，仅提供技能说明与参考文件；不会自动运行脚本。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("技能说明") { Text(item.markdown).font(.body).textSelection(.enabled) }
                    if let issue { Section { Text(issue).font(.footnote).foregroundStyle(.orange) } }
                    Section {
                        Button(busy ? "正在安装…" : "安装技能") {
                            Task {
                                busy = true; defer { busy = false }
                                do {
                                    try await library.install(item)
                                    AgentPlatform.shared.setSkillEnabled(item.id, true)
                                    await AgentPlatform.shared.reloadInstalledSkills()
                                    await center.refresh(); issue = nil; preview = nil
                                } catch { issue = error.localizedDescription }
                            }
                        }.disabled(busy)
                    }
                }.navigationTitle("技能详情").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { preview = nil }.disabled(busy) } }
            }.interactiveDismissDisabled(busy)
        }
    }
    private func load(append: Bool = false) async {
        loading = true; defer { loading = false }
        if !append { rows = []; cursor = nil }
        do {
            let result: ([DesktopMarketSkill], String?)
            if source == "china" { result = try await DesktopSkillMarket.browseChina(query); actualSource = "china" }
            else {
                do {
                    result = try await DesktopSkillMarket.browse(query, category: category, sort: sort, cursor: append ? cursor : nil)
                    actualSource = "global"
                } catch {
                    guard source == "auto", !append, !Task.isCancelled else { throw error }
                    result = try await DesktopSkillMarket.browseChina(query); actualSource = "china"
                }
            }
            guard !Task.isCancelled else { return }
            var ids = Set(rows.map(\.id)); rows += result.0.filter { ids.insert($0.id).inserted }; cursor = result.1; issue = nil
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
}

private struct PendingServiceDirectoryPage: View {
    let services: [DomesticServiceDirectory.Entry]
    var body: some View {
        List {
            ForEach(SkillDirectoryCategory.allCases) { category in
                let entries = services.filter { $0.directoryCategory == category }
                if !entries.isEmpty {
                    Section(category.title) {
                        ForEach(entries) { service in
                            NavigationLink { PendingDomesticServiceScreen(service: service) } label: {
                                SettingsRow(service.name, service.symbol, detail: "未接入 API")
                            }.accessibilityIdentifier("service.pending.\(service.id)")
                        }
                    }
                }
            }
        }.navigationTitle("待接入服务").navigationBarTitleDisplayMode(.inline)
    }
}

/// One visual row for each entry, independent of where the capability came from.
private struct SkillDirectoryRow<Status: View>: View {
    let symbol: String
    let name: String
    let summary: String
    @ViewBuilder let status: () -> Status
    var body: some View {
        HStack(spacing:12) {
            SettingsGlyph(symbol:symbol)
            Text(name).font(.body).foregroundStyle(.primary).settingsSingleLine().layoutPriority(1)
            Spacer(minLength:4)
            status().settingsSingleLine()
        }.frame(minHeight:28).padding(.vertical,1).accessibilityHint(summary)

    }
}

/// A short state chip. Colour is secondary information; the text always says what is wrong.
struct SkillPermissionBadge: View {
    let skill: SkillInfo
    var body: some View {
        if skill.issue != nil { chip("需配置", .secondary) }
        else if !skill.enabled { chip("已关闭", .secondary) }
        else if !skill.blockedBy.isEmpty { chip("隐私开关关闭", .orange) }
        else {
            switch skill.permission {
            case .notRequired, .granted: chip("已启用", .secondary)
            case .limited: chip("部分授权", .secondary)
            case .notDetermined: chip("未授权", .secondary)
            case .denied: chip("被拒绝", .orange)
            case .restricted: chip("受限制", .orange)
            case .unavailable: chip("不可用", .orange)
            case .unknownByDesign: chip("无法确认", .secondary)
            }
        }
    }
    private func chip(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SkillDetailScreen: View {
    let id: String
    @Environment(SkillRegistryCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var marketLibrary = AgentPlatform.shared.marketLibrary
    @State private var confirmRemoveMarket = false
    @State private var marketError: String?

    var body: some View {
        if let skill = center.skill(id) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsPageIntro(symbol: skill.symbol, title: skill.name, detail: skill.summary)
                        SkillPermissionBadge(skill: skill)
                    }
                    Toggle("启用技能", isOn: Binding(get: { skill.enabled }, set: { center.setEnabled(skill.id, $0) }))
                        .accessibilityIdentifier("skill.enabled")
                } footer: {
                    Text("关闭后所有模型都无法调用此技能。")
                }

                if let example = SkillDirectoryUsage.example(for: skill.id) {
                    Section("使用示例") {
                        Text(example).font(.body).textSelection(.enabled)
                    }
                }

                if skill.permission != .notRequired || !skill.blockedBy.isEmpty {
                    Section("权限") {
                        Text(skill.permissionDetail).font(.subheadline).foregroundStyle(.secondary)
                        if !skill.blockedBy.isEmpty {
                            Button("在 iTalk 中重新开启所需开关", systemImage: "switch.2") { center.enableBlockedCapabilities(for: skill.id) }
                        }
                        switch skill.permission {
                        case .notDetermined:
                            Button("请求系统权限", systemImage: "hand.raised") { Task { await center.requestPermission(for: skill.id) } }
                        case .denied, .restricted:
                            Button("前往系统设置", systemImage: "gear") { center.openSystemSettings() }
                        default: EmptyView()
                        }
                    }
                }

                if center.instructions(id) != nil {
                    Section("高级设置") {
                        NavigationLink { SkillTextEditor(id: id) } label: {
                            SettingsRow("查看与编辑说明", "doc.text", value: center.hasCustomText(id) ? "已自定义" : nil, detail: "调整模型如何使用此技能")
                        }.accessibilityIdentifier("skill.instructions")
                    }
                }
                if !skill.tools.isEmpty {
                    Section("包含的工具") {
                        ForEach(skill.tools) { tool in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(tool.title).settingsSingleLine()
                                    Spacer()
                                    Toggle("", isOn: Binding(get: { AgentPlatform.shared.settings.isToolOn(tool.id) }, set: { AgentPlatform.shared.setToolEnabled(tool.id, $0) })).labelsHidden()
                                    Text(tool.risk.title).font(.caption2.weight(.medium))
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(tool.risk == .sensitive ? Color.red.opacity(0.12) : Color.secondary.opacity(0.12), in: Capsule())
                                        .foregroundStyle(tool.risk == .sensitive ? Color.red : Color.secondary)
                                }
                                if tool.summary != tool.title { Text(tool.summary).font(.subheadline).foregroundStyle(.secondary) }
                                Text(tool.asksBeforeRunning ? "运行前会询问你" : "无需询问").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !skill.limitations.isEmpty { Section("系统限制") { Text(skill.limitations).font(.subheadline).foregroundStyle(.secondary) } }
                if let record = marketLibrary.installed.first(where: { $0.id == id }) {
                    Section("社区技能") {
                        LabeledContent("版本", value: record.version)
                        LabeledContent("文件数", value: String(record.files.count))
                        Button("卸载技能", role: .destructive) { confirmRemoveMarket = true }
                        if let marketError { Text(marketError).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                Section("技能信息") {
                    LabeledContent("分类", value: SkillDirectoryCategory.category(for: skill).title)
                    LabeledContent("来源", value: { switch skill.source { case .remote: return "来自电脑"; case .installed(let trust): return trust.title; case .builtIn: return "内置" } }())
                    if !skill.capabilities.isEmpty { LabeledContent("涉及", value: skill.capabilities.map(\.label).joined(separator: "、")) }
                }
            }
            .navigationTitle(skill.name).navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("卸载此技能？", isPresented: $confirmRemoveMarket, titleVisibility: .visible) {
                Button("卸载", role: .destructive) {
                    Task {
                        do {
                            guard let record = marketLibrary.installed.first(where: { $0.id == id }) else { return }
                            try marketLibrary.remove(record)
                            await AgentPlatform.shared.reloadInstalledSkills(); await center.refresh(); dismiss()
                        } catch { marketError = error.localizedDescription }
                    }
                }
            }
        } else {
            ContentUnavailableView("找不到这个技能", systemImage: "questionmark.circle")
        }
    }
}

/// The editable text is an on-device override; permissions and the original skill package remain unchanged.
struct SkillTextEditor: View {
    let id: String
    @Environment(SkillRegistryCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var summary = ""
    @State private var instructions = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        Form {
            Section("模型可见的简介") {
                TextField("向模型介绍这个技能", text: $summary, axis: .vertical)
                    .lineLimit(2...5).accessibilityIdentifier("skill.editor.summary")
            }
            Section {
                TextEditor(text: $instructions)
                    .font(.body)
                    .frame(minHeight: 320)
                    .accessibilityIdentifier("skill.editor.instructions")
            } header: { Text("技能说明") } footer: {
                Text("模型会使用这里的说明。修改保存在这台设备上，不会更改工具权限或原始技能包。")
            }
            if center.hasCustomText(id) {
                Section {
                    Button("恢复原始说明", role: .destructive) {
                        saving = true
                        Task {
                            do { try await center.resetText(id); dismiss() }
                            catch { self.error = error.localizedDescription }
                            saving = false
                        }
                    }
                }
            }
        }
        .navigationTitle("技能说明").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    saving = true
                    Task {
                        do { try await center.saveText(id: id, summary: summary.trimmingCharacters(in: .whitespacesAndNewlines), instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                        catch { self.error = error.localizedDescription }
                        saving = false
                    }
                }
                .disabled(saving || summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("skill.editor.save")
            }
        }
        .task(id: center.skill(id)?.id) {
            guard let skill = center.skill(id), let text = center.instructions(id) else { return }
            summary = skill.summary; instructions = text
        }
        .alert("无法保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }
}

// The directory is configuration, not proof of a successful live API request.
private struct DomesticServiceRow: View {
    let service: DomesticService
    @Environment(SkillRegistryCenter.self) private var center
    var body: some View {
        SkillDirectoryRow(symbol: service.symbol, name: service.name, summary: service.summary) {
            if let skill = center.skill(service.id), service.credentialNames.allSatisfy({ center.hasSecret(skill: service.id, name: $0) }) {
                if center.isAvailable(service) { Text("已启用").font(.caption).foregroundStyle(.secondary) }
                else { SkillPermissionBadge(skill: skill) }
            } else { Text("待配置").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct DomesticServiceSettings: View {
    let service: DomesticService
    @Environment(SkillRegistryCenter.self) private var center
    @State private var keys: [String: String] = [:]
    @State private var busy = false
    @State private var message: String?
    @State private var confirmRemoval = false
    private var installed: Bool { center.skill(service.id) != nil }
    private var configured: Bool { service.credentialNames.allSatisfy { center.hasSecret(skill: service.id, name: $0) } }
    private var canSave: Bool {
        service.credentialNames.allSatisfy { !(keys[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (installed && center.hasSecret(skill: service.id, name: $0)) }
    }
    var body: some View {
        Form {
            Section {
                SettingsPageIntro(symbol: service.symbol, title: service.name, detail: service.summary)
                LabeledContent("状态", value: configured && installed ? (center.isAvailable(service) ? "已启用" : "已配置") : "待配置")
            } footer: { Text("已配置不代表服务商接口已经验证。") }
            if let skill = center.skill(service.id) {
                Section {
                    Toggle("启用", isOn: Binding(get: { center.skill(service.id)?.enabled ?? false }, set: { center.setEnabled(service.id, $0) }))
                        .accessibilityIdentifier("service.enabled")
                        .disabled(!configured || skill.tools.isEmpty || busy)
                } footer: {
                    Text("关闭后保留你的连接配置，但不会调用此服务。")
                }
            }
            Section("如何配置") {
                Text(service.credentialHint).font(.subheadline)
                Link("官方接口与申请说明", destination: service.developerURL)
                Text("在官方平台获得所需权限和凭据后，填入下方字段并安装。成功保存不代表接口已验证；首次真实调用仍需确认权限、有效期和配额。").font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("费用与授权", value: service.costLabel)
                LabeledContent("服务地址", value: service.host)
                ForEach(service.credentialNames, id: \.self) { name in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(service.credentialLabels[name] ?? name).font(.subheadline.weight(.medium))
                        SecureField(center.hasSecret(skill: service.id, name: name) ? "已保存 · 留空保持不变" : "输入凭据", text: Binding(get: { keys[name] ?? "" }, set: { keys[name] = $0 }))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("service.credential.\(name)")
                    }
                }
                Button(installed ? "保存配置并启用" : "授权此域名并安装") { Task { await save() } }
                    .disabled(busy || !canSave)
                    .accessibilityIdentifier("service.install")
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("连接配置") } footer: {
                Text("凭据仅存储于本机钥匙串。使用你的平台账户和配额，可能产生费用。实际服务调用遵循现有授权与隐私规则。")
            }
            Section("启用后可以做什么") {
                ForEach(service.unlockedFeatures, id: \.self) { feature in
                    Label { Text(feature).font(.subheadline).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                    }
                }
            }
            Section("你可以这样问") {
                ForEach(service.usageExamples, id: \.self) { example in
                    Text(example).font(.subheadline).textSelection(.enabled)
                }
                Text(service.usageRequirements).font(.footnote).foregroundStyle(.secondary)
            }
            Section("当前不支持") {
                Text(service.limitation).font(.subheadline).foregroundStyle(.secondary)
            }
            if let skill = center.skill(service.id) {
                Section {
                    if !skill.blockedBy.isEmpty {
                        Button("开启所需隐私权限") { center.enableBlockedCapabilities(for: service.id) }
                    }
                    if !skill.tools.isEmpty {
                        ForEach(skill.tools) { tool in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(tool.title).settingsSingleLine()
                                Text(tool.asksBeforeRunning ? "调用前需确认" : "已配置调用规则").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("移除连接及密钥", role: .destructive) { confirmRemoval = true }.disabled(busy)
                }
            }
        }.navigationTitle(service.name).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("移除此服务及本机密钥？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                Task {
                    busy = true; defer { busy = false }
                    do { try await center.removeInstalled(service.id); message = "已移除连接" }
                    catch { message = "移除失败，请重试。" }
                }
            }
        }
    }
    private func save() async {
        busy = true; defer { busy = false }
        let values = keys.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
        do {
            let preview = try await center.previewInstall(service.source)
            try await center.install(preview, approvedHosts: [service.host], secrets: values)
            guard configured else { message = "密钥未完整写入，请解锁设备后重试。"; return }
            center.setEnabled(service.id, true)
            keys = [:]
            message = "已配置。请在对话中发起查询以验证真实接口。"
        } catch { message = "配置失败，请检查技能安装状态后重试。" }
    }
}

private struct PendingDomesticServiceScreen: View {
    let service: DomesticServiceDirectory.Entry
    var body: some View {
        List {
            Section("当前状态") {
                LabeledContent("分类", value: service.directoryCategory.title)
                LabeledContent("接口", value: "未接入 API")
                Text("目前无法通过配置或导入获得该平台的新业务功能。")
            }
            Section("现在可以做什么") {
                Text(service.existingAccess ?? "暂无该平台专用能力。").font(.subheadline)
            }
            Section("拟接入方向（尚未实现）") {
                Text(service.summary)
                Text(service.requirements).font(.footnote).foregroundStyle(.secondary)
            }
            Section("官方申请入口") {
                Link("打开官方平台", destination: service.portal)
                Text("请在官方平台查看实际资质、授权范围和费用。即使申请成功，也需等 iTalk 完成接口适配后才能启用；不会收集未使用的密钥或发起请求。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle(service.name).navigationBarTitleDisplayMode(.inline)
    }
}
