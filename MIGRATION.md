# Migration guides

## 4.0.x to 4.1.0

### Public API changes

- `RadarInitializeOptions.trackVerifiedAutoFailover` is removed. Failover is now always on for every request. Remove the option from your code. Swift and Objective-C code that sets it no longer compiles.
- Options saved by an older SDK version, and dictionaries from wrapper SDKs that still send the `trackVerifiedAutoFailover` key, still work. The SDK ignores the key.
- Before 3.45.0, failover was off by default. If you upgrade from 3.44.x or earlier, or if you set the option to `false`, `trackVerified()` can now send requests to the secondary verified host, `api-verified.radar.com`. If your app limits which hosts it can reach or pins certificates, allow this host.

### Verified tracking

- `Radar.startTrackingVerified()` supports JWS and JWE responses only. Receiving an ID response while verified tracking is active stops tracking and reports `.errorBadRequest` through `RadarDelegate.didFail(status:)`, without delivering the token. This also applies to an explicit `Radar.trackVerified()` call made while verified tracking is active; its completion handler receives `.errorBadRequest` and a `nil` token. Standalone `Radar.trackVerified()` calls with verified tracking stopped, and `Radar.revealRisk()` calls, continue to support ID responses.

### Verified tracking with App Attest assertions

- Verified tracking requests can authenticate with an App Attest assertion from a key the device attested once, instead of attesting on every request. This requires both this `RadarSDK` version and a `RadarSDKFraud` version that supports App Attest assertions.
- `RadarSDKFraud` can still be updated without updating `RadarSDK`. With an older `RadarSDK`, requests are encrypted as before but carry no assertion, so they only pass projects that still use per-request App Attest.

## 3.46.x to 4.0.0

### Public API changes

- `RadarRevealRiskToken.risk`, `network`, and `device` are now optional. Update Swift callers to use optional chaining or unwrapping.
- `RadarEvent.location` and `RadarEvent.actualCreatedAt` are now optional. Conversion events may omit these fields, so callers must handle `nil`.
- `RadarEvent` is now declared in Swift and is `final`, so it can no longer be subclassed. Objective-C callers accessing its properties must import the whole SDK with `@import RadarSDK;` or `#import <RadarSDK/RadarSDK.h>` instead of importing only `RadarEvent.h`.

### Verified tracking and Reveal Risk responses

`RadarVerifiedLocationToken` and `RadarRevealRiskToken` now expose a `format` property of type `RadarResponseFormat`. The response format is configured on the Radar project:

| Format | Response | Backend handling |
| --- | --- | --- |
| `.jws` | Legacy full plaintext response, with a signed token when signing is configured | Preserve the existing integration and verify signed tokens on the backend |
| `.jwe` | Encrypted token and clear response metadata | Decrypt and verify the token on the backend |
| `.id` | Evaluation `_id` | Retrieve the result on the backend using a secret API key |

- For JWE and ID responses, Track's `user`, `events`, and `failureReasons`, and Reveal's `risk`, `network`, and `device`, are `nil`. These fields are also omitted from the SDK's response dictionaries.
- For ID responses, `token` and expiration fields are unavailable. `RadarVerifiedLocationToken.expiresIn` is `0` and `passed` is `false`; these are placeholders, not the evaluation result.
- Forward the available `token` and `_id` fields to your backend. Move decisions based on user, event, beacon, or risk fields to the backend when using JWE or ID. The SDK does not decrypt JWE tokens, and client-side `passed` values must not be used as authorization decisions without backend verification.

Existing legacy full responses and ordinary `trackOnce` / `startTracking` responses remain supported.

## 3.43.x to 3.44.0

- Verified tracking and reveal-risk requests now encrypt the complete request body. Apps using these features must update `RadarSDKFraud` alongside `RadarSDK` to a compatible version that supports encrypted requests. Regular tracking does not require the Fraud SDK.
- A missing or incompatible Fraud SDK returns `RadarStatusErrorPlugin` (`.errorPlugin` in Swift), with additional diagnostic logging.
- If payload preparation or encryption fails, the request stops without sending a plaintext fallback.

## 3.41.0 to 3.42.0

These models are now declared in Swift: `RadarChain`, `RadarCoordinate`, `RadarCircleGeometry`, `RadarPolygonGeometry`, `RadarFraud`, `RadarInitializeOptions`, `RadarOperatingHours`, `RadarRevealRiskToken` (and its nested types), `RadarRoute`, `RadarRouteDistance`, `RadarRouteDuration`, `RadarRouteGeometry`, `RadarRouteModeUtils`, `RadarTimeZone`, `RadarTrip`, `RadarTripLeg`, `RadarTripOptions`, and `RadarTripOrder`. Their properties and methods keep the same names and types in Swift and Objective-C.

- Import the whole SDK: `import RadarSDK` in Swift, and `@import RadarSDK;` or `#import <RadarSDK/RadarSDK.h>` in Objective-C. Objective-C files that import a single header, such as `#import <RadarSDK/RadarUser.h>`, and then use one of the models above (for example `user.trip.status`) must import the whole SDK instead.
- Models the SDK returns (`RadarTrip`, `RadarTripOrder`, `RadarChain`, `RadarCoordinate`, `RadarFraud`, `RadarTimeZone`, `RadarOperatingHours`, the geofence geometries, the route types, and the Reveal Risk types) can no longer be created with a plain `init`/`new` or subclassed. Initializers that take arguments, such as `RadarCoordinate(coordinate:)`, are unchanged. Models you create, such as `RadarTripOptions`, `RadarTripLeg`, and `RadarInitializeOptions`, are unchanged.
- `RadarSdkConfiguration` is no longer public. It holds server-provided SDK settings and was never meant for app use.
- The Swift-only `RadarRoute` struct added in 3.41.0 is replaced by the `RadarRoute` class returned in `RadarRoutes`.

## 3.40.x to 3.41.x

- The minimum supported iOS version is now 15.0. Raise your app's deployment target to iOS 15 or later before upgrading. Apps that must support iOS 13 or 14 should remain on an earlier SDK release.

## 3.20.x to 3.21.x
- The `Radar.searchPlaces()` method now expects an additional parameter `countryCodes` to filter results by country. See [documentation](https://radar.com/documentation/sdk/ios#search).

## 3.12.x to 3.13.x
-  The `Radar.trackVerified()` method now returns `token: RadarVerifiedLocationToken`, which includes `user`, `events`, `token,`, `expiresAt`, `expiresIn`, and `passed`. The `Radar.trackVerifiedToken()` method has been removed, since `Radar.trackVerified()` now returns a signed JWT.

```swift
// 3.13.x
Radar.trackVerified { (status, token) in
  if token?.passed == true {
    // allow access to feature, send token to server for validation
  } else {
    // deny access to feature, show error message
  }
}

// 3.12.x 
Radar.trackVerified { (status, location, events, user) in
  if user?.fraud?.passed == true &&
    user?.country?.allowed == true &&
    user?.state?.allowed == true {
    // allow access to feature
  } else {
    // deny access to feature, show error message
  }
}

Radar.trackVerifiedToken { (status, token) in
  // send token to server for validation
}
```

## 3.11.x to 3.12.x
- The `RadarDelegate` interface has been changed to add a `didUpdateLocationPermissionStatus()` method.

## 3.9.x to 3.10.x
- The `Radar.searchGeofences()` methods have been changed to `Radar.searchGeofences(completionHandler:)` and `Radar.searchGeofences(near:radius:tags:metadata:limit:includeGeometry:completionHandler:)`. Use `includeGeometry` to include full geometry of the geofence. Set `radius` to `-1` to search for geofences without a radius limit. 

## 3.8.x to 3.9.x
- The `Radar.autocomplete(query:near:layers:limit:country:expandUnits:completionHandler:)` method is now `Radar.autocomplete(query:near:layers:limit:country:mailable:completionHandler:)`.
      - `expandUnits` has been deprecated and will always be true regardless of value passed in.

## 3.6.x to 3.7.x
- Custom events have been renamed to conversions.
      - `Radar.sendEvent(customType:metadata:completionHandler:)` is now `Radar.logConversion(name:metadata:completionHandler)`.
      - `Radar.logConversion(name:revenue:metadata:callback:)` has been added.
      - `Radar.sendEvent(customType:metadata:location:callback:)` has been removed.
      - `RadarSendEventCompletionHandler(status, location, events, user)` is now `RadarLogConversionCompletionHandler(status, event)`.
            - `location` and `user` are no longer available, and only the conversion event is returned as `event` instead of a coalesced list of events.
      - On `RadarEvent`, `customType` is now `conversionName`, and `RadarEventType.custom` is now `RadarEventType.conversion`.

```swift
// 3.7.x
let metadata = ["foo": "bar"]

Radar.logConversion(name: "conversion_event", metadata: metadata) { (status, event) in
    let conversionName = event?.conversionName // should be "conversion_event"
    let conversionType = event?.type // should be RadarEventType.conversion
}

Radar.logConversion(name: "conversion_with_revenue", revenue: 0.2, metadata: metadata) { (status, event) in
    let revenue = event?.metadata?["revenue"] // should be 0.2
}
```

```swift
// 3.6.x
let metadata = ["foo": "bar"]

Radar.sendEvent(customType: "custom_event", metadata: metadata) { (status, location, events, user) in

}

// sendEvent() with location no longer exists in 3.7.0
Radar.sendEvent(customType: "event_with_location", location: CLLocation(...), metadata: metadata) { (status, location, events, user) in

}
```

## 3.1.x to 3.2.x

- The SDK is now distributed as a `.xcframework` file instead of a `.framework` file.
- A few methods have been renamed to avoid false positive App Store rejections for private APIs.
  - On `RadarTrackingOptions`, presets now begin with `preset`. `RadarTrackingOptions.continuous` is now `RadarTrackingOptions.presetContinuous`, `RadarTrackingOptions.responsive` is now `RadarTrackingOptions.presetResponsive`, and `RadarTrackingOptions.efficient` is now `RadarTrackingOptions.presetEfficient`.
  - On `RadarTrackingOptions`, `trackingOptions.sync` is now `trackingOptions.syncLocations`.
  - On `RadarTripOptions`, `initWithExternalId:` is now `initWithExternalId:destinationGeofenceTag:destinationGeofenceExternalId:`.
  - On `RadarBeacon`, `RadarGeofence`, and `RadarUser`, `_description` is now `__description`.
  - On `RadarPolygonGeometry`, `coordinates` is now `_coordinates`.
  - On `Radar`, `stringForSource:` is now `stringForLocationSource:`.
- `RadarTripCompletionHandler` now returns `trip` and `events` on calls to `Radar.startTrip()`, `Radar.updateTrip()`, `Radar.completeTrip()`, and `Radar.cancelTrip()`.
- On `RadarDelegate`, `user` is now optional on `didReceiveEvents:user:`. `user` will be `nil` when events are delivered from calls to `Radar.startTrip()`, `Radar.updateTrip()`, `Radar.completeTrip()`, and `Radar.cancelTrip()`.

```swift
// 3.2.x

// presets now begin with `preset`
Radar.startTracking(RadarTrackingOptions.presetContinuous)
Radar.startTracking(RadarTrackingOptions.presetResponsive)
Radar.startTracking(RadarTrackingOptions.presetEfficient)

// `RadarTripCompletionHandler` now returns `trip` and `events`
Radar.startTrip(options: options) { status, trip, events in
  
}

// `user` is now optional
func didReceiveEvents(_ events: [RadarEvent], user: RadarUser?) {
  
}
```

```swift
// 3.1.x

Radar.startTracking(RadarTrackingOptions.continuous)
Radar.startTracking(RadarTrackingOptions.responsive)
Radar.startTracking(RadarTrackingOptions.efficient)

Radar.startTrip(options: options) { status in
  
}

func didReceiveEvents(_ events: [RadarEvent], user: RadarUser) {
  
}
```

## 3.0.x to 3.1.x

- The `Radar.trackOnce(desiredAccuracy:completionHandler:)` method is now `Radar.trackOnce(desiredAccuracy:beacons:completionHandler)`. Use `beacons = true` to range beacons.
- The `Radar.stopTrip()` method has been removed. Call `Radar.completeTrip()` or `Radar.cancelTrip()` instead.

## 2.1.x to 3.0.x

- This update introduces new tracking options and presets. See the [announcement](https://radar.com/blog/open-source-radar-sdk-v3-custom-tracking-options-public-beta), the [background tracking documentation](https://radar.com/documentation/sdk-v3#ios-background), and the [tracking options reference](https://radar.com/documentation/sdk/tracking#ios).
  - If you were using `Radar.startTracking()`, you must choose a preset. v2 default behavior was similar to `Radar.startTracking(RadarTrackingOptions.responsive)`.
  - If you were using `trackingOptions.priority = RadarTrackingPriorityEfficiency`, use the preset `RadarTrackingOptions.efficient` instead.
- The `didUpdateClientLocation:stopped:source:` method is now required in `RadarDelegate`. It tells the delegate that the client's location was updated but not necessarily synced to the server. To receive only server-synced location updates and user state, use `didUpdateLocation:user:` instead.
- The `updateLocation:completionHandler:` method has been renamed to `trackOnceWithLocation:completionHandler:`.
- `adId` collection is now optional. To collect `adId`, call `setAdIdEnabled:`.
- `setPlacesProvider:` has been removed.

```swift
// 3.0.x

Radar.startTracking(RadarTrackingOptions.efficient)

Radar.trackOnce(location, completionHandler)

Radar.setAdIdEnabled(true) // optional
```

```swift
// 2.1.x

let trackingOptions = RadarTrackingOptions()
trackingOptions.priority = .efficiency
Radar.startTracking(trackingOptions)

Radar.updateLocation(location, completionHandler)
```

## 2.0.x to 2.1.x

- This update introduces `startTrackingWithOptions:` to configure advanced tracking options. See https://radar.com/documentation/sdk#ios-background.

## 1.3.x to 2.0.x

- The `requestWhenInUseAuthorization`, `requestAlwaysAuthorization`, and `authorizationStatus` helper methods have been removed. Call the corresponding methods on `CLLocationManager` instead. See https://developer.apple.com/documentation/corelocation/cllocationmanager.
- The `RadarStatusErrorUserId` and `RadarStatusErrorPlaces` enum values have been removed. The SDK now handles these cases gracefully.
- The `setTrackingPriority:` method has been removed.

## 1.2.x to 1.3.x

- `userId` on `RadarUser` is now nullable.
- The `reidentifyUserWithOldUserId:` method has been removed. To reidentify a user, call `setUserId:` with the new `userId` instead.
