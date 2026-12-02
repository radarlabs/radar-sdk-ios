//
//  RadarVerifiedTrackContext.h
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

#import <Foundation/Foundation.h>

@class RadarPreparedFraudPayloadWrapper;

NS_ASSUME_NONNULL_BEGIN

// The verified fields of a track request. RadarAPIClient sends a verified track when it gets a context, and a track
// that is not verified when the context is nil.
@interface RadarVerifiedTrackContext : NSObject

@property (nonatomic, strong, nullable) RadarPreparedFraudPayloadWrapper *preparedFraudPayload;
@property (nonatomic, copy, nullable) NSString *expectedCountryCode;
@property (nonatomic, copy, nullable) NSString *expectedStateCode;
@property (nonatomic, copy, nullable) NSString *expectedAddress;
@property (nonatomic, copy, nullable) NSString *reason;
@property (nonatomic, copy, nullable) NSString *transactionId;
@property (nonatomic, copy, nullable) NSString *revealRiskId;
// The _id of the IP-only check that asked for this precise check (step-up).
@property (nonatomic, copy, nullable) NSString *previousCheckId;
@property (nonatomic, assign) BOOL useSecondaryVerifiedHost;

@end

NS_ASSUME_NONNULL_END
