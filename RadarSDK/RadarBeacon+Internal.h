//
//  RadarBeacon+Internal.h
//  RadarSDK
//
//  Copyright © 2020 Radar Labs, Inc. All rights reserved.
//

#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>

#if __has_include(<RadarSDK/RadarSDK-Swift.h>)
#import <RadarSDK/RadarSDK-Swift.h>
#elif __has_include("RadarSDK-Swift.h")
#import "RadarSDK-Swift.h"
#endif

@interface RadarBeacon ()

+ (NSArray<RadarBeacon *> *_Nullable)beaconsFromObject:(id _Nonnull)object;

- (instancetype _Nullable)initWithObject:(id _Nonnull)object;

- (instancetype _Nullable)initWithUUID:(NSString *_Nonnull)uuid major:(NSString *_Nonnull)major minor:(NSString *_Nonnull)minor rssi:(NSInteger)rssi;

+ (RadarBeacon *_Nonnull)fromCLBeaconRegion:(CLBeaconRegion *_Nonnull)region;

+ (RadarBeacon *_Nonnull)fromCLBeacon:(CLBeacon *_Nonnull)beacon;

- (void)setRssi:(NSInteger)rssi;

@end
