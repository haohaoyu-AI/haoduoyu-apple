import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#endif

struct ShellView: View {
    let shell: WebShell

    var body: some View {
        ZStack {
            // 时钟后面那一条跟网页同色。网页往上滚时，字不会钻到时钟和灵动岛底下。
            Color(hex: shell.color).ignoresSafeArea()
            WebContainer(shell: shell)
                #if os(iOS)
                // 底部横条由网页自己让开，键盘也由网页自己处理。
                .ignoresSafeArea(.container, edges: .bottom)
                .ignoresSafeArea(.keyboard)
                #endif
                .opacity(shell.phase == .failed ? 0 : 1)
                .accessibilityHidden(shell.phase == .failed)
            if shell.phase == .failed { Notice(shell: shell) }
        }
        .overlay(alignment: .bottom) { if let batch = shell.batch { DownloadBar(text: batch.text) { shell.cancelDownloads() } } }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIContentSizeCategory.didChangeNotification)) { _ in shell.textSizeChanged() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            if let frame, frame.height > 120 { shell.send("keyboard(true)") }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in shell.send("keyboard(false)") }
        #endif
        // Mac 上关了窗口 App 还在，测试用的探针不能跟着窗口停，由 Mac 的入口来开。
        #if DEBUG && os(iOS)
        .task { await Probe.run(shell) }
        #endif
    }
}

/// 没打开时的说明。能自己好的会自己重试，说明留到网页真的出来。
private struct Notice: View {
    let shell: WebShell

    private var words: (title: String, body: String, line: String) {
        switch shell.failure {
        case .offline: ("需要联网一次", "第一次打开要先连上网络，读取一次网站。之后断网也能打开，用上次读到的网页和记录。", offline)
        case .stuck: ("网站暂时打不开", "网页已经打开，但内容一直没出来。可以再等一会儿，也可以点“重试”。", "")
        case .site, nil: ("网站暂时打不开", "已经连上网络，但还没打开网站。稍后会自动重试，也可以点“重试”。", "正在等网站响应…")
        }
    }

    private var offline: String {
        if shell.online { return "网络已连接，正在打开网站…" }
        #if os(iOS)
        return "连上网络后会自动进入。如果手机刚问过能不能使用无线数据，请选“WLAN 与蜂窝网络”。"
        #else
        return "连上网络后会自动进入。"
        #endif
    }

    var body: some View {
        VStack(spacing: 12) {
            Text(words.title).font(.headline)
            Text(words.body).font(.subheadline)
            if !words.line.isEmpty { Text(words.line).font(.footnote).opacity(0.7) }
            Button("重试") { shell.open() }.buttonStyle(.borderedProminent).padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Color(hex: shell.color).isDark ? Color.white : Color(hex: "#282725"))
        .tint(Color(hex: "#c64e2a"))
        .padding(28)
        .frame(maxWidth: 420)
    }
}

private struct DownloadBar: View {
    let text: String
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ProgressView().controlSize(.small)
            Text(text).font(.subheadline)
            Button("取消", action: cancel).font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 96)
    }
}

extension Color {
    /// 网页给的 #rgb 或 #rrggbb。看不懂的当默认皮肤的底色。
    init(hex: String) {
        var digits = hex.dropFirst().map(String.init)
        if digits.count == 3 { digits = digits.flatMap { [$0, $0] } }
        let value = digits.count == 6 ? Int(digits.joined(), radix: 16) ?? 0xF7F6F2 : 0xF7F6F2
        self.init(.sRGB, red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    var isDark: Bool {
        let color = resolve(in: EnvironmentValues())
        return 0.299 * color.red + 0.587 * color.green + 0.114 * color.blue < 0.5
    }
}

#if os(iOS)
private struct WebContainer: UIViewRepresentable {
    let shell: WebShell

    func makeCoordinator() -> EdgeSwipe { EdgeSwipe(shell: shell) }

    func makeUIView(context: Context) -> WKWebView {
        let swipe = UIScreenEdgePanGestureRecognizer(target: context.coordinator, action: #selector(EdgeSwipe.moved))
        swipe.edges = .left
        swipe.delegate = context.coordinator
        shell.web.addGestureRecognizer(swipe)
        return shell.web
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// 从左边缘往右滑是返回。不用系统那一种：它不管网页上开着什么面板，拖的时候还会露出上一页的旧画面，退出登录后那是别人不该看见的。
@MainActor
private final class EdgeSwipe: NSObject, UIGestureRecognizerDelegate {
    private weak var shell: WebShell?
    init(shell: WebShell) { self.shell = shell }

    @objc func moved(_ swipe: UIScreenEdgePanGestureRecognizer) {
        guard swipe.state == .ended, swipe.translation(in: swipe.view).x > 60 || swipe.velocity(in: swipe.view).x > 500 else { return }
        shell?.goBack()
    }

    /// 正按着说话时，拇指很容易往右滑。那时不算返回，底下那一截也不算。
    func gestureRecognizerShouldBegin(_ swipe: UIGestureRecognizer) -> Bool {
        guard let shell, let view = swipe.view else { return false }
        return shell.web.microphoneCaptureState == .none && swipe.location(in: view).y < view.bounds.height - 160
    }

    func gestureRecognizer(_ swipe: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#else
private struct WebContainer: NSViewRepresentable {
    let shell: WebShell
    func makeNSView(context: Context) -> WKWebView { shell.web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
