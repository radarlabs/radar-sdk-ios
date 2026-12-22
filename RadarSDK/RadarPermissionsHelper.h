//
//  RadarPermissionsHelper.h
//  RadarSDK
//
//  Copyright © 2019 Radar Labs, Inc. All rights reserved.
//

#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Matches swift protocol
NS_SWIFT_NAME(RadarObjCPermissionsHelping)
NS_SWIFT_SENDABLE
@protocol RadarPermissionsHelping <NSObject>

- (CLAuthorizationStatus)locationAuthorizationStatus;
// Asks Core Location every time, unlike locationAuthorizationStatus, which can return the cached status.
- (CLAuthorizationStatus)currentLocationAuthorizationStatus;
- (CLAccuracyAuthorization)locationAccuracyAuthorization;
- (BOOL)isRangingAvailable;
@property (nonatomic, readonly, nullable) NSNumber *bluetoothAuthorization;

@end

// Implemented in Swift as RadarPermissionsHelperSwift, which isn't in RadarSDK-Swift.h because it's internal.
@interface RadarPermissionsHelper : NSObject <RadarPermissionsHelping>
+ (nullable NSString *)bluetoothAuthorizationQueryValue:(nullable NSNumber *)authorization;
@end

NS_ASSUME_NONNULL_END
