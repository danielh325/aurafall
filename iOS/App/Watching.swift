import UIKit

/// What the view of the Mac's screen has to show.
nonisolated enum Watched {
    case picture(Data)
    case video(UIImage)
    case trouble(String)
    case over(String)
}

extension Phone {
    /// Shows the Mac's screen until it's cancelled or over. `view` is a UUID that stays the same until then.
    func watch(_ view: String, _ show: @escaping (Watched) -> Void) async {
        let pause = pauser()
        if let mac, mac.direct != nil {
            let decoder = ScreenDecoder()
            do {
                let reason = try await mac.film(view) { show(.video(try decoder.decode($0))) }
                if !Task.isCancelled { show(.over(reason)) }
                return
            } catch let no as Refused where no.status != 404 && no.status != 415 {
                return no.status == 401 ? forgetRemoved() : show(.over(no.message))
            } catch { /* Older Macs and unavailable decoders use individual pictures. */ }
        }
        var tag: String?
        while let mac, !Task.isCancelled {
            do {
                guard let picture = try await mac.watch(view, after: tag) else { continue }
                tag = picture.tag
                show(.picture(picture.file))
                if tag == nil { try await Task.sleep(for: .seconds(1)) }
            } catch let no as Refused {
                return no.status == 401 ? forgetRemoved() : show(.over(no.message))
            } catch {
                if Task.isCancelled { return }
                show(.trouble((error as? NotReady).map { $0.why ?? String(localized: "Aurafall isn’t open on your Mac.") } ?? String(localized: "No connection. Trying again")))
                await pause(2)
            }
        }
    }

    /// Scrolls the Mac's active window while `view` shows it, down if positive. Returns why it couldn't.
    func scroll(_ view: String, by pixels: Int) async -> String? {
        guard let mac else { return nil }
        do {
            try await mac.scroll(view, by: pixels)
            return nil
        } catch let no as Refused {
            if no.status == 401 {
                forgetRemoved()
                return nil
            }
            return no.status == 404 ? String(localized: "This needs the newest version on your Mac.") : no.message
        } catch let no as NotReady {
            return no.why ?? String(localized: "Aurafall isn’t open on your Mac.")
        } catch { return String(localized: "That didn’t reach your Mac.") }
    }
}
