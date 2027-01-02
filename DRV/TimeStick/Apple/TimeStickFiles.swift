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
