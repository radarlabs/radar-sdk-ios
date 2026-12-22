//
//  RadarLocationManager+SwiftTimers.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

extension RadarLocationManagerSwift {

    /// Schedules the tracking timer `startUpdates` uses. Tests replace it with a fake clock.
    nonisolated(unsafe) static var timerScheduler: RadarTimerScheduling = FoundationTimers()
}

/// Creates the timers the Swift location manager runs on.
protocol RadarTimerScheduling {
    func schedule(after interval: TimeInterval, repeats: Bool, _ block: @escaping @Sendable (Timer) -> Void) -> Timer
}

/// Schedules each timer on the current run loop with `Timer.scheduledTimer`.
struct FoundationTimers: RadarTimerScheduling {
    func schedule(after interval: TimeInterval, repeats: Bool, _ block: @escaping @Sendable (Timer) -> Void) -> Timer {
        Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats, block: block)
    }
}
