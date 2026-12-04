import XCTest
@testable import Lensline

final class ScriptMatcherTests: XCTestCase {
    let script = """
    Thanks for joining, everyone. Three quick updates before we open it up. \
    First, the new onboarding is live, and setup time is down by half. \
    Second, the beta moves to next Thursday, so there is time for one more round of testing. \
    And last, thank you to everyone who sent feedback. Keep it coming. Okay, questions?
    """

    func words(_ s: String) -> [String] { TextTokenizer.words(in: s) }

    /// Feeds speech one word at a time, as partial results do.
    func speak(_ m: inout ScriptMatcher, _ spoken: String, into transcript: inout [String]) {
        for w in words(spoken) {
            transcript.append(w)
            m.update(transcript: transcript)
        }
    }

    func testFollowsWordByWord() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining everyone three quick updates", into: &t)
        XCTAssertEqual(m.position, 7)
        speak(&m, "before we open it up", into: &t)
        XCTAssertEqual(m.position, 12)
    }

    func testPauseKeepsPlace() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining everyone", into: &t)
        let p = m.position
        for _ in 0..<20 { m.update(transcript: t) }   // no new words for a while
        XCTAssertEqual(m.position, p)
    }

    func testToleratesMisheardWords() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joyning everyone tree quick update before we open", into: &t)
        XCTAssertEqual(m.position, 10)
    }

    func testFindsPlaceAfterSkippingASentence() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining everyone", into: &t)
        // Skip the "Second, ..." sentence entirely.
        speak(&m, "And last thank you to everyone who sent feedback", into: &t)
        let target = words("Thanks for joining, everyone. Three quick updates before we open it up. First, the new onboarding is live, and setup time is down by half. Second, the beta moves to next Thursday, so there is time for one more round of testing. And last, thank you to everyone who sent feedback").count
        XCTAssertEqual(m.position, target)
    }

    func testSkipsFirstSentenceFromStart() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "First the new onboarding is live", into: &t)
        XCTAssertEqual(m.position, words("Thanks for joining, everyone. Three quick updates before we open it up. First, the new onboarding is live").count)
    }

    func testIgnoresUnrelatedTalk() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining", into: &t)
        let p = m.position
        speak(&m, "sorry my cat walked over the keyboard hold on", into: &t)
        XCTAssertEqual(m.position, p)
    }

    func testRereadGoesBack() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining everyone three quick updates before we open it up first the new onboarding is live and setup time is down by half", into: &t)
        let far = m.position
        speak(&m, "three quick updates before we", into: &t)
        XCTAssertLessThan(m.position, far)
        XCTAssertEqual(m.position, words("Thanks for joining, everyone. Three quick updates before we").count)
    }

    func testManualJumpIgnoresOldWords() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining everyone three quick updates before we open it up", into: &t)
        m.jump(to: 40)
        m.update(transcript: t)
        XCTAssertEqual(m.position, 40)
    }

    func testNewTranscriptTask() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining everyone", into: &t)
        m.beginNewTranscript()
        t = []
        speak(&m, "three quick updates", into: &t)
        XCTAssertEqual(m.position, 7)
    }

    func testCountsHeardWords() {
        let w = words(script)
        var m = ScriptMatcher(words: w)
        var t: [String] = []
        speak(&m, "Thanks for joining everyone", into: &t)
        XCTAssertEqual(Set(m.heard), Set(0..<4))
    }

    func testChineseTokens() {
        XCTAssertGreaterThan(TextTokenizer.tokens(in: "大家好，欢迎参加今天的会议。").count, 3)
    }

    func testNormalize() {
        XCTAssertEqual(TextTokenizer.normalize("Café,"), "cafe")
        XCTAssertEqual(TextTokenizer.normalize("Don't"), "dont")
    }
}
