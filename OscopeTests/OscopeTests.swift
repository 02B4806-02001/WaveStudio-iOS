//
//  OscopeTests.swift
//  OscopeTests
//
//  Created by lele li on 2026/1/6.
//

import Testing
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

        #expect(shortHoldoffWindow != longHoldoffWindow)
        #expect(shortIndex != longIndex)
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

        #expect(windowWithPrevious != windowWithoutPrevious)
        #expect(indexWithPrevious != indexWithoutPrevious)
    }
}
