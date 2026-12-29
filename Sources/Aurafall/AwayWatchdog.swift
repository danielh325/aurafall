import Foundation

/// Aurafall started a second time without any interface. It waits on a pipe that breaks when the app quits, crashes or is killed,
/// then locks the Mac if the user had left and lets a closed Mac sleep again.
@MainActor
final class AwayWatchdog {
    enum Word: Equatable {
        case here
        case gone(Float?)   // the brightness to put back

        var line: String { switch self { case .here: "here\n"; case .gone(let level): "gone \(level.map { "\($0)" } ?? "")\n" } }

        init?(_ line: some StringProtocol) {
            let parts = line.split(separator: " ")
            switch parts.first {
            case "here": self = .here
            case "gone": self = .gone(parts.dropFirst().first.flatMap { Float($0) })
            default: return nil
            }
        }
    }

    private nonisolated static let flag = "--away-watchdog"
    /// The app says something every second. One that hangs this long can't lock the Mac any more.
    private static let silence = Duration.seconds(60)
    /// A Mac may stay at a desk for days before somebody puts it into a bag, so it never gives up. After an hour it tries less often.
    private static let releaseEvery = 10.0, oftenFor = 360, laterEvery = 60.0
    private let arguments: [String]
    private var process: Process?, pipe: FileHandle?

    init(arguments: [String] = []) { self.arguments = [Self.flag] + arguments }

    // MARK: In the app

    /// Starts the watchdog if needed and tells it how things stand; nil ends it. False if there is no watchdog now.
    func tell(_ word: Word?) -> Bool {
        guard let word else {
            guard let pipe else { return true }
            _ = write(Word.here, to: pipe)   // nothing left to lock
            try? pipe.close()
            (process, self.pipe) = (nil, nil)
            return true
        }
        if let pipe, process?.isRunning == true, write(word, to: pipe) { return true }
        return start().map { write(word, to: $0) } ?? false
    }

    private func start() -> FileHandle? {
        let new = Process(), input = Pipe()
        new.executableURL = Bundle.main.executableURL
        new.arguments = arguments
        new.standardInput = input
        let end = input.fileHandleForWriting
        // No other child may keep the pipe open after the app has died, and a dead watchdog must not end the app.
        guard fcntl(end.fileDescriptor, F_SETFD, FD_CLOEXEC) != -1, fcntl(end.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return nil }
        do { try new.run() } catch {
            NSLog("Aurafall: couldn't start the away watchdog: \(error)")
            return nil
        }
        try? input.fileHandleForReading.close()
        (process, pipe) = (new, end)
        return end
    }

    private func write(_ word: Word, to pipe: FileHandle) -> Bool {
        do { try pipe.write(contentsOf: Data(word.line.utf8)); return true } catch { return false }
    }

    // MARK: In the watchdog

    /// Runs the watchdog and never returns, if this process was started as one.
    static func runIfAsked(_ arguments: [String] = CommandLine.arguments) {
        guard let at = arguments.firstIndex(of: flag) else {
            #if DEBUG
            rehearseIfAsked(arguments)
            #endif
            return
        }
        for number in [SIGTERM, SIGINT, SIGHUP] { signal(number, SIG_IGN) }   // it ends with the app, not before
        #if DEBUG
        if arguments.count > at + 2, let quiet = Double(arguments[at + 2]) {
            let last = lastWord(silence: .seconds(quiet))
            try? Data(last.line.utf8).write(to: URL(fileURLWithPath: arguments[at + 1]))
            exit(0)
        }
        #endif
        let last = lastWord(silence: silence)
        close(STDIN_FILENO)   // an app that only hung now finds out that it needs a new watchdog
        var mac = AwayHardware.real
        mac.hold = { _ in AwayCalls.letSleepWhenClosed() }   // whatever is written down: the note may not have been saved before a crash
        makeSafe(after: last, mac, heldSince: { AwayCalls.heldSince }, wait: Thread.sleep(forTimeInterval:))
        exit(0)
    }

    /// What the app said last before it ended or went silent.
    nonisolated static func lastWord(from input: Int32 = STDIN_FILENO, silence: Duration) -> Word {
        var last = Word.here, text = "", buffer = [UInt8](repeating: 0, count: 256)
        while true {
            var wait = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, Int32(silence / .milliseconds(1)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return last }
            let count = read(input, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return last }
            text += String(decoding: buffer.prefix(count), as: UTF8.self)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            last = lines.dropLast().reversed().lazy.compactMap { Word($0) }.first ?? last
            text = String(lines.last ?? "")
        }
    }

    /// What the app can't do any more. `wait` blocks for that many seconds.
    static func makeSafe(after last: Word, _ mac: AwayHardware, heldSince: () -> Double, wait: (Double) -> Void) {
        let session = heldSince(), isClosed = { mac.lidClosed() && !mac.docked() }
        var owed: Float?
        if last != .here || isClosed() {
            for check in 0..<Away.lockChecks where !mac.isLocked() {
                if check % Away.lockAgainAfter == 0 { mac.lock() }
                wait(Away.lockCheckEvery / .seconds(1))
            }
            if !mac.isLocked() { mac.sleepDisplay() } else if case .gone(let level) = last { owed = level }   // a Mac that won't lock stays dark
        }
        for tries in 0... {
            if ![0, session].contains(heldSince()) { return }   // away mode is on again
            if let level = owed, mac.setBrightness(level) { owed = nil }
            if mac.hold(.off) {
                if isClosed() { mac.sleepMac() }
                if owed == nil { return }
            }
            wait(tries < oftenFor ? releaseEvery : laterEvery)
        }
    }

    #if DEBUG
    /// For the tests that kill things: for a minute, an app whose user is gone, with a watchdog that only writes its last word to a file.
    /// Prints the process ID of another child, then that of every watchdog it has to start.
    private static func rehearseIfAsked(_ arguments: [String]) {
        guard let at = arguments.firstIndex(of: "--away-rehearsal"), arguments.count > at + 2 else { return }
        guard let other = try? Process.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"]) else { exit(1) }   // a busy Mac can need minutes
        print(other.processIdentifier)
        let watchdog = AwayWatchdog(arguments: Array(arguments[(at + 1)...(at + 2)]))
        var known: pid_t = 0
        for _ in 0..<3000 {
            guard watchdog.tell(.gone(0.5)), let now = watchdog.process?.processIdentifier else { exit(1) }
            if now != known { print(now); fflush(stdout); known = now }
            usleep(100_000)
        }
        exit(0)
    }
    #endif
}
