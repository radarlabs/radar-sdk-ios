//
//  RadarAPIClient+Internal.h
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

#import <Foundation/Foundation.h>

#import "Radar.h"
#import "RadarBeacon.h"
#import "RadarConfig.h"
#import "RadarEvent.h"
#import "RadarTraceSpan+Internal.h"

@class RadarAddress;
@class RadarContext;
@class RadarRouteMatrix;
@class RadarRoutes;

@class RadarTripLeg;
@class RadarUser;
@class RadarVerifiedLocationToken;
@class RadarVerifiedTrackContext;

NS_ASSUME_NONNULL_BEGIN

typedef void (^_Nonnull RadarTrackAPICompletionHandler)(RadarStatus status,
                                                        NSDictionary *_Nullable res,
                                                        NSArray<RadarEvent *> *_Nullable events,
                                                        RadarUser *_Nullable user,
                                                        NSArray<RadarGeofence *> *_Nullable nearbyGeofences,
                                                        RadarConfig *_Nullable config,
                                                        RadarVerifiedLocationToken *_Nullable token);

typedef void (^_Nonnull RadarFlushReplaysAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res);

typedef void (^_Nonnull RadarTripAPICompletionHandler)(RadarStatus status, RadarTrip *_Nullable trip, NSArray<RadarEvent *> *_Nullable events);

typedef void (^_Nonnull RadarTripLegAPICompletionHandler)(RadarStatus status, RadarTrip *_Nullable trip, RadarTripLeg *_Nullable leg, NSArray<RadarEvent *> *_Nullable events);

typedef void (^_Nonnull RadarContextAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, RadarContext *_Nullable context);

typedef void (^_Nonnull RadarSearchPlacesAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarPlace *> *_Nullable places);

typedef void (^_Nonnull RadarSearchGeofencesAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarGeofence *> *_Nullable geofences);

typedef void (^_Nonnull RadarSearchBeaconsAPICompletionHandler)(RadarStatus status,
                                                                NSDictionary *_Nullable res,
                                                                NSArray<RadarBeacon *> *_Nullable beacons,
                                                                NSArray<NSString *> *_Nullable beaconUUIDs);

typedef void (^_Nonnull RadarGeocodeAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarAddress *> *_Nullable addresses);

typedef void (^_Nonnull RadarIPGeocodeAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, RadarAddress *_Nullable address, BOOL proxy, NSError *_Nullable error);

typedef void (^_Nonnull RadarDistanceAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, RadarRoutes *_Nullable routes);

typedef void (^_Nonnull RadarMatrixAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, RadarRouteMatrix *_Nullable matrix);

typedef void (^_Nonnull RadarConfigAPICompletionHandler)(RadarStatus status, RadarConfig *_Nullable config);

typedef void (^_Nonnull RadarSendEventAPICompletionHandler)(RadarStatus status, NSDictionary *_Nullable res, RadarEvent *_Nullable event);

// Declares the internal Swift RadarAPIClient (RadarAPIClient.swift and its extensions) for Objective-C callers, since
// internal Swift classes are not emitted into RadarSDK-Swift.h. Keep the two in sync.
//
// A traceSpan variant creates its request's client span as a child of traceSpan, on the branch it actually takes, and
// sends that span's traceparent. A nil traceSpan means the call isn't traced.
@interface RadarAPIClient : NSObject

@property (class, readonly, strong) RadarAPIClient *sharedInstance;

- (void)getConfigForUsage:(NSString *_Nullable)usage verified:(BOOL)verified completionHandler:(RadarConfigAPICompletionHandler _Nonnull)completionHandler;

- (void)getConfigForUsage:(NSString *_Nullable)usage
                 verified:(BOOL)verified
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
        completionHandler:(RadarConfigAPICompletionHandler _Nonnull)completionHandler;

- (void)getConfigForUsage:(NSString *_Nullable)usage
                 verified:(BOOL)verified
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarConfigAPICompletionHandler _Nonnull)completionHandler;

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler;

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler;

// Sends a verified track when verifiedContext is not nil.
- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
          verifiedContext:(RadarVerifiedTrackContext *_Nullable)verifiedContext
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

// Sends an IP-only verified check: the request has no device location, and the response does not change location,
// geofence, place, region, beacon, or trip state. The source is always foreground, so the request is never batched.
- (void)trackIPWithStopped:(BOOL)stopped
                foreground:(BOOL)foreground
           verifiedContext:(RadarVerifiedTrackContext *_Nonnull)verifiedContext
         completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler;

- (void)trackIPWithStopped:(BOOL)stopped
                foreground:(BOOL)foreground
           verifiedContext:(RadarVerifiedTrackContext *_Nonnull)verifiedContext
                 traceSpan:(RadarTraceSpan *_Nullable)traceSpan
         completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler;

- (void)flushReplays:(NSArray<NSDictionary *> *_Nonnull)replays completionHandler:(RadarFlushReplaysAPICompletionHandler _Nonnull)completionHandler;

- (void)flushReplays:(NSArray<NSDictionary *> *_Nonnull)replays
           traceSpan:(RadarTraceSpan *_Nullable)traceSpan
   completionHandler:(RadarFlushReplaysAPICompletionHandler _Nonnull)completionHandler;

- (void)verifyEventId:(NSString *_Nullable)eventId verification:(RadarEventVerification)verification verifiedPlaceId:(NSString *_Nullable)verifiedPlaceId;

- (void)createTripWithOptions:(RadarTripOptions *_Nullable)options completionHandler:(RadarTripAPICompletionHandler _Nonnull)completionHandler;

- (void)updateTripWithOptions:(RadarTripOptions *_Nullable)options status:(RadarTripStatus)status completionHandler:(RadarTripAPICompletionHandler _Nonnull)completionHandler;

- (void)updateTripLegWithTripId:(NSString *_Nullable)tripId
                          legId:(NSString *_Nullable)legId
                         status:(RadarTripLegStatus)status
              completionHandler:(RadarTripLegAPICompletionHandler _Nonnull)completionHandler;

- (void)reorderTripLegsWithTripId:(NSString *_Nullable)tripId
                           legIds:(NSArray<NSString *> *_Nullable)legIds
                completionHandler:(RadarTripAPICompletionHandler _Nonnull)completionHandler;

- (void)getContextForLocation:(CLLocation *_Nonnull)location completionHandler:(RadarContextAPICompletionHandler _Nonnull)completionHandler;

- (void)searchPlacesNear:(CLLocation *_Nonnull)near
                  radius:(int)radius
                  chains:(NSArray *_Nullable)chains
           chainMetadata:(NSDictionary<NSString *, NSString *> *_Nullable)chainMetadata
              categories:(NSArray *_Nullable)categories
                  groups:(NSArray *_Nullable)groups
            countryCodes:(NSArray *_Nullable)countryCodes
                   limit:(int)limit
       completionHandler:(RadarSearchPlacesAPICompletionHandler _Nonnull)completionHandler;

- (void)searchGeofencesNear:(CLLocation *_Nonnull)near
                     radius:(int)radius
                       tags:(NSArray *_Nullable)tags
                   metadata:(NSDictionary *_Nullable)metadata
                      limit:(int)limit
            includeGeometry:(BOOL)includeGeometry
          completionHandler:(RadarSearchGeofencesAPICompletionHandler _Nonnull)completionHandler;

- (void)searchBeaconsNear:(CLLocation *_Nonnull)near radius:(int)radius limit:(int)limit completionHandler:(RadarSearchBeaconsAPICompletionHandler _Nonnull)completionHandler;

- (void)searchBeaconsNear:(CLLocation *_Nonnull)near
                   radius:(int)radius
                    limit:(int)limit
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarSearchBeaconsAPICompletionHandler _Nonnull)completionHandler;

- (void)autocompleteQuery:(NSString *_Nonnull)query
                     near:(CLLocation *_Nullable)near
                   layers:(NSArray<NSString *> *_Nullable)layers
                    limit:(int)limit
                  country:(NSString *_Nullable)country
        completionHandler:(RadarGeocodeAPICompletionHandler _Nonnull)completionHandler;

- (void)autocompleteQuery:(NSString *_Nonnull)query
                     near:(CLLocation *_Nullable)near
                   layers:(NSArray<NSString *> *_Nullable)layers
                    limit:(int)limit
                  country:(NSString *_Nullable)country
                 mailable:(BOOL)mailable
        completionHandler:(RadarGeocodeAPICompletionHandler _Nonnull)completionHandler;

// Pass a nil sessionToken to send none. RadarAutocompleteSession is the only caller that supplies one.
- (void)autocompleteQuery:(NSString *_Nonnull)query
                     near:(CLLocation *_Nullable)near
                   layers:(NSArray<NSString *> *_Nullable)layers
                    limit:(int)limit
                  country:(NSString *_Nullable)country
                 mailable:(BOOL)mailable
             sessionToken:(NSString *_Nullable)sessionToken
        completionHandler:(RadarGeocodeAPICompletionHandler _Nonnull)completionHandler;

- (void)geocodeAddress:(NSString *_Nonnull)query
                layers:(NSArray<NSString *> *_Nullable)layers
             countries:(NSArray<NSString *> *_Nullable)countries
     completionHandler:(RadarGeocodeAPICompletionHandler _Nonnull)completionHandler;

- (void)reverseGeocodeLocation:(CLLocation *_Nonnull)location
                        layers:(NSArray<NSString *> *_Nullable)layers
             completionHandler:(RadarGeocodeAPICompletionHandler _Nonnull)completionHandler;

- (void)ipGeocodeWithCompletionHandler:(RadarIPGeocodeAPICompletionHandler _Nonnull)completionHandler;

- (void)getDistanceFromOrigin:(CLLocation *_Nonnull)origin
                  destination:(CLLocation *_Nonnull)destination
                        modes:(RadarRouteMode)modes
                        units:(RadarRouteUnits)units
               geometryPoints:(int)geometryPoints
            completionHandler:(RadarDistanceAPICompletionHandler _Nonnull)completionHandler;

- (void)getMatrixFromOrigins:(NSArray<CLLocation *> *_Nonnull)origins
                destinations:(NSArray<CLLocation *> *_Nonnull)destinations
                        mode:(RadarRouteMode)mode
                       units:(RadarRouteUnits)units
           completionHandler:(RadarMatrixAPICompletionHandler _Nonnull)completionHandler;

- (void)sendEvent:(NSString *)type
     withMetadata:(NSDictionary *_Nullable)metadata
     withCampaign:(NSString *_Nullable)campaign
completionHandler:(RadarSendEventAPICompletionHandler _Nonnull)completionHandler;

@end

NS_ASSUME_NONNULL_END
