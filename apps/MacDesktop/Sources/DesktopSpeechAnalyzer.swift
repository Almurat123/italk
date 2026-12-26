import Foundation
import AVFoundation
import Speech
import AssistantCore

// macOS 26+ equivalent of the mobile SpeechAnalyzer path, including asset
// installation. Audio is never sent to a server for recognition.
@available(macOS 26.0, *)
@MainActor final class DesktopSpeechAnalyzer {
    private var analyzer:SpeechAnalyzer?
    private var feed:AsyncStream<AnalyzerInput>.Continuation?
    private var reader:Task<Void,Never>?
    private var analysis:Task<Void,Never>?
    private var closed=false
    private var engine:AVAudioEngine?
    private var tapped=false
    func start(locale:Locale, status:@escaping (String)->Void, onText:@escaping (String)->Void, onLevel:@escaping (Double)->Void, onError:@escaping (String)->Void) async throws {
        let module:any SpeechModule
        let read:() -> Task<Void,Never>
        if SpeechTranscriber.isAvailable,let supported=await SpeechTranscriber.supportedLocale(equivalentTo:locale) {
            let t=SpeechTranscriber(locale:supported,preset:.progressiveTranscription)
            module=t
            read={Task{@MainActor in
                var committed=""
                do{for try await r in t.results{let text=String(r.text.characters);if r.isFinal{committed+=text};onText(r.isFinal ? committed:committed+text)}}catch{if !Task.isCancelled{onError(error.localizedDescription)}}
            }}
        }else if let supported=await DictationTranscriber.supportedLocale(equivalentTo:locale) {
            let t=DictationTranscriber(locale:supported,preset:.progressiveShortDictation)
            module=t
            read={Task{@MainActor in
                var committed=""
                do{for try await r in t.results{let text=String(r.text.characters);if r.isFinal{committed+=text};onText(r.isFinal ? committed:committed+text)}}catch{if !Task.isCancelled{onError(error.localizedDescription)}}
            }}
        }else{throw AgentConnectionError.protocolError("当前语言不支持本机识别，请在语音设置中切换语言。")}
        guard !closed else{throw CancellationError()}
        if let install=try await AssetInventory.assetInstallationRequest(supporting:[module]){
            status("正在安装本机语音语言资源…")
            try await install.downloadAndInstall()
        }
        guard !closed else{throw CancellationError()}
        guard let target=await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]) else{throw AgentConnectionError.protocolError("本机语音音频格式不可用。")}
        let a=SpeechAnalyzer(modules:[module],options:.init(priority:.userInitiated,modelRetention:.whileInUse))
        analyzer=a
        if SpeechCorrection.enabled {
            let context=AnalysisContext()
            context.contextualStrings=[.general:SpeechCorrection.vocabulary]
            try? await a.setContext(context)
        }
        try await a.prepareToAnalyze(in:target)
        guard !closed else{await a.cancelAndFinishNow();throw CancellationError()}
        let e=AVAudioEngine(),node=e.inputNode
        let source=node.outputFormat(forBus:0)
        guard source.sampleRate>0,source.channelCount>0,let converter=AVAudioConverter(from:source,to:target) else{throw AgentConnectionError.protocolError("没有可用的麦克风输入。")}
        let (stream,continuation)=AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy:.bufferingNewest(256))
        feed=continuation;engine=e
        reader=read()
        analysis=Task{@MainActor in
            do{try await a.start(inputSequence:stream)}catch{if !Task.isCancelled{onError(error.localizedDescription)}}
        }
        node.installTap(onBus:0,bufferSize:1024,format:source){buffer,_ in
            let capacity=AVAudioFrameCount(Double(buffer.frameLength)*target.sampleRate/source.sampleRate)+64
            if let out=AVAudioPCMBuffer(pcmFormat:target,frameCapacity:capacity) {
                var supplied=false;var error:NSError?
                converter.convert(to:out,error:&error){_,status in
                    if supplied{status.pointee = .noDataNow;return nil}
                    supplied=true;status.pointee = .haveData;return buffer
                }
                if error==nil,out.frameLength>0{continuation.yield(AnalyzerInput(buffer:out))}
            }
            var power=0.0
            if let samples=buffer.floatChannelData?[0],buffer.frameLength>0{
                let n=Int(buffer.frameLength)
                for i in 0..<n{let x=Double(samples[i]);power+=x*x}
                power=min(1,sqrt(power/Double(n))*8)
            }
            DispatchQueue.main.async{onLevel(power)}
        }
        tapped=true
        e.prepare();try e.start()
    }
    private func stopInput(){engine?.stop();if tapped{engine?.inputNode.removeTap(onBus:0);tapped=false};engine=nil;feed?.finish();feed=nil}
    func finish() async throws {
        stopInput()
        if let analyzer{try await analyzer.finalizeAndFinishThroughEndOfInput()}
        await reader?.value
        closed=true
    }
    func cancel(){
        closed=true;stopInput();reader?.cancel();analysis?.cancel()
        if let analyzer{Task{await analyzer.cancelAndFinishNow()}}
    }
}
