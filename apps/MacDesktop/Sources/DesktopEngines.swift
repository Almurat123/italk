import Foundation
import SwiftUI
import AppKit
import CryptoKit
import AgentRuntime
import Metal

enum DesktopEnginePackage:String,CaseIterable,Identifiable{
    case llama, diffusion
    var id:String{rawValue}
    var title:String{self == .llama ? "llama.cpp":"stable-diffusion.cpp"}
    var folder:String{self == .llama ? "Llama":"StableDiffusion"}
    var binary:String{self == .llama ? "llama-server":"sd-cli"}
    var version:String{self == .llama ? "b13171":"d813f43"}
    var sha:String{self == .llama ? "2aabc6be47f7287c30c734c6af2118a765b8e1db17bde84af3a34c134561d84b":"1c86c0fdba77c5defd6f0c10bd995e9ef08f5d1742b039132417f24ac18315d6"}
    var url:URL{
        URL(string:self == .llama ? "https://github.com/ggml-org/llama.cpp/releases/download/b13171/llama-b13171-bin-macos-arm64.tar.gz":"https://github.com/leejet/stable-diffusion.cpp/releases/download/master-1231-d813f43/sd-master-d813f43-bin-Darwin-macOS-26.7.3-arm64.zip")!
    }
    var bundled:URL{Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/"+folder,isDirectory:true)}
    var installed:URL{FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/iTalk Desktop Native/Engines/"+folder+"/"+version,isDirectory:true)}
    var isBundled:Bool{FileManager.default.isExecutableFile(atPath:bundled.appendingPathComponent(binary).path)}
    var available:Bool{FileManager.default.isExecutableFile(atPath:executable.path)}
    var executable:URL{(isBundled ? bundled:installed).appendingPathComponent(binary)}
    var purpose:String{self == .llama ? "GGUF 对话 · 本机 Metal":"图片与视频 · 本机 Metal"}
}
@MainActor final class DesktopEngineInstaller:ObservableObject{
    @Published private(set) var installing:DesktopEnginePackage?
    @Published private(set) var status=""
    @Published private(set) var revision=0
    private var job:Task<Void,Never>?
    func install(_ p:DesktopEnginePackage,onChanged:@escaping()->Void){
        guard installing==nil,!p.available else{return}
        installing=p;status="正在下载安装包…"
        job=Task{
            defer{installing=nil;job=nil;revision+=1;onChanged()}
            let stage=FileManager.default.temporaryDirectory.appendingPathComponent("italk-engine-"+UUID().uuidString,isDirectory:true)
            defer{try? FileManager.default.removeItem(at:stage)}
            do{
                try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let (url,response)=try await URLSession.shared.download(from:p.url)
                guard (response as? HTTPURLResponse)?.statusCode==200 else{throw AgentConnectionError.protocolError("引擎下载失败")}
                let archive=stage.appendingPathComponent(p == .llama ? "engine.tar.gz":"engine.zip")
                try FileManager.default.moveItem(at:url,to:archive)
                status="正在校验 SHA-256…"
                let hash=try await Task.detached(priority:.utility){try ModelStore.sha256(of:archive)}.value
                guard hash==p.sha else{throw AgentConnectionError.protocolError("引擎安装包校验失败，已拒绝安装")}
                try Task.checkCancellation()
                status="正在安装引擎…"
                let extracted=stage.appendingPathComponent("unpacked",isDirectory:true)
                try FileManager.default.createDirectory(at:extracted,withIntermediateDirectories:true)
                // Only the exact official release archive passes the pinned digest.
                let proc=Process();proc.executableURL=URL(fileURLWithPath:p == .llama ? "/usr/bin/tar":"/usr/bin/ditto")
                proc.arguments=p == .llama ? ["-xzf",archive.path,"-C",extracted.path]:["-x","-k",archive.path,extracted.path]
                proc.standardOutput=FileHandle.nullDevice;proc.standardError=FileHandle.nullDevice
                try proc.run()
                while proc.isRunning{try? await Task.sleep(for:.milliseconds(100))}
                guard proc.terminationStatus==0 else{throw AgentConnectionError.protocolError("引擎解压失败")}
                try Task.checkCancellation()
                let source=p == .llama ? extracted.appendingPathComponent("llama-b13171"):extracted
                guard FileManager.default.isExecutableFile(atPath:source.appendingPathComponent(p.binary).path) else{throw AgentConnectionError.protocolError("安装包缺少推理引擎")}
                try FileManager.default.createDirectory(at:p.installed.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                if FileManager.default.fileExists(atPath:p.installed.path){try FileManager.default.removeItem(at:p.installed)}
                try FileManager.default.moveItem(at:source,to:p.installed)
                status="安装完成，可进行引擎检测。"
            }catch is CancellationError{status="已取消安装"}
            catch{status=error.localizedDescription}
        }
    }
    func cancel(){job?.cancel()}
}
struct DesktopEngineSettings:View{
    @ObservedObject var store:DesktopStore
    @StateObject private var installer=DesktopEngineInstaller()
    @State private var testing:String?
    @State private var result=""
    var body:some View{
        VStack(alignment:.leading,spacing:24){
            SettingsNote("引擎与权重分开管理。App 内置引擎可直接使用，缺少的引擎可单独安装。")
            SettingsGroup("内置引擎"){
                engineRow("MLX","Apple Silicon 对话与视觉","App 内置",icon:"cpu",ready:MTLCreateSystemDefaultDevice() != nil)
                SettingsDivider()
                engineRow("NeuralSpeech","MeloTTS / VITS · 本机语音","App 内置",icon:"waveform",ready:true)
                SettingsDivider()
                engineRow("SpeechAnalyzer","macOS 本机语音识别","系统内置 · 语言资源按需安装",icon:"mic",ready:true)
            }
            SettingsGroup("可选引擎"){
            ForEach(Array(DesktopEnginePackage.allCases.enumerated()),id:\.element.id){index,p in
                if index>0{SettingsDivider()}
                HStack(spacing:10){
                    VStack(alignment:.leading,spacing:5){
                        Text(p.title).font(.system(size:13,weight:.semibold))
                        Text(p.purpose+" · "+p.version).font(.caption).foregroundStyle(.secondary)
                        SettingsStatus(text:p.available ? (p.isBundled ? "App 内置":"已安装"):"未安装",positive:p.available)
                    }
                    Spacer()
                    if installer.installing==p{Button("取消"){installer.cancel()}}
                    else if p.available{
                        Button(testing==p.id ? "检测中…":"检测"){test(p)}.disabled(testing != nil || store.active)
                    }else{Button("安装引擎"){installer.install(p){store.library.refreshCompatibility();store.library.onChanged?()}}.disabled(installer.installing != nil || store.active)}
                }.padding(.vertical,10)
            }
            }
            if installer.installing != nil{ProgressView().controlSize(.small)}
            if !installer.status.isEmpty{Text(installer.status).font(.caption).foregroundStyle(.secondary)}
            if !result.isEmpty{Text(result).font(.caption).foregroundStyle(.secondary)}
            SettingsGroup("其他语音架构"){
                engineRow("MLX Audio","Qwen3-TTS","适配尚未完成",icon:"waveform",ready:false)
                SettingsDivider()
                engineRow("Fun-ASR","Fun-ASR Nano GGUF","适配尚未完成",icon:"mic",ready:false)
            }
            Text("安装包使用固定版本和 SHA-256 校验；单独下载入口目前为官方 GitHub 发布源，国内直连可用性未验证。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func engineRow(_ title:String,_ detail:String,_ state:String,icon:String,ready:Bool)->some View{
        SettingsRow(icon:icon,title:title,detail:detail){
            SettingsStatus(text:state,positive:ready)
        }
    }
    private func test(_ p:DesktopEnginePackage){
        testing=p.id;result=""
        Task{
            let valid=await Task.detached(priority:.utility){()->Bool in
                let proc=Process();proc.executableURL=p.executable;proc.arguments=p == .llama ? ["--version"]:["--list-devices"]
                proc.standardOutput=FileHandle.nullDevice;proc.standardError=FileHandle.nullDevice
                do{try proc.run();proc.waitUntilExit();return proc.terminationStatus==0}catch{return false}
            }.value
            result=p.title+(valid ? " 引擎启动成功（非完整模型推理验收）":" 引擎启动失败")
            testing=nil
        }
    }
}
