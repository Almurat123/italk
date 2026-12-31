import SwiftUI
import PhotosUI
import AssistantCore
import AgentRuntime
import UIKit
import AVFoundation

/// Mutable scroll runtime flags that never drive `AssistantView.body` layout directly.
/// Keeping `zone`, `userScrolling`, and `followLatest` off `@State` prevents full-screen `AssistantView.body`
/// re-diffs whenever the user starts/stops a scroll gesture.
private final class ScrollZoneBox {
    var zone = 0
    var userScrolling = false
    var followLatest = true
    var atEnd = true
    var explicitBottom = false
}

/// Isolated observable flag for the floating scroll-to-bottom button so crossing the 80pt threshold
/// mid-scroll only updates that 40pt button instead of re-diffing the entire conversation view.
@MainActor @Observable private final class ScrollBottomState {
    var nearBottom = true
}

private struct ScrollToBottomButtonOverlay: View {
    let bottomState: ScrollBottomState
    let hasMessages: Bool
    let reduceMotion: Bool
    let action: () -> Void

    var body: some View {
        let visible = !bottomState.nearBottom && hasMessages
        ZStack {
            if visible {
                Button(action: action) {
                    Image(systemName: "arrow.down").frame(width: 40, height: 40)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .padding(12)
                .accessibilityLabel("回到最新消息")
                .accessibilityIdentifier("assistant.scrollLatest")
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: visible)
    }
}

/// Plain non-observable box for hit-test exclusion rects (`composerFrame`) so geometry updates
/// during sidebar drags or keyboard transitions never trigger `AssistantView.body` rebuilds.
private final class FrameBox {
    var frame = CGRect.zero
}

/// Resolve both destinations in the overlay's own layout pass. SwiftUI can still report
/// transient horizontal offsets for safeAreaBar anchors during the parent's animated offset;
/// the shared orb therefore uses the page's invariant horizontal center below.
enum OrbDestination: Hashable { case full, compact }

struct OrbDestinationPreference: PreferenceKey {
    static var defaultValue: [OrbDestination: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [OrbDestination: Anchor<CGRect>], nextValue: () -> [OrbDestination: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// The moving chat page owns a fixed horizontal viewport. Preserve the native top/bottom
/// safe-area effects, while preventing any chat content from drawing across the drawer seam.
private struct ConversationPageHorizontalClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: -max(rect.height, 300)))
    }
}

private struct CloudOrbOverlay: View {
    let anchors: [OrbDestination: Anchor<CGRect>]
    let isOrbMode: Bool
    let phase: VoicePhase
    let level: Double
    let speechBeat: Int
    let speechLevel: Double
    let emotion: VoiceEmotion
    let emphasis: Double
    let epoch: Date
    let performanceOverride: CharacterPerformance?
    let transition: Animation
    let reduceMotion: Bool
    let scroll: ChatScrollState?
    @State private var measuredTargets: [OrbDestination: CGRect] = [:]

    var body: some View {
        GeometryReader { geometry in
            let fallback = isOrbMode
                ? CGRect(x: geometry.size.width / 2 - 150, y: geometry.size.height * 0.42 - 150, width: 300, height: 300)
                : CGRect(x: geometry.size.width / 2 - 18, y: geometry.safeAreaInsets.top + 8, width: 36, height: 36)
            let destinationKey: OrbDestination = isOrbMode ? .full : .compact
            let measured = anchors.reduce(into: [OrbDestination: CGRect]()) { result, entry in
                let rect = geometry[entry.value]
                if rect.width > 0, rect.height > 0, rect.minY.isFinite { result[entry.key] = rect }
            }
            // Keep the last actual destination if the outgoing/returning
            // host has not yet published its anchor. Never animate through
            // an invented intermediate position during a mode switch.
            let otherKey: OrbDestination = isOrbMode ? .compact : .full
            let destination = measured[destinationKey] ?? measuredTargets[destinationKey]
                ?? measured[otherKey] ?? measuredTargets[otherKey] ?? fallback
            // Both header and voice destinations are horizontally centered squares. Never
            // animate a measured x from safeAreaBar: opening the 320pt drawer can briefly
            // subtract the entire drawer offset from that x, even in overlay-local space.
            // Using the vertical size also avoids fractional width noise during x transforms.
            let side = destination.height
            let target = CGRect(x: (geometry.size.width - side) / 2, y: destination.minY,
                                width: side, height: side)
            VoiceOrbView(phase: phase, level: level, speechBeat: speechBeat,
                         speechLevel: speechLevel, emotion: emotion, emphasis: emphasis, epoch: epoch,
                         performanceOverride: performanceOverride)
                .frame(width: target.width, height: target.height)
                .position(x: target.midX, y: target.midY)
                .animation(reduceMotion ? nil : transition, value: target)
                .modifier(HeaderDrop(scroll: isOrbMode ? nil : scroll))
                .onChange(of: measured, initial: true) { _, next in
                    var merged = measuredTargets
                    merged.merge(next, uniquingKeysWith: { _, newest in newest })
                    if merged != measuredTargets {
                        var transaction = Transaction(); transaction.disablesAnimations = true
                        withTransaction(transaction) { measuredTargets = merged }
                    }
                }
        }
        .clipShape(ConversationPageHorizontalClip())
    }
}

/// Keep the initial few rows measurable for exact first-turn anchoring. Virtualize history
/// early enough that a dozen rich answers do not keep all their views on screen.
private struct ChatStack<Content: View>: View {
    var lazy: Bool
    @ViewBuilder var content: Content
    var body: some View {
        if lazy { LazyVStack(alignment: .leading, spacing: 0) { content } }
        else { VStack(alignment: .leading, spacing: 0) { content } }
    }
}

/// A turn's layout is more than its parsed Markdown: the trace, terminal
/// action bar and viewport reservation can all change the scroll extent.
/// Publish them through the same gate as the generated block, rather than
/// letting a model completion resize the row under an active finger.
private struct ChatPresentedRow: View {
    struct Snapshot: Equatable {
        let row: ConversationRow
        let minimum: CGFloat
    }
    let input: Snapshot
    @Environment(\.chatLayoutCommitGate) private var gate
    @State private var owner = UUID()
    @State private var presented: Snapshot?

    var body: some View {
        let snapshot = presented ?? input
        snapshot.row.equatable()
            .padding(.top, 8).padding(.bottom, 24)
            .frame(minHeight: snapshot.minimum, alignment: .top)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            .onChange(of: input, initial: true) { _, next in
                let terminal = presented?.row.turn.state == .pending && next.row.turn.state != .pending
                let commit: @MainActor () -> Void = {
                    presented = next
                }
                if let gate { gate.publish(owner: owner, commit) } else { commit() }
            }
            .onDisappear { gate?.cancel(owner: owner); presented = nil }
    }
}

private struct NoHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Isolated observable motion state for the Reveal Sidebar so 120Hz drags and open/close springs
/// only re-evaluate `RevealSidebarStage` and never re-diff `AssistantView.body` or `conversationPage`.
@MainActor @Observable final class RevealSidebarMotion {
    var isOpen = false
    var mounted = false
    var dragStartOffset: CGFloat?
    var dragTranslation: CGFloat = 0
    @ObservationIgnored var drawerWidth: CGFloat = 320
    @ObservationIgnored var onDidClose: (() -> Void)?

    var isDragging: Bool { dragStartOffset != nil }

    func revealOffset(for width: CGFloat) -> CGFloat {
        if let start = dragStartOffset {
            let raw = start + dragTranslation
            if raw <= 0 { return 0 }
            if raw <= width { return raw }
            let over = raw - width
            return width + (over * 24) / (over + 24)
        }
        return isOpen ? width : 0
    }
    func progress(for width: CGFloat) -> CGFloat {
        min(1, max(0, revealOffset(for: width) / max(1, width)))
    }
}

/// Leaf GPU-only dimmer overlay over the stationary drawer so 120Hz drag updates never re-invoke `drawer()`.
private struct RevealSidebarDrawerDimmer: View {
    let motion: RevealSidebarMotion
    let drawerWidth: CGFloat
    let colorScheme: ColorScheme

    var body: some View {
        let progress = motion.progress(for: drawerWidth)
        Color.black
            .ignoresSafeArea(.container, edges: .vertical)
            .opacity((1 - progress) * (colorScheme == .dark ? 0.20 : 0.04))
            .allowsHitTesting(false)
    }
}

/// Leaf GPU-only sliding wrapper for the main page + scrim + 6pt edge shadow.
/// Reads `dragTranslation` ONLY here so neither `main` nor `drawer` is re-evaluated during 120Hz drags.
private struct RevealSidebarSlidingLayer<Main: View>: View {
    let motion: RevealSidebarMotion
    let drawerWidth: CGFloat
    let colorScheme: ColorScheme
    let onDismiss: () -> Void
    let main: Main

    var body: some View {
        let offset = motion.revealOffset(for: drawerWidth)
        let progress = motion.progress(for: drawerWidth)
        let isOpen = motion.isOpen
        let isDragging = motion.isDragging
        ZStack {
            main
                .allowsHitTesting(!isOpen && !isDragging)
                .accessibilityHidden(isOpen)

            // Pure GPU opacity scrim decoupled from Button press highlighting -> zero color jump on tap/close.
            Color.black
                .ignoresSafeArea(.container, edges: .vertical)
                .opacity(progress * (colorScheme == .dark ? 0.30 : 0.10))
                .allowsHitTesting(false)

            Button(action: onDismiss) {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea(.container, edges: .vertical)
            }
            .buttonStyle(NoHighlightButtonStyle())
            .allowsHitTesting(isOpen && !isDragging)
            .accessibilityLabel("收起侧边栏")
            .accessibilityIdentifier("history.dismiss")
            .accessibilityHidden(!isOpen)
        }
        .background { Color(.systemBackground).ignoresSafeArea(.container, edges: .vertical) }
        // Clip in page-local space BEFORE applying the sidebar offset. Keep the intentional
        // edge shadow outside the clip; neither glass controls nor scroll content may escape it.
        .clipShape(ConversationPageHorizontalClip())
        .overlay(alignment: .leading) {
            // Tight 6pt exponential edge shadow + razor-crisp 0.5pt hairline (zero diffuse grey smear).
            HStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: Color.black.opacity(colorScheme == .dark ? 0.08 : 0.012), location: 0.55),
                        .init(color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.045), location: 1.0),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 6)
                Rectangle()
                    .fill(Color(.separator).opacity(colorScheme == .dark ? 0.55 : 0.35))
                    .frame(width: 0.5)
            }
            .ignoresSafeArea(.container, edges: .vertical)
            .offset(x: -6)
            .opacity(progress)
            .allowsHitTesting(false)
        }
        .offset(x: offset)
        .zIndex(1)
    }
}

private struct RevealSidebarStage<Main: View, Drawer: View>: View {
    let motion: RevealSidebarMotion
    let drawerWidth: CGFloat
    let colorScheme: ColorScheme
    let onDismiss: () -> Void
    let main: Main
    let drawer: () -> Drawer

    var body: some View {
        let isOpen = motion.isOpen
        let isDragging = motion.isDragging
        ZStack(alignment: .leading) {
            if motion.mounted || isOpen {
                drawer()
                    .frame(width: drawerWidth)
                    .frame(maxHeight: .infinity)
                    .overlay {
                        RevealSidebarDrawerDimmer(motion: motion, drawerWidth: drawerWidth, colorScheme: colorScheme)
                    }
                    .allowsHitTesting(isOpen && !isDragging)
                    .accessibilityHidden(!isOpen)
            }

            RevealSidebarSlidingLayer(
                motion: motion,
                drawerWidth: drawerWidth,
                colorScheme: colorScheme,
                onDismiss: onDismiss,
                main: main
            )
        }
        .background { Color(.systemBackground).ignoresSafeArea() }
    }
}

/// What the conversation scroll position is allowed to cause. Equatable and coarse on purpose (see the observer in `chatScroll`).
private struct ChatScrollSnapshot: Equatable {
    var zone: Int
    var nearBottom: Bool
    var atEnd: Bool
    var contentHeight: CGFloat
    /// The offset is past the end of the content (blank screen). A lazy stack scrolled to an id before its rows were measured can land here.
    var beyondEnd = false
    var offset: CGFloat = 0
    var debug = ""
}

struct AssistantView: View {
    private enum Mode: String { case orb, chat }
    @Environment(AppModel.self) private var model
    @Environment(ConversationLibrary.self) private var library
    @Environment(RemoteDeviceCenter.self) private var galleryDevices: RemoteDeviceCenter?
    private var chatEdit: ImageEditHandler {
        ImageEditHandler(submit: { edit in
            GeneratedImageStore.shared.pendingEdit = edit
            let label = edit.hasMarkupStrokes ? "局部修改图片：\(edit.prompt)" : "修改图片：\(edit.prompt)"
            model.submit(label)
        }, canSubmit: !busy)
    }
    @Environment(LocalModelCenter.self) private var localModelCenter
    @Environment(NeuralVoiceCenter.self) private var liveVoiceCenter
    @AppStorage(NeuralVoiceCenter.speedKey) private var callSpeed = 1.0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("italk.conversation.mode") private var selectedMode = "orb"
    @Namespace private var motion
    @State private var orbEpoch = Date.now
    @State private var input = ""
    @State private var settings = false
    @State private var autoListenBeforeSettings = false
    @State private var sidebarMotion = RevealSidebarMotion()
    @State private var deferredFollowWhileSidebarOpen = false
    @State private var started = false
    @State private var dictation = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var attachments: [ImageAttachment] = []
    @State private var showPhotoPicker = false
    @State private var pendingAttachmentMenuAction = false
    @State private var showCamera = false
    @State private var sendCameraAfterDismiss = false
    @State private var showNativeOmni = false
    @State private var liveCameraEnabled = false
    @State private var liveCamera = LiveCameraBuffer()
    @State private var liveCameraRequest = UUID()
    @State private var liveCameraReady = false
    @State private var liveCameraFront = false
    @State private var liveCameraError: String?
    @State private var showSkills = false
    @State private var showRemote = false
    @State private var preparingPhotos = false
    @State private var photoTask: Task<Void, Never>?
    @State private var confirmImages = false
    @State private var pendingScrollTarget: UUID?
    @State private var scrollBottom = ScrollBottomState()
    @State private var scrollState = ChatScrollState()
    @State private var zoneBox = ScrollZoneBox()
    @State private var layoutCommitGate = ChatLayoutCommitGate()
    @State private var bottomRequest: Task<Void, Never>?
    @State private var micHoldStarted = 0.0
    @State private var micHoldFromField = false
    @State private var composerPressed = false
    /// Voice/microphone notices may show in the text composer only right after a hold-to-talk attempt or in the dictation bar.
    @State private var holdNoticeVisible = false
    @State private var followTask: Task<Void, Never>?
    @State private var selectedMessage: String?
    @State private var editingMessage = false
    @State private var openingConversation = false
    @State private var composerBox = FrameBox()
    @State private var expandedDraft = false
    @State private var availableHeight: CGFloat = 700
    @State private var recordingPress = false
    @State private var micHold = false
    @State private var micHoldDestination = HoldDestination.send
    @State private var recordingCancel = false
    @State private var recordingDestination = HoldDestination.send
    @State private var pendingDictation: HoldDestination?
    @State private var recordingEditFrame = CGRect.zero
    @State private var recordingCancelFrame = CGRect.zero
    @State private var characterPreview = false
    @State private var pendingConversationURLId: UUID?
    @FocusState private var focused: Bool
    @FocusState private var editorFocused: Bool
    @State private var compactTurnID: UUID?
    @State private var presentedVoiceToolTurn: UUID?
    private var mode: Mode { Mode(rawValue: selectedMode) ?? .orb }
    private var busy: Bool { [.preparing, .listening, .finalizing, .thinking, .synthesizing, .speaking].contains(model.sessionPhase) }
    private var canSend: Bool {
        !busy && !preparingPhotos && input.count <= 3000
            && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }
    private var transition: Animation { reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.48, bounce: 0.08) }
    private var sidebarSpring: Animation { reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.30, dampingFraction: 1.0) }
    private var sidebarPanEnabled: Bool {
        !liveCameraEnabled && !settings && !showPhotoPicker && !showSkills && !showRemote && !expandedDraft
            && !characterPreview
            && !recordingPress && !micHold
    }

    var body: some View {
        @Bindable var model = model
        navigation
            .preferredColorScheme(liveCameraEnabled ? .dark : nil)
            .modifier(ImageViewerHost(gallery: {
                ChatPhotoPage.pages(model.conversation, devices: galleryDevices, edit: chatEdit)
            }))
            .background(AppInteractionFeedback())
            .background(OutsideKeyboardDismissal(
                enabled: mode == .chat && !settings && !expandedDraft && !characterPreview,
                isSuppressed: { sidebarMotion.isOpen || sidebarMotion.isDragging },
                excluded: { composerBox.frame },
                dismiss: dismissKeyboard
            ))
            .background(RevealSidebarPanGesture(
                enabled: sidebarPanEnabled,
                isSuppressed: { ImageViewerPresenter.shared.viewing != nil || ImageViewerPresenter.shared.editing != nil },
                isOpen: { sidebarMotion.isOpen },
                excludedComposer: { mode == .chat ? composerBox.frame : .zero },
                onBegan: beginSidebarDrag,
                onChanged: updateSidebarDrag,
                onEnded: endSidebarDrag
            ))
            .sheet(isPresented: $settings, onDismiss: {
                if !autoListenBeforeSettings && model.archive.preferences.autoListen && mode == .orb && !model.voice.isActive && model.sessionPhase == .idle {
                    model.startListening()
                }
            }) { SettingsView() }
            .photosPicker(isPresented: $showPhotoPicker, selection: $photos, maxSelectionCount: 3, matching: .images)
            .sheet(isPresented: $showSkills) { NavigationStack { SkillsHubView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showSkills = false } } } } }
            .sheet(isPresented: $showRemote) { NavigationStack { RemoteDevicesView() } }
            .fullScreenCover(isPresented: $showCamera, onDismiss: {
                guard sendCameraAfterDismiss else { return }
                sendCameraAfterDismiss = false
                if canSend { requestSend() }
            }) {
                SmartCameraSheet(question: input, submitted: submitCameraImage)
            }
            .fullScreenCover(isPresented: $showNativeOmni) { NativeOmniLiveSheet(videoEntry: true) }
            .sheet(isPresented: $characterPreview) {
            }
            .sheet(isPresented: $expandedDraft, onDismiss: { focused = mode == .chat }) { draftEditor }


            .sheet(item: $model.actionDraft) { draft in ActionReviewView(draft: draft) }
            .sheet(item: $model.confirmation) { value in memoryConfirmation(value) }
            .confirmationDialog("发送这些图片？", isPresented: $confirmImages, titleVisibility: .visible) {
                Button("确认发送 \(attachments.count) 张图片") { send(approvedImages: true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("需要图片理解时，所选图片及问题会发送给已配置的云端视觉服务商，可能按用量计费。图片可能包含私人或健康信息。")
            }
            .onOpenURL(perform: handleOpenURL)
            .task { await initialLaunch() }
            .onChange(of: model.dictationDraft) { _, value in
                if let value {
                    let destination = pendingDictation ?? .edit
                    pendingDictation = nil
                    model.dictationDraft = nil
                    guard destination != .cancel else { return }
                    input = input.isEmpty ? value : input + " " + value
                    dictation = false
                    if destination == .send && !model.dictationNeedsReview { focused = false; requestSend() }
                    else { focused = mode == .chat && !sidebarMotion.isOpen }
                }
            }
            .onChange(of: photos) { _, items in preparePhotos(items) }
            .onChange(of: voiceToolTurn, initial: true) { _, turn in
                guard let turn, presentedVoiceToolTurn != turn else { return }
                presentedVoiceToolTurn = turn
                guard mode == .orb, !liveCameraEnabled, !settings, !sidebarMotion.isOpen else { return }
                switchMode(.chat, startAutomatically: false)
            }
            .onChange(of: model.sessionPhase) { _, phase in if phase == .listening { HoldTalkTrace.microphoneReady() } }
            .onChange(of: scenePhase) { _, phase in
                // Claude hook: leaving the foreground (or pulling down Notification Center) must not stop the voice session
                // or running answers; only a held dictation is dropped.
                if phase == .background || phase == .inactive {
                    if liveCameraEnabled || phase == .background { disableLiveCamera() }
                    focused = false; recordingPress = false; recordingCancel = false; micHold = false; model.sceneLeftForeground()
                    pendingDictation = nil
                }
            }
            .overlay {
                if scenePhase != .active {
                    Rectangle().fill(.background).overlay { Label("iTalk", systemImage: "lock").foregroundStyle(.secondary) }.ignoresSafeArea()
                }
            }
    }

    private var navigation: some View {
        NavigationStack {
            GeometryReader { geometry in
                let drawerWidth = min(320, max(240, geometry.size.width - 56))
                RevealSidebarStage(
                    motion: sidebarMotion,
                    drawerWidth: drawerWidth,
                    colorScheme: colorScheme,
                    onDismiss: closeSidebar,
                    main: conversationPage(bottomSafeArea: geometry.safeAreaInsets.bottom)
                ) {
                    ConversationSidebar(
                        close: closeSidebar,
                        newConversation: startNewConversation,
                        openSettings: showSettings,
                        selectConversation: openConversation
                    )
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    availableHeight = size.height
                    let measured = min(320, max(240, size.width - 56))
                    sidebarMotion.drawerWidth = measured
                }
                .toolbar(.hidden, for: .navigationBar)
            }
        }.tint(Color(red: 0.06, green: 0.48, blue: 0.94))
    }

    private func conversationPage(bottomSafeArea: CGFloat) -> some View {
        ZStack {
            if liveCameraEnabled && mode == .orb {
                videoScreen.transition(.opacity)
            } else {
                standardConversationPage(bottomSafeArea: bottomSafeArea).transition(.opacity)
            }
        }
        // Keep the same header and the same avatar renderer alive across all
        // three modes. Video is a conversation surface, not a pushed page.
        .safeAreaBar(edge: .top, spacing: 0) {
            conversationHeader
        }
        .overlayPreferenceValue(OrbDestinationPreference.self) { anchors in
            if !Self.hidesOrb {
                cloudPresentation(anchors: anchors).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private var conversationHeader: ConversationHeader {
        let flip: (() -> Void)? = liveCameraEnabled ? { self.flipLiveCamera() } : nil
        return ConversationHeader(openHistory: {
            if liveCameraEnabled { switchMode(.chat) }
            openSidebar()
        }, openSettings: showSettings, newConversation: startNewConversation,
            toggleVoice: { switchMode(mode == .chat ? .orb : .chat) },
            scroll: mode == .chat && !Self.headerStatic ? scrollState : nil,
            previewCharacter: { dismissKeyboard(); model.leaveVoiceForNavigation(); characterPreview = true },
            flipCamera: flip,
            canFlipCamera: liveCameraReady || liveCameraError != nil,
            cameraFacingFront: liveCameraFront)
    }

    private func standardConversationPage(bottomSafeArea: CGFloat) -> some View {
        return ZStack {
            chatScreen
                .opacity(mode == .chat ? 1 : 0)
                .allowsHitTesting(mode == .chat)
                .accessibilityHidden(mode != .chat)
            if mode == .orb { voiceScreen.transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Group {
                if mode == .orb { voiceControls }
                else { composer }
            }.transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 18)))
        }
        // Elevated above chat messages so the hold-to-talk color veil cleanly masks underlying text without boxing the transcript.
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                if displayedRecordingState != nil {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: Color(uiColor: .systemBackground).opacity(0.88), location: 0.34),
                            .init(color: Color(uiColor: .systemBackground).opacity(0.98), location: 0.62),
                            .init(color: Color(uiColor: .systemBackground), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: max(360, availableHeight * 0.54) + bottomSafeArea)
                    .offset(y: bottomSafeArea)
                    .transition(.opacity)
                }
                RecordingBackdrop(state: displayedRecordingState, level: backdropLevel)
                    .frame(height: max(360, availableHeight * 0.56) + bottomSafeArea)
                    .offset(y: bottomSafeArea)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: displayedRecordingState != nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .bottom) {
            if showsHoldOverlay {
                HoldRecordingOverlay(destination: recordingDestination, transcript: recordingTranscript,
                                     ready: model.sessionPhase == .listening, frameChanged: { target, frame in
                    if target == .edit { recordingEditFrame = frame } else { recordingCancelFrame = frame }
                }).transition(.opacity).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if let notice = model.speechNotice {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.slash.fill").font(.caption).foregroundStyle(.secondary)
                    Text(notice).font(.caption).foregroundStyle(.primary).lineLimit(2)
                    Button { model.speechNotice = nil } label: {
                        Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭语音提示")
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 56).padding(.horizontal, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(3.5))
                    if model.speechNotice == notice { withAnimation(.easeOut(duration: 0.2)) { model.speechNotice = nil } }
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.28), value: model.speechNotice)
    }

    private func cloudPresentation(anchors: [OrbDestination: Anchor<CGRect>]) -> some View {
        CloudOrbOverlay(
            anchors: anchors,
            isOrbMode: mode == .orb && !liveCameraEnabled,
            phase: model.sessionPhase,
            level: model.audioLevel,
            speechBeat: model.speechBeat,
            speechLevel: model.speechLevel,
            emotion: model.voiceEmotion,
            emphasis: model.speechEmphasis,
            epoch: orbEpoch,
            performanceOverride: voicePerformance,
            transition: transition,
            reduceMotion: reduceMotion,
            scroll: mode == .chat && !Self.headerStatic ? scrollState : nil
        )
    }

    private var voiceScreen: some View {
        GeometryReader { geometry in
            let pending = pendingCallStep
            // The surrounding safeAreaBar has already reserved the controls.
            let visible = geometry.size.height
            let orbSize = min(geometry.size.width * 0.73, 300, visible * (pending == nil ? 0.55 : 0.37))
            ScrollView {
                VStack(spacing: 24) {
                    Spacer(minLength: 20)
                    Color.clear
                        .frame(width: orbSize, height: orbSize)
                        .anchorPreference(key: OrbDestinationPreference.self, value: .bounds) { [.full: $0] }
                        .accessibilityElement(children: .ignore).accessibilityLabel("iTalk 语音球").accessibilityValue(model.sessionPhase.label)
                        .accessibilityIdentifier("assistant.orb")
                        .padding(.vertical, pending == nil ? 16 : 0)
                    VStack(spacing: 14) {
                        if let pending {
                            AgentStepRow(step: pending)
                        } else {
                            VStack(spacing: 4) {
                                let snapshot = voiceSnapshot
                                HStack(spacing: 9) {
                                    CallActivity(phase: snapshot.phase, level: snapshot.speechLevel).foregroundStyle(.tint)
                                    ActivityText(text: snapshot.title, active: snapshot.phase.showsProgress)
                                        .font(.title3.weight(.medium)).accessibilityIdentifier("assistant.state")
                                        .contentTransition(.opacity).animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: snapshot.title)
                                }
                                if let hint = snapshot.hint { Text(hint).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                        Menu { CallMenuOptions() } label: {
                            HStack(spacing: 5) {
                                Text("语速 \(CallMenuOptions.rateTitle(callSpeed))").monospacedDigit()
                                Image(systemName: "chevron.down").font(.caption2)
                            }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .tint(.secondary).accessibilityIdentifier("assistant.call.options")
                        if !model.session.answer.isEmpty {
                            Text(model.session.answer).font(.body).lineSpacing(4).multilineTextAlignment(.center).textSelection(.enabled)
                        } else if !model.session.transcript.isEmpty {
                            Text(model.session.transcript).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        } else if !voiceLive || voiceSnapshot.phase == .listening {
                            Text("想到什么，就说给我听。").font(.body).foregroundStyle(.secondary)
                        }
                        if let message = model.message {
                            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).accessibilityIdentifier("assistant.message")
                        }
                    }.padding(.horizontal, 30).frame(maxWidth: 540)
                    Spacer(minLength: 32)
                }.frame(minHeight: visible).frame(maxWidth: .infinity)
            }.scrollIndicators(.hidden).scrollEdgeEffectStyle(.soft, for: .vertical)
        }
    }

    /// The camera is the surface in video mode, not a card inside the voice screen.
    /// Only the native preview ignores safe areas; controls and captions stay inset.
    private var videoScreen: some View {
        let snapshot = voiceSnapshot
        // IT-1225-DUET (VideoDuet.swift). Use actual current-turn text, even if speech synthesis lags.
        let answering = snapshot.phase == .speaking || snapshot.phase == .synthesizing
            || (snapshot.phase == .thinking && !callSteps.contains { $0.state == .running })
        let caption = snapshot.live && answering && !model.session.answer.isEmpty
        let waitingForReply = snapshot.phase.showsProgress && !caption && liveCameraReady && liveCameraError == nil
            && VideoGuidance.shared.frozen == nil && model.message == nil
        return ZStack {
            Color.black.ignoresSafeArea()
            GuidedCamera(buffer: liveCamera, frame: VideoGuidance.shared.frozen, mirrored: liveCameraFront)
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 180)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 270)
            }.ignoresSafeArea().allowsHitTesting(false)
            if VideoGuidance.shared.frozen != nil {
                VStack {
                    Button("恢复实时画面", systemImage: "play.fill", action: resumeGuidedCamera)
                        .buttonStyle(.glass).accessibilityIdentifier("guide.resume")
                    Spacer()
                }.padding(.top, 64).zIndex(2)
            } else if !liveCameraReady || liveCameraError != nil {
                VStack(spacing: 12) {
                    if let liveCameraError {
                        Image(systemName: "video.slash").font(.system(size: 28))
                        Text(liveCameraError).font(.subheadline)
                    } else {
                        ProgressView().tint(.white)
                        Text("正在开启相机").font(.subheadline)
                    }
                }.foregroundStyle(.white)
            }
            VideoDuet(active: waitingForReply && snapshot.live && (snapshot.phase == .thinking || snapshot.phase == .synthesizing))
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    if !waitingForReply && !caption {
                        HStack(spacing: 8) {
                            CallActivity(phase: snapshot.phase, level: snapshot.speechLevel)
                            ActivityText(text: snapshot.title, active: snapshot.phase.showsProgress)
                                .font(.title3.weight(.medium))
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .contentTransition(.opacity)
                                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                                .accessibilityIdentifier("assistant.video.state")
                        }
                    }
                    // IT-1225-PULSE (RareAIComponents.swift). Keep the live action legible.
                    // Captions belong to playback or user input, never to a previous turn or a pending approval.
                    if let step = pendingCallStep {
                        ScrollView {
                            AgentStepRow(step: step).foregroundStyle(.primary)
                        }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 210)
                    } else if caption {
                        VideoDuetCaption(text: model.session.answer)
                            .id(model.session.generation)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let hint = snapshot.hint, !snapshot.phase.showsProgress {
                        Text(hint).font(.callout).foregroundStyle(.white.opacity(0.92)).lineLimit(3)
                    }
                    if let message = model.message { Text(message).font(.caption).lineLimit(2) }
                    if let status = model.videoSpeakerStatus {
                        Text(status).font(.caption).foregroundStyle(.white.opacity(0.9)).lineLimit(3)
                    }
                    if model.videoSpeakerReady {
                        Text("仅本人声纹匹配的音频进入识别 · 可能误判").font(.caption2).foregroundStyle(.white.opacity(0.84))
                    }
                    if localModelCenter.videoUsesCloud {
                        Text("云端视频理解 · 按需发送当前帧")
                            .font(.caption2).foregroundStyle(.white.opacity(0.84))
                    }
                    if waitingForReply {
                        VideoProgressText(title: snapshot.title)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 540)
                .padding(.horizontal, 22).padding(.bottom, 6)
                .frame(maxWidth: .infinity)
                .background {
                    // Fade into the existing camera vignette on both sides of the caption.
                    // Keep the legible region the height of the content at any text size.
                    let shade = Color.black.opacity(0.52)
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, shade], startPoint: .top, endPoint: .bottom)
                            .frame(height: 90)
                        shade
                        LinearGradient(colors: [shade, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 100)
                    }
                    .padding(.top, -90).padding(.bottom, -90).allowsHitTesting(false)
                }
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { voiceControls.environment(\.colorScheme, .dark) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // IT-1225-PRIVATE (VideoGuidance.swift). Stop capture and invalidate speculative captions while the marked frame is on screen.
        .onChange(of: VideoGuidance.shared.frozen?.id) { _, frozen in
            if frozen != nil, liveCameraEnabled { liveCamera.stop() }
        }
        .onChange(of: model.session.transcript) { _, text in
            // The listening transcript has passed the live speech/echo gate. Merely entering listening is not a new utterance.
            if model.sessionPhase == .listening, !MandarinCompletion.words(text).isEmpty { resumeGuidedCamera() }
        }
        .task(id: "\(liveCameraEnabled)-\(liveCameraFront)-\(VideoGuidance.shared.frozen != nil)-\(localModelCenter.usesCloud || model.sessionPhase == .listening)") {
            guard liveCameraEnabled, VideoGuidance.shared.frozen == nil,
                  (localModelCenter.usesCloud || model.sessionPhase == .listening) else { return }
            // Mixed mode keeps a caption alive across endpoint and playback; local text inference gets priority.
            // One idle preflight is enough until the user begins listening.
            var idlePreflightDone = false
            while !Task.isCancelled, liveCameraEnabled, (localModelCenter.usesCloud || model.sessionPhase == .listening) {
                // Never begin another speculative job while a committed turn is preparing.
                // As soon as the user opens the live camera, populate its
                // semantic cache even before they tap the microphone.
                if model.sessionPhase == .listening { idlePreflightDone = false }
                let mayStart = model.sessionPhase == .listening || (localModelCenter.usesCloud &&
                    ((!idlePreflightDone && (model.sessionPhase == .idle || model.sessionPhase == .preparing)) ||
                     (model.sessionPhase == .speaking && liveVoiceCenter.visualSpeculationSafe)))
                if mayStart || model.sessionPhase == .idle || model.sessionPhase == .preparing { await localModelCenter.warmLiveVision() }
                let partial = model.sessionPhase == .listening ? model.session.transcript : ""
                // During a carried/interrupted question, never occupy the GPU
                // with a new generic caption. Only a question-targeted job
                // can be useful before the imminent committed turn.
                let completeness = MandarinCompletion.assess(partial)
                let question = localModelCenter.usesCloud && model.liveVisionCanStartTargetedPrefetch && partial.count >= 4 && LiveVisualReusePolicy.asksAboutScene(partial)
                    && (completeness == .complete || completeness == .neutral) ? partial : nil
                if mayStart, !model.liveVisionMustYieldToSpeech, (partial.isEmpty || question != nil), (model.sessionPhase == .listening || (localModelCenter.usesCloud &&
                    (model.sessionPhase == .idle || model.sessionPhase == .preparing ||
                     (model.sessionPhase == .speaking && liveVoiceCenter.visualSpeculationSafe)))), localModelCenter.canPrefetchLiveVision, let candidate = liveCamera.semanticCandidate(question: question) {
                    if model.sessionPhase == .idle || model.sessionPhase == .preparing { idlePreflightDone = true }
                    defer { liveCamera.finishSemantic(candidate) }
                    do {
                        if let description = try await localModelCenter.prefetchLiveScene(candidate.data, question: candidate.question), !Task.isCancelled {
                            let status = liveCamera.publishSemantic(candidate, text: description)
                            RuntimeLogStore.shared.log(.info, category: "live-vision", "scene_cache_result", detail: "status=\(status) targeted=\(candidate.question != nil)")
                        } else { RuntimeLogStore.shared.log(.info, category: "live-vision", "scene_prefetch_skipped", detail: "reason=busy_or_cancelled") }
                    } catch {
                        RuntimeLogStore.shared.log(.info, category: "live-vision", "scene_prefetch_ended", detail: "cancelled=\(Task.isCancelled || error is CancellationError)")
                        if Task.isCancelled { return }
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .task(id: "\(liveCameraFront)-\(VideoGuidance.shared.frozen != nil)") {
            if VideoGuidance.shared.frozen != nil { return }
            let deadline = ProcessInfo.processInfo.systemUptime + 8
            while !Task.isCancelled && liveCameraEnabled {
                if let error = liveCamera.errorMessage { liveCameraError = error; liveCameraReady = false; return }
                if liveCamera.latest() != nil {
                    liveCameraReady = true; liveCameraError = nil
                } else if ProcessInfo.processInfo.systemUptime > deadline {
                    liveCameraReady = false; liveCameraError = "相机暂时没有画面"
                }
                try? await Task.sleep(for: .milliseconds(liveCameraReady ? 600 : 100))
            }
        }
    }

    private var isMediaModelMode: Bool {
        localModelCenter.usesImageModel || localModelCenter.usesVideoModel
    }

    private var showsMediaParameters: Bool {
        mode == .chat && isMediaModelMode && !voiceLive && !dictation && !showsHoldOverlay
            && !expandedDraft && !editingMessage
    }

    private var showsSuggestions: Bool {
        !isMediaModelMode && model.conversation.isEmpty && !openingConversation && input.isEmpty && attachments.isEmpty && !dictation && !recordingPress
            && !voiceLive
    }

    // IT-1224-TRACE (RareAIComponents.swift). Collapse only for the newly
    // submitted turn. Never obscure the next draft, attachments or editing tools.
    private var compactComposer: Bool {
        compactTurnID != nil && compactTurnID == model.conversation.last?.id && mode == .chat
            && !focused && input.isEmpty && attachments.isEmpty && !preparingPhotos
            && !expandedDraft && !editingMessage && !dictation && !showsHoldOverlay
    }

    private var showsActionCapsules: Bool {
        !isMediaModelMode && mode == .chat && !model.conversation.isEmpty && !voiceLive && !dictation && !showsHoldOverlay
            && input.isEmpty && attachments.isEmpty && !focused && !expandedDraft && !editingMessage
    }

    /// Skills and remote computers (real destinations) plus quick actions that make sense for the last finished answer.
    private var actionCapsules: [ActionCapsule] {
        var actions = [
            ActionCapsule(id: "skills", title: "技能", icon: "sparkles") { dismissKeyboard(); showSkills = true },
            ActionCapsule(id: "remote", title: "我的电脑", icon: "laptopcomputer.and.iphone") { dismissKeyboard(); showRemote = true },
        ]
        if let last = model.conversation.last, last.state == .complete, !last.answer.isEmpty {
            actions += [
                ActionCapsule(id: "summarize", title: "总结", icon: "text.alignleft", enabled: !busy) { model.submit("请用三句话总结以上内容。") },
                ActionCapsule(id: "continue", title: "继续", icon: "arrow.turn.down.right", enabled: !busy) { model.submit("请继续。") },
                ActionCapsule(id: "read", title: "朗读", icon: "speaker.wave.2", enabled: !busy) { model.readAloud(last.answer) },
            ]
        }
        return actions
    }

    private var chatScreen: some View {
        ZStack(alignment: .bottom) {
            // An inset, not an overlay: messages scroll above the row and are never covered by it.
            chatScroll.safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if mode == .chat, !isMediaModelMode, !voiceLive, let id = library.currentId, library.compactingContexts.contains(id) {
                        Label("正在压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left")
                            .font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                    }
                    if !compactComposer {
                        if showsMediaParameters {
                            MediaParameterCapsules(
                                attachmentCount: attachments.count,
                                busy: busy,
                                onPickPhoto: { dismissKeyboard(); showPhotoPicker = true }
                            )
                            .padding(.vertical, 4)
                            .transition(.opacity)
                        } else if showsActionCapsules {
                            ActionCapsules(actions: actionCapsules).padding(.vertical, 4).transition(.opacity)
                        } else if mode == .chat && !isMediaModelMode && !voiceLive && !dictation && !showsHoldOverlay
                                    && !expandedDraft && !editingMessage && !showsSuggestions {
                            HStack {
                                EffortCapsule()
                                ComputerPermissionCapsule()
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .transition(.opacity)
                        }
                    }
                }
            }
            // Starter prompts belong to the empty page, not to the composer bar: the bar stays one input row tall so its edge material is small.
            if showsSuggestions {
                SuggestionCapsules(suggestions: SuggestionEngine.suggestions(recent: library.conversations), icon: suggestionIcon, choose: chooseSuggestion)
                    .padding(.bottom, 4).transition(.opacity)
            }
        }
    }

    private var chatScroll: some View {
        GeometryReader { geometry in
            // Safe-area bars and keyboard avoidance already reduce this proposed height.
            let viewport = max(0, geometry.size.height)
            let turnMinimum = model.conversation.count == 1
                ? max(0, viewport - UIFont.preferredFont(forTextStyle: .caption2).lineHeight - 34) : viewport
            ScrollViewReader { proxy in
                ScrollView {
                    ChatStack(lazy: model.conversation.count > 6) {
                        if model.conversation.isEmpty {
                            if openingConversation { ProgressView().frame(maxWidth: .infinity, minHeight: viewport) }
                            else if input.isEmpty && attachments.isEmpty { HomeWordmark().frame(minHeight: viewport) }
                            else { Color.clear.frame(height: viewport) }
                        } else {
                            Text(model.conversation.first?.createdAt ?? .now, format: .dateTime.month().day())
                                .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 16)
                            ForEach(model.conversation) { turn in
                                ChatPresentedRow(input: .init(row: ConversationRow(turn: turn, canRead: !busy, edit: editMessage, read: model.readAloud, selectionChanged: messageSelection,
                                                trace: AgentPlatform.shared.traces[turn.id],   // Claude hook: reasoning + execution trace
                                                activeImageJob: GeneratedImageStore.shared.activeJobs[turn.id],
                                                generatedImages: GeneratedImageStore.shared.records(forTurn: turn.id),
                                                activeVideoJob: GeneratedVideoStore.shared.activeJobs[turn.id],
                                                generatedVideos: GeneratedVideoStore.shared.records(forTurn: turn.id),
                                                retry: busy || !turn.images.isEmpty || turn.question.isEmpty ? nil : { [question = turn.question] in model.submit(question) }),
                                                minimum: turn.id == model.conversation.last?.id && turn.state == .pending ? turnMinimum : 0))
                                    .id(turn.id)
                                    .environment(\.genUINamespace, library.currentId.map { "chat:\($0.uuidString):\(turn.id.uuidString)" } ?? "turn:\(turn.id.uuidString)")
                            }
                            ForEach(model.researchSources) { source in Link(source.title, destination: source.url).font(.caption).padding(.bottom, 8) }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                    }
                    // IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). Measure
                    // the actual reply column, including rotation and split view.
                    .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { width in
                        InterfacePreviewHost.columnWidth = width
                    }
                    .onChange(of: colorScheme, initial: true) { _, scheme in
                        InterfacePreviewHost.dark = scheme == .dark
                    }
                    .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .defaultScrollAnchor(.top, for: .initialOffset)
                .defaultScrollAnchor(.top, for: .alignment)
                .environment(\.chatLayoutCommitGate, layoutCommitGate)
                // Generated interfaces may post a message back into this conversation (never while an answer is running).
                .environment(\.genUIHandler, GenUIHandler(send: { text, _ in model.submitGeneratedUI(text) }, canSend: model.canSubmitGeneratedUI))
                .environment(\.imageEditHandler, chatEdit)
                .scrollDismissesKeyboard(.interactively).scrollEdgeEffectStyle(.soft, for: .vertical)
                .accessibilityIdentifier("assistant.messages")
                // One observer for everything the scroll position drives. The snapshot only changes when a threshold is crossed or the
                // content grows, so nothing is written (and no view is re-evaluated) on ordinary scroll frames.
                .onScrollGeometryChange(for: ChatScrollSnapshot.self) { scroll in
                    let y = scroll.contentOffset.y + scroll.contentInsets.top
                    let zone = y < 10 ? 0 : y > 28 ? 2 : 1
                    let distanceToEnd = scroll.contentSize.height - (scroll.contentOffset.y + scroll.containerSize.height + scroll.contentInsets.bottom)
                    var snapshot = ChatScrollSnapshot(zone: zone,
                        nearBottom: distanceToEnd <= 80,
                        atEnd: distanceToEnd <= 20,
                        contentHeight: scroll.contentSize.height,
                        beyondEnd: scroll.contentOffset.y > max(scroll.contentSize.height + scroll.contentInsets.bottom - scroll.containerSize.height,
                                                                -scroll.contentInsets.top) + 24)
                    return snapshot
                } action: { before, after in
                    zoneBox.zone = after.zone
                    zoneBox.atEnd = after.atEnd
                    syncHeaderCollapse()
                    if scrollBottom.nearBottom != after.nearBottom {
                        scrollBottom.nearBottom = after.nearBottom
                    }
                    // One scroll owner. Native scrolling clamps a shrinking
                    // document; the app only follows when the user opted in.
                    if after.contentHeight > before.contentHeight + 0.5 ||
                        (after.beyondEnd && after.contentHeight < before.contentHeight - 0.5) { scheduleFollow(proxy) }
                }
                .onAppear { Task { @MainActor in try? await Task.sleep(for: .milliseconds(250)); syncHeaderCollapse() } }
                .onScrollPhaseChange { _, phase in
                    if phase == .idle { syncHeaderCollapse() }
                    let wasUserScrolling = zoneBox.userScrolling
                    zoneBox.userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                    if phase == .tracking || phase == .interacting {
                        // A new real finger gesture may cancel an explicit jump.
                        if zoneBox.explicitBottom {
                            zoneBox.explicitBottom = false
                            bottomRequest?.cancel(); bottomRequest = nil
                        }
                    }
                    if zoneBox.userScrolling && !zoneBox.explicitBottom {
                        zoneBox.followLatest = false
                        followTask?.cancel(); followTask = nil
                    }
                    if phase == .idle, wasUserScrolling, selectedMessage == nil, !zoneBox.explicitBottom { zoneBox.followLatest = zoneBox.atEnd }
                    layoutCommitGate.setScrolling(zoneBox.userScrolling && !zoneBox.explicitBottom)
                }
                .onChange(of: model.conversation.last?.id, initial: true) { previous, id in
                    if previous != id && model.conversation.last?.state == .pending && !focused && input.isEmpty {
                        compactTurnID = id
                    }
                    followTask?.cancel(); followTask = nil; selectedMessage = nil
                    zoneBox.followLatest = true
                    guard let id, !sidebarMotion.isOpen else { pendingScrollTarget = id; return }
                    // The first turn is already at the top below its date; scrolling would lift it a second time.
                    guard model.conversation.count > 1 else { pendingScrollTarget = nil; return }
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(id, anchor: .top) }
                    pendingScrollTarget = nil
                }
                .onChange(of: viewport) { _, _ in scheduleFollow(proxy) }
                .onAppear {
                    sidebarMotion.onDidClose = {
                        if let id = pendingScrollTarget {
                            var transaction = Transaction(); transaction.disablesAnimations = true
                            withTransaction(transaction) { proxy.scrollTo(id, anchor: .top) }
                            pendingScrollTarget = nil
                            deferredFollowWhileSidebarOpen = false
                        } else if deferredFollowWhileSidebarOpen {
                            deferredFollowWhileSidebarOpen = false
                            scheduleFollow(proxy)
                        }
                    }
                }
                .onDisappear {
                    followTask?.cancel(); followTask = nil
                    bottomRequest?.cancel(); bottomRequest = nil; zoneBox.explicitBottom = false
                    zoneBox.userScrolling = false
                    sidebarMotion.onDidClose = nil; layoutCommitGate.reset()
                }
                .overlay(alignment: .bottomTrailing) {
                    // Isolated leaf observer: crossing 80pt from the bottom never re-diffs `AssistantView.body`.
                    ScrollToBottomButtonOverlay(
                        bottomState: scrollBottom,
                        hasMessages: !model.conversation.isEmpty,
                        reduceMotion: reduceMotion
                    ) {
                        jumpToLatest(proxy)
                    }
                }
            }
        }
    }

    private static let headerStatic = false
    private static let hidesOrb = false

    /// The header state follows the scroll zone (title and avatar drop). Idempotent, and called on every scroll change, when a scroll ends and
    /// shortly after the scroll view appears, so a freshly created, already scrolled view can never leave the title in the wrong state.
    private func syncHeaderCollapse() {
        let desired: Bool?
        switch zoneBox.zone { case 2: desired = !model.conversation.isEmpty; case 0: desired = false; default: desired = nil }
        if let desired, scrollState.collapsed != desired { scrollState.collapsed = desired }
    }

    private func chooseSuggestion(_ suggestion: PromptSuggestion) {
        switch suggestion.action {
        case .send(let text): editingMessage = false; model.submit(text)
        case .openConversation(let id): openConversation(id)
        }
    }
    private func submitCameraImage(_ image: ImageAttachment, question: String) {
        // A selection is its own attachment, not an implicit copy of the full page.
        // Preserve existing draft attachments and the normal image consent gate.
        guard attachments.count < 3 else { model.message = "每条消息最多添加 3 张图片。"; return }
        attachments.append(image)
        input = question
        sendCameraAfterDismiss = true
    }
    private func suggestionIcon(_ suggestion: PromptSuggestion) -> String {
        switch suggestion.kind {
        case .unfinishedTask: "arrow.trianglehead.clockwise"
        case .continueConversation: "bubble.left.and.bubble.right"
        case .timeOfDay: "sun.horizon"
        case .starter:
            suggestion.title.contains("消息") ? "square.and.pencil" : suggestion.title.contains("饭") ? "fork.knife" : "lightbulb"
        }
    }

    private func jumpToLatest(_ proxy: ScrollViewProxy) {
        selectedMessage = nil
        followTask?.cancel(); followTask = nil
        bottomRequest?.cancel()
        pendingScrollTarget = nil
        zoneBox.explicitBottom = true
        zoneBox.followLatest = true
        layoutCommitGate.setScrolling(false)
        AppFeedback.light()
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { proxy.scrollTo("bottom", anchor: .bottom) }
        // Layout commits and native insets can settle one frame later.
        // A bounded correction is only made when still away from the edge.
        bottomRequest = Task { @MainActor in
            defer { if !Task.isCancelled { bottomRequest = nil; zoneBox.explicitBottom = false } }
            for _ in 0..<4 {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard zoneBox.explicitBottom, !Task.isCancelled else { return }
                if zoneBox.atEnd { break }
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            zoneBox.followLatest = true
        }
    }

    private func scheduleFollow(_ proxy: ScrollViewProxy) {
        guard ImageViewerPresenter.shared.viewing == nil else { return }
        if sidebarMotion.isOpen {
            if zoneBox.followLatest { deferredFollowWhileSidebarOpen = true }
            return
        }
        guard zoneBox.followLatest, !zoneBox.explicitBottom, !zoneBox.userScrolling, !sidebarMotion.isDragging,
              selectedMessage == nil, pendingScrollTarget == nil, followTask == nil else { return }
        followTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            defer { followTask = nil }
            guard !Task.isCancelled, ImageViewerPresenter.shared.viewing == nil, zoneBox.followLatest, !zoneBox.explicitBottom, !zoneBox.userScrolling,
                  !sidebarMotion.isOpen, !sidebarMotion.isDragging, selectedMessage == nil, pendingScrollTarget == nil else { return }
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }
    private func messageSelection(_ id: String, _ selected: Bool) {
        if selected { if selectedMessage != id { selectedMessage = id }; zoneBox.followLatest = false }
        else if selectedMessage == id { selectedMessage = nil }
    }
    private func editMessage(_ text: String, _ images: [ImageAttachment]) {
        input = text; attachments = images; dictation = false; editingMessage = true
        selectedMessage = nil; focused = true
    }
    private func openConversation(_ id: UUID) {
        model.leaveVoiceForNavigation(); dismissKeyboard(); openingConversation = true; closeSidebar(); switchMode(.chat)
        Task { await model.openConversation(id); openingConversation = false }
    }

    private func dismissOverlaysForDeepLink() {
        settings = false
        showPhotoPicker = false
        showSkills = false
        showRemote = false
        expandedDraft = false
        characterPreview = false
        closeSidebar()
    }

    private func handleOpenURL(_ url: URL) {
        guard url.scheme == "italk" else { return }
        switch url.host {
        case "shortcut-bridge":
            SystemShortcutBridge.shared.receive(url)
        case "voice" where url.path == "/start":
            dismissOverlaysForDeepLink()
            switchMode(.orb, startAutomatically: false)
            model.startListening()
        case "conversation":
            let rawId = url.pathComponents.dropFirst().first ?? ""
            guard let id = UUID(uuidString: rawId) else {
                dismissOverlaysForDeepLink()
                return
            }
            openDeepLinkedConversation(id)
        case "open":
            dismissOverlaysForDeepLink()
            if !model.voice.isActive, !model.conversation.isEmpty {
                switchMode(.chat)
            }
        default:
            break
        }
    }

    private func openDeepLinkedConversation(_ id: UUID) {
        dismissOverlaysForDeepLink()
        if library.currentId == id {
            if !model.voice.isActive { switchMode(.chat) }
            return
        }
        pendingConversationURLId = id
        Task { @MainActor in
            for _ in 0..<40 {
                let backendReady = model.conversationBackend != nil
                let storeReady = !model.grants.contains(.history) || library.historyEnabled
                if backendReady && storeReady { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard pendingConversationURLId == id else { return }
            pendingConversationURLId = nil
            if library.currentId == id {
                if !model.voice.isActive { switchMode(.chat) }
                return
            }
            openConversation(id)
        }
    }

    private var voiceControls: some View {
        HStack(spacing: 28) {
            Button { switchMode(.chat) } label: { Image(systemName: "text.bubble").font(.system(size: 21)).frame(width: 48, height: 48) }
                .buttonStyle(.glass).buttonBorderShape(.circle).tint(.primary).accessibilityLabel("文本聊天").accessibilityIdentifier("assistant.keyboard")
            Button { model.toggleVoice() } label: {
                Image(systemName: voiceControlIcon).font(.system(size: 24)).frame(width: 64, height: 64)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.circle)
            .matchedGeometryEffect(id: "microphoneControl", in: motion, properties: .position)
            .accessibilityLabel(voiceControlLabel).accessibilityIdentifier("assistant.voice")
            Button(action: openVideoCall) {
                Image(systemName: liveCameraEnabled ? "video.fill" : "video").font(.system(size: 21)).frame(width: 48, height: 48)
            }.buttonStyle(.glass).buttonBorderShape(.circle)
                .tint(liveCameraEnabled ? .blue : .primary).accessibilityLabel(liveCameraEnabled ? "关闭视频" : "开启视频")
                .accessibilityIdentifier("assistant.video")
                .contextMenu {
                    Button("实时视频 · 选择模型", systemImage: "waveform", action: presentLiveCall)
                    if !liveCameraEnabled {
                        Button("普通视频 · 可用工具", systemImage: "video", action: toggleLiveCamera)
                    }
                }
        }.padding(.top, 12).padding(.bottom, 18).frame(maxWidth: .infinity)
    }

    /// Session states the coarse phase cannot express (paused, interrupted, end-of-turn check, error) act through the character.
    private var voicePerformance: CharacterPerformance? {
        switch model.voice.state {
        case .paused: .drowsy
        case .interrupted: .puzzled
        case .detectingEndOfTurn: .attentive
        case .error: .blocked
        default: nil
        }
    }

    /// What the voice session is doing, in words, taken from the coordinator state (never inferred from the orb).
    private var callSteps: [AgentStep] {
        guard model.voice.isActive, model.sessionPhase == .thinking else { return [] }
        return AgentPlatform.shared.traces[model.session.generation]?.steps ?? []
    }
    private var pendingCallStep: AgentStep? {
        return callSteps.last { $0.state == .awaitingApproval } ?? callSteps.last { $0.state == .needsPermission }
    }

    private var voiceStatus: (title: String, hint: String?) {
        if model.voice.isActive {
            if let step = pendingCallStep {
                return (step.state == .awaitingApproval ? "等待确认" : "需要权限", nil)
            }
            if model.sessionPhase == .confirming { return ("等待确认", nil) }
            let id = model.session.generation
            let tool = callSteps.last { $0.state == .running }
            if let title = model.sessionPhase.progressTitle(
                tool: tool?.kind == .web ? "联网搜索" : tool?.runtimeTitle,
                inspectingFrame: model.inspectingFrameTurn == id, hasText: !model.session.answer.isEmpty,
                synthesizing: model.synthesisStartedTurn == id
            ) { return (title, nil) }
        }
        if model.recognizerPreparing { return ("正在准备语音识别…", "可以先开始说话") }
        switch model.voice.state {
        case .idle: return ("轻点麦克风开始", nil)
        case .listening: return ("在听", nil)
        case .detectingEndOfTurn: return ("在听", "好像说完了…")
        case .processing: return (VoicePhase.thinking.label, nil)
        case .speaking: return (VoicePhase.speaking.label, liveCameraEnabled && model.videoManualInterruption ? "仅点按停止可打断" : "直接说话可以打断")
        case .paused(let reason):
            switch reason {
            case .noSpeech: return ("已暂停", "太久没听到声音 · 轻点继续")
            case .background: return ("已暂停", "切回 iTalk 后轻点继续")
            case .user: return ("已暂停", "轻点继续")
            case .routeChange: return ("已暂停", "音频设备变了 · 轻点继续")
            }
        case .interrupted: return ("被打断", "来电或其他 App 占用了声音 · 轻点继续")
        case .error(let why): return ("出错了", why)
        }
    }

    // Claude hook: the model decides what the central control does (VoiceControlAction); the view only renders it.
    private var voiceControlIcon: String {
        switch model.voiceControlAction { case .start: "mic.fill"; case .submit: "arrow.up"; case .pause: "pause.fill"; case .stop: "stop.fill" }
    }
    private var voiceControlLabel: String {
        switch model.voiceControlAction { case .start: "开始说话"; case .submit: "说完了"; case .pause: "暂停"; case .stop: "停止" }
    }

    /// What the voice UI reads. Production values come from the model; the simulator-only preview can override them because the
    /// simulator has no audio input (see DebugVoicePreview.swift).
    private struct VoiceSnapshot {
        var live: Bool
        var phase: VoicePhase
        var title: String
        var hint: String?
        var micLevel: Double
        var speechLevel: Double
    }
    private var voiceSnapshot: VoiceSnapshot {
        let status = voiceStatus
        let transcript = model.sessionPhase == .listening ? model.session.transcript : ""
        return VoiceSnapshot(live: model.voice.isActive, phase: pendingCallStep == nil ? model.sessionPhase : .confirming, title: status.title,
                             hint: transcript.isEmpty ? status.hint : String(transcript.suffix(40)),
                             micLevel: model.audioLevel, speechLevel: model.speechLevel)
    }
    private var voiceLive: Bool {
        return model.voice.isActive
    }
    // IT-1225-FLOW (RareAIComponents.swift). Follow actual calls on the live
    // generation once. Reading a skill, a previous trace, or rendering a token
    // cannot change surfaces. A manual return takes precedence for this turn.
    private var voiceToolTurn: UUID? {
        guard voiceLive, !dictation else { return nil }
        let turn = model.session.generation
        guard let trace = AgentPlatform.shared.traces[turn], trace.isActive,
              trace.steps.contains(where: { $0.kind != .skill && $0.state != .cancelled }) else { return nil }
        return turn
    }

    private var voiceBarLive: Bool { voiceLive && !dictation && mode == .chat }
    private func endVoice() {
        model.endVoiceSession()
    }

    /// While a voice session runs the transcript is visible with a compact control in place of the text composer.
    private var composer: some View {
        Group {
            if voiceBarLive {
                let snapshot = voiceSnapshot
                VoiceSessionBar(phase: snapshot.phase, title: snapshot.title, hint: snapshot.hint,
                    micLevel: snapshot.micLevel, speechLevel: snapshot.speechLevel,
                    returnToVoice: { switchMode(.orb) },
                    typeInstead: {
                        endVoice()
                        Task { @MainActor in try? await Task.sleep(for: .milliseconds(220)); focused = true }
                    },
                    end: { endVoice() })
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
            } else {
                textComposer.transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            }
        }.animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.06), value: voiceBarLive)
    }

    private var textComposer: some View {
        VStack(spacing: 8) {
            if editingMessage {
                HStack {
                    Text("编辑消息副本").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { input = ""; attachments = []; editingMessage = false }.font(.caption)
                }.padding(.horizontal, 8)
            }
            if !attachments.isEmpty { attachmentStrip }
            if preparingPhotos { ProgressView("正在准备图片").font(.caption) }
            if input.count > 180 || input.filter({ $0 == "\n" }).count > 3 {
                HStack {
                    Button("展开编辑", systemImage: "arrow.up.left.and.arrow.down.right") { dismissKeyboard(); expandedDraft = true }
                        .font(.caption).accessibilityIdentifier("composer.expand")
                    Spacer()
                    Text("\(input.count)/3000").font(.caption2.monospacedDigit()).foregroundStyle(input.count > 3000 ? Color.red : Color.secondary)
                }.padding(.horizontal, 58)
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    // Match the native reasoning-effort control: the system owns expansion and dismissal.
                    Menu {
                        Button { presentAttachmentPicker(camera: true) } label: {
                            Label("相机", systemImage: "camera.fill")
                        }
                        .disabled(!SmartCameraSheet.isAvailable || attachments.count >= 3 || preparingPhotos)
                        .accessibilityIdentifier("attachment.camera")
                        Button { presentAttachmentPicker(camera: false) } label: {
                            Label("照片", systemImage: "photo.on.rectangle")
                        }
                        .disabled(preparingPhotos)
                        .accessibilityIdentifier("attachment.photos")
                        if compactComposer {
                            Button("显示快捷工具", systemImage: "slider.horizontal.3") { compactTurnID = nil }
                                .accessibilityIdentifier("composer.showTools")
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 20)).frame(width: 44, height: 48).contentShape(Rectangle())
                    }
                    .menuOrder(.fixed)
                    .buttonStyle(.plain).glassEffect(recordingPress ? .identity : .regular.interactive(), in: .circle).tint(.primary)
                    .menuActionDismissBehavior(.enabled)
                    .accessibilityLabel("添加").accessibilityIdentifier("assistant.attach")
                    .allowsHitTesting(!recordingPress).disabled(recordingPress || preparingPhotos || showPhotoPicker || showCamera || pendingAttachmentMenuAction).accessibilityHidden(recordingPress)
                    if dictation {
                        HoldToTalkButton(phase: model.sessionPhase, level: model.audioLevel,
                            showsControl: !recordingPress,
                            editZone: recordingEditFrame, cancelZone: recordingCancelFrame,
                            onStart: startHeldDictation,
                            onRelease: finishHeldDictation, onCancel: { pendingDictation = nil; model.cancel() },
                            onInteraction: { pressed, destination in
                                recordingPress = pressed; recordingDestination = destination; recordingCancel = destination == .cancel
                            })
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                        Button {
                            model.cancel(); pendingDictation = nil; recordingPress = false
                            withAnimation(transition) { dictation = false }; focused = true
                        } label: { Image(systemName: "keyboard").font(.system(size: 20)).frame(width: 44, height: 48) }
                        .buttonStyle(.plain).glassEffect(recordingPress ? .identity : .regular.interactive(), in: .circle).tint(.primary)
                        .accessibilityLabel("键盘输入").accessibilityIdentifier("composer.keyboard")
                        .allowsHitTesting(!recordingPress).disabled(recordingPress).accessibilityHidden(recordingPress)
                    } else { textInput }
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
        .opacity(showsHoldOverlay ? 0 : 1).accessibilityHidden(showsHoldOverlay)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showsHoldOverlay)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            composerBox.frame = $0
        }
    }

    private var composerPlaceholder: String {
        if compactComposer { return "继续提问…" }
        guard let report = lastContextReport else { return "发消息给 iTalk" }
        return "上下文已用 \(report.exact ? "" : "约 ")\(report.promptTokens.formatted()) / \(report.window.formatted())"
    }

    private var textInput: some View {
        HStack(alignment: .bottom, spacing: 0) {
            TextField("发消息给 iTalk", text: $input, prompt: Text(composerPlaceholder).font(.footnote), axis: .vertical)
                .lineLimit(1...(dynamicTypeSize.isAccessibilitySize || availableHeight < 500 ? 4 : 8))
                .focused($focused).padding(.leading, 16)
                .onChange(of: focused) { _, active in if active { compactTurnID = nil } }
                .padding(.vertical, 13).accessibilityIdentifier("assistant.input")
                // An unfocused, empty field is also a press-to-talk surface: tap focuses it, a hold records. Once it has focus or text
                // the overlay is gone, so cursor placement, selection and the edit menu are the system's.
                .overlay {
                    if !focused && input.isEmpty {
                        Color.clear.contentShape(Rectangle())
                            .modifier(PressToTalk(pressed: $composerPressed, delay: 0.22, onTap: { focused = true },
                                                  onHold: { beginMicHold(fromField: true) }, onDrag: updateMicHold, onEnd: finishMicHold))
                            .accessibilityHidden(true)
                    }
                }
            // Tap switches to hold-to-talk; pressing and holding records right here (release sends, slide up to edit or cancel).
            // Only this icon owns the gesture, so typing and cursor placement in the field are never affected.
            ComposerMicButton(onTap: {
                dismissKeyboard()
                withAnimation(transition) { dictation = true }
                DispatchQueue.main.async { model.warmDictation() }
            }, onHold: { beginMicHold(fromField: false) }, onDrag: updateMicHold, onEnd: finishMicHold)
                .matchedGeometryEffect(id: "microphoneControl", in: motion, properties: .position)
            if model.sessionPhase == .thinking || model.sessionPhase == .synthesizing || model.sessionPhase == .speaking {
                Button { model.cancel() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 34, height: 34).background(.tint, in: Circle()).frame(width: 48, height: 48)
                }.buttonStyle(.plain).accessibilityLabel(model.readingMessage ? "停止朗读" : "停止回答")
                    .accessibilityIdentifier("assistant.stopResponse")
            } else if !compactComposer {
                Button {
                    requestSend()
                } label: {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold)).foregroundStyle(canSend ? Color.white : .secondary)
                        .frame(width: 34, height: 34).background(canSend ? Color.accentColor : Color.secondary.opacity(0.12), in: Circle()).frame(width: 48, height: 48)
                }.buttonStyle(.plain).accessibilityLabel("发送").accessibilityIdentifier("assistant.send")
                    .disabled(!canSend)
            }
        }.glassEffect(.regular, in: .rect(cornerRadius: 27))
            .scaleEffect(composerPressed ? 0.985 : 1).animation(.snappy(duration: 0.12), value: composerPressed)
    }

    private var lastContextReport: ContextReport? {
        guard let id = library.currentId else { return nil }
        return AgentPlatform.shared.lastContextReport[id]
    }

    private var draftEditor: some View {
        NavigationStack {
            TextEditor(text: $input).font(.body).focused($editorFocused).padding(12)
                .accessibilityIdentifier("draft.editor")
                .scrollDismissesKeyboard(.interactively).scrollEdgeEffectStyle(.soft, for: .vertical)
                .navigationTitle("编辑消息").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { expandedDraft = false }.accessibilityIdentifier("draft.done")
                    }
                    ToolbarItem(placement: .bottomBar) {
                        Text("\(input.count)/3000").font(.caption.monospacedDigit()).foregroundStyle(input.count > 3000 ? Color.red : Color.secondary)
                    }
                }.task { editorFocused = true }
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(attachments) { image in
                    AttachmentImage(attachment: image).frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                if let index = attachments.firstIndex(where: { $0.id == image.id }) {
                                    attachments.remove(at: index); if photos.indices.contains(index) { photos.remove(at: index) }
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.7)).frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).offset(x: 10, y: -10).accessibilityLabel("移除图片")
                        }
                }
            }.padding(.horizontal, 8).padding(.vertical, 8)
        }.scrollIndicators(.hidden).transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func switchMode(_ value: Mode, startAutomatically: Bool = true) {
        guard value != mode else { return }
        dismissKeyboard()
        recordingPress = false; recordingCancel = false
        pendingDictation = nil
        // A live voice session is part of the same conversation: moving to the transcript keeps it running (the composer becomes the
        // compact VoiceSessionBar) and moving back reveals the same session. Only an idle capture is wound down here.
        if !(voiceLive && !dictation) {
            if model.sessionPhase == .listening { if dictation { model.cancel() } else { model.finishListening() } }
            if model.sessionPhase == .preparing { model.cancel() }
        }
        if value == .chat, let message = model.message, ["麦克风", "音频", "耳机", "语音"].contains(where: { message.contains($0) }) { model.message = nil }
        withAnimation(transition) {
            if value == .chat { disableLiveCamera(animated: false) }
            selectedMode = value.rawValue
            dictation = false
        }
        if value == .orb && startAutomatically && model.archive.preferences.autoListen && !model.voice.isActive && [.idle, .failed, .interrupted].contains(model.sessionPhase) {
            model.startListening()
        }
    }
    private func presentLiveCall() {
        endVoice()
        disableLiveCamera()
        showNativeOmni = true
    }
    private func openVideoCall() {
        if liveCameraEnabled { toggleLiveCamera(); return }
        let explicit = UserDefaults.standard.string(forKey: CallCatalog.liveKey) != nil
        let configured = CallCatalog.live.contains { $0.issue(localModelCenter) == nil }
        if explicit || configured { presentLiveCall() }
        else { toggleLiveCamera() }
    }
    private func toggleLiveCamera() {
        if liveCameraEnabled { disableLiveCamera(); return }
        guard !isMediaModelMode else { model.message = "请先选择聊天模型。"; return }
        guard AgentPlatform.shared.settings.isOn(.camera), AgentPlatform.shared.settings.isOn(.vision) else {
            model.message = "请先在设置的系统权限中开启相机和图像识别。"; return
        }
        if localModelCenter.videoUsesCloud, let issue = localModelCenter.videoCloudReadinessIssue {
            model.message = issue; return
        }
        let request = UUID()
        liveCameraRequest = request
        Task { @MainActor in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard liveCameraRequest == request else { return }
            // The permission alert temporarily makes the scene inactive.
            if allowed {
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                while scenePhase == .inactive && liveCameraRequest == request && ProcessInfo.processInfo.systemUptime < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            guard allowed, liveCameraRequest == request, mode == .orb, scenePhase == .active, !settings else {
                model.message = "相机未授权或已离开语音页面。"; return
            }
            liveCameraReady = false; liveCameraError = nil
            let buffer = liveCamera
            model.liveFrameSource = {
                guard !localModelCenter.usesImageModel, !localModelCenter.usesVideoModel,
                      AgentPlatform.shared.settings.isOn(.vision), AgentPlatform.shared.settings.isOn(.camera) else { return nil }
                if let frozen = VideoGuidance.shared.frozen {
                    return LiveVisualFrame(image: ImageAttachment(data: frozen.bytes), observation: nil)
                }
                return buffer.latestVisualFrame()
            }
            model.liveFrameResolver = { frame, question in
                if VideoGuidance.shared.frozen != nil { return frame }
                return await buffer.resolveSemantic(frame, question: question)
            }
            liveVoiceCenter.setLiveResidency(true)
            localModelCenter.setLiveVisionActive(true)
            liveCameraFront = false
            buffer.start(analyze: true, position: .back)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { liveCameraEnabled = true }
            // Listening-phase task handles warmup; no competing second loader.
        }
    }
    private func resumeGuidedCamera() {
        guard VideoGuidance.shared.frozen != nil, liveCameraEnabled, scenePhase == .active else { return }
        VideoGuidance.shared.reset()
        liveCameraReady = false; liveCameraError = nil
        liveCamera.start(analyze: true, position: liveCameraFront ? .front : .back)
    }
    private func flipLiveCamera() {
        guard liveCameraEnabled, liveCameraReady || liveCameraError != nil else { return }
        VideoGuidance.shared.reset()
        liveCameraFront.toggle()
        liveCameraReady = false; liveCameraError = nil
        liveCamera.start(analyze: true, position: liveCameraFront ? .front : .back)
        AppFeedback.light()
    }
    private func disableLiveCamera(animated: Bool = true) {
        VideoGuidance.shared.reset()
        liveCameraRequest = UUID()
        if animated {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { liveCameraEnabled = false }
        } else { liveCameraEnabled = false }
        model.videoCameraDidClose()
        model.liveFrameSource = nil
        model.liveFrameResolver = nil
        localModelCenter.setLiveVisionActive(false)
        liveVoiceCenter.setLiveResidency(false)
        liveCamera.stop()
        liveCameraReady = false; liveCameraError = nil
    }
    private func dismissKeyboard() {
        let hadFocus = focused
        if focused { focused = false }
        if selectedMessage != nil { selectedMessage = nil }
        if hadFocus {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
    private func prepareToOpenSidebar() {
        dismissKeyboard()
        if recordingPress { recordingPress = false }
        if recordingCancel { recordingCancel = false }
        if pendingDictation != nil { pendingDictation = nil }
        if dictation && [.preparing, .listening, .finalizing].contains(model.sessionPhase) { model.cancel() }
        if voiceLive || model.sessionPhase == .listening { model.leaveVoiceForNavigation() }
    }
    private func openSidebar() {
        prepareToOpenSidebar()
        sidebarMotion.mounted = true
        withAnimation(sidebarSpring) {
            sidebarMotion.dragStartOffset = nil
            sidebarMotion.dragTranslation = 0
            sidebarMotion.isOpen = true
        }
    }
    private func closeSidebar() {
        guard sidebarMotion.isOpen || sidebarMotion.mounted || sidebarMotion.dragStartOffset != nil else { return }
        withAnimation(sidebarSpring, completionCriteria: .removed) {
            sidebarMotion.dragStartOffset = nil
            sidebarMotion.dragTranslation = 0
            sidebarMotion.isOpen = false
        } completion: {
            if !sidebarMotion.isOpen && sidebarMotion.dragStartOffset == nil {
                sidebarMotion.mounted = false
                sidebarMotion.onDidClose?()
            }
        }
    }
    private func beginSidebarDrag() {
        if !sidebarMotion.isOpen {
            prepareToOpenSidebar()
            sidebarMotion.mounted = true
            sidebarMotion.dragStartOffset = 0
        } else {
            dismissKeyboard()
            sidebarMotion.dragStartOffset = sidebarMotion.drawerWidth
        }
        sidebarMotion.dragTranslation = 0
    }
    private func updateSidebarDrag(_ translation: CGFloat) {
        sidebarMotion.dragTranslation = translation
    }
    private func endSidebarDrag(_ translation: CGFloat, _ velocity: CGFloat) {
        let width = max(1, sidebarMotion.drawerWidth)
        let start = sidebarMotion.dragStartOffset ?? (sidebarMotion.isOpen ? width : 0)
        let current = min(width, max(0, start + translation))
        let projected = current + velocity * 0.18
        let shouldOpen: Bool
        if velocity > 420 { shouldOpen = true }
        else if velocity < -420 { shouldOpen = false }
        else { shouldOpen = projected > width * 0.44 }

        let fast = abs(velocity) > 650
        let anim: Animation = reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: fast ? 0.24 : 0.30, dampingFraction: 1.0)
        if shouldOpen != sidebarMotion.isOpen { AppFeedback.light() }
        withAnimation(anim, completionCriteria: .removed) {
            sidebarMotion.dragStartOffset = nil
            sidebarMotion.dragTranslation = 0
            sidebarMotion.isOpen = shouldOpen
        } completion: {
            if !sidebarMotion.isOpen && sidebarMotion.dragStartOffset == nil {
                sidebarMotion.mounted = false
                sidebarMotion.onDidClose?()
            }
        }
    }
    private func showSettings() {
        disableLiveCamera()
        dismissKeyboard()
        autoListenBeforeSettings = model.archive.preferences.autoListen
        model.leaveVoiceForNavigation()
        closeSidebar(); settings = true
    }
    private func startNewConversation() {
        model.leaveVoiceForNavigation(); dismissKeyboard(); photoTask?.cancel(); photos = []; attachments = []; input = ""; editingMessage = false; model.newConversation()
        closeSidebar(); switchMode(.chat)
    }
    // IT-1224-TRACE (RareAIComponents.swift). Commit marked text before the
    // keyboard resigns. Never schedule a late wipe over a new draft.
    private static func clearActiveTextInput() {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let root = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first else { return }
        func findFirstResponder(_ view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            for sub in view.subviews {
                if let found = findFirstResponder(sub) { return found }
            }
            return nil
        }
        guard let responder = findFirstResponder(root) else { return }
        if let tv = responder as? UITextView {
            tv.unmarkText()
            tv.text = ""
            tv.delegate?.textViewDidChange?(tv)
        } else if let tf = responder as? UITextField {
            tf.unmarkText()
            tf.text = ""
            tf.sendActions(for: .editingChanged)
        }
    }

    private func send(approvedImages: Bool) {
        let text = input, images = attachments
        if !images.isEmpty, !isMediaModelMode, localModelCenter.visionUsesCloud,
           let issue = localModelCenter.visionCloudReadinessIssue {
            model.message = issue; return
        }
        guard images.isEmpty || model.localVisionAvailable || model.grants.contains(.cloudAI) else { model.message = "请先在设置中下载本地模型，或开启云端 AI。"; return }
        guard text.count <= 3000 else { model.message = "请将消息控制在 3000 字以内。"; return }
        let previous = model.conversation.last?.id
        model.submit(text, images: images, imagesApproved: approvedImages)
        guard let accepted = model.conversation.last?.id, accepted != previous else { return }
        if focused { Self.clearActiveTextInput() }
        input = ""; attachments = []; photos = []; editingMessage = false
        compactTurnID = accepted
        dismissKeyboard()
    }
    private func requestSend() {
        if attachments.isEmpty || model.localVisionAvailable { send(approvedImages: false) }
        else { dismissKeyboard(); confirmImages = true }
    }
    private func heldDestination(_ drag: DragGesture.Value) -> HoldDestination {
        HoldZones.destination(at: drag.location, cancel: recordingCancelFrame, edit: recordingEditFrame, translation: drag.translation)
    }
    /// The visible recording state is committed first; the microphone work follows on the next run-loop turn so a slow start can
    /// never delay the feedback. Readiness is reported separately (`HoldTalkTrace.microphoneReady`, `ready:` on the overlay).
    private func beginMicHold(fromField: Bool) {
        guard !micHold else { return }
        micHoldFromField = fromField
        micHold = true; micHoldDestination = .send; micHoldStarted = ProcessInfo.processInfo.systemUptime
        recordingDestination = .send; recordingCancel = false
        holdNoticeVisible = true
        Task { @MainActor in try? await Task.sleep(for: .seconds(6)); if !micHold { holdNoticeVisible = false } }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { recordingPress = true }
        HoldTalkTrace.recordingVisible()
        AppFeedback.medium()
        DispatchQueue.main.async {
            guard micHold else { return }
            model.warmDictation(); startHeldDictation()
        }
    }
    private func updateMicHold(_ drag: DragGesture.Value) {
        guard micHold else { return }
        let next = heldDestination(drag)
        if next != micHoldDestination { micHoldDestination = next; recordingDestination = next; recordingCancel = next == .cancel; AppFeedback.medium() }
    }
    private func finishMicHold() {
        guard micHold else { return }
        let destination = micHoldDestination
        let heldFor = ProcessInfo.processInfo.systemUptime - micHoldStarted
        micHold = false
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { recordingPress = false; recordingCancel = false }
        if destination == .cancel { pendingDictation = nil; model.cancel() }
        else if heldFor < 0.45, model.session.transcript.isEmpty {
            // A slow tap, not a recording. Undo it and do what a tap on that surface does.
            pendingDictation = nil; model.cancel()
            if micHoldFromField { focused = true }
            else { dismissKeyboard(); withAnimation(transition) { dictation = true } }
        } else { finishHeldDictation(destination) }
    }
    private var backdropLevel: Double {
        return model.audioLevel
    }
    private var showsHoldOverlay: Bool {
        return recordingPress
    }
    private var displayedRecordingState: RecordingLightState? {
        return recordingLight
    }
    private var recordingLight: RecordingLightState? {
        if recordingPress {
            if recordingCancel { return .cancelling }
            switch model.sessionPhase { case .listening: return .recording; case .failed: return .failed; default: return .preparing }
        }
        if pendingDictation != nil, model.sessionPhase == .finalizing { return .sending }
        return nil
    }
    private func startHeldDictation() {
        dismissKeyboard(); pendingDictation = nil
        model.startListening(delivery: .dictation, held: true)
    }
    private var recordingTranscript: String {
        return model.session.transcript
    }
    private func finishHeldDictation(_ destination: HoldDestination) {
        pendingDictation = destination
        model.releaseDictation()
    }
    // Let the native menu finish closing before presenting a full-screen camera or system photo picker.
    private func presentAttachmentPicker(camera: Bool) {
        guard !pendingAttachmentMenuAction, !preparingPhotos, !showPhotoPicker, !showCamera else { return }
        let conversationID = library.currentId
        pendingAttachmentMenuAction = true
        dismissKeyboard()
        Task { @MainActor in
            defer { pendingAttachmentMenuAction = false }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard mode == .chat, scenePhase == .active, library.currentId == conversationID,
                  !sidebarMotion.isOpen, !settings, !showSkills, !showRemote, !expandedDraft,
                  !preparingPhotos, !showPhotoPicker, !showCamera else { return }
            if camera {
                guard SmartCameraSheet.isAvailable, attachments.count < 3 else { return }
                showCamera = true
            } else { showPhotoPicker = true }
        }
    }

    private func preparePhotos(_ items: [PhotosPickerItem]) {
        photoTask?.cancel(); preparingPhotos = true
        photoTask = Task {
            var prepared: [ImageAttachment] = []
            do {
                for item in items.prefix(3) {
                    try Task.checkCancellation()
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw AppFailure.message("无法读取所选图片，请重新选择。") }
                    prepared.append(try await PhotoPreparation.prepare(data))
                }
                try Task.checkCancellation(); attachments = prepared
            } catch is CancellationError { return }
            catch { guard !Task.isCancelled else { return }; model.message = error.localizedDescription }
            preparingPhotos = false
        }
    }
    private func memoryConfirmation(_ confirmation: Confirmation) -> some View {
        NavigationStack {
            Form {
                Section("需要你批准后才会记住") { Text(confirmation.body) }
                Section { Text("只保存在本机。可以随时查看、修改、关闭或删除。").foregroundStyle(.secondary) }
                Button("确认保存") { model.confirmMemory() }.accessibilityIdentifier("memory.confirm")
            }.navigationTitle("保存记忆")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { model.cancel() } } }
        }.onDisappear { if model.sessionPhase == .confirming { model.cancel() } }
    }
    private func initialLaunch() async {
        guard !started else { return }; started = true
        if mode == .orb && model.archive.preferences.autoListen { model.startListening() }
    }
}

