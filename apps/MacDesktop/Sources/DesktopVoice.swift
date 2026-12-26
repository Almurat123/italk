import SwiftUI
import AVFoundation
import Speech
import AssistantCore
import AgentRuntime

// Non-observable display buffer. Microphone callbacks must not invalidate the
// chat root, glass container, or transcript for every audio packet.
@MainActor final class DesktopWaveformMeter {
    private struct Sample {let time:TimeInterval;let value:Double}
    private var samples:[Sample]=[]
    private var envelope=0.0
    func append(_ power:Double,at now:TimeInterval=ProcessInfo.processInfo.systemUptime){
        let value=power.isFinite ? min(1,max(0,power)):0
        let gain=value>envelope ? 0.85:0.65
        envelope+=(value-envelope)*gain
        samples.append(.init(time:now,value:envelope))
        // Retain a bounded time history, including enough data to interpolate
        // across irregular audio callback intervals.
        let cutoff=now-4
        if let first=samples.firstIndex(where:{$0.time>=cutoff}),first>0{samples.removeFirst(first)}
        if samples.count>512{samples.removeFirst(samples.count-512)}
    }
    func reset(){samples.removeAll(keepingCapacity:true);envelope=0}
    func frame(count:Int,at now:TimeInterval=ProcessInfo.processInfo.systemUptime)->[Double]{
        guard count>0 else{return []}
        guard let first=samples.first,let last=samples.last else{return Array(repeating:0,count:count)}
        // Display-clock resampling, not one hard jump per audio packet.
        // 55ms of lookback supplies neighboring real samples for interpolation.
        let end=now-0.055
        var result=Array(repeating:0.0,count:count)
        var index=0
        for i in 0..<count{
            let time=end-Double(count-1-i)/60
            if time<first.time || end-time>1.6{continue}
            if time>=last.time{
                let elapsed=time-last.time
                result[i]=last.value*max(0,1-elapsed/0.12)
                continue
            }
            while index+1<samples.count && samples[index+1].time<time{index+=1}
            let a=samples[index],b=samples[min(index+1,samples.count-1)]
            let fraction=min(1,max(0,(time-a.time)/max(0.000001,b.time-a.time)))
            result[i]=a.value+(b.value-a.value)*fraction
        }
        return result
    }
}

// Desktop-only speech adapter. Never fall back to server recognition.
@MainActor final class DesktopVoice: NSObject, ObservableObject {
    enum Phase: Equatable {case idle, preparing, listening, finalizing, thinking, speaking}
    @Published private(set) var phase:Phase = .idle
    @Published var presented=false
    @Published private(set) var transcript=""
    @Published private(set) var responseText=""
    @Published private(set) var level:Double=0
    let waveformMeter=DesktopWaveformMeter()
    @Published var notice:String?
    @Published var muted=false
    @Published var preparation="正在准备麦克风…"
    @Published var emotion:RigEmotion = .neutral
    private var modern:AnyObject?
    private var voiceStore:DesktopStore?
    private var silence:Task<Void,Never>?
    private var lastSpeech=Date()
    private var autoSend=false
    private var wasVoiceCapture=false
    private let engine=AVAudioEngine()
    private let output=DesktopNeuralOutput()
    @Published private(set) var outputLevel=0.0
    private var request:SFSpeechAudioBufferRecognitionRequest?
    private var recognition:SFSpeechRecognitionTask?
    private var recognizer:SFSpeechRecognizer?
    private var generation=UUID()
    private var tapped=false
    private var finishTimeout:Task<Void,Never>?
    private var correctionTask:Task<Void,Never>?
    private var onText:((String)->Void)?
    private var baseDraft=""
    private var voiceMessage:UUID?
    private var responseGeneration=UUID()
    private var watch:Task<Void,Never>?

    func startDictation(store:DesktopStore) {
        if phase == .listening {finish();return}
        guard phase == .idle else{return}
        autoSend=false;wasVoiceCapture=false
        voiceStore=store
        baseDraft=store.draft
        start { [weak store,weak self] text in
            guard let store, let self else{return}
            let prefix=self.baseDraft
            store.draft=prefix.isEmpty ? text:prefix+" "+text
        }
    }
    // Explicit discard in the composer restores the draft that existed before
    // dictation. Normal completion keeps the progressively recognized text.
    func discardDictation(store:DesktopStore){
        guard !presented,phase == .preparing || phase == .listening || phase == .finalizing else{return}
        cancelCapture()
        store.draft=baseDraft
        transcript=""
    }
    func open(){responseText="";presented=true;notice=nil}
    func openAndListen(store:DesktopStore){
        cancelCapture();open();voiceStore=store;if store.autoListen{startVoiceTurn(store:store)}
    }
    func startVoiceTurn(store:DesktopStore){
        guard presented else{return}
        if phase == .speaking {stopPlayback()}
        guard phase == .idle else{return}
        voiceStore=store;autoSend=true;wasVoiceCapture=true
        start { [weak store] text in store?.draft=text }
        // Capture is independent of chat model readiness.
        autoSend=true;wasVoiceCapture=true
    }
    private func start(onText:@escaping (String)->Void) {
        cancelCapture()
        self.onText=onText
        transcript="";notice=nil;preparation="正在准备麦克风…";phase = .preparing
        emotion = .neutral;lastSpeech=Date()
        let token=generation
        Task { @MainActor [self] in
            let mic=await AVCaptureDevice.requestAccess(for:.audio)
            guard generation==token else{return}
            guard mic else{fail("请在系统设置中允许 iTalk 使用麦克风。");return}
            let auth=await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning:$0) }
            }
            guard generation==token else{return}
            guard auth == .authorized else{fail("请在系统设置中允许语音识别。");return}
            // Use current locale; prefer the user's Chinese UI locale when available.
            let locale=Locale(identifier:desktopNativePreferences().string(forKey:"italk.desktop.speechLocale") ?? "zh-CN")
            if #available(macOS 26.0, *) {
                let modern=DesktopSpeechAnalyzer();self.modern=modern
                do {
                    try await modern.start(locale:locale,status:{ [weak self] status in
                        guard let self,self.generation==token else{return};self.preparation=status
                    },onText:{ [weak self] text in
                        guard let self,self.generation==token else{return}
                        self.transcript=text;self.onText?(text);self.lastSpeech=Date()
                    },onLevel:{ [weak self] power in
                        guard let self,self.generation==token,self.phase == .listening else{return}
                        self.recordInputLevel(power)
                    },onError:{ [weak self] error in
                        guard let self,self.generation==token else{return};self.fail(error)
                    })
                    guard generation==token else{modern.cancel();return}
                    phase = .listening;beginSilenceWatch(token)
                }catch{if generation==token{fail("本机语音识别："+error.localizedDescription)}}
                return
            }
            guard let r=SFSpeechRecognizer(locale:locale),r.supportsOnDeviceRecognition,r.isAvailable else {
                fail("当前语言的本机语音识别不可用。请检查 macOS 的语音识别语言资源。不会改用云端识别。");return
            }
            recognizer=r
            let req=SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition=true
            req.shouldReportPartialResults=true
            if SpeechCorrection.enabled {req.contextualStrings=SpeechCorrection.vocabulary}
            request=req
            let node=engine.inputNode
            let format=node.outputFormat(forBus:0)
            guard format.sampleRate>0,format.channelCount>0 else{fail("未检测到可用麦克风。");return}
            node.installTap(onBus:0,bufferSize:1024,format:format){ [weak self] buffer,_ in
                req.append(buffer)
                var power:Double=0
                if let samples=buffer.floatChannelData?[0],buffer.frameLength>0 {
                    let n=Int(buffer.frameLength)
                    for i in 0..<n {let x=Double(samples[i]);power += x*x}
                    power=min(1,sqrt(power/Double(n))*8)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.generation==token,self.phase == .listening else{return}
                    self.recordInputLevel(power)
                }
            }
            tapped=true
            do {engine.prepare();try engine.start()}catch{fail(error.localizedDescription);return}
            phase = .listening;beginSilenceWatch(token)
            recognition=r.recognitionTask(with:req){ [weak self] result,error in
                let text=result?.bestTranscription.formattedString
                let final=result?.isFinal == true
                let errorText=error?.localizedDescription
                DispatchQueue.main.async {
                    guard let self,self.generation==token else{return}
                    if let text {self.transcript=text;self.onText?(text);self.lastSpeech=Date()}
                    if final {self.completeCapture()}
                    else if let errorText {
                        if self.phase == .finalizing && !self.transcript.isEmpty {self.completeCapture()}
                        else {self.fail(errorText)}
                    }
                }
            }
        }
    }
    private func beginSilenceWatch(_ token:UUID){
        silence?.cancel()
        guard wasVoiceCapture else{return}
        silence=Task{@MainActor in
            while !Task.isCancelled,generation==token,phase == .listening{
                if !transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,Date().timeIntervalSince(lastSpeech)>1.5{finish();return}
                try? await Task.sleep(for:.milliseconds(150))
            }
        }
    }
    func finish(){
        guard phase == .listening else{return}
        phase = .finalizing;silence?.cancel()
        let token=generation
        if #available(macOS 26.0,*),let modern=modern as? DesktopSpeechAnalyzer {
            finishTimeout=Task{@MainActor in
                do{try await modern.finish();if generation==token{completeCapture()}}
                catch{if generation==token{fail(error.localizedDescription)}}
            }
            return
        }
        stopEngine();request?.endAudio()
        finishTimeout=Task { @MainActor in
            try? await Task.sleep(for:.seconds(2))
            guard !Task.isCancelled,generation==token else{return}
            completeCapture()
        }
    }
    private func recordInputLevel(_ power:Double){
        let sample=power.isFinite ? min(1,max(0,power)):0
        // The full voice conversation still drives its existing companion.
        // Inline dictation uses only the independent meter below.
        if presented{level=0.7*level+0.3*sample}
        if sample>0.13{lastSpeech=Date()}
        waveformMeter.append(sample)
    }
    private func stopEngine(){
        engine.stop()
        if tapped{engine.inputNode.removeTap(onBus:0);tapped=false}
        if level != 0{level=0}
        waveformMeter.reset()
    }
    private func completeCapture(){
        guard correctionTask == nil else{return}
        let raw=transcript.trimmingCharacters(in:.whitespacesAndNewlines)
        let send=autoSend && presented && !raw.isEmpty
        let update=onText,store=voiceStore,originalDraft=voiceStore?.draft,threadID=voiceStore?.selected
        cancelCapture()
        guard !raw.isEmpty else{notice="没有识别到语音，请重试。";return}
        let token=generation
        phase = .finalizing;preparation="正在纠正识别文本…"
        correctionTask=Task{@MainActor [weak self,weak store] in
            let corrected=await SpeechCorrection.correct(raw,budget:send ? .milliseconds(850):.milliseconds(2500),localCandidate:{ [weak store] input in
                guard let store else{return nil}
                return await store.voiceCorrectionCandidate(input)
            })
            guard let self,self.generation==token,!Task.isCancelled else{return}
            self.correctionTask=nil;self.phase = .idle
            // Never replace a draft the user has edited or moved to another conversation.
            guard store?.draft==originalDraft,store?.selected==threadID else{return}
            self.transcript=corrected;update?(corrected)
            if send,let store {
                if store.canSend {await self.send(store:store)}
                else {self.notice = !store.modelReady ? "录音已完成，请先在模型中心下载并选择可用模型。" : "录音已完成，当前任务尚未结束。"}
            }
        }
    }
    private func fail(_ message:String){cancelCapture();notice=message}
    func cancelCapture(){
        correctionTask?.cancel();correctionTask=nil
        generation=UUID();silence?.cancel();silence=nil;finishTimeout?.cancel();finishTimeout=nil;stopEngine()
        if #available(macOS 26.0,*),let modern=modern as? DesktopSpeechAnalyzer {modern.cancel()};modern=nil
        recognition?.cancel();recognition=nil;request=nil;recognizer=nil;onText=nil
        if phase == .listening || phase == .preparing || phase == .finalizing {phase = .idle}
    }
    // Both native and connected model turns feed the same stable-text splitter.
    func send(store:DesktopStore) async {
        guard presented,phase == .idle,store.canSend else{return}
        phase = .thinking;notice=nil;emotion = .neutral;responseText=""
        let token=UUID();responseGeneration=token;voiceMessage=nil
        var splitter=StreamingSpeechSplitter(realtime:true)
        var lastText=""
        var outputReady=false
        if store.speakResponses,!muted,let (synth,voice)=await store.library.speechRoute(){
            guard presented,responseGeneration==token else{return}
            do{
                try output.begin(synth:synth,voice:voice,onLevel:{[weak self] v in self?.outputLevel=v},onFirstAudio:{[weak self] in
                    guard let self,self.responseGeneration==token else{return};self.phase = .speaking
                },completion:{[weak self,weak store] ok in
                    guard let self,let store,self.responseGeneration==token,self.presented else{return}
                    self.phase = .idle
                    if ok{if store.autoListen{self.startVoiceTurn(store:store)}}else{self.notice="本机语音合成未完成，请检查语音模型。"}
                })
                outputReady=true
            }catch{notice="本机音频输出不可用："+error.localizedDescription}
        }else if store.speakResponses && !muted{notice="请在语音设置中下载或选择神经语音模型。"}
        guard presented,responseGeneration==token else{return}
        await store.submit(voice:true,onCreated:{ [weak self,weak store] id in
            guard let self,let store else{return}
            guard self.presented,self.responseGeneration==token else{Task{await store.stop(messageID:id)};return}
            self.voiceMessage=id
        })
        guard presented,responseGeneration==token else{return}
        guard let id=voiceMessage else{
            output.stop();phase = .idle;notice=store.error ?? "未能发送语音消息。";return
        }
        watch?.cancel()
        watch=Task { @MainActor [weak self,weak store] in
            while !Task.isCancelled{
                guard let self,let store,self.presented,self.responseGeneration==token,self.voiceMessage==id else{return}
                if let m=store.threads.lazy.flatMap({$0.messages}).first(where:{$0.id==id}){
                    if let tone=m.tone{
                        switch tone{case "celebrating","encouraging":self.emotion = .happy
                        case "playful":self.emotion = .excited
                        case "comforting","apologetic":self.emotion = .sad
                        case "curious","uncertain":self.emotion = .curious
                        default:self.emotion = .neutral}
                    }
                    let terminal = !["queued","running"].contains(m.state)
                    if m.text != lastText || terminal {
                        if self.responseText != m.text{self.responseText=m.text}
                        if !m.text.hasPrefix(lastText){splitter=StreamingSpeechSplitter(realtime:true)}
                        if outputReady && !self.muted {
                            self.output.enqueue(terminal ? splitter.finish(m.text):splitter.update(m.text))
                        }
                        lastText=m.text
                    }
                    if terminal {
                        self.voiceMessage=nil
                        if m.state != "completed"{self.output.stop();self.phase = .idle;self.notice="回答未完成。"}
                        else if outputReady && !self.muted{self.output.finishInput()}
                        else{self.phase = .idle;if store.autoListen{self.startVoiceTurn(store:store)}}
                        return
                    }
                }
                try? await Task.sleep(for:.milliseconds(40))
            }
        }
    }
    func stopPlayback(){output.stop();outputLevel=0;if phase == .speaking{phase = .idle}}
    func stopResponse(store:DesktopStore){
        responseGeneration=UUID();watch?.cancel();watch=nil
        let pending=voiceMessage;voiceMessage=nil;stopPlayback();phase = .idle
        if let pending{Task{await store.stop(messageID:pending)}}
    }
    func end(store:DesktopStore){
        presented=false;stopResponse(store:store)
        autoSend=false;wasVoiceCapture=false;cancelCapture();phase = .idle
    }
    func toggleMute(){
        muted.toggle()
        if muted{output.stop();outputLevel=0;if phase == .speaking{phase = voiceMessage == nil ? .idle:.thinking}}
    }
    var label:String {switch phase{case .idle:"点击麦克风开始说话";case .preparing:preparation;case .listening:"正在聆听";case .finalizing:"正在识别…";case .thinking:"正在思考";case .speaking:"正在回答"}}
}

struct DesktopVoiceScreen:View {
    @ObservedObject var store:DesktopStore
    @ObservedObject var voice:DesktopVoice
    @Environment(\.scenePhase) private var scenePhase
    @State private var showTranscript=true
    private var showingReply:Bool{
        let recording=voice.phase == .preparing || voice.phase == .listening || voice.phase == .finalizing
        return !voice.responseText.isEmpty && !(recording && !voice.transcript.isEmpty)
    }
    private var captionText:String{
        showingReply ? voice.responseText:voice.transcript
    }
    var body:some View {
        GeometryReader{ geometry in
        // Stable geometry for the entire voice session, including silence.
        // Only actual window resizing changes these dimensions.
        let companionSize=min(CGFloat(340),max(CGFloat(100),min(geometry.size.height*0.36,geometry.size.height-280)))
        let captionHeight=min(CGFloat(150),max(CGFloat(56),geometry.size.height*0.20))
        VStack(spacing:0){
            HStack{
                Button{store.settings(.models)}label:{HStack(spacing:5){Text(store.model.map{store.modelTitle($0)} ?? "选择模型");Image(systemName:"chevron.down").font(.system(size:10))}}.buttonStyle(.plain).font(.system(size:13,weight:.medium)).foregroundStyle(.secondary)
                Spacer()
                Button{showTranscript.toggle()}label:{Image(systemName:"captions.bubble").font(.system(size:16)).foregroundStyle(showTranscript ? Color.accentColor:Color.secondary).frame(width:36,height:36)}.buttonStyle(.plain).help(showTranscript ? "隐藏字幕":"显示字幕")
                Button{voice.toggleMute()}label:{Image(systemName:voice.muted ? "speaker.slash":"speaker.wave.2").font(.system(size:16)).frame(width:36,height:36)}.buttonStyle(.plain).help("静音回答")
            }.padding(.horizontal,28).padding(.top,12)
            Spacer(minLength:8)
            DesktopCompanion(phase:voice.phase,inputLevel:voice.level,outputLevel:voice.outputLevel,emotion:voice.emotion,failed:voice.notice != nil && voice.transcript.isEmpty,active:scenePhase == .active)
                .frame(width:companionSize,height:companionSize)
                .accessibilityLabel("iTalk 动态语音角色")
            Text(voice.label).font(.system(size:18,weight:.medium)).lineLimit(1)
                .frame(height:26).padding(.top,6)
            // The original subtitle area is shared by both speakers.
            // Keep its height even when empty or hidden so text never pushes
            // the companion, status label, or bottom controls out of place.
            ScrollViewReader{reader in
                ScrollView{
                    VStack(spacing:8){
                        if showTranscript && !captionText.isEmpty{
                            Text(captionText)
                                .font(.system(size:14))
                                .foregroundStyle(showingReply ? Color.primary:Color.secondary)
                                .multilineTextAlignment(.center)
                                .textSelection(.enabled)
                                .frame(maxWidth:.infinity)
                                .accessibilityIdentifier(showingReply ? "desktop.voice.response":"desktop.voice.transcript")
                        }
                        Color.clear.frame(height:1).id("voice-caption-end")
                    }
                }
                .scrollIndicators(.hidden)
                .scrollEdgeEffectHidden(true,for:.vertical)
                .onChange(of:captionText){_,_ in reader.scrollTo("voice-caption-end",anchor:.bottom)}
                .onChange(of:showTranscript){_,_ in reader.scrollTo("voice-caption-end",anchor:.bottom)}
            }.frame(maxWidth:500).frame(height:captionHeight)
                .padding(.horizontal,24).padding(.top,12)
            Spacer(minLength:12)
            if !store.modelReady {
                Button("打开模型中心 · 选择本机模型"){store.settings(.models)}.buttonStyle(.link)
                    .font(.system(size:12)).foregroundStyle(.secondary).padding(.bottom,12)
            }
            HStack(spacing:18){
                control("keyboard","返回文字输入"){voice.end(store:store)}
                control(voice.phase == .listening ? "stop.fill":voice.phase == .speaking ? "stop.fill":voice.phase == .thinking ? "stop.fill":(store.canSend && !voice.transcript.isEmpty ? "arrow.up":"mic.fill"),voice.phase == .listening ? "结束录音":voice.phase == .speaking ? "停止朗读":voice.phase == .thinking ? "停止回答":"开始或发送语音",primary:true){
                    if voice.phase == .listening {voice.finish()}
                    else if voice.phase == .speaking{voice.stopResponse(store:store);voice.startVoiceTurn(store:store)}
                    else if voice.phase == .thinking{voice.stopResponse(store:store)}
                    else if store.canSend && !voice.transcript.isEmpty{Task{await voice.send(store:store)}}
                    else{voice.startVoiceTurn(store:store)}
                }.disabled(voice.phase == .preparing || voice.phase == .finalizing)
                control("xmark","结束语音会话"){voice.end(store:store)}
            }.padding(.bottom,18)
            Text("本机语音识别").font(.caption).foregroundStyle(.tertiary).padding(.bottom,24)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    private func control(_ symbol:String,_ label:String,primary:Bool=false,action:@escaping()->Void)->some View{
        Button(action:action){
            Image(systemName:symbol).font(.system(size:primary ? 23:18,weight:.medium))
                .frame(width:primary ? 64:48,height:primary ? 64:48)
                .foregroundStyle(primary ? Color.white:Color.primary)
                .background(primary ? Color.blue:Color.primary.opacity(0.065),in:Circle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
