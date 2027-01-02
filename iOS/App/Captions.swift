import SwiftUI

/// What is being read aloud, and the sentences of it that have begun.
nonisolated struct Saying: Equatable {
    var text: String
    var speech: String?
    var begun: [String] = []

    /// After a break the Mac repeats the words of the sentence being said.
    mutating func begin(_ sentence: String) { if begun.last != sentence { begun.append(sentence) } }
}

/// What Aurafall says, to read along, and the sentence that is being said.
nonisolated struct Caption: Equatable {
    var text: String
    var now: Range<String.Index>?

    /// Each sentence is looked for behind the one before, as the same words can come twice.
    static func said(_ text: String, _ begun: [String]) -> Range<String.Index>? {
        var end = text.startIndex, last: Range<String.Index>?
        for sentence in begun {
            last = text.range(of: sentence, range: end..<text.endIndex)
            end = last?.upperBound ?? end
        }
        return last
    }

    /// How long it stays after it was heard, or for somebody who has to read it.
    static func lingers(_ text: String, heard: Bool) -> Duration {
        let words = text.split(whereSeparator: \.isWhitespace).count { $0.unicodeScalars.contains { $0.properties.numericType != nil || $0.properties.isAlphabetic && !$0.properties.isIdeographic } }
            + text.unicodeScalars.count(where: \.properties.isIdeographic) / 2
        return .milliseconds(heard ? min(3_000 + words * 80, 10_000) : min(3_500 + words * 330, 60_000))
    }
}

nonisolated extension Ui {
    /// Nil while something waits for a yes, which is shown by itself.
    var caption: Caption? {
        if state?.confirm != nil { return nil }
        let reply = state?.question ?? state?.reply
        let isOther = saying.map { $0.text != reply && ($0.speech == nil || $0.speech != state?.speech) } ?? false   // e.g. an alert
        guard let text = isOther ? saying?.text : reply, !text.isEmpty else { return nil }
        return Caption(text: text, now: saying.flatMap { Caption.said(text, $0.begun) })
    }
}

/// How far a press scrolls the Mac, or how large the captions are.
nonisolated enum LiveSize: String, CaseIterable {
    case small, medium, large

    var pixels: Int { switch self { case .small: 120; case .medium: 250; case .large: 500 } }
    var font: Font { switch self { case .small: .subheadline; case .medium: .body; case .large: .title2 } }
    var name: LocalizedStringKey { switch self { case .small: "Small"; case .medium: "Medium"; case .large: "Large" } }
}

/// The preview and the live captions use the same text and background.
nonisolated enum CaptionStyle: String, CaseIterable {
    case glass, light, dark, contrast

    var title: LocalizedStringKey {
        switch self {
        case .glass: "Glass"
        case .light: "Light"
        case .dark: "Dark"
        case .contrast: "Contrast"
        }
    }

    var ink: Color {
        switch self {
        case .glass: .primary
        case .light: .black
        case .dark: .white
        case .contrast: .yellow
        }
    }

    var surface: AnyShapeStyle {
        switch self {
        case .glass: AnyShapeStyle(.regularMaterial)
        case .light: AnyShapeStyle(Color.white.opacity(0.94))
        case .dark: AnyShapeStyle(Color.black.opacity(0.75))
        case .contrast: AnyShapeStyle(Color.black)
        }
    }
}

/// The caption under the Mac's screen. It goes away by itself, and a tap shows all of it.
struct Captions: View {
    let ui: Ui

    @Environment(\.verticalSizeClass) private var height
    @AppStorage("captionSize") private var size = LiveSize.medium
    @AppStorage("captionStyle") private var style = CaptionStyle.dark
    @State private var heard: String?
    @State private var over: String?
    @State private var open: String?

    private struct Moment: Equatable { var text: String?, isSaid: Bool, stays: Bool }

    var body: some View {
        let caption = ui.caption, isOpen = open.map { caption?.text.hasPrefix($0) == true } ?? false   // it can still grow
        let now = Moment(text: caption?.text, isSaid: ui.saying != nil, stays: isOpen || ui.state?.question != nil)
        ZStack {
            if let caption, caption.text != over {
                Group { if isOpen { whole(caption) } else { short(caption) } }
                    .font(size.font)
                    .foregroundStyle(style.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(style.surface, in: .rect(cornerRadius: 16))
                    .contentShape(.rect)
                    .onTapGesture { open = isOpen ? nil : caption.text }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(caption.text)
                    .accessibilityAddTraits(.isButton)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: 640)
        .task(id: now) { await settle(now) }
    }

    private func whole(_ caption: Caption) -> some View {
        let all = Text(marked(caption, from: caption.text.startIndex))
        return ViewThatFits(in: .vertical) {
            all.fixedSize(horizontal: false, vertical: true)
            ScrollView { all }
        }
        .frame(maxHeight: height == .compact ? 160 : 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Begins with the sentence that is being said. Two hidden texts keep room for it and for a little of what comes next.
    private func short(_ caption: Caption) -> some View {
        let start = caption.now?.lowerBound ?? caption.text.startIndex, isLow = height == .compact
        return ZStack {
            Text(caption.now.map { caption.text[$0] } ?? "").lineLimit(isLow ? 3 : 6)
            Text(caption.text[start...]).lineLimit(isLow ? 2 : 3)
        }
        .hidden()
        .overlay(alignment: .topLeading) { Text(marked(caption, from: start)) }
    }

    private func marked(_ caption: Caption, from start: String.Index) -> AttributedString {
        guard let now = caption.now else { return AttributedString(caption.text[start...]) }
        var before = AttributedString(caption.text[start..<now.lowerBound]), after = AttributedString(caption.text[now.upperBound...])
        before.foregroundColor = style.ink.opacity(style == .contrast ? 0.9 : 0.7)
        after.foregroundColor = style.ink.opacity(style == .contrast ? 0.9 : 0.7)
        return before + AttributedString(caption.text[now]) + after
    }

    private func settle(_ now: Moment) async {
        guard let text = now.text else { return (heard, over, open) = (nil, nil, nil) }
        if now.isSaid {
            heard = text
            if over == text { over = nil }
        }
        if now.isSaid || now.stays { return }
        do { try await Task.sleep(for: Caption.lingers(text, heard: heard == text)) } catch { return }
        withAnimation(.easeOut(duration: 0.9)) { over = text }
    }
}
