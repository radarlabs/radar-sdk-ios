//
//  PublicAPICompat.swift
//  Example
//
//  Compile-time check that SDK types ported to Swift keep the public API they had in Objective-C.
//  Never called. `make ci-build-example` builds this against the public RadarSDK interface only
//  (no `@testable`), so an `internal` init breaks the build.
//

import RadarSDK

@MainActor
private func checkPublicInitializers() {
    // The old RadarAddress.h declared no init, so `RadarAddress()` and `[RadarAddress new]` were public.
    _ = RadarAddress()
    _ = RadarBeacon()
    _ = RadarGeofence()
    _ = RadarInAppMessage()
    _ = RadarInAppMessageDelegate()
    _ = RadarPlace()
    _ = RadarSegment()
    // The old RadarUser.h declared no init for either class, so both were public.
    _ = RadarUser()
    _ = RadarUserLocationInsights()
    // The old RadarEvent.h declared no init, so `RadarEvent()` and `[RadarEvent new]` were public.
    _ = RadarEvent()
}
