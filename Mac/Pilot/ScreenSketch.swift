import SwiftUI

enum SketchOrder {
  enum Symbol: String {
    case heart = "爱心", star = "星星", circle = "圆圈", smile = "笑脸", triangle = "三角形", square = "正方形"
  }
  struct Mark: Identifiable {
    let id = UUID()
    let symbol: Symbol
    let ink: Ink
    let x, y, size: CGFloat
  }
  case add(Mark)
  case clear, undo
  static func parse(_ text: String) -> Self? {
    let s = Launch.key(Spoken.clean(text))
    guard !Spoken.negated(s) else { return nil }
    if ["撤销上一笔", "撤销涂鸦", "擦掉刚才画的", "撤销上一个图形"].contains(s) { return .undo }
    if s.range(
      of: "^(把)?(清空|清除|擦掉|清掉|去掉|删除)(刚才的|所有|屏幕上的|这些|全部|刚才画的)*(简笔画|涂鸦|画图|图形|绘画|爱心|星星)$",
      options: .regularExpression) != nil
    {
      return .clear
    }
    guard
      s.range(
        of:
          "^(再|在|电脑|桌面|屏幕|中间|中央|左|右|上|下|角|面|边|方|给我|帮我|为我|的|用|[红橙黄绿青蓝紫粉黑白]色)*画(一下|一个|一颗|个|一朵|一只|颗|在|屏幕|左|右|上|下|角|边|大|小|的|色|[红橙黄绿青蓝紫粉黑白])*(爱心|心形|心|星星|五角星|星|圆圈|圆形|圆|笑脸|三角形|正方形)$",
        options: .regularExpression) != nil
    else { return nil }
    let symbol: Symbol
    if s.contains("星") {
      symbol = .star
    } else if s.contains("圆") {
      symbol = .circle
    } else if s.contains("笑脸") {
      symbol = .smile
    } else if s.contains("三角") {
      symbol = .triangle
    } else if s.contains("正方") {
      symbol = .square
    } else {
      symbol = .heart
    }
    let ink = Ink.allCases.first { s.contains($0.rawValue) } ?? (symbol == .heart ? .pink : .yellow)
    return .add(
      Mark(
        symbol: symbol, ink: ink, x: s.contains("左") ? 0.23 : s.contains("右") ? 0.77 : 0.5,
        y: s.contains("上角") || s.contains("上方")
          ? 0.24 : s.contains("下") && !s.contains("一下") ? 0.76 : 0.5,
        size: s.contains("小") ? 0.19 : s.contains("大") ? 0.44 : 0.31))
  }
}
private struct SketchStroke: View {
  let mark: SketchOrder.Mark
  @State private var progress: CGFloat = 0
  var path: Path {
    var p = Path()
    switch mark.symbol {
    case .heart:
      p.move(to: .init(x: 50, y: 92))
      p.addCurve(
        to: .init(x: 50, y: 23), control1: .init(x: -52, y: 27), control2: .init(x: 30, y: -16))
      p.addCurve(
        to: .init(x: 50, y: 92), control1: .init(x: 75, y: -18), control2: .init(x: 147, y: 27))
    case .star, .triangle:
      let n = mark.symbol == .star ? 5 : 3
      for i in 0..<n {
        let angle = Double(i) * (n == 5 ? 4 : 2) * .pi / Double(n)
        let point = CGPoint(x: 50 + 47 * sin(angle), y: 51 - 47 * cos(angle))
        if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
      }
      p.closeSubpath()
    case .square: p.addRect(.init(x: 8, y: 8, width: 84, height: 84))
    case .circle, .smile:
      p.addEllipse(in: .init(x: 5, y: 5, width: 90, height: 90))
      if mark.symbol == .smile {
        for x: CGFloat in [34, 66] {
          p.move(to: .init(x: x, y: 32))
          p.addLine(to: .init(x: x, y: 41))
        }
        p.move(to: .init(x: 27, y: 59))
        p.addQuadCurve(to: .init(x: 73, y: 59), control: .init(x: 50, y: 88))
      }
    }
    return p
  }
  var body: some View {
    GeometryReader { geo in
      let d = min(geo.size.width, geo.size.height) * mark.size
      path.applying(.init(scaleX: d / 100, y: d / 100)).trim(from: 0, to: progress)
        .stroke(
          mark.ink.color,
          style: StrokeStyle(lineWidth: max(5, d / 27), lineCap: .round, lineJoin: .round)
        )
        .frame(width: d, height: d).shadow(color: .black.opacity(0.55), radius: 3, y: 1)
        .shadow(color: mark.ink.color.opacity(0.65), radius: 8)
        .position(x: geo.size.width * mark.x, y: geo.size.height * mark.y)
    }.onAppear { withAnimation(.easeInOut(duration: 0.65)) { progress = 1 } }
  }
}
@MainActor final class ScreenSketch {
  private(set) var marks: [SketchOrder.Mark] = []
  private(set) lazy var panel: NSPanel = {
    let p = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    p.title = "Pilot 屏幕涂鸦"
    p.isOpaque = false
    p.hasShadow = false
    p.backgroundColor = .clear
    p.isReleasedWhenClosed = false
    p.ignoresMouseEvents = true
    p.hidesOnDeactivate = false
    p.level = .floating
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    return p
  }()
  func clear() {
    guard !marks.isEmpty || panel.isVisible else { return }
    marks.removeAll()
    panel.orderOut(nil)
    panel.contentView = nil
  }
  func place(on screen: NSScreen, shared: Bool) {
    guard !marks.isEmpty else { return }
    panel.sharingType = shared ? .readOnly : .none
    panel.setFrame(screen.visibleFrame, display: true)
    let canvas = ZStack { ForEach(marks) { SketchStroke(mark: $0) } }
    let view = NSHostingView(rootView: canvas)
    view.sizingOptions = []
    panel.contentView = view
    panel.orderFrontRegardless()
  }
  func apply(_ command: SketchOrder, on screen: NSScreen, shared: Bool) -> String {
    switch command {
    case .clear:
      clear()
      return "已清除涂鸦"
    case .undo:
      guard marks.popLast() != nil else { return "屏幕上没有涂鸦" }
      if marks.isEmpty { clear() } else { place(on: screen, shared: shared) }
      return "已撤销上一笔"
    case .add(let mark):
      if marks.count >= 12 { marks.removeFirst() }
      marks.append(mark)
      place(on: screen, shared: shared)
      return "已画好" + mark.symbol.rawValue
    }
  }
}
