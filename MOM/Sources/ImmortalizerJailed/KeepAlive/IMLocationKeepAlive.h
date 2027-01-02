//
//  IMLocationKeepAlive.h
//  ImmortalizerJailed
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface IMLocationKeepAlive : NSObject
@property (nonatomic, readonly) BOOL running;

/// Requests When-In-Use authorization first, then upgrades to Always when the
/// app declares NSLocationAlwaysAndWhenInUseUsageDescription.
+ (void)requestPermission;
+ (BOOL)isAuthorized;
+ (BOOL)isDenied;

- (BOOL)start;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
