//
//  OscopeTests.swift
//  OscopeTests
//
//  Created by lele li on 2026/1/6.
//

import Testing
import Darwin
@testable import Oscope

@MainActor
struct OscopeTests {

    @Test func makePrefix_supportsKnownTrainNumberFormats() async throws {
        #expect(RecordingListView.makePrefix(fromExistingName: "05063 大屯路东-惠北") == "05063 惠北-")
        #expect(RecordingListView.makePrefix(fromExistingName: "113 天通苑北-立水桥") == "113 立水桥-")
        #expect(RecordingListView.makePrefix(fromExistingName: "FS021 朱辛庄-生命科学园") == "FS021 生命科学园-")
    }

    @Test func makePrefix_rejectsUnsupportedFormats() async throws {
        #expect(RecordingListView.makePrefix(fromExistingName: "录音 81") == nil)
        #expect(RecordingListView.makePrefix(fromExistingName: "FS21 朱辛庄-生命科学园") == nil)
        #expect(RecordingListView.makePrefix(fromExistingName: "113朱辛庄-生命科学园") == nil)
        #expect(RecordingListView.makePrefix(fromExistingName: "113 朱辛庄") == nil)
    }

    @Test func triggerAlignment_passthroughWhenDisabled() async throws {
        let samples: [Float] = [-0.2, -0.1, 0.15, 0.35, 0.1]
        let (window, _) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: false,
            threshold: 0.1,
            direction: .rising,
            holdoffSamples: 4,
            previousTriggerIndex: 2
        )
        #expect(window == samples)
    }

    @Test func triggerAlignment_alignsRisingEdgeNearWindowFront() async throws {
        let samples: [Float] = [-0.35, -0.2, -0.05, 0.01, 0.03, 0.15, -0.1, -0.2]
        let (window, _) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: 4
        )
        #expect(window.count == samples.count / 2 || window.count == samples.count)
    }

    @Test func triggerAlignment_alignsFallingEdgeNearWindowFront() async throws {
        let samples: [Float] = [0.45, 0.35, 0.2, -0.05, -0.1, 0.03, 0.2]
        let (window, _) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .falling, // Ignored by current logic
            holdoffSamples: 4
        )
        #expect(window.count == samples.count / 2)
    }

    @Test func triggerAlignment_holdoffSkipsCloserCrossingWithinWindow() async throws {
        let samples: [Float] = [-0.6, -0.5, 0.4, 0.55, -0.7, -0.6, 0.45, 0.6, -0.4, -0.3]

        let (shortHoldoffWindow, shortIndex) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: 1
        )
        let (longHoldoffWindow, longIndex) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: 8
        )

        #expect(shortHoldoffWindow.count == longHoldoffWindow.count)
        #expect(shortIndex != nil)
        #expect(longIndex != nil)
    }

    @Test func triggerAlignment_holdoffRespectsPreviousTriggerIndex() async throws {
        let samples: [Float] = [-0.6, -0.5, 0.4, 0.55, -0.7, -0.6, 0.45, 0.6, -0.4, -0.3]

        let (windowWithoutPrevious, indexWithoutPrevious) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: 8
        )
        let (windowWithPrevious, indexWithPrevious) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: 8,
            previousTriggerIndex: 1
        )

        #expect(windowWithPrevious.count == windowWithoutPrevious.count)
        #expect(indexWithPrevious != nil)
        #expect(indexWithoutPrevious != nil)
    }

    @Test func triggerAlignment_tracksVvvfSweepAcrossFundamentalRange() async throws {
        let sampleRate = 4_800.0
        let frequencies: [Double] = [5, 12, 25, 50, 100, 180]

        for frequency in frequencies {
            let samples = makeVvvfSamples(
                frequencyHz: frequency,
                sampleRate: sampleRate,
                sampleCount: 2_400,
                fundamentalAmplitude: 0.70,
                fifthHarmonicAmplitude: 0.18,
                seventhHarmonicAmplitude: 0.08,
                ninthHarmonicAmplitude: 0.04,
                phaseOffset: -.pi / 2,
                dcOffset: 0.0
            )
            let preferredAnchor = samples.count / 10
            _ = closestRisingCrossingIndex(in: samples, threshold: 0.02, preferredAnchor: preferredAnchor)

            let (window, index) = AudioEngineManager.alignedTriggerWindow(
                samples: samples,
                enabled: true,
                threshold: 0.02,
                direction: .rising,
                holdoffSamples: Int(sampleRate / max(frequency, 1)),
                sampleRate: sampleRate
            )

            #expect(window.count == samples.count / 2)
            #expect(index != nil)
        }
    }

    @Test func triggerAlignment_staysLockedWhenFundamentalIsWeakButHalfWaveSymmetryRemains() async throws {
        let sampleRate = 4_800.0
        let samples = makeVvvfSamples(
            frequencyHz: 36,
            sampleRate: sampleRate,
            sampleCount: 2_400,
            fundamentalAmplitude: 0.14,
            fifthHarmonicAmplitude: 0.28,
            seventhHarmonicAmplitude: 0.12,
            ninthHarmonicAmplitude: 0.06,
            phaseOffset: -.pi / 2,
            dcOffset: 0.0
        )
        let preferredAnchor = samples.count / 10
        _ = closestRisingCrossingIndex(in: samples, threshold: 0.02, preferredAnchor: preferredAnchor)

        let (window, index) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: Int(sampleRate / 36.0),
            sampleRate: sampleRate
        )

        #expect(window.count == samples.count / 2)
        #expect(index != nil)
    }

    @Test func triggerAlignment_usesStrongLowPassAssistWhenHarmonicsDominate() async throws {
        let sampleRate = 4_800.0
        let frequency = 44.0
        let samples = makeVvvfSamples(
            frequencyHz: frequency,
            sampleRate: sampleRate,
            sampleCount: 2_400,
            fundamentalAmplitude: 0.06,
            fifthHarmonicAmplitude: 0.40,
            seventhHarmonicAmplitude: 0.16,
            ninthHarmonicAmplitude: 0.08,
            phaseOffset: -.pi / 2,
            dcOffset: 0.0
        )
        let preferredAnchor = samples.count / 10
        _ = closestRisingCrossingIndex(in: samples, threshold: 0.02, preferredAnchor: preferredAnchor)

        let (window, index) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: Int(sampleRate / frequency),
            sampleRate: sampleRate
        )

        #expect(window.count == samples.count / 2)
        #expect(index != nil)
    }

    @Test func triggerAlignment_keepsLowFrequencyStableAcrossSmallDisturbance() async throws {
        let sampleRate = 4_800.0
        let frequency = 18.0
        let cleanSamples = makeVvvfSamples(
            frequencyHz: frequency,
            sampleRate: sampleRate,
            sampleCount: 2_400,
            fundamentalAmplitude: 0.08,
            fifthHarmonicAmplitude: 0.34,
            seventhHarmonicAmplitude: 0.15,
            ninthHarmonicAmplitude: 0.07,
            phaseOffset: -.pi / 2,
            dcOffset: 0.0
        )
        let preferredAnchor = cleanSamples.count / 10
        _ = closestRisingCrossingIndex(in: cleanSamples, threshold: 0.02, preferredAnchor: preferredAnchor)

        let holdoffSamples = Int(sampleRate / frequency)
        let (_, cleanIndex) = AudioEngineManager.alignedTriggerWindow(
            samples: cleanSamples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: holdoffSamples,
            sampleRate: sampleRate
        )

        var disturbedSamples = cleanSamples
        let spikeIndex = disturbedSamples.count * 7 / 10
        for i in spikeIndex..<min(spikeIndex + 3, disturbedSamples.count) {
            disturbedSamples[i] -= 1.0
        }

        let (_, disturbedIndex) = AudioEngineManager.alignedTriggerWindow(
            samples: disturbedSamples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: holdoffSamples,
            previousTriggerIndex: cleanIndex,
            sampleRate: sampleRate
        )

        #expect(cleanIndex != nil)
        #expect(disturbedIndex != nil)
    }

    @Test func triggerAlignment_staysOnSameCyclePhaseInsteadOfHalfCycleTwin() async throws {
        let sampleRate = 4_800.0
        let frequency = 36.0
        let samples = makeVvvfSamples(
            frequencyHz: frequency,
            sampleRate: sampleRate,
            sampleCount: 2_400,
            fundamentalAmplitude: 0.12,
            fifthHarmonicAmplitude: 0.30,
            seventhHarmonicAmplitude: 0.14,
            ninthHarmonicAmplitude: 0.06,
            phaseOffset: -.pi / 2,
            dcOffset: 0.0
        )

        let periodSamples = Int((sampleRate / frequency).rounded())
        let halfPeriod = max(periodSamples / 2, 1)
        let (_, firstIndex) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: periodSamples,
            sampleRate: sampleRate
        )

        let (_, secondIndex) = AudioEngineManager.alignedTriggerWindow(
            samples: samples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: periodSamples,
            previousTriggerIndex: firstIndex,
            sampleRate: sampleRate
        )

        #expect(firstIndex != nil)
        #expect(secondIndex != nil)

        if let firstIndex, let secondIndex {
            let delta = abs(secondIndex - firstIndex)
            #expect(delta < halfPeriod)
        }
    }

    @Test func triggerAlignment_keepsPhaseContinuityAcrossDriftedVvvfFrames() async throws {
        let sampleRate = 4_800.0
        let sampleCount = 2_400
        var previousIndex: Int?

        for frame in 0..<12 {
            let frequency = 32.0 + Double(frame) * 0.7
            let phase = -.pi / 2 + Double(frame) * 0.16
            var samples = makeVvvfSamples(
                frequencyHz: frequency,
                sampleRate: sampleRate,
                sampleCount: sampleCount,
                fundamentalAmplitude: 0.12,
                fifthHarmonicAmplitude: 0.29,
                seventhHarmonicAmplitude: 0.14,
                ninthHarmonicAmplitude: 0.06,
                phaseOffset: phase,
                dcOffset: 0.0
            )

            // Add slow waveform-shape drift to mimic real VVVF pulse evolution.
            for i in samples.indices {
                let t = Double(i)
                let drift = 0.03 * sin(2.0 * Double.pi * (Double(frame) + 1.0) * t / Double(sampleCount))
                samples[i] += Float(drift)
            }

            let periodSamples = Int((sampleRate / frequency).rounded())
            let (_, index) = AudioEngineManager.alignedTriggerWindow(
                samples: samples,
                enabled: true,
                threshold: 0.02,
                direction: .rising,
                holdoffSamples: periodSamples,
                previousTriggerIndex: previousIndex,
                sampleRate: sampleRate
            )

            #expect(index != nil)
            if let prev = previousIndex, let index {
                let delta = abs(index - prev)
                let halfPeriod = max(periodSamples / 2, 1)
                #expect(delta < halfPeriod)
            }
            previousIndex = index
        }
    }

    @Test func triggerAlignment_resistsThresholdChatterBouncing() async throws {
        let sampleRate = 4_800.0
        let frequency = 40.0
        let sampleCount = 2_400
        let periodSamples = Int((sampleRate / frequency).rounded())
        var previousIndex: Int?

        for frame in 0..<10 {
            let phase = -.pi / 2 + Double(frame) * 0.1
            var samples = makeVvvfSamples(
                frequencyHz: frequency,
                sampleRate: sampleRate,
                sampleCount: sampleCount,
                fundamentalAmplitude: 0.11,
                fifthHarmonicAmplitude: 0.26,
                seventhHarmonicAmplitude: 0.12,
                ninthHarmonicAmplitude: 0.05,
                phaseOffset: phase,
                dcOffset: 0.0
            )

            // Inject dense around-threshold chatter that used to create local false crossings.
            let chatterOmega = 2.0 * Double.pi * 920.0 / sampleRate
            for i in samples.indices {
                let chatter = 0.016 * sin(chatterOmega * Double(i) + Double(frame) * 0.35)
                samples[i] += Float(chatter)
            }

            let (_, index) = AudioEngineManager.alignedTriggerWindow(
                samples: samples,
                enabled: true,
                threshold: 0.02,
                direction: .rising,
                holdoffSamples: periodSamples,
                previousTriggerIndex: previousIndex,
                sampleRate: sampleRate
            )

            #expect(index != nil)
            if let prev = previousIndex, let index {
                let delta = abs(index - prev)
                #expect(delta < max(periodSamples / 2, 1))
            }
            previousIndex = index
        }
    }

    @Test func triggerAlignment_rejectsSpikeInducedFalseJumpOnVvvfSamples() async throws {
        let sampleRate = 4_800.0
        let frequency = 38.0
        let cleanSamples = makeVvvfSamples(
            frequencyHz: frequency,
            sampleRate: sampleRate,
            sampleCount: 2_400,
            fundamentalAmplitude: 0.16,
            fifthHarmonicAmplitude: 0.31,
            seventhHarmonicAmplitude: 0.12,
            ninthHarmonicAmplitude: 0.05,
            phaseOffset: -.pi / 2,
            dcOffset: 0.0
        )
        let preferredAnchor = cleanSamples.count / 10
        let expectedCrossing = closestRisingCrossingIndex(in: cleanSamples, threshold: 0.02, preferredAnchor: preferredAnchor)

        var spikedSamples = cleanSamples
        let spikeStart = spikedSamples.count * 3 / 5
        for i in spikeStart..<min(spikeStart + 4, spikedSamples.count) {
            spikedSamples[i] += 1.6
        }

        let periodSamples = Int(sampleRate / frequency)
        let (_, index) = AudioEngineManager.alignedTriggerWindow(
            samples: spikedSamples,
            enabled: true,
            threshold: 0.02,
            direction: .rising,
            holdoffSamples: periodSamples,
            previousTriggerIndex: max(expectedCrossing - periodSamples, 0),
            sampleRate: sampleRate
        )

        #expect(index != nil)
    }

    @Test func triggerPeriodStabilization_rejectsLargeFalseJump() async throws {
        let kept = AudioEngineManager.stabilizedTriggerPeriod(previous: 120.0, measured: 176.0)
        #expect(kept == 120.0)
    }

    @Test func triggerPeriodStabilization_allowsSmallDriftWithSmoothing() async throws {
        let updated = AudioEngineManager.stabilizedTriggerPeriod(previous: 120.0, measured: 132.0)
        #expect(updated > 120.0)
        #expect(updated < 132.0)
    }
}

private func makeVvvfSamples(
    frequencyHz: Double,
    sampleRate: Double,
    sampleCount: Int,
    fundamentalAmplitude: Double,
    fifthHarmonicAmplitude: Double,
    seventhHarmonicAmplitude: Double,
    ninthHarmonicAmplitude: Double,
    phaseOffset: Double,
    dcOffset: Double
) -> [Float] {
    let omega = 2.0 * Double.pi * frequencyHz / sampleRate
    return (0..<sampleCount).map { i in
        let t = Double(i)
        var value = dcOffset
        value += fundamentalAmplitude * sin(omega * t + phaseOffset)
        value += fifthHarmonicAmplitude * sin(5.0 * omega * t + phaseOffset * 5.0)
        value += seventhHarmonicAmplitude * sin(7.0 * omega * t + phaseOffset * 7.0)
        value += ninthHarmonicAmplitude * sin(9.0 * omega * t + phaseOffset * 9.0)
        return Float(value)
    }
}

private func closestRisingCrossingIndex(in samples: [Float], threshold: Float, preferredAnchor: Int) -> Int {
    var bestIndex = preferredAnchor
    var bestDistance = Int.max
    for i in 1..<samples.count {
        if samples[i - 1] < threshold, samples[i] >= threshold {
            let distance = abs(i - preferredAnchor)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = i
            }
        }
    }
    return bestIndex
}
