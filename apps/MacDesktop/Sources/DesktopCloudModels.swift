import Foundation
import SwiftUI
import Security
import AgentRuntime

// Metadata is persisted separately. Secrets never enter UserDefaults, chat
// history, command-line arguments, or the connection agent.
struct DesktopCloudEndpoint: Codable, Identifiable, Equatable {
    var id=UUID()
    var service:String
    var endpoint:String
    var model:String
    var label:String
    var context:Int=32768
    var reasoningMode:String="unknown"
}
struct DesktopCloudPreset: Identifiable {
    let id:String
    let title:String
    let endpoint:String
    let mode:String
    static let all=[
        Self(id:"deepseek",title:"DeepSeek",endpoint:"https://api.deepseek.com",mode:"deepseek"),
        Self(id:"dashscope",title:"阿里云百炼",endpoint:"https://dashscope.aliyuncs.com/compatible-mode/v1",mode:"unknown"),
        Self(id:"minimax",title:"MiniMax",endpoint:"https://api.minimaxi.com/v1",mode:"unknown"),
        Self(id:"moonshot",title:"Kimi",endpoint:"https://api.moonshot.cn/v1",mode:"unknown"),
        Self(id:"zhipu",title:"智谱 GLM",endpoint:"https://open.bigmodel.cn/api/paas/v4",mode:"unknown"),
        Self(id:"volcengine",title:"火山方舟",endpoint:"https://ark.cn-beijing.volces.com/api/v3",mode:"unknown"),
        Self(id:"custom",title:"自定义兼容接口",endpoint:"",mode:"unknown")
    ]
}
enum DesktopSecret {
    static func query(_ id:String)->[String:Any]{
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.italk.desktop.byok",kSecAttrAccount as String:id]
    }
    static func read(_ id:String)->String?{
        var q=query(id);q[kSecReturnData as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitOne
        var value:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&value)==errSecSuccess,let data=value as? Data else{return nil}
        return String(data:data,encoding:.utf8)
    }
    static func write(_ key:String,id:String)throws{
        let q=query(id), value=[kSecValueData as String:Data(key.utf8)]
        let status=SecItemUpdate(q as CFDictionary,value as CFDictionary)
        if status==errSecItemNotFound{
            guard SecItemAdd(q.merging(value){_,new in new} as CFDictionary,nil)==errSecSuccess else{throw AgentConnectionError.protocolError("无法写入 macOS 钥匙串")}
        }else if status != errSecSuccess{throw AgentConnectionError.protocolError("无法更新 macOS 钥匙串")}
    }
    static func delete(_ id:String)throws{
        let code=SecItemDelete(query(id) as CFDictionary)
        guard code==errSecSuccess || code==errSecItemNotFound else{throw AgentConnectionError.protocolError("无法移除钥匙串凭证")}
    }
}
final class DesktopNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping @Sendable(URLRequest?)->Void){completionHandler(nil)}
}
enum DesktopHTTP {
    // A provider must not redirect credentials to another host. Loopback
    // inference is explicitly excluded from system HTTP/SOCKS proxies.
    static func session(local:Bool=false)->URLSession{
        let c=URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies=false;c.urlCache=nil;c.requestCachePolicy = .reloadIgnoringLocalCacheData
        if local {c.connectionProxyDictionary=[:]}
        return URLSession(configuration:c,delegate:DesktopNoRedirect(),delegateQueue:nil)
    }
}
@MainActor final class DesktopCloudLibrary:ObservableObject{
    @Published var configuredProviders:Set<DesktopDomesticProvider>=[]
    @Published var configurations:[DesktopDomesticProvider:DesktopProviderConfig]=[:]
    @Published private(set) var entries:[DesktopCloudEndpoint]=[]
    let defaults:UserDefaults
    let session=DesktopHTTP.session()
    var onChanged:(()->Void)?
    init(defaults:UserDefaults){
        self.defaults=defaults
        if let data=defaults.data(forKey:"italk.desktop.providerConfigurations"),let saved=try? JSONDecoder().decode([DesktopDomesticProvider:DesktopProviderConfig].self,from:data){configurations=saved}
        if let data=defaults.data(forKey:"italk.desktop.cloudEndpoints"),let saved=try? JSONDecoder().decode([DesktopCloudEndpoint].self,from:data){entries=saved}
        configuredProviders=Set(DesktopDomesticProvider.allCases.filter{DesktopSecret.read($0.keyAccount)?.isEmpty == false})
    }
    var choices:[DesktopModelChoice]{providerChoices + entries.map{DesktopModelChoice(backend:"byok",name:$0.id.uuidString)}}
    func entry(_ id:String)->DesktopCloudEndpoint?{providerEntry(id) ?? entries.first{$0.id.uuidString==id}}
    private func persist()throws{defaults.set(try JSONEncoder().encode(entries),forKey:"italk.desktop.cloudEndpoints");onChanged?()}
    static func validURL(_ text:String)->URL?{
        guard let u=URLComponents(string:text.trimmingCharacters(in:.whitespacesAndNewlines)),u.scheme=="https",let host=u.host,!host.isEmpty,u.user==nil,u.password==nil,u.query==nil,u.fragment==nil else{return nil}
        return u.url
    }
    func save(_ entry:DesktopCloudEndpoint,key:String)throws{
        guard Self.validURL(entry.endpoint) != nil,!entry.model.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,!entry.label.isEmpty,(1024...1_048_576).contains(entry.context) else{throw AgentConnectionError.protocolError("请填写有效的 HTTPS 基础地址、模型 ID 与上下文")}
        let secret=key.trimmingCharacters(in:.whitespacesAndNewlines)
        let previous=entries.first{$0.id==entry.id}
        if secret.isEmpty{
            guard let previous,previous.endpoint==entry.endpoint,DesktopSecret.read(entry.id.uuidString) != nil else{throw AgentConnectionError.protocolError("新增或更改接口地址时必须重新填写 API Key")}
        }else{try DesktopSecret.write(secret,id:entry.id.uuidString)}
        if let i=entries.firstIndex(where:{$0.id==entry.id}){entries[i]=entry}else{entries.append(entry)}
        try persist()
    }
    func remove(_ id:UUID)throws{try DesktopSecret.delete(id.uuidString);entries.removeAll{$0.id==id};try persist()}
    func provider(_ id:String,effort:String="none")throws->DirectDeepSeekProvider{
        if let (p,m)=parseProvider(id){return try directProvider(p,m,effort:effort)}
        guard let e=entry(id),let u=Self.validURL(e.endpoint),let key=DesktopSecret.read(e.id.uuidString),!key.isEmpty else{throw AgentConnectionError.protocolError("API Key 未配置或钥匙串无法访问")}
        let reasoning=reasoningConfig(id)
        let normalized=ReasoningEffortPolicy.selection(mode:reasoning.mode,levels:reasoning.levels,stored:effort)
        return DirectDeepSeekProvider(apiKey:key,modelName:e.label,modelId:e.model,reasoningEffort:normalized,baseURL:u,contextWindow:e.context,vision:false,reasoningMode:reasoning.mode,session:session)
    }
    func test(_ id:String)async throws{
        let p=try provider(id)
        var received=false,completed=false
        for try await event in p.generate(GenerationRequest(messages:[ModelMessage(role:.user,text:"Reply with OK.")],maxTokens:64,temperature:0)){
            if case .textDelta(let s)=event,!s.isEmpty{received=true}
            if case .completed=event{completed=true}
        }
        guard received && completed else{throw AgentConnectionError.protocolError("接口没有返回完整文本")}
    }
}
struct DesktopCloudSettings:View{
    @ObservedObject var store:DesktopStore
    @ObservedObject var cloud:DesktopCloudLibrary
    @State private var editing:DesktopCloudEndpoint?
    @State private var adding=false
    @State private var providerEditing:DesktopDomesticProvider?
    @State private var busy:UUID?
    @State private var status=""
    @State private var deleting:DesktopCloudEndpoint?
    var body:some View{
        VStack(alignment:.leading,spacing:24){
            SettingsNote("每家服务商配置一次 API Key，可选择多个模型。")
            ForEach([true,false],id:\.self){configured in
                let providers=DesktopDomesticProvider.allCases.filter{cloud.configured($0)==configured}
                if !providers.isEmpty{
                    SettingsGroup(configured ? "已配置服务商":"添加服务商"){
                        ForEach(Array(providers.enumerated()),id:\.element.id){index,provider in
                            if index>0{SettingsDivider()}
                            SettingsRow(icon:"key.horizontal",title:provider.name,
                                        detail:configured ? "\(cloud.config(provider).modelIDs.count) 个已选模型":"配置 API Key"){
                                Button(configured ? "管理…":"连接…"){providerEditing=provider}.disabled(store.active)
                            }
                        }
                    }
                }
            }
            SettingsGroup("旧版及自定义接口"){
                ForEach(Array(cloud.entries.enumerated()),id:\.element.id){index,entry in
                    if index>0{SettingsDivider()}
                    DesktopCloudEntryRow(
                        entry:entry,
                        selected:store.model?.backend=="byok" && store.model?.name==entry.id.uuidString,
                        disabled:store.active || busy != nil,
                        testing:busy==entry.id,
                        select:{store.chooseModel(DesktopModelChoice(backend:"byok",name:entry.id.uuidString))},
                        test:{test(entry)},
                        edit:{editing=entry},
                        remove:{deleting=entry}
                    )
                }
                if !cloud.entries.isEmpty { SettingsDivider() }
                SettingsRow(icon:"plus",title:"自定义接口"){
                    Button("添加…"){adding=true}.disabled(store.active)
                }
            }
            if !status.isEmpty{Text(status).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)}
            Text("API Key 仅保存到本机 macOS 钥匙串。选择云端模型后，对话会直接发送给该服务商并可能产生费用；不会自动把本地模型切换成云端。测试连接会发送一条简短请求。").font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item:$providerEditing){DesktopProviderEditor(cloud:cloud,provider:$0)}
        .sheet(isPresented:$adding){DesktopCloudEditor(cloud:cloud,initial:nil)}
        .sheet(item:$editing){DesktopCloudEditor(cloud:cloud,initial:$0)}
        .confirmationDialog("移除此接口和本机 API Key？",isPresented:Binding(get:{deleting != nil},set:{if !$0{deleting=nil}})){
            Button("移除",role:.destructive){if let id=deleting?.id{do{try cloud.remove(id)}catch{status=error.localizedDescription}};deleting=nil}
            Button("取消",role:.cancel){deleting=nil}
        }
    }
    private func test(_ entry:DesktopCloudEndpoint){
        busy=entry.id;status=""
        Task{
            do{try await cloud.test(entry.id.uuidString);status="连接成功："+entry.label}
            catch{status="测试失败："+String(describing:error)}
            busy=nil
        }
    }

}
private struct DesktopCloudEntryRow:View{
    let entry:DesktopCloudEndpoint
    let selected:Bool
    let disabled:Bool
    let testing:Bool
    let select:()->Void
    let test:()->Void
    let edit:()->Void
    let remove:()->Void
    var body:some View{
        HStack(spacing:10){
            DesktopCloudEntryLabel(entry:entry)
            Spacer(minLength:8)
            if testing { ProgressView().controlSize(.small) }
            Button(selected ? "已选择":"选择",action:select).disabled(disabled)
            Menu {
                Button("测试连接",action:test)
                Button("编辑…",action:edit)
                Divider()
                Button("移除",role:.destructive,action:remove)
            } label: {
                Image(systemName:"ellipsis.circle").font(.system(size:15))
            }.menuStyle(.borderlessButton).fixedSize().disabled(disabled)
        }.padding(.vertical,10).frame(minHeight:44)
    }
}
private struct DesktopCloudEntryLabel: View {
    let entry: DesktopCloudEndpoint
    private var subtitle: String {
        let host = URL(string: entry.endpoint)?.host ?? ""
        return entry.model + " · " + host
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: entry.label).font(.system(size: 13, weight: .medium))
            Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}
private struct DesktopCloudEditor:View{
    @ObservedObject var cloud:DesktopCloudLibrary
    let initial:DesktopCloudEndpoint?
    @Environment(\.dismiss) private var dismiss
    @State private var preset="custom"
    @State private var endpoint=""
    @State private var model=""
    @State private var label=""
    @State private var key=""
    @State private var context="32768"
    @State private var consent=false
    @State private var issue=""
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            Text(initial==nil ? "添加云端接口":"编辑云端接口").font(.title2.bold())
            Picker("服务商",selection:Binding(get:{preset},set:{id in
                preset=id
                if let p=DesktopCloudPreset.all.first(where:{$0.id==id}){endpoint=p.endpoint;label=p.title}
            })){ForEach(DesktopCloudPreset.all.filter{$0.id=="custom" || $0.id==initial?.service}){Text($0.title).tag($0.id)}}
            Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:10){
                GridRow{Text("API 地址");TextField("https://…",text:$endpoint)}
                GridRow{Text("模型 ID");TextField("服务商提供",text:$model)}
                GridRow{Text("显示名称");TextField("可选",text:$label)}
                GridRow{Text("API Key");SecureField(initial==nil ? "粘贴 Key":"留空保留原凭证",text:$key)}
                GridRow{Text("上下文 tokens");TextField("32768",text:$context)}
            }
            Toggle("我了解选择云端模型会将对话发送给该服务商",isOn:$consent).font(.caption)
            if !issue.isEmpty{Text(issue).font(.caption).foregroundStyle(.secondary)}
            HStack{Spacer();Button("取消"){key="";dismiss()}.keyboardShortcut(.cancelAction);Button("保存"){do{
                let p=DesktopCloudPreset.all.first{$0.id==preset}
                let m=model.trimmingCharacters(in:.whitespacesAndNewlines)
                let e=DesktopCloudEndpoint(id:initial?.id ?? UUID(),service:preset,endpoint:endpoint.trimmingCharacters(in:.whitespacesAndNewlines),model:m,label:label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? m:label,context:Int(context) ?? 0,reasoningMode:p?.mode ?? "unknown")
                try cloud.save(e,key:key);key="";dismiss()
            }catch{issue=error.localizedDescription}}.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!consent)}
        }.padding(22).frame(width:460).textFieldStyle(.roundedBorder).onAppear{
            if let e=initial{preset=e.service;endpoint=e.endpoint;model=e.model;label=e.label;context=String(e.context)}
        }.onDisappear{key=""}
    }
}
