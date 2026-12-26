import Foundation
import Darwin
import AgentRuntime

enum DesktopGGUFEngine {
    static var executable:URL { DesktopEnginePackage.llama.executable }
    static var available:Bool { FileManager.default.isExecutableFile(atPath:executable.path) }
    static func reservePort() throws -> UInt16 {
        let fd=Darwin.socket(AF_INET,SOCK_STREAM,0)
        guard fd>=0 else{throw AgentConnectionError.protocolError("无法分配本机推理端口")}
        defer{Darwin.close(fd)}
        var addr=sockaddr_in()
        addr.sin_len=UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family=sa_family_t(AF_INET)
        addr.sin_addr.s_addr=inet_addr("127.0.0.1")
        let bound=withUnsafePointer(to:&addr){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
        guard bound==0 else{throw AgentConnectionError.protocolError("无法绑定本机推理端口")}
        var len=socklen_t(MemoryLayout<sockaddr_in>.size)
        let got=withUnsafeMutablePointer(to:&addr){$0.withMemoryRebound(to:sockaddr.self,capacity:1){getsockname(fd,$0,&len)}}
        guard got==0 else{throw AgentConnectionError.protocolError("无法获取本机推理端口")}
        return UInt16(bigEndian:addr.sin_port)
    }
}

final class DesktopGGUFProvider: ModelProvider, @unchecked Sendable {
    let descriptor:ModelDescriptor
    private let child:Process
    private let client:DirectDeepSeekProvider
    private let work:URL
    private let session:URLSession
    private init(descriptor:ModelDescriptor,child:Process,client:DirectDeepSeekProvider,work:URL,session:URLSession){
        self.descriptor=descriptor;self.child=child;self.client=client;self.work=work;self.session=session
    }
    static func launch(artifact:ModelArtifact,directory:URL) async throws -> DesktopGGUFProvider {
        guard DesktopGGUFEngine.available else{throw AgentConnectionError.protocolError("请先安装 llama.cpp 推理引擎")}
        guard let file=artifact.files.filter({$0.name.hasSuffix(".gguf") && !$0.name.contains("mmproj")}).sorted(by:{$0.name<$1.name}).first else{throw AgentConnectionError.protocolError("GGUF 模型文件不存在")}
        let model=directory.appendingPathComponent(file.name)
        let work=FileManager.default.temporaryDirectory.appendingPathComponent("italk-gguf-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let key=UUID().uuidString+UUID().uuidString
        let keyFile=work.appendingPathComponent("local-auth")
        try Data(key.utf8).write(to:keyFile,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:keyFile.path)
        let port=try DesktopGGUFEngine.reservePort()
        let base=URL(string:"http://127.0.0.1:\(port)")!
        let session=DesktopHTTP.session(local:true)
        let p=Process()
        p.executableURL=DesktopGGUFEngine.executable
        p.currentDirectoryURL=work
        p.arguments=["--model",model.path,"--host","127.0.0.1","--port",String(port),"--api-key-file",keyFile.path,"--alias",artifact.id,"--ctx-size",String(artifact.contextTokens),"--parallel","1","--jinja","--offline","--no-webui","--log-disable"]
        p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        do {
            try p.run()
            let until=Date().addingTimeInterval(120)
            var ready=false
            while Date()<until && p.isRunning{
                try Task.checkCancellation()
                var req=URLRequest(url:base.appendingPathComponent("health"))
                req.timeoutInterval=2;req.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")
                if let (_,r)=try? await session.data(for:req), (r as? HTTPURLResponse)?.statusCode==200 {ready=true;break}
                try await Task.sleep(for:.milliseconds(350))
            }
            guard ready,p.isRunning else{throw AgentConnectionError.protocolError("GGUF 权重加载失败或超时，请检查模型架构和可用内存")}
            let c=DirectDeepSeekProvider(apiKey:key,modelName:artifact.displayName,modelId:artifact.id,baseURL:base.appendingPathComponent("v1"),contextWindow:artifact.contextTokens,vision:false,session:session)
            // Keep the shared SSE transport, but identify this provider as local.
            let d=ModelDescriptor(id:"gguf/"+artifact.id,kind:.localDownloaded,displayName:artifact.displayName,capabilities:ProviderCapabilities(contextWindow:artifact.contextTokens,toolCalling:.native,structuredOutput:false,maxAutonomy:artifact.maxAutonomy,worksOffline:true,sendsContentOffDevice:false,estimatedResidentBytes:artifact.residentBytes))
            return DesktopGGUFProvider(descriptor:d,child:p,client:c,work:work,session:session)
        }catch{
            if p.isRunning{p.terminate()}
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at:work)
            throw error
        }
    }
    func prepare(progress:@Sendable (PreparationState)->Void) async throws{
        guard child.isRunning else{throw ProviderError.notPrepared}
        progress(.ready)
    }
    func generate(_ request:GenerationRequest)->AsyncThrowingStream<GenerationEvent,Error>{client.generate(request)}
    func unload() async {
        session.invalidateAndCancel()
        if child.isRunning{child.terminate()}
        for _ in 0..<25{if !child.isRunning{break};try? await Task.sleep(for:.milliseconds(80))}
        if child.isRunning{Darwin.kill(child.processIdentifier,SIGKILL)}
        try? FileManager.default.removeItem(at:work)
    }
    deinit{
        if child.isRunning{child.terminate()}
        session.invalidateAndCancel()
        try? FileManager.default.removeItem(at:work)
    }
}
