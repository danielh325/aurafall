import AppKit
import SwiftUI

/// For the setup and the choice of the AI. Both look every second whether something has changed, so what they show goes away with the window.
final class SetupWindow: NSWindow {
    convenience init(_ view: some View) {
        self.init(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: view.environmentObject(AppSettings.shared).inOwnLanguage())
        center()
    }

    func show() {
        makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    override func close() {
        super.close()
        DispatchQueue.main.async { self.contentView = nil }   // a moment later, as it may be one of its own buttons that closes it
    }
}

/// The window after the setup, where the user picks the AI. It comes back when something is asked for and there is still none.
@MainActor
final class AIChoice {
    static let shared = AIChoice()
    private var window: SetupWindow?

    func show() {
        guard Bundle.main.bundleIdentifier != nil else { return }   // not during tests
        if let window, window.isVisible { return window.makeKeyAndOrderFront(nil) }
        window = SetupWindow(AIChoiceView {
            self.window?.close()
            BarController.shared.show()
        }.tint(Brand.coral))
        window?.show()
    }

    /// Whether requests can be answered with this AI. `isSignedIn`: to Claude, nil while that isn't known.
    static func isReady(_ provider: Provider, hasEngine: Bool, isSignedIn: Bool?, service: Service?, hasKey: Bool) -> Bool {
        guard hasEngine else { return false }
        return provider == .claude ? isSignedIn == true : service.map { $0.isLocal || hasKey } ?? false
    }
}

/// Claude Code runs every AI, so it has to be there even for those who have no Claude account.
@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()
    @Published private(set) var isInstalling = false
    @Published private(set) var problem: String?
    @Published private(set) var isSignedIn: Bool?
    private var isChecking = false

    /// Anthropic's own installer, only when the user clicks for it. It goes into the home folder and needs no password.
    func install() {
        guard !isInstalling else { return }
        (isInstalling, problem) = (true, nil)
        Task {
            let (status, _) = await Self.run("/bin/bash", ["-c", "set -o pipefail; /usr/bin/curl -fsSL https://claude.ai/install.sh | /bin/bash"])
            isInstalling = false
            if status != 0 || ClaudeLocator.find() == nil { problem = "That didn't work. Check your internet connection and try again." }
            checkSignIn()
        }
    }

    func checkSignIn() {
        guard !isChecking, let claude = ClaudeLocator.find() else { return }
        isChecking = true
        Task {
            let (_, output) = await Self.run(claude, ["auth", "status"])
            isSignedIn = Self.isSignedIn(output) ?? true   // it can't say, so the first request will show it
            try? await Task.sleep(for: .seconds(2))   // the window asks every second, and each time starts a program
            isChecking = false
        }
    }

    /// Nil if it says something else, as an older Claude Code may.
    nonisolated static func isSignedIn(_ output: Data) -> Bool? {
        (try? JSONSerialization.jsonObject(with: output) as? [String: Any])?["loggedIn"] as? Bool
    }

    /// In Terminal, as Claude Code may have something to ask.
    func signIn() {
        guard let claude = ClaudeLocator.find() else { return }
        let file = Agent.workDir.appendingPathComponent("Sign in to Claude.command")
        do {
            try Self.signInScript(claude).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            if !NSWorkspace.shared.open(file) { throw ToolError.failed("Terminal didn't open") }
        } catch { problem = "Couldn't open Terminal. Open it yourself, type “claude” and sign in." }
    }
    nonisolated static func signInScript(_ claude: String) -> String {
        "#!/bin/bash\n'\(claude.replacingOccurrences(of: "'", with: "'\\''"))' auth login\n"
    }

    private static func run(_ program: String, _ arguments: [String]) async -> (status: Int32, output: Data) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = arguments
        p.environment = Agent.cliEnvironment
        p.currentDirectoryURL = Agent.workDir
        (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, pipe, FileHandle.nullDevice)
        return await Task.detached {
            do { try p.run() } catch { return (-1, Data()) }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, output)
        }.value
    }
}

struct AIChoiceView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var engine = Engine.shared
    @State private var chosen: Provider?
    @State private var hasEngine = ClaudeLocator.find() != nil
    @State private var hasKey = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var onDone: () -> Void

    init(chosen: Provider? = nil, onDone: @escaping () -> Void) {
        _chosen = State(initialValue: chosen)
        self.onDone = onDone
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Choose your AI").font(.largeTitle.bold())
            Text("\(AppName.current) needs one to understand you and use your Mac. You can change it in Settings › General.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420)
            VStack(spacing: 8) { ForEach(Provider.allCases) { card($0) } }
            if let chosen {
                if chosen == .claude { claude } else {
                    Form { ServiceSettings(hasPicker: false).id(chosen) }.formStyle(.grouped).scrollContentBackground(.hidden).scrollDisabled(true)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !hasEngine { install(for: chosen) }
                if let problem = engine.problem { Text(Interface.text(problem)).font(.caption).foregroundStyle(.red) }
            }
            HStack {
                Button("Not now", action: onDone).controlSize(.large)
                Button("Start") {
                    settings.mustChooseAI = false
                    Agent.shared.interrupt()
                    Agent.shared.prewarm()
                    onDone()
                }
                .buttonStyle(.glassProminent).controlSize(.large).disabled(!isReady)
            }
        }
        .padding(32)
        .frame(width: 520)
        .onAppear(perform: look)
        .onReceive(timer) { _ in look() }
    }

    private var isReady: Bool {
        guard let chosen else { return false }
        return AIChoice.isReady(chosen, hasEngine: hasEngine, isSignedIn: engine.isSignedIn, service: settings.service, hasKey: hasKey)
    }

    private func look() {
        hasEngine = ClaudeLocator.find() != nil
        hasKey = settings.service?.hasKey ?? false
        if chosen == .claude, engine.isSignedIn != true { engine.checkSignIn() }
    }

    private func card(_ provider: Provider) -> some View {
        Button {
            chosen = provider
            settings.providerRaw = provider.rawValue
            look()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen == provider ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(chosen == provider ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading) {
                    Text(provider.rawValue).font(.headline)
                    Text(Interface.text(provider.needs)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityAddTraits(chosen == provider ? .isSelected : [])
    }

    @ViewBuilder private var claude: some View {
        if hasEngine {
            HStack {
                switch engine.isSignedIn {
                case true?: Label("Signed in to Claude", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case false?:
                    Text("Sign in with your Claude account. Terminal opens for it.").font(.callout)
                    Spacer()
                    Button("Sign in") { engine.signIn() }
                case nil: ProgressView("Checking your sign-in…").controlSize(.small)
                }
            }
        }
    }

    private func install(for provider: Provider) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading) {
                Text("One more thing: Claude Code").font(.headline)
                Text(provider == .claude ? "The free program \(AppName.current) runs on." : "The free program \(AppName.current) runs on. You need no Claude account for \(provider == .other ? tr("this") : provider.rawValue).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if engine.isInstalling { ProgressView("Installing…").controlSize(.small) } else { Button("Install") { engine.install() } }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}
