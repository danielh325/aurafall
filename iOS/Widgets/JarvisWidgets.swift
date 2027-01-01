import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct JarvisWidgets: WidgetBundle {
    var body: some Widget {
        TalkControl()
        StopControl()
        TalkLiveActivity()
    }
}

/// For Control Center, the Lock Screen and the Action button.
struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "talk") {
            ControlWidgetButton(action: TalkIntent()) { Label("Talk", systemImage: "mic.fill").controlWidgetActionHint("Talk to Mac") }.tint(.coral)
        }
        .displayName("Talk")
        .description("Tell your Mac what to do, and hear the reply.")
    }
}

struct StopControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "stop") {
            ControlWidgetButton(action: StopIntent()) { Label("Stop", systemImage: "stop.fill") }.tint(.coral)
        }
        .displayName("Stop Jarvis")
        .description("Stop hands-free listening and the current task on your Mac.")
    }
}

/// The local microphone and the task on the Mac have separate controls.
struct TalkLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TalkActivity.self) { context in
            HStack(spacing: 14) {
                Mark().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.shown).font(.headline)
                    if !context.isStale && context.state.step == .listening { Text("Pause when you’re done").font(.subheadline.weight(.medium)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                if !context.isStale {
                    VStack(spacing: 6) {
                        StepButton(step: context.state.step)
                        if context.state.canEndHandsFree && context.state.step != .paused { MicOff() }
                    }
                }
            }
            .padding(14)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark().frame(width: 36, height: 36).padding([.leading, .top], 6) }   // level with the text, which starts below the camera
                DynamicIslandExpandedRegion(.center) { Text(context.shown).font(.headline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
                DynamicIslandExpandedRegion(.trailing) { if !context.isStale { StepButton(step: context.state.step).fixedSize().padding(.top, 6) } }
                DynamicIslandExpandedRegion(.bottom) {
                    if !context.isStale {
                        HStack {
                            if context.state.canEndHandsFree && context.state.step != .paused { MicOff() }
                            if [.asking, .speaking, .listening].contains(context.state.step) {
                                Button("Stop Jarvis", systemImage: "stop.fill", intent: StopIntent()).tint(.coral)
                            }
                        }
                    }
                }
            } compactLeading: { Mark().padding(2) } compactTrailing: { StepSymbol(step: context.state.step) } minimal: { StepSymbol(step: context.state.step) }
                .keylineTint(.coral)
        }
    }
}

private extension ActivityViewContext<TalkActivity> {
    /// Out of date means that iOS closed the app before the reply came.
    var shown: LocalizedStringKey { isStale ? "Open the app to see the reply" : "\(state.status)" }
}

private struct Mark: View {
    var body: some View { Image(.mark).resizable().scaledToFit().foregroundStyle(.coral).accessibilityHidden(true) }
}

private struct MicOff: View {
    var body: some View {
        Button("Mic Off", systemImage: "mic.slash.fill", intent: EndHandsFreeIntent())
            .accessibilityLabel("Turn Off Hands-Free")
    }
}

private struct StepSymbol: View {
    var step: TalkActivity.ContentState.Step

    var body: some View {
        switch step {
        case .paused: Image(systemName: "mic.slash").accessibilityLabel("Hands-free paused")
        case .reconnecting: Image(systemName: "arrow.triangle.2.circlepath").accessibilityLabel("Reconnecting to Mac")
        case .speaking: Image(systemName: "speaker.wave.2.fill").foregroundStyle(.coral).accessibilityLabel("Speaking")
        case .standby: Image(systemName: "mic").accessibilityLabel("Standby")
        case .conversation: Image(systemName: "waveform").foregroundStyle(.coral).accessibilityLabel("In conversation")
        case .listening: Image(systemName: "waveform").foregroundStyle(.coral).accessibilityLabel("Listening")
        case .working: Image(systemName: "ellipsis").foregroundStyle(.coral).accessibilityLabel("Working")
        case .asking: Image(systemName: "questionmark").foregroundStyle(.coral).accessibilityLabel("Has a question for you")
        }
    }
}

private struct StepButton: View {
    var step: TalkActivity.ContentState.Step

    var body: some View {
        switch step {
        case .paused: Button("Cancel Automatic Resume", systemImage: "mic.slash.fill", intent: EndHandsFreeIntent()).labelStyle(.iconOnly)
        case .reconnecting: Button("Stop", intent: StopIntent()).tint(.coral)
        case .speaking: Button("Talk", intent: TalkIntent()).tint(.coral)
        case .standby: Button("Talk", intent: TalkIntent())
        case .conversation: Button("Done", intent: FinishTalkIntent()).tint(.coral)
        case .listening: Button("Done", intent: FinishTalkIntent()).tint(.coral)
        case .working: Button("Stop", intent: StopIntent()).tint(.coral)
        case .asking: Button("Answer", systemImage: "mic.fill", intent: TalkIntent()).tint(.coral)
        }
    }
}
