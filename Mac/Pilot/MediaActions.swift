import AppKit

extension WindowDriver {
  func tap(_ point: CGPoint, cursor: VirtualCursor) async throws {
    _ = try await readyHit(point)
    try await cursor.move(Self.screen(point))
    try Task.checkCancellation()
    try await click(point, hit: readyHit(point))
    cursor.clicked()
  }
  func location(_ label: LocalVision.Label) -> CGPoint {
    CGPoint(
      x: ref.box.minX + CGFloat(label.x) * ref.box.width / 1000,
      y: ref.box.minY + CGFloat(label.y) * ref.box.height / 1000)
  }
}

// Use the player's own transport menu where available. A result page and
// an already playing track are different contexts even when titles match.
@MainActor enum MediaActions {
  typealias Label = LocalVision.Label
  enum Order: Equatable { case play(String?), lyrics, next, previous, pause, resume }
  static func parse(_ input: String) -> Order? {
    let s = Spoken.strip(Spoken.clean(input), ["然后", "再", "接着", "把", "给我", "帮我"])
    guard !Spoken.negated(s) else { return nil }
    let key = Launch.key(s)
    if ["切换下一首", "切换到下一首", "下一首", "播放下一首", "换下一首", "下一曲", "切歌", "切换下一首歌", "换一首", "下一首歌"].contains(
      key)
    {
      return .next
    }
    if ["上一首", "播放上一首", "上一曲", "切换上一首"].contains(key) { return .previous }
    if [
      "看歌词", "查看歌词", "打开歌词", "展示歌词", "歌词", "歌词展开", "展开歌词", "显示歌词", "看看歌词", "看一下歌词", "打开这首歌的歌词",
      "看这首歌的歌词",
    ].contains(key) {
      return .lyrics
    }
    if ["暂停", "暂停音乐", "暂停播放"].contains(key) { return .pause }
    if ["继续播放", "恢复播放", "继续放"].contains(key) { return .resume }
    if ["播放", "放一下", "播放一下", "播放它", "放这首", "播放这首", "播放这首歌", "播放第一首", "播放这首歌曲", "放这首歌"].contains(key)
    {
      return .play(nil)
    }
    if s.hasPrefix("播放") {
      let name = Launch.key(Spoken.strip(String(s.dropFirst(2)), ["一下", "歌曲", "这首歌"]))
      if !name.isEmpty && name.count <= 32
        && !["然后", "再", "视频", "列表", "全部"].contains(where: name.contains)
      {
        return .play(name)
      }
    }
    return nil
  }
  static func result(_ labels: [Label], name: String?) -> (String, Label)? {
    let headings = labels.filter {
      $0.x < 500 && $0.y > 220 && $0.y < 800 && Launch.key($0.title) == "单曲"
    }
    guard headings.count == 1, let heading = headings.first else { return nil }
    let buttons = labels.filter {
      abs($0.y - heading.y) < 19 && (20...145).contains($0.x - heading.x)
        && ($0.title.contains("▶") || $0.title.contains("播放")
          || $0.title.hasSuffix("放") && $0.title.count <= 5)
    }
    guard buttons.count == 1, let button = buttons.first else { return nil }
    let first = labels.filter {
      (20...175).contains($0.x - heading.x) && (24...115).contains($0.y - heading.y)
    }
    .min { $0.y < $1.y }
    guard let first else { return nil }
    let song = Launch.key(first.title)
    guard !song.isEmpty, name == nil || song == name,
      labels.contains(where: { $0.y < heading.y - 45 && $0.y < 250 && Launch.key($0.title) == song }
      )
    else { return nil }
    return (song, button)
  }
  static func menu(_ driver: WindowDriver) -> [String: AXUIElement] {
    func children(_ item: AXUIElement) -> [AXUIElement] {
      WindowDriver.attr(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    guard let bar = WindowDriver.element(driver.root, kAXMenuBarAttribute) else { return [:] }
    for group in children(bar)
    where ["控制", "播放", "Controls", "Playback"].contains(WindowDriver.name(group)) {
      guard let list = children(group).first else { continue }
      var actions = [String: AXUIElement]()
      for item in children(list) where WindowDriver.attr(item, kAXEnabledAttribute) as? Bool == true
      {
        actions[WindowDriver.name(item)] = item
      }
      if actions["播放"] != nil || actions["暂停"] != nil { return actions }
    }
    return [:]
  }
  static func read(_ driver: WindowDriver) async throws -> [Label] {
    let source = try await driver.capture()
    guard let image = NSBitmapImageRep(data: source)?.cgImage,
      let ctx = CGContext(
        data: nil, width: 940, height: 940 * image.height / image.width, bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return [] }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    guard let resized = ctx.makeImage(),
      let png = NSBitmapImageRep(cgImage: resized).representation(using: .png, properties: [:])
    else { return [] }
    return try await LocalVision.labels(png, confidence: 0.2)
  }
  static func perform(_ order: Order, driver: WindowDriver, cursor: VirtualCursor) async throws
    -> String?
  {
    let controls = menu(driver)
    guard !controls.isEmpty, driver.valid() else { return nil }
    switch order {
    case .next, .previous, .resume, .pause:
      let keys: [String]
      switch order {
      case .pause: keys = ["暂停"]
      case .resume: keys = ["播放"]
      case .next: keys = ["下一首", "下一曲", "下一个"]
      default: keys = ["上一首", "上一曲", "上一个"]
      }
      guard let item = keys.compactMap({ controls[$0] }).first else {
        return order == .pause ? "已暂停" : order == .resume ? "正在播放" : nil
      }
      try Task.checkCancellation()
      guard driver.valid(), AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
      else { throw LabError("播放器未响应切换指令") }
      return "已执行" + keys[0]
    case .play(let name):
      let labels = try await read(driver)
      guard let (song, button) = result(labels, name: name) else {
        if labels.contains(where: { $0.y > 250 && $0.y < 860 && Launch.key($0.title) == "单曲" }) {
          throw LabError("没能确认单曲列表第一首，请说出歌曲名和歌手")
        }
        return nil
      }
      try await driver.tap(driver.location(button), cursor: cursor)
      for _ in 0..<4 {
        try await Task.sleep(for: .milliseconds(320))
        let after = try await read(driver)
        if after.contains(where: { $0.y > 855 && $0.x < 385 && Launch.key($0.title).contains(song) }
        ),
          menu(driver)["暂停"] != nil
        {
          return "正在播放「" + song + "」"
        }
      }
      throw LabError("已点播放，未确认当前曲目，请检查播放权限")
    case .lyrics:
      guard controls.keys.contains(where: { $0.contains("歌词") }) else { return nil }
      func expanded(_ labels: [Label]) -> Bool {
        labels.contains {
          $0.x > 365 && $0.y < 450 && ($0.title.contains("歌词") || $0.title.contains("相似推荐"))
            && !$0.title.contains("歌手")
        }
      }
      let labels = try await read(driver)
      if expanded(labels) { return "歌词已展开" }
      guard
        let title = labels.filter({ (905...960).contains($0.y) && (72...300).contains($0.x) }).min(
          by: { $0.y < $1.y })
      else { return nil }
      let b = driver.ref.box
      let h = (1000 - CGFloat(title.y)) * b.height / 1000
      let point = CGPoint(x: b.minX + h * 1.16, y: b.maxY - h * 0.76)
      guard h > 24, h < 85 else { return nil }
      try await driver.tap(point, cursor: cursor)
      try await Task.sleep(for: .milliseconds(530))
      guard expanded(try await read(driver)) else { throw LabError("未确认歌词页，已停止重复点击") }
      return "已展开歌词"
    }
  }
}
