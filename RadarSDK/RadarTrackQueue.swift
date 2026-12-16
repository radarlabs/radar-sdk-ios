//
//  RadarTrackQueue.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

// Track requests start one at a time, each after the previous track finishes and a cooldown, so the server sees
// them in order and a burst of location updates doesn't flood it. RadarAPIHelper only sends requests; the client
// decides which requests are tracks and sends them through this queue.
@objc(RadarTrackQueue)
final class RadarTrackQueue: NSObject, Sendable {
    typealias Work = (_ trace: RequestTrace?, _ done: @escaping @Sendable () -> Void) -> Void

    private let jobs: AsyncStream<Job>.Continuation

    override convenience init() {
        self.init(cooldownNanos: 1_000_000_000)
    }

    init(cooldownNanos: UInt64) {
        let (stream, continuation) = AsyncStream<Job>.makeStream()
        jobs = continuation
        Task {
            for await job in stream {
                await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
                    // The client calls its helper on the main actor, as it does for every other request.
                    Task { @MainActor in
                        let waitNanos = DispatchTime.now().uptimeNanoseconds - job.enqueued
                        job.work(job.trace.map { QueuedTrace($0, waitNanos: waitNanos) }) { finished.resume() }
                    }
                }
                try? await Task.sleep(nanoseconds: cooldownNanos)
            }
        }
    }

    deinit { jobs.finish() }

    /// Calls `work` when the previous track is done and its cooldown has passed. `work` must call `done` exactly once,
    /// when its request finishes. It gets `trace` back with the time spent in this queue added to the queue time.
    @objc(enqueueWithTrace:work:)
    func enqueue(trace: RequestTrace?, work: @escaping Work) {
        jobs.yield(Job(enqueued: DispatchTime.now().uptimeNanoseconds, trace: trace, work: work))
    }

    // The queue hands each job to the main actor once.
    private struct Job: @unchecked Sendable {
        let enqueued: UInt64
        let trace: RequestTrace?
        let work: Work
    }
}

// The helper only sees its own start delay, so this adds the wait for earlier tracks to the queue time it reports.
private final class QueuedTrace: NSObject, RequestTrace {
    private let base: RequestTrace
    private let waitNanos: UInt64

    init(_ base: RequestTrace, waitNanos: UInt64) {
        self.base = base
        self.waitNanos = waitNanos
    }

    var traceparent: String? { base.traceparent }

    func requestStarted(url: String, headers: [AnyHashable: Any]?, queueNanos: UInt64) {
        base.requestStarted(url: url, headers: headers, queueNanos: waitNanos + queueNanos)
    }

    func setResendCount(_ count: Int) { base.setResendCount(count) }
    func end(networkError: NSError) { base.end(networkError: networkError) }
    func end(status: RadarStatus) { base.end(status: status) }
}
