import SwiftUI

/// A miniature desktop. The sample uses only local drawing, never a screen capture.
private struct DesktopBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    var cool = false

    var body: some View {
        let tones = cool
            ? ["#BDEBFF", "#7FDAD0", "#3492DC", "#1C4FC3", "#372394"]
            : ["#FFD99F", "#FF8A61", "#EF5073", "#A546BD", "#5145C7"]
        let colors = tones.compactMap { Color(hex: $0) }
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            ForEach(0..<3) { i in
                Ribbon(index: i)
                    .fill(LinearGradient(colors: [colors[i], colors[i + 2], colors[4]], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: colors[4].opacity(0.26), radius: 7, y: -4)
            }
        }
        .brightness(scheme == .dark ? -0.18 : 0)
        .clipShape(.rect(cornerRadius: 12))
    }

    private struct Ribbon: Shape {
        let index: Int
        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height, offset = CGFloat(index) * 0.23
            var path = Path()
            path.move(to: CGPoint(x: 0, y: h * (0.44 + offset)))
            path.addCurve(to: CGPoint(x: w, y: h * (-0.16 + offset)),
                          control1: CGPoint(x: w * 0.46, y: h * (1.18 + offset)),
                          control2: CGPoint(x: w * 0.48, y: h * (-0.08 + offset)))
            path.addLine(to: CGPoint(x: w, y: h))
            path.addLine(to: CGPoint(x: 0, y: h))
            path.closeSubpath()
            return path
        }
    }
}

struct SettingsIntro<Art: View>: View {
    let heading: String
    let explanation: String
    @ViewBuilder let art: () -> Art

    var body: some View {
        HStack(spacing: 16) {
            art().frame(width: 154, height: 80)
            VStack(alignment: .leading, spacing: 5) {
                Text(heading).font(.title3.weight(.semibold))
                Text(explanation).foregroundStyle(.secondary).lineSpacing(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct ShortcutPreview: View {
    let shortcut: ShortcutPreset
    var body: some View {
        SettingsIntro(heading: AppName.current, explanation: tr("Press the shortcut in any app to open the bar. Type a request or use the microphone.")) {
            ZStack {
                DesktopBackdrop()
                VStack(spacing: 7) {
                    HStack(spacing: 4) {
                        ForEach(Array(shortcut.rawValue.dropLast("Space".count)), id: \.self) { key in
                            keycap(String(key), width: 22)
                        }
                        keycap("Space", width: 56)
                    }
                    HStack(spacing: 7) {
                        LogoMark(size: 17)
                        Capsule().fill(.secondary.opacity(0.25)).frame(width: 48, height: 4)
                        Image(systemName: "mic.fill").font(.caption)
                    }
                    .padding(.horizontal, 9).frame(height: 25)
                    .background(.regularMaterial, in: Capsule())
                }
                .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
            }
            .accessibilityLabel(Text(shortcut.rawValue))
        }
    }

    private func keycap(_ label: String, width: CGFloat) -> some View {
        Text(verbatim: label).font(.system(size: 11, weight: .medium)).foregroundStyle(.black)
            .frame(width: width, height: 21)
            .background(.white, in: .rect(cornerRadius: 5))
            .shadow(color: .black.opacity(0.32), radius: 0, y: 2)
    }
}

struct SpeechPreview: View {
    @EnvironmentObject var settings: AppSettings
    var body: some View {
        let name = settings.wakeName.isEmpty ? WakeName.standard : settings.wakeName
        SettingsIntro(heading: settings.wakeByName ? tr("Say “Hi \(name)”") : tr("Talk from the bar"),
                      explanation: settings.wakeByName ? tr("The microphone listens for your greeting. Say “bye” to close the bar.") : tr("Click the microphone to speak. Turn on name listening to start hands-free.")) {
            ZStack {
                DesktopBackdrop()
                HStack(spacing: 3) {
                    ForEach(Array([6, 12, 18, 11, 26, 39, 16, 22, 32, 46, 26, 13, 21, 34, 17, 9, 16, 7].enumerated()), id: \.offset) { _, height in
                        Capsule().fill(.white).frame(width: 3, height: CGFloat(height))
                    }
                }.shadow(color: .black.opacity(0.15), radius: 2)
            }.accessibilityHidden(true)
        }
    }
}

struct PhonePreview: View {
    let enabled: Bool, ready: Bool, paired: Bool
    var body: some View {
        SettingsIntro(heading: !enabled ? tr("Control your Mac remotely") : !ready ? tr("Waiting for a connection") : paired ? tr("Ready for remote requests") : tr("Pair your phone"),
                      explanation: !enabled ? tr("Use your phone to send requests, see the screen and scroll on your Mac.") :
                        !ready ? tr("Check the connection below before sending a request from your phone.") :
                        paired ? tr("Send requests and view your screen from a paired phone. For Face ID, tap the Face ID icon in the iPhone app.") :
                        tr("Show a code below, then scan it in the phone app. Only pair devices you trust.")) {
            ZStack {
                DesktopBackdrop(cool: true)
                HStack(spacing: 6) {
                    Image(systemName: "iphone").font(.system(size: 35, weight: .medium))
                    HStack(spacing: 3) {
                        Circle().frame(width: 3, height: 3)
                        Image(systemName: enabled && ready ? "arrow.left.arrow.right" : "link.badge.plus").font(.caption.bold())
                        Circle().frame(width: 3, height: 3)
                    }
                    Image(systemName: "laptopcomputer").font(.system(size: 33))
                }
                .foregroundStyle(.white).shadow(color: .black.opacity(0.24), radius: 2, y: 1)
            }.accessibilityHidden(true)
        }
    }
}

/// Isolated playback: the cursor belongs to this view. No input is posted to the Mac.
struct ControlPreview: View {
    let speed: ActionSpeed, glide: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var run = 0
    @State private var step = 0

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Capsule().fill(.quaternary).frame(width: 82, height: 2)
                ForEach(0..<3) { i in
                    Circle().fill(i < step ? Color.accentColor : Color.secondary.opacity(0.35))
                        .frame(width: 10, height: 10).offset(x: CGFloat(i - 1) * 41)
                }
                Image(systemName: "cursorarrow").font(.system(size: 15, weight: .bold))
                    .offset(x: CGFloat(max(step, 1) - 2) * 41 + 5, y: 9)
            }.frame(width: 110, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Pause after actions").font(.headline)
                Text("Usually \(Int((speed.settleDelay * 1000).rounded())) ms before checking the screen. Choose a longer pause if an app needs time to update.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { run += 1 } label: { Label("Preview", systemImage: "play.fill") }
                .help("Play a sample here without moving your mouse.")
        }
        .task(id: run) {
            step = 0
            guard run > 0 else { return }
            do {
                for i in 1...3 {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: glide)) { step = i }
                    try await Task.sleep(for: .seconds(glide + speed.settleDelay))
                }
                try await Task.sleep(for: .milliseconds(450))
                step = 0
            } catch { return }
        }
    }
}

struct ReplyPreviewDesktop: View {
    var body: some View {
        VStack(spacing: 9) {
            ReplyCard(text: tr("Calendar is open. Your next meeting is at 3 PM."), size: 13, width: 275)
                .background(.regularMaterial, in: .rect(cornerRadius: 14))
            HStack(spacing: 10) {
                LogoMark(size: 22)
                Text("Open Calendar").foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "mic.fill")
            }
            .padding(.horizontal, 13).frame(width: 275, height: 39)
            .background(.regularMaterial, in: Capsule())
        }
        .frame(maxWidth: .infinity, minHeight: 156)
        .background(DesktopBackdrop())
        .padding(.vertical, 3)
        .accessibilityLabel("Sample reply")
    }
}

struct QuietSchedule: View {
    let hours: QuietHours
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(0..<48, id: \.self) { index in
                    GeometryReader { area in
                        let start = index * 30
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.quaternary)
                            ForEach(Array(hours.portions(in: start..<(start + 30)).enumerated()), id: \.offset) { _, part in
                                Rectangle().fill(.indigo)
                                    .frame(width: area.size.width * CGFloat(part.count) / 30)
                                    .offset(x: area.size.width * CGFloat(part.lowerBound - start) / 30)
                            }
                        }
                    }
                }
            }
            .frame(height: 18).clipShape(.rect(cornerRadius: 4))
            HStack {
                ForEach(0...4, id: \.self) { i in
                    if i > 0 { Spacer() }
                    Text(verbatim: String(format: "%02d:00", i * 6))
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.accessibilityHidden(true)
    }
}

extension QuietHours {
    func portions(in interval: Range<Int>) -> [Range<Int>] {
        let spans = from <= to ? [from..<to] : [0..<to, from..<1440]
        return spans.map { $0.clamped(to: interval) }.filter { !$0.isEmpty }
    }
}

struct SettingsNote: View {
    let pane: SettingsPane
    let explanation: LocalizedStringKey

    init(_ pane: SettingsPane, _ explanation: LocalizedStringKey) {
        self.pane = pane
        self.explanation = explanation
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: pane.item.icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(pane.item.color)
                .frame(width: 38, height: 38)
                .background(pane.item.color.opacity(0.12), in: .circle)
                .accessibilityHidden(true)
            Text(explanation).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
    }
}

/// Both swatches stay independently editable after choosing a starting point.
struct ReplyStyles: View {
    @EnvironmentObject private var settings: AppSettings
    private struct Style: Identifiable {
        let id: String
        let background: String
        let text: String
    }
    private static let styles = [
        Style(id: "Glass", background: "", text: ""),
        Style(id: "Light", background: "white", text: "black"),
        Style(id: "Dark", background: "black", text: "white"),
        Style(id: "Contrast", background: "black", text: "yellow")
    ]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Self.styles) { style in
                let selected = settings.replyBackgroundHex == style.background && settings.replyTextHex == style.text
                Button {
                    settings.replyBackgroundHex = style.background
                    settings.replyTextHex = style.text
                } label: {
                    VStack(spacing: 7) {
                        Text(verbatim: "Aa")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Color(hex: style.text) ?? .primary)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background {
                                if let color = Color(hex: style.background) {
                                    color
                                } else {
                                    DesktopBackdrop().overlay(.thinMaterial)
                                }
                            }
                            .clipShape(.rect(cornerRadius: 9))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(selected ? Color.accentColor : .gray.opacity(0.3), lineWidth: selected ? 2 : 1)
                            }
                            .overlay(alignment: .topTrailing) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                                        .padding(4)
                                }
                            }
                        Text(Interface.text(style.id)).font(.callout)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Interface.text(style.id))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}
