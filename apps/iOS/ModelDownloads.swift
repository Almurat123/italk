import SwiftUI
import AgentRuntime

/// Compact single-button download / uninstall action designed to sit inline on the trailing side of a model row.
struct ModelInlineActionButton: View {
    let entry: ModelEntry
    @Environment(ModelCenter.self) private var center
    @State private var confirmDelete = false
    @State private var confirmDownload = false

    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    var body: some View {
        switch entry.state {
        case .notInstalled:
            downloadCapsule("下载") { center.download(entry.id) }
        case .partial:
            downloadCapsule("继续") { center.download(entry.id) }
        case .queued:
            Text("排队中").font(.caption.weight(.medium)).foregroundStyle(.secondary)
        case .downloading:
            Button("暂停") { center.pause(entry.id) }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        case .paused:
            Button("继续") { center.resume(entry.id) }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
        case .verifying:
            ProgressView().controlSize(.small)
        case .installed, .loading, .loaded:
            Button("卸载", role: .destructive) { confirmDelete = true }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .disabled(entry.busyReason != nil)
                .accessibilityIdentifier("model.delete.\(entry.id)")
                .confirmationDialog(
                    entry.isActive ? "「\(entry.name)」正在使用，卸载后需要重新下载才能使用。" : "卸载「\(entry.name)」？释放 \(size(entry.totalBytes))。",
                    isPresented: $confirmDelete, titleVisibility: .visible
                ) {
                    Button("卸载", role: .destructive) { center.delete(entry.id) }
                }
        case .updateAvailable:
            downloadCapsule("更新") { center.download(entry.id) }
        case .failed:
            downloadCapsule("重试") { center.download(entry.id) }
        }
    }

    private func downloadCapsule(_ title: String, run: @escaping () -> Void) -> some View {
        Button(title) { confirmDownload = true }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
            .disabled(entry.busyReason != nil)
            .accessibilityIdentifier("model.download.\(entry.id)")
            .confirmationDialog("确认\(title)？", isPresented: $confirmDownload, titleVisibility: .visible) {
                Button("继续") { run() }
            } message: { Text("\(entry.name)（\(size(entry.totalBytes))）") }
    }
}

/// Optional secondary progress/error strip shown only while actively downloading, paused, or failed.
struct ModelInlineProgressBar: View {
    let entry: ModelEntry
    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    var body: some View {
        switch entry.state {
        case .downloading(let p):
            progressView(p, paused: false)
        case .paused(let p):
            progressView(p, paused: true)
        case .failed(let why):
            Text(why).font(.caption).foregroundStyle(.orange).lineLimit(2)
        default:
            EmptyView()
        }
    }

    private func progressView(_ p: DownloadProgress, paused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: p.fraction)
            HStack {
                Text("\(size(p.bytesDone)) / \(size(p.bytesTotal))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if paused { Text("已暂停").font(.caption2).foregroundStyle(.secondary) }
                else if let speed = p.bytesPerSecond, speed > 0 {
                    Text(size(Int64(speed)) + "/s" + (p.secondsRemaining.map { " · " + DownloadProgressRow.eta($0) } ?? ""))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Downloadable engine/model list: single-row layout with inline download/uninstall button.
struct DownloadsListView: View {
    let title: String
    let entries: [ModelEntry]
    @Environment(ModelCenter.self) private var center

    private var downloadableEntries: [ModelEntry] {
        entries.filter { $0.kind != .voicePack }
    }

    var body: some View {
        List {
            ForEach(downloadableEntries) { entry in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name).font(.headline)
                            Text(entry.subtitle).font(.caption).foregroundStyle(.secondary)
                            if entry.totalBytes > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: entry.totalBytes, countStyle: .file))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                            }
                        }
                        Spacer(minLength: 8)
                        ModelInlineActionButton(entry: entry)
                    }
                    ModelInlineProgressBar(entry: entry)
                    if let why = entry.busyReason { Text(why).font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .task { await center.refresh() }
    }
}
