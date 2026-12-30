//
//  RadarPlace+Internal.h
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

@interface RadarPlace ()

+ (NSArray<RadarPlace *> *_Nullable)placesFromObject:(id _Nonnull)object;
- (instancetype _Nullable)initWithId:(NSString *_Nonnull)_id
                                name:(NSString *_Nonnull)name
                          categories:(NSArray<NSString *> *_Nullable)categories
                               chain:(RadarChain *_Nullable)chain
                            location:(RadarCoordinate *_Nonnull)location
                               group:(NSString *_Nonnull)group
                            metadata:(NSDictionary *_Nullable)metadata
                             address:(RadarAddress *_Nullable)address;
- (instancetype _Nullable)initWithObject:(id _Nonnull)object;

@end
