import SwiftUI
import UniformTypeIdentifiers

/// Part of General: everything it does without the AI, the one used last first. Collapsed until somebody wants to see it.
struct RoutineSettings: View {
    @ObservedObject var routines = SavedRoutines.shared
    @State private var news: (text: String, isGood: Bool)?

    var body: some View {
        Section {
            RoutineList(routines: routines)
            if !routines.all.isEmpty { Button("Export…", action: export) }
            if let text = news?.text ?? routines.problem.map({ Interface.text($0) }) { Text(verbatim: text).font(.caption).foregroundStyle(news?.isGood == true ? AnyShapeStyle(.green) : AnyShapeStyle(.red)) }
        } header: { Text("Routines") } footer: {
            Hint("What \(AppName.current) has done once, it does again without the AI.",
                 more: "Only when it took one fixed list of steps and nothing risky. A request you have corrected is done by the AI again. Routines are encrypted and stay on this Mac. An exported file isn't encrypted and can have names and messages in it.")
        }
    }

    @MainActor static func resetText(_ count: Int) -> String {
        count == 1 ? tr("This deletes the general notes \(AppName.current) keeps about you, and 1 saved routine. Your recent conversation stays.") : tr("This deletes the general notes \(AppName.current) keeps about you, and \(count) saved routines. Your recent conversation stays.")
    }

    private func export() {
        let panel = NSSavePanel()
        (panel.nameFieldStringValue, panel.allowedContentTypes) = ("\(AppName.current) routines \(Date().formatted(.iso8601.year().month().day())).json", [.json])
        panel.message = tr("This file isn't encrypted. It can have names and messages in it.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try routines.export().write(to: url, options: .atomic)
            news = (tr("Saved as \(url.lastPathComponent)."), true)
        } catch { news = (error.localizedDescription, false) }
    }
}

struct RoutineList: View {
    @ObservedObject var routines: SavedRoutines
    @ObservedObject var relearn = Relearn.shared
    @State var isOpen = false
    @State private var editing: SavedRoutine?
    @State private var relearning: SavedRoutine?
    @State private var forgotten: String?
    @State var search = ""
    @State private var shown = Self.atOnce
    static let atOnce = 10

    /// Those with all of the words that were searched for, wherever they are.
    static func found(_ search: String, in all: [SavedRoutine]) -> [SavedRoutine] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return all }
        return all.filter { saved in
            let text = [saved.phrase, saved.request, saved.summary()].joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            if isOpen {
                if let forgotten { Hint("Forgot “\(forgotten)”. It can be learned again when you next ask for it.") }
                if routines.all.isEmpty { Text("No saved routines yet. \(AppName.current) saves repeatable actions automatically.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                if routines.all.count > Self.atOnce { TextField("Search", text: $search, prompt: Text("An app or some words")).onChange(of: search) { shown = Self.atOnce } }
                let all = Self.found(search, in: routines.all.reversed())
                if all.isEmpty, !routines.all.isEmpty { Text("Nothing found").foregroundStyle(.secondary) }
                ForEach(all.prefix(shown)) { row($0) }
                if all.count > Self.atOnce {
                    HStack {
                        if all.count > shown { Button("Show \(min(Self.atOnce, all.count - shown)) more") { shown += Self.atOnce } }
                        if shown > Self.atOnce { Button("Show less") { shown = Self.atOnce } }
                        Spacer()
                        Text("\(min(shown, all.count)) of \(all.count)").font(.caption).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
        } label: {
            LabeledContent("Saved routines", value: routines.all.count.formatted())
        }
        .onChange(of: isOpen) { (forgotten, shown) = (nil, Self.atOnce) }
        .sheet(item: $editing) { PhraseEditor(saved: $0, routines: routines) }
        .sheet(item: $relearning) { RelearnSheet(saved: $0) }
    }

    private func row(_ saved: SavedRoutine) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(saved.phrase).lineLimit(2)
            Text(saved.summary(limit: 3)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if relearn.running == saved.words { Text("Relearning…").font(.caption).foregroundStyle(Brand.coral) }
            else if let outcome = relearn.outcome, outcome.words == saved.words { Text(Interface.text(outcome.text)).font(.caption).foregroundStyle(outcome.isGood ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red)).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 14) {
                Button("Edit phrase") { begin(); editing = saved }.accessibilityLabel("Edit phrase of \(saved.phrase)")
                Button("Relearn") { begin(); relearning = saved }.disabled(relearn.running != nil).accessibilityLabel("Relearn \(saved.phrase)")
                Button("Forget") { begin(); routines.forget(saved.words); forgotten = saved.phrase }
                    .help("It can be learned again when you next ask for it.").accessibilityLabel("Forget \(saved.phrase)")
            }
            .buttonStyle(.borderless).font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    private func begin() { forgotten = nil; relearn.clearOutcome() }
}

extension SavedRoutine {
    @MainActor func summary(limit: Int? = nil) -> String { routine(for: phrase)?.summary(limit: limit) ?? "Can't be read any more" }
}

struct PhraseEditor: View {
    let saved: SavedRoutine
    @ObservedObject var routines: SavedRoutines
    @State private var phrase: String
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(saved: SavedRoutine, routines: SavedRoutines) { (self.saved, self.routines, _phrase) = (saved, routines, State(initialValue: saved.phrase)) }

    var body: some View {
        let problem = failure ?? routines.problem(phrase, for: saved)
        RoutineSheet(title: "Edit phrase", action: "Save", canAct: problem == nil, onAct: save) {
            Section {
                TextField("When you say", text: $phrase, axis: .vertical).onSubmit { if problem == nil { save() } }
                LabeledContent("It does") { Text(saved.summary()).multilineTextAlignment(.trailing) }
            } footer: {
                if let problem { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) }
                else if let warning = Routine.precedence(over: SavedRoutine.trimmed(phrase)) { Hint("\(Interface.text(warning))", icon: "exclamationmark.triangle") }
                else { Hint("The steps stay the same. The old phrase no longer starts them.") }
            }
        }
        .onChange(of: phrase) { failure = nil }
    }

    private func save() {
        failure = routines.rename(saved, to: phrase)
        if failure == nil { dismiss() }
    }
}

struct RelearnSheet: View {
    let saved: SavedRoutine
    @State private var request: String
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(saved: SavedRoutine) { (self.saved, _request) = (saved, State(initialValue: saved.request)) }

    var body: some View {
        let problem = failure ?? Relearn.problem(request)
        RoutineSheet(title: "Relearn “\(saved.phrase)”", action: "Run now", canAct: problem == nil, onAct: start) {
            Section {
                TextField("Ask for", text: $request, axis: .vertical)
                LabeledContent("Now it does") { Text(saved.summary()).multilineTextAlignment(.trailing) }
            } footer: {
                if let problem { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) }
                else if ReactionLog.shared.knowsBetter(saved.phrase) { Hint("You corrected this request before, so the AI will still do it each time.", icon: "exclamationmark.triangle") }
                else { Hint("The AI does this once, right away, and asks you as usual. If it works, the new steps replace the old ones. The phrase stays the same.") }
            }
        }
        .onChange(of: request) { failure = nil }
    }

    /// The sheet has to be gone before the settings can be.
    private func start() {
        guard !Relearn.shared.isBusy else { failure = "\(AppName.current) is busy. Try again in a moment."; return }
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            if let problem = await Relearn.shared.start(saved, request: request) { Relearn.shared.refuse(saved, problem) }
        }
    }
}

private struct RoutineSheet<Content: View>: View {
    let title: String, action: String, canAct: Bool, onAct: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.headline).lineLimit(2).padding([.top, .horizontal], 20)
            Form { content }.formStyle(.grouped).scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action, action: onAct).buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(!canAct)
            }
            .padding([.bottom, .horizontal], 20)
        }
        .frame(width: 460, height: 290)
    }
}
