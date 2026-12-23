//
//  PublicAPICompat.swift
//  Example
//
//  Compile-time check that SDK types ported to Swift keep the public API they had in Objective-C.
//  Never called. `make ci-build-example` builds this against the public RadarSDK interface only
//  (no `@testable`), so an `internal` init breaks the build.
//

import RadarSDK

// Not on the main actor, so this fails to compile if a model that apps create on any thread becomes
// main-actor isolated by mistake.
private func checkPublicInitializers() {
    // The old RadarAddress.h declared no init, so `RadarAddress()` and `[RadarAddress new]` were public.
    _ = RadarAddress()
    _ = RadarBeacon()
    _ = RadarGeofence()
    _ = RadarInAppMessage()
    _ = RadarPlace()
    _ = RadarSegment()
    // The old RadarUser.h declared no init for either class, so both were public.
    _ = RadarUser()
    _ = RadarUserLocationInsights()
    // The old RadarEvent.h declared no init, so `RadarEvent()` and `[RadarEvent new]` were public.
    _ = RadarEvent()
}

// Separate from the models because the delegate does UI work, so its `init()` is main-actor isolated
// and a nonisolated function can't call it.
@MainActor
private func checkMainActorInitializers() {
    _ = RadarInAppMessageDelegate()
}
