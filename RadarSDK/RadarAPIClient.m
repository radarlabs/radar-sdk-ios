//
//  RadarAPIClient.m
//  RadarSDK
//
//  Copyright © 2019 Radar Labs, Inc. All rights reserved.
//

#import "RadarAPIClient.h"
#import "RadarAPIClient+Internal.h"
#import "RadarTrackVerifiedRequestPreparer.h"

#import "Radar+Internal.h"
#import "Radar.h"
#import "RadarAddress+Internal.h"
#import "RadarBeacon+Internal.h"
#import "RadarOneShotBeaconManager+Internal.h"
#import "RadarConfig.h"
#import "RadarContext+Internal.h"
#import "RadarCoordinate+Internal.h"
#import "RadarDelegateHolder.h"
#import "RadarEvent+Internal.h"
#import "RadarGeofence+Internal.h"
#import "RadarInAppMessageManager+Internal.h"
#import "RadarTraceManager+Internal.h"
#import "RadarLocationManager.h"
#import "RadarLogger.h"
#import "RadarPlace+Internal.h"
#import "RadarReplay.h"
#import "RadarReplayBuffer.h"
#import "RadarRouteMatrix+Internal.h"
#import "RadarRoutes+Internal.h"
#import "RadarSdkConfiguration.h"
#import "RadarSettings.h"
#import "RadarState.h"
#import "RadarTrip+Internal.h"
#import "RadarUtils.h"
#import "RadarVerificationManager.h"
#import "RadarVerifiedLocationToken+Internal.h"
#import "RadarTrackResponseHandler+Internal.h"
#import "RadarNotificationHelper.h"
#import <os/log.h>
#import "RadarSDKFraudProtocol.h"
#import "RadarOfflineEventManager.h"

#if __has_include(<RadarSDK/RadarSDK-Swift.h>)
#import <RadarSDK/RadarSDK-Swift.h>
#elif __has_include("RadarSDK-Swift.h")
#import "RadarSDK-Swift.h"
#endif

@implementation RadarAPIClient

+ (instancetype)sharedInstance {
    static dispatch_once_t once;
    static id sharedInstance;
    dispatch_once(&once, ^{
        sharedInstance = [self new];
    });
    return sharedInstance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _apiHelper = [RadarAPIHelper new];
        _permissionsHelper = [RadarPermissionsHelper new];
    }
    return self;
}

+ (NSDictionary *)headersWithPublishableKey:(NSString *)publishableKey {
    NSDictionary *appInfo = [RadarUtils appInfo];
    NSString *appInfoJSON = [RadarUtils escapeNonAsciiCharacters:[RadarUtils dictionaryToJson:appInfo]];
    
    NSMutableDictionary *headers = [@{
        @"Authorization": publishableKey,
        @"Content-Type": @"application/json",
        @"X-Radar-Config": @"true",
        @"X-Radar-Device-Make": [RadarUtils deviceMake],
        @"X-Radar-Device-Model": [RadarUtils deviceModel],
        @"X-Radar-Device-OS": [RadarUtilsDeprecated deviceOS], // this is the OS version
        @"X-Radar-Device-Type": [RadarUtils deviceType],
        @"X-Radar-SDK-Version": [RadarUtils sdkVersion],
        @"X-Radar-Mobile-Origin": [[NSBundle mainBundle] bundleIdentifier],
        @"X-Radar-Network-Type": [RadarUtils networkTypeString],
        @"X-Radar-App-Info": appInfoJSON
    } mutableCopy];
    if ([RadarSettings xPlatform]) {
        [headers addEntriesFromDictionary:@{
            @"X-Radar-X-Platform-SDK-Type": [RadarSettings xPlatformSDKType],
            @"X-Radar-X-Platform-SDK-Version": [RadarSettings xPlatformSDKVersion]
        }];
    } else {
        [headers addEntriesFromDictionary:@{
            @"X-Radar-X-Platform-SDK-Type": [RadarUtils nativeXPlatformSDKType]
        }];
    }
    NSString *product = [RadarSettings product];
    if (product) {
        [headers addEntriesFromDictionary:@{
            @"X-Radar-Product": product
        }];
    }
    return headers;
}

// Applies tracingEnabled from meta.<settingsKey> in a successful response. sessionId must be the session sent with the
// request, not the current one. A missing or non-boolean value means not sampled. When traceSpan is provided, a sampled
// decision's flush waits until it ends, so the upload includes the request's trace.
- (void)applySamplingDecisionForSessionId:(NSString *)sessionId
                                 response:(NSDictionary *)res
                              settingsKey:(NSString *)settingsKey
                                traceSpan:(RadarTraceSpan *_Nullable)traceSpan {
    NSDictionary *meta = [res[@"meta"] isKindOfClass:[NSDictionary class]] ? res[@"meta"] : nil;
    NSDictionary *settings = [meta[settingsKey] isKindOfClass:[NSDictionary class]] ? meta[settingsKey] : nil;
    id tracingEnabled = settings[@"tracingEnabled"];
    BOOL sampled = [tracingEnabled isKindOfClass:[NSNumber class]] && [tracingEnabled boolValue];
    [[RadarTraceManager sharedInstance] onSamplingDecisionForSessionId:sessionId sampled:sampled flushAfter:traceSpan];
}

- (void)getConfigForUsage:(NSString *_Nullable)usage verified:(BOOL)verified completionHandler:(RadarConfigAPICompletionHandler _Nonnull)completionHandler {
    [self getConfigForUsage:usage verified:verified useSecondaryVerifiedHost:NO completionHandler:completionHandler];
}

- (void)getConfigForUsage:(NSString *_Nullable)usage
                 verified:(BOOL)verified
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
        completionHandler:(RadarConfigAPICompletionHandler _Nonnull)completionHandler {
    [self getConfigForUsage:usage verified:verified useSecondaryVerifiedHost:useSecondaryVerifiedHost traceSpan:nil completionHandler:completionHandler];
}

- (void)getConfigForUsage:(NSString *_Nullable)usage
                 verified:(BOOL)verified
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarConfigAPICompletionHandler _Nonnull)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil);
    }

    NSString *sessionId = [RadarSettings sessionId];
    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"installId=%@", [RadarSettings installId]];
    [queryString appendFormat:@"&sessionId=%@", sessionId];
    [queryString appendFormat:@"&id=%@", [RadarSettings _id]];
    NSString *locationAuthorization = [RadarUtils locationAuthorizationForStatus:[self.permissionsHelper currentLocationAuthorizationStatus]];
    if (locationAuthorization) {
        [queryString appendFormat:@"&locationAuthorization=%@", locationAuthorization];
    }
    NSString *locationAccuracyAuthorization =
        [RadarUtils locationAccuracyAuthorizationForAccuracy:[self.permissionsHelper locationAccuracyAuthorization]];
    if (locationAccuracyAuthorization) {
        [queryString appendFormat:@"&locationAccuracyAuthorization=%@", locationAccuracyAuthorization];
    }
    NSString *notificationAuthorization = RadarState.shared.notificationPermissionGranted ? @"true" : @"false";
    [queryString appendFormat:@"&notificationAuthorization=%@", notificationAuthorization];
    if (usage) {
        [queryString appendFormat:@"&usage=%@", usage];
    }
    [queryString appendFormat:@"&verified=%@", verified ? @"true" : @"false"];
    [queryString appendFormat:@"&clientSdkConfiguration=%@", [RadarUtils dictionaryToJson:[RadarSettings clientSdkConfiguration]]];

    NSString *host = verified ? (useSecondaryVerifiedHost ? [RadarSettings defaultVerifiedHostSecondary] : [RadarSettings verifiedHost]) : [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/config?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                       prepareRequest:nil
            preparationFailureHandler:nil
                                trace:[traceSpan clientChild:@"GET /v1/config"]
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (!res) {
                            completionHandler(status, nil);
                            return;
                        }

                        [Radar flushLogs];
                        if (status == RadarStatusSuccess) {
                            [self applySamplingDecisionForSessionId:sessionId response:res settingsKey:@"sdkConfiguration" traceSpan:traceSpan];
                        }

                        RadarConfig *config = [RadarConfig fromDictionary:res];
        
                        completionHandler(status, config);
                    }];
}

- (void)flushReplays:(NSArray<NSDictionary *> *_Nonnull)replays
   completionHandler:(RadarFlushReplaysAPICompletionHandler _Nonnull)completionHandler {
    [self flushReplays:replays traceSpan:nil completionHandler:completionHandler];
}

- (void)flushReplays:(NSArray<NSDictionary *> *_Nonnull)replays
           traceSpan:(RadarTraceSpan *_Nullable)traceSpan
   completionHandler:(RadarFlushReplaysAPICompletionHandler _Nonnull)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil);
    }

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/track/replay", host];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    NSMutableDictionary *requestParams = [NSMutableDictionary new];
    requestParams[@"replays"] = replays;

    RadarTraceSpan *span = [traceSpan clientChild:@"POST /v1/track/replay"];
    [span setInteger:(int64_t)replays.count forKey:@"radar.replay.count"];

    [self.apiHelper requestWithMethod:@"POST"
                                  url:url
                              headers:headers
                               params:requestParams
                                sleep:NO
                           logPayload:NO
                      extendedTimeout:YES
                       prepareRequest:nil
            preparationFailureHandler:nil
                                trace:span
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                            id eventsObj = res[@"events"];
                            id userObj = res[@"user"];

                            NSArray<RadarEvent *> *events = [RadarEvent eventsFromObject:eventsObj];
                            RadarUser *user = [[RadarUser alloc] initWithObject:userObj];
                            if (events && events.count) {
                                [[RadarDelegateHolder sharedInstance] didReceiveEvents:events user:user];
                            }

                        completionHandler(status, res);
                    }];
}

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    [self trackWithLocation:location
                    stopped:stopped
                 foreground:foreground
                     source:source
                   replayed:replayed
                    beacons:beacons
             indoorLocation:indoorLocation
                  traceSpan:nil
          completionHandler:completionHandler];
}

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    [self trackWithLocation:location
                    stopped:stopped
                 foreground:foreground
                     source:source
                   replayed:replayed
                    beacons:beacons
             indoorLocation:indoorLocation
                   verified:NO
              preparedFraudPayload:nil
        expectedCountryCode:nil
          expectedStateCode:nil
            expectedAddress:nil
                     reason:nil
              transactionId:nil
               revealRiskId:nil
   useSecondaryVerifiedHost:NO
                  traceSpan:traceSpan
          completionHandler:completionHandler];
}

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
                 verified:(BOOL)verified
             preparedFraudPayload:(RadarPreparedFraudPayloadWrapper * _Nullable)preparedFraudPayload
      expectedCountryCode:(NSString * _Nullable)expectedCountryCode
        expectedStateCode:(NSString * _Nullable)expectedStateCode
          expectedAddress:(NSString *_Nullable)expectedAddress
                   reason:(NSString * _Nullable)reason
            transactionId:(NSString * _Nullable)transactionId
             revealRiskId:(NSString * _Nullable)revealRiskId
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    [self trackWithLocation:location
                    stopped:stopped
                 foreground:foreground
                     source:source
                   replayed:replayed
                    beacons:beacons
             indoorLocation:indoorLocation
                   verified:verified
       preparedFraudPayload:preparedFraudPayload
        expectedCountryCode:expectedCountryCode
          expectedStateCode:expectedStateCode
            expectedAddress:expectedAddress
                     reason:reason
              transactionId:transactionId
               revealRiskId:revealRiskId
   useSecondaryVerifiedHost:useSecondaryVerifiedHost
                  traceSpan:nil
          completionHandler:completionHandler];
}

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
                 verified:(BOOL)verified
     preparedFraudPayload:(RadarPreparedFraudPayloadWrapper *_Nullable)preparedFraudPayload
      expectedCountryCode:(NSString *_Nullable)expectedCountryCode
        expectedStateCode:(NSString *_Nullable)expectedStateCode
          expectedAddress:(NSString *_Nullable)expectedAddress
                   reason:(NSString *_Nullable)reason
            transactionId:(NSString *_Nullable)transactionId
             revealRiskId:(NSString *_Nullable)revealRiskId
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    [self trackWithLocation:location
                    stopped:stopped
                 foreground:foreground
                     source:source
                   replayed:replayed
                    beacons:beacons
             indoorLocation:indoorLocation
                   verified:verified
       preparedFraudPayload:preparedFraudPayload
        expectedCountryCode:expectedCountryCode
          expectedStateCode:expectedStateCode
            expectedAddress:expectedAddress
                     reason:reason
              transactionId:transactionId
               revealRiskId:revealRiskId
            previousCheckId:nil
   useSecondaryVerifiedHost:useSecondaryVerifiedHost
                  traceSpan:traceSpan
          completionHandler:completionHandler];
}

- (void)trackWithLocation:(CLLocation *_Nonnull)location
                  stopped:(BOOL)stopped
               foreground:(BOOL)foreground
                   source:(RadarLocationSource)source
                 replayed:(BOOL)replayed
                  beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
           indoorLocation:(CLLocation *_Nullable)indoorLocation
                 verified:(BOOL)verified
     preparedFraudPayload:(RadarPreparedFraudPayloadWrapper *_Nullable)preparedFraudPayload
      expectedCountryCode:(NSString *_Nullable)expectedCountryCode
        expectedStateCode:(NSString *_Nullable)expectedStateCode
          expectedAddress:(NSString *_Nullable)expectedAddress
                   reason:(NSString *_Nullable)reason
            transactionId:(NSString *_Nullable)transactionId
             revealRiskId:(NSString *_Nullable)revealRiskId
          previousCheckId:(NSString *_Nullable)previousCheckId
 useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    [self trackInternalWithLocation:location
                            stopped:stopped
                         foreground:foreground
                             source:source
                           replayed:replayed
                            beacons:beacons
                     indoorLocation:indoorLocation
                           verified:verified
               preparedFraudPayload:preparedFraudPayload
                expectedCountryCode:expectedCountryCode
                  expectedStateCode:expectedStateCode
                    expectedAddress:expectedAddress
                             reason:reason
                      transactionId:transactionId
                       revealRiskId:revealRiskId
                    previousCheckId:previousCheckId
           useSecondaryVerifiedHost:useSecondaryVerifiedHost
                          traceSpan:traceSpan
                  completionHandler:completionHandler];
}

- (void)trackIPWithStopped:(BOOL)stopped
                foreground:(BOOL)foreground
      preparedFraudPayload:(RadarPreparedFraudPayloadWrapper *_Nullable)preparedFraudPayload
       expectedCountryCode:(NSString *_Nullable)expectedCountryCode
         expectedStateCode:(NSString *_Nullable)expectedStateCode
           expectedAddress:(NSString *_Nullable)expectedAddress
                    reason:(NSString *_Nullable)reason
             transactionId:(NSString *_Nullable)transactionId
              revealRiskId:(NSString *_Nullable)revealRiskId
  useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
         completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    [self trackIPWithStopped:stopped
                  foreground:foreground
        preparedFraudPayload:preparedFraudPayload
         expectedCountryCode:expectedCountryCode
           expectedStateCode:expectedStateCode
             expectedAddress:expectedAddress
                      reason:reason
               transactionId:transactionId
                revealRiskId:revealRiskId
    useSecondaryVerifiedHost:useSecondaryVerifiedHost
                   traceSpan:nil
           completionHandler:completionHandler];
}

- (void)trackIPWithStopped:(BOOL)stopped
                foreground:(BOOL)foreground
      preparedFraudPayload:(RadarPreparedFraudPayloadWrapper *_Nullable)preparedFraudPayload
       expectedCountryCode:(NSString *_Nullable)expectedCountryCode
         expectedStateCode:(NSString *_Nullable)expectedStateCode
           expectedAddress:(NSString *_Nullable)expectedAddress
                    reason:(NSString *_Nullable)reason
             transactionId:(NSString *_Nullable)transactionId
              revealRiskId:(NSString *_Nullable)revealRiskId
  useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
                 traceSpan:(RadarTraceSpan *_Nullable)traceSpan
         completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    // A foreground source also keeps the request out of the track batch.
    [self trackInternalWithLocation:nil
                            stopped:stopped
                         foreground:foreground
                             source:RadarLocationSourceForegroundLocation
                           replayed:NO
                            beacons:nil
                     indoorLocation:nil
                           verified:YES
               preparedFraudPayload:preparedFraudPayload
                expectedCountryCode:expectedCountryCode
                  expectedStateCode:expectedStateCode
                    expectedAddress:expectedAddress
                             reason:reason
                      transactionId:transactionId
                       revealRiskId:revealRiskId
                    // An IP-only check never links to an earlier check.
                    previousCheckId:nil
           useSecondaryVerifiedHost:useSecondaryVerifiedHost
                          traceSpan:traceSpan
                  completionHandler:completionHandler];
}

// A nil location is only valid for a verified request (see trackIPWithStopped:).
- (void)trackInternalWithLocation:(CLLocation *_Nullable)location
                          stopped:(BOOL)stopped
                       foreground:(BOOL)foreground
                           source:(RadarLocationSource)source
                         replayed:(BOOL)replayed
                          beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
                   indoorLocation:(CLLocation *_Nullable)indoorLocation
                         verified:(BOOL)verified
             preparedFraudPayload:(RadarPreparedFraudPayloadWrapper *_Nullable)preparedFraudPayload
              expectedCountryCode:(NSString *_Nullable)expectedCountryCode
                expectedStateCode:(NSString *_Nullable)expectedStateCode
                  expectedAddress:(NSString *_Nullable)expectedAddress
                           reason:(NSString *_Nullable)reason
                    transactionId:(NSString *_Nullable)transactionId
                     revealRiskId:(NSString *_Nullable)revealRiskId
                  previousCheckId:(NSString *_Nullable)previousCheckId
         useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
                        traceSpan:(RadarTraceSpan *_Nullable)traceSpan
                completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil, nil, nil, nil, nil);
    }
    NSMutableDictionary *params = [NSMutableDictionary new];
    RadarSdkConfiguration *sdkConfiguration = [RadarSettings sdkConfiguration];
    BOOL anonymous = [RadarSettings anonymousTrackingEnabled];
    params[@"anonymous"] = @(anonymous);
    // Anonymous tracks don't send a session, so the response has no sampling decision for one.
    NSString *sessionId = nil;
    if (anonymous) {
        params[@"deviceId"] = @"anonymous";
        params[@"geofenceIds"] = RadarState.shared.geofenceIds;
        params[@"placeId"] = RadarState.shared.placeId;
        params[@"regionIds"] = RadarState.shared.regionIds;
        params[@"beaconIds"] = RadarState.shared.beaconIds;
    } else {
        params[@"id"] = [RadarSettings _id];
        params[@"installId"] = [RadarSettings installId];
        params[@"userId"] = [RadarSettings userId];
        params[@"deviceId"] = [RadarUtilsDeprecated deviceId];
        params[@"description"] = [RadarSettings __description];
        params[@"metadata"] = [RadarSettings metadata];
        NSArray<NSString *> *userTags = [RadarSettings tags];
        if (userTags && userTags.count > 0) {
            params[@"userTags"] = userTags;
        }
        sessionId = [RadarSettings sessionId];
        params[@"sessionId"] = sessionId;
    }
    // The server runs an IP-only check only when the request has no location and asks for it with verificationLevel
    // "ip". A request with a location is always a precise check.
    if (location) {
        [self addLocationParams:params location:location foreground:foreground sdkConfiguration:sdkConfiguration];
    } else {
        params[@"verificationLevel"] = @"ip";
    }
    params[@"foreground"] = @(foreground);
    params[@"stopped"] = @(stopped);
    params[@"replayed"] = @(replayed);
    params[@"deviceType"] = [RadarUtils deviceType];
    params[@"deviceMake"] = [RadarUtils deviceMake];
    params[@"sdkVersion"] = [RadarUtils sdkVersion];
    params[@"deviceModel"] = [RadarUtils deviceModel];
    params[@"deviceOS"] = [RadarUtilsDeprecated deviceOS]; // this is the OS version
    params[@"country"] = [RadarUtils country];
    params[@"timeZoneOffset"] = [RadarUtils timeZoneOffset];
    params[@"source"] = [Radar stringForLocationSource:source];
    params[@"lang"] = [RadarSettings userLanguage];
    if ([RadarSettings xPlatform]) {
        params[@"xPlatformType"] = [RadarSettings xPlatformSDKType];
        params[@"xPlatformSDKVersion"] = [RadarSettings xPlatformSDKVersion];
    } else {
        params[@"xPlatformType"] = [RadarUtils nativeXPlatformSDKType];
    }
    params[@"pushNotificationToken"] = [RadarSettings pushNotificationToken];
    params[@"locationExtensionToken"] = [RadarSettings locationExtensionToken];
    
    RadarTripOptions *tripOptions = Radar.getTripOptions;

    // An IP-only check has no location, so the server does not use trips for it.
    if (location && tripOptions) {
        NSMutableDictionary *tripParams = [NSMutableDictionary new];
        tripParams[@"version"] = @("2");
        if (tripOptions.externalId.length) {
            tripParams[@"externalId"] = tripOptions.externalId;
        }
        [tripParams setValue:tripOptions.metadata forKey:@"metadata"];
        [tripParams setValue:tripOptions.destinationGeofenceTag forKey:@"destinationGeofenceTag"];
        [tripParams setValue:tripOptions.destinationGeofenceExternalId forKey:@"destinationGeofenceExternalId"];
        [tripParams setValue:[Radar stringForMode:tripOptions.mode] forKey:@"mode"];
        params[@"tripOptions"] = tripParams;
    }
    RadarTrackingOptions *options = [Radar getTrackingOptions];
    if (location && options.syncGeofences) {
        params[@"nearbyGeofences"] = @(YES);
    }
    if (beacons) {
        params[@"beacons"] = [RadarBeacon arrayForBeacons:beacons];
    }
    NSString *locationAuthorization = [RadarUtils locationAuthorizationForStatus:[self.permissionsHelper currentLocationAuthorizationStatus]];
    if (locationAuthorization) {
        params[@"locationAuthorization"] = locationAuthorization;
    }
    NSString *locationAccuracyAuthorization =
        [RadarUtils locationAccuracyAuthorizationForAccuracy:[self.permissionsHelper locationAccuracyAuthorization]];
    if (locationAccuracyAuthorization) {
        params[@"locationAccuracyAuthorization"] = locationAccuracyAuthorization;
    }
    params[@"notificationAuthorization"] = @(RadarState.shared.notificationPermissionGranted);

    params[@"trackingOptions"] = [options dictionaryValue];

    BOOL usingRemoteTrackingOptions = RadarSettings.tracking && RadarSettings.remoteTrackingOptions;
    params[@"usingRemoteTrackingOptions"] = @(usingRemoteTrackingOptions);

    params[@"verified"] = @(verified);
    if (verified) {
        if (expectedCountryCode) {
            params[@"expectedCountryCode"] = expectedCountryCode;
        }
        if (expectedStateCode) {
            params[@"expectedStateCode"] = expectedStateCode;
        }
        if (expectedAddress) {
            params[@"expectedAddress"] = expectedAddress;
        }
        if (reason) {
            params[@"reason"] = reason;
        }
        if (transactionId) {
            params[@"transactionId"] = transactionId;
        }
        if (revealRiskId) {
            params[@"revealRiskId"] = revealRiskId;
        }
        // The IP-only check that asked for this precise check (step-up). The server has not confirmed the name yet.
        if (previousCheckId) {
            params[@"previousCheckId"] = previousCheckId;
        }
    }

    params[@"appId"] = [[NSBundle mainBundle] bundleIdentifier];
    NSString *appName = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleName"];
    if (appName) {
        params[@"appName"] = appName;
    }
    NSString *appVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if (appVersion) {
        params[@"appVersion"] = appVersion;
    }
    NSString *appBuild = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"];
    if (appBuild) {
        params[@"appBuild"] = appBuild;
    }
    
    NSMutableDictionary *locationMetadata = [NSMutableDictionary new];
    if (location) {
        [self addLocationMetadata:locationMetadata
                           params:params
                         location:location
                   indoorLocation:indoorLocation
                          options:options];
    }

    if (locationMetadata.count > 0) {
        params[@"locationMetadata"] = locationMetadata;
    }

    // Include stored altitudeAdjustments from previous track responses
    NSArray<NSDictionary *> *altitudeAdjustments = RadarState.shared.altitudeAdjustments;
    if (altitudeAdjustments && altitudeAdjustments.count > 0) {
        params[@"altitudeAdjustments"] = altitudeAdjustments;
    }

    if (anonymous) {
        [[RadarAPIClient sharedInstance] getConfigForUsage:@"track"
                                                verified:verified
                                        completionHandler:^(RadarStatus status, RadarConfig *_Nullable config){

                                        }];
    }

    [RadarNotificationUtils getNotificationDiffWithCompletionHandler:^(NSArray *notificationsDelivered, NSArray *notificationsRemaining) {
        if (notificationsDelivered) {
            params[@"notificationDiff"] = notificationsDelivered;
        }

        [[RadarAPIClient sharedInstance] makeTrackRequestWithParams:params
                                                         sessionId:sessionId
                                            preparedFraudPayload:preparedFraudPayload
                                                            options:options
                                                            stopped:stopped
                                                        location:location
                                                            source:source
                                                        verified:verified
                                          useSecondaryVerifiedHost:useSecondaryVerifiedHost
                                                    publishableKey:publishableKey
                                            notificationsRemaining:notificationsRemaining
                                            locationMetadata:locationMetadata
                                                         traceSpan:traceSpan
                                                completionHandler:completionHandler];
    }];
}

// Writes the device location fields of a track request. An IP-only request has none of them.
- (void)addLocationParams:(NSMutableDictionary *)params
                 location:(CLLocation *)location
               foreground:(BOOL)foreground
         sdkConfiguration:(RadarSdkConfiguration *)sdkConfiguration {
    params[@"latitude"] = @(location.coordinate.latitude);
    params[@"longitude"] = @(location.coordinate.longitude);
    CLLocationAccuracy accuracy = location.horizontalAccuracy;
    if (accuracy <= 0) {
        accuracy = 1;
    }
    params[@"accuracy"] = @(accuracy);
    params[@"altitude"] = @(location.altitude);
    params[@"verticalAccuracy"] = @(location.verticalAccuracy);
    params[@"speed"] = @(location.speed);
    params[@"speedAccuracy"] = @(location.speedAccuracy);
    params[@"course"] = @(location.course);
    if (@available(iOS 13.4, *)) {
        params[@"courseAccuracy"] = @(location.courseAccuracy);
    }
    if (location.floor) {
        params[@"floorLevel"] = @(location.floor.level);
    }
    long nowMs = (long)([NSDate date].timeIntervalSince1970 * 1000);
    long locationMs = (long)(location.timestamp.timeIntervalSince1970 * 1000);
    if (sdkConfiguration.useForegroundLocationUpdatedAtMsDiff || !foreground) {
        params[@"updatedAtMsDiff"] = @(nowMs - locationMs);
    }
    params[@"locationMs"] = @(locationMs);
}

// Writes the motion, pressure, and indoor fields that come from the device location.
- (void)addLocationMetadata:(NSMutableDictionary *)locationMetadata
                     params:(NSMutableDictionary *)params
                   location:(CLLocation *)location
             indoorLocation:(CLLocation *_Nullable)indoorLocation
                    options:(RadarTrackingOptions *)options {
    if (options.useMotion) {
        locationMetadata[@"motionActivityData"] = RadarState.shared.lastMotionActivityData;
        locationMetadata[@"heading"] = RadarState.shared.lastHeadingData;
        locationMetadata[@"speed"] = @(location.speed);
        locationMetadata[@"speedAccuracy"] = @(location.speedAccuracy);
        locationMetadata[@"course"] = @(location.course);

        if (@available(iOS 13.4, *)) {
            locationMetadata[@"courseAccuracy"] = @(location.courseAccuracy);
        }

        locationMetadata[@"battery"] = @([[UIDevice currentDevice] batteryLevel]);
        locationMetadata[@"altitude"] = @(location.altitude);

        if (@available(iOS 15, *)) {
            locationMetadata[@"ellipsoidalAltitude"] = @(location.ellipsoidalAltitude);
            locationMetadata[@"isProducedByAccessory"] = @([location.sourceInformation isProducedByAccessory]);
            locationMetadata[@"isSimulatedBySoftware"] = @([location.sourceInformation isSimulatedBySoftware]);
        }
    }

    if (options.usePressure) {
        locationMetadata[@"altitude"] = @(location.altitude);
        locationMetadata[@"floor"] = @([location.floor level]);
        locationMetadata[@"pressureHPa"] = RadarState.shared.lastRelativeAltitudeData;
        NSString *motionAuth = RadarState.shared.motionAuthorizationString;
        if (motionAuth) {
            params[@"motionAuthorization"] = motionAuth;
        }
        NSDictionary *pressureDict = RadarState.shared.lastRelativeAltitudeData;
        if (pressureDict) {
            NSNumber *pressure = pressureDict[@"pressure"];
            NSNumber *relAlt = pressureDict[@"relativeAltitude"];
            [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Including pressure metadata: pressure=%@ hPa, relative=%@ m", pressure, relAlt]];
        } else {
            [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelWarning message:@"usePressure enabled but no recent pressure data available; sending without pressureHPa"];
        }
    }

    // RadarIndoors.getLocation only returns a location with a usable (valid, non-origin) coordinate,
    // so the nil check alone is enough here.
    if (options.useIndoorScan && indoorLocation) {
        locationMetadata[@"indoorMLLatitude"] = @(indoorLocation.coordinate.latitude);
        locationMetadata[@"indoorMLLongitude"] = @(indoorLocation.coordinate.longitude);
        locationMetadata[@"deviceLatitude"] = params[@"latitude"];
        locationMetadata[@"deviceLongitude"] = params[@"longitude"];
        // CRITICAL: Overwrite the reported coordinates with the indoor ML model's prediction.
        params[@"latitude"] = @(indoorLocation.coordinate.latitude);
        params[@"longitude"] = @(indoorLocation.coordinate.longitude);
    }
}

// Sends status to the delegate as a failure, then completes the track request with it.
- (void)failTrack:(RadarStatus)status completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
    completionHandler(status, nil, nil, nil, nil, nil, nil);
}

// A JWS response to an IP-only check: deliver the token and the events, but do not change location,
// geofence, place, region, beacon, or trip state.
- (void)handleIPJWSResponse:(NSDictionary *)res
                     config:(RadarConfig *)config
          completionHandler:(RadarTrackAPICompletionHandler _Nonnull)completionHandler {
    NSArray<RadarEvent *> *events = [RadarEvent eventsFromObject:res[@"events"]];
    RadarVerifiedLocationToken *token = [[RadarVerifiedLocationToken alloc] initWithObject:res
                                                                 requestedVerificationLevel:RadarVerificationLevelIp];
    // The user is optional: it is nil when the response user has no location.
    RadarUser *user = token.user;
    if (!events || !token) {
        [self failTrack:RadarStatusErrorServer completionHandler:completionHandler];
        return;
    }

    if (events.count) {
        [[RadarDelegateHolder sharedInstance] didReceiveEvents:events user:user];
    }
    [[RadarDelegateHolder sharedInstance] didUpdateToken:token];
    completionHandler(RadarStatusSuccess, res, events, user, nil, config, token);
}

- (void)makeTrackRequestWithParams:(NSDictionary *)params
                         sessionId:(NSString *_Nullable)sessionId
            preparedFraudPayload:(RadarPreparedFraudPayloadWrapper *_Nullable)preparedFraudPayload
                        options:(RadarTrackingOptions *)options
                        stopped:(BOOL)stopped
                        location:(CLLocation *_Nullable)location
                        source:(RadarLocationSource)source
                        verified:(BOOL)verified
        useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost
                publishableKey:(NSString *)publishableKey
                notificationsRemaining:(NSArray *)notificationsRemaining
                locationMetadata:(NSDictionary *)locationMetadata
                       traceSpan:(RadarTraceSpan *_Nullable)traceSpan
            completionHandler:(RadarTrackAPICompletionHandler)completionHandler {
    
    BOOL batchingEnabled = (options.batchSize > 0 || options.batchInterval > 0);

    if (batchingEnabled && source != RadarLocationSourceManualLocation && source != RadarLocationSourceForegroundLocation) {
        NSMutableDictionary *batchParams = [params mutableCopy];

        RadarReplayBuffer *buffer = [RadarReplayBuffer sharedInstance];
        [buffer addToBatch:batchParams options:options];

        if ([buffer shouldFlushBatchWithOptions:options]) {
            [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug
                                               message:@"Flushing batch: size limit reached"];
            [buffer flushBatch];
        }

        [RadarSettings updateLastTrackedTime];
        [traceSpan markBatched];
        completionHandler(RadarStatusSuccess, nil, nil, nil, nil, nil, nil);
        return;
    }

    NSString *host = verified ? (useSecondaryVerifiedHost ? [RadarSettings defaultVerifiedHostSecondary] : [RadarSettings verifiedHost]) : [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/track", host];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    NSArray<RadarReplay *> *replays = [[RadarReplayBuffer sharedInstance] flushableReplays];
    NSUInteger replayCount = replays.count;
    [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Checking replays in API client | replayCount = %lu", (unsigned long)replayCount]];
    NSMutableDictionary *requestParams = [params mutableCopy];

    BOOL replaying = options.replay == RadarTrackingOptionsReplayAll && replayCount > 0 && !verified;
    if (replaying) {
        // The track goes out as a replay flush, so it has a POST /v1/track/replay span and no POST /v1/track span.
        [traceSpan markReplayed];
        [[RadarReplayBuffer sharedInstance] flushReplaysWithCompletionHandler:params parentSpan:traceSpan completionHandler:^(RadarStatus status, NSDictionary *_Nullable res) {
            if (status != RadarStatusSuccess) {
                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Failed to flush replays"]];
                [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
                
                // Generate offline events on track failure (gated internally by offlineEventGenerationEnabled)
                [RadarOfflineEventManager handleTrackFailure:location];
                
                // Update tracking options from offline location (only if useOfflineRTOUpdates)
                RadarConfig *offlineConfig = nil;
                if ([RadarSettings sdkConfiguration].useOfflineRTOUpdates) {
                    RadarTrackingOptions *offlineOptions = [RadarOfflineEventManager updateTrackingOptionsFor:location];
                    if (offlineOptions) {
                        offlineConfig = [RadarConfig fromDictionary:@{@"meta": @{@"trackingOptions": [offlineOptions dictionaryValue]}}];
                    }
                }
                
                completionHandler(status, nil, nil, nil, nil, offlineConfig, nil);
            } else {
                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Successfully flushed replays"]];
                [RadarState.shared setLastFailedStoppedLocation:nil];
                [RadarSettings updateLastTrackedTime];
                completionHandler(status, nil, nil, nil, nil, nil, nil);
            }
        }];
    } else {
        RadarAPICompletionHandler handleResponse = ^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                            if (status != RadarStatusSuccess || !res) {
                                if (!location) {
                                    // An IP-only check has no location to replay or to generate offline events from.
                                    return [self failTrack:status completionHandler:completionHandler];
                                }

                                if (options.replay == RadarTrackingOptionsReplayAll) {
                                    // create a copy of params that we can use to write to the buffer in case of request failure
                                    NSMutableDictionary *bufferParams = [params mutableCopy];
                                    if (verified) {
                                        // Replays must not persist an envelope tied to this request.
                                        [bufferParams removeObjectForKey:@"fraudPayload"];
                                    }
                                    bufferParams[@"replayed"] = @(YES);

                                    // Skip notification removal under XCTest. RadarNotificationHelper_Swift.shared resolves its
                                    // notification center from UNUserNotificationCenter.current(), which has no app bundle or
                                    // notification entitlements in the unit-test host and misbehaves there. This call used to be
                                    // gated behind the useNotificationDiffV2 flag (false in tests); removing the flag made it
                                    // unconditional, so the guard preserves the prior "skip in tests" behavior. This matches the
                                    // existing XCTestCase guards elsewhere in the SDK. TODO: route through the injectable
                                    // NotificationCenterProtocol seam instead so tests can use a mock and this guard can be deleted.
                                    if (NSClassFromString(@"XCTestCase") == nil) {
                                        [[RadarNotificationHelper_Swift shared]
                                            removeRegisteredNotificationsWithNotifications:params[@"notificationDiff"]
                                            completionHandler:^() {}
                                        ];
                                    }

                                    [[RadarReplayBuffer sharedInstance] writeNewReplayToBuffer:bufferParams];
                                } else if (options.replay == RadarTrackingOptionsReplayStops && stopped &&
                                        !(source == RadarLocationSourceForegroundLocation || source == RadarLocationSourceManualLocation)) {
                                    [RadarState.shared setLastFailedStoppedLocation:location];
                                }

                                [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
                                
                                // Generate offline events on track failure (gated internally by offlineEventGenerationEnabled)
                                [RadarOfflineEventManager handleTrackFailure:location];

                                // Update tracking options from offline location (only if useOfflineRTOUpdates)
                                RadarConfig *offlineConfig = nil;
                                if ([RadarSettings sdkConfiguration].useOfflineRTOUpdates) {
                                    RadarTrackingOptions *offlineOptions = [RadarOfflineEventManager updateTrackingOptionsFor:location];
                                    if (offlineOptions) {
                                        offlineConfig = [RadarConfig fromDictionary:@{@"meta": @{@"trackingOptions": [offlineOptions dictionaryValue]}}];
                                    }
                                }
                                
                                return completionHandler(status, nil, nil, nil, nil, offlineConfig, nil);
                            }
            
                            [[RadarReplayBuffer sharedInstance] clearBuffer];
                            // An IP-only check sends no location, so it does not reset the stop to replay or
                            // the time of the last location sync.
                            if (location) {
                                [RadarState.shared setLastFailedStoppedLocation:nil];
                            }
                            [Radar flushLogs];
                            if (sessionId) {
                                [self applySamplingDecisionForSessionId:sessionId response:res settingsKey:@"featureSettings" traceSpan:traceSpan];
                            }
                            [[RadarTraceManager sharedInstance] flushAfterSpan:traceSpan];
                            if (location) {
                                [RadarSettings updateLastTrackedTime];
                            }

                            RadarConfig *config = [RadarConfig fromDictionary:res];
                            RadarVerificationLevel requestedVerificationLevel =
                                location ? RadarVerificationLevelPrecise : RadarVerificationLevelIp;

                            if ([RadarTrackResponseHandler
                                    handleResponse:res
                                    verified:verified
                                    requestedVerificationLevel:requestedVerificationLevel
                                    completionHandler:^(RadarStatus responseStatus,
                                                        NSDictionary *_Nullable response,
                                                        RadarVerifiedLocationToken *_Nullable token) {
                                        if (responseStatus != RadarStatusSuccess) {
                                            [self failTrack:responseStatus completionHandler:completionHandler];
                                            return;
                                        }

                                        [RadarOfflineEventManager reset];
                                        [[RadarDelegateHolder sharedInstance] didUpdateToken:token];
                                        completionHandler(RadarStatusSuccess, response, nil, nil, nil, config, token);
                                    }]) {
                                return;
                            }

                            if (!location) {
                                // The handler above returned for every verified format except JWS, and only a
                                // verified request can omit the location, so this is a JWS response to an IP check.
                                return [self handleIPJWSResponse:res config:config completionHandler:completionHandler];
                            }

                            id eventsObj = res[@"events"];
                            id userObj = res[@"user"];
                            if ([userObj isKindOfClass:[NSDictionary class]]) {
                                NSMutableDictionary *mutableUserObj = [userObj mutableCopy];
                                mutableUserObj[@"metadata"] = locationMetadata;
                                userObj = mutableUserObj;
                                
                                // Extract and store altitudeAdjustments from user object
                                id altitudeAdjustmentsObj = mutableUserObj[@"altitudeAdjustments"];
                                if ([altitudeAdjustmentsObj isKindOfClass:[NSArray class]]) {
                                    [RadarState.shared setAltitudeAdjustments:(NSArray *)altitudeAdjustmentsObj];
                                    [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Stored %lu altitude adjustments from track response", (unsigned long)[(NSArray *)altitudeAdjustmentsObj count]]];
                                } else {
                                    [RadarState.shared setAltitudeAdjustments:nil];
                                }
                            }
                            id nearbyGeofencesObj = res[@"nearbyGeofences"];
                            id inAppMessagesObj = res[@"inAppMessages"];
                            NSArray<RadarEvent *> *events = [RadarEvent eventsFromObject:eventsObj];
                            RadarUser *user = [[RadarUser alloc] initWithObject:userObj];
                            NSArray<RadarGeofence *> *nearbyGeofences = [RadarGeofence geofencesFromObject:nearbyGeofencesObj];
                            RadarVerifiedLocationToken *token = [[RadarVerifiedLocationToken alloc] initWithObject:res];

                            NSArray<RadarInAppMessage *> *inAppMessages = [RadarInAppMessage fromArray:inAppMessagesObj];
                            if (inAppMessages) {
                                [[RadarInAppMessageManager shared] onInAppMessageReceivedWithMessages:inAppMessages];
                            }
                                   
                            if (user) {
                                BOOL inGeofences = user.geofences && user.geofences.count;
                                BOOL atPlace = user.place != nil;
                                BOOL canExit = inGeofences || atPlace;
                                [RadarState.shared setCanExit:canExit];

                                NSMutableArray *geofenceIds = [NSMutableArray new];
                                if (user.geofences) {
                                    for (RadarGeofence *geofence in user.geofences) {
                                        [geofenceIds addObject:geofence._id];
                                    }
                                }
                                [RadarState.shared setGeofenceIds:geofenceIds];

                                NSString *placeId = nil;
                                if (user.place) {
                                    placeId = user.place._id;
                                }
                                [RadarState.shared setPlaceId:placeId];

                                NSMutableArray *regionIds = [NSMutableArray new];
                                if (user.country) {
                                    [regionIds addObject:user.country._id];
                                }
                                if (user.state) {
                                    [regionIds addObject:user.state._id];
                                }
                                if (user.dma) {
                                    [regionIds addObject:user.dma._id];
                                }
                                if (user.postalCode) {
                                    [regionIds addObject:user.postalCode._id];
                                }
                                [RadarState.shared setRegionIds:regionIds];

                                NSMutableArray *beaconIds = [NSMutableArray new];
                                if (user.beacons) {
                                    for (RadarBeacon *beacon in user.beacons) {
                                        [beaconIds addObject:beacon._id];
                                    }
                                }
                                [RadarState.shared setBeaconIds:beaconIds];
                            }
            
                            [RadarOfflineEventManager reset];

                            if (events && user) {
                                [RadarSettings setId:user._id];
                                [RadarState.shared setRadarUser:user];

                                // Update local trip state from server response
                                if (user.trip) {
                                    // Update local trip with latest state (ETAs, leg statuses, etc.)
                                    [RadarSettings setTrip:user.trip];
                                } else if ([RadarSettings tripOptions]) {
                                    // Trip ended server-side - restore previous tracking options
                                    [[RadarLocationManager sharedInstance] restartPreviousTrackingOptions];
                                    [RadarSettings setTripOptions:nil];
                                    [RadarSettings setTrip:nil];
                                }

                                [RadarSettings setUserDebug:user.debug];

                                if (location) {
                                    [[RadarDelegateHolder sharedInstance] didUpdateLocation:location user:user];
                                }

                                if (events.count) {
                                    [[RadarDelegateHolder sharedInstance] didReceiveEvents:events user:user];
                                }
                                
                                if (token) {
                                    [[RadarDelegateHolder sharedInstance] didUpdateToken:token];
                                }

                                id nearbyBeaconRegionsObj = res[@"nearbyBeaconRegions"];
                                if (nearbyBeaconRegionsObj && [nearbyBeaconRegionsObj isKindOfClass:[NSArray class]]) {
                                    NSArray<NSDictionary<NSString *, NSString *> *> *beaconRegions = (NSArray<NSDictionary<NSString *, NSString *> *> *)nearbyBeaconRegionsObj;
                                    [[RadarOneShotBeaconManager shared] registerBeaconRegionNotificationsFromArray:beaconRegions];
                                }
                                
                                return completionHandler(RadarStatusSuccess, res, events, user, nearbyGeofences, config, token);
                            } else {
                                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelInfo message:[NSString stringWithFormat:@"Setting %lu notifications remaining", (unsigned long)notificationsRemaining.count]];
                                [RadarState.shared setRegisteredNotifications:notificationsRemaining];
                            }

                            [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
            
                            completionHandler(RadarStatusErrorServer, nil, nil, nil, nil, nil, nil);
                        };
        RadarTraceSpan *span = [traceSpan clientChild:@"POST /v1/track"];
        if (verified && preparedFraudPayload) {
            [self.apiHelper requestWithMethod:@"POST" url:url headers:headers params:requestParams
                                        sleep:YES logPayload:YES extendedTimeout:NO
                               prepareRequest:^NSURLRequest *(NSURLRequest *request, NSError **error) {
                                   return [preparedFraudPayload prepareRequest:request error:error];
                               }
                    preparationFailureHandler:^(NSError *error) {
                        completionHandler(RadarStatusErrorBadRequest, nil, nil, nil, nil, nil, nil);
                    }
                                        trace:span
                            completionHandler:handleResponse];
        } else {
            [self.apiHelper requestWithMethod:@"POST" url:url headers:headers params:requestParams
                                        sleep:YES logPayload:YES extendedTimeout:NO prepareRequest:nil preparationFailureHandler:nil
                                        trace:span completionHandler:handleResponse];
        }
    }
}

- (void)verifyEventId:(NSString *)eventId verification:(RadarEventVerification)verification verifiedPlaceId:(NSString *)verifiedPlaceId {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey || !eventId) {
        return;
    }

    NSMutableDictionary *params = [NSMutableDictionary new];

    params[@"verification"] = @(verification);
    if (verifiedPlaceId) {
        params[@"verifiedPlaceId"] = verifiedPlaceId;
    }

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/events/%@/verification", host, eventId];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"PUT"
                                  url:url
                              headers:headers
                               params:params
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error){

                    }];
}

#pragma mark - Trips

- (void)createTripWithOptions:(RadarTripOptions *)options completionHandler:(RadarTripAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    if (!options || !options.externalId.length) {
        return completionHandler(RadarStatusErrorBadRequest, nil, nil);
    }

    NSMutableDictionary *params = [NSMutableDictionary new];
    params[@"userId"] = RadarSettings.userId;
    params[@"externalId"] = options.externalId;

    if (options.metadata) {
        params[@"metadata"] = options.metadata;
    }

    if (options.destinationGeofenceTag) {
        params[@"destinationGeofenceTag"] = options.destinationGeofenceTag;
    }

    if (options.destinationGeofenceExternalId) {
        params[@"destinationGeofenceExternalId"] = options.destinationGeofenceExternalId;
    }

    params[@"mode"] = [Radar stringForMode:options.mode];

    if (options.scheduledArrivalAt) {
        params[@"scheduledArrivalAt"] = [[RadarUtils isoDateFormatter] stringFromDate:options.scheduledArrivalAt];
    }

    if (options.approachingThreshold > 0) {
        params[@"approachingThreshold"] = [NSString stringWithFormat:@"%d", options.approachingThreshold];
    }

    if (options.legs && options.legs.count > 0) {
        params[@"legs"] = [RadarTripLeg arrayForLegs:options.legs];
    }
    
    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/trips", host];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"POST"
                                  url:url
                              headers:headers
                               params:params
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id tripObj = res[@"trip"];
                        id eventsObj = res[@"events"];
                        RadarTrip *trip = [[RadarTrip alloc] initWithObject:tripObj];
                        NSArray<RadarEvent *> *events = [RadarEvent eventsFromObject:eventsObj];

                        if (events && events.count) {
                            [[RadarDelegateHolder sharedInstance] didReceiveEvents:events user:nil];
                        }

                        completionHandler(RadarStatusSuccess, trip, events);
                    }];
}

- (void)updateTripWithOptions:(RadarTripOptions *)options status:(RadarTripStatus)status completionHandler:(RadarTripAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    if (!options || !options.externalId.length) {
        return completionHandler(RadarStatusErrorBadRequest, nil, nil);
    }

    NSMutableDictionary *params = [NSMutableDictionary new];
    params[@"userId"] = [RadarSettings userId];
    // don't pass the externalId like createTrip() does

    if (status != RadarTripStatusUnknown) {
        params[@"status"] = [Radar stringForTripStatus:status];
    }

    if (options.metadata) {
        params[@"metadata"] = options.metadata;
    }

    if (options.destinationGeofenceTag) {
        params[@"destinationGeofenceTag"] = options.destinationGeofenceTag;
    }

    if (options.destinationGeofenceExternalId) {
        params[@"destinationGeofenceExternalId"] = options.destinationGeofenceExternalId;
    }

    params[@"mode"] = [Radar stringForMode:options.mode];

    if (options.scheduledArrivalAt) {
        params[@"scheduledArrivalAt"] = [[RadarUtils isoDateFormatter] stringFromDate:options.scheduledArrivalAt];
    }

    if (options.approachingThreshold > 0) {
        params[@"approachingThreshold"] = [NSString stringWithFormat:@"%d", options.approachingThreshold];
    }

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/trips/%@/update", host, options.externalId];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"PATCH"
                                  url:url
                              headers:headers
                               params:params
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id tripObj = res[@"trip"];
                        id eventsObj = res[@"events"];
                        RadarTrip *trip = [[RadarTrip alloc] initWithObject:tripObj];
                        NSArray<RadarEvent *> *events = [RadarEvent eventsFromObject:eventsObj];

                        if (events && events.count) {
                            [[RadarDelegateHolder sharedInstance] didReceiveEvents:events user:nil];
                        }

                        completionHandler(RadarStatusSuccess, trip, events);
                    }];
}

- (void)updateTripLegWithTripId:(NSString *_Nonnull)tripId
                          legId:(NSString *_Nonnull)legId
                         status:(RadarTripLegStatus)status
              completionHandler:(RadarTripLegAPICompletionHandler _Nonnull)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil, nil);
    }
    
    if (!tripId || !legId) {
        return completionHandler(RadarStatusErrorBadRequest, nil, nil, nil);
    }
    
    NSMutableDictionary *params = [NSMutableDictionary new];
    params[@"status"] = [RadarTripLeg stringForStatus:status];
    
    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/trips/%@/legs/%@", host, tripId, legId];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    
    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];
    
    [self.apiHelper requestWithMethod:@"PATCH"
                                  url:url
                              headers:headers
                               params:params
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil, nil);
                        }
                        
                        id tripObj = res[@"trip"];
                        id legObj = res[@"leg"];
                        id eventsObj = res[@"events"];
                        RadarTrip *trip = [[RadarTrip alloc] initWithObject:tripObj];
                        RadarTripLeg *leg = [RadarTripLeg legFromDictionary:legObj];
                        NSArray<RadarEvent *> *events = [RadarEvent eventsFromObject:eventsObj];
                        
                        if (events && events.count) {
                            [[RadarDelegateHolder sharedInstance] didReceiveEvents:events user:nil];
                        }
                        
                        completionHandler(RadarStatusSuccess, trip, leg, events);
                    }];
}

- (void)reorderTripLegsWithTripId:(NSString *_Nonnull)tripId
                           legIds:(NSArray<NSString *> *_Nonnull)legIds
                completionHandler:(RadarTripAPICompletionHandler _Nonnull)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    if (!tripId || !legIds || legIds.count == 0) {
        return completionHandler(RadarStatusErrorBadRequest, nil, nil);
    }

    NSMutableDictionary *params = [NSMutableDictionary new];
    params[@"legs"] = legIds;

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/trips/%@/legs", host, tripId];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"PUT"
                                  url:url
                              headers:headers
                               params:params
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id tripObj = res[@"trip"];
                        id eventsObj = res[@"events"];
                        RadarTrip *trip = [[RadarTrip alloc] initWithObject:tripObj];
                        NSArray<RadarEvent *> *events = [RadarEvent eventsFromObject:eventsObj];

                        if (events && events.count) {
                            [[RadarDelegateHolder sharedInstance] didReceiveEvents:events user:nil];
                        }

                        completionHandler(RadarStatusSuccess, trip, events);
                    }];
}

- (void)getContextForLocation:(CLLocation *_Nonnull)location completionHandler:(RadarContextAPICompletionHandler _Nonnull)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"coordinates=%.06f,%.06f", location.coordinate.latitude, location.coordinate.longitude];

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/context?%@", host, queryString];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id contextObj = res[@"context"];
                        RadarContext *context = [[RadarContext alloc] initWithObject:contextObj];
                        if (context) {
                            return completionHandler(RadarStatusSuccess, res, context);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)searchPlacesNear:(CLLocation *_Nonnull)near
                  radius:(int)radius
                  chains:(NSArray *_Nullable)chains
           chainMetadata:(NSDictionary<NSString *, NSString *> *_Nullable)chainMetadata
              categories:(NSArray *_Nullable)categories
                  groups:(NSArray *_Nullable)groups
            countryCodes:(NSArray *_Nullable)countryCodes
                   limit:(int)limit
       completionHandler:(RadarSearchPlacesAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    int finalLimit = MIN(limit, 100);

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude];
    [queryString appendFormat:@"&radius=%d", radius];
    [queryString appendFormat:@"&limit=%d", finalLimit];
    if (chains && [chains count] > 0) {
        [queryString appendFormat:@"&chains=%@", [chains componentsJoinedByString:@","]];
    }
    if (categories && [categories count] > 0) {
        [queryString appendFormat:@"&categories=%@", [categories componentsJoinedByString:@","]];
    }
    if (groups && [groups count] > 0) {
        [queryString appendFormat:@"&groups=%@", [groups componentsJoinedByString:@","]];
    }

    if (countryCodes && [countryCodes count] > 0) {
        [queryString appendFormat:@"&country=%@", [countryCodes componentsJoinedByString:@","]];
    }

    [chainMetadata enumerateKeysAndObjectsUsingBlock:^(NSString *_Nonnull key, NSString *_Nonnull value, BOOL *_Nonnull stop) {
        [queryString appendFormat:@"&chainMetadata[%@]=\"%@\"", key, value];
    }];

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/search/places?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id placesObj = res[@"places"];
                        NSArray<RadarPlace *> *places = [RadarPlace placesFromObject:placesObj];
                        if (places) {
                            return completionHandler(RadarStatusSuccess, res, places);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)searchGeofencesNear:(CLLocation *_Nonnull)near
                     radius:(int)radius
                       tags:(NSArray *_Nullable)tags
                   metadata:(NSDictionary *_Nullable)metadata
                      limit:(int)limit
            includeGeometry:(BOOL)includeGeometry
          completionHandler:(RadarSearchGeofencesAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    int finalLimit = MIN(limit, 1000);

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude];
    if (radius > 0) {
        [queryString appendFormat:@"&radius=%d", radius];
    }
    [queryString appendFormat:@"&limit=%d", finalLimit];
    if (tags && [tags count] > 0) {
        [queryString appendFormat:@"&tags=%@", [tags componentsJoinedByString:@","]];
    }
    if (metadata && [metadata count] > 0) {
        for (NSString *key in metadata) {
            [queryString appendFormat:@"&metadata[%@]=%@", key, metadata[key]];
        }
    }
    
    [queryString appendFormat:@"&includeGeometry=%@", includeGeometry ? @"true" : @"false"];
    

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/search/geofences?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id geofencesObj = res[@"geofences"];
                        NSArray<RadarGeofence *> *geofences = [RadarGeofence geofencesFromObject:geofencesObj];
                        if (geofences) {
                            return completionHandler(RadarStatusSuccess, res, geofences);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)searchBeaconsNear:(CLLocation *)near radius:(int)radius limit:(int)limit completionHandler:(RadarSearchBeaconsAPICompletionHandler)completionHandler {
    [self searchBeaconsNear:near radius:radius limit:limit traceSpan:nil completionHandler:completionHandler];
}

- (void)searchBeaconsNear:(CLLocation *)near
                   radius:(int)radius
                    limit:(int)limit
                traceSpan:(RadarTraceSpan *_Nullable)traceSpan
        completionHandler:(RadarSearchBeaconsAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil, nil);
    }

    int finalLimit = MIN(limit, 100);

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude];
    [queryString appendFormat:@"&radius=%d", radius];
    [queryString appendFormat:@"&limit=%d", finalLimit];
    // Only iBeacons. CoreLocation can only range and monitor iBeacons. The server filters by type
    // before applying `limit`, so other beacon types can't crowd iBeacons out of the results.
    [queryString appendString:@"&type=ibeacon"];

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/search/beacons?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];
    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                       prepareRequest:nil
            preparationFailureHandler:nil
                                trace:[traceSpan clientChild:@"GET /v1/search/beacons"]
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil, nil);
                        }

                        id beaconsObj = res[@"beacons"];
                        NSArray<RadarBeacon *> *beacons = [RadarBeacon beaconsFromObject:beaconsObj];

                        NSMutableArray<NSString *> *beaconUUIDs = [NSMutableArray new];
                        id metaObj = res[@"meta"];
                        if (metaObj) {
                            NSDictionary *meta = (NSDictionary *)metaObj;
                            id settingsObj = meta[@"settings"];
                            if (settingsObj) {
                                NSDictionary *settings = (NSDictionary *)settingsObj;
                                id beaconsObj = settings[@"beacons"];
                                if (beaconsObj) {
                                    NSDictionary *beacons = (NSDictionary *)beaconsObj;
                                    NSArray<NSString *> *uuids = beacons[@"uuids"];
                                    for (NSString *uuid in uuids) {
                                        if (uuid && uuid.length) {
                                            [beaconUUIDs addObject:uuid];
                                        }
                                    }
                                    [RadarSettings setBeaconUUIDs:beaconUUIDs];
                                }
                            }
                        }

                        completionHandler(RadarStatusSuccess, res, beacons, beaconUUIDs);
                    }];
}

- (void)autocompleteQuery:(NSString *)query
                     near:(CLLocation *_Nullable)near
                   layers:(NSArray<NSString *> *_Nullable)layers
                    limit:(int)limit
                  country:(NSString *_Nullable)country
                 mailable:(BOOL)mailable
             sessionToken:(NSString *_Nullable)sessionToken
        completionHandler:(RadarGeocodeAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    int finalLimit = MIN(limit, 100);

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"query=%@", query];
    if (near) {
        [queryString appendFormat:@"&near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude];
    }
    if (layers && layers.count > 0) {
        [queryString appendFormat:@"&layers=%@", [layers componentsJoinedByString:@","]];
    }
    if (limit) {
        [queryString appendFormat:@"&limit=%d", finalLimit];
    }
    if (country) {
        [queryString appendFormat:@"&country=%@", country];
    }
    if (mailable) {
        [queryString appendFormat:@"&mailable=true"];
    }
    // Sessions only apply to autocomplete for now. RadarAutocompleteSession is the only caller
    // that supplies a token.
    if (sessionToken) {
        [queryString appendFormat:@"&sessionToken=%@", sessionToken];
    }

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/search/autocomplete?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id addressesObj = res[@"addresses"];
                        NSArray<RadarAddress *> *addresses = [RadarAddress addressesFromObject:addressesObj];
                        if (addresses) {
                            return completionHandler(RadarStatusSuccess, res, addresses);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)autocompleteQuery:(NSString *)query
                     near:(CLLocation *_Nullable)near
                   layers:(NSArray<NSString *> *_Nullable)layers
                    limit:(int)limit
                  country:(NSString *_Nullable)country
                 mailable:(BOOL)mailable
        completionHandler:(RadarGeocodeAPICompletionHandler)completionHandler {
    [self autocompleteQuery:query near:near layers:layers limit:limit country:country mailable:mailable sessionToken:nil completionHandler:completionHandler];
}

- (void)autocompleteQuery:(NSString *)query
                     near:(CLLocation *_Nullable)near
                   layers:(NSArray<NSString *> *_Nullable)layers
                    limit:(int)limit
                  country:(NSString *_Nullable)country
        completionHandler:(RadarGeocodeAPICompletionHandler)completionHandler {
    [self autocompleteQuery:query near:near layers:layers limit:limit country:country mailable:NO sessionToken:nil completionHandler:completionHandler];
}

- (void)autocompleteQuery:(NSString *)query near:(CLLocation *_Nullable)near limit:(int)limit completionHandler:(RadarGeocodeAPICompletionHandler)completionHandler {
    [self autocompleteQuery:query near:near layers:nil limit:limit country:nil mailable:NO sessionToken:nil completionHandler:completionHandler];
}

- (void)geocodeAddress:(NSString *)query 
                layers:(NSArray<NSString *> *_Nullable)layers
             countries:(NSArray<NSString *> *_Nullable)countries
     completionHandler:(RadarGeocodeAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"query=%@", query];
    if (layers && layers.count > 0) {
        [queryString appendFormat:@"&layers=%@", [layers componentsJoinedByString:@","]];
    }
    if (countries && countries.count > 0) {
        [queryString appendFormat:@"&country=%@", [countries componentsJoinedByString:@","]];
    }

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/geocode/forward?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id addressesObj = res[@"addresses"];
                        NSArray<RadarAddress *> *addresses = [RadarAddress addressesFromObject:addressesObj];
                        if (addresses) {
                            return completionHandler(RadarStatusSuccess, res, addresses);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)reverseGeocodeLocation:(CLLocation *)location 
                        layers:(NSArray<NSString *> *_Nullable)layers
             completionHandler:(RadarGeocodeAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"coordinates=%.06f,%.06f", location.coordinate.latitude, location.coordinate.longitude];
    if (layers && layers.count > 0) {
        [queryString appendFormat:@"&layers=%@", [layers componentsJoinedByString:@","]];
    }

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/geocode/reverse?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id addressesObj = res[@"addresses"];
                        NSArray<RadarAddress *> *addresses = [RadarAddress addressesFromObject:addressesObj];
                        if (addresses) {
                            return completionHandler(RadarStatusSuccess, res, addresses);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)ipGeocodeWithCompletionHandler:(RadarIPGeocodeAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil, NO, nil);
    }

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/geocode/ip", host];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil, NO, error);
                        }

                        id addressObj = res[@"address"];
                        RadarAddress *address = [[RadarAddress alloc] initWithObject:addressObj];
                        id proxyObj = res[@"proxy"];
                        BOOL proxy = NO;
                        if ([proxyObj isKindOfClass:[NSNumber class]]) {
                            NSNumber *proxyNumber = (NSNumber *)proxyObj;
                            proxy = [proxyNumber boolValue];
                        }

                        if (address) {
                            return completionHandler(RadarStatusSuccess, res, address, proxy, nil);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil, NO, nil);
                    }];
}

- (void)getDistanceFromOrigin:(CLLocation *)origin
                  destination:(CLLocation *)destination
                        modes:(RadarRouteMode)modes
                        units:(RadarRouteUnits)units
               geometryPoints:(int)geometryPoints
            completionHandler:(RadarDistanceAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendFormat:@"origin=%.06f,%.06f", origin.coordinate.latitude, origin.coordinate.longitude];
    [queryString appendFormat:@"&destination=%.06f,%.06f", destination.coordinate.latitude, destination.coordinate.longitude];
    NSMutableArray<NSString *> *modesArr = [NSMutableArray array];
    if (modes & RadarRouteModeFoot) {
        [modesArr addObject:@"foot"];
    }
    if (modes & RadarRouteModeBike) {
        [modesArr addObject:@"bike"];
    }
    if (modes & RadarRouteModeCar) {
        [modesArr addObject:@"car"];
    }
    if (modes & RadarRouteModeTruck) {
        [modesArr addObject:@"truck"];
    }
    if (modes & RadarRouteModeMotorbike) {
        [modesArr addObject:@"motorbike"];
    }
    [queryString appendFormat:@"&modes=%@", [modesArr componentsJoinedByString:@","]];
    NSString *unitsStr;
    if (units == RadarRouteUnitsMetric) {
        unitsStr = @"metric";
    } else {
        unitsStr = @"imperial";
    }
    [queryString appendFormat:@"&units=%@", unitsStr];
    if (geometryPoints > 1) {
        [queryString appendFormat:@"&geometryPoints=%d", geometryPoints];
    }
    [queryString appendString:@"&geometry=linestring"];

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/route/distance?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id routesObj = res[@"routes"];
                        RadarRoutes *routes = [[RadarRoutes alloc] initWithObject:routesObj];
                        if (routes) {
                            return completionHandler(RadarStatusSuccess, res, routes);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)getMatrixFromOrigins:(NSArray<CLLocation *> *)origins
                destinations:(NSArray<CLLocation *> *)destinations
                        mode:(RadarRouteMode)mode
                       units:(RadarRouteUnits)units
           completionHandler:(RadarMatrixAPICompletionHandler)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    NSMutableString *queryString = [NSMutableString new];
    [queryString appendString:@"origins="];
    for (int i = 0; i < origins.count; i++) {
        CLLocation *origin = origins[i];
        [queryString appendFormat:@"%.06f,%.06f", origin.coordinate.latitude, origin.coordinate.longitude];
        if (i < origins.count - 1) {
            [queryString appendString:@"|"];
        }
    }
    [queryString appendString:@"&destinations="];
    for (int i = 0; i < destinations.count; i++) {
        CLLocation *destination = destinations[i];
        [queryString appendFormat:@"%.06f,%.06f", destination.coordinate.latitude, destination.coordinate.longitude];
        if (i < destinations.count - 1) {
            [queryString appendString:@"|"];
        }
    }
    NSString *modeStr;
    if (mode == RadarRouteModeFoot) {
        modeStr = @"foot";
    } else if (mode == RadarRouteModeBike) {
        modeStr = @"bike";
    } else if (mode == RadarRouteModeCar) {
        modeStr = @"car";
    } else if (mode == RadarRouteModeTruck) {
        modeStr = @"truck";
    } else if (mode == RadarRouteModeMotorbike) {
        modeStr = @"motorbike";
    }
    [queryString appendFormat:@"&mode=%@", modeStr];
    NSString *unitsStr;
    if (units == RadarRouteUnitsMetric) {
        unitsStr = @"metric";
    } else {
        unitsStr = @"imperial";
    }
    [queryString appendFormat:@"&units=%@", unitsStr];

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/route/matrix?%@", host, queryString];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"GET"
                                  url:url
                              headers:headers
                               params:nil
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id matrixObj = res[@"matrix"];
                        RadarRouteMatrix *matrix = [[RadarRouteMatrix alloc] initWithObject:matrixObj];
                        if (matrix) {
                            return completionHandler(RadarStatusSuccess, res, matrix);
                        }

                        completionHandler(RadarStatusErrorServer, nil, nil);
                    }];
}

- (void)sendEvent:(NSString *)conversionName
     withMetadata:(NSDictionary *_Nullable)metadata
     withCampaign:(NSString *_Nullable)campaign
completionHandler:(RadarSendEventAPICompletionHandler _Nonnull)completionHandler {
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        return completionHandler(RadarStatusErrorPublishableKey, nil, nil);
    }

    NSMutableDictionary *params = [NSMutableDictionary new];
    params[@"id"] = [RadarSettings _id];
    params[@"installId"] = [RadarSettings installId];
    params[@"userId"] = [RadarSettings userId];
    params[@"deviceId"] = [RadarUtilsDeprecated deviceId];

    params[@"type"] = conversionName;
    params[@"metadata"] = metadata;
    params[@"campaign"] = campaign;

    NSString *host = [RadarSettings host];
    NSString *url = [NSString stringWithFormat:@"%@/v1/events", host];
    url = [url stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];

    NSDictionary *headers = [RadarAPIClient headersWithPublishableKey:publishableKey];

    [self.apiHelper requestWithMethod:@"POST"
                                  url:url
                              headers:headers
                               params:params
                                sleep:NO
                           logPayload:YES
                      extendedTimeout:NO
                    completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSError *_Nullable error) {
                        if (status != RadarStatusSuccess || !res) {
                            return completionHandler(status, nil, nil);
                        }

                        id eventObj = res[@"event"];
                        RadarEvent *customEvent = [[RadarEvent alloc] initWithObject:eventObj];

                        if (!customEvent) {
                            [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelError message:@"POST /events did not return a new event"];

                            return completionHandler(RadarStatusErrorServer, nil, nil);
                        }

                        return completionHandler(RadarStatusSuccess, res, customEvent);
                    }];
}
@end
