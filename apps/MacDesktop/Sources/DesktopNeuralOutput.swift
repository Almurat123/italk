import Foundation
import AVFoundation
import NeuralSpeech

/// A native PCM output queue. Synthesis starts as stable text arrives, not
/// after completion of the LLM turn. No system TTS or network fallback.
@MainActor final class DesktopNeuralOutput {
    private let engine=AVAudioEngine()
    private let player=AVAudioPlayerNode()
    private var generation=UUID()
    private var input:AsyncStream<String>.Continuation?
    private var worker:Task<Void,Never>?
    private var format:AVAudioFormat?
    private var queued=0
    private var seconds=0.0
    private var inputDone=false
    private var tapInstalled=false
    private var first=true
    private var level:((Double)->Void)?
    private var started:(()->Void)?
    private var done:((Bool)->Void)?
    init(){engine.attach(player)}
    func begin(synth:SherpaOnnxSpeaker,voice:String,onLevel:@escaping(Double)->Void,onFirstAudio:@escaping()->Void,completion:@escaping(Bool)->Void)throws {
        stop()
        guard let f=AVAudioFormat(standardFormatWithSampleRate:synth.sampleRate,channels:1) else{throw AgentConnectionError.protocolError("无法创建本机音频输出")}
        engine.connect(player,to:engine.mainMixerNode,format:f)
        format=f;level=onLevel;started=onFirstAudio;done=completion
        let gen=generation
        engine.mainMixerNode.installTap(onBus:0,bufferSize:2048,format:nil){ [weak self] buffer,_ in
            guard let p=buffer.floatChannelData?[0],buffer.frameLength>0 else{return}
            let n=Int(buffer.frameLength)
            var sum:Double=0
            for i in 0..<n{let v=Double(p[i]);sum+=v*v}
            let value=min(1,sqrt(sum/Double(n))*5)
            DispatchQueue.main.async{[weak self] in guard let self,self.generation==gen else{return};self.level?(value)}
        }
        tapInstalled=true
        do{engine.prepare();try engine.start()}catch{stop();throw error}
        let (stream,continuation)=AsyncStream<String>.makeStream()
        input=continuation
        worker=Task { [weak self] in
            do{
                for await chunk in stream {
                    try Task.checkCancellation()
                    for try await pcm in synth.stream(chunk,voice:voice,speed:1,style:nil) {
                        try Task.checkCancellation()
                        guard let self,self.generation==gen else{return}
                        self.schedule(pcm,gen:gen)
                    }
                    // A short first phrase may not reach the buffering target.
                    self?.play(gen:gen,force:true)
                }
                guard let self,self.generation==gen else{return}
                self.inputDone=true;self.play(gen:gen,force:true);self.completeIfDrained(gen)
            }catch is CancellationError{}catch{
                guard let self,self.generation==gen else{return}
                let callback=self.done;self.stop();callback?(false)
            }
        }
    }
    func enqueue(_ chunks:[String]){for chunk in chunks where !chunk.isEmpty{input?.yield(chunk)}}
    func finishInput(){input?.finish();input=nil}
    private func schedule(_ pcm:[Float],gen:UUID){
        guard generation==gen,let format,!pcm.isEmpty,pcm.count<=Int(UInt32.max),
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(pcm.count)),
            let dst=buffer.floatChannelData?[0] else{return}
        buffer.frameLength=AVAudioFrameCount(pcm.count)
        pcm.withUnsafeBufferPointer{src in if let base=src.baseAddress{dst.update(from:base,count:src.count)}}
        let duration=Double(pcm.count)/format.sampleRate
        queued+=1;seconds+=duration
        player.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack){[weak self] _ in
            Task{@MainActor in
                guard let self,self.generation==gen else{return}
                self.queued=max(0,self.queued-1);self.seconds=max(0,self.seconds-duration)
                if self.queued==0 && !self.inputDone{self.player.pause();self.level?(0)}
                self.completeIfDrained(gen)
            }
        }
        play(gen:gen,force:false)
    }
    private func play(gen:UUID,force:Bool){
        guard generation==gen,queued>0,!player.isPlaying,(force || seconds >= (first ? 0.35:0.8)) else{return}
        player.play()
        if first{first=false;started?()}
    }
    private func completeIfDrained(_ gen:UUID){
        guard generation==gen,inputDone,queued==0 else{return}
        let callback=done,ok = !first
        stop();callback?(ok)
    }
    func stop(){
        generation=UUID();input?.finish();input=nil;worker?.cancel();worker=nil
        player.stop()
        if tapInstalled{engine.mainMixerNode.removeTap(onBus:0);tapInstalled=false}
        engine.stop();level?(0);level=nil;started=nil;done=nil
        queued=0;seconds=0;inputDone=false;first=true
    }
}
