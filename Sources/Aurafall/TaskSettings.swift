import SwiftUI

/// Settings › Tasks: what is waiting for its time or its condition, and what came of the rest.
struct TaskSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject var scheduler = TaskScheduler.shared
    @ObservedObject var shortcuts = TaskShortcuts.shared
    @State private var draft: TaskDraft?
    @State private var problem: String?
    @State private var showsAll = false

    static let shown = 5
    /// Those that ended last come first.
    static func finished(_ tasks: [ScheduledTask]) -> [ScheduledTask] {
        tasks.filter(\.state.isOver).sorted { ($0.ended ?? .distantPast, $0.id) > ($1.ended ?? .distantPast, $1.id) }
    }

    var body: some View {
        let waiting = scheduler.waiting, over = Self.finished(scheduler.tasks)
        Form {
            SettingsNote(.tasks, "Schedule a request for later or give it a number to run it on demand.")
            Section {
                HStack {
                    if let problem { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) } else if waiting.isEmpty { Text("Nothing is waiting.").foregroundStyle(.secondary) } else { Text("\(waiting.count) waiting") }
                    Spacer()
                    Button("New task") { draft = TaskDraft() }.buttonStyle(.glassProminent)
                }
                .controlSize(.large)
                if let why = scheduler.letsSleep, waiting.contains(where: \.keepsAwake) { Hint("Your Mac may sleep now, because \(Interface.text(why)).", icon: "exclamationmark.triangle") }
            } footer: {
                Hint("Done once, at a set time or when something happens. Or say it: “When my GPT usage has reset, send Continue in my ChatGPT chat.”",
                     more: "It works from your phone too. If something is missing, \(AppName.current) asks, and nothing starts before you have said yes to all of it. You can also ask “what are you waiting for?” or say “give it another hour”.\n\nYour Mac has to be unlocked and \(AppName.current) open. With the lid closed, turn on Stay awake too.")
            }
            ForEach(waiting) { task in
                Section { TaskRow(task: task, scheduler: scheduler, edit: { edit(task) }, run: { run(task) }) }
            }
            Section {
                ForEach(shortcuts.all) { shortcut in
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "\(shortcut.number)").font(.title3.monospacedDigit().bold()).frame(width: 30, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shortcut.action).lineLimit(2)
                            Text(PhoneControls.summary(shortcut, .init(isChinese: settings.ownLanguage.isChinese))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button("Edit") { problem = nil; draft = TaskDraft(shortcut) }
                        Button { shortcuts.remove(shortcut.id) } label: { Image(systemName: "trash") }.help("Delete this shortcut").accessibilityLabel("Delete shortcut \(shortcut.number)")
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                HStack {
                    Text("Shortcuts")
                    Spacer()
                    Button("New shortcut") { problem = nil; draft = TaskDraft(shortcut: shortcuts.free()) }.disabled(shortcuts.free() == nil)
                }
            } footer: {
                Hint("Say or type a shortcut's number to start it, on your Mac or your phone: “27”. It is read back first and starts after your yes.",
                     more: "Or make one by voice: “Make shortcut 27: when my GPT usage has reset, send Continue in my ChatGPT chat. Check every 5 minutes, give up after 2 hours.” Saving starts nothing. A change counts from the next start: a task already waiting keeps the version you confirmed.")
            }
            if !over.isEmpty {
                Section("Finished") {
                    ForEach(showsAll ? over : Array(over.prefix(Self.shown))) { task in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.action).lineLimit(2)
                                Text([Interface.text(task.state.label), task.ended?.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: settings.ownLanguage.locale)), task.result].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Again…") { edit(task, asNew: true) }
                            Button { scheduler.remove(task.id) } label: { Image(systemName: "trash") }.help("Remove from this list").accessibilityLabel("Remove")
                        }
                        .buttonStyle(.borderless)
                    }
                    if over.count > Self.shown { Button(showsAll ? tr("Less") : tr("More (\(over.count - Self.shown))")) { showsAll.toggle() }.buttonStyle(.borderless) }
                }
            }
        }
        .settingsPage("Tasks")
        .sheet(item: $draft, onDismiss: { scheduler.editing = nil }) { draft in TaskEditor(draft: draft, scheduler: scheduler) { self.draft = nil } }
    }

    private func edit(_ task: ScheduledTask, asNew: Bool = false) {
        problem = nil
        if !asNew { scheduler.editing = task.id }   // no checks and no start until this is saved or closed
        draft = TaskDraft(task, asNew: asNew)
    }

    private func run(_ task: ScheduledTask) {
        do { try scheduler.runNow(task.id); problem = nil } catch { problem = (error as? ToolError)?.message ?? error.localizedDescription }
    }
}

extension ScheduledTask.State {
    var label: String {
        switch self {
        case .waiting: "Waiting"
        case .acting: "Running"
        case .following: "Running: an agent is still working"
        case .done: "Done"
        case .expired: "Expired"
        case .failed: "Didn't work"
        case .stopped: "Stopped"
        }
    }
}

private struct TaskRow: View {
    let task: ScheduledTask
    @ObservedObject var scheduler: TaskScheduler
    let edit: () -> Void, run: () -> Void

    var body: some View {
        LabeledContent("When") { Text(task.condition ?? task.at.map(Interface.clock) ?? tr("Right away")).multilineTextAlignment(.trailing) }
        LabeledContent("Then") {
            VStack(alignment: .trailing, spacing: 2) {
                Text(task.action)
                if let message = task.message { Text("Sends “\(message.text)” to “\(message.chat)” in \(message.app)").font(.caption) }
            }
            .multilineTextAlignment(.trailing)
        }
        if let every = task.every { LabeledContent("Check") { Text(verbatim: (every == 1 ? tr("every minute") : tr("every \(Interface.time(every))")) + (task.place.map { tr(", in \($0.name)") } ?? "")) } }
        LabeledContent("Give up") { Text(Interface.clock(task.giveUp)) }
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(Interface.text(scheduler.looking == task.id ? "Checking…" : task.state.label)).fontWeight(.semibold).foregroundStyle(task.state == .waiting ? AnyShapeStyle(.primary) : AnyShapeStyle(Brand.coral))
                if task.state == .waiting, let last = task.lastLook {
                    Text(verbatim: tr("Last check \(Interface.clock(last)): \(task.problem ?? task.seen ?? tr("not yet"))") + (task.nextLook.map { tr(". Next \(Interface.clock($0))") } ?? "")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if task.state == .waiting {
                Button("Edit", action: edit)
                Button("Run now", action: run)
            }
            Button(task.state == .waiting ? "Cancel" : "Stop", role: .destructive) { scheduler.cancel(task.id) }
        }
        .controlSize(.small)
    }
}

/// What is being filled in. Nothing counts before Start or Save.
struct TaskDraft: Identifiable {
    /// `now` only for shortcuts.
    enum Kind: Hashable { case condition, time, now }
    enum Where: Hashable { case usage, app, page, folder }

    let id = UUID()
    var old: ScheduledTask?
    var kind = Kind.condition, condition = "", at = Date() + 3600
    var action = "", every: Int?, giveUp: Date?
    var place = Where.app, placeText = "", reload = false
    var sends = false, message = "", messageApp = "", chat = ""
    var keepsAwake = true
    /// For a shortcut: its number, and how long it may go on instead of until when.
    var isShortcut = false, number: Int?, giveUpMinutes: Int?, oldShortcut: TaskShortcut?

    init() {}

    init(shortcut number: Int?) { (isShortcut, self.number) = (true, number) }

    init(_ shortcut: TaskShortcut) {
        (isShortcut, oldShortcut, number) = (true, shortcut, shortcut.number)
        (action, every, giveUpMinutes, keepsAwake) = (shortcut.action, shortcut.every, shortcut.giveUpMinutes, shortcut.keepsAwake)
        switch shortcut.when {
        case .now: kind = .now
        case .at(let hour, let minute): (kind, at) = (.time, Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? at)
        case .condition(let text): condition = text
        }
        switch shortcut.place {
        case .usage: place = .usage
        case .app(let name): (place, placeText) = (.app, name)
        case .page(let url, let reload): (place, placeText, self.reload) = (.page, url, reload)
        case .folder(let path): (place, placeText) = (.folder, path)
        case nil: break
        }
        if let sent = shortcut.message { (sends, message, messageApp, chat) = (true, sent.text, sent.app, sent.chat) }
    }

    /// Nil while something is missing.
    var shortcut: TaskShortcut? {
        guard let number else { return nil }
        let words = placeText.trimmingCharacters(in: .whitespacesAndNewlines)
        let when: TaskShortcut.When
        switch kind {
        case .now: when = .now
        case .time:
            let time = Calendar.current.dateComponents([.hour, .minute], from: at)
            when = .at(hour: time.hour ?? 0, minute: time.minute ?? 0)
        case .condition: when = .condition(condition)
        }
        var shortcut = oldShortcut ?? TaskShortcut(number: number, when: when, action: action)
        (shortcut.number, shortcut.when, shortcut.action, shortcut.every, shortcut.giveUpMinutes, shortcut.keepsAwake) = (number, when, action, every, giveUpMinutes, keepsAwake)
        if kind == .condition {
            guard place == .usage || !words.isEmpty else { return nil }
            shortcut.place = switch place { case .usage: .usage; case .app: .app(words); case .page: .page(words, reload: reload); case .folder: .folder(words) }
        }
        shortcut.message = sends ? .init(text: message, app: messageApp.trimmingCharacters(in: .whitespaces), chat: chat.trimmingCharacters(in: .whitespaces)) : nil
        return shortcut.tidied
    }

    private func shortcutProblem(now: Date) -> String? {
        guard let number, TaskShortcut.numbers.contains(number) else { return "Choose a number from 10 to 99." }
        if kind == .condition, condition.isEmpty { return "Say when to do it." }
        if action.isEmpty { return "Say what to do." }
        if kind == .condition, place == .page, !placeText.hasPrefix("http") { return "The page needs its whole address, starting with https." }
        if kind == .condition, place != .usage, placeText.isEmpty { return "Choose where to look." }
        if kind == .condition, every == nil { return "Choose how often to check." }
        if kind != .now, giveUpMinutes == nil { return kind == .time ? "Choose how long it may still try." : "Choose when to give up." }
        return shortcut?.problem(now: now) ?? (shortcut == nil ? "Something is missing." : nil)
    }
    init(_ task: ScheduledTask, asNew: Bool) {
        old = asNew ? nil : task
        (action, every, keepsAwake) = (task.action, task.every, task.keepsAwake)
        giveUp = task.giveUp > Date() ? task.giveUp : nil
        if let date = task.at { (kind, at) = (.time, max(date, Date() + 60)) } else if task.trigger == .now { (kind, at) = (.time, Date() + 60) } else { condition = task.condition ?? "" }
        switch task.place {
        case .usage: place = .usage
        case .app(let name): (place, placeText) = (.app, name)
        case .page(let url, let reload): (place, placeText, self.reload) = (.page, url, reload)
        case .folder(let path): (place, placeText) = (.folder, path)
        case nil: break
        }
        if let sent = task.message { (sends, message, messageApp, chat) = (true, sent.text, sent.app, sent.chat) }
    }

    /// Nil while something is missing.
    var task: ScheduledTask? {
        guard let giveUp else { return nil }
        let words = placeText.trimmingCharacters(in: .whitespacesAndNewlines)
        var task = old ?? ScheduledTask(id: 0, trigger: .at(at), action: action, giveUp: giveUp)
        (task.action, task.giveUp, task.keepsAwake) = (action.trimmingCharacters(in: .whitespacesAndNewlines), giveUp, keepsAwake)
        if kind == .time { (task.trigger, task.every, task.place) = (.at(at), nil, nil) } else {
            guard place == .usage || !words.isEmpty else { return nil }
            (task.trigger, task.every) = (.condition(condition.trimmingCharacters(in: .whitespacesAndNewlines)), every)
            task.place = switch place { case .usage: .usage; case .app: .app(words); case .page: .page(words, reload: reload); case .folder: .folder(words) }
        }
        task.message = sends ? .init(text: message, app: messageApp.trimmingCharacters(in: .whitespaces), chat: chat.trimmingCharacters(in: .whitespaces)) : nil
        if old == nil { task.language = Language.of(task.action) }
        return task
    }

    /// What is still in the way of starting it.
    func problem(now: Date = Date()) -> String? {
        if isShortcut { return shortcutProblem(now: now) }
        if kind == .condition, condition.isEmpty { return "Say when to do it." }
        if action.isEmpty { return "Say what to do." }
        if kind == .condition, place == .page, !placeText.hasPrefix("http") { return "The page needs its whole address, starting with https." }
        if kind == .condition, place != .usage, placeText.isEmpty { return "Choose where to look." }
        if kind == .condition, every == nil { return "Choose how often to check." }
        if giveUp == nil { return "Choose when to give up." }
        return task?.problem(now: now) ?? (task == nil ? "Something is missing." : nil)
    }
}

struct TaskEditor: View {
    @State var draft: TaskDraft
    @ObservedObject var scheduler: TaskScheduler
    @ObservedObject var shortcuts = TaskShortcuts.shared
    let onDone: () -> Void
    @State private var problem: String?
    @State private var isStarting = false
    @State private var starting: Task<Void, Never>?

    private static let checks = [1, 2, 5, 10, 15, 30, 60]
    private static let spans = [30, 60, 120, 240, 480, 1440]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if draft.isShortcut {
                    Section {
                        TextField("Number", value: $draft.number, format: .number.grouping(.never), prompt: Text(verbatim: "27"))
                    } footer: {
                        Hint("Say or type it to start the task. Saving starts nothing.")
                    }
                }
                Section("When") {
                    Picker("Start", selection: $draft.kind) {
                        Text("When something happens").tag(TaskDraft.Kind.condition)
                        Text("At a set time").tag(TaskDraft.Kind.time)
                        if draft.isShortcut { Text("Right away").tag(TaskDraft.Kind.now) }
                    }
                    if draft.kind == .time, draft.isShortcut {
                        DatePicker("Time", selection: $draft.at, displayedComponents: .hourAndMinute)
                        Hint("Each start waits for the next time it is that late.")
                    } else if draft.kind == .time {
                        DatePicker("Time", selection: $draft.at, in: Date()...)
                    } else if draft.kind == .now {
                        Hint("As soon as you have said yes and your Mac is free.")
                    } else {
                        TextField("Condition", text: $draft.condition, prompt: Text("My GPT usage has reset"), axis: .vertical)
                        Picker("Look in", selection: $draft.place) {
                            Text("An app").tag(TaskDraft.Where.app)
                            Text("A web page").tag(TaskDraft.Where.page)
                            Text("A folder").tag(TaskDraft.Where.folder)
                            Text("ChatGPT and Codex usage").tag(TaskDraft.Where.usage)
                        }
                        switch draft.place {
                        case .app: TextField("App", text: $draft.placeText, prompt: Text("Terminal"))
                        case .page:
                            TextField("Address", text: $draft.placeText, prompt: Text(verbatim: "https://"))
                            Toggle("Load it again for every check", isOn: $draft.reload)
                            Hint("Keep the page open in a tab.")
                        case .folder: TextField("Folder", text: $draft.placeText, prompt: Text(verbatim: "~/Downloads"))
                        case .usage: EmptyView()
                        }
                    }
                }
                Section("Then") {
                    TextField("Do this", text: $draft.action, prompt: Text("Send “Continue” in my ChatGPT chat"), axis: .vertical)
                    Toggle("Send a message, word for word", isOn: $draft.sends)
                    if draft.sends {
                        TextField("Exact words", text: $draft.message, axis: .vertical)
                        TextField("In the app", text: $draft.messageApp, prompt: Text("ChatGPT"))
                        TextField("Chat or person", text: $draft.chat, prompt: Text("Its name, as shown there"))
                        Hint("Only these words, in this chat, once. If it can't be sent there, it is skipped and you are told.")
                    }
                }
                Section(draft.kind == .condition ? "Check and give up" : draft.kind == .now ? "While it waits" : "Give up") {
                    if draft.kind == .condition {
                        Picker("Check every", selection: $draft.every) {
                            Text("Choose").tag(Int?.none)
                            ForEach(Self.checks + (draft.every.map { Self.checks.contains($0) ? [] : [$0] } ?? []), id: \.self) { Text(Interface.time($0)).tag(Int?.some($0)) }
                        }
                    }
                    if draft.isShortcut {
                        if draft.kind != .now {
                            Picker(draft.kind == .time ? "If it can't then, try for" : "Give up after", selection: $draft.giveUpMinutes) {
                                Text("Choose").tag(Int?.none)
                                ForEach(Self.spans + (draft.giveUpMinutes.map { Self.spans.contains($0) ? [] : [$0] } ?? []), id: \.self) { Text(Interface.time($0)).tag(Int?.some($0)) }
                            }
                        }
                    } else {
                    LabeledContent("Give up") {
                        HStack {
                            if let giveUp = draft.giveUp { DatePicker("Give up", selection: Binding(get: { giveUp }, set: { draft.giveUp = $0 }), in: Date()...).labelsHidden() }
                            Menu(draft.giveUp == nil ? "Choose" : "After…") {
                                ForEach(Self.spans, id: \.self) { span in
                                    Button(draft.kind == .time ? tr("\(Interface.time(span)) later") : Interface.time(span)) { draft.giveUp = (draft.kind == .time ? draft.at : Date()) + Double(span) * 60 }
                                }
                            }
                            .fixedSize()
                        }
                    }
                    }
                    Toggle("Keep my Mac awake until it's done", isOn: $draft.keepsAwake)
                    if let old = draft.oldShortcut, shortcuts.started(old) != nil { Hint("A task started from it is waiting or running. It keeps the version you confirmed; a change counts from the next start.") }
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            HStack {
                Text(Interface.text(problem ?? draft.problem() ?? taken ?? "")).font(.caption).foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                Spacer()
                if isStarting { ProgressView().controlSize(.small) }
                Button("Cancel") { starting?.cancel(); onDone() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                Button(draft.old == nil && !draft.isShortcut ? "Start" : "Save", action: start).buttonStyle(.glassProminent).disabled(draft.problem() != nil || taken != nil || isStarting)
            }
            .padding()
        }
        .frame(width: 520, height: 460)
        .onDisappear { scheduler.editing = nil }   // or it would wait for ever
    }

    /// Another shortcut has that number.
    private var taken: String? { draft.isShortcut ? draft.number.flatMap { shortcuts.taken($0, by: draft.oldShortcut?.id) } : nil }

    private func start() {
        if draft.isShortcut {
            guard let shortcut = draft.shortcut else { return }
            do { try shortcuts.save(shortcut); onDone() } catch { problem = (error as? ToolError)?.message ?? error.localizedDescription }
            return
        }
        guard let task = draft.task else { return }
        (isStarting, problem) = (true, nil)
        starting = Task {
            defer { isStarting = false }
            do {
                try await scheduler.checkAndAdd(task)
                onDone()
            } catch { problem = (error as? ToolError)?.message ?? error.localizedDescription }
        }
    }
}
