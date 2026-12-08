//
//  RadarVerificationManager.h
//  RadarSDK
//
//  Created by Nick Patrick on 1/3/23.
//  Copyright © 2023 Radar Labs, Inc. All rights reserved.
//

#import "Radar.h"
@import Network;

// Defined in Swift (RadarTrackVerifiedOptions.swift). Declared here so this header does not need RadarSDK-Swift.h.
@class RadarTrackVerifiedOptions;

NS_ASSUME_NONNULL_BEGIN

@interface RadarVerificationManager : NSObject

@property (assign, nonatomic) BOOL started;
@property (copy, nonatomic, nullable) NSString *expectedAddress;

+ (instancetype)sharedInstance;
- (void)trackVerifiedWithCompletionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;
- (void)trackVerifiedWithBeacons:(BOOL)beacons desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy reason:(NSString *_Nullable)reason transactionId:(NSString *_Nullable)transactionId completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;

// options.verificationLevel RadarVerificationLevelIp runs an IP-only check when the app has no location permission. Any
// other value runs a precise check. linkStepUp is YES only for the public trackVerified calls: they keep the step-up link
// from an IP-only check to the next precise check. startTrackingVerified and getVerifiedLocationToken pass NO.
- (void)trackVerifiedWithOptions:(RadarTrackVerifiedOptions *)options
                      linkStepUp:(BOOL)linkStepUp
               completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;
- (void)startTrackingVerifiedWithInterval:(NSTimeInterval)interval beacons:(BOOL)beacons;
- (void)stopTrackingVerified;
- (void)updateMonitoringState;
- (void)getVerifiedLocationTokenWithBeacons:(BOOL)beacons desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;
- (void)clearVerifiedLocationToken;
- (void)setExpectedJurisdictionWithCountryCode:(NSString *_Nullable)countryCode stateCode:(NSString *_Nullable)stateCode;
- (BOOL)isSharing;
- (void)clearSharing;

@end

@protocol RadarVerificationManagerSwiftHost;

// Implemented in RadarVerificationManager.swift. It's internal, so it isn't in RadarSDK-Swift.h.
@interface RadarVerificationManagerSwift : NSObject

+ (instancetype)sharedInstance;
+ (void)trackVerifiedWithHost:(id<RadarVerificationManagerSwiftHost>)host
                      options:(RadarTrackVerifiedOptions *)options
                   linkStepUp:(BOOL)linkStepUp
            completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;
- (void)setExpectedJurisdictionWithCountryCode:(NSString *_Nullable)countryCode stateCode:(NSString *_Nullable)stateCode;
- (BOOL)isSharing;
- (void)clearSharing;

@end

NS_ASSUME_NONNULL_END
