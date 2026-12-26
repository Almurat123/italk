import SwiftUI
import AppKit
import CryptoKit
import AgentRuntime
import Translation
import NaturalLanguage

// The catalog, package verifier and store are shared with iOS in AgentRuntime.
extension DesktopSkillLibrary {
    convenience init(defaults: UserDefaults = desktopNativePreferences()) {
        self.init(root: AgentSocket.stateDirectory.appendingPathComponent("skills", isDirectory: true), defaults: defaults)
    }
    func openFolder() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }
}

// Native settings view; all install and remove operations are explicit and the
// preview is inline, so Settings remains a normal closeable macOS window.
struct DesktopSkillCenter:View {
    @ObservedObject var store:DesktopStore
    @ObservedObject var library:DesktopSkillLibrary
    @State private var tab="installed"
    @State private var search=""
    @State private var category="all"
    @State private var sort="trending"
    @State private var rows:[DesktopMarketSkill]=[]
    @State private var cursor:String?
    @State private var loading=false
    @State private var issue:String?
    @State private var selected:DesktopSkillPreview?
    @State private var busy=false
    @State private var work:Task<Void,Never>?
    @State private var refreshID=0
    @State private var removeTarget:DesktopSkillManifest?
    @State private var toolsSearch=""
    @State private var installedSearch=""
    @State private var importingLink=false
    @State private var githubLink=""
    @AppStorage("italk.skills.marketSource", store: desktopNativePreferences()) private var marketSource="auto"
    @AppStorage("italk.skills.autoChinese", store: desktopNativePreferences()) private var autoChinese=true
    @State private var actualSource="global"
    @State private var translations:[String:String]=[:]
    @State private var translationStatus=""
    @State private var translationRefresh=0
    @State private var documentTranslation:String?
    @State private var documentTranslationID:String?
    @State private var documentTranslationTask:Task<Void,Never>?
    @State private var documentTranslating=false
    @State private var documentTranslationError:String?
    private let english=Locale.Language(identifier:"en")
    private let chinese=Locale.Language(identifier:"zh-Hans")
    private var locked:Bool{store.active || store.runningTasks>0 || busy}
    private var queryKey:String { [tab,search,category,sort,marketSource,String(refreshID)].joined(separator:"|") }
    private var translationTexts:[String]{
        var result=rows.flatMap{[$0.displayName,$0.summary ?? ""]}
        result += library.installed.flatMap{[$0.name,$0.summary]}
        if let p=selected{result += [p.manifest.name,p.manifest.summary]}
        if tab=="tools"{result += store.agentToolInventory.map(\.detail)}
        return Array(Set(result.filter{!$0.isEmpty && $0.count<=2500})).sorted()
    }
    private let categories=[("all","全部"),("creative","创意设计"),("development","开发"),("productivity","效率"),("automation","自动化"),("research","研究"),("knowledge","知识"),("communication","通信"),("integrations","集成"),("agents","智能体"),("operations","运维"),("security","安全"),("finance","金融"),("lifestyle","生活"),("other","其他")]
    var body:some View{
        VStack(spacing:0){
            VStack(alignment:.leading,spacing:12){
            HStack(alignment:.center,spacing:14){
                VStack(alignment:.leading,spacing:4){
                    Text("发现技能、扩展模型的能力，管理真实可用的工具。").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu{
                    Button("导入本地技能目录…"){chooseFolder()}.disabled(locked)
                    Button("从 GitHub Raw 导入…"){selected=nil;importingLink=true}.disabled(locked)
                    Button("打开共享技能目录"){library.openFolder()}
                    Button("刷新"){library.reload();refreshID+=1;Task{await store.refresh()}}
                }label:{Image(systemName:"ellipsis.circle").font(.system(size:17))}
                .menuStyle(.borderlessButton).fixedSize()
            }
            Picker("",selection:$tab){
                Text("已安装").tag("installed")
                Text("技能市场").tag("market")
                Text("工具").tag("tools")
            }.pickerStyle(.segmented).labelsHidden()
            if !importingLink && selected == nil {
                if tab=="market" { marketFilters }
                else if tab=="installed" {
                    DesktopSettingsSearchField(placeholder:"筛选已安装技能",text:$installedSearch).frame(height:25)
                } else {
                    DesktopSettingsSearchField(placeholder:"搜索工具 ID、功能",text:$toolsSearch).frame(height:25)
                }
            }
            }.modifier(SettingsContentWidth(top:16,bottom:12))
            Divider()
            ScrollView {
            VStack(alignment:.leading,spacing:18){
            if let issue{
                HStack(alignment:.top,spacing:8){
                    Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                    Text(issue).font(.caption).textSelection(.enabled)
                    Spacer()
                    Button{self.issue=nil}label:{Image(systemName:"xmark")}.buttonStyle(.plain)
                }.padding(10).background(Color.orange.opacity(0.07),in:RoundedRectangle(cornerRadius:9))
            }
            if importingLink{
                VStack(alignment:.leading,spacing:10){
                    Text("从 GitHub 导入 SKILL.md").font(.headline)
                    TextField("https://raw.githubusercontent.com/…/SKILL.md",text:$githubLink).textFieldStyle(.roundedBorder)
                    Text("仅导入此文档。含参考文件或脚本的技能，请先在 Finder 中准备完整技能目录，再选择本地导入。").font(.caption).foregroundStyle(.secondary)
                    HStack{
                        Button("取消"){importingLink=false;githubLink=""}.disabled(busy)
                        Spacer()
                        Button("预览"){
                            start{do{selected=try await DesktopSkillMarket.githubPreview(githubLink);importingLink=false;githubLink=""}catch{issue=error.localizedDescription}}
                        }.buttonStyle(.borderedProminent).disabled(locked || githubLink.isEmpty)
                    }
                }.padding(.vertical,10)
            }else if let selected{
                preview(selected)
            }else if tab=="market"{
                market
            }else if tab=="installed"{
                installed
            }else{
                tools
            }
            }.modifier(SettingsContentWidth(top:14))
            }.scrollIndicators(.automatic)
        }.task(id:queryKey){
            if tab=="tools"{
                do{try await store.refreshAgentTools()}catch{if !Task.isCancelled{issue=error.localizedDescription}}
                return
            }
            guard tab=="market" else{return}
            if !search.isEmpty{try? await Task.sleep(for:.milliseconds(450))}
            guard !Task.isCancelled else{return}
            await loadMarket()
        }.task(id:translationTexts + [String(autoChinese),String(translationRefresh)]){
            guard autoChinese else{translationStatus="";return}
            await translateAvailable()
        }.onAppear{
            library.reload()
            translations=desktopNativePreferences().dictionary(forKey:"italk.skills.zhCache.v1") as? [String:String] ?? [:]
        }
         .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in
             translationRefresh+=1
         }
         .onDisappear{work?.cancel();cancelDocumentTranslation()}
         .onChange(of:selected?.id){_,_ in cancelDocumentTranslation()}
         .onChange(of:tab){_,_ in if !busy{selected=nil;issue=nil}}
         .confirmationDialog("卸载此技能？",isPresented:Binding(get:{removeTarget != nil},set:{if !$0{removeTarget=nil}})){
             Button("卸载",role:.destructive){if let m=removeTarget,!locked{perform{try library.remove(m)}};removeTarget=nil}
             Button("取消",role:.cancel){removeTarget=nil}
         }message:{Text(removeTarget?.name ?? "")}
    }
    private var marketFilters:some View{
        VStack(alignment:.leading,spacing:10){
            HStack{
                Picker("市场来源",selection:$marketSource){
                    Text("自动").tag("auto");Text("中国镜像").tag("china");Text("国际站").tag("global")
                }.labelsHidden()
                Spacer()
                Toggle("自动中文",isOn:$autoChinese).toggleStyle(.switch).controlSize(.small)
            }
            DesktopSettingsSearchField(placeholder:"搜索技能、作者、功能",text:$search).frame(height:25)
            HStack{
                Picker("分类",selection:$category){ForEach(categories,id:\.0){Text($0.1).tag($0.0)}}.labelsHidden().disabled(actualSource=="china")
                Picker("排序",selection:$sort){Text("热门").tag("trending");Text("推荐").tag("recommended");Text("最近更新").tag("updated")}.labelsHidden().disabled(!search.isEmpty || actualSource=="china")
                Spacer()
                Link(actualSource=="china" ? "中国镜像":"ClawHub",destination:URL(string:actualSource=="china" ? "https://cn.clawhub-mirror.com/":"https://clawhub.ai")!).font(.caption)
            }
        }
    }
    private var market:some View{
        VStack(alignment:.leading,spacing:14){
            if autoChinese && !translationStatus.isEmpty{
                HStack{
                    Text(translationStatus).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("系统翻译设置"){openTranslationSettings()}.controlSize(.small)
                    Button("重新检测"){translationRefresh+=1}.controlSize(.small)
                }
            }
            if actualSource=="china"{
                Text("中国镜像支持中文搜索；没有兼容的版本文件哈希接口。请在镜像站下载完整技能包，再从本地导入。").font(.caption).foregroundStyle(.secondary)
            }
            HStack{
                Text(search.isEmpty ? "探索社区技能":"搜索结果").font(.headline)
                Spacer()
                if loading{ProgressView().controlSize(.small)}
                else{Text("\(rows.count) 项").font(.caption).foregroundStyle(.secondary)}
            }
            if rows.isEmpty && !loading{
                VStack(spacing:10){
                    Image(systemName:"magnifyingglass").font(.system(size:30)).foregroundStyle(.secondary)
                    Text(issue == nil ? "没有符合条件的技能":"暂时无法加载市场").font(.headline)
                    Button("重新加载"){refreshID+=1}
                }.frame(maxWidth:.infinity,minHeight:160)
            }
            LazyVStack(spacing:0){
                ForEach(Array(rows.enumerated()),id:\.element.id){i,m in
                    if i>0{Divider()}
                    marketCard(m)
                }
            }
            if cursor != nil && search.isEmpty{
                Button("加载更多"){start{await loadMarket(append:true)}}.disabled(loading || busy).frame(maxWidth:.infinity)
            }
            Text("公开市场来自 ClawHub。第三方技能是独立发布者的内容，不代表 iTalk 官方认可。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func marketCard(_ m:DesktopMarketSkill)->some View{
        let record=library.installed.first{$0.id==DesktopSkillMarket.identifier("clawhub:"+m.id.lowercased())}
        return HStack(alignment:.center,spacing:14){
            SkillCenterGlyph(symbol:icon(m.categories?.first))
            VStack(alignment:.leading,spacing:6){
                Text(localized(m.displayName)).font(.system(size:14,weight:.semibold)).lineLimit(1).help(m.displayName)
                Text(localized(m.summary ?? "")).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(2).help(m.summary ?? "")
                HStack(spacing:7){
                    Text("@"+(m.ownerHandle ?? "")).lineLimit(1)
                    if m.source=="clawhub-cn"{Text("· 中国镜像")}
                    else{Text("· "+m.count.formatted(.number.notation(.compactName))+" 次下载")}
                    if record != nil {Text("· 已安装")}
                }.font(.system(size:11)).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button(record != nil ? "详情":m.source=="clawhub-cn" ? "查看":"获取"){
                start{if m.source=="clawhub-cn"{await inspectChina(m)}else{await inspect(m)}}
            }.buttonStyle(.bordered).controlSize(.regular).frame(width:68).disabled(busy)
        }.padding(.vertical,10).frame(minHeight:60)
    }
    private var installed:some View{
        VStack(alignment:.leading,spacing:18){
            HStack{
                Text("已安装 · \(library.installed.count)").font(.headline)
                Spacer()
                Button("导入技能"){chooseFolder()}.disabled(locked)
            }
            if library.installed.isEmpty{
                VStack(spacing:8){
                    Image(systemName:"shippingbox").font(.system(size:28)).foregroundStyle(.secondary)
                    Text("还没有安装社区技能").font(.headline)
                    Button("探索市场"){tab="market"}.buttonStyle(.borderedProminent)
                }.frame(maxWidth:.infinity,minHeight:120)
            }
            ForEach(library.installed.filter{matches($0.name+" "+$0.summary,installedSearch)}){m in
                VStack(alignment:.leading,spacing:8){
                    HStack(alignment:.center,spacing:14){
                        SkillCenterGlyph(symbol:"shippingbox")
                        VStack(alignment:.leading,spacing:3){
                            Text(localized(m.name)).font(.system(size:14,weight:.semibold))
                            Text("\(m.owner) · v\(m.version) · \(m.files.count) 个文件").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("",isOn:Binding(get:{m.enabled},set:{on in perform{try library.setEnabled(m,on)}})).labelsHidden().toggleStyle(.switch).disabled(locked)
                    }
                    Text(localized(m.summary)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    HStack{
                        Button("查看"){start{await inspectInstalled(m)}}
                        if m.source=="clawhub"{
                            Button("检查更新"){start{await inspect(.init(slug:m.slug,ownerHandle:m.owner,displayName:m.name,summary:m.summary))}}.disabled(locked)
                        }else if m.source=="github",let source=m.sourceURL{
                            Button("检查更新"){start{do{selected=try await DesktopSkillMarket.githubPreview(source)}catch{issue=error.localizedDescription}}}.disabled(locked)
                        }
                        Spacer()
                        Button("卸载",role:.destructive){removeTarget=m}.disabled(locked)
                    }.controlSize(.small)
                }.padding(.vertical,10)
            }
            let (_,catalog)=store.skillInventory()
            Text("内置技能").font(.system(size:15,weight:.semibold)).padding(.top,4)
            ForEach(catalog.skills.filter{$0.trust == .builtIn && matches($0.name+" "+$0.id,installedSearch)}){skill in
                HStack(alignment:.center,spacing:14){
                    SkillCenterGlyph(symbol:"sparkles")
                    VStack(alignment:.leading,spacing:3){
                        Text(skill.name).font(.system(size:14,weight:.semibold))
                        Text(skill.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Toggle("",isOn:Binding(get:{!library.disabledBuiltIns.contains(skill.id)},set:{library.setBuiltIn(skill.id,$0)})).labelsHidden().toggleStyle(.switch).disabled(locked)
                }.padding(.vertical,8).frame(minHeight:48)
            }
            if !store.skills.isEmpty{
                Text("电脑 Agent 自带技能").font(.system(size:15,weight:.semibold)).padding(.top,4)
                ForEach(store.skills.filter{!$0.name.hasPrefix("market-") && matches($0.name+" "+$0.detail,installedSearch)}){s in
                    HStack(alignment:.center,spacing:14){SkillCenterGlyph(symbol:"laptopcomputer");VStack(alignment:.leading,spacing:3){Text(s.name).font(.system(size:14,weight:.semibold));Text(s.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)};Spacer();Text("Agent").font(.caption2).foregroundStyle(.secondary)}
                }
            }
        }
    }
    private var tools:some View{
        let (registry,catalog)=store.skillInventory()
        let specs=registry.specs
        let groups=Dictionary(grouping:specs,by:\.capability)
        let activeCount=specs.filter{!library.disabledTools.contains($0.name)}.count
        return VStack(alignment:.leading,spacing:18){
            HStack{
                Text("本机工具").font(.headline)
                Spacer()
                Text("\(activeCount)/\(specs.count) 已启用").font(.caption).foregroundStyle(.secondary)
            }
            Text("按实际运行器注册表显示。关闭单个工具后，下一次对话不会再提供该工具；能力权限和系统授权仍然独立。").font(.caption).foregroundStyle(.secondary)
            ForEach(groups.keys.sorted{$0.label<$1.label},id:\.self){cap in
                let filtered=(groups[cap] ?? []).filter{matches($0.name+" "+$0.description+" "+cap.label,toolsSearch)}
                if !filtered.isEmpty{
                    VStack(alignment:.leading,spacing:0){
                        HStack{
                            Text(cap.label).font(.system(size:12,weight:.semibold))
                            Spacer()
                            if cap != .runtime{
                                Text("能力权限").font(.caption2).foregroundStyle(.secondary)
                                Toggle("",isOn:Binding(get:{store.nativeCapabilities.contains(cap)},set:{store.setNativeCapability(cap,enabled:$0)})).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(locked)
                            }
                        }.padding(.vertical,10)
                        ForEach(filtered,id:\.name){s in
                            Divider()
                            HStack(alignment:.center,spacing:14){
                                SkillCenterGlyph(symbol:"wrench.adjustable")
                                VStack(alignment:.leading,spacing:3){
                                    Text(s.name).font(.system(size:13,weight:.semibold)).textSelection(.enabled)
                                    Text(s.description).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                    if let skill=catalog.skill(containing:s.name),library.disabledBuiltIns.contains(skill.id) || library.installed.contains(where:{$0.id==skill.id && !$0.enabled}){
                                        Text("所属技能已关闭").font(.caption2).foregroundStyle(.orange)
                                    }else if cap != .runtime && !store.nativeCapabilities.contains(cap){
                                        Text("能力权限未开启").font(.caption2).foregroundStyle(.orange)
                                    }else if s.systemPermission != .none{
                                        Text("需系统授权").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Toggle("",isOn:Binding(get:{!library.disabledTools.contains(s.name)},set:{library.setTool(s.name,$0)})).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(locked)
                            }.padding(.vertical,10).frame(minHeight:50)
                        }
                    }
                }
            }
            HStack{
                Text("连接服务工具").font(.system(size:16,weight:.semibold))
                Spacer()
                Button("刷新"){start{do{try await store.refreshAgentTools()}catch{issue=error.localizedDescription}}}.controlSize(.small)
            }.padding(.top,8)
            Text("适用于电脑 Agent 对话、配对手机的设备工具及 MCP；关闭后服务器拒绝执行。").font(.caption).foregroundStyle(.secondary)
            if store.agentToolInventory.isEmpty{Text("尚未读取连接服务的真实工具目录。").font(.caption).foregroundStyle(.secondary)}
            ForEach(store.agentToolInventory.filter{matches($0.name+" "+$0.detail,toolsSearch)}){tool in
                HStack(alignment:.center,spacing:14){
                    SkillCenterGlyph(symbol:tool.kind=="agent" ? "sparkles":"wrench.adjustable")
                    VStack(alignment:.leading,spacing:4){
                        Text(tool.name).font(.system(size:13,weight:.semibold))
                        Text(localized(tool.detail)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Spacer()
                    Toggle("",isOn:Binding(get:{tool.enabled},set:{on in start{do{try await store.setAgentTool(tool.name,enabled:on)}catch{issue=error.localizedDescription}}})).labelsHidden().toggleStyle(.switch).disabled(locked)
                }.padding(.vertical,8).frame(minHeight:48)
            }
            Text("运行中的任务完成后才可修改技能和工具；本页开关不会替代系统授权。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func preview(_ p:DesktopSkillPreview)->some View{
        let m=p.manifest
        let record=library.installed.first{$0.id==m.id}
        return VStack(alignment:.leading,spacing:12){
            Button{selected=nil}label:{Label("返回",systemImage:"chevron.left")}.buttonStyle(.plain).foregroundStyle(.blue).disabled(busy)
            HStack(alignment:.center,spacing:12){
                SkillCenterGlyph(symbol:"shippingbox")
                VStack(alignment:.leading,spacing:4){
                    Text(localized(m.name)).font(.system(size:20,weight:.semibold))
                    Text("\(m.owner) · v\(m.version)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if busy{ProgressView().controlSize(.small)}
                Button(record==nil ? "安装":record?.version==m.version ? "重新安装":"更新"){
                    start{
                        do{guard !store.active,store.runningTasks==0 else{throw DesktopSkillIssue.message("请先结束正在运行的任务。")};try await library.install(p);selected=nil;tab="installed";await store.refresh()}
                        catch{if !Task.isCancelled{issue=error.localizedDescription}}
                    }
                }.buttonStyle(.borderedProminent).disabled(locked)
            }
            Text(localized(m.summary)).font(.system(size:13)).foregroundStyle(.secondary)
            if let url=m.sourceURL.flatMap(URL.init(string:)){Link("查看原始发布页面",destination:url).font(.caption)}
            HStack(alignment:.top){
                Image(systemName:m.hasWarnings ? "exclamationmark.shield":"shield").foregroundStyle(m.hasWarnings ? .orange:.secondary)
                VStack(alignment:.leading,spacing:4){
                    Text("市场扫描： "+m.securityStatus+(m.hasWarnings ? " · 有提示":"")).font(.caption.weight(.semibold))
                    Text("第三方内容。安装只复制文件，不运行脚本、不安装依赖、不自动授予工具权限。").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(10).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:9))
            Text("文件 · \(m.files.count)").font(.headline)
            ForEach(m.files,id:\.path){f in
                HStack{Image(systemName:"doc").foregroundStyle(.secondary);Text(f.path).font(.system(size:11,design:.monospaced)).lineLimit(1);Spacer();Text(ByteCountFormatter.string(fromByteCount:Int64(f.size),countStyle:.file)).font(.caption2).foregroundStyle(.secondary)}
            }
            HStack{
                Text(documentTranslationID==p.id && documentTranslation != nil ? "SKILL.md · 中文译文":"SKILL.md · 原文").font(.headline)
                Spacer()
                if documentTranslating{
                    ProgressView().controlSize(.small)
                    Button("取消翻译"){cancelDocumentTranslation()}.controlSize(.small)
                }else if documentTranslationID==p.id && documentTranslation != nil{
                    Button("查看原文"){cancelDocumentTranslation()}.controlSize(.small)
                }else{
                    Button("翻译原文"){translateSkillDocument(p)}.controlSize(.small)
                }
            }
            if let documentTranslationError{
                HStack{
                    Text(documentTranslationError).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("系统翻译设置"){openTranslationSettings()}.controlSize(.small)
                }
            }
            Text(documentTranslationID==p.id ? documentTranslation ?? p.markdown:p.markdown).font(.system(size:11,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(12).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:9))
        }
    }
    private func skillSearchField(_ placeholder:String,text:Binding<String>)->some View{
        DesktopSettingsSearchField(placeholder:placeholder,text:text).frame(height:25)
    }
    private func matches(_ text:String,_ query:String)->Bool{query.isEmpty || text.localizedCaseInsensitiveContains(query)}
    private func icon(_ category:String?)->String{
        switch category{case "creative":"paintbrush.pointed";case "development":"chevron.left.forwardslash.chevron.right";case "communication":"bubble.left.and.bubble.right";case "integrations":"puzzlepiece.extension";default:"sparkles"}
    }
    private func loadMarket(append:Bool=false) async{
        let key=queryKey
        loading=true;defer{if key==queryKey{loading=false}}
        if !append{rows=[];cursor=nil}
        do{
            let result:([DesktopMarketSkill],String?)
            let source:String
            if marketSource=="china" || (append && actualSource=="china"){
                result=try await DesktopSkillMarket.browseChina(search);source="china"
            }else{
                do{result=try await DesktopSkillMarket.browse(search,category:category,sort:sort,cursor:append ? cursor:nil);source="global"}
                catch{
                    guard marketSource=="auto",!append,!Task.isCancelled else{throw error}
                    result=try await DesktopSkillMarket.browseChina(search);source="china"
                }
            }
            let (found,next)=result
            guard !Task.isCancelled,key==queryKey else{return}
            actualSource=source
            var ids=Set(rows.map(\.id))
            rows += found.filter{ids.insert($0.id).inserted};cursor=next;issue=nil
        }catch{if !Task.isCancelled,key==queryKey{issue=error.localizedDescription}}
    }
    private func start(_ action:@escaping @MainActor () async -> Void){
        guard !busy else{return}
        busy=true;issue=nil
        work=Task{defer{busy=false;work=nil};await action()}
    }
    private func inspect(_ m:DesktopMarketSkill) async{
        do{let p=try await DesktopSkillMarket.preview(m);guard !Task.isCancelled else{return};selected=p}
        catch{if !Task.isCancelled{issue=error.localizedDescription}}
    }
    private func inspectChina(_ m:DesktopMarketSkill) async{
        // Mirror slugs are not owner-qualified. Never silently install them
        // through the international file API or claim remote hash validation.
        if let url=m.listing{NSWorkspace.shared.open(url)}
        issue="中国镜像：请搜索「"+m.slug+"」，确认作者 @"+(m.ownerHandle ?? "")+"，下载后通过右上角菜单导入本地目录。"
    }
    private func localized(_ text:String)->String{
        autoChinese ? translations[text] ?? text:text
    }
    private func needsTranslation(_ text:String)->Bool{
        guard translations[text]==nil,text.range(of:"[A-Za-z]",options:.regularExpression) != nil else{return false}
        let r=NLLanguageRecognizer();r.processString(text)
        return r.dominantLanguage == .english || (text.count<45 && text.range(of:"[\\u4e00-\\u9fff]",options:.regularExpression)==nil)
    }
    private func translateAvailable() async{
        guard translationTexts.contains(where:needsTranslation) else{translationStatus="";return}
        let status=await LanguageAvailability().status(from:english,to:chinese)
        guard !Task.isCancelled,autoChinese else{return}
        switch status{
        case .installed:
            let session=TranslationSession(installedSource:english,target:chinese)
            await translateBatch(session)
        case .supported:translationStatus="语言包未安装。可在系统翻译设置下载；当前保留原文。"
        default:translationStatus="本机暂不支持此翻译语言对，已保留原文。"
        }
    }
    private func translateBatch(_ session:TranslationSession) async{
        let pending=translationTexts.filter(needsTranslation)
        guard !pending.isEmpty else{translationStatus="";return}
        translationStatus="正在本机翻译…"
        var failed=false
        for text in pending{
            guard !Task.isCancelled,autoChinese else{return}
            do{
                let response=try await session.translate(text)
                guard !Task.isCancelled,autoChinese else{return}
                if !response.targetText.isEmpty{translations[text]=response.targetText}
            }catch{if Task.isCancelled{return};failed=true}
        }
        if translations.count>600{translations=Dictionary(uniqueKeysWithValues:translations.sorted{$0.key<$1.key}.suffix(600).map{($0.key,$0.value)})}
        desktopNativePreferences().set(translations,forKey:"italk.skills.zhCache.v1")
        translationStatus=failed ? "部分文字未能翻译，已保留原文。":""
    }
    private func openTranslationSettings(){
        // Language downloads belong to System Settings, not a persistent
        // SwiftUI translationTask that can present the same prompt again.
        if let url=URL(string:"x-apple.systempreferences:com.apple.Localization-Settings.extension"){
            NSWorkspace.shared.open(url)
        }
    }
    private func cancelDocumentTranslation(){
        documentTranslationTask?.cancel()
        documentTranslationTask=nil
        documentTranslationID=nil
        documentTranslation=nil
        documentTranslating=false
        documentTranslationError=nil
    }
    private func translateSkillDocument(_ p:DesktopSkillPreview){
        cancelDocumentTranslation()
        documentTranslationID=p.id
        documentTranslating=true
        documentTranslationTask=Task{
            let status=await LanguageAvailability().status(from:english,to:chinese)
            guard !Task.isCancelled,documentTranslationID==p.id else{return}
            guard status == .installed else{
                documentTranslating=false
                documentTranslationError="翻译语言包未就绪。请在系统设置下载，当前显示原文。"
                return
            }
            let session=TranslationSession(installedSource:english,target:chinese)
            do{
                let response=try await session.translate(p.markdown)
                guard !Task.isCancelled,documentTranslationID==p.id else{return}
                documentTranslation=response.targetText
                documentTranslating=false
            }catch{
                guard !Task.isCancelled,documentTranslationID==p.id else{return}
                documentTranslating=false
                documentTranslationError="本机翻译未完成，已保留原文。"
            }
        }
    }
    private func inspectInstalled(_ m:DesktopSkillManifest) async{
        do{
            let root=library.root.appendingPathComponent(m.id)
            let p=try DesktopSkillMarket.localPreview(root)
            guard let file=m.files.first(where:{$0.path=="SKILL.md"}),let text=DesktopSkillLibrary.verifiedText(root:root,file:file) else{throw DesktopSkillIssue.message("安装文件完整性校验失败。")}
            selected=DesktopSkillPreview(manifest:m,markdown:text,localFiles:p.localFiles)
        }catch{issue=error.localizedDescription}
    }
    private func chooseFolder(){
        guard !locked else{return}
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false;panel.prompt="预览技能"
        panel.begin{result in if result == .OK,let u=panel.url{Task{@MainActor in do{let p=try DesktopSkillMarket.localPreview(u);selected=p}catch{issue=error.localizedDescription}}}}
    }
    private func perform(_ action:()throws->Void){do{try action();issue=nil}catch{issue=error.localizedDescription}}
}





private struct SkillCenterGlyph:View {
    let symbol:String
    var body:some View{
        DesktopSettingsGlyph(symbol:symbol)
    }
}
