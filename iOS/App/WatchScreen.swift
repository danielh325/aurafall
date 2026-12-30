import SwiftUI

/// The Mac's screen as it changes, for as long as somebody looks. Nothing of it is stored.
struct WatchScreen: View {
    @Environment(Phone.self) private var phone
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var height
    @AppStorage("captions") private var showsCaptions = UIAccessibility.isClosedCaptioningEnabled
    @AppStorage("scrollDistance") private var distance = LiveSize.medium
    @State private var view = ""
    @State private var hint: String?
    @State private var picture: UIImage?
    @State private var trouble: String?
    @State private var isOver = false
    @State private var round = 0
    @State private var touches = 0
    @State private var showsControls = true
    private static let untouched = Duration.seconds(600)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let picture, scenePhase == .active {   // the app switcher doesn't show it
                Zoomable(picture: picture) { withAnimation(.smooth) { showsControls.toggle() } }
                    .ignoresSafeArea()
                    .accessibilityLabel("The screen of \(phone.ui.macName ?? "")")
            }
            message
        }
        .safeAreaInset(edge: .top) {
            if showsControls || picture == nil {
                HStack {
                    Button("Close", systemImage: "xmark") { dismiss() }
                    Spacer()
                    Button("Captions", systemImage: showsCaptions ? "captions.bubble.fill" : "captions.bubble") { showsCaptions.toggle() }
                        .accessibilityAddTraits(showsCaptions ? .isSelected : [])
                }
                .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large)
                .padding(.horizontal)
            }
        }
        .safeAreaInset(edge: .bottom) {
            let ui = phone.ui, asks = ui.state?.confirm != nil, isLow = height == .compact
            // Beside each other on a phone that lies on its side. The same views, so that a finger on the button isn't lost by turning it.
            let all = isLow ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 16)) : AnyLayout(VStackLayout(spacing: 20))
            let buttons = isLow ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(ZStackLayout())
            GlassEffectContainer(spacing: 8) {
                all {
                    VStack(spacing: 12) {
                        if let hint { Text(hint).font(.callout).padding(.horizontal, 18).padding(.vertical, 12).glassEffect(in: .rect(cornerRadius: 24)) }
                        if showsCaptions { Captions(ui: ui) }
                        if showsControls || asks { Status() }   // a question that waits for a yes is always there
                    }
                    .frame(maxWidth: .infinity)
                    buttons {
                        if showsControls && picture != nil && !asks { arrows.frame(maxWidth: isLow ? nil : .infinity, alignment: .trailing) }
                        if showsControls || ui.isListening { TalkButton(size: 72) }
                    }
                }
                .padding(.horizontal)
            }
            .animation(.smooth, value: ui)
        }
        .task(id: hint) {
            guard let hint else { return }
            AccessibilityNotification.Announcement(hint).post()
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            self.hint = nil
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .simultaneousGesture(DragGesture(minimumDistance: 0).onEnded { _ in touches += 1 })
        .onChange(of: isOver, initial: true) { UIApplication.shared.isIdleTimerDisabled = !isOver }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task(id: [round, isOver || scenePhase == .background ? 1 : 0]) { await look() }
        .task(id: [round, touches, phone.ui.isListening ? 1 : 0]) {   // somebody put the phone down
            if isOver { return }
            do { try await Task.sleep(for: Self.untouched) } catch { return }
            end(String(localized: "Paused, as nobody touched this for 10 minutes."))
        }
    }

    private var arrows: some View {
        VStack(spacing: 12) {
            Button("Scroll up", systemImage: "chevron.up") { scroll(-distance.pixels) }.round()
            Button("Scroll down", systemImage: "chevron.down") { scroll(distance.pixels) }.round()
        }
        .opacity(phone.ui.isConnected && phone.ui.state?.isWorking != true ? 1 : 0.4)
    }

    private func scroll(_ pixels: Int) {
        if phone.ui.state?.isWorking == true { return hint = String(localized: "You can scroll once your Mac is done.") }
        Task { hint = await phone.scroll(view, by: pixels) }
    }

    @ViewBuilder private var message: some View {
        VStack(spacing: 20) {
            if let trouble { Text(trouble).font(.headline).multilineTextAlignment(.center) } else if picture == nil {
                ProgressView().controlSize(.large)
                Text("Getting the picture").foregroundStyle(.secondary)
            }
            if isOver {
                Button("Look Again") {
                    isOver = false
                    trouble = nil
                    round += 1
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
            }
        }
        .padding(24)
        .background { if picture != nil && trouble != nil { RoundedRectangle(cornerRadius: 24).fill(.regularMaterial) } }
        .padding(32)
    }

    private func look() async {
        if isOver || scenePhase == .background { return picture = nil }
        view = UUID().uuidString
        await phone.watch(view) { seen in
            switch seen {
            case .video(let frame):
                picture = frame
                trouble = nil
            case .picture(let file):
                picture = UIImage(data: file) ?? picture
                trouble = nil
            case .trouble(let why): trouble = why
            case .over(let why): end(why)
            }
        }
    }

    private func end(_ why: String) {
        trouble = why
        isOver = true
        picture = nil
    }
}

/// Zooms with two fingers or a double tap, like Photos.
private struct Zoomable: UIViewRepresentable {
    var picture: UIImage
    var onTap: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.onTap = onTap
        view.show(picture)
    }
}

final class ZoomView: UIScrollView, UIScrollViewDelegate {
    var onTap: () -> Void = {}
    private let screen = UIImageView()
    private var fitted = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        maximumZoomScale = 6
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(screen)
        let twice = UITapGestureRecognizer(target: self, action: #selector(tapTwice)), once = UITapGestureRecognizer(target: self, action: #selector(tap))
        twice.numberOfTapsRequired = 2
        once.require(toFail: twice)
        addGestureRecognizer(twice)
        addGestureRecognizer(once)
        isAccessibilityElement = true
        accessibilityTraits = .image
    }

    required init?(coder: NSCoder) { nil }

    func show(_ picture: UIImage) {
        let isOther = screen.image?.size != picture.size
        screen.image = picture
        if isOther { fit() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fitted { fit() }
        // Smaller than the frame it stays in the middle, larger it leaves no gap.
        screen.center = CGPoint(x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
    }

    private func fit() {
        guard let picture = screen.image, bounds.width > 0, bounds.height > 0 else { return }
        fitted = bounds.size
        zoomScale = 1
        let scale = min(bounds.width / picture.size.width, bounds.height / picture.size.height)
        screen.bounds.size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
        contentSize = screen.bounds.size
        setNeedsLayout()
    }

    func viewForZooming(in _: UIScrollView) -> UIView? { screen }

    @objc private func tap() { onTap() }

    @objc private func tapTwice(_ tap: UITapGestureRecognizer) {
        if zoomScale > 1.05 { return setZoomScale(1, animated: true) }
        let at = tap.location(in: screen), size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
