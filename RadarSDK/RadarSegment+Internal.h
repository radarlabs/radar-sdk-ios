//
//  RadarSegment+Internal.h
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

@interface RadarSegment ()

- (nonnull instancetype)initWithDescription:(nonnull NSString *)description externalId:(nonnull NSString *)externalId;

- (nullable instancetype)initWithObject:(nullable id)object;

@end
