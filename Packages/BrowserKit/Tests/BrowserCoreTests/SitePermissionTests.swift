import Testing
@testable import BrowserCore

@Suite struct SitePermissionTests {
    @Test func aSiteThatHasntAskedHasNoAnswer() {
        #expect(SitePermission.camera.answer(in: [:]) == nil)
        #expect(SitePermission.camera.answer(in: ["motion": true]) == nil)
    }

    @Test(arguments: [true, false]) func anAnswerIsRemembered(allowed: Bool) {
        var answers: [String: Bool] = [:]
        SitePermission.microphone.remember(allowed, in: &answers)
        #expect(SitePermission.microphone.answer(in: answers) == allowed)
        #expect(SitePermission.camera.answer(in: answers) == nil)
    }

    /// A call site often asks for both, then for one of them again.
    @Test func allowingBothAllowsEither() {
        var answers: [String: Bool] = [:]
        SitePermission.cameraAndMicrophone.remember(true, in: &answers)
        #expect(SitePermission.camera.answer(in: answers) == true)
        #expect(SitePermission.microphone.answer(in: answers) == true)
        #expect(SitePermission.motion.answer(in: answers) == nil)
    }

    @Test func allowingEachAllowsBoth() {
        var answers: [String: Bool] = [:]
        SitePermission.camera.remember(true, in: &answers)
        #expect(SitePermission.cameraAndMicrophone.answer(in: answers) == nil)
        SitePermission.microphone.remember(true, in: &answers)
        #expect(SitePermission.cameraAndMicrophone.answer(in: answers) == true)
    }

    /// Someone who won't share both may still share one, so that's asked.
    @Test func refusingBothStillAsksAboutOne() {
        var answers: [String: Bool] = [:]
        SitePermission.cameraAndMicrophone.remember(false, in: &answers)
        #expect(SitePermission.cameraAndMicrophone.answer(in: answers) == false)
        #expect(SitePermission.microphone.answer(in: answers) == nil)
    }

    @Test func allowingBothReplacesAnEarlierNo() {
        var answers = ["camera": false]
        SitePermission.cameraAndMicrophone.remember(true, in: &answers)
        #expect(SitePermission.camera.answer(in: answers) == true)
        #expect(answers == ["cameraAndMicrophone": true])
    }
}
