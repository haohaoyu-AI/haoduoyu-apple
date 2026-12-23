import SwiftUI

@main
struct HaoduoyuApp: App {
    @State private var shell = {
        let shell = WebShell()
        shell.open()
        return shell
    }()

    var body: some Scene {
        Window("好多鱼", id: "main") {
            ShellView(shell: shell)
                .frame(minWidth: 480, minHeight: 560)
                #if DEBUG
                .task { await Probe.picture(shell) }
                #endif
        }
        .defaultSize(width: 1200, height: 820)
    }
}
