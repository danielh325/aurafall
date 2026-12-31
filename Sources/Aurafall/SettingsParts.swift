import SwiftUI

/// A few words about a setting. Whoever wants the rest finds it behind the “i”.
struct Hint: View {
    let text: LocalizedStringKey, more: LocalizedStringKey?, icon: String?
    @State private var isOpen = false

    init(_ text: LocalizedStringKey, more: LocalizedStringKey? = nil, icon: String? = nil) { (self.text, self.more, self.icon) = (text, more, icon) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let icon { Image(systemName: icon).foregroundStyle(Brand.ember).accessibilityHidden(true) }
            Text(text).fixedSize(horizontal: false, vertical: true)
            if let more {
                Button { isOpen.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).foregroundStyle(Brand.coral).help("More about this").accessibilityLabel("More about this")
                    .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                        Text(more).font(.callout).fixedSize(horizontal: false, vertical: true).frame(width: 280, alignment: .leading).padding(14)
                    }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Use the system form background and control styles in the detail column.
    func settingsPage(_ title: String) -> some View {
        formStyle(.grouped).toggleStyle(.switch).navigationTitle(Interface.text(title))
    }
}

/// SwiftUI's Settings scene can override the toolbar and resize mask when it creates
/// its window. Apply the same preferences once it has finished attaching the view.
struct SettingsWindowStyle: NSViewRepresentable {
    final class WindowView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window, self?.window === window else { return }
                if window.toolbarStyle != .unifiedCompact { window.toolbarStyle = .unifiedCompact }
                if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
            }
        }
    }

    func makeNSView(context: Context) -> WindowView { WindowView() }
    func updateNSView(_ view: WindowView, context: Context) {}
}
