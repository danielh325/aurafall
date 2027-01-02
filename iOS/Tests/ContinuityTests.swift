import Foundation
@testable import Jarvis
import Testing

struct ContinuityTests {
    @Test func onlyResumeAfterAnActiveSessionAndPermission() {
        var recovery = MicRecovery.idle
        recovery.interrupt(listening: false)
        recovery.ended(allowed: true)
        #expect(!recovery.pending)
        recovery.interrupt(listening: true)
        let beforeEnd = recovery.beginIfReady(busy: false)
        #expect(!beforeEnd)
        recovery.ended(allowed: false)
        recovery.ended(allowed: true)
        #expect(!recovery.pending)
        let denied = recovery.beginIfReady(busy: false)
        #expect(!denied)
    }

    @Test func endingACallDuringAReplyKeepsExactlyOneRestart() {
        var recovery = MicRecovery.idle
        recovery.interrupt(listening: true)
        recovery.interrupt(listening: false)
        recovery.ended(allowed: true)
        let whileBusy = recovery.beginIfReady(busy: true)
        #expect(!whileBusy)
        #expect(recovery.pending)
        let firstResume = recovery.beginIfReady(busy: false)
        #expect(firstResume)
        recovery.ended(allowed: true)
        let duplicate = recovery.beginIfReady(busy: false)
        #expect(!duplicate)
        for ms in [250, 500, 1000, 2000] {
            let delay = recovery.retryDelay()
            #expect(delay == .milliseconds(ms))
        }
        let retry = recovery.retryDelay()
        #expect(retry == nil)
    }

    @Test func stopDuringRecoveryPreventsLateResume() {
        var recovery = MicRecovery.starting(2)
        recovery.interrupt(listening: true)
        let retry = recovery.retryDelay()
        #expect(retry == nil)
        recovery = .idle
        recovery.ended(allowed: true)
        let afterCancel = recovery.beginIfReady(busy: false)
        #expect(!afterCancel)
        let afterStop = recovery.retryDelay()
        #expect(afterStop == nil)
    }

    @Test func busyRetriesAreShortAndTheFirstEventResetsTheDelay() {
        var link = EventLink()
        let delays = (0..<10).map { _ in link.retry(active: false) }
        #expect(delays == [0.25, 0.5, 1, 2, 4, 8, 16, 30, 30, 30])
        let active = (0..<4).map { _ in link.retry(active: true) }
        #expect(active == [2, 2, 2, 2])
        link.received(at: 20)
        let afterReset = link.retry(active: true)
        #expect(afterReset == 0.25)
    }

    @Test func replaceAStaleEventStreamOncePerGeneration() {
        var link = EventLink()
        let reader = link.generation
        link.received(at: 1)
        #expect(!link.needsRefresh(at: 35, silence: 40, returned: false))
        #expect(link.needsRefresh(at: 41, silence: 40, returned: false))
        #expect(link.needsRefresh(at: 2, silence: 40, returned: true))
        link.reset()
        #expect(reader != link.generation)
        #expect(!link.needsRefresh(at: 44, silence: 40, returned: true))
    }

    @Test func aNetworkChangeRestartsEvenABlockedFirstRead() {
        var link = EventLink()
        link.beganAttempt(at: 10)
        #expect(link.needsRefresh(at: 11, silence: 40, returned: true))
        #expect(!link.needsRefresh(at: 49, silence: 40, returned: false))
        #expect(link.needsRefresh(at: 50, silence: 40, returned: false))
        link.received(at: 51)
        #expect(!link.needsRefresh(at: 52, silence: 40, returned: false))
    }

    @Test func theIslandSeparatesTheMicFromMacWork() throws {
        var ui = Ui(isConnected: true, handsFree: true)
        #expect(ui.activity?.step == .standby)
        #expect(ui.activity?.canEndHandsFree == true)
        ui.isSpeaking = true
        #expect(ui.activity?.step == .speaking)
        ui.isSpeaking = false
        ui.state = MacState(phase: .confirming, label: "Secret", confirm: Confirm(id: "c", what: "Secret", secondsLeft: 5))
        #expect(ui.activity?.step == .working)
        ui.state?.confirm?.secondsLeft = nil
        #expect(ui.activity?.step == .approval)
        ui.isConnected = false
        #expect(ui.activity?.step == .reconnecting)
        ui.handsFree = false
        ui.pausedForCall = true
        let paused = try #require(ui.activity)
        #expect(paused.step == .paused)
        #expect(paused.canEndHandsFree)
        let encoded = try JSONEncoder().encode(paused)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("Secret"))
        ui.pausedForCall = false
        #expect(ui.activity == nil)
        ui.isListening = true
        #expect(ui.activity?.step == .listening)
        #expect(ui.activity?.canEndHandsFree == false)
    }
}

#if os(iOS)
import AVFAudio

extension ContinuityTests {
    @Test @MainActor func interruptionsRespectTheSystemResumeFlag() {
        let center = NotificationCenter()
        let sound = Sound(center: center)
        var events = [String]()
        sound.onLoss = { if $0 { events.append("pause") } }
        sound.onResume = { events.append($0 ? "resume" : "stay off") }
        func post(_ kind: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions = []) {
            center.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
                AVAudioSessionInterruptionTypeKey: kind.rawValue,
                AVAudioSessionInterruptionOptionKey: options.rawValue
            ])
        }
        center.post(name: AVAudioSession.interruptionNotification, object: nil)
        post(.began)
        post(.ended)
        post(.began)
        post(.ended, options: .shouldResume)
        #expect(events == ["pause", "stay off", "pause", "resume"])
    }
}
#endif
