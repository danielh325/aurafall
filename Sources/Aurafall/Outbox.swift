import Foundation

/// Writes to another process in the background, one message after the other. A pipe holds 64 KB and a message with a picture is larger,
/// so whoever writes it waits until the other side reads. On the main thread the whole app would stand still for as long.
final class Outbox: Sendable {
    private let pipe: FileHandle
    private let queue = DispatchQueue(label: "Aurafall.Outbox", qos: .userInitiated)

    init(_ pipe: FileHandle) { self.pipe = pipe }

    func send(_ message: Data, orElse failed: @escaping @MainActor @Sendable (Error) -> Void) {
        queue.async { [pipe] in
            do { try pipe.write(contentsOf: message) } catch { Task { @MainActor in failed(error) } }
        }
    }

    /// After what is still waiting. If the other side has ended, that fails at once and holds up nothing.
    func close() { queue.async { [pipe] in try? pipe.close() } }
}
