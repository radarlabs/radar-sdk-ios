//
//  RadarTrackQueue+Internal.h
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

#import <Foundation/Foundation.h>

#import "RadarAPIHelper.h"

NS_ASSUME_NONNULL_BEGIN

// Internal Swift types are absent from the generated Objective-C header.
@interface RadarTrackQueue : NSObject

// Calls work on the main queue when the previous track is done and its cooldown has passed. work must call done
// exactly once, when its request finishes. trace comes back with the time spent in this queue added to its queue time.
- (void)enqueueWithTrace:(id<RadarAPIRequestTrace> _Nullable)trace
                    work:(void (^)(id<RadarAPIRequestTrace> _Nullable trace, dispatch_block_t done))work;

@end

NS_ASSUME_NONNULL_END
