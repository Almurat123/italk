import Foundation
import AppKit
import AVFoundation
import AgentRuntime

struct DesktopImageModelDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let shortName: String
    let providerLabel: String
    let badge: String
    let summary: String
    let supportsEditing: Bool
    let supportsStreaming: Bool
    let supportedAspectRatios: [String]
    var service: DesktopDomesticProvider {
        if id == "glm-image" { return .zhipu }
        if id == "MiniMax-H3-Image" { return .minimax }
        if id.hasPrefix("doubao-seedream-") { return .volcengine }
        return .dashscope
    }
}

enum DesktopImageModelCatalog {
    private static let seedreamFlashId = "qwen-image-3.0"
    private static let qwenImageTurboId = "qwen-image-3.0-pro"

    static let defaultGenerationId = seedreamFlashId
    static let defaultEditId = seedreamFlashId
    static var defaultModel: DesktopImageModelDescriptor { all.first { $0.id == defaultGenerationId }! }

    static let all: [DesktopImageModelDescriptor] = [
        DesktopImageModelDescriptor(id: "MiniMax-H3-Image", displayName: "MiniMax H3 Image", shortName: "H3 Image", providerLabel: "MiniMax", badge: "文生图 / 图生图", summary: "支持文字生成和参考图编辑", supportsEditing: true, supportsStreaming: false, supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]),
        DesktopImageModelDescriptor(id: "doubao-seedream-4-0-260415", displayName: "火山方舟 Seedream 4.0", shortName: "Seedream 4.0", providerLabel: "火山方舟", badge: "文生图 / 图生图", summary: "支持文字生成和参考图编辑", supportsEditing: true, supportsStreaming: false, supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]),
        DesktopImageModelDescriptor(
            id: seedreamFlashId,
            displayName: "通义千问 Qwen Image 3.0",
            shortName: "Qwen Image 3.0",
            providerLabel: "阿里云百炼",
            badge: "文生图 / 图生图",
            summary: "支持文字生成图片和参考图编辑",
            supportsEditing: true,
            supportsStreaming: false,
            supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]
        ),
        DesktopImageModelDescriptor(id: "glm-image", displayName: "智谱 GLM-Image", shortName: "GLM-Image", providerLabel: "智谱",
            badge: "文生图", summary: "智谱图像生成模型", supportsEditing: false, supportsStreaming: false,
            supportedAspectRatios: ["1:1", "16:9", "9:16"]),
        DesktopImageModelDescriptor(
            id: qwenImageTurboId,
            displayName: "通义千问 Qwen Image 3.0 Pro",
            shortName: "Qwen Image 3.0 Pro",
            providerLabel: "阿里通义",
            badge: "文生图 / 图生图",
            summary: "阿里通义极速图像模型，中文语义理解强，支持图生图与多轮编辑",
            supportsEditing: true,
            supportsStreaming: false,
            supportedAspectRatios: ["1:1", "3:4", "4:3", "16:9", "9:16"]
        ),
    ]

    static let editCapable: [DesktopImageModelDescriptor] = all.filter(\.supportsEditing)

    static func model(for id: String) -> DesktopImageModelDescriptor? {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonicalID = switch normalized {
        case "qwen-image-3.0": seedreamFlashId
        case "qwen", "qwen-image", "wanxiang": qwenImageTurboId
        default: normalized
        }
        return all.first { $0.id.lowercased() == canonicalID }
    }

}
struct DesktopVideoModelDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let shortName: String
    let providerLabel: String
    let priceLabel: String
    let badge: String
    let summary: String
    let supportsImageToVideo: Bool
    let supportsLastFrame: Bool
    let supportsAudio: Bool
    let defaultResolution: String
    let supportedResolutions: [String]
    let defaultDuration: Int
    let supportedDurations: [Int]
    let supportedAspectRatios: [String]
    var service: DesktopDomesticProvider {
        if id == "cogvideox-3" { return .zhipu }
        if id == "MiniMax-H3" { return .minimax }
        if id.hasPrefix("doubao-seedance-") { return .volcengine }
        return .dashscope
    }
}

enum DesktopVideoModelCatalog {
    private static let wan30Id = "wan3.0-video"

    static let defaultModelId = wan30Id
    static var defaultModel: DesktopVideoModelDescriptor { all.first { $0.id == defaultModelId }! }

    // The mainland China pickers and generation requests share this catalog.
    static let all: [DesktopVideoModelDescriptor] = [
        DesktopVideoModelDescriptor(id: "MiniMax-H3", displayName: "MiniMax H3", shortName: "H3", providerLabel: "MiniMax", priceLabel: "按 MiniMax 价格计费", badge: "首尾帧 · 含音效", summary: "支持文字和首尾帧生成视频", supportsImageToVideo: true, supportsLastFrame: true, supportsAudio: true, defaultResolution: "768p", supportedResolutions: ["768p", "2k"], defaultDuration: 5, supportedDurations: Array(4...15), supportedAspectRatios: ["16:9", "9:16", "1:1", "4:3", "3:4"]),
        DesktopVideoModelDescriptor(id: "doubao-seedance-2-5-260628", displayName: "火山方舟 Seedance 2.5", shortName: "Seedance 2.5", providerLabel: "火山方舟", priceLabel: "按火山方舟价格计费", badge: "首尾帧 · 含音效", summary: "支持文字和首尾帧生成视频", supportsImageToVideo: true, supportsLastFrame: true, supportsAudio: true, defaultResolution: "720p", supportedResolutions: ["720p", "1080p"], defaultDuration: 5, supportedDurations: [5, 10], supportedAspectRatios: ["16:9", "9:16", "1:1", "4:3", "3:4"]),
        DesktopVideoModelDescriptor(
            id: wan30Id,
            displayName: "通义万相 Wan 3.0",
            shortName: "Wan 3.0",
            providerLabel: "阿里通义",
            priceLabel: "按百炼价格计费",
            badge: "首尾帧 · 含音效",
            summary: "阿里通义视频生成模型，画面稳定且支持 480p/720p/1080p 与首尾帧控制",
            supportsImageToVideo: true,
            supportsLastFrame: true,
            supportsAudio: true,
            defaultResolution: "480p",
            supportedResolutions: ["480p", "720p", "1080p"],
            defaultDuration: 5,
            supportedDurations: [3, 4, 5, 6, 8, 10],
            supportedAspectRatios: ["16:9", "9:16", "1:1", "4:3", "3:4"]
        ),
        DesktopVideoModelDescriptor(id: "cogvideox-3", displayName: "智谱 CogVideoX-3", shortName: "CogVideoX-3",
            providerLabel: "智谱", priceLabel: "按智谱价格计费", badge: "首尾帧 · 含音效",
            summary: "支持文字、首帧和首尾帧视频生成", supportsImageToVideo: true, supportsLastFrame: true, supportsAudio: true,
            defaultResolution: "720p", supportedResolutions: ["720p", "1080p"], defaultDuration: 5, supportedDurations: [5, 10],
            supportedAspectRatios: ["16:9", "9:16", "1:1"]),
    ]

    static func model(for id: String) -> DesktopVideoModelDescriptor? {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonicalID = switch normalized {
        case "wan", "qwen", "alibaba": wan30Id
        default: normalized
        }
        return all.first { $0.id.lowercased() == canonicalID }
    }
}


struct DesktopMediaOptions {
    var ratio = "1:1"
    var resolution = "720p"
    var duration = 5
    var audio = true
}

extension DesktopModelChoice {
    var isCloudMedia:Bool { backend == "cloudImage" || backend == "cloudVideo" }
    var isLocalMedia:Bool { backend == "localImage" || backend == "localVideo" }
    var isMedia:Bool { isCloudMedia || isLocalMedia }
    var isVideo:Bool { backend == "cloudVideo" || backend == "localVideo" }
}

extension DesktopCloudLibrary {
    var mediaChoices:[DesktopModelChoice] {
        let images = DesktopImageModelCatalog.all.filter { configured($0.service) }.map {
            DesktopModelChoice(backend:"cloudImage",name:$0.service.rawValue + ":" + $0.id)
        }
        let videos = DesktopVideoModelCatalog.all.filter { configured($0.service) }.map {
            DesktopModelChoice(backend:"cloudVideo",name:$0.service.rawValue + ":" + $0.id)
        }
        return images + videos
    }
    func mediaTitle(_ choice:DesktopModelChoice)->String {
        guard let (_,id)=parseProvider(choice.name) else{return choice.name}
        return choice.isVideo ? DesktopVideoModelCatalog.all.first{$0.id==id}?.displayName ?? id : DesktopImageModelCatalog.all.first{$0.id==id}?.displayName ?? id
    }
}

@MainActor final class DesktopCloudMedia {
    private let session=DesktopHTTP.session()
    private let downloadSession=DesktopHTTP.session()
    private func request(_ url:URL,key:String,method:String="GET",body:[String:Any]?=nil,asynchronous:Bool=false,timeout:Double=60)throws->URLRequest {
        var r=URLRequest(url:url)
        r.httpMethod=method;r.timeoutInterval=timeout
        r.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")
        r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if asynchronous{r.setValue("enable",forHTTPHeaderField:"X-DashScope-Async")}
        if let body{r.httpBody=try JSONSerialization.data(withJSONObject:body)}
        return r
    }
    private func json(_ r:URLRequest)async throws->[String:Any]{
        let (data,response)=try await session.data(for:r)
        guard let http=response as? HTTPURLResponse,(200..<300).contains(http.statusCode) else{
            throw AgentConnectionError.protocolError("服务商请求失败（HTTP "+String((response as? HTTPURLResponse)?.statusCode ?? 0)+"）")
        }
        guard let object=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw AgentConnectionError.protocolError("服务商响应格式无效")}
        return object
    }
    private func resultURL(_ raw:String)throws->URL{
        guard let c=URLComponents(string:raw),c.scheme=="https",let host=c.host,!host.isEmpty,c.user==nil,c.password==nil,let u=c.url else{throw AgentConnectionError.protocolError("服务商返回不安全的媒体地址")}
        return u
    }
    private func imageBytes(_ item:[String:Any])async throws->Data {
        if let b64=item["b64_json"] as? String,let data=Data(base64Encoded:b64.components(separatedBy:",").last ?? b64,options:.ignoreUnknownCharacters),!data.isEmpty{return data}
        guard let raw=item["url"] as? String else{throw AgentConnectionError.protocolError("没有返回图片")}
        if raw.hasPrefix("data:image/"),let comma=raw.firstIndex(of:","),let data=Data(base64Encoded:String(raw[raw.index(after:comma)...]),options:.ignoreUnknownCharacters),!data.isEmpty{return data}
        let url=try resultURL(raw)
        let (data,response)=try await downloadSession.data(from:url)
        guard let http=response as? HTTPURLResponse,(200..<300).contains(http.statusCode),!data.isEmpty else{throw AgentConnectionError.protocolError("下载图片失败")}
        return data
    }
    func image(model:DesktopImageModelDescriptor,key:String,prompt:String,ratio:String,refs:[Data],destination:URL)async throws->URL{
        guard model.supportedAspectRatios.contains(ratio),refs.isEmpty || model.supportsEditing else{throw AgentConnectionError.protocolError("模型不支持所选比例或参考图")}
        var body:[String:Any]=["model":model.id,"prompt":prompt,"size":["1:1":"1024x1024","3:4":"768x1024","4:3":"1024x768","16:9":"1280x720","9:16":"720x1280"][ratio] ?? "1024x1024","n":1,"response_format":"b64_json"]
        if model.service == .zhipu{
            body=["model":model.id,"prompt":prompt,"size":["1:1":"1280x1280","16:9":"1728x960","9:16":"960x1728"][ratio] ?? "1280x1280"]
        }else if model.service == .minimax{
            body=["model":model.id,"prompt":prompt,"size":"auto","aspect_ratio":ratio,"area":"1K","n":1,"response_format":"b64_json"]
        }else if model.service == .volcengine{
            body=["model":model.id,"prompt":prompt,"size":["1:1":"2048x2048","3:4":"1728x2304","4:3":"2304x1728","16:9":"2560x1440","9:16":"1440x2560"][ratio] ?? "2048x2048","response_format":"b64_json","watermark":false]
        }
        if !refs.isEmpty{
            let images=refs.prefix(3).map{"data:image/jpeg;base64,"+$0.base64EncodedString()}
            if model.service == .minimax{body["images"]=images.map{["image_url":$0]}}else{body["image"]=images}
        }
        let endpoint=model.service.baseURL.appending(path:model.service == .minimax && !refs.isEmpty ? "images/edits":"images/generations")
        let r=try request(endpoint,key:key,method:"POST",body:body,timeout:650)
        let (bytes,response)=try await session.bytes(for:r)
        guard let http=response as? HTTPURLResponse,(200..<300).contains(http.statusCode) else{throw AgentConnectionError.protocolError("图片请求失败（HTTP "+String((response as? HTTPURLResponse)?.statusCode ?? 0)+"）")}
        var output:Data?
        if (http.value(forHTTPHeaderField:"Content-Type") ?? "").lowercased().contains("text/event-stream"){
            for try await raw in bytes.lines{
                try Task.checkCancellation()
                guard raw.hasPrefix("data:") else{continue}
                let line=String(raw.dropFirst(5)).trimmingCharacters(in:.whitespaces)
                guard let data=line.data(using:.utf8),let obj=try? JSONSerialization.jsonObject(with:data) as? [String:Any] else{continue}
                let kind=obj["type"] as? String ?? ""
                if kind=="error" || obj["error"] != nil{throw AgentConnectionError.protocolError("服务商流式生成失败")}
                if kind.contains("partial_image") || obj["partial_image_index"] != nil{continue}
                if let first=(obj["data"] as? [[String:Any]])?.first{output=try await imageBytes(first)}
                else if kind.contains("completed"){output=try await imageBytes(obj)}
            }
        }else{
            var buffer=Data()
            for try await byte in bytes{
                buffer.append(byte)
                guard buffer.count<=64*1024*1024 else{throw AgentConnectionError.protocolError("图片响应过大")}
            }
            guard let obj=try JSONSerialization.jsonObject(with:buffer) as? [String:Any],let first=(obj["data"] as? [[String:Any]])?.first else{throw AgentConnectionError.protocolError("没有返回有效图片数据")}
            output=try await imageBytes(first)
        }
        try Task.checkCancellation()
        guard let output,let bitmap=NSBitmapImageRep(data:output),let png=bitmap.representation(using:.png,properties:[:]) else{throw AgentConnectionError.protocolError("输出不是有效图片")}
        try png.write(to:destination,options:.atomic)
        return destination
    }
    func video(model:DesktopVideoModelDescriptor,key:String,prompt:String,options:DesktopMediaOptions,refs:[Data],destination:URL,status:@escaping(String)->Void)async throws->URL{
        let ratio=options.ratio,res=options.resolution,dur=options.duration
        guard model.supportedAspectRatios.contains(ratio),model.supportedResolutions.contains(res),model.supportedDurations.contains(dur),refs.isEmpty || model.supportsImageToVideo,refs.count<=1 || model.supportsLastFrame else{throw AgentConnectionError.protocolError("视频参数或参考帧不受当前模型支持")}
        let dataURLs=refs.prefix(2).map{"data:image/jpeg;base64,"+$0.base64EncodedString()}
        var input:[String:Any]=["prompt":prompt]
        if !refs.isEmpty{input["media"]=dataURLs.enumerated().map{["type":$0.offset==0 ? "first_frame":"last_frame","url":$0.element]}}
        var body:[String:Any]=["model":model.id,"input":input,"parameters":["ratio":refs.isEmpty ? ratio:"adaptive","resolution":res.uppercased(),"duration":dur,"audio":options.audio]]
        if model.service == .zhipu{
            let size=ratio=="1:1" ? "1024x1024":ratio=="9:16" ? (res=="1080p" ? "1080x1920":"720x1280"):(res=="1080p" ? "1920x1080":"1280x720")
            body=["model":model.id,"prompt":String(prompt.suffix(512)),"size":size,"duration":dur,"with_audio":options.audio]
            if refs.count==1{body["image_url"]=refs[0].base64EncodedString()}else if refs.count==2{body["image_url"]=refs.map{$0.base64EncodedString()}}
        }else if model.service == .volcengine || model.service == .minimax{
            var content:[[String:Any]]=[["type":"text","text":prompt]]
            for (index,url) in dataURLs.enumerated(){content.append(["type":"image_url","image_url":["url":url],"role":index==0 ? "first_frame":"last_frame"])}
            body=["model":model.id,"content":content,"ratio":refs.isEmpty ? ratio:"adaptive","resolution":model.service == .minimax ? res.uppercased():res.lowercased(),"duration":dur,"generate_audio":options.audio]
        }
        let endpoint:URL
        switch model.service{
        case .zhipu:endpoint=model.service.baseURL.appending(path:"videos/generations")
        case .volcengine:endpoint=model.service.baseURL.appending(path:"contents/generations/tasks")
        case .minimax:endpoint=URL(string:"https://api.minimax.cn/v2/video_generation")!
        default:endpoint=URL(string:"https://dashscope.aliyuncs.com/api/v1/services/aigc/video-generation/video-synthesis")!
        }
        status("正在提交视频任务")
        let submitted=try await json(request(endpoint,key:key,method:"POST",body:body,asynchronous:model.service == .dashscope))
        let taskID:String?
        switch model.service{
        case .zhipu,.volcengine:taskID=submitted["id"] as? String
        case .minimax:taskID=submitted["task_id"] as? String
        default:taskID=(submitted["output"] as? [String:Any])?["task_id"] as? String
        }
        guard let id=taskID,id.range(of:"^[A-Za-z0-9-]+$",options:.regularExpression) != nil else{throw AgentConnectionError.protocolError("服务商未返回任务 ID")}
        status("服务商已接受任务 · "+id)
        let polling:URL
        switch model.service{
        case .zhipu:polling=model.service.baseURL.appending(path:"async-result/"+id)
        case .volcengine:polling=model.service.baseURL.appending(path:"contents/generations/tasks/"+id)
        case .minimax:polling=URL(string:"https://api.minimax.cn/v2/query/video_generation/"+id)!
        default:polling=URL(string:"https://dashscope.aliyuncs.com/api/v1/tasks/"+id)!
        }
        let deadline=Date().addingTimeInterval(1200)
        var result:URL?
        while Date()<deadline{
            try await Task.sleep(for:.seconds(model.service == .minimax ? 10:4))
            try Task.checkCancellation()
            let (data,response)=try await session.data(for:request(polling,key:key))
            guard let http=response as? HTTPURLResponse else{continue}
            if http.statusCode==429 || http.statusCode>=500{continue}
            guard (200..<300).contains(http.statusCode),let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw AgentConnectionError.protocolError("视频任务查询失败")}
            let out=model.service == .minimax ? obj["task"] as? [String:Any] ?? [:]:model.service == .dashscope ? obj["output"] as? [String:Any] ?? [:]:obj
            let state=((out["task_status"] as? String) ?? (out["status"] as? String) ?? "").lowercased()
            if ["completed","succeeded","success"].contains(state){
                let raw:String?
                switch model.service{
                case .zhipu:raw=(out["video_result"] as? [[String:Any]])?.first?["url"] as? String
                case .minimax:raw=(out["content"] as? [String:Any])?["url"] as? String
                case .volcengine:raw=(out["content"] as? [String:Any])?["video_url"] as? String
                default:raw=out["video_url"] as? String
                }
                guard let raw else{throw AgentConnectionError.protocolError("服务商未返回视频地址")}
                result=try resultURL(raw);break
            }
            if ["failed","fail","cancelled","expired"].contains(state){throw AgentConnectionError.protocolError("视频任务状态："+state)}
            if let progress=obj["progress"] as? Double,progress.isFinite,progress>0{
                status("正在生成视频 · "+String(Int(min(99,max(1,progress<=1 ? progress*100:progress))))+"%")
            }else{status(state=="pending" || state=="queued" ? "视频排队中":"正在渲染视频")}
        }
        guard let result else{throw AgentConnectionError.protocolError("视频任务等待超时；服务商任务可能仍在运行。")}
        status("正在下载视频")
        // Separate session, no Authorization header or cookies from provider requests.
        let (temp,response)=try await downloadSession.download(from:result)
        guard let http=response as? HTTPURLResponse,(200..<300).contains(http.statusCode),((try? temp.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)>1024 else{throw AgentConnectionError.protocolError("视频下载失败")}
        try Task.checkCancellation()
        try FileManager.default.moveItem(at:temp,to:destination)
        let asset=AVURLAsset(url:destination)
        guard try await asset.load(.isPlayable) else{try? FileManager.default.removeItem(at:destination);throw AgentConnectionError.protocolError("视频无法播放")}
        return destination
    }
}
