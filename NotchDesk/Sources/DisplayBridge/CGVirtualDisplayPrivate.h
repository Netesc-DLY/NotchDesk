#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

// 针对 macOS 15 arm64 运行时的窄声明。仅用于 .m 的静态类型检查。
// 通过 NSClassFromString 取得 Class，避免在加载程序时绑定私有类符号。
@class CGVirtualDisplay;
typedef void (^NDTerminationBlock)(id, CGVirtualDisplay *);

@interface CGVirtualDisplayDescriptor : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) uint32_t vendorID, productID, serialNum, serialNumber;
@property (nonatomic) uint32_t maxPixelsWide, maxPixelsHigh;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) dispatch_queue_t dispatchQueue;
@property (nonatomic, copy) NDTerminationBlock terminationHandler;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)rate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic) uint32_t hiDPI;
@property (nonatomic, copy) NSArray<CGVirtualDisplayMode *> *modes;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end
