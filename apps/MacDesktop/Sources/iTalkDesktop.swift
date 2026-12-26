import SwiftUI
import AppKit

private final class DesktopApplicationDelegate:NSObject,NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { false }
}

@main struct iTalkDesktopApp:App {
    @NSApplicationDelegateAdaptor(DesktopApplicationDelegate.self) private var appDelegate
    @StateObject private var store: DesktopStore
    @Environment(\.openWindow) private var openWindow
    init() {
        // IT-1222-HANDOFF (RemoteAgent/Client.swift). User-initiated and login
        // launches must attach even when no conversation window appears.
        let model = DesktopStore()
        _store = StateObject(wrappedValue: model)
        model.ensureNativeBridge()
    }
    var body:some Scene {
        WindowGroup("",id:"main"){
            DesktopRoot(store:store).frame(minWidth:520,minHeight:460)
        }
        .defaultSize(width:1160,height:780)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing:.newItem){Button("新对话"){store.newThread();focusMain()}.keyboardShortcut("n",modifiers:.command)}
            CommandGroup(replacing:.appSettings){
                Button("设置…"){openWindow(id:"settings")}.keyboardShortcut(",",modifiers:.command)
            }
            CommandGroup(after:.textEditing){Button("搜索对话"){store.focusSearch += 1;focusMain()}.keyboardShortcut("f",modifiers:.command)}
            CommandMenu("设备"){Button("连接手机…"){if NSApp.keyWindow?.identifier?.rawValue.hasPrefix("settings") == true{store.openPair(inSettings:true)}else{focusMain();store.openPair()}}.keyboardShortcut("p",modifiers:[.command,.shift])}
        }
        Window("设置", id: "settings") {
            DesktopSettingsWindow(store: store)
        }
        .defaultSize(width: 860, height: 640)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
    }
    private func focusMain() {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main-") == true && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}
