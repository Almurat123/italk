import Foundation
import SwiftUI
import AppKit
import AgentRuntime

struct DesktopMediaRecipe:Decodable {
    let components:[String:String]
    let arguments:[String]
    let width:Int
    let height:Int
    let frames:Int
    let fps:Int
}

@MainActor final class DesktopMediaJob:ObservableObject {
    @Published private(set) var running=false
    @Published private(set) var status=""
    @Published private(set) var result:URL?
    @Published private(set) var logURL:URL?
    private var process:Process?
    private var stopped=false
    private var poll:Task<Void,Never>?
    static var executable:URL? {
        DesktopEnginePackage.diffusion.executable
    }
    static var engineAvailable:Bool {
        guard let u=executable else{return false}
        return FileManager.default.isExecutableFile(atPath:u.path)
    }
    func start(artifact:ModelArtifact,library:DesktopLibrary,prompt:String) async {
        guard !running,let recipe=DesktopCatalog.mediaRecipe(artifact),
              let executable=Self.executable,Self.engineAvailable else{return}
        let text=prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.count<=4000 else{return}
        running=true;stopped=false;result=nil;logURL=nil;status="正在准备模型…"
        var acquired=false
        defer{
            poll?.cancel();poll=nil;process=nil
            if acquired{library.endMedia()}
            running=false
        }
        do{
            let modelDir=try await library.beginMedia(artifact);acquired=true
            guard !stopped else{status="已取消";return}
            let dir=library.root.deletingLastPathComponent().appendingPathComponent("GeneratedMedia",isDirectory:true).appendingPathComponent(UUID().uuidString,isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let video=recipe.frames>0
            let output=dir.appendingPathComponent(video ? "video.webm":"image.png")
            let log=dir.appendingPathComponent("generation.log");logURL=log
            guard FileManager.default.createFile(atPath:log.path,contents:nil,attributes:[.posixPermissions:0o600]) else{throw AgentConnectionError.protocolError("无法创建生成日志")}
            let handle=try FileHandle(forWritingTo:log);defer{try? handle.close()}
            let allowed:Set<String>=["--diffusion-model","--llm","--vae","--audio-vae","--t5xxl","--llm_vision","--embeddings-connectors"]
            var args=["-M",video ? "vid_gen":"img_gen"]
            for (flag,path) in recipe.components.sorted(by:{$0.key<$1.key}){
                guard allowed.contains(flag),artifact.files.contains(where:{$0.name==path}) else{throw AgentConnectionError.protocolError("模型组件清单无效")}
                let u=modelDir.appendingPathComponent(path)
                guard FileManager.default.fileExists(atPath:u.path) else{throw AgentConnectionError.protocolError("模型组件缺失，请重新校验下载")}
                args += [flag,u.path]
            }
            args += recipe.arguments + ["--prompt",text,"-W",String(recipe.width),"-H",String(recipe.height),"--offload-to-cpu","--vae-tiling","-o",output.path,"-v"]
            if video {args += ["--video-frames",String(recipe.frames),"--fps",String(recipe.fps)]}
            let p=Process()
            p.executableURL=executable;p.arguments=args;p.currentDirectoryURL=dir
            p.standardOutput=handle;p.standardError=handle
            process=p
            // Direct argv execution: prompts cannot introduce shell syntax.
            status="正在加载权重与 Metal GPU…"
            let code = try await withCheckedThrowingContinuation{(c:CheckedContinuation<Int32,Error>) in
                p.terminationHandler={process in c.resume(returning:process.terminationStatus)}
                do{
                    try p.run()
                    poll=Task{[weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(for:.seconds(1))
                            guard !Task.isCancelled,let self,self.running,!self.stopped else{return}
                            if let tail=Self.tail(log),!tail.isEmpty{self.status=tail}
                        }
                    }
                }catch{p.terminationHandler=nil;c.resume(throwing:error)}
            }
            do {
                if stopped {status="已取消";return}
                let size=(try? output.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
                guard code==0,size>0 else{throw AgentConnectionError.protocolError("生成未成功（退出码 \(code)）。请查看日志。")}
                if !video,NSImage(contentsOf:output)==nil{throw AgentConnectionError.protocolError("输出不是有效图片。")}
                result=output;status="生成完成"
            }
        }catch{status=stopped ? "已取消":error.localizedDescription}
    }
    func cancel(){
        guard running else{return}
        stopped=true;status="正在取消…"
        if let process,process.isRunning{process.terminate()}
    }
    private static func tail(_ url:URL)->String?{
        guard let f=try? FileHandle(forReadingFrom:url) else{return nil}
        defer{try? f.close()}
        guard let end=try? f.seekToEnd() else{return nil}
        try? f.seek(toOffset:end>8192 ? end-8192:0)
        guard let data=try? f.readToEnd(),let s=String(data:data,encoding:.utf8) else{return nil}
        return s.components(separatedBy:.newlines).last(where:{!$0.trimmingCharacters(in:.whitespaces).isEmpty}).map{String($0.suffix(260))}
    }
}

struct DesktopMediaGenerationView:View {
    let artifact:ModelArtifact
    @ObservedObject var library:DesktopLibrary
    @StateObject private var job=DesktopMediaJob()
    @State private var prompt=""
    @State private var acknowledgeMemory=false
    @Environment(\.dismiss) private var dismiss
    private var video:Bool { DesktopCatalog.category(artifact)=="video" }
    private var highMemory:Bool { artifact.totalBytes > Int64(ProcessInfo.processInfo.physicalMemory)*3/4 }
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            HStack {
                VStack(alignment:.leading,spacing:5){
                    Text(DesktopCatalog.family(artifact)).font(.system(size:19,weight:.semibold))
                    Text("本机 \(video ? "视频":"图片")生成 · \(DesktopCatalog.quant(artifact)) · Metal").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer();Button("完成"){dismiss()}.disabled(job.running)
            }
            TextField(video ? "描述你要生成的视频…":"描述你要生成的图片…",text:$prompt,axis:.vertical)
                .textFieldStyle(.plain).lineLimit(4...7).padding(12).background(Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:10)).disabled(job.running)
            if let r=DesktopCatalog.mediaRecipe(artifact){
                Text("\(r.width) × \(r.height)"+(video ? " · \(r.frames) 帧 / \(r.fps) fps":"")).font(.caption).foregroundStyle(.secondary)
            }
            if highMemory{
                Text("完整权重较大，当前设备可能出现内存压力或生成失败。").font(.caption).foregroundStyle(.secondary)
                Toggle("了解内存风险，仍然尝试",isOn:$acknowledgeMemory).disabled(job.running)
            }
            if job.running{ProgressView().controlSize(.small)}
            if !job.status.isEmpty{Text(job.status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(4)}
            if let url=job.result {
                if !video,let image=NSImage(contentsOf:url){
                    Image(nsImage:image).resizable().scaledToFit().frame(maxHeight:240).frame(maxWidth:.infinity)
                }
                HStack{Button("打开结果"){NSWorkspace.shared.open(url)};Button("在 Finder 中显示"){NSWorkspace.shared.activateFileViewerSelecting([url])}}
            }
            HStack{
                if let log=job.logURL{Button("查看日志"){NSWorkspace.shared.open(log)}.buttonStyle(.link)}
                Spacer()
                if job.running{Button("停止"){job.cancel()}}
                else{Button("生成"){Task{await job.start(artifact:artifact,library:library,prompt:prompt)}}.buttonStyle(.borderedProminent).disabled(library.mediaBusy || prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || prompt.count>4000 || (highMemory && !acknowledgeMemory))}
            }
        }.padding(22).frame(width:520).interactiveDismissDisabled(job.running).onDisappear{job.cancel()}
    }
}
