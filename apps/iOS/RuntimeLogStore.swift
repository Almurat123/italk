import Foundation
import Observation
import SwiftUI
import UIKit


enum RuntimeLogLevel: String, Codable, Sendable, CaseIterable {
    case info, warn, error

    var label: String {
        switch self {
        case .info: "INFO"
        case .warn: "WARN"
        case .error: "ERR"
        }
    }

    var color: Color {
        switch self {
        case .info: .secondary
        case .warn: .orange
        case .error: .red
        }
    }
}

struct RuntimeLogEntry: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var timestamp: Date
    var level: RuntimeLogLevel
    var category: String
    var message: String
    var detail: String?

    init(id: UUID = UUID(), timestamp: Date = .now, level: RuntimeLogLevel, category: String, message: String, detail: String? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
        self.detail = detail
    }
}

@MainActor @Observable final class RuntimeLogStore {
    static let shared = RuntimeLogStore()

    private(set) var entries: [RuntimeLogEntry] = []
    let logFileURL: URL

    @ObservationIgnored private let maxInMemory = 800
    @ObservationIgnored private let maxFileBytes: UInt64 = 2 * 1024 * 1024
    @ObservationIgnored private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    @ObservationIgnored private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    var errorCount: Int { entries.filter { $0.level == .error }.count }

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        logFileURL = docs.appendingPathComponent("italk-runtime-log.jsonl")
        loadFromDisk()
        log(.info, category: "app", "iTalk 启动", detail: "version=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") streamPipeline=batched-render-v10-generation-lifecycle memoryDiagnostics=v2-conversation-model executionPipeline=v4-model-goal-assessment cameraUI=integrated-capture-selection-v1 livePipeline=live-latency-v12")
    }

    func log(_ level: RuntimeLogLevel, category: String, _ message: String, detail: String? = nil) {
        let cleanDetail = detail.map { String($0.prefix(1600)) }
        let entry = RuntimeLogEntry(level: level, category: category, message: String(message.prefix(400)), detail: cleanDetail)
        entries.append(entry)
        if entries.count > maxInMemory {
            entries.removeFirst(entries.count - maxInMemory)
        }
        appendToDisk(entry)
    }

    func clear() {
        entries.removeAll()
        try? Data().write(to: logFileURL, options: .atomic)
    }

    func formattedExportText(filter: RuntimeLogFilter = .all) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let list = filteredEntries(filter: filter, query: "")
        return list.map { entry in
            let base = "[\(f.string(from: entry.timestamp))] [\(entry.level.label)] [\(entry.category)] \(entry.message)"
            if let d = entry.detail, !d.isEmpty {
                return base + "\n  " + d.replacingOccurrences(of: "\n", with: "\n  ")
            }
            return base
        }.joined(separator: "\n")
    }

    func filteredEntries(filter: RuntimeLogFilter, query: String) -> [RuntimeLogEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.reversed().filter { entry in
            switch filter {
            case .all: break
            case .errors: if entry.level != .error { return false }
            case .warningsAndErrors: if entry.level == .info { return false }
            }
            guard !q.isEmpty else { return true }
            return entry.message.localizedCaseInsensitiveContains(q)
                || entry.category.localizedCaseInsensitiveContains(q)
                || (entry.detail?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: logFileURL),
              let text = String(data: data, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").suffix(maxInMemory)
        var loaded: [RuntimeLogEntry] = []
        loaded.reserveCapacity(lines.count)
        for line in lines {
            if let entry = try? decoder.decode(RuntimeLogEntry.self, from: Data(line.utf8)) {
                loaded.append(entry)
            }
        }
        entries = loaded
    }

    private func appendToDisk(_ entry: RuntimeLogEntry) {
        guard let encoded = try? encoder.encode(entry), var line = String(data: encoded, encoding: .utf8) else { return }
        line.append("\n")
        let data = Data(line.utf8)
        let fm = FileManager.default
        if fm.fileExists(atPath: logFileURL.path) {
            if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
               let size = attrs[.size] as? UInt64, size > maxFileBytes {
                rotateFile()
            }
            if let handle = try? FileHandle(forWritingTo: logFileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                return
            }
        }
        try? data.write(to: logFileURL, options: .atomic)
    }

    private func rotateFile() {
        let keep = entries.suffix(400)
        let lines = keep.compactMap { entry -> String? in
            guard let data = try? encoder.encode(entry) else { return nil }
            return String(data: data, encoding: .utf8)
        }.joined(separator: "\n") + "\n"
        try? Data(lines.utf8).write(to: logFileURL, options: .atomic)
    }
}

enum RuntimeLogFilter: String, CaseIterable, Identifiable {
    case all, errors, warningsAndErrors
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "全部"
        case .errors: "仅错误"
        case .warningsAndErrors: "警告与错误"
        }
    }
}

struct RuntimeLogsView: View {
    @State private var store = RuntimeLogStore.shared
    @State private var filter: RuntimeLogFilter = .all
    @State private var query = ""
    @State private var copied = false
    @State private var confirmClear = false

    private var shown: [RuntimeLogEntry] { store.filteredEntries(filter: filter, query: query) }

    var body: some View {
        List {
            Section {
                Picker("筛选", selection: $filter) {
                    ForEach(RuntimeLogFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                HStack(spacing: 12) {
                    Button {
                        UIPasteboard.general.string = store.formattedExportText(filter: filter)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    } label: {
                        Label(copied ? "已复制" : "复制日志", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    ShareLink(item: store.logFileURL) {
                        Label("导出文件", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button(role: .destructive) { confirmClear = true } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if shown.isEmpty {
                ContentUnavailableView(
                    filter == .errors ? "暂无错误日志" : "暂无运行日志",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("对话、模型加载、工具执行或界面渲染出错时会自动保存在这里。")
                )
            } else {
                Section("共 \(shown.count) 条（最新在前）") {
                    ForEach(shown) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(entry.level.label)
                                    .font(.caption2.weight(.bold).monospaced())
                                    .foregroundStyle(entry.level == .info ? Color.secondary : Color.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(entry.level == .info ? Color.secondary.opacity(0.16) : entry.level.color, in: Capsule())
                                Text(entry.category)
                                    .font(.caption.weight(.medium).monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.timestamp, format: .dateTime.month().day().hour().minute().second())
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.message)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            if let detail = entry.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(MarkdownStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "搜索日志内容或模块")
        .navigationTitle("运行与错误日志")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("清空所有已保存的运行日志？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空日志", role: .destructive) { store.clear() }
        }
    }
}
