//
//  RadarVerificationManager.m
//  RadarSDK
//
//  Created by Nick Patrick on 1/3/23.
//  Copyright © 2023 Radar Labs, Inc. All rights reserved.
//

#import <Foundation/Foundation.h>
@import Network;

#import "RadarVerificationManager.h"

#import "Radar+Internal.h"
#import "RadarAPIClient.h"
#import "RadarAPIClient+Internal.h"
#import "RadarSdkConfiguration.h"
#import "RadarOneShotBeaconManager+Internal.h"
#import "RadarNearbyBeaconSearch+Internal.h"
#import "RadarContinuousBeaconManager+Internal.h"
#import "RadarDelegateHolder.h"
#import "RadarLocationManager.h"
#import "RadarLogger.h"
#import "RadarSettings.h"
#import "RadarState.h"
#import "RadarUtils.h"
#import "RadarRevealRiskManager.h"
#import "RadarTrackVerifiedRequestPreparer.h"
#import "RadarVerifiedTrackContext.h"

#include <ifaddrs.h>
#include <arpa/inet.h>

#if __has_include(<RadarSDK/RadarSDK-Swift.h>)
#import <RadarSDK/RadarSDK-Swift.h>
#elif __has_include("RadarSDK-Swift.h")
#import "RadarSDK-Swift.h"
#endif

@protocol RadarVerificationManagerSwiftHost

@property (assign, nonatomic) NSTimeInterval startedInterval;
@property (assign, nonatomic) BOOL startedBeacons;
@property (strong, nonatomic) NSTimer *intervalTimer;
@property (strong, nonatomic) RadarVerifiedLocationToken *lastToken;
@property (assign, nonatomic) NSTimeInterval lastTokenSystemUptime;
@property (assign, nonatomic) BOOL lastTokenBeacons;
@property (strong, nonatomic) NSString *lastIPs;
@property (assign, nonatomic) NSTimeInterval lastIPChangeDeliveredAt;
@property (copy, nonatomic) NSString *expectedCountryCode;
@property (copy, nonatomic) NSString *expectedStateCode;
@property (weak, nonatomic) RadarVerificationManagerSwift *swiftInstance;

@end


// The IP-only check that asked for a precise check (step-up), with the values of that call. The next precise
// trackVerified call sends previousCheckId only if it has the same user ID, reason, and transaction ID. This is kept in
// memory only, so it does not survive an app restart.
@interface RadarStepUpLink : NSObject

@property (nonatomic, copy, readonly) NSString *previousCheckId;
@property (nonatomic, copy, readonly, nullable) NSString *userId;
@property (nonatomic, copy, readonly, nullable) NSString *reason;
@property (nonatomic, copy, readonly, nullable) NSString *transactionId;

- (instancetype)initWithPreviousCheckId:(NSString *)previousCheckId
                                 userId:(NSString *_Nullable)userId
                                 reason:(NSString *_Nullable)reason
                          transactionId:(NSString *_Nullable)transactionId;

- (BOOL)matchesUserId:(NSString *_Nullable)userId reason:(NSString *_Nullable)reason transactionId:(NSString *_Nullable)transactionId;

@end

@implementation RadarStepUpLink

- (instancetype)initWithPreviousCheckId:(NSString *)previousCheckId
                                 userId:(NSString *)userId
                                 reason:(NSString *)reason
                          transactionId:(NSString *)transactionId {
    self = [super init];
    if (self) {
        _previousCheckId = [previousCheckId copy];
        _userId = [userId copy];
        _reason = [reason copy];
        _transactionId = [transactionId copy];
    }
    return self;
}

// Two nil strings are equal.
static BOOL RadarStepUpValuesMatch(NSString *_Nullable a, NSString *_Nullable b) {
    return a == b || [a isEqualToString:b];
}

- (BOOL)matchesUserId:(NSString *)userId reason:(NSString *)reason transactionId:(NSString *)transactionId {
    return RadarStepUpValuesMatch(self.userId, userId) && RadarStepUpValuesMatch(self.reason, reason) &&
           RadarStepUpValuesMatch(self.transactionId, transactionId);
}

@end

// The values of one trackVerified call. They do not change while the call runs.
@interface RadarTrackVerifiedCall : NSObject

@property (nonatomic, assign) BOOL rangeBeacons;
@property (nonatomic, assign) RadarTrackingOptionsDesiredAccuracy desiredAccuracy;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, copy, nullable) NSString *transactionId;
@property (nonatomic, assign) RadarVerificationLevel verificationLevel;
@property (nonatomic, assign) BOOL linkStepUp;
@property (nonatomic, assign) BOOL foreground;
@property (nonatomic, strong) RadarTraceSpan *trace;
@property (nonatomic, copy, nullable) RadarTrackVerifiedCompletionHandler completionHandler;

@end

@implementation RadarTrackVerifiedCall
@end

@interface RadarVerificationManager () <RadarVerificationManagerSwiftHost>

// Allows tests to inject a location manager per instance; nil uses the shared manager.
@property (nullable, nonatomic, strong) RadarLocationManager *trackVerifiedLocationManager;

// Allows tests to inject a fraud helper per instance; nil uses the installed fraud SDK.
@property (nonatomic, copy, nullable) RadarTrackVerifiedRequestPreparer * _Nonnull (^requestPreparerFactory)(NSDictionary<NSString *, id> *options);

@property (nonatomic, retain) nw_path_monitor_t monitor;

@property (nonatomic, strong, nullable) RadarStepUpLink *stepUpLink;

@end

@implementation RadarVerificationManager

// because the properties now comes from RadarVerificationManagerSwiftHost protocol, the properties needs to be manually synthesized
@synthesize expectedStateCode;
@synthesize intervalTimer;
@synthesize lastIPChangeDeliveredAt;
@synthesize lastIPs;
@synthesize lastToken;
@synthesize lastTokenBeacons;
@synthesize lastTokenSystemUptime;
@synthesize startedBeacons;
@synthesize startedInterval;
@synthesize swiftInstance;
@synthesize expectedCountryCode;


+ (instancetype)sharedInstance {
    static dispatch_once_t once;
    static id sharedInstance;
    if ([NSThread isMainThread]) {
        dispatch_once(&once, ^{
            sharedInstance = [self new];

            // this must run after sharedInstance has been initialized
            dispatch_async(dispatch_get_main_queue(), ^{
                // touch swift shared instance to initialize it
                [RadarVerificationManagerSwift sharedInstance];
            });
        });
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            dispatch_once(&once, ^{
                sharedInstance = [self new];

                // this must run after sharedInstance has been initialized
                dispatch_async(dispatch_get_main_queue(), ^{
                    // touch swift shared instance to initialize it
                    [RadarVerificationManagerSwift sharedInstance];
                });
            });
        });
    }
    return sharedInstance;
}

- (void)trackVerifiedWithCompletionHandler:(RadarTrackVerifiedCompletionHandler)completionHandler {
    [self trackVerifiedWithBeacons:NO desiredAccuracy:RadarTrackingOptionsDesiredAccuracyMedium reason:nil transactionId:nil completionHandler:completionHandler];
}

- (void)trackVerifiedWithBeacons:(BOOL)beacons desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy reason:(NSString *)reason transactionId:(NSString *)transactionId completionHandler:(RadarTrackVerifiedCompletionHandler)completionHandler {
    RadarTrackVerifiedOptions *options = [RadarTrackVerifiedOptions new];
    options.beacons = beacons;
    options.desiredAccuracy = desiredAccuracy;
    options.reason = reason;
    options.transactionId = transactionId;
    options.verificationLevel = RadarVerificationLevelPrecise;
    [self trackVerifiedWithOptions:options linkStepUp:NO completionHandler:completionHandler];
}

+ (BOOL)fraudSDKAvailable {
    return NSClassFromString(@"RadarSDKFraud") != nil;
}

- (RadarLocationManager *)locationManager {
    return self.trackVerifiedLocationManager ?: [RadarLocationManager sharedInstance];
}

- (NSString *_Nullable)matchingPreviousCheckIdWithReason:(NSString *)reason transactionId:(NSString *_Nullable)transactionId {
    RadarStepUpLink *link = self.stepUpLink;
    return [link matchesUserId:[RadarSettings userId] reason:reason transactionId:transactionId] ? link.previousCheckId : nil;
}

// The same check that RadarLocationManager makes before it fails with RadarStatusErrorPermissions.
- (BOOL)canGetLocationWithoutPromptWithLocationManager:(RadarLocationManager *)locationManager {
    CLAuthorizationStatus authorizationStatus = [locationManager.permissionsHelper locationAuthorizationStatus];
    return authorizationStatus == kCLAuthorizationStatusAuthorizedWhenInUse || authorizationStatus == kCLAuthorizationStatusAuthorizedAlways;
}

- (BOOL)readForegroundOnMainThread {
    __block BOOL foreground = NO;
    if ([NSThread isMainThread]) {
        foreground = [RadarUtilsDeprecated foreground];
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            foreground = [RadarUtilsDeprecated foreground];
        });
    }
    return foreground;
}

// Every exit of trackVerified calls this. It runs on the main thread: a failure goes to the delegate, then the result
// goes to the completion handler.
- (void)completeTrackVerified:(RadarStatus)status
                        token:(RadarVerifiedLocationToken *_Nullable)token
            completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler {
    [RadarUtilsDeprecated runOnMainThread:^{
        if (status != RadarStatusSuccess) {
            [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
        }

        if (completionHandler) {
            completionHandler(status, token);
        }
    }];
}

- (void)trackVerifiedWithOptions:(RadarTrackVerifiedOptions *)options
                      linkStepUp:(BOOL)linkStepUp
               completionHandler:(RadarTrackVerifiedCompletionHandler)completionHandler {
    RadarTrackVerifiedCall *call = [RadarTrackVerifiedCall new];
    call.rangeBeacons = options.beacons;
    call.desiredAccuracy = options.desiredAccuracy;
    call.reason = options.reason ?: @"manual";
    call.transactionId = options.transactionId;
    call.verificationLevel = options.verificationLevel;
    call.linkStepUp = linkStepUp;
    call.foreground = [self readForegroundOnMainThread];

    // Every exit calls completionHandler on the main thread, so the wrapper ends the root on each of them. reason and
    // transactionId can come from the app, so they're never recorded.
    RadarTraceSpan *trace = [RadarTraceSpan startWithName:@"radar.track_verified"];
    [trace setRequestedVerificationLevel:call.verificationLevel];
    if (call.verificationLevel == RadarVerificationLevelIp) {
        // An IP-level call can run an IP-only check, where desiredAccuracy and beacons have no effect. Its span
        // gets them only when a precise check runs.
        [trace recordAppContextWithForeground:call.foreground];
    } else {
        [trace recordTrackWithDesiredAccuracy:call.desiredAccuracy beacons:call.rangeBeacons foreground:call.foreground];
    }
    [trace setVerifiedFailover:NO];
    call.trace = trace;
    call.completionHandler = [trace endingTrackVerifiedHandler:completionHandler];

    [self getVerifiedConfigWithTrace:trace
                          completion:^(RadarStatus status, RadarConfig *_Nullable config, BOOL useSecondaryVerifiedHost) {
                              if (status != RadarStatusSuccess || !config) {
                                  [self completeTrackVerified:status token:nil completionHandler:call.completionHandler];
                                  return;
                              }

                              [self resolveLocationForCall:call
                                                completion:^(RadarStatus status, CLLocation *_Nullable location) {
                                                    if (status != RadarStatusSuccess) {
                                                        [self completeTrackVerified:status token:nil completionHandler:call.completionHandler];
                                                        return;
                                                    }

                                                    [self prepareVerifiedTrackForCall:call
                                                                             location:location
                                                                               config:config
                                                             useSecondaryVerifiedHost:useSecondaryVerifiedHost];
                                                }];
                          }];
}

// Gets the verified config. When the primary verified host does not send a Radar response (a response with meta), it
// asks the secondary verified host once.
- (void)getVerifiedConfigWithTrace:(RadarTraceSpan *)trace
                        completion:(void (^)(RadarStatus status, RadarConfig *_Nullable config, BOOL useSecondaryVerifiedHost))completion {
    [[RadarAPIClient sharedInstance]
         getConfigForUsage:@"verify"
                  verified:YES
  useSecondaryVerifiedHost:NO
                 traceSpan:trace
         completionHandler:^(RadarStatus status, RadarConfig *_Nullable config) {
             BOOL isRadarResponse = (config && config.meta);
             if (isRadarResponse) {
                 completion(status, config, NO);
                 return;
             }

             [[RadarLogger sharedInstance]
                 logWithLevel:RadarLogLevelInfo
                      message:@"trackVerified: primary verified host returned non-Radar response, retrying on secondary"];

             [trace setVerifiedFailover:YES];
             [[RadarAPIClient sharedInstance]
                  getConfigForUsage:@"verify"
                           verified:YES
           useSecondaryVerifiedHost:YES
                          traceSpan:trace
                  completionHandler:^(RadarStatus secondaryStatus, RadarConfig *_Nullable secondaryConfig) {
                      completion(secondaryStatus, secondaryConfig, YES);
                  }];
         }];
}

// Gets the location for the check. A success with a nil location means an IP-only check: no beacons, no location
// request, and no permission prompt.
- (void)resolveLocationForCall:(RadarTrackVerifiedCall *)call
                    completion:(void (^)(RadarStatus status, CLLocation *_Nullable location))completion {
    RadarTraceSpan *trace = call.trace;
    RadarLocationManager *locationManager = self.locationManager;
    if (call.verificationLevel == RadarVerificationLevelIp && ![self canGetLocationWithoutPromptWithLocationManager:locationManager]) {
        // Each IP-only check starts a new step-up attempt.
        if (call.linkStepUp) {
            self.stepUpLink = nil;
        }
        [trace setVerificationLevel:RadarVerificationLevelIp];
        completion(RadarStatusSuccess, nil);
        return;
    }

    [trace setVerificationLevel:RadarVerificationLevelPrecise];
    if (call.verificationLevel == RadarVerificationLevelIp) {
        [trace recordLocationRequestWithDesiredAccuracy:call.desiredAccuracy beacons:call.rangeBeacons];
    }

    [locationManager getLocationWithDesiredAccuracy:call.desiredAccuracy
                                  completionHandler:[trace tracingLocationHandler:^(RadarStatus status, CLLocation *_Nullable location, BOOL stopped) {
                                      // A precise check never falls back to IP, so a success without a location is a location error.
                                      if (status == RadarStatusSuccess && !location) {
                                          completion(RadarStatusErrorLocation, nil);
                                          return;
                                      }
                                      completion(status, location);
                                  }]];
}

// Makes the fraud request preparer, gets the beacons if the call asks for them, then sends the request.
- (void)prepareVerifiedTrackForCall:(RadarTrackVerifiedCall *)call
                           location:(CLLocation *_Nullable)location
                             config:(RadarConfig *)config
           useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost {
    if (![RadarVerificationManager fraudSDKAvailable] && !self.requestPreparerFactory) {
        [[RadarLogger sharedInstance]
            logWithLevel:RadarLogLevelError
                 message:@"A compatible Radar Fraud SDK is required for verified requests."];
        [self completeTrackVerified:RadarStatusErrorPlugin token:nil completionHandler:call.completionHandler];
        return;
    }

    NSMutableDictionary *preparerOptions = [NSMutableDictionary dictionary];
    if (location) {
        preparerOptions[@"location"] = location;
    }
    if (config.nonce) {
        preparerOptions[@"nonce"] = config.nonce;
    }
    RadarTrackVerifiedRequestPreparer *requestPreparer =
        self.requestPreparerFactory
            ? self.requestPreparerFactory(preparerOptions)
            : [[RadarTrackVerifiedRequestPreparer alloc] initWithOptions:preparerOptions];

    NSString *revealRiskId = [RadarRevealRiskManager shared].revealRiskId;

    void (^sendWithBeacons)(NSArray<RadarBeacon *> *_Nullable) = ^(NSArray<RadarBeacon *> *_Nullable beacons) {
        [self sendVerifiedTrackForCall:call
                              location:location
                               beacons:beacons
                       requestPreparer:requestPreparer
                          revealRiskId:revealRiskId
              useSecondaryVerifiedHost:useSecondaryVerifiedHost];
    };

    if (call.rangeBeacons && location) {
        [self collectBeaconsNear:location trace:call.trace completion:sendWithBeacons];
    } else {
        sendWithBeacons(nil);
    }
}

// Gives the continuously ranged beacons near location. If there are none, it searches for beacons and ranges them.
// completion gets nil when ranging fails.
- (void)collectBeaconsNear:(CLLocation *)location
                     trace:(RadarTraceSpan *)trace
                completion:(void (^)(NSArray<RadarBeacon *> *_Nullable beacons))completion {
    [RadarUtilsDeprecated runOnMainThread:^{
        NSArray<RadarBeacon *> *continuousBeacons = [[RadarContinuousBeaconManager shared] beaconsNear:location];
        if (!continuousBeacons) {
            [trace setBeaconSource:@"search"];
            [self rangeBeaconsNear:location trace:trace completion:completion];
            return;
        }

        [trace setBeaconSource:@"continuous"];

        [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug
                                           message:[NSString stringWithFormat:@"Using continuously ranged beacons | beacons.count = %lu", (unsigned long)continuousBeacons.count]];

        completion(continuousBeacons);
    }];
}

// Searches for the beacons near location, then ranges them one time. completion gets nil when ranging fails, and an
// empty array when the search finds no beacons.
- (void)rangeBeaconsNear:(CLLocation *)location
                   trace:(RadarTraceSpan *)trace
              completion:(void (^)(NSArray<RadarBeacon *> *_Nullable beacons))completion {
    [[RadarAPIClient sharedInstance]
        searchBeaconsNear:location
                   radius:RadarNearbyBeaconSearch.radius
                    limit:RadarNearbyBeaconSearch.limit
                traceSpan:trace
        completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarBeacon *> *_Nullable beacons,
                            NSArray<NSString *> *_Nullable beaconUUIDs) {
            // Continuous ranging couldn't serve this request, so it ranges this
            // search's beacons from now on rather than searching again itself.
            [RadarUtilsDeprecated runOnMainThread:^{
                [[RadarContinuousBeaconManager shared] handleSearchFrom:location status:status beaconUUIDs:beaconUUIDs beacons:beacons];
            }];

            void (^rangeCompletion)(RadarStatus, NSArray<RadarBeacon *> *_Nullable) =
                ^(RadarStatus rangeStatus, NSArray<RadarBeacon *> *_Nullable rangedBeacons) {
                    completion(rangeStatus == RadarStatusSuccess ? rangedBeacons : nil);
                };

            if (beaconUUIDs && beaconUUIDs.count) {
                [RadarUtilsDeprecated runOnMainThread:^{
                    [[RadarOneShotBeaconManager shared] rangeBeaconUUIDs:beaconUUIDs
                                                       completionHandler:[trace tracingBeaconHandler:rangeCompletion mode:@"uuids"]];
                }];
            } else if (beacons && beacons.count) {
                [RadarUtilsDeprecated runOnMainThread:^{
                    [[RadarOneShotBeaconManager shared] rangeBeacons:beacons
                                                   completionHandler:[trace tracingBeaconHandler:rangeCompletion mode:@"beacons"]];
                }];
            } else {
                completion(@[]);
            }
        }];
}

// Prepares the fraud payload, then sends the verified track request. A nil location sends an IP-only check.
- (void)sendVerifiedTrackForCall:(RadarTrackVerifiedCall *)call
                        location:(CLLocation *_Nullable)location
                         beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
                 requestPreparer:(RadarTrackVerifiedRequestPreparer *)requestPreparer
                    revealRiskId:(NSString *_Nullable)revealRiskId
        useSecondaryVerifiedHost:(BOOL)useSecondaryVerifiedHost {
    RadarTraceSpan *trace = call.trace;
    NSString *publishableKey = [RadarSettings publishableKey];
    if (!publishableKey) {
        [self completeTrackVerified:RadarStatusErrorPublishableKey token:nil completionHandler:call.completionHandler];
        return;
    }

    [requestPreparer preparePayloadWithCompletionHandler:[trace tracingFraudPrepareHandler:^(RadarStatus prepareStatus, RadarPreparedFraudPayloadWrapper *_Nullable payload, NSError *_Nullable error) {
        if (prepareStatus != RadarStatusSuccess || !payload || error) {
            [self completeTrackVerified:(prepareStatus == RadarStatusSuccess ? RadarStatusErrorUnknown : prepareStatus)
                                  token:nil
                      completionHandler:call.completionHandler];
            return;
        }
        // Anonymous requests omit the install ID required by encrypted payloads.
        if ([RadarSettings anonymousTrackingEnabled]) {
            [self completeTrackVerified:RadarStatusErrorUnknown token:nil completionHandler:call.completionHandler];
            return;
        }

        RadarVerifiedTrackContext *context = [RadarVerifiedTrackContext new];
        context.preparedFraudPayload = payload;
        context.expectedCountryCode = self.expectedCountryCode;
        context.expectedStateCode = self.expectedStateCode;
        context.expectedAddress = self.expectedAddress;
        context.reason = call.reason;
        context.transactionId = call.transactionId;
        context.revealRiskId = revealRiskId;
        // An IP-only check never links to an earlier check.
        context.previousCheckId = (call.linkStepUp && location) ? [self matchingPreviousCheckIdWithReason:call.reason transactionId:call.transactionId] : nil;
        context.useSecondaryVerifiedHost = useSecondaryVerifiedHost;

        // Save the link for the user that sends the request. The app can change the user while the request is in flight.
        NSString *requestUserId = [RadarSettings userId];
        RadarTrackAPICompletionHandler trackCompletion =
            ^(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarEvent *> *_Nullable events, RadarUser *_Nullable user,
              NSArray<RadarGeofence *> *_Nullable nearbyGeofences, RadarConfig *_Nullable config, RadarVerifiedLocationToken *_Nullable token) {
                [self handleTrackVerifiedResponseForCall:call
                                                location:location
                                           requestUserId:requestUserId
                                                  status:status
                                                  config:config
                                                   token:token];
            };

        if (!location) {
            [[RadarAPIClient sharedInstance] trackIPWithStopped:RadarState.shared.stopped
                                                         foreground:call.foreground
                                                    verifiedContext:context
                                                          traceSpan:trace
                                                  completionHandler:trackCompletion];
            return;
        }

        [[RadarAPIClient sharedInstance] trackWithLocation:location
                                                   stopped:RadarState.shared.stopped
                                                foreground:call.foreground
                                                    source:RadarLocationSourceForegroundLocation
                                                  replayed:NO
                                                   beacons:beacons
                                            indoorLocation:nil
                                           verifiedContext:context
                                                 traceSpan:trace
                                         completionHandler:trackCompletion];
    }]];
}

- (void)handleTrackVerifiedResponseForCall:(RadarTrackVerifiedCall *)call
                                  location:(CLLocation *_Nullable)location
                             requestUserId:(NSString *_Nullable)requestUserId
                                    status:(RadarStatus)status
                                    config:(RadarConfig *_Nullable)config
                                     token:(RadarVerifiedLocationToken *_Nullable)token {
    if (status == RadarStatusSuccess && config != nil) {
        [RadarRevealRiskManager shared].revealRiskId = nil;
        [self.locationManager updateTrackingFromMeta:config.meta];
    }

    if (status == RadarStatusSuccess && call.linkStepUp) {
        [self updateStepUpLinkAfterCheckWithLocation:location token:token userId:requestUserId reason:call.reason transactionId:call.transactionId];
    }

    // Only a precise token is cached, so getVerifiedLocationToken and startTrackingVerified keep returning precise tokens.
    if (token && location) {
        [self cachePreciseToken:token beacons:call.rangeBeacons];
    }

    [self completeTrackVerified:status token:token completionHandler:call.completionHandler];
}

// Call this only after a successful check.
- (void)updateStepUpLinkAfterCheckWithLocation:(CLLocation *_Nullable)location
                                         token:(RadarVerifiedLocationToken *_Nullable)token
                                        userId:(NSString *_Nullable)userId
                                        reason:(NSString *)reason
                                 transactionId:(NSString *_Nullable)transactionId {
    if (location) {
        // A successful precise check ends the step-up attempt, also when the link did not match (the app started a new
        // attempt).
        self.stepUpLink = nil;
    } else if (token._id.length > 0 && token.requiredVerificationLevel == RadarVerificationLevelPrecise) {
        self.stepUpLink = [[RadarStepUpLink alloc] initWithPreviousCheckId:token._id userId:userId reason:reason transactionId:transactionId];
    }
}

- (void)cachePreciseToken:(RadarVerifiedLocationToken *)token beacons:(BOOL)beacons {
    self.lastToken = token;
    self.lastTokenSystemUptime = [NSProcessInfo processInfo].systemUptime;
    self.lastTokenBeacons = beacons;
}

- (void)intervalFired {
    [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:@"Token request interval fired"];
    
    [self callTrackVerifiedWithReason:@"interval"];
}

- (void)scheduleNextIntervalWithLastToken {
    NSTimeInterval minInterval = self.startedInterval;
    
    if (self.lastToken && self.lastToken.format != RadarResponseFormatId) {
        NSTimeInterval lastTokenElapsed = [NSProcessInfo processInfo].systemUptime - self.lastTokenSystemUptime;
        
        // if expiresIn - lastTokenElapsed is shorter than interval, override interval
        minInterval = MIN(self.lastToken.expiresIn - lastTokenElapsed, self.startedInterval);
        
        [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Calculated next interval | minInterval = %f; expiresIn = %f; lastTokenElapsed = %f, startedInterval = %f", minInterval, self.lastToken.expiresIn, lastTokenElapsed,  self.startedInterval]];
    }
    
    // re-request early to maximize the likelihood that a cached token is available
    NSTimeInterval interval = minInterval - 10;
    
    // min interval is 10 seconds
    if (interval < 10) {
        interval = 10;
    }
    
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(intervalFired) object:nil];
    
    if (!self.started) {
        return;
    }
    
    [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Requesting token again in %f seconds", interval]];
    
    [self performSelector:@selector(intervalFired) withObject:nil afterDelay:interval];
}

- (void)callTrackVerifiedWithReason:(NSString *)reason {
    if (!self.started) {
        return;
    }
    
    [self trackVerifiedWithBeacons:self.startedBeacons desiredAccuracy:RadarTrackingOptionsDesiredAccuracyHigh reason:reason transactionId:nil completionHandler:^(RadarStatus status, RadarVerifiedLocationToken *_Nullable token) {
        [self scheduleNextIntervalWithLastToken];
    }];
}

- (void)startTrackingVerifiedWithInterval:(NSTimeInterval)interval beacons:(BOOL)beacons {
    if (![RadarVerificationManager fraudSDKAvailable]) {
        [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:@"Skipping startTrackingVerified: RadarSDKFraud submodule not available"];
        return;
    }

    [self stopTrackingVerified];

    self.started = YES;
    self.startedInterval = interval;
    self.startedBeacons = beacons;
    
    [self updateMonitoringState];

    if ([self isLastTokenValid]) {
        [self scheduleNextIntervalWithLastToken];
    } else {
        [self callTrackVerifiedWithReason:@"start"];
    }
}

- (void)stopTrackingVerified {
    if (![RadarVerificationManager fraudSDKAvailable]) {
        [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:@"Skipping stopTrackingVerified: RadarSDKFraud submodule not available"];
        return;
    }
    
    self.started = NO;

    [self updateMonitoringState];

    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(intervalFired) object:nil];
}

- (void)getVerifiedLocationTokenWithBeacons:(BOOL)beacons desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy completionHandler:(RadarTrackVerifiedCompletionHandler)completionHandler {
    if ([self isLastTokenValid]) {
        [Radar flushLogs];
        
        return completionHandler(RadarStatusSuccess, self.lastToken);
    }
    
    [self trackVerifiedWithBeacons:beacons desiredAccuracy:desiredAccuracy reason:@"last_token_invalid" transactionId:nil completionHandler:completionHandler];
}

- (void)clearVerifiedLocationToken {
    self.lastToken = nil;
}

- (BOOL)isLastTokenValid {
    if (!self.lastToken) {
        return NO;
    }

    NSTimeInterval lastTokenElapsed = [NSProcessInfo processInfo].systemUptime - self.lastTokenSystemUptime;
    BOOL lastTokenValid =
        (lastTokenElapsed < self.lastToken.expiresIn) &&
        self.lastToken.passed;

    if (lastTokenValid) {
        [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Last token valid | lastToken.expiresIn = %f; lastTokenElapsed = %f; lastToken.passed = %d", self.lastToken.expiresIn, lastTokenElapsed, self.lastToken.passed]];
    } else {
        [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Last token invalid | lastToken.expiresIn = %f; lastTokenElapsed = %f; lastToken.passed = %d", self.lastToken.expiresIn, lastTokenElapsed, self.lastToken.passed]];
    }

    return lastTokenValid;
}

- (void)setExpectedJurisdictionWithCountryCode:(NSString *)countryCode stateCode:(NSString *)stateCode {
    if (RadarSettings.sdkConfiguration.useSwiftVerificationManager && swiftInstance) {
        [swiftInstance setExpectedJurisdictionWithCountryCode:countryCode stateCode:stateCode];
        return;
    }

    self.expectedCountryCode = countryCode;
    self.expectedStateCode = stateCode;
}

- (BOOL)isSharing {
    if (RadarSettings.sdkConfiguration.useSwiftVerificationManager && swiftInstance) {
        return [swiftInstance isSharing];
    }

    Class RadarSDKFraud = NSClassFromString(@"RadarSDKFraud");
    if (!RadarSDKFraud) {
        return NO;
    }
    if (![RadarSDKFraud respondsToSelector:@selector(sharedInstance)]) {
        return NO;
    }
    id sharedInstance = [RadarSDKFraud sharedInstance];
    SEL selector = @selector(isSharing);
    if (![sharedInstance respondsToSelector:selector]) {
        return NO;
    }
    NSMethodSignature *signature = [sharedInstance methodSignatureForSelector:selector];
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.selector = selector;
    invocation.target = sharedInstance;
    [invocation invoke];
    BOOL result = NO;
    [invocation getReturnValue:&result];
    return result;
}

- (void)clearSharing {
    if (RadarSettings.sdkConfiguration.useSwiftVerificationManager && swiftInstance) {
        [swiftInstance clearSharing];
        return;
    }

    Class RadarSDKFraud = NSClassFromString(@"RadarSDKFraud");
    if (!RadarSDKFraud) {
        return;
    }
    if (![RadarSDKFraud respondsToSelector:@selector(sharedInstance)]) {
        return;
    }
    id sharedInstance = [RadarSDKFraud sharedInstance];
    SEL selector = @selector(clearSharing);
    if (![sharedInstance respondsToSelector:selector]) {
        return;
    }
    NSMethodSignature *signature = [sharedInstance methodSignatureForSelector:selector];
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.selector = selector;
    invocation.target = sharedInstance;
    [invocation invoke];
}

- (void)updateMonitoringState {
    BOOL shouldMonitor = self.started || [RadarDelegateHolder sharedInstance].verifiedDelegate != nil;
    if (shouldMonitor) {
        [self startMonitoringIPChanges];
    } else {
        [self stopMonitoringIPChanges];
    }
}

- (void)startMonitoringIPChanges {
    if (!_monitor) {
        _monitor = nw_path_monitor_create();

        nw_path_monitor_set_queue(self.monitor, dispatch_get_main_queue());

        nw_path_monitor_set_update_handler(self.monitor, ^(nw_path_t path) {
            if (nw_path_get_status(path) != nw_path_status_satisfied) {
                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:@"Network disconnected"];
                return;
            }

            [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:@"Network connected"];

            NSString *ips = [self getIPs];
            BOOL changed = NO;
            BOOL ipsValid = ips && ![ips isEqualToString:@"error"];

            if (!self.lastIPs) {
                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"First time getting IPs | ips = %@", ips]];
                changed = NO;
            } else if (!ipsValid) {
                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"Error getting IPs | ips = %@", ips]];
                changed = YES;
            } else if (![ips isEqualToString:self.lastIPs]) {
                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:[NSString stringWithFormat:@"IPs changed | ips = %@; lastIPs = %@", ips, self.lastIPs]];
                changed = YES;
            } else {
                [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug message:@"IPs unchanged"];
            }
            self.lastIPs = ips;

            if (changed && ipsValid) {
                NSTimeInterval debounce = [RadarSettings initializeOptions].ipChangeDebounceInterval;
                NSTimeInterval now = [NSDate date].timeIntervalSinceReferenceDate;
                if (now - self.lastIPChangeDeliveredAt >= debounce) {
                    self.lastIPChangeDeliveredAt = now;
                    [[RadarDelegateHolder sharedInstance] didChangeIP];
                }
            }

            if (changed && self.started) {
                [self callTrackVerifiedWithReason:@"ip_change"];
            }
        });
        nw_path_monitor_start(_monitor);
    }
}

- (void)stopMonitoringIPChanges {
    if (self.monitor) {
        nw_path_monitor_cancel(self.monitor);
        self.monitor = nil;
    }
}

- (NSString *)getIPs {
    NSMutableArray<NSString *> *ips = [NSMutableArray new];
    struct ifaddrs *interfaces = NULL;
    struct ifaddrs *temp_addr = NULL;
    int success = 0;
    success = getifaddrs(&interfaces);
    if (success == 0) {
        temp_addr = interfaces;
        while(temp_addr != NULL) {
            if(temp_addr->ifa_addr != NULL && temp_addr->ifa_addr->sa_family == AF_INET) {
                NSString *ip = [NSString stringWithUTF8String:inet_ntoa(((struct sockaddr_in *)temp_addr->ifa_addr)->sin_addr)];
                [ips addObject:ip];
            }
            temp_addr = temp_addr->ifa_next;
        }
    }
    freeifaddrs(interfaces);
    return (ips.count > 0) ? [ips componentsJoinedByString:@","] : @"error";
}

@end
