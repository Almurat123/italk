import SwiftUI

// IT-1225-CALL-MODELS (CloudAudio.swift). Store a single typed model/voice pair per route.
struct CallAudioMenus: View {
    @Environment(LocalModelCenter.self) private var models
    @Binding var selection: String
    let live: Bool
    private var catalog: [CloudAudioModel] { live ? CallCatalog.live : CallCatalog.readout }
    private var choice: CallCatalog.Selection? { CallCatalog.resolve(selection, in:catalog) }
    private var local: Bool { selection.isEmpty && !live }

    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            Menu {
                if !live {
                    Button { selection = "" } label: {
                        if local { Label("设备朗读", systemImage:"checkmark") } else { Text("设备朗读") }
                    }
                }
                ForEach(catalog) { item in
                    Button { selection = item.initial } label: {
                        if choice?.model.id == item.id { Label(item.title,systemImage:"checkmark") }
                        else { Text(item.title) }
                        Text(item.issue(models).map { item.vendor + " · " + $0 } ?? item.vendor)
                    }.disabled(item.issue(models) != nil)
                }
            } label: {
                row(live ? "实时模型" : "朗读模型", local ? "设备朗读" : choice?.model.title ?? "重新选择")
            }.accessibilityIdentifier(live ? "live.model" : "speech.model")
            if let choice {
                Divider()
                Menu {
                    Picker("音色", selection:$selection) {
                        ForEach(choice.model.voices) { tone in
                            Text(tone.name).tag(choice.model.id + "|" + tone.id)
                        }
                    }
                } label: { row("音色",choice.voice.name) }
                .accessibilityIdentifier(live ? "live.voice" : "speech.voice")
                Text(choice.model.issue(models) ?? choice.model.vendor + " · " + choice.model.id)
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom,10).textSelection(.enabled)
            } else if !local {
                Text("已保存的音色或模型不可用，请重新选择。").font(.footnote).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }

    private func row(_ title:String, _ value:String) -> some View {
        HStack(spacing:8) {
            Text(title).foregroundStyle(.primary).layoutPriority(1)
            Spacer(minLength:4)
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            Image(systemName:"chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
        }.frame(minHeight:48).contentShape(Rectangle())
    }
}

private struct SpeechAccess: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if app.grants.contains(.cloudAI) {
            Toggle("云端语音", isOn:Binding(
                get:{ app.grants.contains(.cloudVoice) },
                set:{ app.setGrant(.cloudVoice, allowed:$0) }
            ))
        }
        NavigationLink { PrivacySettingsView() } label: {
            Text(app.grants.contains(.cloudAI) ? "云端数据与权限" : "前往开启云端 AI 处理")
        }
    }
}

struct CloudReadoutSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(NeuralVoiceCenter.self) private var neural
    @Environment(LocalModelCenter.self) private var models
    @Binding var selection: String
    private var busy: Bool { app.voice.isActive || [.thinking,.listening,.speaking,.synthesizing,.finalizing].contains(app.session.phase) }
    private var previewing: Bool { neural.preview == .preparing(selection) || neural.preview == .playing(selection) }
    var body: some View {
        ModelCatalogGroup(title:"朗读与普通通话", footer:selection.isEmpty ?
            "添加服务商后，可为文字朗读和普通通话选用云端音色。实时通话单独选择。" :
            "仅发送要朗读的文字。试听会发送一句固定示例，按服务商规则计费。语速在本机调节。") {
            VStack(alignment:.leading,spacing:14) {
                CallAudioMenus(selection:$selection, live:false).disabled(busy)
                if !selection.isEmpty {
                    SpeechAccess()
                    if busy { Text("通话或回答结束后可切换音色。").font(.footnote).foregroundStyle(.secondary) }
                    Button {
                        if previewing { neural.stopPreview() } else { neural.playPreview(selection) }
                    } label: {
                        HStack {
                            if neural.preview == .preparing(selection) { ProgressView().controlSize(.small) }
                            Text(previewing ? "停止试听" : "试听当前音色")
                        }
                    }.buttonStyle(.bordered).disabled(busy || (!previewing && !neural.playbackReady))
                    if case .failed(let message) = neural.preview { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
                NavigationLink("API Key 与服务商") { DomesticProvidersView() }
            }.padding(.horizontal,16).padding(.bottom,16)
        }
        .onChange(of:selection) { _,_ in neural.stopPreview() }
        .onChange(of:models.audioRevision) { _,_ in neural.stopPreview() }
    }
}

struct LiveModelSettingsView: View {
    @AppStorage(CallCatalog.liveKey) private var selection = CallCatalog.defaultLive
    @Environment(AppModel.self) private var app
    @Environment(LocalModelCenter.self) private var models
    @State private var presenting = false
    private var ready: Bool {
        guard let choice = CallCatalog.resolve(selection, in:CallCatalog.live) else { return false }
        return choice.model.issue(models) == nil && models.speechConsent?(false) == true
    }
    var body: some View {
        List {
            Section {
                CallAudioMenus(selection:$selection, live:true)
            } footer: {
                Text("轻点视频按钮可选择 Live 模型和音色，开始视频后才会发送画面。需要使用工具时，长按视频按钮选择普通视频。")
            }
            Section {
                NavigationLink("API Key 与服务商") { DomesticProvidersView() }
                SpeechAccess()
            } footer: { Text("实时语音需要音频与个人数据权限。开启视频还需要相机、图像识别和健康工具数据共享权限。") }
            Section {
                Button("进入实时通话") { presenting = true }
                    .disabled(!ready || app.voice.isActive || [.listening,.speaking,.synthesizing,.thinking].contains(app.session.phase))
            }
        }.navigationTitle("实时语音与视频").navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented:$presenting) { NativeOmniLiveSheet() }
    }
}

struct VideoFrameSettingsView: View {
    @Environment(LocalModelCenter.self) private var center
    @State private var pending: String?
    @State private var query = ""
    var body: some View {
        List {
            Section {
                Button { center.chooseVideoCloud(nil) } label: {
                    HStack {
                        Text("跟随图片理解").foregroundStyle(.primary)
                        Spacer()
                        if center.videoCloudID == nil { Image(systemName:"checkmark") }
                    }
                }.disabled(center.videoSelectionBlocked)
                if let issue = center.videoCloudReadinessIssue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("普通视频通话按需分析当前帧。独立选择后，照片、电脑截图和实时通话的设置保持不变。")
            }
            Section("云端视频理解") {
                if center.visionCloudModels.isEmpty {
                    Text("请先添加支持图像输入的云端模型。").foregroundStyle(.secondary)
                }
                ForEach(center.visionCloudModels.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) },id:\.id) { item in
                    Button { pending = item.id } label: {
                        HStack {
                            VStack(alignment:.leading,spacing:3) {
                                Text(item.name).foregroundStyle(.primary)
                                Text(item.id).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if center.videoCloudID == item.id { Image(systemName:"checkmark") }
                        }
                    }.disabled(center.videoSelectionBlocked)
                }
            }
            Section {
                NavigationLink("API Key 与服务商") { DomesticProvidersView() }
                NavigationLink("云端数据与权限") { PrivacySettingsView() }
            }
        }.navigationTitle("视频理解").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,prompt:"搜索模型")
        .confirmationDialog("允许将通话画面发给所选模型？",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),
                            titleVisibility:.visible,presenting:pending) { id in
            Button("使用所选模型") { center.chooseVideoCloud(id) }
            Button("取消",role:.cancel) {}
        } message:{ id in Text("仅在普通视频通话中按需发送当前画面和问题给 \(id)。画面可能包含敏感信息，服务商可能收取费用。") }
    }
}
