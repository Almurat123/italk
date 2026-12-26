import SwiftUI
import AVFoundation
import AssistantCore
import NeuralSpeech

// IT-1224-VOICE (SpeechCorrection.swift). The same stored values drive settings,
// the active call, and the next playback route. Changing one never starts a preview.
struct CallMenuOptions: View {
    @AppStorage(NeuralVoiceCenter.speedKey) private var speed = 1.0

    static func rateTitle(_ speed: Double) -> String {
        CallPlayback.speed(speed).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    var body: some View {
        Picker("播报语速", selection: $speed) {
            ForEach(Array(Set([0.75, 0.9, 1.0, 1.1, 1.25, 1.5, speed])).sorted(), id: \.self) {
                Text(Self.rateTitle($0)).tag($0)
            }
        }.pickerStyle(.menu)
        CallFeedbackOption()
    }
}

private struct CallFeedbackOption: View {
    @AppStorage(CallPlayback.feedbackKey) private var waitingSound = true

    var body: some View {
        Toggle("等待回复提示音", isOn: $waitingSound)
    }
}

// IT-1225-MONO (RareAIComponents.swift). Video keeps the call's saved playback
// rate. Only in-call audio controls belong in the camera's existing overflow.
struct VideoCallOptions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        CallFeedbackOption()
        Button("麦克风模式（语音突显）", systemImage: "waveform") {
            AVCaptureDevice.showSystemUserInterface(.microphoneModes)
        }
        if model.videoSpeakerBusy {
            Button("取消声纹配置", systemImage: "xmark.circle") { model.clearVideoSpeaker() }
        } else if model.videoSpeakerReady {
            Button("关闭身份过滤", systemImage: "person.wave.2") { model.clearVideoSpeaker() }
        } else if model.videoSpeakerModelDownloaded {
            Button("录入本人声音 · 本次通话", systemImage: "person.wave.2") { model.enrollVideoSpeaker() }
        } else {
            Button("下载本地声纹模型 · 28 MB", systemImage: "arrow.down.circle") { model.prepareVideoSpeakerModel() }
        }
        Toggle("仅手动打断回复", isOn: $model.videoManualInterruption)
    }
}

/// Voice settings with a collapsible + searchable multi-engine switcher at the top,
/// keeping the active engine's voices and one-tap preview immediately accessible right below.
struct VoiceSettingsView: View {
    @AppStorage(CallCatalog.speechKey) private var readout = ""
    @Environment(NeuralVoiceCenter.self) private var neural
    @AppStorage(NeuralVoiceCenter.speedKey) private var speed = 1.0
    @AppStorage(CallPlayback.feedbackKey) private var waitingSound = true
    @AppStorage(NeuralVoiceCenter.deliveryKey) private var voiceStyle = "auto"
    @State private var engineExpanded = false
    @State private var expandedEngineInfo: Set<String> = []
    @State private var engineQuery = ""
    @State private var pendingDeleteEngine: VoiceEngineDescriptor?
    @State private var pendingDownloadEngine: VoiceEngineDescriptor?
    @AppStorage(NeuralVoiceCenter.voiceKey) private var selectedVoice = "melo-zh-en"
    @AppStorage(SpeechCorrection.preferenceKey) private var correctSpeech = true
    @AppStorage(SpeechCorrection.vocabularyKey) private var speechVocabulary = ""

    private var filteredEngines: [VoiceEngineDescriptor] {
        let q = engineQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return neural.engines }
        return neural.engines.filter { e in
            e.name.lowercased().contains(q)
                || e.subtitle.lowercased().contains(q)
                || e.tags.contains { $0.lowercased().contains(q) }
        }
    }

    var body: some View {
        ModelCatalogScroll {
            CloudReadoutSettings(selection:$readout)
            callSection
            correctionSection
            if readout.isEmpty { engineSection }
            if readout.isEmpty && neural.selectedEngineId == NeuralVoiceCenter.expressiveId {
                ModelCatalogGroup(title: "说话语气", footer: "自动保留所选声线的自然语气。点选下方声线试听，所有语音在手机上合成。") {
                    Picker("说话语气", selection: $voiceStyle) {
                        Text("自动").tag("auto")
                        Text("柔和").tag("calm")
                        Text("轻快").tag("happy")
                        Text("沉稳").tag("serious")
                    }.pickerStyle(.segmented).padding(16)
                    .accessibilityIdentifier("voice.delivery")
                }
            }
            if readout.isEmpty { voicesSection }
        }
        .navigationTitle("语音与音色").navigationBarTitleDisplayMode(.inline)
        .task {
            await neural.refresh()
            if readout.isEmpty { neural.measureSpeedIfNeeded() }
        }
        .onDisappear { neural.stopPreview() }
        .confirmationDialog(
            "卸载「\(pendingDeleteEngine?.name ?? "")」？",
            isPresented: Binding(get: { pendingDeleteEngine != nil }, set: { if !$0 { pendingDeleteEngine = nil } }),
            titleVisibility: .visible
        ) {
            if let eng = pendingDeleteEngine {
                Button("卸载并释放 \(size(neural.artifact(for: eng.id)?.totalBytes ?? neural.diskBytes(for: eng.id)))", role: .destructive) {
                    neural.deleteEngine(engineId: eng.id)
                    pendingDeleteEngine = nil
                }
            }
        } message: {
            Text("卸载后可随时重新下载。")
        }
        .confirmationDialog(
            "下载「\(pendingDownloadEngine?.name ?? "")」？",
            isPresented: Binding(get: { pendingDownloadEngine != nil }, set: { if !$0 { pendingDownloadEngine = nil } }),
            titleVisibility: .visible
        ) {
            if let eng = pendingDownloadEngine {
                Button("下载（\(size(neural.artifact(for: eng.id)?.totalBytes ?? 0))）") {
                    neural.download(engineId: eng.id)
                    pendingDownloadEngine = nil
                }
            }
        } message: {
            Text("优先通过中国大陆镜像（hf-mirror.com）下载并进行 SHA-256 校验，完成后可离线使用。")
        }
    }

    // MARK: Collapsible + Searchable Engine Switcher

    private var correctionSection: some View {
        ModelCatalogGroup(title: "语音识别", footer: "普通话识别与纠错在本机完成。专有词汇从下次录音起生效。按住说话时若未能完成识别，会把已有文字保留为草稿。") {
            Toggle(isOn: $correctSpeech) { SettingsRow("自动纠错", "text.badge.checkmark") }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("voice.correction.enabled")
            if correctSpeech {
                ModelCatalogSeparator()
                HStack(spacing: 12) {
                    SettingsGlyph(symbol: "text.book.closed")
                    Text("专有词汇").settingsSingleLine()
                    TextField("逗号分隔", text: $speechVocabulary)
                        .multilineTextAlignment(.trailing).autocorrectionDisabled()
                        .accessibilityIdentifier("voice.correction.vocabulary")
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
    }

    private var engineSection: some View {
        ModelCatalogGroup(title: "语音引擎", footer: engineFooter) {
            Button {
                engineExpanded.toggle()
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    SettingsGlyph(symbol: "waveform")
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(neural.selectedEngine.name).font(.body).foregroundStyle(.primary).settingsSingleLine()
                            if neural.selectedEngine.builtInDefault {
                                Text("默认")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                        }
                        Text(activeEngineStatusLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(engineExpanded ? "收起" : "切换")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ModelInfoChevron(expanded: engineExpanded)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("voice.engine.toggle")
            .padding(.horizontal, 16).padding(.vertical, 10)

            // Show active downloads even when collapsed so progress is never hidden.
            ForEach(neural.engines) { eng in
                if case .downloading(let progress) = neural.state(for: eng.id) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("正在下载 \(eng.name)").font(.caption.weight(.semibold))
                            Spacer()
                            Button("暂停") { neural.cancelDownload(engineId: eng.id) }.font(.caption)
                        }
                        DownloadProgressRow(fraction: progress.fraction, done: progress.bytesDone, total: progress.bytesTotal,
                                            speed: progress.bytesPerSecond, remaining: progress.secondsRemaining,
                                            note: progress.source.map { "来源：\($0)" })
                    }
                } else if case .verifying = neural.state(for: eng.id) {
                    LabeledContent("正在验证 \(eng.name)") { ProgressView().controlSize(.small) }
                }
            }

            ModelInfoDisclosure(expanded: engineExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.footnote).foregroundStyle(.secondary)
                    TextField("搜索语音引擎…", text: $engineQuery)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !engineQuery.isEmpty {
                        Button { engineQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.footnote).foregroundStyle(.tertiary)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)

                if filteredEngines.isEmpty {
                    Text("没有匹配的语音引擎").font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(filteredEngines) { engine in
                        if engine.id != filteredEngines.first?.id { Divider() }
                        engineRow(engine)
                    }
                }
                }.padding(.horizontal, 16)
            }

            if let message = neural.lastError { Text(message).font(.footnote).foregroundStyle(.orange) }
        }
    }

    private var activeEngineStatusLine: String {
        let id = neural.selectedEngineId
        return switch neural.state(for: id) {
        case .installed: "已安装 · 占用 \(size(neural.diskBytes(for: id)))"
        case .downloading: "正在下载语音引擎…"
        case .verifying: "正在验证语音引擎…"
        case .notInstalled:
            neural.partialBytes(for: id) > 0 ? "未下载完 · 已有 \(size(neural.partialBytes(for: id)))" : "未下载 · 点击展开下载"
        case .failed: "下载未完成 · 点击展开重试"
        case .unavailable: "此设备暂不支持"
        }
    }

    @ViewBuilder private func engineRow(_ engine: VoiceEngineDescriptor) -> some View {
        let st = neural.state(for: engine.id)
        let installed = st == .installed
        let isSelected = neural.selectedEngineId == engine.id && installed

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    guard installed else { return }
                    neural.selectEngine(engine.id)
                    engineExpanded = false
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(engine.name)
                                .font(.body).settingsSingleLine()
                                .foregroundStyle(.primary)
                            Text(engine.subtitle)
                                .font(.caption).settingsSingleLine()
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if isSelected {
                            Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!installed)

                Button {
                    if expandedEngineInfo.contains(engine.id) { expandedEngineInfo.remove(engine.id) }
                    else { expandedEngineInfo.insert(engine.id) }
                } label: {
                    Text(expandedEngineInfo.contains(engine.id) ? "收起" : "介绍").font(.caption.weight(.medium))
                        .foregroundStyle(Color(uiColor: .systemBlue)).frame(minWidth: 34, minHeight: 44)
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("model.info.\(engine.id)")
                    .accessibilityLabel("介绍 \(engine.name)")
                engineActionControl(engine: engine, state: st)
            }
            ModelInfoDisclosure(expanded: expandedEngineInfo.contains(engine.id)) {
                ModelInfoPanel(summary: ModelDocumentation.summary(engine.id),
                               artifactURL: ModelDocumentation.artifact(neural.artifact(for: engine.id)))
            }
            if case .failed(let why) = st {
                Text(why).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private func engineActionControl(engine: VoiceEngineDescriptor, state: NeuralVoiceCenter.State) -> some View {
        switch state {
        case .installed:
            Button("卸载", role: .destructive) { pendingDeleteEngine = engine }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .disabled(neural.isSpeaking && neural.selectedEngineId == engine.id)
                .accessibilityIdentifier("voice.engine.delete.\(engine.id)")
        case .notInstalled:
            Button(neural.partialBytes(for: engine.id) > 0 ? "继续" : "下载") { pendingDownloadEngine = engine }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                .accessibilityIdentifier("voice.engine.download.\(engine.id)")
        case .failed:
            Button("重试") { pendingDownloadEngine = engine }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
        case .downloading:
            Button("暂停") { neural.cancelDownload(engineId: engine.id) }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        case .verifying:
            ProgressView().controlSize(.small)
        case .unavailable:
            EmptyView()
        }
    }

    private var engineFooter: String {
        switch neural.state(for: neural.selectedEngineId) {
        case .installed:
            var parts = [neural.selectedEngineId == NeuralVoiceCenter.expressiveId
                ? "在手机上连续合成，保留上下文和语气。长回复会先缓冲几秒，手机发热时可能需要等待。"
                : "在手机 CPU 上离线合成。"]
            if let rtf = neural.synthesis.median {
                let relative = rtf * (neural.selectedEngineId == NeuralVoiceCenter.expressiveId ? Double(neural.speed) : 1)
                let times = 1 / max(relative, 0.01)
                parts.append(String(format: "本机合成速度约为当前播放速度的 %.1f 倍。", times) + (relative <= 1 ? "" : "连续朗读时可能有停顿。"))
            }
            if let ms = neural.firstAudioMs { parts.append(String(format: "从文字到出声约 %.1f 秒。", ms / 1000)) }
            return parts.joined(separator: " ")
        case .notInstalled, .failed:
            return "展开上方选择语音引擎，下载后可以离线使用。"
        default: return "在设备上离线流式合成。"
        }
    }

    // MARK: Voices (always immediately visible below the collapsible engine header)

    private var voicesSection: some View {
        ModelCatalogGroup(title: "声音 · \(neural.selectedEngine.name)", footer: neural.canSpeak ? "点按声音：选中并试听。" : "点按声音即可选中；下载该语音引擎后点按就能试听。") {
            ForEach(neural.activeVoices) { voice in
                if voice.id != neural.activeVoices.first?.id { ModelCatalogSeparator() }
                voiceRow(voice).padding(.horizontal, 16).padding(.vertical, 10)
            }
            if case .failed(let why) = neural.preview { Text(why).font(.footnote).foregroundStyle(.red).padding(16) }
        }
    }

    private func voiceRow(_ voice: VoiceOption) -> some View {
        let selected = neural.activeVoiceID == voice.id
        let preparing = neural.preview == .preparing(voice.id), playing = neural.preview == .playing(voice.id)
        return Button {
            selectedVoice = voice.id
            neural.select(voice.id)
        } label: {
            HStack(spacing: 12) {
                SettingsGlyph(symbol: "waveform")
                VStack(alignment: .leading, spacing: 3) {
                    Text(voice.name).font(.body).foregroundStyle(.primary).settingsSingleLine()
                    Text("\(voice.note) · \(voice.gender == .male ? "男声" : "女声")").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if preparing { ProgressView().controlSize(.small) }
                else if playing { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint).symbolEffect(.variableColor.iterative, isActive: true) }
                else if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("voice.option.\(voice.name)")
    }

    private var callSection: some View {
        ModelCatalogGroup(title: "通话与播报", footer: "等待超过半秒时轻响一次，关闭朗读后保持静音。") {
            VStack(spacing: 8) {
                HStack {
                    Text("播报语速")
                    Spacer()
                    Text(CallMenuOptions.rateTitle(speed)).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $speed, in: CallPlayback.speedRange, step: 0.05) {
                    Text("播报语速")
                } minimumValueLabel: { Text("慢") } maximumValueLabel: { Text("快") }
                .accessibilityValue(CallMenuOptions.rateTitle(speed))
                .accessibilityIdentifier("voice.rate")
            }.padding(16)
            ModelCatalogSeparator()
            Toggle("等待回复提示音", isOn: $waitingSound)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("voice.feedback")
        }
    }



    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}
