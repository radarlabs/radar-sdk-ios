//
//  RadarAPIClient+Internal.h
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

#import "RadarAPIClient.h"
#import "RadarTraceSpan+Internal.h"

NS_ASSUME_NONNULL_BEGIN

// Traced variants of RadarAPIClient requests. Each creates its request's client span as a child of traceSpan, on the
// branch it actually takes, and sends that span's traceparent. A nil traceSpan means the call isn't traced; the
// overloads in RadarAPIClient.h pass nil.
@interface RadarAPIClient ()

// appAttestKeyId is sent on verified requests so the server can confirm the fraud SDK's stored key as `aak`.
- (void)getConfigForUsage:(NSString *_Nullable)usage
                 verified:(BOOL)verified
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
           appAttestKeyId:(NSString *_Nullable)appAttestKeyId
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarConfigAPICompletionHandler _Nonnull)completionHandler;

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler;

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
          verifiedContext:(RadarVerifiedTrackContext *_Nullable)verifiedContext
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler;

- (void)trackIPWithStopped:(BOOL)stopped
                foreground:(BOOL)foreground
           verifiedContext:(RadarVerifiedTrackContext *_Nonnull)verifiedContext
                 traceSpan:(RadarTraceSpan *_Nullable)traceSpan
         completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler;

- (void)flushReplays:(NSArray<NSDictionary *> *_Nonnull)replays
           traceSpan:(RadarTraceSpan *_Nullable)traceSpan
   completionHandler:(RadarFlushReplaysAPICompletionHandler _Nonnull)completionHandler;

- (void)searchBeaconsNear:(CLLocation *_Nonnull)near
                   radius:(int)radius
                    limit:(int)limit
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarSearchBeaconsAPICompletionHandler _Nonnull)completionHandler;

@end

NS_ASSUME_NONNULL_END
