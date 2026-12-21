// SPDX-License-Identifier: BSD-3-Clause
#if !APP_STORE
  import AppKit
  import SwiftUI
  import WebKit
  import CoreMIDI

  enum TimingPane: String, CaseIterable, Identifiable {
    case design, hostpage, bench, charts, logs, stickpage, boxpage, measure
    var id: String { rawValue }
    var title: String {
      switch self {
      case .design: "Designer"
      case .hostpage: "Clocks & ports"
      case .bench: "Servo lab"
      case .charts: "Analyzer"
      case .logs: "Logbook"
      case .stickpage: "Time Stick"
      case .boxpage: "PTPBox"
      case .measure: "Measurements"
      }
    }
  }

  struct TimingWorkspace: View {
    @ObservedObject var session: TimingSession
    @State private var setup = false
    @State private var sudo = false
    @State private var control = false
    @AppStorage("TimingSSH") private var host = "user@timing-host"
    var body: some View {
      VStack(spacing: 0) {
        Picker(
          "Timing tool", selection: Binding(get: { session.page }, set: { session.select($0) })
        ) {
          ForEach(TimingPane.allCases) { item in Text(item.title).tag(item) }
        }.pickerStyle(.segmented).labelsHidden().padding(9).disabled(!session.ready)
        Divider()
        ZStack {
          if let web = session.surface {
            InstrumentSurface(web: web).id(ObjectIdentifier(web))
          }
          if !session.ready {
            VStack(spacing: 14) {
              if session.error.isEmpty {
                ProgressView("Starting timing engine…")
              } else {
                Text(session.error).textSelection(.enabled)
                Button("Restart offline") { session.launch() }
              }
            }.padding(20)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        HStack(spacing: 10) {
          Button {
            control = false
            setup = true
          } label: {
            Label("Timing host", systemImage: "network")
          }
          Text(session.status).font(.caption).lineLimit(1).help(session.status)
          Spacer()
          if let value = session.offset {
            Text(String(format: "%.6g ns", value)).monospacedDigit().help(session.trace)
          }
          Button("Plan comparisons") { session.run("window.studio.compare()") }.disabled(
            !session.connected)
          Button("Stop jobs") { session.run("window.studio.halt()") }.disabled(!session.running)
        }.padding(9)
      }
      .task { if session.surface == nil && session.error.isEmpty { session.launch() } }
      .sheet(isPresented: $setup) {
        VStack(alignment: .leading, spacing: 15) {
          Text("Linux timing host").font(.title2.bold())
          TextField("SSH alias or user@host", text: $host)
          Toggle("Use noninteractive sudo for PHC access", isOn: $sudo)
          Toggle("Allow reviewed clock and pin changes", isOn: $control)
          Text(
            "Uses this Mac’s verified SSH hosts and keys. Enable sudo only on a trusted host that needs elevated clock access. Changes to this session clear unsaved traces."
          ).foregroundStyle(.secondary)
          if control {
            Text(
              "Timing control can affect network clocks and PPS outputs. Each plan still requires review."
            ).foregroundStyle(.orange)
          }
          HStack {
            Button("Cancel") { setup = false }.keyboardShortcut(.cancelAction)
            Spacer()
            Button("Work offline") { switchTo("") }
            Button(control ? "Connect with control" : "Connect read only") { switchTo(host) }
              .disabled(
                host.range(of: "^[A-Za-z0-9_][A-Za-z0-9_@.:-]{0,180}$", options: .regularExpression)
                  == nil)
          }
        }.padding(23).frame(width: 480)
      }
    }
    private func switchTo(_ target: String) {
      if session.canLeave() {
        setup = false
        session.launch(host: target, sudo: sudo, control: control)
      }
    }
  }
  private struct InstrumentSurface: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
  }

  @MainActor
  final class TimingSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate,
    WKScriptMessageHandler, WKScriptMessageHandlerWithReply
  {
    @Published private(set) var surface: WKWebView?
    @Published private(set) var ready = false
    @Published private(set) var running = false
    @Published private(set) var connected = false
    @Published private(set) var page: TimingPane = .design
    @Published private(set) var error = ""
    @Published private(set) var status = "Offline"
    @Published private(set) var offset: Double?
    var trace = ""
    private var process: Process?
    private var input: Pipe?
    private var port = 0
    private var device = false
    private var recording = false
    private var output: FileHandle?
    private let midi = StickMIDI()
    private var generation = 0

    func launch(host: String = "", sudo: Bool = false, control: Bool = false) {
      finish()
      let number = generation
      status = "Starting…"
      error = ""
      let directory = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TimingEngine")
      let p = Process()
      let pipe = Pipe()
      let stdin = Pipe()
      p.executableURL = directory.appendingPathComponent("TimingEngine")
      p.currentDirectoryURL = directory
      var args = ["--native"]
      if host.isEmpty {
        args.append("--offline")
      } else {
        args += ["--ssh", host, "--observe"]
        if sudo { args.append("--sudo") }
        if control { args.append("--control") }
      }
      p.arguments = args
      p.standardInput = stdin
      p.standardOutput = pipe
      p.terminationHandler = { [weak self] _ in
        Task { @MainActor in
          guard let self, self.generation == number else { return }
          self.finish()
          self.error = "Timing engine stopped. Check the host before restarting."
        }
      }
      do { try p.run() } catch {
        self.error = error.localizedDescription
        return
      }
      process = p
      input = stdin
      Task {
        let line = await Task.detached {
          var bytes = Data()
          while bytes.count < 512 {
            let part = pipe.fileHandleForReading.availableData
            if part.isEmpty { break }
            bytes.append(part)
            if bytes.contains(10) { break }
          }
          return String(decoding: bytes.prefix(while: { $0 != 10 }), as: UTF8.self)
        }.value
        guard number == generation else { return }
        guard let url = URL(string: line), url.scheme == "http", url.host == "127.0.0.1",
          let port = url.port, url.path.hasPrefix("/start/")
        else {
          finish()
          error = "Unable to initialize the private timing session."
          return
        }
        self.port = port
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let scripts = config.userContentController
        scripts.add(self, name: "timing")
        scripts.addScriptMessageHandler(self, contentWorld: .page, name: "instrument")
        if let draft = UserDefaults.standard.string(forKey: "TimingDraft"),
          let bytes = try? JSONEncoder().encode(draft)
        {
          let script =
            "if(location.port==='\(port)')localStorage.setItem('studio-draft',\(String(decoding:bytes,as:UTF8.self)));"
          scripts.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.configuration.preferences.isElementFullscreenEnabled = true
        self.surface = web
        web.load(URLRequest(url: url))
      }
      Task {
        try? await Task.sleep(for: .seconds(20))
        if generation == number && !ready {
          finish()
          error = "The local timing session did not become ready."
        }
      }
    }

    func canLeave() -> Bool {
      guard output != nil || recording || running || device else { return true }
      let alert = NSAlert()
      if output != nil || recording {
        alert.messageText = "Finish recording in Logbook first."
        alert.runModal()
        return false
      }
      alert.messageText = "Stop this timing session?"
      alert.informativeText = "This disconnects devices and stops Studio timing jobs."
      alert.addButton(withTitle: "Stop session")
      alert.addButton(withTitle: "Cancel")
      return alert.runModal() == .alertFirstButtonReturn
    }

    func sleep() {
      guard process != nil || surface != nil else { return }
      finish()
      error = "Timing paused when the Mac went to sleep. Reconnect to resume."
    }
    func finish() {
      generation += 1
      ready = false
      running = false
      connected = false
      recording = false
      device = false
      offset = nil
      midi.stop()
      try? output?.close()
      output = nil
      surface?.configuration.userContentController.removeAllScriptMessageHandlers()
      surface?.stopLoading()
      surface = nil
      try? input?.fileHandleForWriting.close()
      input = nil
      process = nil
      port = 0
      status = "Offline"
    }
    func select(_ pane: TimingPane) {
      page = pane
      run("window.studio.select('\(pane.rawValue)')")
    }
    func run(_ js: String) {
      if ready { surface?.evaluateJavaScript(js) }
    }
    func sample(_ snapshot: TimeCardDeviceSnapshot) {
      guard ready, snapshot.cardSeconds > 0, snapshot.cardSeconds < 9_000_000_000,
        snapshot.systemMidpointNanoseconds > 0,
        snapshot.systemMidpointNanoseconds < UInt64(Int64.max)
      else { return }
      let ns =
        Int64(snapshot.cardSeconds) * 1_000_000_000 + Int64(snapshot.cardNanoseconds)
        - Int64(snapshot.systemMidpointNanoseconds)
      let t = snapshot.systemMidpointNanoseconds / 1_000_000
      run(
        "window.studio.sample({name:'Time Card · raw phase',t:\(t),offset:\(ns),bracket:\(snapshot.sampleWindowNanoseconds)})"
      )
    }
    private func local(_ url: URL?, frame: Bool = false) -> Bool {
      guard let url, url.scheme == "http", url.host == "127.0.0.1", port > 0 else { return false }
      return url.port == port || (frame && url.port == port + 1)
    }
    func webView(
      _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      let nested = action.targetFrame?.isMainFrame == false
      let url = action.request.url
      let allow =
        action.targetFrame != nil
        && (local(url, frame: nested) || (nested && url?.absoluteString == "about:blank"))
      decisionHandler(allow ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      if webView === surface {
        finish()
        error = "Timing tools stopped unexpectedly. Check the host."
      }
    }
    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      guard message.webView === surface, message.frameInfo.isMainFrame,
        local(message.frameInfo.request.url),
        let d = message.body as? [String: Any]
      else { return }
      if d["kind"] as? String == "draft", let text = d["text"] as? String, text.utf8.count < 512000
      {
        UserDefaults.standard.set(text, forKey: "TimingDraft")
        return
      }
      guard let id = d["page"] as? String, let next = TimingPane(rawValue: id) else { return }
      running = (d["running"] as? Int ?? 0) > 0
      connected = !(d["host"] as? String ?? "").isEmpty
      recording = d["recording"] as? Bool ?? false
      device = d["device"] as? Bool ?? false
      status = d["mode"] as? String ?? ""
      trace = d["label"] as? String ?? ""
      offset = d["value"] as? Double
      if !ready {
        ready = true
        if next != page {
          select(page)
          return
        }
      }
      page = next
    }

    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage,
      replyHandler: @escaping (Any?, String?) -> Void
    ) {
      guard message.webView === surface, local(message.frameInfo.request.url),
        let d = message.body as? [String: Any],
        let op = d["op"] as? String
      else {
        replyHandler(nil, "Invalid source")
        return
      }
      do {
        switch op {
        case "save", "record":
          let panel = NSSavePanel()
          panel.nameFieldStringValue =
            ((d["name"] as? String ?? "trace.csv") as NSString).lastPathComponent
          guard panel.runModal() == .OK, let url = panel.url else {
            replyHandler(nil, "Cancelled")
            return
          }
          if op == "record" {
            guard output == nil else {
              replyHandler(nil, "Already recording")
              return
            }
            try Data().write(to: url, options: .atomic)
            output = try FileHandle(forWritingTo: url)
          } else {
            guard let data = Data(base64Encoded: d["bytes"] as? String ?? "") else {
              replyHandler(nil, "Invalid data")
              return
            }
            try data.write(to: url, options: .atomic)
          }
        case "append":
          guard let output, let text = d["text"] as? String else {
            replyHandler(nil, "Recording closed")
            return
          }
          try output.write(contentsOf: Data(text.utf8))
        case "close":
          try output?.close()
          output = nil
        default:
          replyHandler(try midi.command(op, d, web: surface), nil)
          return
        }
        replyHandler(true, nil)
      } catch { replyHandler(nil, error.localizedDescription) }
    }

    func webView(
      _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
      initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void
    ) {
      let picker = NSOpenPanel()
      picker.allowsMultipleSelection = parameters.allowsMultipleSelection
      completionHandler(picker.runModal() == .OK ? picker.urls : nil)
    }
    func webView(
      _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
    ) {
      let alert = NSAlert()
      alert.messageText = message
      alert.addButton(withTitle: "OK")
      alert.addButton(withTitle: "Cancel")
      completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }
    func webView(
      _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
      defaultText: String?, initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping (String?) -> Void
    ) {
      let alert = NSAlert()
      alert.messageText = prompt
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
      field.stringValue = defaultText ?? ""
      alert.accessoryView = field
      alert.addButton(withTitle: "OK")
      alert.addButton(withTitle: "Cancel")
      completionHandler(alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
    }
  }
#endif

#if !APP_STORE
  @MainActor private final class StickMIDI {
    private var client = MIDIClientRef()
    private var input = MIDIPortRef()
    private var output = MIDIPortRef()
    private var ports = [UInt32: Bool]()
    private var listening = Set<UInt32>()
    private weak var web: WKWebView?
    private func check(_ status: OSStatus) throws {
      if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    private func label(_ object: MIDIObjectRef, _ key: CFString) -> String {
      var name: Unmanaged<CFString>?
      guard MIDIObjectGetStringProperty(object, key, &name) == noErr else { return "" }
      return (name?.takeRetainedValue() as String?) ?? ""
    }
    func command(_ op: String, _ d: [String: Any], web: WKWebView?) throws -> Any {
      if op == "midiList" {
        self.web = web
        if client == 0 {
          try check(MIDIClientCreateWithBlock("Time Card Studio" as CFString, &client) { _ in })
          try check(MIDIOutputPortCreate(client, "Time Stick output" as CFString, &output))
          try check(
            MIDIInputPortCreateWithBlock(client, "Time Stick input" as CFString, &input) {
              [weak self] list, source in
              let id = UInt32(truncatingIfNeeded: UInt(bitPattern: source))
              var bytes = [UInt8]()
              guard let start = MemoryLayout<MIDIPacketList>.offset(of: \.packet),
                let payload = MemoryLayout<MIDIPacket>.offset(of: \.data)
              else { return }
              var packet = UnsafeRawPointer(list).advanced(by: start).assumingMemoryBound(
                to: MIDIPacket.self)
              for _ in 0..<list.pointee.numPackets {
                let data = UnsafeRawPointer(packet).advanced(by: payload)
                bytes.append(
                  contentsOf: UnsafeRawBufferPointer(start: data, count: Int(packet.pointee.length))
                )
                packet = UnsafePointer(MIDIPacketNext(packet))
              }
              let data = bytes
              DispatchQueue.main.async {
                self?.web?.evaluateJavaScript("window.studioMidiReceive?.(\(id),\(data))")
              }
            })
        }
        var result = [[String: Any]]()
        for incoming in [true, false] {
          let n = incoming ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations()
          for i in 0..<n {
            let id = incoming ? MIDIGetSource(i) : MIDIGetDestination(i)
            let name = label(id, kMIDIPropertyDisplayName)
            let maker = label(id, kMIDIPropertyManufacturer)
            guard
              (maker + " " + name).range(
                of: "time[ _-]*stick|ax88279a?", options: [.caseInsensitive, .regularExpression])
                != nil
            else { continue }
            ports[id] = incoming
            result.append(["id": id, "name": name, "manufacturer": maker, "input": incoming])
          }
        }
        return result
      }
      guard let id = (d["id"] as? NSNumber)?.uint32Value, let incoming = ports[id] else {
        throw CocoaError(.fileNoSuchFile)
      }
      switch op {
      case "midiOpen":
        if incoming && !listening.contains(id) {
          try check(MIDIPortConnectSource(input, id, UnsafeMutableRawPointer(bitPattern: UInt(id))))
          listening.insert(id)
        }
      case "midiClose":
        if incoming && listening.remove(id) != nil { MIDIPortDisconnectSource(input, id) }
      case "midiSend":
        guard !incoming, let a = d["bytes"] as? [NSNumber], a.count >= 2, a.count <= 65535,
          a.first?.intValue == 240, a.last?.intValue == 247
        else { throw CocoaError(.fileWriteUnknown) }
        let bytes = a.map(\.uint8Value)
        let size = bytes.count + MemoryLayout<MIDIPacketList>.size
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { storage.deallocate() }
        let list = storage.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(list)
        _ = MIDIPacketListAdd(list, size, packet, 0, bytes.count, bytes)
        try check(MIDISend(output, id, list))
      default: throw CocoaError(.featureUnsupported)
      }
      return true
    }
    func stop() {
      if client != 0 { MIDIClientDispose(client) }
      input = 0
      output = 0
      client = 0
      ports.removeAll()
      listening.removeAll()
      web = nil
    }
  }
#endif
