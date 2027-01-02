import Foundation

/// Puts right the names of coding tools, which speech recognition writes as ordinary words: "tell clawed code to…", "open chat GPT".
enum HeardNames {
    /// What no other word looks like, and what is only Claude when it's someone to talk to: "clone", "claws", but not the Clock app, "close" or someone called Cloe.
    private static let claude = #"cl(?:aw|au|oa|ou|o)(?:e?d|de|sed|t|g)"#, maybeClaude = #"cl(?!ose\b|ock|oe\b|over\b)(?:aw|au|oa|ou|o)\w{0,4}"#
    /// Where a word like "cloud" or "codecs" can only be the name of someone to talk to or an app to open.
    private static let before = #"((?:^in|\b(?:ask|tell|have|let|use|open(?:\s+up)?|launch|start|quit|close|into|(?:switch|go|back|over)\s+to|(?:ChatGPT|Codex|Cursor|Claude)\s+(?:and|or)))\s+)"#
    private static let after = #"(?=\s*(?:$|[.,;:?!])|\s+(?:and|or|then|to|app|about|what|why|how|if|for|the\s+same|review|check|fix|write|explain|look|do)\b)"#

    private static let names: [(NSRegularExpression, String)] = [
        (#"\bopen(?=chat\s?gpt)"#, "$0 "),
        (#"\b(?:ch|sh)\w{1,2}[td]\s*G\.?\s?[PBFT]\.?\s?[TDP]\b"#, "ChatGPT"),
        (#"\b(?:"# + claude + #"|claw|clothes?)[\s-]?code\b"#, "Claude Code"),
        (before + "(?:" + maybeClaude + #"|clock|close|plot|cold|cord|code)\s+code\b"#, "$1Claude Code"),
        (#"\bversus\s+code\b"#, "VS Code"),
        (before + #"code?(?:cs|ks|x|\sx)\b"# + after, "$1Codex"),
        (before + maybeClaude + #"\b"# + after, "$1Claude"),
        (#"\b(?:git|jit|get)[\s-]?hub\b"#, "GitHub"),
        (#"\bver(?:s[aei]l{1,2}e?|cell)\b"#, "Vercel"),
        (#"(\bdeploy\w*\s+(?:on|to|in)\s+)vess?el\b"#, "$1Vercel"),
        (#"\b[sz](?:u|oo)p(?:er|a|o)\s?base\b"#, "Supabase"),
        (#"\bpool(?=\s+requests?\b)"#, "pull"),
        (#"(\b(?:open(?:\s+up)?|launch)\s+)nodes(?=\s*(?:$|[.,;:?!])|\s+(?:and|then|app)\b)"#, "$1Notes"),
        (#"\blocal\s+host\b"#, "localhost"),
        (#"\b(unlock\s+my\s+)ma(?:g|p|t|te|th|tch)(?=\s*(?:$|[.,;:?!])|\s+(?:and|then|please|now|again|for\s+me)\b)"#, "$1Mac"),
        (#"^((?:(?:hey|hi|hello|okay)\W+\w+\W+)?)unlike(?=\s+my\s+Mac[\s.!?]*$)"#, "$1unlock"),
    ].map { (try! NSRegularExpression(pattern: $0, options: .caseInsensitive), $1) }

    static func correct(_ heard: String) -> String {
        if QuickRoute.isSpokenDictation(heard) { return heard }
        return names.reduce(heard) { text, name in
            name.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: name.1)
        }
    }
}
