#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Swift 只持有此对象。invalidate 同步放弃对私有显示对象的最后一个长期引用。
@interface NDVirtualScreen : NSObject
@property (class, nonatomic, readonly, getter=isAvailable) BOOL available;
@property (nonatomic, readonly) CGDirectDisplayID identifier;
@property (nonatomic, copy, nullable) void (^onDisconnect)(void);

- (nullable instancetype)initWithPoints:(CGSize)points
                               pixels:(CGSize)pixels
                          millimeters:(CGSize)millimeters
                                   hz:(uint32_t)hz
                                error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(init(points:pixels:millimeters:hz:));
- (void)invalidate;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// 守护进程只能向启动它的同一份可执行文件发送退出信号。
FOUNDATION_EXPORT BOOL NDIsOwnParent(pid_t parentPID);
/// 只返回可见窗口 ID 的二进制序列，不读取图像和标题。
FOUNDATION_EXPORT NSData * _Nullable NDOnscreenWindowIDs(void);

NS_ASSUME_NONNULL_END
