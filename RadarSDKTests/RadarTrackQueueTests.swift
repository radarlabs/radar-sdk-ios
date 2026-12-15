//
//  RadarTrackQueueTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation
import Testing

@testable import RadarSDK

@Suite struct RadarTrackQueueTests {
    @Test func startsEachTrackAfterThePreviousTrackAndItsCooldown() async {
        let cooldown: UInt64 = 200_000_000
        let queue = RadarTrackQueue(cooldownNanos: cooldown)
        let events = Events()

        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            queue.enqueue(trace: nil) { _, done in
                events.record("start 1")
                Task {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    events.record("done 1")
                    done()
                }
            }
            queue.enqueue(trace: nil) { _, done in
                #expect(Thread.isMainThread)
                events.record("start 2")
                done()
                finished.resume()
            }
        }

        #expect(events.names == ["start 1", "done 1", "start 2"])
        #expect(events.nanos(of: "start 2") - events.nanos(of: "done 1") >= cooldown)
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(name: String, nanos: UInt64)] = []

    func record(_ name: String) {
        lock.withLock { recorded.append((name, DispatchTime.now().uptimeNanoseconds)) }
    }

    var names: [String] { lock.withLock { recorded.map(\.name) } }

    func nanos(of name: String) -> UInt64 {
        lock.withLock { recorded.first { $0.name == name }?.nanos ?? 0 }
    }
}
