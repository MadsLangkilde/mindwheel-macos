import Testing
@testable import KBCore

struct VoiceFloorTests {
    @Test func nothingIsSaidWhileTheUserSpeaksNorUntilTheirTurnIsAnswered() {
        var f = VoiceFloor()
        #expect(f.offer("[Progress] Reading the code", supersedable: true) == "[Progress] Reading the code")
        f.responseStarted()
        f.responseDone()
        f.speechStarted()
        #expect(f.offer("[Answer] Found it") == nil)
        f.speechStopped(replyComes: true)
        #expect(f.release() == nil, "the reply to the user's turn goes first")
        f.responseStarted()
        #expect(f.release() == nil)
        f.responseDone()
        #expect(f.release() == "[Answer] Found it")
        #expect(f.release() == nil)
    }

    @Test func progressThatALaterNoteMakesOldNewsIsDropped() {
        var f = VoiceFloor()
        f.speechStarted()
        _ = f.offer("[Progress] one", supersedable: true)
        _ = f.offer("[Progress] two", supersedable: true)
        _ = f.offer("[Answer] done")
        _ = f.offer("[Progress] three", supersedable: true)
        f.speechStopped(replyComes: false)
        #expect(f.release() == "[Answer] done\n[Progress] three")

        f.speechStarted()
        _ = f.offer("[Progress] a", supersedable: true)
        _ = f.offer("[Progress] b", supersedable: true)
        f.speechStopped(replyComes: false)
        #expect(f.release() == "[Progress] b")
    }

    @Test func aToolRunningOrAReplyUnderWayHoldsNotes() {
        var f = VoiceFloor()
        f.toolStarted()
        #expect(f.offer("[Answer] x") == nil)
        #expect(f.resultCanReply)
        f.toolFinished()
        #expect(f.release() == "[Answer] x")
        f.responseStarted()
        #expect(!f.resultCanReply)
    }

    @Test func aResultThatCameWhileTheUserSpokeGetsItsReplyLater() {
        var f = VoiceFloor()
        f.speechStarted()
        f.owesReply()
        var asked = f.releaseOwedReply()
        #expect(!asked)
        f.speechStopped(replyComes: true)
        f.userTurnLapsed()
        asked = f.releaseOwedReply()
        #expect(asked)
        asked = f.releaseOwedReply()
        #expect(!asked)

        f.owesReply()
        f.responseStarted()
        f.responseDone()
        asked = f.releaseOwedReply()
        #expect(!asked, "the reply to the user's turn covered it")
    }

    @Test func whatTheUserHeardOfAReplyFollowsWhenItsAudioWentOut() {
        var a = SpokenAudio(latency: 0.2)
        a.begin(item: "i1")
        #expect(a.heardMs(at: 0) == 0)
        a.sent(ms: 1000, at: 10)
        a.sent(ms: 1000, at: 10.1)
        #expect(a.playing(at: 11))
        #expect(a.heardMs(at: 10.2) == 0)
        #expect(a.heardMs(at: 10.7) == 500)
        #expect(a.heardMs(at: 20) == 2000)
        #expect(!a.playing(at: 12.3))

        // The next item queues behind what still plays.
        a.begin(item: "i2")
        a.sent(ms: 500, at: 11)
        #expect(a.heardMs(at: 12.2) == 0)
        #expect(a.heardMs(at: 12.45) == 250)
        a.cleared(at: 12.45)
        #expect(!a.playing(at: 12.46))
    }

    @Test func theTranscriptKeepsWhatWasHeard() {
        let text = "I found the bug in the login flow and fixed it."
        #expect(SpokenAudio.heardText(text, heardMs: 2000, totalMs: 2000) == text)
        #expect(SpokenAudio.heardText(text, heardMs: 0, totalMs: 2000) == "")
        let half = SpokenAudio.heardText(text, heardMs: 1000, totalMs: 2000)
        #expect(half == "I found the bug in the…")
        #expect(SpokenAudio.heardText("Hello, there", heardMs: 600, totalMs: 1000) == "Hello…")
    }
}
