//
//  IMLocationKeepAlive.m
//  ImmortalizerJailed
//
//  Opt-in fallback for apps that declare the location background mode.
//

#import "IMStrings.h"
#import "IMLocationKeepAlive.h"
#import "IMState.h"
#import "IMKeepAlive.h"
#import "IMLog.h"
#import <CoreLocation/CoreLocation.h>

@interface IMLocationPermissionProxy : NSObject <CLLocationManagerDelegate>
@property (nonatomic, assign) BOOL wantsAlwaysUpgrade;
@end

@implementation IMLocationPermissionProxy

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    CLAuthorizationStatus status = manager.authorizationStatus;
    if (status == kCLAuthorizationStatusNotDetermined) return;
    IMState *state = IMState.shared;
    if (status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted) {
        self.wantsAlwaysUpgrade = NO;
        state.lastError = IMLocalized(@"Location permission denied.");
        IMLog(@"location permission denied (status %ld)", (long)status);
        [state notifyChanged];
        return;
    }
    if (status == kCLAuthorizationStatusAuthorizedWhenInUse && self.wantsAlwaysUpgrade) {
        self.wantsAlwaysUpgrade = NO;
        id always = [NSBundle.mainBundle objectForInfoDictionaryKey:@"NSLocationAlwaysAndWhenInUseUsageDescription"];
        if ([always isKindOfClass:NSString.class] && [always length]) {
            IMLog(@"location permission: requesting Always upgrade");
            [manager requestAlwaysAuthorization];
            [state notifyChanged];
            return;
        }
    }
    self.wantsAlwaysUpgrade = NO;
    state.lastError = nil;
    IMLog(@"location permission granted (status %ld)", (long)status);
    [state notifyChanged];
}

@end

static CLLocationManager *IMLocationPermissionManager(void) {
    static CLLocationManager *manager = nil;
    static IMLocationPermissionProxy *proxy = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        proxy = [[IMLocationPermissionProxy alloc] init];
        manager = [[CLLocationManager alloc] init];
        manager.delegate = proxy;
    });
    return manager;
}

@interface IMLocationKeepAlive () <CLLocationManagerDelegate>
@property (nonatomic, strong, nullable) CLLocationManager *manager;
@property (nonatomic, assign) BOOL shouldRun;
@end

@implementation IMLocationKeepAlive

+ (void)requestPermission {
    if (!IMState.shared.locationUsageDeclared) return;
    CLLocationManager *manager = IMLocationPermissionManager();
    CLAuthorizationStatus status = manager.authorizationStatus;
    id always = [NSBundle.mainBundle objectForInfoDictionaryKey:@"NSLocationAlwaysAndWhenInUseUsageDescription"];
    BOOL hasAlwaysDescription = [always isKindOfClass:NSString.class] && [always length] > 0;
    if (status == kCLAuthorizationStatusNotDetermined) {
        // Standard iOS flow: ask When-In-Use first; the delegate upgrades to Always once granted.
        ((IMLocationPermissionProxy *)manager.delegate).wantsAlwaysUpgrade = hasAlwaysDescription;
        IMLog(@"location permission: requesting When-In-Use");
        [manager requestWhenInUseAuthorization];
    } else if (status == kCLAuthorizationStatusAuthorizedWhenInUse && hasAlwaysDescription) {
        IMLog(@"location permission: requesting Always upgrade");
        [manager requestAlwaysAuthorization];
    }
}

+ (BOOL)isAuthorized {
    CLAuthorizationStatus status = IMLocationPermissionManager().authorizationStatus;
    return status == kCLAuthorizationStatusAuthorizedAlways || status == kCLAuthorizationStatusAuthorizedWhenInUse;
}

+ (BOOL)isDenied {
    CLAuthorizationStatus status = IMLocationPermissionManager().authorizationStatus;
    return status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted;
}

- (BOOL)running {
    return self.shouldRun;
}

- (BOOL)start {
    if (!NSThread.isMainThread) {
        __block BOOL result = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            result = [self start];
        });
        return result;
    }

    IMState *state = IMState.shared;
    if (!state.hasLocationMode) {
        state.lastError = IMLocalized(@"Location keepalive needs UIBackgroundModes = location.");
        IMLog(@"location keepalive unavailable: no location mode");
        return NO;
    }
    if (!state.locationUsageDeclared) {
        state.lastError = IMLocalized(@"Location keepalive needs a location usage description in Info.plist.");
        IMLog(@"location keepalive unavailable: no usage description");
        return NO;
    }

    if (!self.manager) {
        CLLocationManager *manager = [[CLLocationManager alloc] init];
        manager.delegate = self;
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers;
        // distanceFilter = None keeps stationary updates flowing; with a 1500m filter
        // Core Location can go quiet while the device stays still and the app gets suspended.
        manager.distanceFilter = kCLDistanceFilterNone;
        manager.activityType = CLActivityTypeOther;
        manager.pausesLocationUpdatesAutomatically = NO;
        if (@available(iOS 11.0, *)) {
            manager.showsBackgroundLocationIndicator = YES;
        }
        if ([manager respondsToSelector:@selector(setAllowsBackgroundLocationUpdates:)]) {
            @try {
                manager.allowsBackgroundLocationUpdates = YES;
            } @catch (NSException *exception) {
                IMLog(@"location background updates unavailable: %@", exception.reason);
            }
        }
        self.manager = manager;
    }

    self.shouldRun = YES;
    CLAuthorizationStatus status = self.manager.authorizationStatus;
    if (status == kCLAuthorizationStatusNotDetermined) {
        self.shouldRun = NO;
        state.lastError = IMLocalized(@"Grant location permission in the foreground before using location keepalive.");
        return NO;
    }
    if (status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted) {
        self.shouldRun = NO;
        state.lastError = IMLocalized(@"Location permission denied.");
        IMLog(@"location permission denied");
        return NO;
    }

    [self.manager startUpdatingLocation];
    state.locationRunning = YES;
    state.lastError = nil;
    IMLog(@"location keepalive started (status %ld)", (long)status);
    [state notifyChanged];
    return YES;
}

- (void)stop {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self stop];
        });
        return;
    }

    self.shouldRun = NO;
    [self.manager stopUpdatingLocation];
    [IMState shared].locationRunning = NO;
    IMLog(@"location keepalive stopped");
}

#pragma mark - CLLocationManagerDelegate

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    CLAuthorizationStatus status = manager.authorizationStatus;
    IMLog(@"location authorization changed: %ld", (long)status);
    IMState *state = IMState.shared;
    if (status == kCLAuthorizationStatusAuthorizedAlways ||
        status == kCLAuthorizationStatusAuthorizedWhenInUse) {
        state.lastError = nil;
        if (self.shouldRun) {
            [manager startUpdatingLocation];
            state.locationRunning = YES;
        }
        [state notifyChanged];
    } else if (status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted) {
        BOOL wasRunning = self.shouldRun;
        self.shouldRun = NO;
        [manager stopUpdatingLocation];
        state.locationRunning = NO;
        state.lastError = IMLocalized(@"Location permission denied.");
        [state notifyChanged];
        if (wasRunning) {
            [[IMKeepAlive shared] strategyFailed:IMStrategyLocation message:IMLocalized(@"Location permission denied.")];
        }
    }
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    IMLog(@"location error: %@", error.localizedDescription);
    if (error.code == kCLErrorDenied) {
        BOOL wasRunning = self.shouldRun;
        [self stop];
        [IMState shared].lastError = IMLocalized(@"Location permission denied.");
        [[IMState shared] notifyChanged];
        if (wasRunning) {
            [IMKeepAlive.shared strategyFailed:IMStrategyLocation message:IMLocalized(@"Location services are unavailable.")];
        }
    }
}

@end
