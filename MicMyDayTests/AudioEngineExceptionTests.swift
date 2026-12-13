import AVFoundation
import XCTest
@testable import MicMyDay

final class AudioEngineExceptionTests: XCTestCase {
    private static let teardownObserver = TestHostTeardown()

    override class func setUp() {
        super.setUp()
        _ = teardownObserver
    }

    func testAudioTapExceptionReturnsAnErrorInsteadOfAborting() throws {
        let engine = AVAudioEngine()
        let mixer = engine.mainMixerNode
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        try ObjCException.catching {
            mixer.installTap(onBus: 0, bufferSize: 1_024, format: format) { _, _ in }
        }
        defer { mixer.removeTap(onBus: 0) }
        XCTAssertThrowsError(try ObjCException.catching {
            mixer.installTap(onBus: 0, bufferSize: 1_024, format: format) { _, _ in }
        }) { error in
            XCTAssertEqual((error as NSError).domain, "com.micmyday.AudioEngine")
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("tap"))
        }
    }

    /// The precondition the microphone fallback rests on.
    ///
    /// A device named in the settings that is no longer connected must be
    /// *reported* as unavailable rather than quietly resolved to something
    /// else — that distinction is what lets `AudioRecorder` fall back to the
    /// current default deliberately, and say which microphone it used, instead
    /// of failing every recording until somebody opens Settings.
    ///
    /// Deliberately not a test of the format fix: the mismatch only arises in
    /// the input chain against live hardware, and a mixer node converts
    /// formats instead of raising, so any unit test of it would be testing a
    /// different thing and passing for the wrong reason.
    func testUnknownDeviceIsReportedUnavailableSoFallbackCanDecide() throws {
        let devices = try AudioInputDeviceManager.inputDevices()
        try XCTSkipIf(devices.isEmpty, "No input devices on this machine.")

        XCTAssertThrowsError(
            try AudioInputDeviceManager.resolveInputDevice(uid: "not-a-real-device-uid")
        ) { error in
            guard case .selectedDeviceUnavailable? = error as? AudioInputDeviceError else {
                return XCTFail("expected selectedDeviceUnavailable, got \(error)")
            }
        }

        // And the fallback target itself always resolves.
        let fallback = try AudioInputDeviceManager.resolveInputDevice(uid: nil)
        XCTAssertTrue(fallback.isDefault)
    }

    // MARK: Saying which microphone was used

    /// The commonest way to end up on another microphone: the chosen one is
    /// unplugged. It is then not among the candidates at all, so the Mac's
    /// own input is the first attempt, and that used to go unmentioned.
    func testAnUnpluggedChoiceIsAnnouncedEvenThoughTheFirstAttemptStarted() {
        XCTAssertTrue(AudioRecorder.shouldAnnounce(startedUID: "built-in", attemptIndex: 0, chosenUID: "headset"))
    }

    func testTheChosenMicrophoneStartingIsNotNews() {
        XCTAssertFalse(AudioRecorder.shouldAnnounce(startedUID: "headset", attemptIndex: 0, chosenUID: "headset"))
        // Refused when bound to directly, then opened by the unbound attempt:
        // still the microphone that was chosen.
        XCTAssertFalse(AudioRecorder.shouldAnnounce(startedUID: "headset", attemptIndex: 1, chosenUID: "headset"))
    }

    func testAnotherMicrophoneAfterTheChosenOneRefusedIsAnnounced() {
        XCTAssertTrue(AudioRecorder.shouldAnnounce(startedUID: "built-in", attemptIndex: 1, chosenUID: "headset"))
        XCTAssertTrue(AudioRecorder.shouldAnnounce(startedUID: "usb", attemptIndex: 2, chosenUID: "headset"))
    }

    /// With the choice left to the Mac there is nothing to differ from. It is
    /// said only when the Mac's own input would not start and another did.
    func testWithNoChoiceOnlyAFallbackIsAnnounced() {
        for none in [nil, "", "  "] as [String?] {
            XCTAssertFalse(AudioRecorder.shouldAnnounce(startedUID: "built-in", attemptIndex: 0, chosenUID: none))
            XCTAssertTrue(AudioRecorder.shouldAnnounce(startedUID: "usb", attemptIndex: 1, chosenUID: none))
        }
    }

    func testMicrophoneRecoversAfterEngineStopsAndDeviceChanges() async throws {
        guard ProcessInfo.processInfo.environment["MMD_HARDWARE_TEST"] == "1",
              AudioRecorder.microphoneAuthorizationStatus == .authorized else {
            throw XCTSkip("Opt-in check requiring existing microphone permission.")
        }
        let alternate = try AudioInputDeviceManager.inputDevices().first {
            !$0.isDefault && !$0.isWireless && $0.name.localizedCaseInsensitiveContains("MacBook")
        }
        let recorder = AudioRecorder()
        var recordings: [URL] = []
        defer {
            recorder.cancel()
            for url in recordings { try? FileManager.default.removeItem(at: url) }
        }
        recorder.prewarm(inputDeviceUID: nil)
        for (cycle, uid) in [nil, alternate?.uid, nil, alternate?.uid, nil].enumerated() {
            let audio = XCTestExpectation(description: "Microphone frames in cycle \(cycle)")
            audio.assertForOverFulfill = false
            recorder.onBuffer = { buffer in
                if buffer.frameLength > 0 { audio.fulfill() }
            }
            try await recorder.start(inputDeviceUID: uid)
            await fulfillment(of: [audio], timeout: 8)

            // Simulate Core Audio stopping the graph without recorder.stop().
            let fields = Mirror(reflecting: recorder).children
            let engine = try XCTUnwrap(fields.first { $0.label == "engine" }?.value as? AVAudioEngine)
            if let url = fields.first(where: { $0.label == "outputURL" })?.value as? URL {
                recordings.append(url)
            }
            engine.stop()
        }
    }
}
