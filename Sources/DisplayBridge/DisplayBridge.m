#import "DisplayBridge.h"
#import "CGVirtualDisplayPrivate.h"
#import <libproc.h>
#import <sys/stat.h>
#import <unistd.h>
#import <math.h>

// CGWindowListCreate 的 CFArray 元素是原始 CGWindowID，不能直接桥接成 Swift 数组。
NSData *NDOnscreenWindowIDs(void) {
    CFArrayRef raw = CGWindowListCreate(kCGWindowListOptionOnScreenOnly |
                                         kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!raw) return nil;
    CFIndex count = CFArrayGetCount(raw);
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)count * sizeof(CGWindowID)];
    CGWindowID *ids = data.mutableBytes;
    for (CFIndex i = 0; i < count; ++i) {
        ids[i] = (CGWindowID)(uintptr_t)CFArrayGetValueAtIndex(raw, i);
    }
    CFRelease(raw);
    return data;
}

BOOL NDIsOwnParent(pid_t pid) {
    if (pid <= 1 || pid != getppid()) return NO;
    char parent[PROC_PIDPATHINFO_MAXSIZE] = {0}, child[PROC_PIDPATHINFO_MAXSIZE] = {0};
    struct stat p, c;
    return proc_pidpath(pid, parent, sizeof(parent)) > 0 &&
           proc_pidpath(getpid(), child, sizeof(child)) > 0 &&
           stat(parent, &p) == 0 && stat(child, &c) == 0 &&
           p.st_dev == c.st_dev && p.st_ino == c.st_ino && getppid() == pid;
}

static BOOL NDHas(Class cls, NSArray<NSString *> *names) {
    if (!cls) return NO;
    for (NSString *name in names) {
        if (![cls instancesRespondToSelector:NSSelectorFromString(name)]) return NO;
    }
    return YES;
}

static NSError *NDError(NSInteger code, NSString *reason) {
    return [NSError errorWithDomain:@"local.NotchDesk.Display" code:code
                            userInfo:@{NSLocalizedDescriptionKey:reason}];
}

@implementation NDVirtualScreen {
    CGVirtualDisplay *_screen;
    CGVirtualDisplayDescriptor *_descriptor;
    CGVirtualDisplaySettings *_settings;
}

+ (BOOL)isAvailable {
    Class desc = NSClassFromString(@"CGVirtualDisplayDescriptor");
    return NDHas(desc, @[@"setName:", @"setSizeInMillimeters:", @"setVendorID:",
                         @"setProductID:", @"setMaxPixelsWide:", @"setMaxPixelsHigh:",
                         @"setTerminationHandler:"]) &&
           (NDHas(desc, @[@"setQueue:"]) || NDHas(desc, @[@"setDispatchQueue:"])) &&
           (NDHas(desc, @[@"setSerialNumber:"]) || NDHas(desc, @[@"setSerialNum:"])) &&
           NDHas(NSClassFromString(@"CGVirtualDisplayMode"), @[@"initWithWidth:height:refreshRate:"]) &&
           NDHas(NSClassFromString(@"CGVirtualDisplaySettings"), @[@"setHiDPI:", @"setModes:"]) &&
           NDHas(NSClassFromString(@"CGVirtualDisplay"), @[@"initWithDescriptor:", @"applySettings:", @"displayID"]);
}

- (instancetype)initWithPoints:(CGSize)pt pixels:(CGSize)px millimeters:(CGSize)mm
                            hz:(uint32_t)hz error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    if (![NDVirtualScreen isAvailable]) {
        if (error) *error = NDError(1, @"系统缺少虚拟屏接口，无法启用。");
        return nil;
    }
    if (!(pt.width > 0 && pt.height > 0 && pt.width * 2 == px.width && pt.height * 2 == px.height &&
          floor(pt.width) == pt.width && floor(pt.height) == pt.height &&
          px.width <= UINT32_MAX && px.height <= UINT32_MAX &&
          mm.width > 0 && mm.height > 0 && isfinite(mm.width) && isfinite(mm.height) &&
          (hz == 60 || hz == 120))) {
        if (error) *error = NDError(2, @"需要 2× HiDPI 模式及 60 或 120 Hz 刷新率。");
        return nil;
    }

    @try {
        Class desc = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class mode = NSClassFromString(@"CGVirtualDisplayMode");
        Class settings = NSClassFromString(@"CGVirtualDisplaySettings");
        Class screen = NSClassFromString(@"CGVirtualDisplay");

        _descriptor = [[desc alloc] init];
        _descriptor.name = @"NotchDesk Retina";
        _descriptor.maxPixelsWide = (uint32_t)px.width;
        _descriptor.maxPixelsHigh = (uint32_t)px.height;
        _descriptor.sizeInMillimeters = mm;
        _descriptor.vendorID = 0x4E44;
        _descriptor.productID = 0x1501;
        // 避免复用另一轮会话尚未注销的虚拟显示器身份。
        uint32_t serial = arc4random_uniform(UINT32_MAX - 1) + 1;
        if ([_descriptor respondsToSelector:@selector(setSerialNumber:)]) {
            _descriptor.serialNumber = serial;
        } else {
            _descriptor.serialNum = serial;
        }
        if ([_descriptor respondsToSelector:@selector(setDispatchQueue:)]) {
            _descriptor.dispatchQueue = dispatch_get_main_queue();
        } else {
            _descriptor.queue = dispatch_get_main_queue();
        }
        __weak NDVirtualScreen *weakOwner = self;
        _descriptor.terminationHandler = ^(id ignored, CGVirtualDisplay *gone) {
            (void)ignored; (void)gone;
            dispatch_async(dispatch_get_main_queue(), ^{
                void (^notify)(void) = weakOwner.onDisconnect;
                if (notify) notify();
            });
        };

        // HiDPI 模式用逻辑点数，描述符上限用 backing 像素。不要再次乘 2。
        CGVirtualDisplayMode *retina = [[mode alloc] initWithWidth:(uint32_t)pt.width
                                                           height:(uint32_t)pt.height
                                                      refreshRate:(double)hz];
        _settings = [[settings alloc] init];
        if (!_descriptor || !retina || !_settings) {
            if (error) *error = NDError(3, @"无法建立虚拟屏描述或 HiDPI 模式。");
            return nil;
        }
        _settings.hiDPI = 1;
        _settings.modes = @[retina];
        _screen = [[screen alloc] initWithDescriptor:_descriptor];
        if (!_screen || ![_screen applySettings:_settings] || _screen.displayID == 0) {
            [self invalidate];
            if (error) *error = NDError(4, @"WindowServer 拒绝了虚拟屏或显示模式。请尝试 60 Hz。");
            return nil;
        }
        _identifier = _screen.displayID;
    } @catch (NSException *exception) {
        [self invalidate];
        if (error) *error = NDError(5, [NSString stringWithFormat:@"虚拟屏接口异常（%@）。", exception.name]);
        return nil;
    }
    return self;
}

- (void)invalidate {
    _onDisconnect = nil;
    _screen = nil;
    _settings = nil;
    _descriptor = nil;
    _identifier = kCGNullDirectDisplay;
}
@end
