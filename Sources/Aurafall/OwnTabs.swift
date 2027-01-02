import Foundation

/// Tabs Claude opened only to get a job done, such as a page to look something up on. They close by themselves once the job has ended well.
@MainActor
enum OwnTabs {
    struct Page: Equatable {
        let browser: Browser, host: String
        /// "window tab" in the Chrome family, where a tab has a name of its own. "window place" in Safari, where it only has a place.
        let id: String
    }
    private(set) static var pages: [Page] = []

    static func open(_ url: URL, in browser: Browser) throws {
        let id = try BrowserControl.run(BrowserScript.openOwn(browser, url: url.absoluteString), browser: browser)
        pages.append(Page(browser: browser, host: url.host().map(RuleKey.bare) ?? "", id: id))
    }

    /// A question at the end means the job goes on with the answer, and may need the pages again.
    nonisolated static func isDone(_ reply: String?) -> Bool {
        reply?.trimmingCharacters(in: .whitespacesAndNewlines).last.map { !"?？".contains($0) } ?? true
    }

    static func jobEnded(_ reply: String?) {
        guard isDone(reply), !pages.isEmpty else { return }
        let all = pages
        pages = []
        // After the answer has begun, so that it doesn't wait for the browser.
        Task {
            // The last one first, so that the places of the others stay right.
            for page in all.reversed() {
                guard let script = BrowserScript.closeOwn(page) else { continue }
                do { try BrowserControl.run(script, browser: page.browser) } catch { NSLog("Aurafall: a tab it opened stayed open in %@", page.browser.name) }
            }
        }
    }

    /// After a stop or an error the user may want to go on there, so those stay.
    static func forget() { pages = [] }
}

extension BrowserScript {
    /// Opens a tab and says which one it is.
    static func openOwn(_ b: Browser, url: String) -> String {
        let u = quote(url)
        return tell(b, b.isSafari ? """
        activate
        if (count of windows) is 0 then
          make new document with properties {URL:\(u)}
        else
          tell front window to set current tab to (make new tab with properties {URL:\(u)})
        end if
        return ((id of front window) as text) & " " & ((index of current tab of front window) as text)
        """ : """
        activate
        if (count of windows) is 0 then
          make new window
          set URL of active tab of front window to \(u)
        else
          tell front window to make new tab with properties {URL:\(u)}
        end if
        return ((id of front window) as text) & " " & ((id of active tab of front window) as text)
        """)
    }

    /// Closes that tab wherever it is by now. Safari's only if the same site is still in its place, as it could be one of the user's.
    static func closeOwn(_ page: OwnTabs.Page) -> String? {
        let parts = page.id.split(separator: " ").map(String.init)
        guard parts.count == 2 else { return nil }
        guard page.browser.isSafari else {
            return tell(page.browser, """
            repeat with w in windows
              set ids to id of every tab of w
              repeat with i from 1 to count of ids
                if ((item i of ids) as text) is \(quote(parts[1])) then
                  close tab i of w
                  return "closed"
                end if
              end repeat
            end repeat
            return "gone"
            """)
        }
        guard let window = Int(parts[0]), let place = Int(parts[1]), !page.host.isEmpty else { return nil }
        return tell(page.browser, """
        if not (exists window id \(window)) then return "gone"
        if (count of tabs of window id \(window)) < \(place) then return "gone"
        set u to URL of tab \(place) of window id \(window)
        if u is missing value then return "kept"
        if u contains \(quote("://" + page.host)) or u contains \(quote("://www." + page.host)) then
          close tab \(place) of window id \(window)
          return "closed"
        end if
        return "kept"
        """)
    }
}
