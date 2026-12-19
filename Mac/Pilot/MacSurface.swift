import AppKit
import Carbon.HIToolbox

@MainActor final class MacSurface: DesktopSurface {
  private(set) var driver: WindowDriver
  var name: String { driver.ref.name }
  let withImage: Bool
  private let userGoal: String
  private struct SearchFocus {
    let point: CGPoint
    let hit: AXUIElement
    let window: WindowRef
    let time: ContinuousClock.Instant
    let input: [UInt32]
    var query: String?
  }
  private var search: SearchFocus?
  private var searchWritten = false
  private static func activity() -> [UInt32] {
    [CGEventType.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel].map {
      CGEventSource.counterForEventType(.hidSystemState, eventType: $0)
    }
  }
  private func checkSearch(_ focus: SearchFocus) throws {
    try ready()
    guard driver.ref == focus.window, !IsSecureEventInputEnabled(),
      focus.time.duration(to: .now) < .seconds(30), Self.activity() == focus.input,
      AX.element(driver.root, kAXFocusedUIElementAttribute) == nil,
      CFEqual(try driver.hit(focus.point), focus.hit)
    else { throw LabError("搜索框焦点已变化，已停止。") }
  }
  private func enterSearch(_ text: String, focus: SearchFocus) async throws {
    guard !searchWritten, SearchField.permits(text, goal: userGoal) else {
      throw LabError("未能核对原指令中的搜索词，未输入。")
    }
    try checkSearch(focus)
    var fresh = focus
    searchWritten = true
    try driver.selectSearchText()
    try await Task.sleep(for: .milliseconds(45))
    try checkSearch(focus)
    try await driver.sendCharacters(text) { try self.checkSearch(focus) }
    try checkSearch(focus)
    PilotEvent.log("search.replaced")
    fresh.query = text
    search = fresh
  }
  // Narrow fast path. Only a uniquely identified search widget can
  // replace its old contents. Never clear a generic text editor or clipboard.
  static func searchEditor(_ field: AXUIElement) -> Bool {
    guard AX.isEditor(field), AX.attr(field, kAXRoleAttribute) as? String == "AXTextField" else {
      return false
    }
    if AX.attr(field, kAXSubroleAttribute) as? String == "AXSearchField" { return true }
    let name = Self.title(field).lowercased()
    return ["搜索", "搜索框", "查找", "search", "find"].contains(name)
  }
  private func replaceNativeSearch(_ text: String) async throws -> Bool {
    guard SearchField.permits(text, goal: userGoal), !searchWritten, !IsSecureEventInputEnabled(),
      let field = AX.element(driver.root, kAXFocusedUIElementAttribute), Self.searchEditor(field),
      let parent = AX.element(field, kAXWindowAttribute), CFEqual(parent, driver.window),
      let prior = AX.attr(field, kAXValueAttribute) as? String
    else { return false }
    func check() throws {
      try ready()
      guard !IsSecureEventInputEnabled(),
        let now = AX.element(driver.root, kAXFocusedUIElementAttribute),
        CFEqual(now, field), Self.searchEditor(now)
      else { throw LabError("搜索焦点已变化。") }
    }
    try check()
    searchWritten = true
    if prior != text {
      try driver.selectSearchText()
      try await Task.sleep(for: .milliseconds(45))
      try check()
      if !prior.isEmpty {
        guard let raw = AX.attr(field, kAXSelectedTextRangeAttribute),
          CFGetTypeID(raw) == AXValueGetTypeID()
        else { throw LabError("未能核实选中的搜索词。") }
        var r = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &r), r.location == 0,
          r.length == prior.utf16.count
        else { throw LabError("未能选中原搜索词。") }
      }
      try await driver.sendCharacters(text, validate: check)
    }
    for _ in 0..<6 {
      try await Task.sleep(for: .milliseconds(40))
      try check()
      if AX.attr(field, kAXValueAttribute) as? String == text {
        lastEntry = (field, text, 0)
        PilotEvent.log("search.native")
        return true
      }
    }
    throw LabError("未能核对搜索框内容，未按回车。")
  }
  func searchOnce(_ query: String) async throws -> String? {
    guard withImage, SearchField.permits(query, goal: userGoal), !IsSecureEventInputEnabled() else {
      return nil
    }
    // Only scan native controls, then inspect a single toolbar crop when needed.
    // No full-window OCR, model upload or caret sampling for a literal search.
    _ = try await readOnce(nativeOnly: true)
    let inputs = nodes.values.filter { Self.searchEditor($0.obj) }
    if completeScan, inputs.count == 1, let field = inputs.first {
      let p = CGPoint(x: field.rect.midX, y: field.rect.midY)
      guard let hit = try? driver.hit(p),
        CFEqual(hit, field.obj) || Self.belongs(hit, to: field.obj)
      else { return nil }
      try await click(p)
      try await Task.sleep(for: .milliseconds(70))
      guard let now = AX.element(driver.root, kAXFocusedUIElementAttribute),
        CFEqual(field.obj, now), try await replaceNativeSearch(query)
      else { throw LabError("未能确认搜索框焦点。") }
    } else {
      guard inputs.isEmpty, let unit = try await SearchField.toolbar(driver.capture())
      else {
        PilotEvent.log("search.noUniqueLens")
        return nil
      }
      let box = driver.ref.box
      let p = CGPoint(x: box.minX + unit.x * box.width, y: box.minY + unit.y * box.height)
      guard let hit = try? driver.hit(p), let role = AX.attr(hit, kAXRoleAttribute) as? String,
        ["AXWindow", "AXGroup", "AXWebArea", "AXScrollArea"].contains(role)
      else { return nil }
      try await click(p, toolbarSearch: true)
      guard let focus = search else { throw LabError("搜索框未取得焦点。") }
      try await enterSearch(query, focus: focus)
      guard let confirmed = search, confirmed.query == query else { throw LabError("未确认搜索词。") }
      try checkSearch(confirmed)
      search = nil
    }
    try ready()
    try driver.navigationKey("return")
    PilotEvent.log("search.submitted")
    return "已提交搜索"
  }
  let cursor: VirtualCursor
  private struct Node {
    let obj: AXUIElement
    let rect: CGRect
    let name: String
  }
  private let followsNewWindows: Bool
  private var transition: (known: Set<CGWindowID>, time: ContinuousClock.Instant)?
  private func beginNavigation() {
    guard followsNewWindows else { return }
    transition = driver.ref.windowIDs().map { ($0, .now) }
  }
  private var completeScan = false
  private var lastEntry: (AXUIElement, String, Int?)?
  func verifyInsertion(_ text: String) async throws -> Bool {
    // Dispatch to a custom view is not proof that its editor accepted text.
    if search != nil { return false }
    guard let (field, value, offset) = lastEntry, value == text, let offset else { return false }
    for delay in [35, 75, 140] {
      try await Task.sleep(for: .milliseconds(delay))
      if driver.hasInsertion(text, in: field, at: offset) { return true }
    }
    return false
  }
  func newTurn() {
    transition = nil
    lastEntry = nil
    search = nil
    searchWritten = false
  }
  private var nodes = [Int: Node]()
  private var visualTargets = [Int: LocalVision.Label]()
  private var cachedVisual: (Data, [LocalVision.Label])?
  private var lastEncoded: (png: Data, jpeg: Data?)?
  private var navigationGroups = [String]()
  static func menuHint(group: String, item: String) -> String? {
    guard !group.isEmpty, group.count <= 30, !item.isEmpty, item.count <= 45,
      !["窗口", "Window", "Services", "服务", "最近", "Recent"].contains(where: group.contains),
      !["最近", "Recent", "http:", "https:", "/", "@", "\n"].contains(where: item.contains),
      !ContinuationPolicy.requiresSingleStep(item), Command.allowedTyping(item)
    else { return nil }
    return group + " → " + item
  }
  // Never invalidate the executor's AX map while it is waiting for a token.
  // This check reads focus only. Pixel capture happens at action boundaries.
  func checkWhilePlanning() throws {
    try Task.checkCancellation()
    guard driver.app.isActive, !driver.app.isTerminated,
      let focused = AX.element(driver.root, kAXFocusedWindowAttribute),
      CFEqual(focused, driver.window),
      (AX.attr(driver.window, "AXSheets") as? [AXUIElement] ?? []).isEmpty
    else { throw LabError("已切换窗口，之前的操作已停下。") }
    if let input = AX.element(driver.root, kAXFocusedUIElementAttribute), AX.secure(input) {
      throw LabError("当前是受保护的输入框，已停下。")
    }
  }
  func discover() async throws -> [String] {
    try ready()
    let window = driver.ref
    var hints = navigationGroups
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(220))
    // Inspect available names only. Never press or open a menu to enumerate it.
    for id in menus.keys.sorted() {
      if hints.count >= 40 || ContinuousClock.now >= deadline { break }
      guard let group = menus[id],
        let submenu = (AX.attr(group, kAXChildrenAttribute) as? [AXUIElement])?.first,
        AX.attr(submenu, kAXRoleAttribute) as? String == "AXMenu"
      else { continue }
      let title = AX.name(group)
      let entries = AX.attr(submenu, kAXChildrenAttribute) as? [AXUIElement] ?? []
      var included = 0
      for entry in entries.prefix(24) {
        if included >= 6 || hints.count >= 40 || ContinuousClock.now >= deadline { break }
        try Task.checkCancellation()
        guard AX.attr(entry, kAXEnabledAttribute) as? Bool != false,
          let hint = Self.menuHint(group: title, item: AX.name(entry))
        else { continue }
        hints.append(hint)
        included += 1
      }
      await Task.yield()
    }
    try ready()
    return window == driver.ref ? hints : []
  }
  private var menuRoot: AXUIElement?
  private var menus = [Int: AXUIElement]()
  init(
    driver: WindowDriver, withImage: Bool, cursor: VirtualCursor, followsNewWindows: Bool = false,
    userGoal: String = ""
  ) {
    self.followsNewWindows = followsNewWindows
    self.driver = driver
    self.userGoal = userGoal
    self.withImage = withImage
    self.cursor = cursor
  }
  typealias AX = WindowDriver
  static func title(_ obj: AXUIElement) -> String {
    let name = AX.name(obj)
    if !name.isEmpty { return name }
    if let hint = AX.attr(obj, kAXPlaceholderValueAttribute) as? String { return hint }
    if AX.attr(obj, kAXRoleAttribute) as? String == "AXStaticText" {
      return AX.attr(obj, kAXValueAttribute) as? String ?? ""
    }
    return ""
  }
  private func ready() throws {
    try Task.checkCancellation()
    guard driver.valid(), driver.ref.unchanged(), NSEvent.pressedMouseButtons == 0 else {
      throw LabError("目标窗口或焦点已变化，任务已停止。")
    }
    if let f = AX.element(driver.root, kAXFocusedUIElementAttribute), AX.secure(f) {
      throw LabError("请先离开受保护的输入框。")
    }
  }
  private func refreshGeometry() throws -> Bool {
    try Task.checkCancellation()
    let old = driver.ref
    guard !driver.app.isTerminated, driver.app.isActive,
      let current = WindowRef.list().first(where: { $0.pid == old.pid }),
      current != old
    else { return false }
    let changed = !current.sameWindow(as: old)
    if changed {
      guard let transition,
        old.acceptsNewWindow(
          current, existing: transition.known, elapsed: transition.time.duration(to: .now))
      else {
        throw LabError("目标窗口已切换，任务已停止。")
      }
    }
    let updated = try WindowDriver(current)
    guard updated.valid(), changed || CFEqual(updated.window, driver.window) else {
      throw LabError("无法核对新窗口，任务已停止。")
    }
    if changed { newTurn() }
    visualTargets.removeAll()
    cachedVisual = nil
    lastEncoded = nil
    driver = updated
    menuRoot = nil
    nodes.removeAll()
    menus.removeAll()
    return true
  }
  func read() async throws -> PilotFrame { try await read(matching: nil) }
  func read(matching match: NavigationMatch?) async throws -> PilotFrame {
    // A click can replace the window while the AX scan or capture is in
    // flight. Retry only observation, never dispatch the action again.
    for delay in [50, 110, 210] {
      do { return try await readOnce(matching: match) } catch {
        try Task.checkCancellation()
        guard let transition, transition.time.duration(to: .now) < .seconds(2),
          driver.app.isActive, !driver.valid(), NSEvent.pressedMouseButtons == 0
        else { throw error }
        try await Task.sleep(for: .milliseconds(delay))
      }
    }
    return try await readOnce(matching: match)
  }
  func matchesLayout(_ layout: WindowLayout, after frame: PilotFrame) throws -> Bool {
    try ready()
    guard let window = frame.window, driver.ref.sameWindow(as: window) else { return false }
    let actual = try PilotAX.frame(driver.window, limit: 32768)
    return actual == driver.ref.box && layout.matches(actual, in: driver.visibleDisplay)
  }
  func confirm(_ label: String, after frame: PilotFrame) async throws -> Bool {
    guard let window = frame.window, driver.ref.sameWindow(as: window) else { return false }
    // For a native label do a second independent AX scan. Avoid capturing,
    // compressing and OCRing the window just to re-read the same label.
    let native = frame.items.contains { $0.label == label && $0.role != "visual" }
    let fresh = try await readOnce(nativeOnly: native)
    try Task.checkCancellation()
    guard fresh.window?.sameWindow(as: window) == true else { return false }
    if native { return fresh.items.contains { $0.label == label && $0.role != "visual" } }
    return try await fresh.shows(label)
  }
  private func readOnce(nativeOnly: Bool = false, matching match: NavigationMatch? = nil)
    async throws -> PilotFrame
  {
    _ = try refreshGeometry()
    try ready()
    async let pixels: Data? = withImage && !nativeOnly && match == nil ? driver.capture() : nil
    nodes.removeAll()
    var list = [
      PilotFrame.Item(
        id: 1, role: "text", label: WindowLayout.describe(driver.ref.box, in: driver.visibleDisplay)
      )
    ]
    menus.removeAll()
    if let menu = menuRoot ?? AX.element(driver.root, kAXMenuBarAttribute) {
      let children = AX.attr(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []
      for child in children.prefix(45) {
        let name = AX.name(child)
        guard !name.isEmpty, name.count <= 65,
          AX.attr(child, kAXEnabledAttribute) as? Bool != false,
          !["Apple", ""].contains(name)
        else { continue }
        let sub = (AX.attr(child, kAXChildrenAttribute) as? [AXUIElement])?.first
        let group = sub.map { AX.attr($0, kAXRoleAttribute) as? String == "AXMenu" } ?? false
        let id = list.count + 1
        menus[id] = child
        list.append(.init(id: id, role: group ? "menuGroup" : "menuItem", label: name))
      }
    }
    completeScan = true
    navigationGroups.removeAll(keepingCapacity: true)
    var queue = [driver.window]
    var i = 0
    // Visual planning can fall back to pixels for deep trees. Never infer a
    // unique input field from a traversal that ran out of time.
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(withImage ? 270 : 400))
    let roles: Set<String> = [
      "AXButton", "AXRadioButton", "AXLink", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXTab",
      "AXTextField", "AXTextArea", "AXStaticText", "AXComboBox", "AXRow", "AXCell", "AXMenuItem",
      "AXHeading",
    ]
    while i < queue.count && i < 950 && list.count < 110 && ContinuousClock.now < deadline {
      let obj = queue[i]
      i += 1
      if i % 16 == 0 {
        await Task.yield()
        try Task.checkCancellation()
      }
      guard !AX.secure(obj) else {
        completeScan = false
        continue
      }
      if let children = AX.attr(obj, kAXChildrenAttribute) as? [AXUIElement] {
        if queue.count + children.count > 1000 { completeScan = false }
        queue.append(contentsOf: children.prefix(1000 - queue.count))
      }
      guard let role = AX.attr(obj, kAXRoleAttribute) as? String else { continue }
      if ["AXToolbar", "AXOutline", "AXTabGroup", "AXSplitGroup"].contains(role),
        navigationGroups.count < 10,
        let rect = try? PilotAX.frame(obj, limit: 32768), rect.intersects(driver.ref.box)
      {
        let label = AX.name(obj)
        let region = rect.midX < driver.ref.box.midX ? "左侧" : "右侧"
        let group = role == "AXToolbar" ? "工具栏" : region + "导航区"
        if let hint = Self.menuHint(group: group, item: label) { navigationGroups.append(hint) }
      }
      guard roles.contains(role),
        AX.attr(obj, kAXEnabledAttribute) as? Bool != false,
        let rect = try? PilotAX.frame(obj, limit: 32768),
        driver.ref.box.contains(CGPoint(x: rect.midX, y: rect.midY))
      else { continue }
      let label = Self.title(obj)
      let editable = ["AXTextArea", "AXTextField", "AXComboBox"].contains(role)
      guard !label.isEmpty || editable, label.count <= 100 else {
        if editable { completeScan = false }
        continue
      }
      let id = list.count + 1
      let isText = role == "AXStaticText" || role == "AXHeading"
      var selected: Bool?
      if ["AXRow", "AXTab", "AXRadioButton", "AXCell", "AXLink", "AXButton", "AXStaticText"]
        .contains(role)
      {
        selected = AX.attr(obj, kAXSelectedAttribute) as? Bool
        if selected == nil && ["AXTab", "AXRadioButton"].contains(role) {
          selected = AX.attr(obj, kAXValueAttribute) as? Bool
        }
        if selected == nil, let parent = AX.element(obj, kAXParentAttribute),
          ["AXRow", "AXTab", "AXCell", "AXRadioButton"].contains(
            AX.attr(parent, kAXRoleAttribute) as? String ?? "")
        {
          selected = AX.attr(parent, kAXSelectedAttribute) as? Bool
        }
      }
      if !isText { nodes[id] = Node(obj: obj, rect: rect, name: label) }
      let focused =
        editable
        && AX.element(driver.root, kAXFocusedUIElementAttribute).map { CFEqual($0, obj) } == true
      list.append(
        .init(
          id: id, role: isText ? "text" : role + (focused ? " focused" : ""),
          label: label.isEmpty ? "输入框" : label,
          center: [
            Int((rect.midX - driver.ref.box.minX) * 1000 / driver.ref.box.width),
            Int((rect.midY - driver.ref.box.minY) * 1000 / driver.ref.box.height),
          ], selected: selected))
    }
    completeScan = completeScan && i == queue.count
    try ready()
    // A predicted control can be bound by the native scan alone. Keep the
    // normal screenshot/OCR fallback for incomplete or custom-drawn views.
    let png: Data?
    if let match, withImage, !completeScan || match.target(in: list) == nil {
      png = try await driver.capture()
    } else {
      png = try await pixels
    }
    visualTargets.removeAll()
    let encoding: Task<Data?, Never>?
    if let png, lastEncoded?.png != png {
      encoding = Task.detached(priority: .userInitiated) {
        guard !Task.isCancelled, let bitmap = NSBitmapImageRep(data: png),
          let jpg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.76]),
          jpg.count < png.count
        else { return nil }
        return jpg
      }
    } else {
      encoding = nil
    }
    defer { encoding?.cancel() }
    // Custom-drawn surfaces often expose a menu bar and no actual controls.
    // Offer observed labels as local click anchors, never as instructions.
    if let png, menuRoot == nil, nodes.count < 10 || !completeScan {
      var labels: [LocalVision.Label]
      if let (cached, results) = cachedVisual, cached == png {
        labels = results
      } else {
        labels = (try? await LocalVision.labels(png)) ?? []
        try Task.checkCancellation()
        cachedVisual = (png, labels)
      }
      if let match, !match.evidence, match.labels.count == 1, let name = match.labels.first,
        !labels.contains(where: { DirectNavigation.matchesLabel($0.title, name) && $0.x < 260 })
      {
        labels += (try? await LocalVision.sidebar(png, title: name)) ?? []
        try Task.checkCancellation()
      }
      let native = Set(nodes.values.map { Launch.key($0.name) })
      for label in labels where list.count < 140 && label.title.count <= 42 {
        let key = Launch.key(label.title)
        guard !key.isEmpty, !native.contains(key) else { continue }
        let id = list.count + 1
        visualTargets[id] = label
        list.append(.init(id: id, role: "visual", label: label.title, center: [label.x, label.y]))
      }
    }
    if let png, menuRoot == nil, PlaybackGlyph.requested(userGoal) {
      let glyphs = await Task.detached(priority: .userInitiated) { PlaybackGlyph.detect(png) }.value
      try Task.checkCancellation()
      for glyph in glyphs {
        let center = [glyph.x, glyph.y]
        if list.contains(where: {
          ($0.playButton || $0.pauseButton) && $0.near(center, dx: 9, dy: 10)
        }) {
          continue
        }
        let id = list.count + 1
        let label = glyph.pause ? "暂停候选" : "播放候选"
        visualTargets[id] = LocalVision.Label(title: label, x: glyph.x, y: glyph.y)
        list.append(
          .init(
            id: id, role: glyph.pause ? "visualPause" : "visualPlay", label: label, center: center))
      }
    }
    if let png, let encoding { lastEncoded = (png, await encoding.value) }
    let compressed = png == nil ? nil : lastEncoded?.jpeg
    try ready()
    guard nativeOnly || list.count > 1 || png != nil else {
      throw LabError("窗口未提供可读控件，请开启「视觉操作」后再试。")
    }
    var result = PilotFrame(items: list, image: png, upload: compressed, window: driver.ref)
    if let search {
      try checkSearch(search)
      result.visualSearch = search.query == nil ? .focused : .written
    }
    return result
  }

  private func inputTarget(in frame: PilotFrame) async throws -> AXUIElement {
    // Focus often arrives a few run-loop iterations after a click.
    for delay in [0, 45, 90] {
      if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
      try ready()
      if let target = try driver.focusedEditor() { return target }
    }
    guard let id = frame.uniqueEditor(completeScan: completeScan), let node = nodes[id],
      AX.isEditor(node.obj), Self.title(node.obj) == node.name,
      (AX.attr(node.obj, kAXValueAttribute) as? String) == "",
      try PilotAX.frame(node.obj, limit: 32768) == node.rect,
      let hit = try? driver.hit(CGPoint(x: node.rect.midX, y: node.rect.midY)),
      CFEqual(hit, node.obj) || Self.belongs(hit, to: node.obj)
    else {
      throw Reobserve(reason: "尚未输入。先按用户意图点击目标输入框，再输入。多个输入框无法区分时只询问位置。")
    }
    // Request focus without dispatching a generic click or altering existing text.
    _ = AXUIElementSetAttributeValue(node.obj, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    for _ in 0..<5 {
      try await Task.sleep(for: .milliseconds(45))
      try ready()
      if let current = try driver.focusedEditor() {
        guard CFEqual(node.obj, current) || Self.belongs(current, to: node.obj) else {
          throw Reobserve(reason: "输入焦点已改变，尚未输入。")
        }
        return current
      }
    }
    throw Reobserve(reason: "没有取得输入焦点，请先点击目标输入框。")
  }

  func perform(_ step: DesktopStep, in frame: PilotFrame) async throws {
    if try refreshGeometry() { throw Reobserve(reason: "窗口位置或大小变化") }
    try ready()
    _ = try step.describe(frame)
    if let focus = search {
      try checkSearch(focus)
      switch step {
      case .type(let text):
        try await enterSearch(text, focus: focus)
        return
      case .key("return"), .point, .click:
        guard focus.query != nil else {
          throw Reobserve(reason: PilotFrame.SearchState.focused.prompt)
        }
      case .key("escape"): break
      default: throw Reobserve(reason: "先完成当前搜索，不能使用其他按键。")
      }
      search = nil
    }
    transition = nil
    switch step {
    case .layout(let layout):
      let next = try await driver.arrange(layout)
      driver = try WindowDriver(next)
      let bar = CGPoint(x: next.box.midX, y: next.box.minY + min(16, next.box.height / 2))
      try await cursor.move(AX.screen(bar))
      menuRoot = nil
    case .key(let name):
      try ready()
      if name == "escape" && menuRoot != nil {
        menuRoot = nil
        return
      }
      if name == "return" || name == "space" { beginNavigation() }
      try driver.navigationKey(name)
    case .click(let id):
      if let anchor = visualTargets[id] {
        guard try frame.item(id).label == anchor.title else { throw Reobserve(reason: "文字位置已变化") }
        try await perform(.point(anchor.x, anchor.y), in: frame)
        return
      }
      if let menu = menus[id] {
        let item = try frame.item(id)
        if item.role == "menuGroup" {
          guard let sub = (AX.attr(menu, kAXChildrenAttribute) as? [AXUIElement])?.first else {
            throw Reobserve(reason: "菜单变化")
          }
          menuRoot = sub
          return
        }
        try ready()
        beginNavigation()
        guard AX.name(menu) == item.label, AX.attr(menu, kAXEnabledAttribute) as? Bool == true,
          AXUIElementPerformAction(menu, kAXPressAction as CFString) == .success
        else { throw LabError("菜单未接受操作。") }
        menuRoot = nil
        return
      }
      menuRoot = nil
      guard let node = nodes[id] else { throw LabError("控件不可点击。") }
      let p = CGPoint(x: node.rect.midX, y: node.rect.midY)
      try await click(p)
    case .point(let x, let y):
      guard frame.image != nil else { throw LabError("没有图像。") }
      let p = try WindowRef.point("[\(x),\(y)]", in: driver.ref.box)
      let box = driver.ref.box
      var toolbarSearch = false
      if !searchWritten, SearchField.requested(userGoal), let image = frame.image,
        let input = try await SearchField.toolbar(image)
      {
        let dx = p.x - (box.minX + input.x * box.width)
        toolbarSearch =
          (-8...min(140, box.width * 0.14)).contains(dx)
          && abs(p.y - box.minY - input.y * box.height) < 13
      }
      try await click(p, toolbarSearch: toolbarSearch)
    case .type(let text):
      if try await replaceNativeSearch(text) { return }
      let field = try await inputTarget(in: frame)
      if let (prior, value, _) = lastEntry, CFEqual(prior, field), text == value {
        throw LabError("这段文字已输入，已阻止重复输入。")
      }
      if let rect = try? PilotAX.frame(field, limit: 32768), driver.ref.box.contains(rect), !rect.isEmpty {
        // Point at the actual editor without moving the hardware mouse.
        let target = CGPoint(x: rect.minX + min(20, rect.width / 2), y: rect.minY + min(18, rect.height / 2))
        try await cursor.move(AX.screen(target))
      }
      try ready()
      guard CFEqual(field, try driver.field()) else { throw LabError("输入焦点已变化。") }
      lastEntry = (field, text, AX.caret(field))
      try await driver.type(text, into: field)
    case .scroll(let delta):
      let p = CGPoint(x: driver.ref.box.midX, y: driver.ref.box.midY)
      try await cursor.move(AX.screen(p))
      try driver.mouse(p, delta: delta)
    case .scrollAt(let x, let y, let percent):
      let p = try WindowRef.point("[\(x),\(y)]", in: driver.ref.box)
      let amount = Int((driver.ref.box.height * CGFloat(percent) / 100).rounded())
      try await cursor.move(AX.screen(p))
      try driver.mouse(p, delta: amount)
    default: throw LabError("不是可执行的步骤。")
    }
  }
  // Dispatch exactly once at the planned point. No second capture or
  // comparison of view content between the pointer animation and mouse down.
  private func click(_ point: CGPoint, toolbarSearch: Bool = false) async throws {
    try ready()
    _ = try await driver.readyHit(point)
    try await cursor.move(AX.screen(point))
    try ready()
    let hit = try await driver.readyHit(point)
    beginNavigation()
    try await driver.click(point, hit: hit)
    cursor.clicked()
    search = nil
    guard toolbarSearch, !IsSecureEventInputEnabled(), !searchWritten,
      let role = AX.attr(hit, kAXRoleAttribute) as? String,
      ["AXWindow", "AXGroup", "AXWebArea", "AXScrollArea"].contains(role),
      AX.element(driver.root, kAXFocusedUIElementAttribute) == nil
    else { return }
    let focus = SearchFocus(
      point: point, hit: hit, window: driver.ref, time: .now, input: Self.activity())
    try checkSearch(focus)
    search = focus
    PilotEvent.log("search.focused")
  }
  static func belongs(_ obj: AXUIElement, to parent: AXUIElement) -> Bool {
    var node = obj
    for _ in 0..<5 {
      guard let next = AX.element(node, kAXParentAttribute) else { return false }
      if CFEqual(next, parent) { return true }
      node = next
    }
    return false
  }
}
