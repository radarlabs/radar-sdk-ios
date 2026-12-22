//
//  ManualTimers.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

@testable import RadarSDK

/// A fake clock for `RadarTimerScheduling`. Timers it returns never run on a run loop; `advance(by:)` fires them.
final class ManualTimers: RadarTimerScheduling {
    private struct Scheduled {
        let timer: Timer
        let interval: TimeInterval
        let repeats: Bool
        var fireTime: TimeInterval
    }

    private var now: TimeInterval = 0
    private var isAdvancing = false
    private var scheduled: [Scheduled] = []

    func schedule(after interval: TimeInterval, repeats: Bool, _ block: @escaping @Sendable (Timer) -> Void) -> Timer {
        precondition(interval >= 0, "A timer delay can't be negative, or the clock would run backward")
        precondition(!repeats || interval > 0, "A repeating timer needs an interval above 0, or `advance(by:)` never ends")

        let timer = Timer(timeInterval: interval, repeats: repeats, block: block)
        scheduled.append(Scheduled(timer: timer, interval: interval, repeats: repeats, fireTime: now + interval))
        return timer
    }

    /// Moves the clock forward and fires every valid timer that falls due, earliest first. A repeating timer fires once per
    /// whole interval. A timer the code under test invalidated is dropped without firing.
    func advance(by seconds: TimeInterval) {
        precondition(!isAdvancing, "advance(by:) is not reentrant")
        isAdvancing = true
        defer { isAdvancing = false }

        let target = now + seconds

        while true {
            scheduled.removeAll { !$0.timer.isValid }

            let dueIndices = scheduled.indices.lazy.filter { self.scheduled[$0].fireTime <= target }
            guard let index = dueIndices.min(by: { scheduled[$0].fireTime < scheduled[$1].fireTime }) else {
                break
            }

            let due = scheduled[index]
            now = due.fireTime
            if due.repeats {
                scheduled[index].fireTime += due.interval
            } else {
                scheduled.remove(at: index)
            }
            due.timer.fire()
        }

        now = target
    }
}
