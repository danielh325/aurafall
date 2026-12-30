import Foundation

/// Runs a do_steps list in order. It can start while Claude is still writing the rest of the list.
@MainActor
final class StepRun {
    private(set) var log: [String] = []
    private(set) var failed = false
    private(set) var interrupted = false
    private(set) var lastStepSettled = false
    private(set) var isDoubtful = false
    private(set) var handedOver = 0
    private let generation = ComputerControl.shared.generation
    private var last: Task<Void, Never>?

    init() { Tools.cameToFront = false }

    static let notInBatches: Set<String> = ["do_steps", "ask_user", "confirm_action", "start_agents", "agent_results", "ask_sentient", ReactionLog.toolName, ScheduledTask.toolName, ScheduledTask.manageName, TaskShortcut.toolName, SettingsByName.toolName, TeachByVoice.toolName]

    func add(_ steps: [[String: Any]]) {
        // Queue one overflow result at most, even for a huge streamed batch.
        for step in steps.prefix(max(0, Tools.maxSteps + 1 - handedOver)).map(Tools.step) {
            handedOver += 1
            let number = handedOver, before = last
            last = Task {
                await before?.value
                await ComputerControl.$expectedGeneration.withValue(generation) {
                    await run(step, number)
                }
            }
        }
    }

    func finish() async { await last?.value }

    private func run(_ step: [String: Any], _ number: Int) async {
        guard !failed else { return }
        guard generation == ComputerControl.shared.generation else {
            failed = true
            interrupted = true
            return
        }
        let name = step["tool"] as? String ?? "no tool"
        let result: ToolResult = if number > Tools.maxSteps {
            ToolResult(text: "not done: at most \(Tools.maxSteps) steps per call. Send the rest in another call.", isError: true)
        } else if Self.notInBatches.contains(name) || step["tool"] == nil {
            ToolResult(text: "not done: invalid or disallowed tool inside do_steps.", isError: true)
        } else {
            await Tools.$batching.withValue(true) { await Tools.call(name, step["args"] as? [String: Any] ?? [:]) }
        }
        log.append("\(number). \(name): \(result.text)")
        lastStepSettled = result.settled
        interrupted = result.interrupted
        failed = result.isError
        isDoubtful = isDoubtful || result.isDoubtful
    }
}

/// Picks finished steps out of `{"steps": [{…}, {…` while it is still being written.
struct StepReader {
    private var depth = 0, inString = false, escaped = false
    private var readingSteps = false, stopped = false, expectingObject = true
    private var buffer = Data()

    mutating func read(_ piece: String) -> [[String: Any]] {
        var finished: [[String: Any]] = []
        guard !stopped else { return finished }
        for byte in piece.utf8 {
            if !readingSteps {
                // Validate the header once before acting on any object. Other
                // arrays, unusual headers and invalid streams wait for doSteps.
                guard buffer.count < 4096 else { stopped = true; break }
                buffer.append(byte)
                if !inString && depth == 1 && byte == UInt8(ascii: "[") {
                    buffer.append(contentsOf: "]}".utf8)
                    guard let head = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any],
                          let steps = head["steps"] as? [Any], steps.isEmpty else { stopped = true; break }
                    buffer.removeAll(keepingCapacity: true)
                    readingSteps = true
                }
            } else if depth == 2 {
                if byte == 32 || byte == 9 || byte == 10 || byte == 13 { continue }
                if !expectingObject && byte == UInt8(ascii: ",") { expectingObject = true; continue }
                guard expectingObject && byte == UInt8(ascii: "{") else { stopped = true; break }
                buffer.append(byte)
            } else {
                buffer.append(byte)
            }
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                depth += 1
            } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                depth -= 1
                if readingSteps && depth == 2 {
                    guard let step = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any] else { stopped = true; break }
                    finished.append(step)
                    buffer.removeAll(keepingCapacity: true)
                    expectingObject = false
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

    private static let echoCache = NSCache<NSString, NSRegularExpression>()

    /// Splits a terminal's text at the last place `typed` appears: the prompt in front of it, and everything after it. nil if it isn't there.
    static func echo(of typed: String, in text: String) -> (prompt: String, output: String)? {
        let command = typed.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !command.isEmpty else { return nil }
        let re: NSRegularExpression
        if let cached = echoCache.object(forKey: command as NSString) {
            re = cached
        } else {
            // Terminals may break a long command over several lines.
            let pattern = command.map { $0 == " " ? #"\s+"# : NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\n?"#)
            guard let compiled = try? NSRegularExpression(pattern: pattern) else { return nil }
            echoCache.countLimit = 1
            echoCache.setObject(compiled, forKey: command as NSString)
            re = compiled
        }
        guard let match = re.matches(in: text, range: NSRange(text.startIndex..., in: text)).last, let range = Range(match.range, in: text) else { return nil }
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
