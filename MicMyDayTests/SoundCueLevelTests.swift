import XCTest
@testable import MicMyDay

@MainActor
final class SoundCueLevelTests: XCTestCase {
    /// The levels every cue was tuned at, as `FeedbackSoundPlayer` sets them:
    /// the three chimes, the two processing sounds and the countdown tick.
    private let tunedLevels: [Float] = [0.55, 0.42, 0.18, 1]

    private func makeStore(_ name: String) -> (SettingsStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let keychain = KeychainStore(service: "SoundCueLevelTests.\(UUID().uuidString)")
        return (SettingsStore(defaults: defaults, keychain: keychain), defaults)
    }

    /// Somebody who never opens the setting must hear exactly what they heard
    /// before it existed.
    func testNormalLeavesEveryCueAtItsTunedLevel() {
        for tuned in tunedLevels {
            XCTAssertEqual(FeedbackSoundPlayer.volume(tuned: tuned, gain: SoundCueLevel.normal.gain), tuned)
        }
    }

    func testTheLevelsAreInTheOrderTheirNamesPromise() {
        XCTAssertLessThan(SoundCueLevel.quiet.gain, SoundCueLevel.normal.gain)
        XCTAssertLessThan(SoundCueLevel.normal.gain, SoundCueLevel.loud.gain)
    }

    /// The players accept a volume above one and distort. Loud has to stop at
    /// full, which the countdown tick already sits at.
    func testNoLevelPushesACuePastFull() {
        for level in SoundCueLevel.allCases {
            for tuned in tunedLevels {
                let volume = FeedbackSoundPlayer.volume(tuned: tuned, gain: level.gain)
                XCTAssertLessThanOrEqual(volume, 1, "\(level) at \(tuned)")
                XCTAssertGreaterThan(volume, 0, "\(level) at \(tuned)")
            }
        }
    }

    /// Loud is only worth offering if the chimes actually get louder, rather
    /// than all of them already being pinned at full.
    func testLoudIsLouderForTheChimes() {
        XCTAssertGreaterThan(FeedbackSoundPlayer.volume(tuned: 0.55, gain: SoundCueLevel.loud.gain), 0.55)
    }

    func testTheChoiceSurvivesARelaunchAndStartsAtNormal() {
        let name = "SoundCueLevelTests.\(UUID().uuidString)"
        let (fresh, defaults) = makeStore(name)
        XCTAssertEqual(fresh.soundCueLevel, .normal)
        fresh.soundCueLevel = .quiet

        let keychain = KeychainStore(service: "SoundCueLevelTests.\(UUID().uuidString)")
        let returning = SettingsStore(defaults: defaults, keychain: keychain)
        XCTAssertEqual(returning.soundCueLevel, .quiet)
        defaults.removePersistentDomain(forName: name)
    }

    /// A value written by a later version, or by hand, must not leave the app
    /// without a level.
    func testAnUnknownStoredLevelFallsBackToNormal() {
        let name = "SoundCueLevelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defaults.set("deafening", forKey: "soundCueLevel")
        let keychain = KeychainStore(service: "SoundCueLevelTests.\(UUID().uuidString)")
        XCTAssertEqual(SettingsStore(defaults: defaults, keychain: keychain).soundCueLevel, .normal)
        defaults.removePersistentDomain(forName: name)
    }
}
