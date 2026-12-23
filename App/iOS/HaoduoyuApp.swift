import SwiftUI

@main
struct HaoduoyuApp: App {
    @State private var shell = WebShell(home: Site.home)

    var body: some Scene {
        WindowGroup { ShellView(shell: shell) }
    }
}
