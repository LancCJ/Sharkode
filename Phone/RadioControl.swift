import SwiftUI
import AVFAudio


struct RadioControl: View {
    @Environment(\.locale) private var locale
    @ObservedObject var model: PhoneModel
    @ObservedObject var voice: Voice
    @Binding var enter: Bool
    @State private var captureTask: Task<Void, Never>?
    @Binding var holding: Bool
    @State private var askSpeechConsent=false
    @State private var cancelled = false
    @State private var original = ""
    private var showsActions: Bool { (!model.draft.isEmpty || sendingPulse) && !holding && !voice.preparing && !voice.recording }
    @Binding var sendingPulse: Bool
    var orb = false
    let openEditor: () -> Void
    @State private var pulseReset: Task<Void,Never>?
    @AppStorage("sendMotion") private var sendMotion = true
    @AppStorage("stationHaptics") private var haptics = true
    @ScaledMetric(relativeTo: .title3) private var talkLabelSize: CGFloat = 20
    private let waveScale: CGFloat = 1.12
    private var keyHeight: CGFloat { vertical == .compact ? 50 : 64 }
    private var canSend: Bool {
        !model.draft.isEmpty && model.draft.utf8.count <= 12000 && model.online && model.snapshot?.inputEnabled == true && !model.sending && !voice.recording && (!voice.preparing || voice.finalizing)
    }
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        Group {
            if orb {
                talkKey.frame(width:48,height:48).background(holding ? Color.red : Color.black,in:Circle())
                    .clipShape(Circle())
            } else {
        VStack(spacing: 12) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let sendWidth = max(74, keyHeight * 1.35)
                let editWidth = max(50, keyHeight - 2)
                let splitGap = (keyHeight * 0.23).rounded()
                let inset: CGFloat = showsActions ? 0 : 20
                let leftWidth = width - 2 * inset - (showsActions ? sendWidth + splitGap : 0)
                ZStack(alignment: .leading) {
                    RadioShells(width: width, height: keyHeight, sendWidth: sendWidth,
                                splitGap: splitGap, expanded: showsActions, holding: holding, cancelled: cancelled)
                        .opacity(showsActions || holding || cancelled ? 1 : 0)
                        .accessibilityHidden(true).allowsHitTesting(false)
                    HStack(spacing: 0) {
                        talkKey
                        HStack(spacing: 0) {
                            Rectangle().fill(.white.opacity(0.26)).frame(width: 1, height: 19)
                            Button(action: openEditor) {
                                RadioActionIcon(kind: .edit, size: min(25, keyHeight * 0.43))
                                    .frame(width: editWidth - 1, height: keyHeight).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.white)
                             .accessibilityLabel(locale.interfaceText("用键盘编辑")).disabled(model.sending)
                        }
                        .frame(width: showsActions ? editWidth : 0, alignment: .leading).clipped()
                        .opacity(showsActions ? 1 : 0).allowsHitTesting(showsActions).accessibilityHidden(!showsActions)
                    }.frame(width: max(0,leftWidth), height: keyHeight).offset(x: inset)
                    Button {
                        if voice.finalizing { voice.stop() }
                        sendDraft()
                    } label: {
                        RadioActionIcon(kind: model.sending ? .busy : (sendingPulse ? .delivered : .send),
                                         size: min(25, keyHeight * 0.43))
                            .padding(8)
                            .offset(x:model.sending && !reduce ? -5 : 0)
                            .animation(reduce ? nil : .spring(duration:0.3),value:model.sending)
                            .scaleEffect(sendingPulse && !reduce ? 1.10 : 1)
                         .frame(width: sendWidth, height: keyHeight).contentShape(Capsule())
                    }.buttonStyle(.plain).disabled(!canSend || !showsActions)
                     .opacity(showsActions ? (canSend || sendingPulse || model.sending ? 1 : 0.55) : 0)
                     .offset(x: width - sendWidth + (showsActions ? 0 : 12))
                     .accessibilityHidden(!showsActions).allowsHitTesting(showsActions)
                     .accessibilityLabel(locale.interfaceText("发送到电脑"))
                }.frame(width: width, height: keyHeight, alignment: .leading)
                 .animation(reduce ? nil : .spring(duration: 0.44, bounce: 0.08), value: showsActions)
            }
            .frame(height: keyHeight).padding(.horizontal, -20)
            .anchorPreference(key:RadioBounds.self,value:.bounds) { $0 }

        }.padding(.horizontal, 20).padding(.vertical, vertical == .compact ? 5 : 12)
            }
        }
            .onChange(of:model.delivery) { _,_ in
                pulseReset?.cancel()
                if haptics { UIImpactFeedbackGenerator(style:.light).impactOccurred(intensity:0.65) }
                if sendMotion {
                    withAnimation(reduce ? nil : .spring(response:0.26,dampingFraction:0.68)) { sendingPulse = true }
                    pulseReset = Task {
                    try? await Task.sleep(for:.milliseconds(1050))
                    guard !Task.isCancelled else { return }
                    withAnimation(reduce ? nil : .easeOut(duration:0.16)) { sendingPulse = false }
                    }
                }
            }
            .onChange(of: model.draft) { _, _ in if !holding && !voice.recording { model.preserveDraft() } }

            .sensoryFeedback(.selection,trigger:cancelled) { _,_ in haptics }
            .alert("使用阿里云实时语音识别？",isPresented:$askSpeechConsent){
                Button("同意使用"){if let a=model.account{UserDefaults.standard.set(true,forKey:CloudVoiceConsent.key(a))}}
                Button("取消",role:.cancel){}
            }message:{Text("按住说话时，录音会通过 Sharkode 实时发送给阿里云（北京）并转换成文字。上滑取消会停止传输并丢弃本次草稿。你可以在设置中撤回同意。")}
            .onDisappear { pulseReset?.cancel(); sendingPulse=false; holding = false; captureTask?.cancel(); voice.stop() }
    }
    private func sendDraft() { Task { await model.act(.type(model.draft, enter), displayed:model.snapshot) } }
    private var talkKey: some View {
                HStack(spacing: showsActions ? 9 : 12) {
                    if orb {
                        if voice.finalizing { ProgressView().tint(.white) }
                        else { Image(systemName:cancelled ? "xmark" : holding ? "waveform" : "mic.fill") }
                    } else {
                    wave
                    Text(locale.interfaceText(cancelled ? "松开取消" : (holding ? "上滑取消" : (voice.finalizing ? "正在转写…" : "按住说话"))))
                        .font(.system(size: talkLabelSize, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.78)
                    wave.scaleEffect(x:-1,y:1)
                    }
                }.foregroundStyle(.white)
                    .frame(maxWidth:.infinity,minHeight:orb ? 48 : keyHeight)
                    .contentShape(Rectangle())
                    .overlay {
                        PressSurface(haptics:haptics, down:{
                            guard !model.sending, !voice.finalizing else {return}
                            holding = true; cancelled = false; begin()
                        }, move:{ delta in if holding { cancelled = delta < -44 } },
                        up:{ interrupted, duration in
                            let quickEdit = !orb && !interrupted && !cancelled && duration < 0.28 && original.isEmpty && !model.sending
                            release(discard:interrupted || cancelled || quickEdit)
                            if quickEdit { Task { @MainActor in await Task.yield(); openEditor() } }
                        })
                    }
                    .accessibilityElement().accessibilityLabel(locale.interfaceText("对讲录音")).accessibilityAddTraits(.isButton)
                    .accessibilityHint(locale.interfaceText("双击开始，再次双击结束"))
                    .accessibilityAction(named:"键盘输入") { openEditor() }
                    .accessibilityAction { if voice.recording { voice.finishPhrase() } else if !voice.preparing && !model.sending { begin() } }
    }
    private var wave: some View {
        HStack(spacing: 2 * waveScale) {
            ForEach(0..<7) { i in
                let amplitude = holding ? 4 + CGFloat(voice.levels[i]) * 23 : CGFloat([4,7,11,17,12,8,4][i])
                Capsule().fill(.white).frame(width: 2.3 * waveScale, height: amplitude * waveScale)
            }
        }.accessibilityHidden(true)
    }
    private func begin() {
        original = model.draft
        let saved = original, target=model.target?.id, device=model.computers.first?.id, owner=model.historyAccount
        captureTask = Task {
            guard let a=model.account else{return}; let consent=UserDefaults.standard.bool(forKey:CloudVoiceConsent.key(a))
            if AVAudioApplication.shared.recordPermission == .undetermined || !consent {
                // Defer a first-use permission sheet until the finger has committed to recording.
                try? await Task.sleep(for:.milliseconds(300))
            }
            guard !Task.isCancelled, model.target?.id==target, model.computers.first?.id==device, model.historyAccount==owner else { return }
            guard consent else {askSpeechConsent=true;return}
            await voice.start(account:model.account) { text in
                guard model.target?.id==target, model.computers.first?.id==device, model.historyAccount==owner else {return}
                model.draft = saved.isEmpty ? text : saved + " " + text
            }
        }
    }
    private func release(discard: Bool) {
        guard holding else { return }
        holding = false
        if discard { captureTask?.cancel(); voice.stop(); model.draft = original }
        else if voice.recording { voice.finishPhrase() } else { captureTask?.cancel(); voice.stop(); model.draft = original }
        cancelled = false
        model.preserveDraft()
    }
}

private struct RadioActionIcon: View {
    enum Kind { case send, edit, busy, delivered }
    let kind: Kind
    let size: CGFloat
    var body: some View {
        Group {
            if kind == .busy {
                ProgressView().controlSize(.small).tint(.white)
            } else {
                Path { p in
                    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                        CGPoint(x: x * size / 24, y: y * size / 24)
                    }
                    switch kind {
                    case .send:
                        p.move(to: point(12, 2.6))
                        p.addLine(to: point(21, 11.9)); p.addLine(to: point(15.4, 11.9))
                        p.addLine(to: point(15.4, 21.1)); p.addLine(to: point(8.6, 21.1))
                        p.addLine(to: point(8.6, 11.9)); p.addLine(to: point(3, 11.9))
                        p.closeSubpath()
                    case .edit:
                        p.move(to: point(3.5, 20.5)); p.addLine(to: point(5, 15))
                        p.addLine(to: point(16.3, 3.7))
                        p.addQuadCurve(to: point(19.2, 3.7), control: point(17.8, 2.2))
                        p.addLine(to: point(20.3, 4.8))
                        p.addQuadCurve(to: point(20.3, 7.7), control: point(21.8, 6.2))
                        p.addLine(to: point(9, 19)); p.closeSubpath()
                        p.move(to: point(14.7, 5.3)); p.addLine(to: point(18.7, 9.3))
                    case .delivered:
                        p.move(to: point(3.5, 12)); p.addLine(to: point(9.5, 18))
                        p.addLine(to: point(21, 6))
                    case .busy: break
                    }
                }.stroke(.white, style: StrokeStyle(lineWidth: size * 0.10, lineCap: .round, lineJoin: .round))
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

// Both shells stay mounted. At rest the send end sits inside the talk capsule.
// One spring moves their inner edges apart without scaling the corner radius.
private struct RadioShells: View {
    let width, height, sendWidth, splitGap: CGFloat
    let expanded, holding, cancelled: Bool
    @Environment(\.accessibilityReduceTransparency) private var solid
    private var ink: Color {
        if cancelled { return Color(red: 0.38, green: 0.09, blue: 0.12) }
        // Both layouts use 35% of the sRGB interval from black to #1D1D1D.
        return Color(.sRGB, white: 10.0 / 255.0, opacity: 1)
    }
    private let shape = Capsule(style: .continuous)
    @ViewBuilder private var glass: some View {
        if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.clear, in: shape).environment(\.colorScheme, .dark)
        } else { shape.fill(.ultraThinMaterial) }
    }
    private var enamel: some View {
        ZStack {
            shape.inset(by: solid ? 0 : 1.8).fill(ink)
            if !solid {
                shape.strokeBorder(LinearGradient(stops: [
                    .init(color: .white.opacity(holding ? 0.72 : 0.55), location: 0),
                    .init(color: .black.opacity(0.75), location: 0.32),
                    .init(color: .black.opacity(0.75), location: 0.70),
                    .init(color: .white.opacity(0.28), location: 1)
                ], startPoint: .top, endPoint: .bottom), lineWidth: 1.3)
            }
        }
    }
    private func shells<Face: View>(@ViewBuilder _ surface: () -> Face) -> some View {
        // Only the painted ends extend outwards. Touch surfaces stay on screen.
        let bleed: CGFloat = expanded ? 120 : 0
        let inset: CGFloat = expanded ? 0 : 20
        return ZStack(alignment: .leading) {
            surface().frame(width: expanded ? sendWidth + bleed : height, height: height)
                .offset(x: expanded ? width - sendWidth : width - inset - height)
                .opacity(expanded ? 1 : 0)
            surface().frame(width: max(height, width - 2 * inset - (expanded ? sendWidth + splitGap : 0) + bleed), height: height)
                .offset(x: inset - bleed)
        }.frame(width: width, height: height, alignment: .leading)
    }
    var body: some View {
        ZStack {
            if !solid {
                if #available(iOS 26.0, *) {
                    shells { glass }
                } else { shells { glass } }
            }
            // Paint the opaque core outside the system glass compositing group.
            // Otherwise the backdrop can lift even a nominally black fill.
            shells { enamel }
        }
    }
}

struct TranscriptBalloon: View {
    let text: String
    let available: CGFloat
    let maximumHeight: CGFloat
    let solid: Bool
    let canClear: Bool
    let edit: () -> Void
    let clear: () -> Void
    @Environment(\.locale) private var locale
    @ScaledMetric private var fontSize: CGFloat = 16
    var body: some View {
        let font = UIFont.systemFont(ofSize:fontSize)
        let gutter: CGFloat = canClear ? 44 : 17
        let width = min(max(80,min(available-32,360)), max(108,ceil((text as NSString).size(withAttributes:[.font:font]).width)+gutter+18))
        let measure = max(1,width-gutter-18)
        let rect = (text as NSString).boundingRect(with:CGSize(width:measure,height:10000),
            options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font],context:nil)
        let height = min(maximumHeight,max(font.lineHeight,ceil(rect.height)+4))
        HStack(alignment:.top,spacing:0) {
            transcript(width:measure,height:height)
            if canClear {
                Button(action:clear) {
                    Image(systemName:"xmark").font(.system(size:10,weight:.semibold)).foregroundStyle(Station.ink)
                        .frame(width:23,height:23).background(Station.ink.opacity(0.065),in:Circle())
                        .overlay { Circle().strokeBorder(Station.ink.opacity(0.15),lineWidth:0.65) }
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(locale.interfaceText("清除草稿"))
            } else { Color.clear.frame(width:gutter,height:1) }
        }.padding(.bottom,7)
         .background {
            if solid { BalloonShape().fill(Station.paper) }
            else { BalloonShape().fill(.regularMaterial) }
         }
         .overlay { BalloonShape().stroke(Station.ink.opacity(0.22),lineWidth:0.7).allowsHitTesting(false) }
         .shadow(color:Station.ink.opacity(0.10),radius:7,y:3)
    }
    private func transcript(width measure:CGFloat,height:CGFloat) -> some View {
        ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:0) {
                        Text(text).font(.system(size:fontSize)).foregroundStyle(Station.ink)
                            .frame(maxWidth:.infinity,alignment:.leading)
                        Color.clear.frame(height:1).id("tail")
                    }
                }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize).frame(width:measure,height:height)
                 .onAppear { proxy.scrollTo("tail",anchor:.bottom) }
                 .onChange(of:text) { _,_ in proxy.scrollTo("tail",anchor:.bottom) }
            }.padding(.leading,18).padding(.vertical,13)
             .contentShape(Rectangle()).onTapGesture(perform:edit)
             .accessibilityElement(children:.ignore).accessibilityLabel(text).accessibilityAddTraits(.isButton)
             .accessibilityIdentifier("transcript-balloon").accessibilityHint(locale.interfaceText("轻点编辑草稿"))
             .accessibilityAction { edit() }
    }
}

private struct BalloonShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height - 7, mid = w*0.45
        let r = min(21,h/2)
        var p = Path()
        p.move(to:CGPoint(x:r,y:0))
        p.addLine(to:CGPoint(x:w-r,y:0)); p.addQuadCurve(to:CGPoint(x:w,y:r), control:CGPoint(x:w,y:0))
        p.addLine(to:CGPoint(x:w,y:h-r)); p.addQuadCurve(to:CGPoint(x:w-r,y:h),control:CGPoint(x:w,y:h))
        p.addLine(to:CGPoint(x:mid+11,y:h)); p.addCurve(to:CGPoint(x:mid-2,y:h+7),control1:CGPoint(x:mid+5,y:h),control2:CGPoint(x:mid+1,y:h+7))
        p.addCurve(to:CGPoint(x:mid-12,y:h),control1:CGPoint(x:mid-6,y:h+7),control2:CGPoint(x:mid-5,y:h))
        p.addLine(to:CGPoint(x:r,y:h)); p.addQuadCurve(to:CGPoint(x:0,y:h-r),control:CGPoint(x:0,y:h))
        p.addLine(to:CGPoint(x:0,y:r)); p.addQuadCurve(to:CGPoint(x:r,y:0),control:.zero)
        p.closeSubpath()
        return p
    }
}

struct DraftEditor: View {
    @Environment(\.locale) private var locale
    @Binding var text: String
    @Binding var enter: Bool
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    var body: some View {
        NavigationStack {
            TextEditor(text: $text).scrollContentBackground(.hidden).font(.title3).padding().background(Station.paper).focused($editing).accessibilityIdentifier("draft")
                .navigationTitle(locale.interfaceText("编辑指令")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Menu { Picker(locale.interfaceText("发送方式"), selection: $enter) { Text(locale.interfaceText("输入并回车")).tag(true); Text(locale.interfaceText("仅输入")).tag(false) } } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel(locale.interfaceText("发送方式")) }; ToolbarItem(placement: .confirmationAction) { Button(locale.interfaceText("完成")) { dismiss() } } }.onAppear { editing = true }
        }.presentationBackground(Station.paper).presentationDetents([.medium, .large])
    }
}

private struct PressSurface: UIViewRepresentable {
    var haptics: Bool
    var down: () -> Void
    var move: (CGFloat) -> Void
    var up: (Bool, TimeInterval) -> Void
    func makeUIView(context:Context) -> TouchView {
        let view = TouchView()
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view:TouchView,context:Context) { view.handlers = self }
    final class TouchView: UIView {
        var handlers: PressSurface?
        var origin: CGFloat = 0
        private var beganAt: TimeInterval = 0
        let feedback = UIImpactFeedbackGenerator(style:.heavy)
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { feedback.prepare() } }
        override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) {
            guard let touch=touches.first else {return}
            beganAt = touch.timestamp
            origin = touch.location(in:window).y
            if handlers?.haptics == true { feedback.impactOccurred(intensity:1) }
            handlers?.down()
        }
        override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent?) {
            if let touch=touches.first { handlers?.move(touch.location(in:window).y-origin) }
        }
        override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) {
            if let touch=touches.first { handlers?.move(touch.location(in:window).y-origin) }
            handlers?.up(false, (touches.first?.timestamp ?? .infinity) - beganAt); feedback.prepare()
        }
        override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent?) { handlers?.up(true, .infinity) }
    }
}

struct RadioBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct RecordingHalo: ViewModifier {
    let active:Bool
    let level:CGFloat
    let safeBottom:CGFloat
    @AppStorage("voiceLight") private var enabled=true
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.verticalSizeClass) private var vertical
    func body(content:Content)->some View {
        content.background(alignment:.bottom) {
            if active && enabled && !solid {
                RecordingGlow(level:level,reduced:reduced)
                    .frame(height:(vertical == .compact ? 175 : 310)+safeBottom)
                    .offset(y:safeBottom).transition(.opacity)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

private struct RecordingGlow: View {
    let level: CGFloat
    let reduced: Bool
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval:1/30, paused:reduced)) { timeline in
            Canvas { context, size in
                let phase = reduced ? 0 : timeline.date.timeIntervalSince(start)
                let w = size.width, h = size.height
                let bands: [(Color, CGFloat, Double, CGFloat)] = [
                    (.indigo,0.12,0.8,0.80), (.cyan,0.55,1.7,0.67), (.purple,0.89,3.6,0.93)
                ]
                for (color, origin, delay, height) in bands {
                    let sway = CGFloat(sin(phase*0.88+delay))
                    let breath = CGFloat(cos(phase*1.45+delay))
                    let x = w*(origin+sway*0.12)
                    let reach = h*(height + breath*0.09 + (reduced ? 0 : level*0.13))
                    var layer = context
                    layer.translateBy(x:x,y:h*(0.99+breath*0.05))
                    layer.scaleBy(x:w*0.87,y:reach)
                    let box = CGRect(x:-1,y:-1,width:2,height:2)
                    layer.fill(Path(ellipseIn:box),with:.radialGradient(
                        Gradient(stops:[.init(color:color.opacity(0.47),location:0),
                                        .init(color:color.opacity(0.20),location:0.43),
                                        .init(color:.clear,location:1)]),
                        center:.zero,startRadius:0,endRadius:1))
                }
            }
        }
    }
}

struct SkyPad:View {
    @ObservedObject var mic:SkyTalk
    @ObservedObject var model:PhoneModel
    @Environment(\.scenePhase) var phase
    @AppStorage("stationHaptics") private var haptics=true
    let orb:Bool
    @Environment(\.verticalSizeClass) private var vertical
    var body:some View {
        HStack(spacing:10){
            Group { if mic.pilot && !mic.active { Image("PilotMark").resizable().scaledToFit().frame(width:23,height:23) } else { Image(systemName:mic.active ? "waveform":"sparkles") } }
                .scaleEffect(1+CGFloat(mic.power)*0.38)
            if !orb {Text(mic.status.isEmpty ? mic.prompt:mic.status).font(.headline).minimumScaleFactor(0.6).lineLimit(1)}
        }
        .foregroundStyle(.white).padding(.horizontal,orb ? 0:12)
        .frame(maxWidth:orb ? 48:.infinity).frame(height:orb ? 48:(vertical == .compact ? 50:64))
        .background(.black,in:Capsule())
        .overlay(Capsule().strokeBorder(LinearGradient(colors:[.cyan,.white,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:mic.active ? 2:1))
        .shadow(color:.cyan.opacity(mic.active ? 0.4:0),radius:10)
        .overlay(alignment:.topTrailing){
            if orb && !mic.status.isEmpty && !mic.active {Text(String(mic.status.prefix(16))).font(.caption).padding(8).background(.regularMaterial,in:Capsule()).fixedSize().offset(y:-40)}
        }
        .contentShape(Capsule())
        .overlay {
            PressSurface(haptics:haptics,down:{
                guard model.online, model.snapshot?.inputEnabled==true, !model.switchingPreview,
                      model.target?.isDisplay==true else {return}
                mic.begin(model.pairing?.device)
            },move:{_ in},up:{cancelled,_ in if mic.active || mic.connecting {mic.stop(commit:!cancelled)}})
            .clipShape(Capsule())
        }
        .padding(.horizontal,orb ? 0:20)
        .onChange(of:phase){_,v in if v != .active {mic.stop()}}
        .onChange(of:model.attachmentRevision){_,_ in mic.stop()}
        .onChange(of:model.online && !model.switchingPreview && model.snapshot?.inputEnabled==true){_,valid in if !valid {mic.stop()}}
        .onDisappear {mic.stop()}
    }
}
