import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension TimeStickWorkspace.Coordinator {
    #if os(macOS)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard frame.isMainFrame, let window = webView.window else { completionHandler(nil); return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { response in completionHandler(response == .OK ? panel.urls : nil) }
    }
    #endif

    func share(_ args: [Any], from view: WKWebView?) throws {
        guard let view, args.count == 2, let name = args[0] as? String, let text = args[1] as? String,
              text.utf8.count <= 64 * 1024 * 1024,
              name.range(of: #"^[a-zA-Z0-9_-][a-zA-Z0-9._:-]{0,200}\.(json|csv|txt)$"#, options:.regularExpression) != nil else {
            throw TimeStickClockError("Invalid export file.")
        }
        #if os(iOS)
        guard var presenter = view.window?.rootViewController else { throw TimeStickClockError("Cannot present export.") }
        while let active = presenter.presentedViewController { presenter = active }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let file = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: file, options: .atomic)
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        sheet.completionWithItemsHandler = { _,_,_,_ in try? FileManager.default.removeItem(at: dir) }
        presenter.present(sheet, animated: true)
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if panel.runModal() == .OK, let file = panel.url { try Data(text.utf8).write(to: file, options: .atomic) }
        #endif
    }
}

#if os(macOS)
// WKWebView file origins are not web clients of the conference API. Only allow
// the community workflow, without cookies, credential persistence or redirects.
final class StickCommunity: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    static func exchange(_ args: [Any]) async throws -> String {
        guard let args = args as? [String], args.count == 4,
              let url = URL(string: "https://api.ispcs.app" + args[0]),
              url.host == "api.ispcs.app", url.scheme == "https", args[2].utf8.count < 131072,
              ["GET","DELETE","POST"].contains(args[1]),
              (["/v1/auth/password/sign-in", "/v1/auth/logout"].contains(url.path) && args[1] == "POST" ||
              url.path.range(of: #"^/v1/events/ispcs-202[67]/timestick/(contest(/entries|/entry)?|orders(/[a-zA-Z0-9_-]+/cancel)?)$"#,
                             options:.regularExpression) != nil) else {
            throw TimeStickClockError("Invalid ISPCS request.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.httpMethod = args[1]
        request.setValue("application/json", forHTTPHeaderField:"Content-Type")
        if !args[2].isEmpty { request.httpBody = Data(args[2].utf8) }
        if !args[3].isEmpty { request.setValue("Bearer " + args[3], forHTTPHeaderField:"Authorization") }
        let session = URLSession(configuration:.ephemeral, delegate:StickCommunity(), delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              bytes.count < 4 * 1024 * 1024, let text = String(data: bytes, encoding:.utf8) else {
            throw TimeStickClockError("ISPCS request failed. Check your account and conference edition.")
        }
        return text
    }
}
#endif
