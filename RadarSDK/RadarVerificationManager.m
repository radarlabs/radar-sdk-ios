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
#import "RadarNearbyBeaconSearch+Internal.h"
#import "RadarDelegateHolder.h"
#import "RadarLocationManager.h"
#import "RadarLogger.h"
#import "RadarSettings.h"
#import "RadarState.h"
#import "RadarUtils.h"
#import "RadarTrackVerifiedRequestPreparer.h"
#import "RadarVerifiedTrackContext+Internal.h"

#include <ifaddrs.h>
#include <arpa/inet.h>

#if __has_include(<RadarSDK/RadarSDK-Swift.h>)
#import <RadarSDK/RadarSDK-Swift.h>
#elif __has_include("RadarSDK-Swift.h")
#import "RadarSDK-Swift.h"
#endif

// Defined in RadarVerificationManager+TrackVerified.swift. Only the Swift code uses its members.
@class RadarStepUpLink;

// Must match the protocol of the same name in RadarVerificationManager.swift.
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

// State and Objective-C calls that trackVerified uses. See RadarVerificationManager+TrackVerified.swift.
@property (copy, nonatomic, readonly, nullable) NSString *expectedAddress;
@property (strong, nonatomic, nullable) RadarStepUpLink *stepUpLink;
@property (nonatomic, copy, readonly, nullable) RadarTrackVerifiedRequestPreparer * _Nonnull (^requestPreparerFactory)(NSDictionary<NSString *, id> *options);
- (BOOL)readForegroundOnMainThread;
- (void)didFailWithStatus:(RadarStatus)status;
- (BOOL)canGetLocationWithoutPrompt;
- (void)getLocationWithDesiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy
                     completionHandler:(void (^)(RadarStatus status, CLLocation *_Nullable location, BOOL stopped))completionHandler;
- (void)updateTrackingFromMeta:(RadarMeta *_Nullable)meta;
- (void)getVerifiedConfigWithSecondaryHost:(BOOL)useSecondaryVerifiedHost
                            appAttestKeyId:(NSString *_Nullable)appAttestKeyId
                                 traceSpan:(RadarTraceSpan *)traceSpan
                         completionHandler:(void (^)(RadarStatus status, RadarConfig *_Nullable config))completionHandler;
- (void)searchBeaconsNear:(CLLocation *)location
                traceSpan:(RadarTraceSpan *)traceSpan
        completionHandler:(void (^)(RadarStatus status, NSArray<RadarBeacon *> *_Nullable beacons,
                                    NSArray<NSString *> *_Nullable beaconUUIDs))completionHandler;
- (void)sendVerifiedTrackWithLocation:(CLLocation *_Nullable)location
                              beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
                           foreground:(BOOL)foreground
                      verifiedContext:(RadarVerifiedTrackContext *)verifiedContext
                            traceSpan:(RadarTraceSpan *)traceSpan
                    completionHandler:(void (^)(RadarStatus status, RadarConfig *_Nullable config,
                                                RadarVerifiedLocationToken *_Nullable token))completionHandler;

@end

@interface RadarVerificationManager () <RadarVerificationManagerSwiftHost>

// Allows tests to inject a location manager per instance; nil uses the shared manager.
@property (nullable, nonatomic, strong) RadarLocationManager *trackVerifiedLocationManager;

// Allows tests to inject a fraud helper per instance; nil uses the installed fraud SDK.
@property (nonatomic, copy, nullable) RadarTrackVerifiedRequestPreparer * _Nonnull (^requestPreparerFactory)(NSDictionary<NSString *, id> *options);

@property (nonatomic, retain) nw_path_monitor_t monitor;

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
@synthesize stepUpLink;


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

// Implemented in RadarVerificationManager+TrackVerified.swift.
- (void)trackVerifiedWithOptions:(RadarTrackVerifiedOptions *)options
                      linkStepUp:(BOOL)linkStepUp
               completionHandler:(RadarTrackVerifiedCompletionHandler)completionHandler {
    [RadarVerificationManagerSwift trackVerifiedWithHost:self options:options linkStepUp:linkStepUp completionHandler:completionHandler];
}

+ (BOOL)fraudSDKAvailable {
    return NSClassFromString(@"RadarSDKFraud") != nil;
}

#pragma mark - RadarVerificationManagerSwiftHost

- (RadarLocationManager *)locationManager {
    return self.trackVerifiedLocationManager ?: [RadarLocationManager sharedInstance];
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

- (void)didFailWithStatus:(RadarStatus)status {
    [[RadarDelegateHolder sharedInstance] didFailWithStatus:status];
}

- (BOOL)canGetLocationWithoutPrompt {
    CLAuthorizationStatus authorizationStatus = [self.locationManager.permissionsHelper locationAuthorizationStatus];
    return authorizationStatus == kCLAuthorizationStatusAuthorizedWhenInUse || authorizationStatus == kCLAuthorizationStatusAuthorizedAlways;
}

- (void)getLocationWithDesiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy
                     completionHandler:(void (^)(RadarStatus, CLLocation *_Nullable, BOOL))completionHandler {
    [self.locationManager getLocationWithDesiredAccuracy:desiredAccuracy completionHandler:completionHandler];
}

- (void)updateTrackingFromMeta:(RadarMeta *_Nullable)meta {
    [self.locationManager updateTrackingFromMeta:meta];
}

- (void)getVerifiedConfigWithSecondaryHost:(BOOL)useSecondaryVerifiedHost
                            appAttestKeyId:(NSString *_Nullable)appAttestKeyId
                                 traceSpan:(RadarTraceSpan *)traceSpan
                         completionHandler:(void (^)(RadarStatus, RadarConfig *_Nullable))completionHandler {
    [[RadarAPIClient sharedInstance] getConfigForUsage:@"verify"
                                              verified:YES
                              useSecondaryVerifiedHost:useSecondaryVerifiedHost
                                        appAttestKeyId:appAttestKeyId
                                             traceSpan:traceSpan
                                     completionHandler:completionHandler];
}

- (void)searchBeaconsNear:(CLLocation *)location
                traceSpan:(RadarTraceSpan *)traceSpan
        completionHandler:(void (^)(RadarStatus, NSArray<RadarBeacon *> *_Nullable, NSArray<NSString *> *_Nullable))completionHandler {
    [[RadarAPIClient sharedInstance] searchBeaconsNear:location
                                                radius:RadarNearbyBeaconSearch.radius
                                                 limit:RadarNearbyBeaconSearch.limit
                                             traceSpan:traceSpan
                                     completionHandler:^(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarBeacon *> *_Nullable beacons,
                                                         NSArray<NSString *> *_Nullable beaconUUIDs) {
                                         completionHandler(status, beacons, beaconUUIDs);
                                     }];
}

- (void)sendVerifiedTrackWithLocation:(CLLocation *_Nullable)location
                              beacons:(NSArray<RadarBeacon *> *_Nullable)beacons
                           foreground:(BOOL)foreground
                      verifiedContext:(RadarVerifiedTrackContext *)verifiedContext
                            traceSpan:(RadarTraceSpan *)traceSpan
                    completionHandler:(void (^)(RadarStatus, RadarConfig *_Nullable, RadarVerifiedLocationToken *_Nullable))completionHandler {
    RadarTrackAPICompletionHandler trackCompletion =
        ^(RadarStatus status, NSDictionary *_Nullable res, NSArray<RadarEvent *> *_Nullable events, RadarUser *_Nullable user,
          NSArray<RadarGeofence *> *_Nullable nearbyGeofences, RadarConfig *_Nullable config, RadarVerifiedLocationToken *_Nullable token) {
            completionHandler(status, config, token);
        };

    if (!location) {
        [[RadarAPIClient sharedInstance] trackIPWithStopped:RadarState.shared.stopped
                                                 foreground:foreground
                                            verifiedContext:verifiedContext
                                                  traceSpan:traceSpan
                                          completionHandler:trackCompletion];
        return;
    }

    [[RadarAPIClient sharedInstance] trackWithLocation:location
                                               stopped:RadarState.shared.stopped
                                            foreground:foreground
                                                source:RadarLocationSourceForegroundLocation
                                              replayed:NO
                                               beacons:beacons
                                        indoorLocation:nil
                                       verifiedContext:verifiedContext
                                             traceSpan:traceSpan
                                     completionHandler:trackCompletion];
}

#pragma mark - Tracking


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
