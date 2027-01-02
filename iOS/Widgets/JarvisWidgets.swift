import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct JarvisWidgets: WidgetBundle {
    var body: some Widget {
        TalkControl()
        HandsFreeControl()
        TalkLiveActivity()
    }
}

struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "talk") {
            ControlWidgetButton(action: TalkIntent()) { Label("Talk", systemImage: "mic.fill").controlWidgetActionHint("Talk to Mac") }.tint(.coral)
        }
        .displayName("Talk")
        .description("Tell your Mac what to do, and hear the reply.")
    }
}

struct HandsFreeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "jarvis.handsFree") {
            ControlWidgetButton(action: HandsFreeIntent()) { Label("Hands-Free", systemImage: "waveform.circle.fill") }.tint(.coral)
        }
        .displayName("Start Hands-Free")
        .description("Keep listening for “Hey Jarvis” while you use other apps.")
    }
}

struct TalkLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TalkActivity.self) { context in
            HStack(spacing: 12) {
                Mark().frame(width: 34, height: 34)
                Status(context: context)
                if !context.isStale { Actions(state: context.state) }
            }
            .padding(14)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark().frame(width: 32, height: 32).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.center) { Status(context: context) }
                DynamicIslandExpandedRegion(.bottom) {
                    if !context.isStale { Actions(state: context.state).padding(.top, 5) }
                }
            } compactLeading: { Mark().padding(2) } compactTrailing: { Symbol(context: context) } minimal: { Symbol(context: context) }
                .keylineTint(.coral)
        }
    }
}

private struct Status: View {
    let context: ActivityViewContext<TalkActivity>
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Jarvis").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if context.isStale { Text("Open Jarvis to reconnect") }
            else { Text(verbatim: context.state.status) }
        }
        .font(.headline).lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Mark: View {
    var body: some View { Image(.mark).resizable().scaledToFit().foregroundStyle(.coral).accessibilityHidden(true) }
}

private struct Symbol: View {
    var context: ActivityViewContext<TalkActivity>
    private var icon: String {
        if context.isStale { return "exclamationmark.circle" }
        switch context.state.step {
        case .paused: return "mic.slash"
        case .reconnecting: return "arrow.triangle.2.circlepath"
        case .standby: return "ear"
        case .conversation, .listening: return "waveform"
        case .working: return "ellipsis"
        case .speaking: return "speaker.wave.2.fill"
        case .asking: return "questionmark.bubble.fill"
        case .approval: return "lock.fill"
        }
    }
    var body: some View {
        Image(systemName: icon).foregroundStyle(.coral)
            .accessibilityLabel(context.isStale ? String(localized: "Open Jarvis to reconnect") : context.state.status)
    }
}

private struct Actions: View {
    let state: TalkActivity.ContentState
    var body: some View {
        HStack(spacing: 8) {
            switch state.step {
            case .standby: Button("Talk", systemImage: "mic.fill", intent: TalkIntent()).tint(.coral)
            case .conversation, .listening: Button("Done", intent: FinishTalkIntent()).tint(.coral)
            case .paused: Button("Cancel Automatic Resume", systemImage: "mic.slash.fill", intent: EndHandsFreeIntent()).labelStyle(.iconOnly)
            case .speaking: Button("Talk", intent: TalkIntent()).tint(.coral)
            case .working, .reconnecting: Button("Stop", intent: StopIntent()).tint(.coral)
            case .asking: Button("Answer", systemImage: "mic.fill", intent: TalkIntent()).tint(.coral)
            case .approval: Link("Open", destination: URL(string: "jarvis://talk")!)
            }
            if [.asking, .speaking, .listening, .approval].contains(state.step) {
                Button("Stop Jarvis", systemImage: "stop.fill", intent: StopIntent()).labelStyle(.iconOnly).tint(.coral)
            }
            if state.canEndHandsFree && state.step != .paused {
                Button("Mic Off", intent: EndHandsFreeIntent()).accessibilityLabel("Turn Off Hands-Free")
            }
        }
        .buttonStyle(.bordered).lineLimit(1).minimumScaleFactor(0.8)
    }
}
