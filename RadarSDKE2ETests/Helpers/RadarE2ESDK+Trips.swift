import RadarSDK

extension RadarE2ESDK {
    /// Starts the run's trip to the movement geofences `destinations` name, and passes `completion` the status the SDK called back with.
    func startTrip(to destinations: [String], trackingOptions: RadarTrackingOptions?, completion: @escaping @MainActor (RadarStatus) -> Void) {
        let tag = RadarE2EConfiguration.movementTag
        let only = destinations.count == 1 ? destinations[0] : nil
        let options = RadarTripOptions(
            externalId: RadarE2EConfiguration.tripExternalId(userID: userID), destinationGeofenceTag: only == nil ? nil : tag, destinationGeofenceExternalId: only)
        if only == nil {
            options.legs = destinations.map { RadarTripLeg(destinationGeofenceTag: tag, destinationGeofenceExternalId: $0) }
        }
        Radar.startTrip(options: options, trackingOptions: trackingOptions) { status, _, _ in
            MainActor.assumeIsolated { completion(status) }
        }
    }

    func completeTripLeg(completion: @escaping @MainActor (RadarStatus) -> Void) {
        Radar.updateCurrentTripLeg(status: .completed) { status, _, _, _ in
            MainActor.assumeIsolated { completion(status) }
        }
    }

    func completeTrip(completion: @escaping @MainActor (RadarStatus) -> Void) {
        Radar.completeTrip { status, _, _ in
            MainActor.assumeIsolated { completion(status) }
        }
    }

    func cancelTrip(completion: @escaping @MainActor (RadarStatus) -> Void) {
        Radar.cancelTrip { status, _, _ in
            MainActor.assumeIsolated { completion(status) }
        }
    }
}
