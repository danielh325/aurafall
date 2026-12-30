import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// The glass at the bottom: what the Mac is doing or wants to know, and the buttons to talk, type and look.
struct TalkBar: View {
    var screen: Namespace.ID
    var watch: () -> Void

    @Environment(Phone.self) private var phone
    @State private var isTyping = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 8) {   // less than what is left between them when the button grows under a finger, or their glass would melt together
            VStack(spacing: 20) {
                Status()
                if isTyping { typing } else { buttons }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .animation(.smooth, value: phone.ui)
    }

    private var buttons: some View {
        HStack {
            Button("Type", systemImage: "keyboard") {
                withAnimation(.smooth) { isTyping = true }
                isFocused = true
            }
            .round()
            .glassEffectID("type", in: glass)
            Spacer()
            TalkButton(size: 92)
            Spacer()
            Button("See Your Mac’s Screen", systemImage: "macbook", action: watch).round().matchedTransitionSource(id: "screen", in: screen)
        }
        .frame(maxWidth: 420)
    }

    private var typing: some View {
        HStack(alignment: .bottom, spacing: 12) {
            Button("Talk", systemImage: "mic.fill") {
                endTyping()
                phone.press()
            }
            .round()
            HStack(alignment: .bottom) {
                TextField("Tell your Mac what to do", text: $draft, axis: .vertical)
                    .lineLimit(1 ... 5)
                    .focused($isFocused)
                    .submitLabel(.send)
                    .padding(.vertical, 13)
                Button(action: send) { Label("Send", systemImage: "arrow.up").roomy() }
                    .font(.body.bold())
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .disabled(draft.isBlank)
                    .padding(.vertical, 6)
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
            .glassEffectID("type", in: glass)
        }
        .frame(maxWidth: 640)
        .onChange(of: draft) { old, new in if let text = sentByReturn(old, new) { draft = text; send() } }
        .onChange(of: isFocused) { if !isFocused && draft.isBlank { endTyping() } }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        if text.isEmpty { return }
        phone.type(text)
        endTyping()
    }

    private func endTyping() {
        isFocused = false
        withAnimation(.smooth) { isTyping = false }
    }
}

private extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

private extension Label {
    /// For a small round button inside glass: touches next to it count too, as Apple asks for 44 points.
    func roomy() -> some View { labelStyle(.iconOnly).frame(minWidth: 22, minHeight: 22).contentShape(.rect.inset(by: -11)) }
}

private extension Button {
    func round() -> some View {
        labelStyle(.iconOnly).font(.title3).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.extraLarge)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityShowsLargeContentViewer()   // like the buttons in a toolbar
    }
}

/// A question that waits for a yes, or else what is going on and a way to stop it.
struct Status: View {
    @Environment(Phone.self) private var phone
    /// The question that has been there for a moment.
    @State private var seen: String?

    var body: some View {
        let ui = phone.ui
        if let confirm = ui.state?.confirm, !ui.isListening {
            let question = Text(Narrator.question(confirm, ui.state?.lang ?? .en)).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 16) {
                ViewThatFits(in: .vertical) {   // it can be a whole letter
                    question.fixedSize(horizontal: false, vertical: true)
                    ScrollView { question }
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
                if let left = confirm.secondsLeft {
                    Text("Goes ahead by itself in \(left) s, unless you say no.").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button { phone.decide(confirm, false) } label: { Text("No").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                    // Not at once, or a finger on its way to something else would approve what nobody has read.
                    Button { phone.decide(confirm, true) } label: { Text("Yes").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).disabled(seen != confirm.id)
                }
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
            .padding(20)
            .frame(maxWidth: 480)
            .glassEffect(in: .rect(cornerRadius: 32))
            .task(id: confirm.id) {
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { seen = confirm.id }
            }
        } else if !ui.isReady {
            HStack(spacing: 10) {
                if let symbol = ui.symbol { Image(systemName: symbol).symbolEffect(.variableColor.iterative, isActive: ui.isHearing).foregroundStyle(.tint) } else { ProgressView() }
                Text(ui.status).font(.callout.weight(.medium)).lineLimit(2)
                if ui.canStop {
                    Button { phone.stop() } label: { Label("Stop Everything", systemImage: "stop.fill").roomy() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, ui.canStop ? 6 : 18)
            .frame(minHeight: 48)
            .glassEffect(in: .capsule)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }
}

/// Hold it, talk and let go; or tap it, talk, and it notices the end by itself.
struct TalkButton: View {
    var size: CGFloat

    @Environment(Phone.self) private var phone
    @Environment(\.accessibilityReduceMotion) private var isStill
    @State private var hasStarted = false
    @State private var downSince: TimeInterval?
    private static let hold: TimeInterval = 0.35

    var body: some View {
        let isListening = phone.ui.isListening || phone.ui.inConversation
        Image(systemName: phone.ui.handsFree ? "waveform" : isListening ? "arrow.up" : "mic.fill")
            .contentTransition(.symbolEffect(.replace))
            .font(.system(size: size * 0.38, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .glassEffect(.regular.tint(phone.ui.handsFree && !isListening ? .gray : .coral).interactive(), in: .circle)
            .background { Circle().fill(.coral.opacity(isListening ? 0.3 : 0)).scaleEffect(isStill ? 1.15 : 1.08 + phone.level * 0.4).animation(.smooth(duration: 0.15), value: phone.level) }
            .contentShape(.circle)
            .gesture(Touch(down: down, up: up))
            .accessibilityElement()
            .accessibilityLabel(phone.ui.handsFree ? "Turn Off Hands-Free" : isListening ? "Finish Talking" : "Talk")
            .accessibilityAddTraits(isListening ? .isButton : [.isButton, .startsMediaSession])   // so VoiceOver doesn't talk into the recording
            .accessibilityAction { phone.press() }
    }

    private func down(_ time: TimeInterval) {
        downSince = time
        hasStarted = phone.touch()
    }

    private func up(_ time: TimeInterval) {
        guard let since = downSince else { return }
        downSince = nil
        phone.letGo(hasStarted: hasStarted, wasHeld: time - since >= Self.hold)
    }
}

/// Tells at once when a finger goes down or up. SwiftUI's own gestures notice it a tenth of a second later, and miss a tap while the app is busy.
private struct Touch: UIGestureRecognizerRepresentable {
    var down: (TimeInterval) -> Void
    var up: (TimeInterval) -> Void

    func makeUIGestureRecognizer(context _: Context) -> Recognizer { Recognizer() }

    func updateUIGestureRecognizer(_ touch: Recognizer, context _: Context) {
        touch.down = down
        touch.up = up
    }

    final class Recognizer: UIGestureRecognizer {
        var down: (TimeInterval) -> Void = { _ in }
        var up: (TimeInterval) -> Void = { _ in }

        override func touchesBegan(_: Set<UITouch>, with event: UIEvent) {
            if state != .possible { return }   // a second finger
            state = .began
            down(event.timestamp)
        }

        override func touchesEnded(_: Set<UITouch>, with event: UIEvent) {
            state = .ended
            up(event.timestamp)
        }

        override func touchesCancelled(_: Set<UITouch>, with event: UIEvent) {   // such as by a call that comes in
            state = .cancelled
            up(event.timestamp)
        }
    }
}
