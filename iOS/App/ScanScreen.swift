import AVFoundation
import SwiftUI
import VisionKit

/// Reads the code off the Mac's screen.
struct ScanScreen: View {
    var found: (PairingLink) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var isAllowed: Bool?
    @State private var hint: LocalizedStringResource = "Point your iPhone at the code on your Mac."

    var body: some View {
        NavigationStack {
            Group {
                if isAllowed == true && DataScannerViewController.isSupported {
                    Scanner { text in
                        if let link = PairingLink(in: text) {
                            dismiss()
                            found(link)
                        } else { hint = PairingLink.isForAndroid(text) ? PairingLink.forAndroid : "This isn’t a code from Aurafall." }
                    }
                    .ignoresSafeArea()
                    .overlay(alignment: .bottom) {
                        Text(hint)
                            .font(.callout.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.vertical, 12)
                            .glassEffect().padding()
                    }
                } else if isAllowed != nil {
                    ContentUnavailableView {
                        Label("No Camera", systemImage: "camera.fill")
                    } description: { Text("Allow the camera in Settings, or paste the link from your Mac’s code.") } actions: {
                        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    }
                }
            }
            .navigationTitle("Scan Code")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .task { isAllowed = await AVCaptureDevice.requestAccess(for: .video) }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    var found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.found = found
        try? scanner.startScanning()
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

    final class Coordinator: DataScannerViewControllerDelegate {
        var found: (String) -> Void = { _ in }
        func dataScanner(_: DataScannerViewController, didAdd items: [RecognizedItem], allItems _: [RecognizedItem]) {
            for case .barcode(let code) in items { if let text = code.payloadStringValue { found(text) } }
        }
    }
}
