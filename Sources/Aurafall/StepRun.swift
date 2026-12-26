import Foundation

/// Runs a do_steps list in order. It can start while Claude is still writing the rest of the list.
@MainActor
final class StepRun {
    private(set) var log: [String] = []
    private(set) var failed = false
    private(set) var handedOver = 0
    private var last: Task<Void, Never>?

    init() { Tools.cameToFront = false }

    private static let notInBatches: Set<String> = ["do_steps", "ask_user", "confirm_action", "start_agents", "agent_results", "ask_sentient", ReactionLog.toolName]

    func add(_ steps: [[String: Any]]) {
        for step in steps {
            handedOver += 1
            let number = handedOver, before = last
            last = Task {
                await before?.value
                await run(step, number)
            }
        }
    }

    func finish() async { await last?.value }

    private func run(_ step: [String: Any], _ number: Int) async {
        guard !failed else { return }
        let name = step["tool"] as? String ?? "no tool"
        let result: ToolResult = if number > Tools.maxSteps {
            ToolResult(text: "not done: at most \(Tools.maxSteps) steps per call. Send the rest in another call.", isError: true)
        } else if Self.notInBatches.contains(name) || step["tool"] == nil {
            ToolResult(text: "not done: invalid or disallowed tool inside do_steps.", isError: true)
        } else {
            await Tools.$batching.withValue(true) { await Tools.call(name, step["args"] as? [String: Any] ?? [:]) }
        }
        log.append("\(number). \(name): \(result.text)")
        failed = result.isError
    }
}

/// Picks finished steps out of `{"steps": [{…}, {…` while it is still being written.
struct StepReader {
    private var nesting: [UInt8] = [], inString = false, escaped = false, object: [UInt8] = []

    mutating func read(_ piece: String) -> [[String: Any]] {
        var finished: [[String: Any]] = []
        for byte in piece.utf8 {
            let opens = !inString && (byte == UInt8(ascii: "{") || byte == UInt8(ascii: "["))
            if opens { nesting.append(byte) }
            let inStep = nesting.starts(with: Array("{[{".utf8))
            if inStep { object.append(byte) }
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                _ = nesting.popLast()
                if inStep, nesting.count == 2 {
                    if let step = try? JSONSerialization.jsonObject(with: Data(object)) as? [String: Any] { finished.append(step) }
                    object = []
                }
            }
        }
        return finished
    }
}

/// What a wait looks for in a window's text.
enum WaitRule {
    /// `until` value for "the shell command has finished".
    static let prompt = "prompt"
    /// `until` value for "the AI that was just asked has finished answering".
    static let answer = "answer"
    static func isAnswering(_ text: String) -> Bool {
        text.range(of: #"(?m)\bstop (?:streaming|generating|generation|response)\b|^\s*stop\s*$|esc to interrupt|\bthinking(?:…|\.\.\.)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Splits a terminal's text at the last place `typed` appears: the prompt in front of it, and everything after it. nil if it isn't there.
    static func echo(of typed: String, in text: String) -> (prompt: String, output: String)? {
        let command = typed.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !command.isEmpty else { return nil }
        // Terminals may break a long command over several lines.
        let pattern = command.map { $0 == " " ? #"\s+"# : NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\n?"#)
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.matches(in: text, range: NSRange(text.startIndex..., in: text)).last, let range = Range(match.range, in: text) else { return nil }
        let line = text[..<range.lowerBound].split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        return (line.trimmingCharacters(in: .whitespaces), String(text[range.upperBound...]))
    }

    enum Prompt { case missing, similar, same }
    /// Whether the last line is the prompt again. Many prompts change with the folder or git state, so sharing the first or last word counts as similar.
    static func promptAfter(_ echo: (prompt: String, output: String)) -> Prompt {
        guard let last = echo.output.split(separator: "\n").last(where: { !$0.allSatisfy(\.isWhitespace) }) else { return .missing }
        if last.trimmingCharacters(in: .whitespaces) == echo.prompt { return .same }
        let now = last.split(separator: " "), then = echo.prompt.split(separator: " ")
        return !then.isEmpty && (now.first == then.first || now.last == then.last) ? .similar : .missing
    }

    static func contains(_ until: String, _ text: String) -> Bool {
        until.split(separator: "|").contains { text.localizedCaseInsensitiveContains($0.trimmingCharacters(in: .whitespaces)) }
    }
}
