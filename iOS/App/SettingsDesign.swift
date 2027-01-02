import SwiftUI

/// Mac pages are supplied at runtime. A newer Mac can add pages without an iPhone release.
enum PhonePane: String, CaseIterable, Identifiable {
    case screen, speech, face
    var id: Self { self }

    var title: String {
        switch self {
        case .screen: String(localized: "Live Screen")
        case .speech: String(localized: "Speech and Alerts")
        case .face: String(localized: "Face ID")
        }
    }

    var icon: (String, Color) {
        switch self {
        case .screen: ("macbook", .indigo)
        case .speech: ("waveform", .orange)
        case .face: ("faceid", .green)
        }
    }

    func matches(_ query: String) -> Bool {
        let terms = switch self {
        case .screen: "live screen view captions caption size style contrast light dark glass scroll distance text appearance 实时画面 字幕大小 字幕样式 滚动距离 外观"
        case .speech: "speech hands-free dynamic island live activities control center 灵动岛 免提 实时活动 spoken language automatic english chinese mandarin app microphone completion alerts notifications 应用语言 英语 中文 语音 完成提醒 通知"
        case .face: "face id faceid unlock mac biometric 面容 解锁"
        }
        return settingsMatch(query, in: [title, terms, "This iPhone 本机"])
    }
}

private func settingsMatch(_ query: String, in words: [String]) -> Bool {
    let index = words.joined(separator: " ")
    return query.split(whereSeparator: \.isWhitespace).allSatisfy { index.localizedStandardContains(String($0)) }
}

extension ControlPage {
    var icon: (String, Color) {
        switch id {
        case "general": ("gearshape.fill", .gray)
        case "voice": ("waveform", .orange)
        case "alerts": ("bell.fill", .red)
        case "tasks": ("calendar", .red)
        case "routines": ("brain", .pink)
        case "teach": ("graduationcap.fill", .blue)
        case "awake": ("cup.and.saucer.fill", .orange)
        case "usage": ("chart.bar.fill", .teal)
        case "safety": ("checkmark.shield.fill", .blue)
        default: ("slider.horizontal.3", .gray)
        }
    }

    func matches(_ query: String) -> Bool {
        let terms = switch id {
        case "general": "model action speed mouse cursor pause AI 模型 操作速度 鼠标速度 停顿"
        case "voice": "speech voice wake name listening microphone 语音 唤醒名字 麦克风"
        case "alerts": "notifications quiet hours schedule 通知 安静时段"
        case "tasks": "tasks shortcuts schedule automation 任务 快捷 定时"
        case "routines": "routines memory 记忆 流程"
        case "teach": "teach rules instructions 教学 规则 指令"
        case "awake": "stay awake sleep battery lid 睡眠 电池 合盖"
        case "usage": "usage cost tokens 用量 费用"
        case "safety": "safety security confirmations approval 安全 确认 批准"
        default: ""
        }
        var words = [title, terms, "Mac", id]
        for section in sections {
            if let title = section.title { words.append(title) }
            for row in section.rows where row.key != nil {
                if let title = row.title { words.append(title) }
                if let key = row.key { words.append(key) }
            }
        }
        return settingsMatch(query, in: words)
    }
}

struct SettingsTile: View {
    let icon: (String, Color)
    var body: some View {
        Image(systemName: icon.0)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(icon.1.gradient, in: .rect(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

/// A local illustration in the same palette as the Mac. No screenshot request is made.
private struct SettingsWallpaper: View {
    var cool = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let tones: [Color] = cool
            ? [Color(red: 0.71, green: 0.93, blue: 1), .mint, .cyan, .blue, .indigo]
            : [Color(red: 1, green: 0.84, blue: 0.62), .orange, .pink, .purple, .indigo]
        ZStack {
            LinearGradient(colors: tones, startPoint: .topLeading, endPoint: .bottomTrailing)
            ForEach(0..<3) { i in
                Ribbon(index: i)
                    .fill(LinearGradient(colors: [tones[i], tones[i + 2], tones[4]], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: .indigo.opacity(0.25), radius: 5, y: -3)
            }
        }
        .brightness(scheme == .dark ? -0.18 : 0)
        .clipShape(.rect(cornerRadius: 14))
        .accessibilityHidden(true)
    }

    nonisolated private struct Ribbon: Shape {
        let index: Int
        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height, offset = CGFloat(index) * 0.23
            var p = Path()
            p.move(to: CGPoint(x: 0, y: h * (0.44 + offset)))
            p.addCurve(to: CGPoint(x: w, y: h * (-0.16 + offset)),
                       control1: CGPoint(x: w * 0.46, y: h * (1.18 + offset)),
                       control2: CGPoint(x: w * 0.48, y: h * (-0.08 + offset)))
            p.addLine(to: CGPoint(x: w, y: h))
            p.addLine(to: CGPoint(x: 0, y: h))
            p.closeSubpath()
            return p
        }
    }
}

struct PairedMacSummary: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let connected = phone.ui.isConnected
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            HStack(spacing: 5) {
                Image(systemName: "iphone").font(.title2)
                Image(systemName: connected ? "arrow.left.arrow.right" : "ellipsis").font(.caption2.bold())
                Image(systemName: "laptopcomputer").font(.title2)
            }
            .foregroundStyle(.white)
            .shadow(color: .indigo.opacity(0.35), radius: 2, y: 1)
            .frame(width: 108, height: 70)
            .background(SettingsWallpaper(cool: true))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(phone.ui.macName ?? "Mac").font(.headline)
                HStack(spacing: 6) {
                    Circle().fill(connected ? Color.green : .orange).frame(width: 8, height: 8)
                    Text(connected ? "Connected" : "Not Connected").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct PhonePreferences: View {
    let pane: PhonePane
    let controls: Controls
    let close: DismissAction
    @Environment(Phone.self) private var phone
    @AppStorage("scrollDistance") private var distance = LiveSize.medium
    @AppStorage("captionStyle") private var style = CaptionStyle.dark
    @AppStorage("captionSize") private var caption = LiveSize.medium

    var body: some View {
        Form {
            Notices(controls: controls, close: close, local: true)
            switch pane {
            case .screen:
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.up.and.down").font(.title2.bold())
                            .frame(height: 38)
                            .scaleEffect(y: distance == .small ? 0.7 : distance == .large ? 1.4 : 1)
                            .accessibilityHidden(true)
                        Text("Calendar is open.").font(caption.font).foregroundStyle(style.ink)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(style.surface, in: .rect(cornerRadius: 16))
                    }
                    .foregroundStyle(.white).padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                    .background(SettingsWallpaper())
                } header: { Text("Preview") }
                Section("Caption Style") { CaptionChoices(selection: $style) }
                Section {
                    sizePicker("Caption Size", $caption)
                    sizePicker("Scroll Distance", $distance)
                } footer: { Text("Change how large captions look and how far your Mac scrolls with each tap in Live Screen.") }
            case .speech:
                Section {
                    HStack {
                        Image(.mark).resizable().scaledToFit().frame(width: 24, height: 24)
                        Text("Jarvis").font(.headline).foregroundStyle(.white)
                        Spacer()
                        Image(systemName: "ear")
                    }
                    .foregroundStyle(.coral).padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.black, in: Capsule()).frame(maxWidth: 240)
                    .padding(.vertical, 14).frame(maxWidth: .infinity)
                    .background(SettingsWallpaper()).accessibilityHidden(true)
                    Text("Tap the waveform in Jarvis and choose Start Listening. Switch apps and say “Hey Jarvis”. Hold the Dynamic Island for controls.")
                    Link(destination: URL(string: UIApplication.openSettingsURLString)!) {
                        Label("Live Activities in Settings", systemImage: "gear")
                    }
                } header: { Text("Dynamic Island") }
                footer: { Text("Add Start Hands-Free to Control Center to start again without opening Jarvis.") }
                Section {
                    Picker("Spoken Language", selection: Binding(get: { phone.requestLanguage }, set: { choice in
                        phone.automatic = choice == .auto
                        if choice != .auto { phone.language = choice }
                    })) {
                        if phone.ui.state?.auto == true { Text("Automatic").tag(Lang.auto) }
                        Text("English").tag(Lang.en)
                        Text("Chinese").tag(Lang.zh)
                    }
                    Link(destination: URL(string: UIApplication.openSettingsURLString)!) {
                        Label("App Language", systemImage: "globe")
                    }
                } footer: { Text("Choose the language you speak to Jarvis. Change the app’s display language in iPhone Settings.") }
                Section {
                    Button("Enable Completion Alerts", systemImage: "bell") { close(); phone.enableNotifications() }
                } footer: { Text("Get a notification on this iPhone when a task finishes. Alerts can show the full reply.") }
            case .face:
                Section {
                    Image(systemName: "faceid").font(.system(size: 56, weight: .medium))
                        .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 116)
                        .background(SettingsWallpaper(cool: true)).accessibilityHidden(true)
                    Text("Unlock your paired Mac with Face ID on this iPhone. Your Mac must be reachable.")
                    FaceUnlockButton().labelStyle(.titleAndIcon)
                } footer: {
                    Text("First, set up voice unlock in My voice on the Mac. With the Mac unlocked, tap the button above. In Mac Settings → Phone, approve only if both codes match.")
                }
            }
        }
        .navigationTitle(pane.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sizePicker(_ title: LocalizedStringKey, _ binding: Binding<LiveSize>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
            Picker(title, selection: binding) {
                ForEach(LiveSize.allCases, id: \.self) { Text($0.name).tag($0) }
            }.pickerStyle(.segmented)
        }.padding(.vertical, 5)
    }
}

/// A page can change while it is visible, including after another device updates the Mac.
struct MacPageGuide: View {
    let page: ControlPage
    let controls: Controls

    private func value(_ key: String) -> ControlValue? {
        for section in page.sections {
            if let row = section.rows.first(where: { $0.key == key }) { return controls.value(of: row) }
        }
        return nil
    }

    var body: some View {
        if page.id == "general", case let .text(mode) = value("actionSpeed"),
           case let .number(speed) = value("mouseSpeed"), let pause = ["Fast": 50, "Balanced": 150, "Deliberate": 600][mode] {
            Section { MouseSample(pause: pause, glide: (1 - min(1, max(0, speed))) * 0.5) }
        } else if page.id == "alerts", value("quietHours") == .flag(true),
                  case let .number(start) = value("quietFrom"), case let .number(end) = value("quietTo"),
                  (0..<1440).contains(start), (0..<1440).contains(end) {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label(page.detail ?? page.title, systemImage: "moon.fill").font(.headline).foregroundStyle(.indigo)
                    QuietStrip(start: start, end: end)
                    Text(start == end ? "Choose different times to schedule quiet hours." : "Alerts wait during the shaded hours.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            }
        } else if let explanation {
            Section {
                HStack(spacing: 14) {
                    if page.id == "voice" {
                        Image(systemName: "waveform").font(.largeTitle)
                            .foregroundStyle(.white).frame(width: 84, height: 62)
                            .background(SettingsWallpaper()).accessibilityHidden(true)
                    } else {
                        SettingsTile(icon: page.icon)
                    }
                    Text(explanation).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 4)
            }
        }
    }

    private var explanation: LocalizedStringKey? {
        switch page.id {
        case "voice": "Choose how your Mac speaks and when it listens for its name."
        case "alerts": "Choose which chats to check and when alerts should wait."
        case "tasks": "Schedule a request or give it a shortcut number to run it later."
        case "routines": "Your Mac can repeat these saved steps without asking the AI each time."
        case "teach": "Add rules for how your assistant should answer and act."
        case "awake": "Keep your Mac somewhere secure. Its screen can stay unlocked during unattended tasks."
        case "usage": "Review this week’s activity. The API cost is an estimate."
        case "safety": "Review who can use your Mac and which actions need approval. Make changes on the Mac."
        default: nil
        }
    }
}

private struct QuietStrip: View {
    let start, end: Double

    var body: some View {
        VStack(spacing: 5) {
            Canvas { context, size in
                let width = size.width / 1440
                let spans = start <= end ? [start..<end] : [0..<end, start..<1440]
                for minute in stride(from: 0, to: 1440, by: 30) {
                    let interval = Double(minute)..<Double(minute + 30)
                    let rect = CGRect(x: interval.lowerBound * width, y: 0, width: width * 30 - 1, height: size.height)
                    context.fill(Path(rect), with: .color(.secondary.opacity(0.2)))
                    for span in spans {
                        let part = span.clamped(to: interval)
                        guard !part.isEmpty else { continue }
                        let segment = CGRect(x: rect.minX + (part.lowerBound - interval.lowerBound) * rect.width / 30,
                                             y: 0, width: (part.upperBound - part.lowerBound) * rect.width / 30, height: size.height)
                        context.fill(Path(segment), with: .color(.indigo))
                    }
                }
            }.frame(height: 22).clipShape(.rect(cornerRadius: 5))
            HStack {
                ForEach(0...4, id: \.self) { i in
                    if i > 0 { Spacer() }
                    Text(verbatim: String(format: "%02d", i * 6))
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.accessibilityHidden(true)
    }
}

private struct MouseSample: View {
    let pause: Int
    let glide: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0
    @State private var run = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ZStack {
                    Capsule().fill(.quaternary).frame(width: 96, height: 2)
                    ForEach(0..<3) { i in
                        Circle().fill(i < step ? Color.accentColor : Color.secondary.opacity(0.35))
                            .frame(width: 10, height: 10).offset(x: CGFloat(i - 1) * 48)
                    }
                    Image(systemName: "cursorarrow").font(.headline)
                        .offset(x: CGFloat(max(step, 1) - 2) * 48 + 6, y: 9)
                }.frame(width: 122, height: 40).accessibilityHidden(true)
                Spacer()
                Button { run += 1 } label: { Label("Preview", systemImage: "play.fill") }
                    .buttonStyle(.bordered)
            }
            Text("Mouse speed changes the glide. Your Mac usually pauses \(pause) ms after an action before checking the screen.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .task(id: run) {
            step = 0
            guard run > 0 else { return }
            do {
                for i in 1...3 {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: glide)) { step = i }
                    try await Task.sleep(for: .seconds(glide + Double(pause) / 1000))
                }
                try await Task.sleep(for: .milliseconds(450))
                step = 0
            } catch { return }
        }
    }
}

private struct CaptionChoices: View {
    @Binding var selection: CaptionStyle
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let count = size >= .xLarge ? 2 : 4
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 12) {
            ForEach(CaptionStyle.allCases, id: \.self) { style in
                let active = selection == style
                Button {
                    selection = style
                } label: {
                    VStack(spacing: 6) {
                        Text(verbatim: "Aa")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(style.ink)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(style.surface)
                            .background { if style == .glass { SettingsWallpaper() } }
                            .clipShape(.rect(cornerRadius: 11))
                            .overlay {
                                RoundedRectangle(cornerRadius: 11)
                                    .strokeBorder(active ? Color.accentColor : .secondary.opacity(0.24), lineWidth: active ? 2 : 1)
                            }
                            .overlay(alignment: .topTrailing) {
                                if active {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 14))
                                        .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                                        .padding(4)
                                }
                            }
                        Text(style.title).font(.caption).foregroundStyle(.primary).minimumScaleFactor(0.85)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(style.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(.vertical, 4)
    }
}
