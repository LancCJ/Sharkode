import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

struct WordOrder {
  var create = false
  var text: String?
  var draft: String?
  var desktop = false
  var filename: String?
  var recipient: String?
  static func parse(_ raw: String, continuing: Bool) -> Self? {
    // Preserve quoted prose, punctuation and capitalization when dictating.
    let clean = Spoken.clean(raw)
    guard clean.count <= 1600 else { return nil }
    if continuing,
      let marker = raw.range(
        of:
          #"^(?:再|在|往|向|请|给我|帮我|里面|里|中|上|面|这个|该|这份|(?i:word)|文档|[，,。\s])*(?:输入|写入|写上|添加|写下|键入|打上)"#,
        options: .regularExpression)
    {
      let body = String(raw[marker.upperBound...]).trimmingCharacters(
        in: CharacterSet(charactersIn: " ：:，,“”「」\""))
      guard Command.allowedDocument(body) else { return nil }
      if ["一些内容", "点内容", "一些文字", "一段文字"].contains(Command.trim(body)) {
        return Self(draft: "一段简短的日常办公示例文字")
      }
      return Self(text: body)
    }
    guard !Spoken.negated(clean), !clean.contains("别发") else { return nil }
    var s = clean.replacingOccurrences(
      of: "(?i)w\\s*p\\s*s", with: "WPS", options: .regularExpression
    )
    .replacingOccurrences(of: "(?i)w\\s*o\\s*r\\s*d", with: "Word", options: .regularExpression)
    var cmd = Self()
    func match(_ pattern: String) -> Range<String.Index>? {
      s.range(of: pattern, options: .regularExpression)
    }
    let create = match(
      #"^(?:打开|启动|用|在|进入|切到|去|WPS|Office|办公|软件|里|上|面|中|帮我|然后|再|给我|为我|[，,。\s])*(?:新建|创建|建)(?:一个|一份|一篇|个|份|新的|空白|的|\s)*(?:Word(?:\s*文档)?|文字文档|文档)"#
    )
    if let create {
      guard
        s[create].contains("Word") || s[create].contains("WPS") || s[create].contains("文字文档")
          || continuing
      else { return nil }
      cmd.create = true
      s = String(s[create.upperBound...])
    } else if !continuing {
      return nil
    }
    // Extract only a separate explicit delivery clause, never quoted body text.
    let bodyPrefix =
      #"^(?:再|然后|在|往|向|请|给我|帮我|里面|里|中|上|面|这个|该|这份|Word|文档|[，,。\s])*(?:输入|写入|写上|添加|写下|键入|打上)"#
    if let send = match(
      #"(?:^|[，,。]|然后|接着|再)(?:然后|再|帮我|请|把|将|这个|这份|刚才的|刚刚的|保存的|刚才保存的|该|它|Word|文档|文件|通过|用|到|[，,\s])*微信(?:上|里|把|这个|这份|文档|文件|它|帮我|\s)*(?:转发给|发送给|发给)\s*[a-zA-Z0-9\p{Han}_\- ]{1,32}$"#
    ) {
      guard !cmd.create || s[..<send.lowerBound].contains("桌面") else { return nil }
      let clause = String(s[send])
      guard let to = clause.range(of: "给", options: .backwards) else { return nil }
      let name = Command.trim(String(clause[to.upperBound...]))
      guard !name.isEmpty, !["某个人", "某人", "他", "她", "对方", "谁", "一个人"].contains(name),
        !["然后", "并且", "之后", "以及", "和他"].contains(where: name.contains)
      else { return nil }
      cmd.recipient = name
      s = String(s[..<send.lowerBound])
    }
    if let save = match(
      #"(?:^|[，,。]|然后|接着|再)(?:然后|并|再|帮我|请|把|将|这个|这份|该|它|Word|文档|文件|[，,\s])*(?:另存为|另存|保存|存)(?:在|至|到|电脑|我的|的|\s)*桌面(?:上)?(?:[，,。\s]*(?:命名为|文件名叫|名字叫|叫做|叫|取名为)[^/:\n]{1,55})?[，,。\s]*$"#
    ) {
      let clause = String(s[save])
      if let n = clause.range(of: "命名为|文件名叫|名字叫|叫做|叫|取名为", options: .regularExpression) {
        cmd.filename = Command.trim(String(clause[n.upperBound...])).trimmingCharacters(
          in: CharacterSet(charactersIn: "《》“”「」\""))
      }
      cmd.desktop = true
      s = String(s[..<save.lowerBound])
    }
    if let body = match(bodyPrefix) {
      let value = String(s[body.upperBound...]).trimmingCharacters(
        in: CharacterSet(charactersIn: " ：:，,“”「」\""))
      guard Command.allowedDocument(value) else { return nil }
      if ["一些内容", "点内容", "一些文字", "内容", "一段文字"].contains(value) {
        cmd.draft = "一段简短的日常办公示例文字"
      } else {
        cmd.text = value
      }
    } else if let draft = match(#"^(?:再|然后|在|里面|里|中|这个|Word|文档|帮我|给我|[，,。\s])*写(?:一篇|一段|一份)"#) {
      cmd.draft = String(s[draft.upperBound...])
    } else if !Command.trim(s).isEmpty {
      return nil
    }
    return cmd.create || cmd.desktop || cmd.recipient != nil || cmd.draft != nil || cmd.text != nil
      ? cmd : nil
  }
}

@MainActor final class WordFlow {
  private(set) var file: URL?
  private var application: URL?
  private var last = ContinuousClock.now
  private var saved = false
  private var attempted = false
  private var lastDelivery: (String, ContinuousClock.Instant)?
  private var contents: Data?
  var recent: Bool { file != nil && last.duration(to: .now) < (.seconds(600)) }
  func forget() {
    file = nil
    application = nil
    contents = nil
    saved = false
    attempted = false
  }
  static func document(_ text: String) throws -> Data {
    let body = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)])
    return try body.data(
      from: NSRange(location: 0, length: body.length),
      documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
  }
  static func write(_ data: Data, to folder: URL, named: String?) throws -> URL {
    let name = (named ?? "新建文档").replacingOccurrences(
      of: "(?i)\\.docx$", with: "", options: .regularExpression)
    guard !name.isEmpty, name.count < 64, !name.hasPrefix("."), !name.contains("/"),
      !name.contains(":")
    else { throw LabError("请换一个简短的文档名") }
    for index in 1...100 {
      let url = folder.appendingPathComponent(name + (index == 1 ? "" : " \(index)") + ".docx")
      do {
        try data.write(to: url, options: .withoutOverwriting)
        return url
      } catch CocoaError.fileWriteFileExists { continue }
    }
    throw LabError("存在过多同名文档，请换个名字")
  }
  func open(_ url: URL, with app: URL) async throws -> WindowDriver {
    try Task.checkCancellation()
    let running = try await NSWorkspace.shared.open(
      [url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    for _ in 0..<50 {
      try await Task.sleep(for: .milliseconds(120))
      guard let ref = WindowRef.list().first(where: { $0.pid == running.processIdentifier }),
        let d = try? WindowDriver(ref), d.valid(), Self.matches(d, url)
      else { continue }
      return d
    }
    throw LabError("已保存文件，未确认编辑器已打开 " + url.lastPathComponent)
  }
  static func matches(_ driver: WindowDriver, _ url: URL) -> Bool {
    let title = WindowDriver.name(driver.window)
    if let path = WindowDriver.attr(driver.window, kAXDocumentAttribute) as? String,
      let actual = URL(string: path), actual.isFileURL
    {
      return actual.standardizedFileURL == url.standardizedFileURL
    }
    return title == url.lastPathComponent || title.hasPrefix(url.lastPathComponent + " - ")
      || title == url.deletingPathExtension().lastPathComponent
  }
  func run(
    _ command: WordOrder, cursor: VirtualCursor, service: () -> Service?, progress: (String) -> Void
  ) async throws -> String {
    last = .now
    if command.create, let sent = lastDelivery, sent.0 == command.recipient,
      sent.1.duration(to: .now) < (.seconds(45))
    {
      throw LabError("刚刚已尝试向这个联系人发送，请先核对微信")
    }
    let fm = FileManager.default
    var body = command.text
    if let draft = command.draft {
      guard !draft.isEmpty else { throw LabError("想在文档中写什么？请说出正文或主题") }
      guard let api = service() else { throw LabError("请先配置写作模型") }
      progress("正在起草正文")
      body = try await ModelAPI.ask(
        api, prompt: "只写一段可直接放入 Word 的中文纯文本正文，不要解释，不超过 350 字。主题为「" + draft + "」。")
      guard let body, Command.allowedDocument(body) else { throw LabError("正文过长，请缩短主题") }
    }
    try Task.checkCancellation()
    if command.create {
      guard
        let app = NSWorkspace.shared.urlForApplication(
          withBundleIdentifier: "com.kingsoft.wpsoffice.mac")
      else { throw LabError("未找到 WPS Office") }
      progress("正在新建 Word 文档")
      let dir = fm.temporaryDirectory.appendingPathComponent(
        "Pilot-" + UUID().uuidString, isDirectory: true)
      try fm.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      let data = try Self.document("")
      let new = try Self.write(data, to: dir, named: "文档-" + String(UUID().uuidString.prefix(5)))
      forget()
      file = new
      contents = data
      application = app
      _ = try await open(new, with: app)
    }
    guard let src = file, let app = application, let contents, try Data(contentsOf: src) == contents
    else { throw LabError("文档已变更，请先检查文件") }
    if let body {
      guard let ref = WindowRef.list().first(where: { $0.bundle == "com.kingsoft.wpsoffice.mac" }),
        let driver = try? WindowDriver(ref), driver.valid(), Self.matches(driver, src)
      else { throw LabError("请切回刚才创建的文档") }
      progress("正在输入正文")
      try await Task.sleep(for: .milliseconds(260))
      try await driver.paste([body as NSString])
      guard Self.matches(driver, src) else { throw LabError("编辑窗口已切换") }
      try driver.command(1)
      for _ in 0..<22 {
        try await Task.sleep(for: .milliseconds(120))
        guard let changed = try? Data(contentsOf: src), changed != contents,
          let read = try? NSAttributedString(
            data: changed, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil),
          read.string.contains(body)
        else { continue }
        self.contents = changed
        break
      }
      if self.contents == contents { throw LabError("没有确认正文已保存，请检查 WPS 文档") }
    }
    if command.desktop && !saved {
      try Task.checkCancellation()
      progress("正在保存到桌面")
      guard let data = self.contents, try Data(contentsOf: src) == data else {
        throw LabError("文档已更改")
      }
      let url = try Self.write(data, to: URL.desktopDirectory, named: command.filename)
      file = url
      saved = true
      _ = try await open(url, with: app)
    }
    if let name = command.recipient {
      guard saved, let file, let data = self.contents else { throw LabError("请先将文档保存到桌面") }
      guard !attempted else { throw LabError("这份文档已尝试发送，请在微信核对") }
      progress("正在查找微信联系人 " + name)
      let chat = try await ContactPicker.find(name, cursor: cursor)
      try Task.checkCancellation()
      guard try Data(contentsOf: file) == data else { throw LabError("文档内容已变更，未发送") }
      attempted = true
      lastDelivery = (name, .now)
      progress("正在核对附件")
      return try await ContactPicker.attach(file, to: name, in: chat, cursor: cursor)
    }
    return command.desktop
      ? "已保存到桌面 · " + (file?.lastPathComponent ?? "") : body != nil ? "正文已写入" : "已新建 Word 文档"
  }
}

extension WindowDriver {
  func command(_ key: CGKeyCode) throws {
    try Task.checkCancellation()
    guard valid(), !IsSecureEventInputEnabled(), NSEvent.pressedMouseButtons == 0,
      Self.element(root, kAXFocusedUIElementAttribute).map({ !Self.secure($0) }) ?? true
    else { throw LabError("窗口焦点已变化") }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
        throw LabError("按键不可用")
      }
      event.flags = .maskCommand
      event.postToPid(ref.pid)
    }
  }
  func paste(_ items: [NSPasteboardWriting]) async throws {
    let board = NSPasteboard.general
    let prior = (board.pasteboardItems ?? []).map { item in
      let copy = NSPasteboardItem()
      for type in item.types {
        if let data = item.data(forType: type) { copy.setData(data, forType: type) }
      }
      return copy
    }
    try Task.checkCancellation()
    board.clearContents()
    guard board.writeObjects(items) else {
      board.writeObjects(prior)
      throw LabError("未能准备剪贴板")
    }
    let revision = board.changeCount
    defer {
      if board.changeCount == revision {
        board.clearContents()
        board.writeObjects(prior)
      }
    }
    try command(9)
    try await Task.sleep(for: .milliseconds(360))
  }
}

@MainActor enum ContactPicker {
  typealias Label = LocalVision.Label
  static let bundle = "com.tencent.xinWeChat"
  static func same(_ a: String, _ b: String) -> Bool {
    a.trimmingCharacters(in: .whitespacesAndNewlines).compare(
      b, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
  }
  static func contact(_ name: String, in labels: [Label]) -> Label? {
    guard
      let header = labels.first(where: {
        $0.x < 460 && (name == "文件传输助手" ? ["功能"] : ["联系人", "Contacts"]).contains($0.title)
      })
    else { return nil }
    let stop =
      labels.filter {
        $0.y > header.y && $0.x < 460
          && ["群聊", "聊天记录", "公众号", "小程序", "搜索", "Groups", "Chat History"].contains($0.title)
      }.map(\.y).min() ?? 1000
    let names = labels.filter {
      $0.y > header.y && $0.y < stop && $0.x < 760 && same($0.title, name)
    }
    guard names.count == 1,
      !labels.contains(where: { $0.y > header.y && $0.y < stop && $0.title.contains("更多") })
    else { return nil }
    return names.first
  }
  static func header(_ name: String, _ labels: [Label]) -> Bool {
    labels.contains { (290...790).contains($0.x) && $0.y < 110 && same($0.title, name) }
  }
  struct Layer {
    let id: CGWindowID
    let frame: CGRect
    let labels: [Label]
    @MainActor func click(_ label: Label, driver: WindowDriver, cursor: VirtualCursor) async throws
    {
      let point = CGPoint(
        x: frame.minX + CGFloat(label.x) * frame.width / 1000,
        y: frame.minY + CGFloat(label.y) * frame.height / 1000)
      let screen = WindowDriver.screen(point)
      try await cursor.move(screen)
      try Task.checkCancellation()
      guard driver.app.isActive,
        NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == Int(id),
        CGWindowListCopyWindowInfo(.optionIncludingWindow, id).flatMap({ $0 as? [[String: Any]] })?
          .first?[kCGWindowOwnerPID as String] as? pid_t == driver.ref.pid
      else { throw LabError("微信浮层已变化，已停止") }
      for kind in [CGEventType.leftMouseDown, .leftMouseUp] {
        guard
          let e = CGEvent(
            mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point, mouseButton: .left)
        else { throw LabError("无法点击微信浮层") }
        e.flags = []
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.post(tap: .cghidEventTap)
      }
      cursor.clicked()
    }
  }
  static func layers(_ d: WindowDriver) async throws -> [Layer] {
    let all = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    var result = [Layer]()
    for w in all.windows
    where w.owningApplication?.processID == d.ref.pid && w.windowID != d.ref.id
      && w.frame.intersects(d.ref.box) && w.frame.width >= 180 && w.frame.width <= 700
      && w.frame.height >= 70 && w.frame.height < 1100
    {
      try Task.checkCancellation()
      let config = SCStreamConfiguration()
      config.width = Int(w.frame.width * 2)
      config.height = Int(w.frame.height * 2)
      config.ignoreShadowsSingleWindow = true
      config.showsCursor = false
      let raw = try await SCScreenshotManager.captureImage(
        contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: config)
      guard
        let data = NSBitmapImageRep(cgImage: WindowDriver.contentImage(raw)).representation(
          using: .png, properties: [:])
      else { continue }
      result.append(
        Layer(id: w.windowID, frame: w.frame, labels: try await LocalVision.labels(data)))
    }
    return result
  }
  static func find(_ name: String, cursor: VirtualCursor) async throws -> WindowDriver {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
      throw LabError("未找到微信")
    }
    let running = try await NSWorkspace.shared.openApplication(
      at: app, configuration: NSWorkspace.OpenConfiguration())
    try await Task.sleep(for: .milliseconds(350))
    guard
      let ref = WindowRef.list().first(where: {
        $0.pid == running.processIdentifier && $0.box.width > 600
      })
    else { throw LabError("请先登录微信并打开主窗口") }
    let d = try await WindowDriver.launched(from: ref)
    try d.command(3)
    try await Task.sleep(for: .milliseconds(250))
    // Search opens an app-owned floating result list. Never replace the
    // chat composer if Cmd-F was intercepted or the search did not open.
    guard d.valid(),
      try await layers(d).contains(where: {
        $0.frame.minX < ref.box.midX && $0.frame.minY < ref.box.minY + 110
      })
    else { throw LabError("未进入微信搜索框") }
    try d.selectSearchText()
    try await d.sendCharacters(name) { guard d.valid() else { throw LabError("微信窗口已切换") } }
    for _ in 0..<4 {
      try await Task.sleep(for: .milliseconds(370))
      let main = try await LocalVision.labels(d.capture())
      guard main.contains(where: { $0.x < 340 && $0.y < 135 && same($0.title, name) }) else {
        continue
      }
      let hits = try await layers(d).compactMap { layer -> (Layer, Label)? in
        guard layer.frame.minX < ref.box.midX, let found = contact(name, in: layer.labels) else {
          return nil
        }
        return (layer, found)
      }
      guard hits.count == 1, let (layer, item) = hits.first else { continue }
      try await layer.click(item, driver: d, cursor: cursor)
      try await Task.sleep(for: .milliseconds(500))
      guard header(name, try await LocalVision.labels(d.capture())), try await layers(d).isEmpty
      else { throw LabError("未确认对话标题，未粘贴附件") }
      return d
    }
    throw LabError("没有找到唯一匹配的微信联系人，请核对备注名")
  }
  static func attach(_ url: URL, to name: String, in chat: WindowDriver, cursor: VirtualCursor)
    async throws -> String
  {
    guard chat.ref.bundle == bundle, header(name, try await LocalVision.labels(chat.capture())),
      try await layers(chat).isEmpty
    else { throw LabError("未确认聊天窗口") }
    let before = try await LocalVision.labels(chat.capture())
    guard header(name, before), !before.contains(where: { $0.x > 330 && $0.y > 738 }) else {
      throw LabError("微信输入区有草稿，请先处理")
    }
    try await chat.paste([url as NSURL])
    try await Task.sleep(for: .milliseconds(220))
    let panels = try await layers(chat)
    if panels.isEmpty {
      let preview = try await LocalVision.labels(chat.capture())
      guard ready(preview, name: name, file: url.lastPathComponent), chat.valid(),
        try await layers(chat).isEmpty
      else {
        throw LabError("未确认微信附件和收件人，请检查输入区")
      }
      try Task.checkCancellation()
      try chat.navigationKey("return")
      try await Task.sleep(for: .milliseconds(640))
      let result = try await LocalVision.labels(chat.capture())
      guard header(name, result), !ready(result, name: name, file: url.lastPathComponent),
        result.contains(where: { same($0.title, url.lastPathComponent) && $0.x > 560 && $0.y < 730 }
        )
      else {
        throw LabError("已按发送键，请在微信确认结果，不会重发")
      }
      return "已在微信提交给 " + name
    }
    guard panels.count == 1, let sheet = panels.first,
      let send = confirmation(sheet.labels, name: name, file: url.lastPathComponent)
    else {
      throw LabError("请在微信核对收件人和附件，未点击发送")
    }
    try await sheet.click(send, driver: chat, cursor: cursor)
    try await Task.sleep(for: .milliseconds(460))
    guard try await layers(chat).isEmpty, header(name, try await LocalVision.labels(chat.capture()))
    else { throw LabError("已点击发送，请在微信核对结果") }
    return "已在微信点击发送给 " + name
  }
  static func ready(_ labels: [Label], name: String, file: String) -> Bool {
    let matches = labels.filter {
      same($0.title, file) && (300...700).contains($0.x) && (685...950).contains($0.y)
    }
    return header(name, labels) && matches.count == 1
  }
  static func confirmation(_ labels: [Label], name: String, file: String) -> Label? {
    let buttons = labels.filter { ["发送", "Send"].contains($0.title) && $0.y > 540 }
    guard buttons.count == 1, labels.contains(where: { same($0.title, name) }),
      labels.contains(where: { same($0.title, file) }),
      labels.contains(where: { ["取消", "Cancel"].contains($0.title) })
    else { return nil }
    return buttons.first
  }
}
