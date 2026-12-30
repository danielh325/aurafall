import SwiftUI
import UniformTypeIdentifiers

/// Saves the settings and what Teach learned in a file, and reads one back.
struct BackupSettings: View {
    @ObservedObject private var importing = SettingsImport.shared
    @State private var parts = SettingsFile.Part.usual
    @State private var found: Found?
    @State private var news: (text: String, isGood: Bool)?

    struct Found: Identifiable {
        let id = UUID()
        let name: String, contents: SettingsFile.Import
    }

    var body: some View {
        Section {
            ForEach(SettingsFile.Part.allCases) { part in
                Toggle(isOn: Binding { parts.contains(part) } set: { on in if on { parts.insert(part) } else { parts.remove(part) } }) {
                    Text(Interface.text(part.rawValue))
                    Text(Interface.text(part.detail))
                }
            }
            if parts.contains(.notes) { Text("The file isn't encrypted, so anyone who gets it can read your notes.").font(.caption).foregroundStyle(Brand.ember) }
            Button("Export…", action: export).disabled(parts.isEmpty)
        } header: { Text("Put in the file") } footer: {
            Hint("Take the file to another Mac, or keep it as a backup.",
                 more: "Never in it: passwords, keys, permissions, paired phones, whose voice counts, waiting tasks and “Start at login”. Set those up again on the other Mac.")
        }
        Section {
            HStack {
                Button("Import…", action: choose)
                if importing.undo != nil {
                    Spacer()
                    Button("Undo import") { attempt(tr("Your earlier settings are back.")) { try importing.undo?() } }
                }
            }
            if let news { Text(news.text).font(.caption).foregroundStyle(news.isGood ? AnyShapeStyle(.green) : AnyShapeStyle(.red)) }
        } footer: {
            Hint("You see every change before it is made.")
        }
        .sheet(item: $found) { found in
            ImportPreview(name: found.name, contents: found.contents) { isWanted in
                self.found = nil
                if isWanted { attempt(tr("Imported. You can undo it until you quit \(AppName.current).")) { try importing.make(found.contents) } }
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        (panel.nameFieldStringValue, panel.allowedContentTypes) = (SettingsFile.name(), [.json])
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt(tr("Saved as \(url.lastPathComponent).")) { try SettingsFile.export(parts).write(to: url, options: .atomic) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        (panel.allowedContentTypes, panel.allowsMultipleSelection, panel.canChooseDirectories) = ([.json], false, false)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt(nil) { found = Found(name: url.lastPathComponent, contents: try SettingsFile.read(url)) }
    }

    private func attempt(_ done: String?, _ work: () throws -> Void) {
        do {
            try work()
            news = done.map { ($0, true) }
        } catch { news = (Interface.text((error as? ToolError)?.message ?? error.localizedDescription), false) }
    }
}

/// Everything an import would change, before it does.
struct ImportPreview: View {
    let name: String, contents: SettingsFile.Import
    let onDone: (Bool) -> Void

    var body: some View {
        let texts = contents.changes.filter(\.isInstruction), values = contents.changes.filter { !$0.isInstruction }
        VStack(spacing: 0) {
            Form {
                Section(contents.changes.isEmpty ? "Nothing to change" : "This will change") {
                    if contents.changes.isEmpty { Text("Everything usable in \(name) is already set on this Mac.") }
                    ForEach(values, id: \.title) { change in
                        LabeledContent { Text(verbatim: "\(Interface.text(change.old)) → \(Interface.text(change.new))").multilineTextAlignment(.trailing) } label: {
                            Text(Interface.text(change.title))
                            if let note = change.note { Text(Interface.text(note)).foregroundStyle(Brand.ember) }
                        }
                    }
                    if values.isEmpty, !texts.isEmpty { Text("Only the text below.") }
                }
                if !texts.isEmpty {
                    Section("Text Claude will follow") {
                        Text("This replaces what is there now and becomes part of Claude's instructions. Only import it if you know who wrote it.").font(.caption).foregroundStyle(Brand.ember)
                    }
                    ForEach(texts, id: \.title) { change in
                        Section(Interface.text(change.title) + (change.old.isEmpty ? "" : tr(" (replaces yours)"))) {
                            Text(verbatim: change.new).font(.system(size: 12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                if !contents.skipped.isEmpty {
                    Section("Left out") { ForEach(contents.skipped, id: \.self) { Text(verbatim: $0).foregroundStyle(.secondary) } }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(contents.changes.isEmpty ? "Close" : "Cancel") { onDone(false) }.keyboardShortcut(.cancelAction)
                if !contents.changes.isEmpty { Button("Import") { onDone(true) } }
            }
            .padding()
        }
        .frame(width: 480, height: 440)
    }
}
