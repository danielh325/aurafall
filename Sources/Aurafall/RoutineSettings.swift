import SwiftUI
import UniformTypeIdentifiers

/// Part of General: everything it does without the AI, the most useful first. Collapsed until somebody wants to see it.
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
                 more: "Ask for the same with something else in it, such as another name, and that part becomes a { }. If a step doesn't work, the AI goes on from there. What you teach comes first. Never kept: messages it sends, what went wrong, what you said about something on the screen, passwords and codes, and anything risky. Routines are encrypted and stay on this Mac. An exported file isn't encrypted and can have names and messages in it.")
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
    @State var opened: Set<String> = []
    @State var search = ""
    @State private var shown = Self.atOnce
    @State private var editing: SavedRoutine?
    @State private var relearning: SavedRoutine?
    @State private var forgotten: String?
    static let atOnce = 10

    /// Those with all of the words that were searched for, wherever they are.
    static func found(_ search: String, in all: [SavedRoutine]) -> [SavedRoutine] {
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return all }
        return all.filter { saved in
            let text = ([saved.fields["about"] ?? "", saved.shown] + saved.others.map(saved.shown) + [saved.summary()]).joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            if isOpen {
                if let forgotten { Hint("Forgot “\(forgotten)”. It can be learned again when you next ask for it.") }
                if routines.all.isEmpty { Text("No saved routines yet. \(AppName.current) saves repeatable actions automatically.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                if routines.all.count > Self.atOnce { TextField("Search", text: $search, prompt: Text("An app or some words")).onChange(of: search) { shown = Self.atOnce } }
                let all = Self.found(search, in: routines.ranked)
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
        .onChange(of: isOpen) { (forgotten, shown, opened) = (nil, Self.atOnce, []) }
        .sheet(item: $editing) { PhraseEditor(saved: $0, routines: routines) }
        .sheet(item: $relearning) { RelearnSheet(saved: $0) }
    }

    /// What it is about and when it runs. The moves are only there once it is opened.
    private func row(_ saved: SavedRoutine) -> some View {
        let isShown = opened.contains(saved.words)
        return VStack(alignment: .leading, spacing: 4) {
            Button { if isShown { opened.remove(saved.words) } else { opened.insert(saved.words) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(isShown ? 90 : 0))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(saved.shown).lineLimit(2)
                        Text(verbatim: saved.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint(isShown ? "Hides the steps" : "Shows the steps")
            if relearn.running == saved.words { Text("Relearning…").font(.caption).foregroundStyle(Brand.coral) }
            else if let outcome = relearn.outcome, outcome.words == saved.words { Text(Interface.text(outcome.text)).font(.caption).foregroundStyle(outcome.isGood ? AnyShapeStyle(.secondary) : AnyShapeStyle(Brand.ember)) }
            if isShown { details(saved).padding(.leading, 15) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    @ViewBuilder private func details(_ saved: SavedRoutine) -> some View {
        ForEach(Array(saved.moves(in: AppSettings.shared.ownLanguage).enumerated()), id: \.offset) { i, move in Text(verbatim: "\(i + 1). \(move)").font(.caption).foregroundStyle(.secondary) }
        ForEach(saved.others, id: \.self) { other in
            HStack(spacing: 4) {
                Text("Also: \(saved.shown(other))").lineLimit(1)
                Button { routines.forgetOther(other, of: saved) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain).help("Forget this wording").accessibilityLabel("Forget this wording: \(other)")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        HStack(spacing: 14) {
            Button("Edit phrase") { begin(); editing = saved }.accessibilityLabel("Edit phrase of \(saved.shown)")
            // With blanks there is nothing to ask for: forgotten, it is learned from the next two requests.
            if saved.blanks == 0 { Button("Relearn") { begin(); relearning = saved }.disabled(relearn.running != nil).accessibilityLabel("Relearn \(saved.phrase)") }
            Button("Forget") { begin(); routines.forget(saved.words); forgotten = saved.shown }
                .help("It can be learned again when you next ask for it.").accessibilityLabel("Forget \(saved.shown)")
        }
        .buttonStyle(.borderless).font(.caption)
    }

    private func begin() { forgotten = nil; relearn.clearOutcome() }
}

extension SavedRoutine {
    /// `language`: the one of the app, unless it is for a phone.
    @MainActor func summary(limit: Int? = nil, in language: Language? = nil) -> String {
        let language = language ?? AppSettings.shared.ownLanguage
        return routine(for: phrase)?.summary(limit: limit, in: language).split(separator: "\n").joined(separator: " ").appliedNames(of: self) ?? (language.isChinese ? "已经无法读取" : "Can't be read any more")
    }

    /// Each step in a few words, and what is looked at before the next.
    @MainActor func moves(in language: Language = .en) -> [String] {
        guard let routine = routine(for: phrase) else { return [] }
        return routine.moves(in: language).map { $0.appliedNames(of: self) }
    }

    /// "Instagram · used 12 times · only in Safari"
    @MainActor var note: String {
        let app = front.map { id in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent ?? id }
        return [fields["about"].flatMap { $0.isEmpty ? nil : $0 }, uses == 1 ? tr("used once") : uses > 0 ? tr("used \(uses) times") : tr("not used yet"), app.map { tr("only in \($0)") }].compactMap { $0 }.joined(separator: " · ")
    }
}

private extension String {
    func appliedNames(of saved: SavedRoutine) -> String { saved.shown(self) }
}

struct PhraseEditor: View {
    let saved: SavedRoutine
    @ObservedObject var routines: SavedRoutines
    @State private var phrase: String
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(saved: SavedRoutine, routines: SavedRoutines) { (self.saved, self.routines, _phrase) = (saved, routines, State(initialValue: saved.shown)) }

    var body: some View {
        let problem = failure ?? routines.problem(saved.written(phrase), for: saved)
        RoutineSheet(title: tr("Edit phrase"), action: tr("Save"), canAct: problem == nil, onAct: save) {
            Section {
                TextField("When you say", text: $phrase, axis: .vertical).onSubmit { if problem == nil { save() } }
                LabeledContent("It does") { Text(saved.summary()).multilineTextAlignment(.trailing) }
            } footer: {
                if let problem { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) }
                else if let warning = Routine.precedence(over: SavedRoutine.trimmed(phrase)) { Hint("\(Interface.text(warning))", icon: "exclamationmark.triangle") }
                else if saved.blanks > 0 { Hint("Keep the parts in { }. They stand for what changes.") }
                else { Hint("The steps stay the same. The old phrase no longer starts them.") }
            }
        }
        .onChange(of: phrase) { failure = nil }
    }

    private func save() {
        failure = routines.rename(saved, to: saved.written(phrase))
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
        RoutineSheet(title: tr("Relearn “\(saved.phrase)”"), action: tr("Run now"), canAct: problem == nil, onAct: start) {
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
