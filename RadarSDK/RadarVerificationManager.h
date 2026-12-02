//
//  RadarVerificationManager.h
//  RadarSDK
//
//  Created by Nick Patrick on 1/3/23.
//  Copyright © 2023 Radar Labs, Inc. All rights reserved.
//

#import "Radar.h"
@import Network;

// Defined in Swift (RadarVerificationLevel.swift). Declared here so this header does not need RadarSDK-Swift.h.
typedef NS_ENUM(NSInteger, RadarVerificationLevel);

NS_ASSUME_NONNULL_BEGIN

@interface RadarVerificationManager : NSObject

@property (assign, nonatomic) BOOL started;
@property (copy, nonatomic, nullable) NSString *expectedAddress;

+ (instancetype)sharedInstance;
- (void)trackVerifiedWithCompletionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;
- (void)trackVerifiedWithBeacons:(BOOL)beacons desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy reason:(NSString *_Nullable)reason transactionId:(NSString *_Nullable)transactionId completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;

// verificationLevel RadarVerificationLevelIp runs an IP-only check when the app has no location permission. Any other
// value runs a precise check. linkStepUp is YES only for the public trackVerified calls: they keep the step-up link
// from an IP-only check to the next precise check. startTrackingVerified and getVerifiedLocationToken pass NO.
- (void)trackVerifiedWithBeacons:(BOOL)beacons
                 desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy
                          reason:(NSString *_Nullable)reason
                   transactionId:(NSString *_Nullable)transactionId
               verificationLevel:(RadarVerificationLevel)verificationLevel
                      linkStepUp:(BOOL)linkStepUp
               completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;
- (void)startTrackingVerifiedWithInterval:(NSTimeInterval)interval beacons:(BOOL)beacons;
- (void)stopTrackingVerified;
- (void)updateMonitoringState;
- (void)getVerifiedLocationTokenWithBeacons:(BOOL)beacons desiredAccuracy:(RadarTrackingOptionsDesiredAccuracy)desiredAccuracy completionHandler:(RadarTrackVerifiedCompletionHandler _Nullable)completionHandler;
- (void)clearVerifiedLocationToken;
- (void)setExpectedJurisdictionWithCountryCode:(NSString *)countryCode stateCode:(NSString *)stateCode;
- (BOOL)isSharing;
- (void)clearSharing;

@end

// duplicate interface, with swift implementations
@interface RadarVerificationManagerSwift : RadarVerificationManager
@end

NS_ASSUME_NONNULL_END
