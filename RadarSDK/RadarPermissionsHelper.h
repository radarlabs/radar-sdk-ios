//
//  RadarPermissionsHelper.h
//  RadarSDK
//
//  Copyright © 2019 Radar Labs, Inc. All rights reserved.
//

#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RadarPermissionsHelper : NSObject

- (CLAuthorizationStatus)locationAuthorizationStatus;
// Asks Core Location every time, unlike locationAuthorizationStatus, which can return the cached status.
- (CLAuthorizationStatus)currentLocationAuthorizationStatus;
- (CLAccuracyAuthorization)locationAccuracyAuthorization;

@end

NS_ASSUME_NONNULL_END
