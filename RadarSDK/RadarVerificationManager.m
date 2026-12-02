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


@interface RadarVerificationManager () <RadarVerificationManagerSwiftHost>

// Allows tests to inject a location manager per instance; nil uses the shared manager.
@property (nullable, nonatomic, strong) RadarLocationManager *trackVerifiedLocationManager;

// Allows tests to inject a fraud helper per instance; nil uses the installed fraud SDK.
@property (nonatomic, copy, nullable) RadarTrackVerifiedRequestPreparer * _Nonnull (^trackVerifiedPayloadFactory)(NSDictionary<NSString *, id> *options);

@property (nonatomic, retain) nw_path_monitor_t monitor;

// The IP-only check that asked for a precise check (step-up), with the values of that call. The next precise
// trackVerified call sends previousCheckId only if it has the same user ID, reason, and transaction ID. This is kept in
// memory only, so it does not survive an app restart.
@property (nonatomic, copy, nullable) NSString *stepUpPreviousCheckId;
@property (nonatomic, copy, nullable) NSString *stepUpUserId;
@property (nonatomic, copy, nullable) NSString *stepUpReason;
@property (nonatomic, copy, nullable) NSString *stepUpTransactionId;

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
    [self trackVerifiedWithBeacons:beacons
                   desiredAccuracy:desiredAccuracy
                            reason:reason
                     transactionId:transactionId
                 verificationLevel:RadarVerificationLevelPrecise
                        linkStepUp:NO
                 completionHandler:completionHandler];
}

- (void)clearStepUpLink {
    self.stepUpPreviousCheckId = nil;
    self.stepUpUserId = nil;
    self.stepUpReason = nil;
    self.stepUpTransactionId = nil;
}

// Two nil strings are equal.
static BOOL RadarStepUpValuesMatch(NSString *_Nullable a, NSString *_Nullable b) {
    return a == b || [a isEqualToString:b];
}

- (NSString *_Nullable)matchingPreviousCheckIdWithReason:(NSString *)reason transactionId:(NSString *_Nullable)transactionId {
    BOOL matches = RadarStepUpValuesMatch(self.stepUpUserId, [RadarSettings userId]) &&
                   RadarStepUpValuesMatch(self.stepUpReason, reason) &&
                   RadarStepUpValuesMatch(self.stepUpTransactionId, transactionId);
    return matches ? self.stepUpPreviousCheckId : nil;
}

// The same check that RadarLocationManager makes before it fails with RadarStatusErrorPermissions.
- (BOOL)canGetLocationWithoutPromptWithLocationManager:(RadarLocationManager *)locationManager {
    CLAuthorizationStatus authorizationStatus = [locationManager.permissionsHelper locationAuthorizationStatus];
    return authorizationStatus == kCLAuthorizationStatusAuthorizedWhenInUse || authorizationStatus == kCLAuthorizationStatusAuthorizedAlways;
}

- (void)trackVerifiedWithBeacons:(BOOL)beacons
                 desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy
                          reason:(NSString *)reason
                   transactionId:(NSString *)transactionId
               verificationLevel:(RadarVerificationLevel)verificationLevel
                      linkStepUp:(BOOL)linkStepUp
               completionHandler:(RadarTrackVerifiedCompletionHandler)completionHandler {
    if (!reason) {
        reason = @"manual";
    }
    
    BOOL lastTokenBeacons = beacons;
    
    // Capture foreground state on main thread before entering background thread context
    __block BOOL foreground = NO;
    if ([NSThread isMainThread]) {
        foreground = [RadarUtilsDeprecated foreground];
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            foreground = [RadarUtilsDeprecated foreground];
        });
    }
    
    // Every exit calls completionHandler on the main thread, so the wrapper ends the root on each of them. reason and
    // transactionId can come from the app, so they're never recorded.
    RadarTraceSpan *trace = [RadarTraceSpan startWithName:@"radar.track_verified"];
    [trace setVerifiedRequestedLevel:verificationLevel];
    if (verificationLevel == RadarVerificationLevelIp) {
        // An IP-level call can run an IP-only check, where desiredAccuracy and beacons have no effect. Its span
        // gets them only when a precise check runs.
        [trace recordAppContextWithForeground:foreground];
    } else {
        [trace recordTrackWithDesiredAccuracy:desiredAccuracy beacons:beacons foreground:foreground];
    }
    [trace setVerifiedFailover:NO];
    completionHandler = [trace endingTrackVerifiedHandler:completionHandler];

    void (^continueWithConfig)(RadarStatus, RadarConfig * _Nullable, BOOL) =
    ^(RadarStatus status, RadarConfig * _Nullable config, BOOL useSecondaryVerifiedHost) {
        if (status != RadarStatusSuccess || !config) {
            [RadarUtilsDeprecated runOnMainThread:^{
                if (status != RadarStatusSuccess) {
                    [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
                }

                if (completionHandler) {
                    completionHandler(status, nil);
                }
            }];

            return;
        }

        RadarLocationManager *locationManager =
            self.trackVerifiedLocationManager ?: [RadarLocationManager sharedInstance];

        // A nil location means an IP-only check: no beacons, no location request, and no permission prompt.
        void (^continueWithLocation)(RadarStatus, CLLocation *_Nullable, BOOL) =
        ^(RadarStatus status, CLLocation *_Nullable location, BOOL stopped) {
            if (status != RadarStatusSuccess) {
                [RadarUtilsDeprecated runOnMainThread:^{
                    [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
                    
                    if (completionHandler) {
                        completionHandler(status, nil);
                    }
                }];
                
                return;
            }
            
            Class RadarSDKFraud = NSClassFromString(@"RadarSDKFraud");
            if (!RadarSDKFraud && !self.trackVerifiedPayloadFactory) {
                [[RadarLogger sharedInstance]
                    logWithLevel:RadarLogLevelError
                         message:@"A compatible Radar Fraud SDK is required for verified requests."];
                [RadarUtilsDeprecated runOnMainThread:^{
                    [[RadarDelegateHolder sharedInstance] didFailWithStatus:RadarStatusErrorPlugin];
                    
                    if (completionHandler) {
                        completionHandler(RadarStatusErrorPlugin, nil);
                    }
                }];
                return;
            }

            NSMutableDictionary *options = [NSMutableDictionary dictionary];

            if (location) {
                options[@"location"] = location;
            }

            if (config.nonce) {
                options[@"nonce"] = config.nonce;
            }

            RadarTrackVerifiedRequestPreparer *requestPreparer =
                self.trackVerifiedPayloadFactory
                    ? self.trackVerifiedPayloadFactory(options)
                    : [[RadarTrackVerifiedRequestPreparer alloc] initWithOptions:options];

            NSString *revealRiskId = [RadarRevealRiskManager shared].revealRiskId;

            void (^callTrackAPI)(NSArray<RadarBeacon *> *_Nullable) = ^(NSArray<RadarBeacon *> *_Nullable beacons) {
                void (^failCollection)(RadarStatus) = ^(RadarStatus failureStatus) {
                    [RadarUtilsDeprecated runOnMainThread:^{
                        [[RadarDelegateHolder sharedInstance] didFailWithStatus:failureStatus];
                        if (completionHandler) {
                            completionHandler(failureStatus, nil);
                        }
                    }];
                };

                NSString *publishableKey = [RadarSettings publishableKey];
                if (!publishableKey) {
                    failCollection(RadarStatusErrorPublishableKey);
                    return;
                }
                [requestPreparer preparePayloadWithCompletionHandler:[trace tracingFraudPrepareHandler:^(RadarStatus status, RadarPreparedFraudPayloadWrapper *_Nullable payload, NSError *_Nullable error) {
                                                    if (status != RadarStatusSuccess || !payload || error) {
                                                        failCollection(status == RadarStatusSuccess ? RadarStatusErrorUnknown : status);
                                                        return;
                                                    }
                                                    // Anonymous requests omit the install ID required by encrypted payloads.
                                                    if ([RadarSettings anonymousTrackingEnabled]) {
                                                        failCollection(RadarStatusErrorUnknown);
                                                        return;
                                                    }

                                                    // Save the link for the user that sends the request. The app can change the
                                                    // user while the request is in flight.
                                                    NSString *requestUserId = [RadarSettings userId];
                                                    RadarTrackAPICompletionHandler trackCompletion =
                                                        ^(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarEvent *> *_Nullable events,
                                                          RadarUser *_Nullable user, NSArray<RadarGeofence *> *_Nullable nearbyGeofences,
                                                          RadarConfig *_Nullable config, RadarVerifiedLocationToken *_Nullable token) {
                                                                   if (status == RadarStatusSuccess && config != nil) {
                                                                       [RadarRevealRiskManager shared].revealRiskId = nil;
                                                                       [[RadarLocationManager sharedInstance] updateTrackingFromMeta:config.meta];
                                                                   }

                                                                   if (status == RadarStatusSuccess && linkStepUp) {
                                                                       if (location) {
                                                                           // A successful precise check ends the step-up attempt, also when
                                                                           // the link did not match (the app started a new attempt).
                                                                           [self clearStepUpLink];
                                                                       } else if (token._id.length > 0 &&
                                                                                  token.requiredVerificationLevel == RadarVerificationLevelPrecise) {
                                                                           self.stepUpPreviousCheckId = token._id;
                                                                           self.stepUpUserId = requestUserId;
                                                                           self.stepUpReason = reason;
                                                                           self.stepUpTransactionId = transactionId;
                                                                       }
                                                                   }

                                                                   // Only a precise token is cached, so getVerifiedLocationToken and
                                                                   // startTrackingVerified keep returning precise tokens.
                                                                   if (token && location) {
                                                                       self.lastToken = token;
                                                                       self.lastTokenSystemUptime = [NSProcessInfo processInfo].systemUptime;
                                                                       self.lastTokenBeacons = lastTokenBeacons;
                                                                   }

                                                                   [RadarUtilsDeprecated runOnMainThread:^{
                                                                       if (status != RadarStatusSuccess) {
                                                                           [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
                                                                       }

                                                                       if (completionHandler) {
                                                                           completionHandler(status, token);
                                                                       }
                                                                   }];
                                                    };

                                                    if (!location) {
                                                        [[RadarAPIClient sharedInstance] trackIPWithStopped:RadarState.shared.stopped
                                                                                                 foreground:foreground
                                                                                       preparedFraudPayload:payload
                                                                                        expectedCountryCode:self.expectedCountryCode
                                                                                          expectedStateCode:self.expectedStateCode
                                                                                            expectedAddress:self.expectedAddress
                                                                                                     reason:reason
                                                                                              transactionId:transactionId
                                                                                               revealRiskId:revealRiskId
                                                                                   useSecondaryVerifiedHost:useSecondaryVerifiedHost
                                                                                                  traceSpan:trace
                                                                                          completionHandler:trackCompletion];
                                                        return;
                                                    }

                                                    [[RadarAPIClient sharedInstance]
                                                               trackWithLocation:location
                                                                         stopped:RadarState.shared.stopped
                                                                      foreground:foreground
                                                                          source:RadarLocationSourceForegroundLocation
                                                                        replayed:NO
                                                                         beacons:beacons
                                                                  indoorLocation:nil
                                                                        verified:YES
                                                                    preparedFraudPayload:payload
                                                             expectedCountryCode:self.expectedCountryCode
                                                               expectedStateCode:self.expectedStateCode
                                                                 expectedAddress:self.expectedAddress
                                                                          reason:reason
                                                                   transactionId:transactionId
                                                                    revealRiskId:revealRiskId
                                                                 previousCheckId:linkStepUp ? [self matchingPreviousCheckIdWithReason:reason transactionId:transactionId] : nil
                                                        useSecondaryVerifiedHost:useSecondaryVerifiedHost
                                                                       traceSpan:trace
                                                               completionHandler:trackCompletion];
                                                }]];
            };

            void (^rangeBeaconsAndTrack)(void) = ^{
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

                        if (beaconUUIDs && beaconUUIDs.count) {
                            [RadarUtilsDeprecated runOnMainThread:^{
                                [[RadarOneShotBeaconManager shared]
                                 rangeBeaconUUIDs:beaconUUIDs
                                 completionHandler:[trace tracingBeaconHandler:^(RadarStatus status, NSArray<RadarBeacon *> *_Nullable beacons) {
                                    if (status != RadarStatusSuccess || !beacons) {
                                        callTrackAPI(nil);
                                        
                                        return;
                                    }
                                    
                                    callTrackAPI(beacons);
                                } mode:@"uuids"]];
                            }];
                        } else if (beacons && beacons.count) {
                            [RadarUtilsDeprecated runOnMainThread:^{
                                [[RadarOneShotBeaconManager shared]
                                 rangeBeacons:beacons
                                 completionHandler:[trace tracingBeaconHandler:^(RadarStatus status, NSArray<RadarBeacon *> *_Nullable beacons) {
                                    if (status != RadarStatusSuccess || !beacons) {
                                        callTrackAPI(nil);
                                        
                                        return;
                                    }
                                    
                                    callTrackAPI(beacons);
                                } mode:@"beacons"]];
                            }];
                        } else {
                            callTrackAPI(@[]);
                        }
                    }];
            };

            if (beacons && location) {
                [RadarUtilsDeprecated runOnMainThread:^{
                    NSArray<RadarBeacon *> *continuousBeacons = [[RadarContinuousBeaconManager shared] beaconsNear:location];
                    if (!continuousBeacons) {
                        [trace setBeaconSource:@"search"];
                        rangeBeaconsAndTrack();
                        return;
                    }

                    [trace setBeaconSource:@"continuous"];

                    [[RadarLogger sharedInstance] logWithLevel:RadarLogLevelDebug
                                                       message:[NSString stringWithFormat:@"Using continuously ranged beacons | beacons.count = %lu", (unsigned long)continuousBeacons.count]];

                    callTrackAPI(continuousBeacons);
                }];
            } else {
                callTrackAPI(nil);
            }
        };

        if (verificationLevel == RadarVerificationLevelIp && ![self canGetLocationWithoutPromptWithLocationManager:locationManager]) {
            // Each IP-only check starts a new step-up attempt.
            if (linkStepUp) {
                [self clearStepUpLink];
            }
            [trace setVerifiedLevel:RadarVerificationLevelIp];
            continueWithLocation(RadarStatusSuccess, nil, NO);
            return;
        }

        [trace setVerifiedLevel:RadarVerificationLevelPrecise];
        if (verificationLevel == RadarVerificationLevelIp) {
            [trace recordLocationRequestWithDesiredAccuracy:desiredAccuracy beacons:beacons];
        }

        [locationManager getLocationWithDesiredAccuracy:desiredAccuracy
                                      completionHandler:[trace tracingLocationHandler:^(RadarStatus status, CLLocation *_Nullable location, BOOL stopped) {
            // A precise check never falls back to IP, so a success without a location is a location error.
            if (status == RadarStatusSuccess && !location) {
                continueWithLocation(RadarStatusErrorLocation, nil, stopped);
                return;
            }
            continueWithLocation(status, location, stopped);
        }]];
    };

    [[RadarAPIClient sharedInstance]
     getConfigForUsage:@"verify"
     verified:YES
     useSecondaryVerifiedHost:NO
     traceSpan:trace
     completionHandler:^(RadarStatus status, RadarConfig * _Nullable config) {
        BOOL primaryRadarResponse = (config && config.meta);
        if (primaryRadarResponse) {
            continueWithConfig(status, config, NO);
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
         completionHandler:^(RadarStatus status2, RadarConfig * _Nullable config2) {
            continueWithConfig(status2, config2, YES);
        }];
    }];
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
    Class RadarSDKFraud = NSClassFromString(@"RadarSDKFraud");
    if (!RadarSDKFraud) {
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
    Class RadarSDKFraud = NSClassFromString(@"RadarSDKFraud");
    if (!RadarSDKFraud) {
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
