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

/// What the phone listens to, waits for or says, with the one button that makes sense then.
struct TalkLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TalkActivity.self) { context in
            HStack(spacing: 14) {
                Mark().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.shown).font(.headline)
                    if context.state.step == .listening { Text("Pause when you’re done").font(.subheadline.weight(.medium)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                if !context.isStale { StepButton(step: context.state.step) }
            }
            .padding(14)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark().frame(width: 36, height: 36).padding([.leading, .top], 6) }   // level with the text, which starts below the camera
                DynamicIslandExpandedRegion(.center) { Text(context.shown).font(.headline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
                DynamicIslandExpandedRegion(.trailing) { if !context.isStale { StepButton(step: context.state.step).fixedSize().padding(.top, 6) } }
                DynamicIslandExpandedRegion(.bottom) {
                    if !context.isStale && context.state.step != .working {
                        Button("Stop Jarvis", systemImage: "stop.fill", intent: StopIntent()).tint(.coral)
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

private struct StepSymbol: View {
    var step: TalkActivity.ContentState.Step

    var body: some View {
        switch step {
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
        case .standby: Button("Talk", intent: TalkIntent())
        case .conversation: Button("Done", intent: TalkIntent()).tint(.coral)
        case .listening: Button("Done", intent: TalkIntent()).tint(.coral)
        case .working: Button("Stop", intent: StopIntent()).tint(.coral)
        case .asking: Button("Answer", systemImage: "mic.fill", intent: TalkIntent()).tint(.coral)
        }
    }
}
