// Shitbox for Mac: the Shitbox website in its own window, plus what a browser can't do:
//  - remember the member's samples folder and read it (for "My folder" and the "On my computer" labels)
//  - real drag and drop of sounds into Ableton, Logic, FL Studio, Reaper, Finder (local files, and Shitbox sounds,
//    which are saved into the folder first)
// The page talks to it through window.shitboxNative (injected below); see app/static/local.js in Shitbox.
// One file, no Xcode project: built with swiftc by build.sh (universal: Apple Silicon + Intel, macOS 12+).

import AppKit
import CryptoKit
import WebKit

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
let audioExts: Set<String> = ["wav", "mp3", "flac", "ogg", "aif", "aiff", "m4a"]
let maxFiles = 20000, maxDepth = 12

var selftestFolder: URL?  // set by --selftest: a test folder, a local test page, results on stdout

var serverURL: URL {
  if selftestFolder != nil { return URL(string: "https://selftest.invalid/")! }
  let s = UserDefaults.standard.string(forKey: "server") ?? "https://jackysheitan.tailbe95bb.ts.net/"
  return URL(string: s) ?? URL(string: "https://jackysheitan.tailbe95bb.ts.net/")!
}

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

// MARK: - the member's folder

enum Folder {
  static var url: URL? {
    get {
      if let t = selftestFolder { return t }
      guard let p = UserDefaults.standard.string(forKey: "folderPath") else { return nil }
      var dir: ObjCBool = false
      return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue ? URL(fileURLWithPath: p, isDirectory: true) : nil
    }
    set { UserDefaults.standard.set(newValue?.path, forKey: "folderPath") }
  }

  static var root: URL? { url?.standardizedFileURL.resolvingSymlinksInPath() }

  /// A path the page sent (relative to the folder) as a file inside the folder, or nil. Never outside it.
  static func resolve(_ rel: String) -> URL? {
    guard let root = root, !rel.isEmpty, !rel.hasPrefix("/"), !rel.split(separator: "/").contains("..") else { return nil }
    let f = root.appendingPathComponent(rel).standardizedFileURL.resolvingSymlinksInPath()
    guard f.path.hasPrefix(root.path + "/") else { return nil }
    var dir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: f.path, isDirectory: &dir), !dir.boolValue else { return nil }
    return f
  }

  static func scan() -> [[String: Any]] {
    guard let root = root else { return [] }
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    var out: [[String: Any]] = []
    for case let f as URL in en {
      if en.level > maxDepth { en.skipDescendants(); continue }
      guard audioExts.contains(f.pathExtension.lowercased()),
            let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
      let full = f.standardizedFileURL.path
      guard full.hasPrefix(root.path + "/") else { continue }
      out.append(["path": String(full.dropFirst(root.path.count + 1)), "name": f.lastPathComponent,
                  "size": v.fileSize ?? 0, "mtime": Int((v.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)])
      if out.count >= maxFiles { break }
    }
    return out
  }

  static func sha256(_ f: URL) -> String? {
    guard let h = try? FileHandle(forReadingFrom: f) else { return nil }
    defer { try? h.close() }
    var hasher = SHA256()
    while true {
      let chunk = h.readData(ofLength: 1 << 20)
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// Where Shitbox sounds go when dragged out or downloaded: a "Shitbox" folder inside the member's folder (so they
  /// count as "On my computer" afterwards), or ~/Music/Shitbox without one.
  static var downloads: URL {
    let base = url?.appendingPathComponent("Shitbox", isDirectory: true)
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Shitbox", isDirectory: true)
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
  }
}

func safeName(_ s: String) -> String {
  let cleaned = s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || " _-".unicodeScalars.contains($0) }
  var raw = ""
  raw.unicodeScalars.append(contentsOf: cleaned)
  let t = raw.trimmingCharacters(in: .whitespaces)
  return String((t.isEmpty ? "sound" : t).prefix(80))
}

func mimeType(_ ext: String) -> String {
  ["wav": "audio/wav", "mp3": "audio/mpeg", "flac": "audio/flac", "ogg": "audio/ogg", "aif": "audio/aiff",
   "aiff": "audio/aiff", "m4a": "audio/mp4"][ext.lowercased()] ?? "application/octet-stream"
}

// MARK: - Shitbox sounds as files (for dragging)

final class Sounds {
  static let shared = Sounds()
  var cookieHeader: [String: String] = [:]
  private let cache: URL = {
    let c = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Shitbox/sounds")
    try? FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
    return c
  }()
  private var loading: [String: [(URL?) -> Void]] = [:]

  func cached(_ id: String, _ ext: String) -> URL { cache.appendingPathComponent(id + "." + ext) }

  /// Download into the cache (once). Completion on the main thread.
  func fetch(id: String, ext: String, done: @escaping (URL?) -> Void) {
    let dest = cached(id, ext)
    if FileManager.default.fileExists(atPath: dest.path) { done(dest); return }
    if loading[id] != nil { loading[id]!.append(done); return }
    loading[id] = [done]
    var req = URLRequest(url: serverURL.appendingPathComponent("api/snippets/\(id)/download"), timeoutInterval: 60)
    cookieHeader.forEach { req.setValue($1, forHTTPHeaderField: $0) }
    URLSession.shared.downloadTask(with: req) { tmp, resp, _ in
      var ok: URL?
      if let tmp = tmp, (resp as? HTTPURLResponse)?.statusCode == 200 {
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { ok = dest }
      }
      DispatchQueue.main.async {
        let waiting = self.loading.removeValue(forKey: id) ?? []
        waiting.forEach { $0(ok) }
      }
    }.resume()
  }

  /// The sound as a real file in the downloads folder, for a drag. Waits for the download if needed (main thread,
  /// up to 20 s): the hover before the drag usually fetched it already.
  func fileForDrag(id: String, ext: String, name: String) -> URL? {
    var src: URL? = FileManager.default.fileExists(atPath: cached(id, ext).path) ? cached(id, ext) : nil
    if src == nil {
      var finished = false
      fetch(id: id, ext: ext) { u in src = u; finished = true }
      let until = Date().addingTimeInterval(20)
      while !finished && Date() < until { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
    }
    guard let from = src else { return nil }
    return place(from, name: safeName(name), ext: ext)
  }

  /// Copy into the downloads folder; reuse an identical file with that name, else "name 2", "name 3"...
  func place(_ from: URL, name: String, ext: String) -> URL? {
    let dir = Folder.downloads
    let size = (try? from.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
    for n in 1...200 {
      let dest = dir.appendingPathComponent((n == 1 ? name : "\(name) \(n)") + "." + ext)
      if FileManager.default.fileExists(atPath: dest.path) {
        if (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size,
           Folder.sha256(dest) == Folder.sha256(from) { return dest }
        continue
      }
      return (try? FileManager.default.copyItem(at: from, to: dest)) != nil ? dest : nil
    }
    return nil
  }
}

// MARK: - the window's web view, with native drag and drop

struct PendingDrag {
  var localPath: String?
  var id: String?, ext: String?, name: String?
}

final class ShitboxWebView: WKWebView, NSDraggingSource {
  var pending: PendingDrag?
  private var downAt = NSPoint.zero
  private var dragging = false
  var onDragEnded: ((Bool) -> Void)?
  private var addedFile = false

  override func mouseDown(with event: NSEvent) {
    pending = nil  // the page sets it again (message) if the press was on a sound
    dragging = false
    downAt = event.locationInWindow
    super.mouseDown(with: event)
  }

  override func mouseDragged(with event: NSEvent) {
    if dragging { return }
    let d = hypot(event.locationInWindow.x - downAt.x, event.locationInWindow.y - downAt.y)
    if let p = pending, d > 5 {
      pending = nil
      var file: URL?
      addedFile = false
      if let rel = p.localPath { file = Folder.resolve(rel) }
      else if let id = p.id, let ext = p.ext {
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: Folder.downloads.path)) ?? [])
        file = Sounds.shared.fileForDrag(id: id, ext: ext, name: p.name ?? "sound")
        if let f = file { addedFile = !before.contains(f.lastPathComponent) }
      }
      if let f = file {
        dragging = true
        let item = NSDraggingItem(pasteboardWriter: f as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: f.path)
        icon.size = NSSize(width: 48, height: 48)
        let pt = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: pt.x - 24, y: pt.y - 24, width: 48, height: 48), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
        return
      }
      NSSound.beep()
    }
    super.mouseDragged(with: event)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? .copy : []
  }

  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    dragging = false
    // the page never saw the mouse button go up: tell it, so it doesn't keep selecting text
    if let w = window, let up = NSEvent.mouseEvent(with: .leftMouseUp, location: w.convertPoint(fromScreen: screenPoint),
                                                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 0) {
      super.mouseUp(with: up)
    }
    onDragEnded?(addedFile)
  }
}

// MARK: - files for the page: shitbox-local://file/?p=<path in the folder>

final class LocalScheme: NSObject, WKURLSchemeHandler {
  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    guard let u = task.request.url,
          let rel = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "p" })?.value,
          let f = Folder.resolve(rel), let data = try? Data(contentsOf: f, options: .mappedIfSafe) else {
      task.didFailWithError(NSError(domain: "Shitbox", code: 404))
      return
    }
    let resp = HTTPURLResponse(url: u, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
      "Content-Type": mimeType(f.pathExtension), "Content-Length": String(data.count),
      "Access-Control-Allow-Origin": serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
    ])!
    task.didReceive(resp)
    task.didReceive(data)
    task.didFinish()
  }
  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - the bridge (window.shitboxNative)

let bridgeJS = """
(() => {
  if (window.shitboxNative) return;
  const h = window.webkit.messageHandlers.shitbox;
  const call = (cmd, args = {}) => h.postMessage(Object.assign({ cmd }, args));
  const url = p => "shitbox-local://file/?p=" + encodeURIComponent(p);
  window.shitboxNative = {
    version: "\(appVersion)",
    folder: () => call("folder"),
    pickFolder: () => call("pickFolder"),
    forget: () => call("forget"),
    scan: () => call("scan"),
    hash: p => call("hash", { path: p }),
    url,
    read: async p => {
      try { const r = await fetch(url(p)); if (!r.ok) throw new Error(); return await r.blob(); }
      catch { const b = await call("read", { path: p }); return new Blob([Uint8Array.from(atob(b), c => c.charCodeAt(0))]); }
    },
    drag: d => { call("drag", d).catch(() => {}); },
    prefetch: d => { call("prefetch", d).catch(() => {}); },
    reveal: p => { call("reveal", { path: p }).catch(() => {}); },
  };
})();
"""

func isId(_ s: String?) -> Bool { s.map { $0.count == 32 && $0.allSatisfy { "0123456789abcdef".contains($0) } } ?? false }
func isExt(_ s: String?) -> Bool { s.map { audioExts.contains($0.lowercased()) } ?? false }

final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
  weak var web: ShitboxWebView?
  weak var window: NSWindow?

  func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage,
                             replyHandler: @escaping (Any?, String?) -> Void) {
    // only Shitbox's own pages, in the main frame, may use the folder
    let origin = message.frameInfo.securityOrigin
    guard message.frameInfo.isMainFrame, origin.protocol == serverURL.scheme, origin.host == serverURL.host,
          let body = message.body as? [String: Any], let cmd = body["cmd"] as? String else {
      replyHandler(nil, "not allowed"); return
    }
    let str = { (k: String) in body[k] as? String }
    let bg = { (work: @escaping () -> Any?) in
      DispatchQueue.global(qos: .userInitiated).async { let r = work(); DispatchQueue.main.async { replyHandler(r, nil) } }
    }
    switch cmd {
    case "folder":
      replyHandler(Folder.url.map { ["name": $0.lastPathComponent] }, nil)
    case "pickFolder":
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
      panel.prompt = "Use this folder"
      panel.message = "Choose the folder with your samples. Shitbox only reads it; Shitbox sounds you drag out are saved in a \"Shitbox\" folder inside it."
      let finish = { (r: NSApplication.ModalResponse) in
        if r == .OK, let u = panel.url { Folder.url = u; replyHandler(["name": u.lastPathComponent], nil) }
        else { replyHandler(nil, nil) }
      }
      if let w = window { panel.beginSheetModal(for: w, completionHandler: finish) } else { finish(panel.runModal()) }
    case "forget":
      Folder.url = nil; replyHandler(nil, nil)
    case "scan":
      bg { Folder.scan() }
    case "hash":
      guard let f = str("path").flatMap(Folder.resolve) else { replyHandler(nil, "no such file"); return }
      bg { Folder.sha256(f) }
    case "read":
      guard let f = str("path").flatMap(Folder.resolve) else { replyHandler(nil, "no such file"); return }
      bg { (try? Data(contentsOf: f, options: .mappedIfSafe))?.base64EncodedString() }
    case "drag":
      if let p = str("path") { web?.pending = PendingDrag(localPath: p) }
      else if isId(str("id")), isExt(str("ext")) { web?.pending = PendingDrag(id: str("id"), ext: str("ext")!.lowercased(), name: str("name")) }
      replyHandler(nil, nil)
    case "prefetch":
      guard isId(str("id")), isExt(str("ext")) else { replyHandler(nil, nil); return }
      refreshCookies { Sounds.shared.fetch(id: str("id")!, ext: str("ext")!.lowercased()) { _ in } }
      replyHandler(nil, nil)
    case "reveal":
      if let f = str("path").flatMap(Folder.resolve) { NSWorkspace.shared.activateFileViewerSelecting([f]) }
      replyHandler(nil, nil)
    default:
      replyHandler(nil, "unknown command")
    }
  }

  func refreshCookies(_ then: @escaping () -> Void) {
    guard let store = web?.configuration.websiteDataStore.httpCookieStore else { then(); return }
    store.getAllCookies { cookies in
      let mine = cookies.filter { c in
        guard let h = serverURL.host else { return false }
        let d = c.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return h == d || h.hasSuffix("." + d)
      }
      Sounds.shared.cookieHeader = HTTPCookie.requestHeaderFields(with: mine)
      then()
    }
  }
}

// MARK: - the app

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
  var window: NSWindow!
  var web: ShitboxWebView!
  let bridge = Bridge()
  let selftest = Selftest()

  func applicationDidFinishLaunching(_ note: Notification) {
    buildMenu()
    let cfg = WKWebViewConfiguration()
    cfg.applicationNameForUserAgent = "ShitboxMac/\(appVersion)"
    cfg.setURLSchemeHandler(LocalScheme(), forURLScheme: "shitbox-local")
    let ucc = cfg.userContentController
    ucc.addUserScript(WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    ucc.addScriptMessageHandler(bridge, contentWorld: .page, name: "shitbox")
    if selftestFolder != nil { ucc.add(selftest, name: "selftest") }

    web = ShitboxWebView(frame: .zero, configuration: cfg)
    web.navigationDelegate = self
    web.uiDelegate = self
    web.allowsBackForwardNavigationGestures = true
    web.onDragEnded = { [weak self] added in
      if added { self?.web.evaluateJavaScript("window.localLib && localLib.refresh()", completionHandler: nil) }
    }
    bridge.web = web

    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "Shitbox"
    window.minSize = NSSize(width: 720, height: 480)
    window.contentView = web
    window.center()
    window.setFrameAutosaveName("ShitboxMain")
    window.makeKeyAndOrderFront(nil)
    bridge.window = window

    if selftestFolder != nil { selftest.run(web) }
    else { web.load(URLRequest(url: serverURL)) }
    NSApp.activate(ignoringOtherApps: true)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

  func buildMenu() {
    let main = NSMenu()
    func sub(_ title: String, _ items: [NSMenuItem]) {
      let m = NSMenu(title: title); items.forEach { m.addItem($0) }
      let top = NSMenuItem(); top.submenu = m; main.addItem(top)
    }
    func item(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
      let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = mods; return i
    }
    sub("Shitbox", [item("About Shitbox", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
                    item("Hide Shitbox", #selector(NSApplication.hide(_:)), "h"),
                    item("Quit Shitbox", #selector(NSApplication.terminate(_:)), "q")])
    sub("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
                 item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                 item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a")])
    let reload = item("Reload", #selector(reloadPage), "r"); reload.target = self
    let back = item("Back", #selector(goBack), "["); back.target = self
    let folder = item("Show Shitbox Downloads in Finder", #selector(showDownloads), ""); folder.target = self
    sub("View", [reload, back, .separator(), folder])
    sub("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                   item("Close", #selector(NSWindow.performClose(_:)), "w")])
    NSApp.mainMenu = main
  }

  @objc func reloadPage() { web.reload() }
  @objc func goBack() { web.goBack() }
  @objc func showDownloads() { NSWorkspace.shared.open(Folder.downloads) }

  // stay on Shitbox; everything else opens in the normal browser
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if action.shouldPerformDownload { decisionHandler(.download); return }
    guard let u = action.request.url else { decisionHandler(.cancel); return }
    if ["about", "blob", "data"].contains(u.scheme ?? "") || (u.scheme == serverURL.scheme && u.host == serverURL.host) {
      decisionHandler(.allow)
    } else {
      if action.navigationType == .linkActivated || action.targetFrame == nil { NSWorkspace.shared.open(u) }
      decisionHandler(.cancel)
    }
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    decisionHandler(response.canShowMIMEType ? .allow : .download)
  }

  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

  // the download button: into the Shitbox downloads folder
  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                completionHandler: @escaping (URL?) -> Void) {
    let dir = Folder.downloads
    let base = (suggestedFilename as NSString).deletingPathExtension, ext = (suggestedFilename as NSString).pathExtension
    var dest = dir.appendingPathComponent(suggestedFilename)
    var n = 2
    while FileManager.default.fileExists(atPath: dest.path) { dest = dir.appendingPathComponent("\(base) \(n).\(ext)"); n += 1 }
    completionHandler(dest)
  }
  func downloadDidFinish(_ download: WKDownload) {
    web.evaluateJavaScript("window.localLib && localLib.refresh(); typeof toast === 'function' && toast('Saved in your Shitbox folder')", completionHandler: nil)
  }

  // target=_blank links
  func webView(_ webView: WKWebView, createWebViewWith cfg: WKWebViewConfiguration, for action: WKNavigationAction,
               windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let u = action.request.url { NSWorkspace.shared.open(u) }
    return nil
  }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
               completionHandler: @escaping () -> Void) {
    let a = NSAlert(); a.messageText = message; a.beginSheetModal(for: window) { _ in completionHandler() }
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
               completionHandler: @escaping (Bool) -> Void) {
    let a = NSAlert(); a.messageText = message
    a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
    a.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
  }

  // <input type=file> (upload dialog)
  func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
               completionHandler: @escaping ([URL]?) -> Void) {
    let p = NSOpenPanel()
    p.canChooseFiles = true
    p.canChooseDirectories = parameters.allowsDirectories
    p.allowsMultipleSelection = parameters.allowsMultipleSelection
    p.beginSheetModal(for: window) { completionHandler($0 == .OK ? p.urls : nil) }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { showOffline(error) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { showOffline(error) }

  func showOffline(_ error: Error) {
    if (error as NSError).code == NSURLErrorCancelled || selftestFolder != nil { return }
    let msg = error.localizedDescription.replacingOccurrences(of: "<", with: "&lt;")
    web.loadHTMLString("""
      <body style="background:#0f1115;color:#e6e6e6;font:16px -apple-system;display:grid;place-items:center;height:90vh">
      <div style="text-align:center"><h2>Can't reach Shitbox</h2><p style="color:#999">\(msg)</p>
      <button onclick="location.href='\(serverURL.absoluteString)'" style="font:inherit;padding:10px 18px;border-radius:8px;border:0;background:#5eead4">Try again</button></div>
      """, baseURL: nil)
  }
}

// MARK: - self-test (CI): the bridge against a test folder, without a server

final class Selftest: NSObject, WKScriptMessageHandler {
  func run(_ web: ShitboxWebView) {
    let page = """
    <!DOCTYPE html><body><script>
    (async () => {
      const r = { version: shitboxNative.version };
      try {
        r.folder = await shitboxNative.folder();
        const files = await shitboxNative.scan();
        r.files = files.map(f => f.path).sort();
        const wav = files.find(f => f.name === "a.wav");
        r.hash = await shitboxNative.hash(wav.path);
        const blob = await shitboxNative.read(wav.path);
        r.readSize = blob.size; r.wavSize = wav.size;
        try { const f = await fetch(shitboxNative.url(wav.path)); r.fetchStatus = f.status; r.fetchSize = (await f.blob()).size; }
        catch (e) { r.fetchError = String(e); }
        try { await shitboxNative.hash("../outside.wav"); r.escape = "NOT BLOCKED"; } catch { r.escape = "blocked"; }
        try { await shitboxNative.hash("/etc/hosts"); r.absolute = "NOT BLOCKED"; } catch { r.absolute = "blocked"; }
      } catch (e) { r.error = String(e); }
      webkit.messageHandlers.selftest.postMessage(JSON.stringify(r));
    })();
    </script></body>
    """
    web.loadHTMLString(page, baseURL: serverURL)
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("SELFTEST TIMEOUT"); exit(2) }
  }

  func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
    print("SELFTEST " + (message.body as? String ?? "?"))
    // file checks that need no page: drag targets and placing a sound in the downloads folder
    let a = Folder.resolve("Drums/a.wav")
    print("SELFTEST resolve-inside \(a != nil) resolve-link-out \(Folder.resolve("link-out/secret.wav") == nil)")
    if let a = a {
      let placed = Sounds.shared.place(a, name: "Kick one", ext: "wav")
      let again = Sounds.shared.place(a, name: "Kick one", ext: "wav")
      print("SELFTEST place \(placed?.lastPathComponent ?? "nil") reuse \(placed == again)")
    }
    exit(0)
  }
}

// MARK: - start

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
  selftestFolder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
