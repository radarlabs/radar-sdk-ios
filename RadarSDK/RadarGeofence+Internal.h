//
//  RadarGeofence+Internal.h
//  RadarSDK
//
//  Copyright © 2019 Radar Labs, Inc. All rights reserved.
//

#import <Foundation/Foundation.h>

#if __has_include(<RadarSDK/RadarSDK-Swift.h>)
#import <RadarSDK/RadarSDK-Swift.h>
#elif __has_include("RadarSDK-Swift.h")
#import "RadarSDK-Swift.h"
#endif

@interface RadarGeofence ()

+ (NSArray<RadarGeofence *> *_Nullable)geofencesFromObject:(id _Nonnull)object;
- (instancetype _Nullable)initWithId:(NSString *_Nonnull)_id
                         description:(NSString *_Nonnull)description
                                 tag:(NSString *_Nullable)tag
                          externalId:(NSString *_Nullable)externalId
                            metadata:(NSDictionary *_Nullable)metadata
                      operatingHours:(RadarOperatingHours *_Nullable)operatingHours
                            geometry:(RadarGeofenceGeometry *_Nonnull)geometry
                      dwellThreshold:(NSNumber *_Nullable)dwellThreshold
               geofenceStopDetection:(NSNumber *_Nullable)geofenceStopDetection
                 activeIndoorModelId:(NSString *_Nullable)activeIndoorModelId;
- (instancetype _Nullable)initWithObject:(id _Nonnull)object;

@end
