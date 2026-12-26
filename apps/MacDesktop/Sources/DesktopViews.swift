import SwiftUI
import AppKit
import AgentRuntime
import AssistantCore
import CoreImage
import CoreImage.CIFilterBuiltins
import Combine

private struct Ink {
    static let surface=Color(nsColor:.windowBackgroundColor)
    static let canvas=Color(nsColor:.textBackgroundColor)
    static let subtle=Color.primary.opacity(0.045)
    static let line=Color.primary.opacity(0.10)
    static let accent=Color.accentColor
}

struct DesktopRoot:View {
    @ObservedObject var store:DesktopStore
    @State private var visibility:NavigationSplitViewVisibility = .all
    @Environment(\.openWindow) private var openWindow
    @StateObject private var voice=DesktopVoice()
    @State private var compactWindow=false
    @State private var restoreSidebar=false
    @State private var windowWidth:CGFloat=1160
    @State private var toast:DesktopToastMessage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View {
        NavigationSplitView(columnVisibility:$visibility) {
            Sidebar(store:store,onOpenConversation:{
                if compactWindow{visibility = .detailOnly}
            })
            .navigationSplitViewColumnWidth(min:210,ideal:242,max:300)
        } detail:{
            HStack(spacing:0) {
                Group {
                    if voice.presented {DesktopVoiceScreen(store:store,voice:voice)}
                    else {ChatWorkspace(store:store,voice:voice)}
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                if store.showInspector && windowWidth>=1040 {
                    Divider()
                    Inspector(store:store).frame(width:286)
                }
            }
            .background(Ink.canvas)
            .overlay(alignment:.topTrailing){
                if let toast{
                    DesktopToastBanner(message:toast.text,onDismiss:{dismissToast(toast.id)})
                        .padding(.horizontal,20).padding(.top,16)
                        .transition(reduceMotion ? .opacity:.offset(y:-8).combined(with:.opacity))
                        .zIndex(10)
                }
            }
            // The toolbar controls float over the conversation. Do not let
            // AppKit add a second, separately tinted header background.
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                if #available(macOS 26.0, *) {
                    ToolbarItem(placement:.navigation) { conversationTitle }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement:.navigation) { conversationTitle }
                }
                ToolbarItem(placement:.primaryAction) {
                    HStack(spacing:12) {
                        Button{
                            if voice.presented {voice.end(store:store)}
                            store.newThread()
                        }label:{Image(systemName:"square.and.pencil").font(.system(size:16,weight:.medium)).frame(width:32,height:32)}
                            .buttonStyle(.plain).help("新建对话").accessibilityLabel("新建对话")
                        Button{
                            withAnimation(.easeInOut(duration:0.18)){store.showInspector.toggle()}
                        }label:{Image(systemName:"sidebar.right").font(.system(size:16,weight:.medium)).frame(width:32,height:32)}
                            .buttonStyle(.plain).help("工作区面板").accessibilityLabel("工作区面板")
                    }.padding(.horizontal,4)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onGeometryChange(for:CGFloat.self){$0.size.width}action:{width in
            windowWidth=width
            // Hysteresis prevents repeated toggles while dragging the edge.
            if width<880 && !compactWindow {
                restoreSidebar=visibility != .detailOnly
                compactWindow=true
                visibility = .detailOnly
            }else if width>=940 && compactWindow {
                compactWindow=false
                if restoreSidebar{visibility = .all}
                restoreSidebar=false
            }
        }
        .onChange(of:store.focusSearch){_,_ in visibility = .all}
        .onAppear{if ProcessInfo.processInfo.arguments.contains("--voice-preview"){voice.open()}}
        .onChange(of:store.selected){_,_ in if voice.phase == .listening || voice.phase == .preparing || voice.phase == .finalizing{voice.cancelCapture()}}
        .sheet(isPresented:Binding(get:{store.showPair && !store.pairInSettings},
                                   set:{if !$0 && !store.pairInSettings{store.showPair=false}}),
               onDismiss:{store.cancelPair()}) {PairSheet(store:store)}
        .onChange(of:store.settingsRequest){_,_ in openWindow(id:"settings")}
        .onReceive(store.$error.compactMap{$0}){presentToast($0)}
        .onReceive(voice.$notice.compactMap{$0}){presentToast($0)}
        .task(id:toast?.id){
            guard let current=toast else{return}
            do{try await Task.sleep(for:.seconds(current.duration))}catch{return}
            dismissToast(current.id)
        }
        .task {await store.library.refresh();await store.refresh();while !Task.isCancelled{try? await Task.sleep(for:.milliseconds(350));await store.poll()}}
        .task {while !Task.isCancelled{try? await Task.sleep(for:.seconds(8));await store.refresh()}}
        // Approval polling is a passive read of the shared Agent record. It
        // must not wait for the slower model/device refresh or touch TCC.
        .task {while !Task.isCancelled{await store.syncSharedProfile();try? await Task.sleep(for:.seconds(4))}}
        .task {while !Task.isCancelled{await store.syncPairedContent();try? await Task.sleep(for:.seconds(12))}}
        .task {while !Task.isCancelled{await store.syncLiveHistory();do{try await Task.sleep(for:.milliseconds(200))}catch{break}}}
        .task {while !Task.isCancelled{await store.refreshApprovals();try? await Task.sleep(for:.seconds(1))}}
        .task {while !Task.isCancelled{await store.syncComputerApprovalMode();do{try await Task.sleep(for:.seconds(2))}catch{break}}}
    }
    private func presentToast(_ text:String){
        let message=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !message.isEmpty,toast?.text != message else{return}
        withAnimation(reduceMotion ? nil:.easeOut(duration:0.20)){toast=DesktopToastMessage(text:message)}
    }
    private func dismissToast(_ id:UUID){
        guard toast?.id==id else{return}
        withAnimation(reduceMotion ? nil:.easeInOut(duration:0.18)){toast=nil}
    }
    private var conversationTitle: some View {
        HStack(spacing:8) {
            Text(voice.presented ? "语音会话" : store.thread?.title ?? "新对话")
                .font(.system(size:14,weight:.semibold))
                .lineLimit(1)
                .frame(maxWidth:240,alignment:.leading)
            if !voice.presented,store.active {ProgressView().controlSize(.small)}
        }
        .padding(.horizontal,8)
        .frame(minHeight:32)
        .accessibilityAddTraits(.isHeader)
    }
}

// Window-level, transient feedback. It never contributes to chat or
// voice-screen layout and does not replace permission dialogs or recovery UI.
private struct DesktopToastMessage:Identifiable{
    let id=UUID()
    let text:String
    var duration:Double{min(12,max(4,Double(text.count)*0.10))}
}
private struct DesktopToastBanner:View{
    let message:String
    let onDismiss:()->Void
    var body:some View{
        HStack(alignment:.center,spacing:10){
            Text(message).font(.system(size:13,weight:.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal:false,vertical:true)
                .textSelection(.enabled)
                .accessibilityIdentifier("desktop.toast.message")
            Button(action:onDismiss){
                Image(systemName:"xmark").font(.system(size:11,weight:.medium))
                    .foregroundStyle(.secondary).frame(width:24,height:24)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help("关闭提示").accessibilityLabel("关闭提示")
        }
        .padding(.leading,14).padding(.trailing,8).padding(.vertical,10)
        .frame(maxWidth:420)
        .fixedSize(horizontal:false,vertical:true)
        .glassEffect(.regular,in:RoundedRectangle(cornerRadius:16))
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("desktop.toast")
    }
}

private struct SideAction:View {
    var icon:String
    var label:String
    var shortcut:String?=nil
    var action:()->Void
    @State private var hovered=false
    var body:some View {
        Button(action:action){
            HStack(spacing:10) {
                Image(systemName:icon).font(.system(size:14,weight:.medium)).frame(width:18)
                Text(label).font(.system(size:13))
                Spacer()
                if let shortcut {Text(shortcut).font(.system(size:11)).foregroundStyle(.tertiary)}
            }
            .padding(.horizontal,10).frame(height:36)
            .background(hovered ? Ink.subtle:Color.clear,in:RoundedRectangle(cornerRadius:7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover{hovered=$0}
    }
}
private struct Sidebar:View {
    @ObservedObject var store:DesktopStore
    var onOpenConversation:()->Void
    @FocusState private var focus:Bool
    @State private var rename:DesktopThread?
    @State private var titleDraft=""
    @State private var remove:DesktopThread?
    @State private var sort="recent"
    @State private var selecting=false
    @State private var selectionButtonHovered=false
    @State private var selection=Set<UUID>()
    @State private var confirmBatchDelete=false
    private var visibleIDs:Set<UUID>{Set(filtered.map(\.id))}
    private var selectedRows:[DesktopThread]{store.threads.filter{selection.contains($0.id)}}
    private var allVisibleSelected:Bool{!visibleIDs.isEmpty && visibleIDs.isSubset(of:selection)}
    private var allPinned:Bool{!selectedRows.isEmpty && selectedRows.allSatisfy{$0.pinned==true}}
    private var allArchived:Bool{!selectedRows.isEmpty && selectedRows.allSatisfy{$0.archived==true}}
    var filtered:[DesktopThread] {
        store.threads.filter{($0.archived != true || store.showArchived) && (store.search.isEmpty || $0.title.localizedCaseInsensitiveContains(store.search) || $0.messages.contains{$0.text.localizedCaseInsensitiveContains(store.search)})}.sorted{
            if ($0.pinned==true) != ($1.pinned==true){return $0.pinned==true}
            return sort=="title" ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : sort=="oldest" ? $0.date<$1.date : $0.date>$1.date
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10){
            HStack(spacing:8){
                HStack(spacing:7){
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索对话",text:$store.search).textFieldStyle(.plain).focused($focus)
                    if !store.search.isEmpty {Button{store.search=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain).foregroundStyle(.secondary)}
                }.padding(.horizontal,10).frame(height:36).background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:10))
                Menu {
                    Picker("排序",selection:$sort){Text("最近活动").tag("recent");Text("最早活动").tag("oldest");Text("名称").tag("title")}
                    Toggle("显示已归档",isOn:$store.showArchived)
                }label:{Image(systemName:"ellipsis").font(.system(size:15,weight:.medium)).frame(width:36,height:36).background(Ink.subtle,in:RoundedRectangle(cornerRadius:10))}.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.padding(.horizontal,0).padding(.top,9)
            HStack(spacing:6){
                SideAction(icon:selecting ? (allVisibleSelected ? "checkmark.circle.fill":"checkmark.circle"):"square.and.pencil",
                           label:selecting ? (allVisibleSelected ? "取消全选":"全选"):"新建对话",
                           shortcut:selecting ? nil:"⌘ N"){
                    if selecting {
                        if allVisibleSelected{selection.subtract(visibleIDs)}else{selection.formUnion(visibleIDs)}
                    }else{store.newThread();onOpenConversation()}
                }.disabled(selecting && visibleIDs.isEmpty)
                Button{
                    selecting.toggle();selection.removeAll();focus=false
                }label:{
                    Text(selecting ? "完成":"选择").font(.system(size:13,weight:.medium))
                        .frame(minWidth:48,minHeight:32)
                        .background(selecting ? Color.primary.opacity(0.095) : selectionButtonHovered ? Ink.subtle : Color.clear,in:RoundedRectangle(cornerRadius:8))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!selecting && filtered.isEmpty)
                    .onHover{selectionButtonHovered=$0}
                    .accessibilityIdentifier("desktop.history.select")
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3){
                    ForEach([true,false],id:\.self){pinned in
                        let list=filtered.filter{($0.pinned==true)==pinned}
                        if !list.isEmpty{
                            Text(pinned ? "已置顶":"最近对话").font(.system(size:12,weight:.medium)).foregroundStyle(.secondary).padding(.horizontal,10).padding(.top,12).padding(.bottom,5)
                            ForEach(list){thread in
                                ThreadRow(thread:thread,selected:selecting ? selection.contains(thread.id):store.selected==thread.id,selecting:selecting){
                                    if selecting{
                                        if !selection.insert(thread.id).inserted{selection.remove(thread.id)}
                                    }else{store.select(thread);onOpenConversation()}
                                }
                                    .contextMenu{
                                        if !selecting {
                                            Button("重命名"){rename=thread;titleDraft=thread.title}
                                            Button(thread.pinned==true ? "取消置顶":"置顶"){store.changeThread(thread.id,pin:thread.pinned != true)}
                                            Button(thread.archived==true ? "取消归档":"归档"){store.changeThread(thread.id,archive:thread.archived != true)}
                                            Divider()
                                            Button("删除",role:.destructive){remove=thread}
                                        }
                                    }
                            }
                        }
                    }
                    if filtered.isEmpty{
                        VStack(spacing:8){
                            Image(systemName:store.search.isEmpty ? "bubble.left.and.bubble.right":"magnifyingglass").font(.system(size:21,weight:.light))
                            Text(store.search.isEmpty ? "从一句话开始":"没有匹配的对话").font(.system(size:13,weight:.medium))
                            Text(store.search.isEmpty ? "你的聊天会显示在这里。":"试试其他关键词。").font(.system(size:11)).foregroundStyle(.tertiary)
                        }.foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.top,48)
                    }
                }
            }.scrollIndicators(.hidden)
            Spacer(minLength:0)
            if store.historyUndoCount>0{
                Button("已删除 \(store.historyUndoCount) 个对话 · 撤销"){store.undoHistoryDeletion()}
                    .buttonStyle(.link).font(.caption)
            }
            if selecting{
                Text("已选择 \(selectedRows.count) 项").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                HStack(spacing:0){
                    batchButton(allPinned ? "取消置顶":"置顶",icon:"pin"){performBatch(pin:!allPinned)}
                    batchButton(allArchived ? "取消归档":"归档",icon:"archivebox"){performBatch(archive:!allArchived)}
                    batchButton("删除",icon:"trash",destructive:true){confirmBatchDelete=true}
                }.disabled(selectedRows.isEmpty)
            }else{
            if store.workspace != nil {
                Divider()
                SideAction(icon:"folder",label:store.workspaceTitle){store.showInspector.toggle()}
            }
            HStack(spacing:6){
                Circle().fill(store.online ? Color.green:Color.secondary.opacity(0.5)).frame(width:6,height:6)
                Text(store.checking ? "正在连接…":store.online ? "本地服务已连接":"连接服务未启动").font(.system(size:11)).foregroundStyle(.secondary)
            }.padding(.horizontal,12)
            Button{store.settings()}label:{
                HStack(spacing:10){BrandMark(size:30);VStack(alignment:.leading,spacing:3){Text("我的 iTalk").font(.system(size:13,weight:.medium));Text("设置与模型").font(.caption).foregroundStyle(.secondary)};Spacer();Image(systemName:"chevron.right").font(.system(size:10)).foregroundStyle(.secondary)}
                    .padding(9).contentShape(Rectangle())
            }.buttonStyle(.plain)
            }
        }.padding(.horizontal,9).padding(.bottom,9)
        .onChange(of:store.focusSearch){_,_ in focus=true}
        .onChange(of:store.threads.map(\.id)){_,ids in selection.formIntersection(Set(ids))}
        .alert("重命名对话",isPresented:Binding(get:{rename != nil},set:{if !$0{rename=nil}})){
            TextField("标题",text:$titleDraft)
            Button("取消",role:.cancel){rename=nil}
            Button("保存"){if let r=rename{store.changeThread(r.id,title:titleDraft)};rename=nil}
        }
        .alert("删除这条本机对话？",isPresented:Binding(get:{remove != nil},set:{if !$0{remove=nil}})){
            Button("取消",role:.cancel){remove=nil}
            Button("删除",role:.destructive){if let r=remove{store.deleteThread(r.id)};remove=nil}
        }message:{Text(store.historySyncAllowed ? "如果已启用历史同步，删除也会同步到手机。":"删除本机对话，可在侧边栏撤销本次删除。")}
        .alert("删除所选 \(selectedRows.count) 个对话？",isPresented:$confirmBatchDelete){
            Button("取消",role:.cancel){}
            Button("删除",role:.destructive){performBatch(delete:true)}
        }message:{Text(store.historySyncAllowed ? "删除会同步到已启用历史同步的手机。可撤销本次删除。":"删除选中的本机对话，可撤销本次删除。")}
    }
    private func batchButton(_ title:String,icon:String,destructive:Bool=false,action:@escaping ()->Void)->some View{
        Button(action:action){
            VStack(spacing:5){
                Image(systemName:icon).font(.system(size:15))
                Text(title).font(.system(size:11)).lineLimit(1)
            }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(destructive ? Color.red:Color.primary)
    }
    private func performBatch(pin:Bool?=nil,archive:Bool?=nil,delete:Bool=false){
        let ids=Set(selectedRows.map(\.id))
        guard !ids.isEmpty else{return}
        if store.manageThreads(ids,pin:pin,archive:archive,delete:delete){
            selecting=false;selection.removeAll()
        }
    }
}
private struct ThreadRow:View {
    let thread:DesktopThread
    let selected:Bool
    var selecting=false
    let action:()->Void
    @State private var hover=false
    var body:some View {
        Button(action:action){
            HStack(spacing:8){
                if selecting{
                    Image(systemName:selected ? "checkmark.circle.fill":"circle")
                        .foregroundStyle(selected ? Color.accentColor:Color.secondary)
                        .font(.system(size:16))
                }
                if thread.archived==true{Image(systemName:"archivebox").font(.system(size:11)).foregroundStyle(.secondary)}
                Text(thread.title).font(.system(size:13)).lineLimit(1)
                Spacer(minLength:3)
                if thread.messages.contains(where:{["queued","running"].contains($0.state)}){ProgressView().controlSize(.mini)}
                else if thread.pinned==true{Image(systemName:"pin.fill").font(.system(size:10)).foregroundStyle(.secondary)}
            }.padding(.horizontal,11).frame(height:36)
                .background(selected ? Color.primary.opacity(0.095):hover ? Ink.subtle:Color.clear,in:RoundedRectangle(cornerRadius:7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover{hover=$0}
    }
}
struct BrandMark:View {
    let size:CGFloat
    var body:some View {
        Group {
            if let url=Bundle.main.url(forResource:"OrbIconCircle",withExtension:"png"),let image=NSImage(contentsOf:url){Image(nsImage:image).resizable().scaledToFit().scaleEffect(1.19)}
            else {Image(systemName:"sparkle").resizable().scaledToFit()}
        }.frame(width:size,height:size).clipShape(Circle()).accessibilityHidden(true)
    }
}

private enum ComposerMenu:String,Hashable {case model,permission,workspace,add,effort}
private struct ComposerMenuAction:View{
    let title:String
    var selected=false
    let action:()->Void
    var body:some View{
        Button(action:action){
            DesktopPopoverRow(title:title,selected:selected)
        }.buttonStyle(DesktopMenuRowStyle(selected:selected))
    }
}
private struct ChatWorkspace:View {
    @ObservedObject var store:DesktopStore
    @ObservedObject var voice:DesktopVoice
    @State private var menu:ComposerMenu?
    @State private var confirmFullApproval=false
    @State private var composerHeight:CGFloat=128
    var body:some View {
        VStack(spacing:0){
            if let thread=store.thread, !thread.messages.isEmpty {
                Transcript(store:store,thread:thread,bottomClearance:composerHeight).id(thread.id)
                    .overlay(alignment:.bottom){
                        floatingComposer
                    }
            }else{
                Spacer(minLength:30)
                VStack(spacing:11){
                    HStack(spacing:0){
                        Text("i").foregroundStyle(Color.blue)
                        Text("Talk").foregroundStyle(.primary)
                    }.font(.system(size:46,weight:.semibold,design:.rounded)).tracking(-0.8)
                    Text("想到什么，就说给我听").font(.system(size:15)).foregroundStyle(.secondary)
                    DesktopFlowLayout(spacing:8,centered:true){
                        ForEach([("解释一下","用简单的话解释一下什么是通货膨胀"),("帮我写作","帮我写一条礼貌的请假消息"),("安排周末","帮我想一个周末放松的安排")],id:\.0){item in
                            Button{store.draft=item.1}label:{Text(item.0).font(.system(size:13,weight:.medium)).padding(.horizontal,22).frame(height:36).background(Ink.subtle,in:Capsule())}.buttonStyle(.plain)
                        }
                    }.padding(.horizontal,16).padding(.top,15)
                }.padding(.bottom,18)
                Spacer(minLength:30)
                floatingComposer
            }
        }
        .onExitCommand{closeMenu()}
        .alert("启用全部权限？",isPresented:$confirmFullApproval){
            Button("取消",role:.cancel){}
            Button("启用全部权限"){store.selectComputerApprovalMode(true)}
        }message:{Text("共享窗口内的点击和输入会直接执行，包括用途不明的网页操作，可能提交表单或删除内容。持续共享所有普通应用时，已授权的配对手机还可截取主屏、读取私密信息、关闭窗口，并在共享目录运行已验证的只读命令。其他终端命令仍需确认。系统权限及受保护应用限制仍有效。切回逐步审批、停止共享或解除配对即可撤销。")}
        .onChange(of:store.selected){_,_ in closeMenu()}
        .onChange(of:store.settingsRequest){_,_ in closeMenu()}
    }
    // The composer floats above a full-height transcript. Its measured
    // height is reserved INSIDE the scrollable content, never in the viewport.
    private var floatingComposer:some View{
        composerArea.padding(.horizontal,28).padding(.top,8).padding(.bottom,24)
            .onGeometryChange(for:CGFloat.self){$0.size.height}action:{height in
                if abs(composerHeight-height)>0.5{composerHeight=height}
            }
    }
    private func closeMenu(){menu=nil;store.showModelPicker=false}
    private func menuContent(_ kind:ComposerMenu)->some View{
        composerMenuBody(kind)
            .padding(8)
            .frame(width:280)
    }
    @ViewBuilder private func composerMenuBody(_ kind:ComposerMenu)->some View{
        switch kind{
        case .model:
            NativeModelPicker(store:store,onClose:closeMenu,maximumHeight:400)
        case .effort:
            VStack(alignment:.leading,spacing:7){
                DesktopPopoverHeading(title:"思考强度")
                ScrollView{
                    VStack(spacing:2){
                        ForEach(store.availableEfforts,id:\.self){level in
                            let selected=store.reasoningEffort==level
                            Button{store.setEffort(level);closeMenu()}label:{
                                DesktopPopoverRow(title:DesktopEffortPresentation.title(level,toggle:store.availableEfforts==["none","high"]),detail:DesktopEffortPresentation.detail(level),selected:selected)
                            }.buttonStyle(DesktopMenuRowStyle(selected:selected)).accessibilityIdentifier("desktop.effort."+level)
                        }
                    }
                }.frame(height:max(1,min(CGFloat(store.availableEfforts.count*48-2),288)))
            }
        case .permission:
            VStack(alignment:.leading,spacing:2){
                DesktopPopoverHeading(title:"权限")
                if store.approvalDisplay.current?.available == true {
                    ComposerMenuAction(title:"逐步审批",selected:!store.fullComputerPermissions){store.selectComputerApprovalMode(false);closeMenu()}
                    ComposerMenuAction(title:"全部权限",selected:store.fullComputerPermissions){closeMenu();if !store.fullComputerPermissions || store.approvalDisplay.current?.personalAccess != true {confirmFullApproval=true}}
                } else {
                    Text(store.approvalModeError ?? (store.approvalDisplay.stale ? "等待重新连接，权限尚未确认" : "请先共享应用"))
                        .font(.callout).foregroundStyle(.secondary).padding(8)
                }
            }
        case .workspace:
            VStack(alignment:.leading,spacing:2){
                DesktopPopoverHeading(title:"工作区")
                ComposerMenuAction(title:"选择工作区"){closeMenu();store.chooseWorkspace()}
                if store.workspace != nil{ComposerMenuAction(title:"取消工作区"){closeMenu();store.clearWorkspace()}}
            }
        case .add:
            VStack(alignment:.leading,spacing:2){
                DesktopPopoverHeading(title:"添加")
                ComposerMenuAction(title:"添加图片"){closeMenu();store.chooseImages()}
                ComposerMenuAction(title:"选择工作区"){closeMenu();store.chooseWorkspace()}
                ComposerMenuAction(title:"连接手机"){closeMenu();store.openPair()}
            }
        }
    }
    private var composerArea:some View {
        VStack(alignment:.leading,spacing:8){
            if !store.modelReady {
                HStack(spacing:6){
                    Image(systemName:"info.circle")
                    Text(store.model==nil ? "请先下载或选择模型":"所选外部模型尚未就绪").font(.system(size:12))
                    Spacer()
                    Button("打开模型中心"){store.settings(.models)}.buttonStyle(.link).font(.system(size:12))
                }.foregroundStyle(.secondary).padding(.horizontal,10)
            }
            Composer(store:store,voice:voice,menu:$menu,menuContent:{kind in AnyView(menuContent(kind))})
        }.frame(maxWidth:720).frame(maxWidth:.infinity)
    }
}

// Mask the scrolling pixels, not the window background or its controls.
// This keeps the entire window one color and avoids a hard material seam.
private struct DesktopChatHeaderFade:View{
    var height:CGFloat
    var body:some View{
        VStack(spacing:0){
                LinearGradient(stops:[
                    .init(color:.black.opacity(0.04),location:0),
                    .init(color:.black.opacity(0.10),location:0.25),
                    .init(color:.black.opacity(0.36),location:0.48),
                    .init(color:.black.opacity(0.76),location:0.72),
                    .init(color:.black.opacity(0.96),location:0.90),
                    .init(color:.black,location:1)
                ],startPoint:.top,endPoint:.bottom)
                .frame(height:height)
            Rectangle().fill(.black)
        }
    }
}

// All controls share a single geometry system: 36pt touch targets, 15pt
// symbols, 8pt spacing. The composer has one continuous outer boundary.
// Each capsule keeps its intrinsic readable width; compact windows wrap
// complete controls instead of compressing labels or forcing a wider window.
private struct DesktopFlowLayout:Layout{
    var spacing:CGFloat=8
    var centered=false
    private func rows(_ subviews:Subviews,width:CGFloat)->[[(Int,CGSize)]]{
        var result:[[(Int,CGSize)]]=[]
        var row:[(Int,CGSize)]=[]
        var used:CGFloat=0
        for i in subviews.indices{
            let ideal=subviews[i].sizeThatFits(.unspecified)
            let size=subviews[i].sizeThatFits(.init(width:min(width,ideal.width),height:nil))
            if !row.isEmpty && used+spacing+size.width>width{
                result.append(row);row=[];used=0
            }
            if !row.isEmpty{used+=spacing}
            row.append((i,size));used+=size.width
        }
        if !row.isEmpty{result.append(row)}
        return result
    }
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ())->CGSize{
        let ideal=subviews.reduce(CGFloat(0)){$0+$1.sizeThatFits(.unspecified).width}+spacing*CGFloat(max(0,subviews.count-1))
        let width=max(1,proposal.width ?? ideal)
        let lines=rows(subviews,width:width)
        let height=lines.reduce(CGFloat(0)){$0+($1.map{$0.1.height}.max() ?? 0)}+spacing*CGFloat(max(0,lines.count-1))
        return CGSize(width:width,height:height)
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()){
        var y=bounds.minY
        for row in rows(subviews,width:bounds.width){
            let height=row.map{$0.1.height}.max() ?? 0
            let width=row.reduce(CGFloat(0)){$0+$1.1.width}+spacing*CGFloat(max(0,row.count-1))
            var x=bounds.minX+(centered ? max(0,(bounds.width-width)/2):0)
            for (i,size) in row{
                subviews[i].place(at:CGPoint(x:x,y:y+(height-size.height)/2),anchor:.topLeading,proposal:.init(size))
                x+=size.width+spacing
            }
            y+=height+spacing
        }
    }
}
private enum ChatMetrics {
    static let control:CGFloat=36
    static let gap:CGFloat=8
    static let inset:CGFloat=8
    static let radius:CGFloat=24
}
private struct ChatControlStyle:ButtonStyle {
    var filled=false
    var foreground:Color = .primary
    var embedded=false
    func makeBody(configuration:Configuration)->some View {
        ControlBody(configuration:configuration,filled:filled,foreground:foreground,embedded:embedded)
    }
    private struct ControlBody:View{
        let configuration:ButtonStyle.Configuration
        let filled:Bool
        let foreground:Color
        let embedded:Bool
        @State private var hovered=false
        @Environment(\.isEnabled) private var enabled
        @ViewBuilder var body:some View{
            if embedded{
                configuration.label.foregroundStyle(foreground)
                    .background(filled ? Color.blue.opacity(hovered && enabled ? 0.85:1) : Color.primary.opacity(configuration.isPressed ? 0.15:hovered && enabled ? 0.105:0.045),in:Capsule())
                    .opacity(configuration.isPressed ? 0.76:1)
                    .onHover{hovered=$0}
            }else{
                configuration.label.foregroundStyle(foreground)
                    .glassEffect(filled ? .regular.tint(.blue).interactive(enabled) : .regular.interactive(enabled),in:Capsule())
                    .opacity(enabled ? 1:0.6)
            }
        }
    }
}
private struct ChatControlLabel:View {
    var icon:String
    var text:String?=nil
    var chevron=false
    var body:some View {
        HStack(spacing:6) {
            Image(systemName:icon).font(.system(size:15,weight:.medium)).frame(width:18,height:18)
            if let text {Text(text).font(.system(size:13,weight:.medium)).lineLimit(1)}
            if chevron {Image(systemName:"chevron.down").font(.system(size:9,weight:.semibold)).foregroundStyle(.secondary)}
        }
        .padding(.horizontal,text == nil ? 0:11)
        .frame(minWidth:ChatMetrics.control, minHeight:ChatMetrics.control,maxHeight:ChatMetrics.control)
        .contentShape(Capsule())
    }
}
private struct Composer:View {
    @ObservedObject var store:DesktopStore
    @ObservedObject var voice:DesktopVoice
    @FocusState private var focused:Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dictationTextHeight:CGFloat=48
    @Binding var menu:ComposerMenu?
    let menuContent:(ComposerMenu)->AnyView
    private func toggle(_ kind:ComposerMenu){menu=menu==kind ? nil:kind}
    private func presented(_ kind:ComposerMenu)->Binding<Bool>{
        Binding(get:{menu==kind},set:{show in
            if show{menu=kind}
            else if menu==kind{menu=nil}
        })
    }
    private var capturing:Bool{
        voice.phase == .preparing || voice.phase == .listening || voice.phase == .finalizing
    }
    var body:some View {
        GlassEffectContainer(spacing:0){
        VStack(alignment:.leading,spacing:ChatMetrics.gap){
            DesktopFlowLayout(spacing:ChatMetrics.gap){
                Button{toggle(.model)}label:{
                    selectorText(store.model.map{store.modelTitle($0)} ?? "选择模型",maxWidth:190)
                }
                .buttonStyle(ChatControlStyle())
                .popover(isPresented:presented(.model),arrowEdge:.top){menuContent(.model)}
                .disabled(store.active)
                .accessibilityIdentifier("desktop.composer.model")
                if !store.availableEfforts.isEmpty {
                    Button{toggle(.effort)}label:{
                        selectorText(store.reasoningEffort=="none" ? "即时":"思考 · "+DesktopEffortPresentation.title(store.reasoningEffort,toggle:store.availableEfforts==["none","high"]))
                    }.buttonStyle(ChatControlStyle()).popover(isPresented:presented(.effort),arrowEdge:.top){menuContent(.effort)}.disabled(store.active)
                    .help("调整当前模型的思考强度").accessibilityIdentifier("desktop.composer.effort")
                }else if store.fixedThinking{
                    selectorText("始终思考")
                        .glassEffect(.regular,in:Capsule())
                        .foregroundStyle(.secondary).help("此模型的思考模式不可关闭")
                }
                Button{toggle(.permission)}label:{
                    if store.approvalDisplay.stale { Image(systemName:"wifi.slash") }
                    selectorText(store.approvalModeChanging ? "同步中…" : store.approvalDisplay.label)
                }
                    .buttonStyle(ChatControlStyle()).popover(isPresented:presented(.permission),arrowEdge:.top){menuContent(.permission)}.disabled(store.approvalModeChanging).help(store.approvalModeError ?? "与手机同步权限设置")
                Button{toggle(.workspace)}label:{selectorText(store.workspaceTitle,maxWidth:160)}
                    .buttonStyle(ChatControlStyle()).help("选择工作区").popover(isPresented:presented(.workspace),arrowEdge:.top){menuContent(.workspace)}
            }
            .frame(minHeight:ChatMetrics.control)
            if !store.draftImages.isEmpty{
                HStack(spacing:8){
                    ForEach(store.draftImages,id:\.attachmentId){item in
                        if let img=NSImage(contentsOfFile:item.filePath){
                            ZStack(alignment:.topTrailing){
                                Image(nsImage:img).resizable().scaledToFill().frame(width:66,height:58).clipShape(RoundedRectangle(cornerRadius:8))
                                Button{store.removeDraftImage(item.attachmentId)}label:{Image(systemName:"xmark.circle.fill").foregroundStyle(.white,.black.opacity(0.6))}.buttonStyle(.plain).padding(3)
                            }
                        }
                    }
                    if !store.supportsImages{Text("请切换至支持图片的模型").font(.caption).foregroundStyle(.secondary)}
                    Spacer()
                }
            }
            if !store.ratios.isEmpty{
                HStack(spacing:8){
                    Text("比例").foregroundStyle(.secondary)
                    Picker("比例",selection:$store.mediaOptions.ratio){ForEach(store.ratios,id:\.self){Text($0).tag($0)}}.labelsHidden().frame(width:76)
                    if let v=store.selectedVideo{
                        Picker("分辨率",selection:$store.mediaOptions.resolution){ForEach(v.supportedResolutions,id:\.self){Text($0).tag($0)}}.labelsHidden().frame(width:85)
                        Picker("时长",selection:$store.mediaOptions.duration){ForEach(v.supportedDurations,id:\.self){Text(String($0)+" 秒").tag($0)}}.labelsHidden().frame(width:75)
                        if v.supportsAudio{Toggle("音频",isOn:$store.mediaOptions.audio).toggleStyle(.checkbox)}
                    }
                    Spacer()
                }.font(.caption).disabled(store.active)
            }
            VStack(alignment:.leading,spacing:8){
                if capturing{
                    liveDictationText
                    HStack(alignment:.center,spacing:12){dictationControls}
                }else{
                HStack(alignment:.bottom,spacing:ChatMetrics.gap) {
                Button{toggle(.add)}label:{ChatControlLabel(icon:"plus")}
                    .buttonStyle(ChatControlStyle(embedded:true))
                    .help("添加")
                    .accessibilityIdentifier("desktop.composer.add")
                    .popover(isPresented:presented(.add),arrowEdge:.top){menuContent(.add)}
                TextField("发消息给 iTalk",text:$store.draft,axis:.vertical)
                    .textFieldStyle(.plain).font(.system(size:15)).lineLimit(1...8)
                    .focused($focused).padding(.vertical,8)
                    .frame(minHeight:ChatMetrics.control,alignment:.center)
                    .accessibilityIdentifier("desktop.composer.input")
                Button{menu=nil;focused=false;voice.startDictation(store:store)}label:{ChatControlLabel(icon:"mic")}
                    .buttonStyle(ChatControlStyle(embedded:true))
                    .disabled(store.active || voice.phase != .idle)
                    .help("语音输入")
                    .accessibilityIdentifier("desktop.composer.mic")
                if store.active {
                    Button{Task{await store.stop()}}label:{ChatControlLabel(icon:"stop.fill")}
                        .buttonStyle(ChatControlStyle(filled:true,foreground:.white,embedded:true))
                        .disabled(store.submitting).help("停止回答")
                }else if store.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && store.draftImages.isEmpty && voice.phase == .idle && store.model?.isMedia != true {
                    Button{voice.openAndListen(store:store)}label:{ChatControlLabel(icon:"waveform")}
                        .buttonStyle(ChatControlStyle(filled:true,foreground:.white,embedded:true))
                        .help("开始语音会话").accessibilityLabel("开始语音会话")
                        .accessibilityIdentifier("desktop.composer.voice")
                }else{
                    Button{Task{await store.submit()}}label:{ChatControlLabel(icon:"arrow.up")}
                        .buttonStyle(ChatControlStyle(filled:store.canSend && voice.phase == .idle,foreground:store.canSend && voice.phase == .idle ? .white:.secondary,embedded:true))
                        .disabled(!store.canSend || voice.phase != .idle).keyboardShortcut(.return,modifiers:[.command]).help("发送 (⌘ Return)")
                        .accessibilityIdentifier("desktop.composer.send")
                }
                }
                }
            }
            .padding(ChatMetrics.inset)
            .glassEffect(.regular,in:RoundedRectangle(cornerRadius:ChatMetrics.radius))
            .animation(reduceMotion ? nil:.smooth(duration:0.23),value:capturing)
        }
        }
        .onChange(of:capturing){_,recording in
            if recording{menu=nil;focused=false;dictationTextHeight=48}
            else if voice.phase == .idle && !voice.presented{focused=true}
        }
    }
    private var liveDictationText:some View{
        ScrollViewReader{reader in
            ScrollView{
                VStack(alignment:.leading,spacing:0){
                    let hasText = !store.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                    Text(hasText ? store.draft : (voice.phase == .preparing ? voice.preparation : "说点什么…"))
                        .font(.system(size:15))
                        .foregroundStyle(hasText ? Color.primary:Color.secondary)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .fixedSize(horizontal:false,vertical:true)
                        .padding(.vertical,5)
                        .onGeometryChange(for:CGFloat.self){$0.size.height}action:{h in
                            if abs(dictationTextHeight-h)>0.5{dictationTextHeight=h}
                        }
                        .accessibilityIdentifier("desktop.dictation.transcript")
                    Color.clear.frame(height:1).id("dictation-end")
                }
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectHidden(true,for:.vertical)
            .frame(height:max(48,min(132,dictationTextHeight+1)))
            .onChange(of:store.draft){_,_ in reader.scrollTo("dictation-end",anchor:.bottom)}
            .onChange(of:dictationTextHeight){_,_ in reader.scrollTo("dictation-end",anchor:.bottom)}
        }.padding(.horizontal,10).padding(.top,5)
    }
    @ViewBuilder private var dictationControls:some View{
        Button{voice.discardDictation(store:store)}label:{ChatControlLabel(icon:"xmark")}
            .buttonStyle(ChatControlStyle(embedded:true))
            .help("取消语音输入").accessibilityLabel("取消语音输入")
            .accessibilityIdentifier("desktop.dictation.cancel")
        Group{
            if voice.phase == .listening{
                HStack(spacing:8){
                    Spacer(minLength:0)
                    DesktopInputWaveform(meter:voice.waveformMeter)
                        .frame(maxWidth:.infinity)
                        .accessibilityLabel("正在聆听")
                        .accessibilityIdentifier("desktop.dictation.waveform")
                    Spacer(minLength:0)
                }
            }else{
                HStack(spacing:8){
                    ProgressView().controlSize(.small)
                    Text(voice.label).font(.system(size:13)).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth:.infinity,maxHeight:36)
            }
        }.frame(maxWidth:.infinity,minHeight:36,maxHeight:36)
        Button{voice.finish()}label:{ChatControlLabel(icon:"checkmark")}
            .buttonStyle(ChatControlStyle(filled:true,foreground:.white,embedded:true))
            .disabled(voice.phase != .listening)
            .help("完成语音识别").accessibilityLabel("完成语音识别")
            .accessibilityIdentifier("desktop.dictation.finish")
    }
    private func selectorText(_ text:String,maxWidth:CGFloat=180)->some View{
        Text(text).font(.system(size:13,weight:.medium)).lineLimit(1)
            .frame(maxWidth:maxWidth)
            .padding(.horizontal,14).frame(height:ChatMetrics.control)
            .contentShape(Capsule()).help(text)
    }
}

// Original fine rounded waveform, with a faster microphone envelope.
private struct DesktopInputWaveform:View{
    let meter:DesktopWaveformMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View{
        GeometryReader{geometry in
            let stride:CGFloat=4.5
            let count=max(1,Int(geometry.size.width/stride))
            TimelineView(.animation(minimumInterval:reduceMotion ? 1.0/30:1.0/60)){_ in
                let values=meter.frame(count:count)
                Canvas{context,size in
                    let width:CGFloat=2.5
                    let offset=(size.width-CGFloat(count)*stride)/2
                    for i in 0..<count{
                        let amplitude=min(1,max(0,(values[i]-0.008)*1.5))
                        let height=2.5+CGFloat(pow(amplitude,0.62))*(size.height-6)
                        let rect=CGRect(x:offset+CGFloat(i)*stride+(stride-width)/2,y:(size.height-height)/2,width:width,height:height)
                        context.fill(Path(roundedRect:rect,cornerRadius:width/2),with:.color(Color.primary.opacity(0.30+0.65*amplitude)))
                    }
                }
            }
        }.frame(height:34)
    }
}

private struct Transcript:View {
    @ObservedObject var store:DesktopStore
    let thread:DesktopThread
    let bottomClearance:CGFloat
    @State private var nearEnd=true
    @State private var userScrolling=false
    @State private var layoutGate=ChatLayoutCommitGate()
    private struct ScrollMetrics:Equatable{let atEnd:Bool;let height:CGFloat}
    var body:some View {
      GeometryReader{geometry in
        let topInset=geometry.safeAreaInsets.top
        let fadeHeight=max(76,topInset+52)
        ScrollViewReader{reader in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:14){
                    ForEach(thread.messages){m in MessageRow(message:m,store:store)}
                    if let q=store.question {
                        VStack(alignment:.leading,spacing:10){
                            Text(q.text).font(.system(size:14,weight:.medium))
                            ForEach(q.choices,id:\.self){choice in Button(choice){Task{await store.answer(choice)}}}
                            HStack{TextField("回答问题",text:$store.questionDraft);Button("发送"){Task{await store.answer(store.questionDraft)}}.disabled(store.questionDraft.isEmpty)}
                        }.padding(14).background(Ink.subtle,in:RoundedRectangle(cornerRadius:10))
                    }
                    Color.clear.frame(height:max(0,bottomClearance)).allowsHitTesting(false).accessibilityHidden(true)
                        .id("bottom")
                }.frame(maxWidth:720).padding(.horizontal,28).padding(.top,fadeHeight+12).frame(maxWidth:.infinity,alignment:.center)
            }
                .scrollEdgeEffectHidden(true,for:.vertical)
                .mask(alignment:.top){DesktopChatHeaderFade(height:fadeHeight)}
                .ignoresSafeArea(.container,edges:.top)
                .environment(\.chatLayoutCommitGate,layoutGate)
                .onScrollGeometryChange(for:ScrollMetrics.self){g in
                    .init(atEnd:g.contentSize.height+g.contentInsets.bottom-g.contentOffset.y-g.containerSize.height<90,height:g.contentSize.height)
                }action:{before,after in
                    if userScrolling{nearEnd=after.atEnd}
                    else if nearEnd && abs(after.height-before.height)>0.5{reader.scrollTo("bottom",anchor:.bottom)}
                }
                .onScrollPhaseChange{_,phase in
                    userScrolling=phase == .tracking || phase == .interacting || phase == .decelerating
                    layoutGate.setScrolling(userScrolling)
                }
                .onDisappear{layoutGate.reset()}
                .onAppear{reader.scrollTo("bottom",anchor:.bottom)}
                .onChange(of:thread.messages.last?.lastSeq){_,_ in if nearEnd && !userScrolling {reader.scrollTo("bottom",anchor:.bottom)}}
                .onChange(of:thread.messages.count){_,_ in nearEnd=true;reader.scrollTo("bottom",anchor:.bottom)}
                .onChange(of:bottomClearance){_,_ in if nearEnd && !userScrolling{reader.scrollTo("bottom",anchor:.bottom)}}
        }
      }
    }
}
// IT-1224-ORDER (ReplyLayout.swift). Only a completed native step of
// this message may supply a desktop-owned screenshot. Never use a model URL.
private struct DesktopReplyScreenshot: View {
    let taskID: String
    @State private var preview: NSImage?
    @State private var failed = false
    @State private var retry = 0
    @State private var showing = false

    var body: some View {
        Group {
            if let preview {
                Button { showing = true } label: {
                    Image(nsImage: preview).resizable().scaledToFit()
                        .frame(maxWidth: 560).clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain).accessibilityLabel("查看 Mac 截图")
                .sheet(isPresented: $showing) {
                    VStack(alignment: .trailing) {
                        Button("关闭") { showing = false }.keyboardShortcut(.cancelAction)
                        Image(nsImage: preview).resizable().scaledToFit()
                    }.padding().frame(minWidth: 480, idealWidth: 940, minHeight: 320, idealHeight: 650)
                }
            } else if failed {
                Button("无法读取这张截图，重试") { retry += 1 }.buttonStyle(.link)
            } else {
                ProgressView("正在读取截图").controlSize(.small)
            }
        }
        .task(id: retry) {
            guard preview == nil else { return }
            failed = false
            do {
                let bytes = try await DesktopScreenshotData.load(taskID)
                try Task.checkCancellation()
                preview = NSImage(data: bytes)
                failed = preview == nil
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

private struct MessageRow:View {
    let message:DesktopMessage
    @ObservedObject var store:DesktopStore
    @State private var activity=false
    @State private var copied=false
    private var live:Bool{["queued","running"].contains(message.state)}
    private var provisionalAnswer:String?{live && message.text.isEmpty ? message.runtimeTrace?.chatPreview.flatMap(ReplyLayout.preview):nil}
    private var archivedStop: (trace: AgentTrace, answer: String)? {
        live || message.role == "user" ? nil : message.runtimeTrace?.legacyConnectionDisplay(for: message.text)
    }

    // IT-1224-ORDER (ReplyLayout.swift). Mirroring a transcript does not
    // transfer the phone's underlying media files or authorize a host read.
    @ViewBuilder private func orderedAnswer(_ layout: ReplyLayout) -> some View {
        ForEach(Array(layout.parts.enumerated()), id: \.offset) { index, part in
            switch part {
            case .markdown(let text):
                DesktopMarkdownAnswer(text: text, streaming: live && index == layout.parts.count - 1)
                    .equatable().environment(\.genUINamespace,"message:\(message.id.uuidString)")
            case .attachment(let asset, _):
                if asset.kind == .card {
                    if let trace = message.runtimeTrace, let step = trace.steps.first(where: { $0.id == asset.id }),
                       !step.belongsInHistoryOnly(hasReply: true),
                       !step.facts.contains(where: { $0.label == "__card" && $0.value == "music" }) || step.id == trace.latestMusicCardStepID {
                        DesktopStepResult(step: step)
                    }
                } else if asset.kind == .screenshot, message.mirrored != true,
                          message.runtimeTrace?.steps.contains(where: { $0.state == .succeeded && $0.hostJobID == asset.id }) == true {
                    DesktopReplyScreenshot(taskID: asset.id).id(asset)
                } else {
                    Label(asset.kind == .video ? "此设备暂无这段视频" : "此设备暂无这张图片",
                          systemImage: asset.kind == .video ? "video" : "photo")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    var body:some View {
        let layout = ReplyLayout(message.text)
        let preview = provisionalAnswer
        let visibleAnswer = preview ?? archivedStop?.answer ?? message.text
        if message.role=="user" {
            HStack {Spacer(minLength:48);VStack(alignment:.trailing,spacing:8){
                if let images=message.images{
                    HStack(spacing:8){ForEach(images,id:\.attachmentId){item in
                        if let img=NSImage(contentsOfFile:item.filePath){Image(nsImage:img).resizable().scaledToFit().frame(maxWidth:150,maxHeight:150).clipShape(RoundedRectangle(cornerRadius:10))}
                    }}
                }
                if !message.text.isEmpty { Text(message.text).font(.system(size:17)).textSelection(.enabled).padding(.horizontal,15).padding(.vertical,10).background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:20,style:.continuous)) }
            }.frame(maxWidth:570,alignment:.trailing)}
        }else{
            VStack(alignment:.leading,spacing:14){
                if let trace=message.runtimeTrace, trace.hasActivityHistory {
                    DesktopRuntimeTimeline(trace:archivedStop?.trace ?? trace,message:message,store:store,placed:layout.placed)
                } else if !message.reasoning.isEmpty || !message.traces.isEmpty {
                    // IT-1224-RUN. Older records have no ordered event IDs or
                    // reliable step times. Group them without inventing a sequence.
                    // IT-1224-TEXT (AssistantCore/Conversation.swift). Older
                    // desktop turns use the same unadorned history controls.
                    RuntimeDisclosure(expanded: $activity, identifier: "agent.trace.legacy") {
                        RareAIStatusView(kind: live ? .thinking : .done,
                                         label: live ? "正在处理" : "处理过程", startedAt: live ? message.createdAt : nil)
                    } details: {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(message.traces.enumerated()), id: \.offset) { _, line in
                                Text(verbatim: line).font(.subheadline).foregroundStyle(RareUIStyle.processInk).textSelection(.enabled)
                            }
                            if !message.reasoning.isEmpty {
                                RuntimeReasoningReader(notes: [.init(id: "legacy", text: message.reasoning, finished: !live)])
                            }
                        }
                    }
                    .onChange(of: live) { _,_ in activity = false }
                } else if live, message.mediaStatus == nil {
                    RareAIStatusView(kind: visibleAnswer.isEmpty ? .thinking : .writing, label: visibleAnswer.isEmpty ? "思考中" : "正在回复", startedAt: message.createdAt)
                }
                if let status=message.mediaStatus{Text(status).font(.system(size:13)).foregroundStyle(.secondary)}
                if let file=message.generatedFile,let url=store.mediaURL(file){
                    if let img=NSImage(contentsOf:url){Image(nsImage:img).resizable().scaledToFit().frame(maxWidth:480).clipShape(RoundedRectangle(cornerRadius:12))}
                    HStack{
                        Button("打开文件"){NSWorkspace.shared.open(url)}
                        Button("在 Finder 中显示"){NSWorkspace.shared.activateFileViewerSelecting([url])}
                    }.buttonStyle(.link)
                }
                if !layout.placed.isEmpty {
                    orderedAnswer(layout)
                } else if !visibleAnswer.isEmpty {
                    DesktopMarkdownAnswer(text:visibleAnswer,streaming:live,provisional:preview != nil).equatable()
                        // IT1225-TRACE. The parser's last draft must not gain
                        // interactions when the accepted message arrives.
                        .id(preview != nil)
                        .disabled(preview != nil)
                        .environment(\.genUINamespace,"message:\(message.id.uuidString)")
                }
                ForEach((message.nativeComponents ?? []).filter{ c in
                    if case .approval = c.content, message.mirrored==true{return false};return true
                }){component in
                    DesktopNativeCard(component:component,messageID:message.id,store:store,mirrored:message.mirrored==true)
                }
                ForEach(store.approvals.filter{$0.taskID==message.taskID && !(message.presentation?.taskLinks?.values.contains($0.taskID) ?? false)}){a in
                    VStack(alignment:.leading,spacing:10){
                        Text("需要确认").font(.system(size:13,weight:.medium))
                        Text(a.summary).font(.system(size:13)).textSelection(.enabled)
                        if !a.detail.isEmpty {DisclosureGroup("操作详情"){Text(a.detail).font(.system(size:11,design:.monospaced)).textSelection(.enabled)}}
                        HStack{Spacer();Button("拒绝"){Task{await store.resolve(a,allow:false)}};Button("允许一次"){Task{await store.resolve(a,allow:true)}}.buttonStyle(.borderedProminent)}
                    }.padding(14).overlay(RoundedRectangle(cornerRadius:12).strokeBorder(Ink.line))
                }
                if message.state=="paused" {
                    Label("任务已暂缓 · 原进度保留，可在同一对话继续",systemImage:"pause.circle").font(.system(size:12)).foregroundStyle(.secondary)
                }
                if message.state=="failed" || message.state=="cancelled"{Text(message.state=="failed" ? "任务未完成":"任务已停止").font(.system(size:12)).foregroundStyle(.secondary)}
                if !live, !MarkdownBlock.stripImageFences(message.text).isEmpty {
                    HStack(spacing:4){
                        Button{
                            NSPasteboard.general.clearContents();NSPasteboard.general.setString(MarkdownBlock.stripImageFences(visibleAnswer),forType:.string)
                            copied=true
                            Task{try? await Task.sleep(for:.seconds(1.6));copied=false}
                        }label:{Image(systemName:copied ? "checkmark":"doc.on.doc").foregroundStyle(copied ? .green:.secondary).frame(width:34,height:30).contentShape(Rectangle())}
                        .help("复制回答")
                        Spacer(minLength:0)
                        if let trace=message.runtimeTrace{DesktopSourcesPill(sources:trace.steps.flatMap(\.sources))}
                    }.font(.system(size:15)).buttonStyle(.plain).foregroundStyle(.secondary).padding(.leading,-8)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}
private struct Inspector:View {
    @ObservedObject var store:DesktopStore
    var body:some View{
        ScrollView {
            VStack(alignment:.leading,spacing:19){
                HStack {Text("工作区").font(.system(size:14,weight:.semibold));Spacer();Button{store.showInspector=false}label:{Image(systemName:"sidebar.right")}.buttonStyle(.plain)}
                Button{store.chooseWorkspace()}label:{HStack{Image(systemName:"folder");Text(store.workspaceTitle).lineLimit(1);Spacer();Image(systemName:"chevron.right").font(.system(size:10))}.font(.system(size:13))}.buttonStyle(.plain)
                Divider()
                Text("Skills").font(.system(size:13,weight:.semibold))
                if store.skills.isEmpty{Text("尚未获取技能列表").font(.system(size:12)).foregroundStyle(.secondary)}
                ForEach(store.skills){skill in VStack(alignment:.leading,spacing:4){Label(skill.name,systemImage:"sparkle").font(.system(size:12,weight:.medium));Text(skill.detail).font(.system(size:11)).foregroundStyle(.secondary).lineLimit(3)}}
                Divider()
                Text("连接").font(.system(size:13,weight:.semibold))
                Label(store.online ? "本地 Agent 已连接":"未连接",systemImage:store.online ? "checkmark.circle":"circle.dashed").font(.system(size:12)).foregroundStyle(.secondary)
                Button("管理手机"){store.openPair()}.controlSize(.small)
            }.padding(18)
        }.background(Ink.surface.opacity(0.45))
    }
}
struct PairSheet:View {
    @ObservedObject var store:DesktopStore
    @Environment(\.dismiss) private var dismiss
    @State private var copied=false
    @State private var removal:PhoneDevice?
    var body:some View {
        VStack(alignment:.leading,spacing:18){
            HStack{
                Label("连接手机",systemImage:"iphone").font(.system(size:19,weight:.semibold))
                Spacer()
                Button{dismiss()}label:{Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)}.buttonStyle(.plain)
            }
            Text("在 iPhone 上打开 iTalk → 设置 → 我的电脑，扫描本机生成的二维码。").font(.system(size:13)).foregroundStyle(.secondary)
            if let fp=store.pairFingerprint {
                VStack(spacing:14){Text("\(store.phoneName ?? "iPhone") 请求连接");Text(fp).font(.system(size:25,design:.monospaced)).textSelection(.enabled);Text("请核对手机上的安全码。首次配对后会自动准备安全跨网连接，必要时通过公共发现与加密中继通信；可在设置中关闭。仅此授权手机可访问。") .foregroundStyle(.secondary).font(.system(size:12)).fixedSize(horizontal:false,vertical:true);HStack{Button("拒绝"){store.confirmPair(false)};Button("确认连接"){store.confirmPair(true)}.buttonStyle(.borderedProminent)}}.frame(maxWidth:.infinity).padding(.vertical,20)
            }else if let link=store.pairingLink {
                VStack(spacing:12){
                    if let qr=qrImage(link){Image(nsImage:qr).interpolation(.none).resizable().scaledToFit().frame(width:245,height:245).padding(12).background(.white,in:RoundedRectangle(cornerRadius:13))}
                    Text("二维码五分钟内有效，请勿分享。").font(.system(size:12)).foregroundStyle(.secondary)
                    HStack{Button("取消"){store.cancelPair()};Button(copied ? "已复制":"复制配对链接"){NSPasteboard.general.clearContents();NSPasteboard.general.setString(link,forType:.string);copied=true}}
                }.frame(maxWidth:.infinity)
            }else{
                HStack{Circle().fill(store.online ? .green:.gray).frame(width:7,height:7);Text(store.online ? store.name+" · 服务已就绪":"连接服务未启动").font(.system(size:13));Spacer();if store.pairing{ProgressView().controlSize(.small)}}
                Button(store.online ? "生成配对二维码":store.installing ? "启动中…":"启动连接服务"){
                    copied=false
                    if store.online{store.beginPair()}else{Task{await store.install();if store.online{store.beginPair()}}}
                }.buttonStyle(.borderedProminent).disabled(store.pairing || store.installing)
            }
            if !store.pairStatus.isEmpty{Text(store.pairStatus).font(.system(size:12)).foregroundStyle(.secondary)}
            Divider()
            Text("已连接设备").font(.system(size:13,weight:.semibold))
            if store.devices.isEmpty{Text("尚未连接手机").font(.system(size:12)).foregroundStyle(.secondary)}
            ForEach(store.devices){d in HStack{Image(systemName:"iphone");Text(d.name);Spacer();Button("移除"){removal=d}.buttonStyle(.borderless).foregroundStyle(.secondary)}.font(.system(size:13))}
            Spacer(minLength:0)
        }.padding(24).frame(width:450).frame(minHeight:340)
            .alert("移除手机连接？",isPresented:Binding(get:{removal != nil},set:{if !$0{removal=nil}})){
                Button("取消",role:.cancel){removal=nil}
                Button("移除",role:.destructive){if let d=removal{Task{await store.revoke(d)}};removal=nil}
            }message:{Text("此手机将不再拥有访问本机的权限。")}
    }
    private func qrImage(_ uri:String)->NSImage? {
        let f=CIFilter.qrCodeGenerator();f.message=Data(uri.utf8);f.correctionLevel="M"
        guard let ci=f.outputImage?.transformed(by:CGAffineTransform(scaleX:6,y:6)),let cg=CIContext().createCGImage(ci,from:ci.extent)else{return nil}
        return NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
    }
}
