#import "RadarSwiftBridge.h"

// What the Swift `RadarAPIClient` needs from Objective-C classes whose headers Swift can't see. Installed when the
// framework loads, like `RadarModelFactoryProtocol`, because the client sends requests before `Radar.initialize`.
// Matches `RadarAPIClientObjCProtocol` in `RadarSwiftBridge.swift`.
@protocol RadarAPIClientObjCProtocol
- (NSArray<RadarGeofence *> * _Nullable)geofencesFromObject:(id _Nullable)object;
- (NSArray<RadarPlace *> * _Nullable)placesFromObject:(id _Nullable)object;
- (NSArray<RadarBeacon *> * _Nullable)beaconsFromObject:(id _Nullable)object;
- (NSString * _Nullable)deviceId;
- (NSString * _Nonnull)deviceOS;
- (float)batteryLevel;
- (void)flushLogs;
- (void)restartPreviousTrackingOptions;
- (void)delegateDidReceiveEvents:(NSArray<RadarEvent *> * _Nonnull)events user:(RadarUser * _Nullable)user;
- (void)delegateDidFailWithStatus:(RadarStatus)status;
- (void)delegateDidUpdateToken:(RadarVerifiedLocationToken * _Nullable)token;
- (void)delegateDidUpdateLocation:(CLLocation * _Nonnull)location user:(RadarUser * _Nonnull)user;
@end

@interface RadarSwiftBridge () <RadarAPIClientObjCProtocol>
@end

@interface RadarSwift ()
@property (nonatomic, class, strong) id <RadarAPIClientObjCProtocol> _Nullable apiClientObjC;
@end
