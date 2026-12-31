import SwiftUI

/// The Mac's settings: its list of pages, then the page.
struct ControlsScreen: View {
    let controls: Controls
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Phone.self) private var phone

    @State private var query = ""

    var body: some View {
        let draft = controls.draft
        let local = PhonePane.allCases.filter { $0.matches(query) }
        let pages = (controls.settings?.pages ?? []).filter { $0.matches(query) }
        NavigationStack {
            List {
                Notices(controls: controls, close: dismiss)
                if query.isEmpty { Section { PairedMacSummary() } }
                if !local.isEmpty {
                    Section("This iPhone") {
                        ForEach(local) { pane in
                            NavigationLink(value: pane) {
                                Label { Text(pane.title) } icon: { SettingsTile(icon: pane.icon) }
                            }
                        }
                    }
                }
                if !pages.isEmpty {
                    Section {
                        ForEach(pages) { page in
                            NavigationLink(value: page.id) {
                                Label {
                                    Described(title: page.title, detail: page.detail)
                                } icon: { SettingsTile(icon: page.icon) }
                            }
                        }
                    } header: { Text(phone.ui.macName ?? "Mac") }
                    footer: { Text("Changes here apply to your paired Mac.") }
                }
                if !query.isEmpty && local.isEmpty && pages.isEmpty && controls.settings != nil {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search settings")
            .navigationDestination(for: PhonePane.self) { pane in
                PhonePreferences(pane: pane, controls: controls, close: dismiss)
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } } }
            .navigationDestination(for: String.self) { id in
                let page = controls.settings?.pages.first { $0.id == id }
                List {
                    Notices(controls: controls, close: dismiss)
                    if let page { MacPageGuide(page: page, controls: controls) }
                    ForEach(Array((page?.sections ?? []).enumerated()), id: \.offset) { ControlSectionView(section: $1, controls: controls) }
                }
                .navigationTitle(page?.title ?? "")
                .toolbarTitleDisplayMode(.inline)
            }
        }
        .task(id: scenePhase == .active) { if scenePhase == .active { await controls.follow() } }
        .onChange(of: scenePhase) { if scenePhase == .background { controls.leave() } }
        .onDisappear { controls.leave() }
        .onChange(of: controls.message) { if let text = controls.message { AccessibilityNotification.Announcement(text).post() } }
        .sheet(item: Binding(get: { draft }, set: { if $0 == nil { controls.close() } })) { ControlsForm(draft: $0, controls: controls, close: dismiss) }
        .asks(controls, isInFront: draft == nil)
    }
}

private extension View {
    /// Shows what the Mac wants a yes for. Only what is in front can.
    func asks(_ controls: Controls, isInFront: Bool = true) -> some View {
        alert(controls.question?.text ?? "", isPresented: Binding(get: { isInFront && controls.question != nil }, set: { if !$0 { controls.answer(false) } })) {
            Button("Cancel", role: .cancel) { controls.answer(false) }
            Button("Yes") { controls.answer(true) }
        }
    }
}

/// Stands above every page and form.
struct Notices: View {
    let controls: Controls
    /// Closes the settings.
    let close: DismissAction
    var local = false
    @Environment(Phone.self) private var phone

    var body: some View {
        if phone.ui.state?.confirm != nil {   // the page hides the question, and some go ahead without a no
            Section {
                Text("\(phone.ui.macName ?? "") is asking you something.")
                Button("Show Me") { close() }
            }
        }
        if !local {
            if let text = controls.message { Section { Text(text) } }
            if controls.isTooOld { Section { Text("This needs the newest version on your Mac.") } }
            else if controls.isOffline { Section { Text("Your Mac can’t be reached. You can change this once it is back.") } }
            else if controls.settings == nil { Section { HStack(spacing: 12) { ProgressView(); Text("Getting your Mac’s settings…") } } }
        }
    }
}

private struct Described: View {
    var title: String?, detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title { Text(title) }
            if let detail, !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}

private struct ControlSectionView: View {
    let section: ControlSection, controls: Controls

    var body: some View {
        Section {
            ForEach(Array(section.rows.enumerated()), id: \.offset) { ControlRowView(row: $1, controls: controls).id($1.key) }
        } header: { if let title = section.title { Text(title) } } footer: { if let note = section.note { Text(note) } }
    }
}

private struct ControlRowView: View {
    let row: ControlRow, controls: Controls
    /// Not sent yet.
    @State private var number: Double?
    @State private var text: String?

    var body: some View { content.disabled(row.enabled == false || !controls.canChange) }

    private var value: ControlValue? { controls.value(of: row) }
    private var current: Double { if case .number(let number) = value { number } else { row.min ?? 0 } }
    private var words: String {
        switch value {
        case .text(let text): text
        case .number(let number): row.shown(number)
        case .flag, nil: ""
        }
    }

    @ViewBuilder private var content: some View {
        switch row.type {
        case .toggle:
            Toggle(isOn: Binding(get: { value == .flag(true) }, set: { controls.set(row, to: .flag($0)) })) { label }
        case .choice:
            Picker(selection: Binding(get: { value }, set: { if let new = $0 { controls.set(row, to: new) } })) {
                let options = row.options ?? []
                if !options.contains(where: { $0.value == value }) { Text(words.isEmpty ? String(localized: "Choose") : words).tag(value) }
                ForEach(options, id: \.value) { Text($0.title).tag(Optional($0.value)) }
            } label: { label }
            .pickerStyle(.menu)
        case .slider:
            let shown = number ?? current, low = row.min ?? 0, high = max(row.max ?? 1, low + 0.001)
            VStack(alignment: .leading) {
                LabeledContent { Text(row.shown(shown)).monospacedDigit() } label: { label }
                Slider(value: Binding(get: { shown }, set: { number = row.snapped($0) }), in: low ... high, onEditingChanged: { isMoving in
                    guard !isMoving, let new = number else { return }
                    controls.set(row, to: .number(new))
                    number = nil
                })
            }
            // VoiceOver moves a slider by a tenth, which a coarse one would round back to where it was.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.title ?? "")
            .accessibilityValue(row.shown(shown))
            .accessibilityHint(row.detail ?? "")
            .accessibilityAdjustableAction {
                let step = max(row.step ?? 0, (high - low) / 10), new = row.snapped(current + ($0 == .increment ? step : -step))
                if new != current { controls.set(row, to: .number(new)) }
            }
        case .time:
            let minutes = number ?? current
            DatePicker(selection: Binding(get: { Self.date(minutes) }, set: { number = Self.minutes($0) }), displayedComponents: .hourAndMinute) { label }
            if minutes != current { Button("Save") { controls.set(row, to: .number(minutes)); number = nil } }
        case .text:
            let written = (text ?? words).trimmingCharacters(in: .whitespacesAndNewlines)
            VStack(alignment: .leading) {
                label
                TextField(row.hint ?? row.title ?? "", text: Binding(get: { text ?? words }, set: { text = String($0.prefix(row.limit ?? 1_000)) }), axis: .vertical)
                    .accessibilityLabel(row.title ?? "")
            }
            if written != words { Button("Save") { controls.set(row, to: .text(written)); text = nil } }
        case .info: LabeledContent { Text(words) } label: { label }
        case .note: label
        case .button: if let action = row.actions?.first { ActionButton(action: action, controls: controls, name: nil) }
        case .item:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    label
                    Spacer()
                    if let badge = row.badge { Text(badge).font(.footnote).foregroundStyle(.secondary) }
                }
                ForEach(Array((row.actions ?? []).enumerated()), id: \.offset) { ActionButton(action: $1, controls: controls, name: row.title) }
            }
        }
    }

    private var label: some View { Described(title: row.title, detail: row.detail) }

    static func date(_ minutes: Double) -> Date { Calendar.current.date(bySettingHour: Int(minutes) / 60 % 24, minute: Int(minutes) % 60, second: 0, of: .now) ?? .now }
    static func minutes(_ date: Date) -> Double {
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        return Double((time.hour ?? 0) * 60 + (time.minute ?? 0))
    }
}

private struct ActionButton: View {
    let action: ControlAction, controls: Controls
    /// What it is about, for those who can't see what it stands next to.
    let name: String?
    @State private var asks = false

    var body: some View {
        Button(action.title, role: action.danger == true ? .destructive : nil) { if action.ask == nil { controls.act(action) } else { asks = true } }
            .buttonStyle(.borderless)   // several in one row would otherwise all go off at once
            .disabled(action.form.map { controls.settings?.forms[$0] == nil } ?? false)   // needs a newer app
            .accessibilityLabel(name.map { "\(action.title): \($0)" } ?? action.title)
            .confirmationDialog(action.ask ?? "", isPresented: $asks, titleVisibility: .visible) {
                Button(action.title, role: action.danger == true ? .destructive : nil) { controls.act(action) }
            }
    }
}

private struct ControlsForm: View {
    let draft: Controls.Draft, controls: Controls
    /// Closes the settings.
    let close: DismissAction

    var body: some View {
        let draft = controls.draft ?? draft   // it is gone already while the form slides away
        NavigationStack {
            Form {
                Notices(controls: controls, close: close)
                Section {
                    ForEach(Array(draft.form.fields.enumerated()), id: \.offset) { _, field in   // two can have the same key
                        if field.isShown(draft.values) {
                            FieldView(field: field, value: Binding(get: { (controls.draft ?? draft).values[field.key] }, set: { controls.fill(field.key, with: $0) }))
                        }
                    }
                } footer: { if let note = draft.form.note { Text(note) } }
                .disabled(controls.isBusy)
            }
            .navigationTitle(draft.form.title)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { controls.close() } }
                ToolbarItem(placement: .confirmationAction) {
                    if controls.isBusy { ProgressView() } else { Button(draft.form.save) { controls.save() }.disabled(!controls.canChange) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let problem = draft.problem {
                    Text(problem).font(.callout).padding(.horizontal, 18).padding(.vertical, 12)
                        .glassEffect(in: .rect(cornerRadius: 24)).padding(.horizontal).padding(.bottom, 8)
                }
            }
        }
        .interactiveDismissDisabled(controls.isBusy || draft.isChanged)
        .onChange(of: draft.problem) { if let text = draft.problem { AccessibilityNotification.Announcement(text).post() } }
        .asks(controls)
    }
}

private struct FieldView: View {
    let field: ControlForm.Field
    @Binding var value: ControlValue?

    var body: some View {
        switch field.type {
        case .toggle: Toggle(isOn: Binding(get: { value == .flag(true) }, set: { value = .flag($0) })) { label }
        case .choice:
            Picker(selection: $value) {
                let options = field.options ?? []
                if !options.contains(where: { $0.value == value }) { Text("Choose").tag(value) }
                ForEach(options, id: \.value) { Text($0.title).tag(Optional($0.value)) }
            } label: { label }
            .pickerStyle(.menu)
        case .moment:
            DatePicker(selection: Binding(get: { Date(timeIntervalSince1970: number) }, set: { value = .number($0.timeIntervalSince1970) })) { label }
        case .time:
            DatePicker(selection: Binding(get: { ControlRowView.date(number) }, set: { value = .number(ControlRowView.minutes($0)) }), displayedComponents: .hourAndMinute) { label }
        case .lines, .text, .number:
            let isProse = field.type == .lines
            VStack(alignment: .leading) {
                label
                TextField(field.hint ?? field.title, text: Binding(get: { words }, set: write), axis: isProse ? .vertical : .horizontal)
                    .lineLimit(1 ... 6)
                    .keyboardType(field.type == .number ? .numberPad : .default)
                    .textInputAutocapitalization(isProse ? .sentences : .never)   // the others are names and addresses
                    .autocorrectionDisabled(!isProse)
                    .accessibilityLabel(field.title)
            }
        }
    }

    private var label: some View { Described(title: field.title, detail: field.note) }
    private var number: Double { if case .number(let number) = value { number } else { 0 } }
    private var words: String {
        switch value {
        case .text(let text): text
        case .number(let number): String(Int(number))
        case .flag, nil: ""
        }
    }

    private func write(_ new: String) {
        guard field.type == .number else { return value = .text(String(new.prefix(field.limit ?? 1_000))) }
        value = Int(new.filter(\.isWholeNumber).prefix(field.limit ?? 9)).map { .number(Double($0)) }
    }
}
