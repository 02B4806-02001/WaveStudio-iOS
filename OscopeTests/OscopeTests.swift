//
//  OscopeTests.swift
//  OscopeTests
//
//  Created by lele li on 2026/1/6.
//

import Testing
@testable import Oscope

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
}
