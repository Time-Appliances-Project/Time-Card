import SwiftUI
import WebKit
#if os(iOS)
import UIKit
private typealias StickRepresentable = UIViewRepresentable
#else
import AppKit
private typealias StickRepresentable = NSViewRepresentable
#endif

// File-backed, app-only UI. Never give navigated content a hardware message channel.
struct TimeStickWorkspace: StickRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }
    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { context.coordinator.start() }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.close(view) }
    #else
    func makeNSView(context: Context) -> WKWebView { context.coordinator.start() }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.close(view) }
    #endif

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
        private let driver = StudioStickDriver()
        private let index = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "TimeStick")
        private var closed = false
        private var retiring: Task<Void, Never>?

        func start() -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "timeStick")
            #if os(macOS)
            config.userContentController.addUserScript(WKUserScript(source: "window.studioMac=true",
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
            #else
            NotificationCenter.default.addObserver(self, selector: #selector(suspend),
                                                   name: UIApplication.didEnterBackgroundNotification, object: nil)
            #endif
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = self
            web.uiDelegate = self
            if let index {
                web.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
            } else {
                web.loadHTMLString("<p>Time Stick resources are missing. Rebuild Studio with the Time Stick bundle.</p>", baseURL:nil)
            }
            return web
        }

        @objc private func suspend() {
            guard retiring == nil else { return }
            #if os(iOS)
            let background = UIApplication.shared.beginBackgroundTask(withName: "Stop Time Stick")
            #endif
            retiring = Task {
                await driver.shutdown()
                retiring = nil
                #if os(iOS)
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
                #endif
            }
        }

        func close(_ web: WKWebView) {
            closed = true
            NotificationCenter.default.removeObserver(self)
            web.configuration.userContentController.removeScriptMessageHandler(forName: "timeStick", contentWorld: .page)
            web.stopLoading()
            suspend()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            suspend()
            if !closed { webView.reload() }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let target = navigationAction.request.url
            let allowed = index.map { $0 == target } ?? (target?.absoluteString == "about:blank")
            decisionHandler(!closed && navigationAction.targetFrame?.isMainFrame == true && allowed ? .allow : .cancel)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard !closed, let index, message.frameInfo.isMainFrame, message.webView?.url == index,
                  let payload = message.body as? [String:Any],
                  let method = payload["method"] as? String, let args = payload["args"] as? [Any] else {
                replyHandler(nil, "Time Stick workspace unavailable."); return
            }
            Task {
                do {
                    await retiring?.value
                    guard !closed else { throw TimeStickClockError("Workspace closed.") }
                    let value: Any
                    switch method {
                    case "keys", "read", "write", "remove": value = try storage(method, args)
                    #if os(macOS)
                    case "community": value = try await StickCommunity.exchange(args)
                    #endif
                    case "share":
                        try share(args, from: message.webView)
                        value = NSNull()
                    default: value = try await driver.call(method, args)
                    }
                    replyHandler(value, nil)
                } catch { replyHandler(nil, error.localizedDescription) }
            }
        }

        private func storage(_ method: String, _ args: [Any]) throws -> Any {
            let fm = FileManager.default
            let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "TimeCardStudio").appendingPathComponent("StickStorage")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            if method == "keys" { return try fm.contentsOfDirectory(atPath: root.path) }
            guard let key = args.first as? String, key.range(of: #"^[a-zA-Z0-9_-][a-zA-Z0-9._:-]{0,219}$"#,
                                                              options: .regularExpression) != nil else {
                throw TimeStickClockError("Invalid Time Stick record name.")
            }
            let path = root.appendingPathComponent(key)
            if method == "write" {
                guard let value = args.last as? String, args.count == 2, value.utf8.count <= 16 * 1024 * 1024 else {
                    throw TimeStickClockError("Time Stick record too large.")
                }
                try Data(value.utf8).write(to: path, options: .atomic)
            } else if fm.fileExists(atPath: path.path) {
                if method == "read" { return try String(contentsOf: path, encoding: .utf8) }
                try fm.removeItem(at: path)
            }
            return NSNull()
        }
    }
}
