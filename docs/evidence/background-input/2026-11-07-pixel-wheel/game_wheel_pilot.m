#define RC_RECEIVER_TEST
#include "zombie_receiver_probe.m"

static NSString *const GameWheelMode = @"game-wheel-pilot";
static NSString *const GameWheelReceipt = @"zombie-training-wheel/v1";
static const NSUInteger WheelFrameCount = 7;
static const uint64_t WheelSpacingNs = 16000000;
static const uint64_t WheelTimingLimitNs = 10000000;

// 后台对照允许用户自由切换其他应用。游戏或微信成为前台时停止，不主动切换焦点。
static BOOL GameWheelExternalFront(void) {
    NSString *bundle = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier.lowercaseString;
    return bundle.length > 0 && ![bundle isEqual:@"com.apple.loginwindow"] &&
        ![bundle containsString:@"com.tencent.xin"] && ![bundle containsString:@"com.tencent.wechat"] &&
        ![bundle containsString:@"com.tencent.flue"];
}

// 只接收观察者明确复核的页面和实体滚动记录，局部坐标以点为单位。
static NSString *GameWheelReceiptError(NSDictionary *receipt, CGPoint *point) {
    if (![receipt[@"protocol"] isEqual:GameWheelReceipt] ||
        ![receipt[@"scene"] isEqual:@"training_hall_list"] || !ZFValidBinding(receipt[@"binding"])) {
        return @"invalid_scene_or_window_receipt";
    }
    id reference = receipt[@"physical_reference"];
    if (![@[@"wheel_visible_movement", @"trackpad_visible_movement"] containsObject:reference ?: NSNull.null]) {
        return @"same_page_physical_scroll_unconfirmed";
    }
    id captured = receipt[@"scene_monotonic_ns"];
    uint64_t now = CurrentMonotonicTimestampNanoseconds();
    if (!ZFUnsignedNumber(captured) || [captured unsignedLongLongValue] == 0 ||
        [captured unsignedLongLongValue] > now || now - [captured unsignedLongLongValue] > 30000000000ULL) {
        return @"scene_receipt_stale";
    }
    NSDictionary *binding = receipt[@"binding"];
    NSDictionary *local = receipt[@"local_point"];
    if (![local isKindOfClass:NSDictionary.class] ||
        !ZFUnsignedNumber(local[@"x"]) || !ZFUnsignedNumber(local[@"y"])) {
        return @"invalid_local_point";
    }
    *point = CGPointMake([local[@"x"] doubleValue], [local[@"y"] doubleValue]);
    return CGRectContainsPoint(CGRectMake(0, 0, [binding[@"width"] doubleValue],
        [binding[@"height"] doubleValue]), *point) ? nil : @"point_outside_window";
}

// 沿用自有 WebKit 实验的纵向配方，离线读回阶段、坐标和窗口归属后才允许发送。
static NSArray *GameWheelConstruct(NSDictionary *binding, CGPoint local, CGEventRef frames[8]) {
    CGEventSetWindowLocationFunction setLocal = ResolveWindowLocationSetter();
    CGEventGetWindowLocationFunction getLocal = ResolveWindowLocationGetter();
    if (!setLocal || !getLocal) return nil;
    NSMutableArray *readback = [NSMutableArray array];
    CGPoint global = CGPointMake([binding[@"x"] doubleValue] + local.x,
                                 [binding[@"y"] doubleValue] + local.y);
    int window = [binding[@"window_id"] intValue];
    for (NSUInteger i = 0; i <= WheelFrameCount; i++) {
        CGScrollPhase phase = kCGScrollPhaseChanged;
        int dy = -12;
        if (i == 0) phase = kCGScrollPhaseBegan;
        if (i >= WheelFrameCount - 1) {
            phase = i == WheelFrameCount - 1 ? kCGScrollPhaseEnded : kCGScrollPhaseCancelled;
            dy = 0;
        }
        CGEventRef event = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 2, dy, 0, 0);
        if (!event) return nil;
        frames[i] = event;
        CGEventSetFlags(event, 0);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventScrollPhase, phase);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventMomentumPhase, kCGMomentumScrollPhaseNone);
        CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, [binding[@"pid"] intValue]);
        CGEventSetIntegerValueField(event, (CGEventField)51, window);
        CGEventSetIntegerValueField(event, (CGEventField)52, [binding[@"owner_connection_id"] intValue]);
        // 本机滚轮事件不保留鼠标专用的 91/92 字段，窗口归属使用已读回的 51/52。
        CGEventSetLocation(event, global);
        setLocal(event, local);
        NSEvent *native = [NSEvent eventWithCGEvent:event];
        if (!native.hasPreciseScrollingDeltas || CGEventGetType(event) != kCGEventScrollWheel ||
            CGEventGetFlags(event) != 0 || CGEventGetIntegerValueField(event, kCGScrollWheelEventScrollPhase) != phase ||
            CGEventGetIntegerValueField(event, kCGScrollWheelEventMomentumPhase) != 0 ||
            CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) != [binding[@"pid"] intValue] ||
            CGEventGetIntegerValueField(event, (CGEventField)51) != window ||
            CGEventGetIntegerValueField(event, (CGEventField)52) != [binding[@"owner_connection_id"] intValue] ||
            !CGPointEqualToPoint(CGEventGetLocation(event), global) || !CGPointEqualToPoint(getLocal(event), local) ||
            native.scrollingDeltaX != 0 || native.scrollingDeltaY != dy) return nil;
        [readback addObject:@{@"phase": @(native.phase),
            @"cg_phase": @(CGEventGetIntegerValueField(event, kCGScrollWheelEventScrollPhase)),
            @"precise": @(native.hasPreciseScrollingDeltas),
            @"scrolling_dx": @(native.scrollingDeltaX), @"scrolling_dy": @(native.scrollingDeltaY),
            @"window": @(window), @"x": @(local.x), @"y": @(local.y)}];
    }
    return readback;
}

// 每张已核验的凭据只保留一次尝试。同屏身份不再成立时，停止后续增量。
static NSDictionary *GameWheelSend(NSString *path, NSDictionary *receipt, CGEventRef frames[8]) {
    NSDictionary *binding = receipt[@"binding"];
    BOOL (^guardCheck)(void) = ^BOOL {
        return ZFQuickBindingValid(binding) && GameWheelExternalFront();
    };
    ZFGuardMonitor *monitor = [ZFGuardMonitor new];
    if (!monitor) return ZFNoInputFailure(GameWheelMode, @"guard_monitor_unavailable");
    NSDictionary *before = Sample(@"before_game_wheel");
    ZFStartGuardMonitor(monitor, guardCheck);
    NSString *error = nil;
    if (!RCWaitForFreshGuard(monitor, 1000000000)) error = @"initial_guard_unavailable";
    CGPoint checkedPoint;
    if (!error) error = GameWheelReceiptError(receipt, &checkedPoint);
    if (!error && !ZFWriteNewJSON([path stringByAppendingString:@".attempt.json"], receipt)) {
        error = @"attempt_reservation_failed";
    }

    NSMutableArray *posts = [NSMutableArray array];
    pid_t pid = [binding[@"pid"] intValue];
    uint64_t deadline = CurrentMonotonicTimestampNanoseconds();
    for (NSUInteger i = 0; i < WheelFrameCount && !error; i++) {
        while (CurrentMonotonicTimestampNanoseconds() < deadline) usleep(200);
        ZFGuardSnapshot guard = ZFReadGuard(monitor);
        uint64_t now = CurrentMonotonicTimestampNanoseconds();
        if (!ZFGuardIsFresh(guard, now)) {
            error = @"window_guard_invalid_or_stale";
            break;
        }
        if (now - deadline > WheelTimingLimitNs) {
            error = @"send_deadline_missed";
            break;
        }
        PostFreshEventToPid(pid, frames[i]);
        uint64_t posted = CurrentMonotonicTimestampNanoseconds();
        [posts addObject:@{@"index": @(i), @"timestamp_ns": @(CGEventGetTimestamp(frames[i])),
            @"lateness_ns": @(now - deadline), @"post_duration_ns": @(posted - now)}];
        deadline = posted + WheelSpacingNs;
    }
    BOOL stopped = ZFStopGuardMonitor(monitor);
    if (!stopped && !error) error = @"guard_monitor_stop_timeout";
    BOOL cancelled = posts.count > 0 && posts.count < WheelFrameCount && stopped && guardCheck();
    if (cancelled) PostFreshEventToPid(pid, frames[WheelFrameCount]);
    return @{@"mode": GameWheelMode, @"error": error ?: (id)NSNull.null, @"binding": binding,
        @"before": before, @"after": Sample(@"after_game_wheel"), @"posts": posts,
        @"post_count": @(posts.count), @"cancel_posted": @(cancelled),
        @"input_post_called": @(posts.count > 0), @"global_post_called": @NO};
}

// 先检查控制台和只读绑定。收据中的页面字段来自截图人工核验。
static NSDictionary *GameWheelRun(NSString *path, BOOL send) {
    if (!ZFSessionNow()) return ZFNoInputFailure(GameWheelMode, @"session_locked_or_unavailable");
    if (!GameWheelExternalFront()) return ZFNoInputFailure(GameWheelMode, @"external_front_required");
    NSDictionary *receipt = ZFReadRecording(path);
    CGPoint local;
    NSString *error = GameWheelReceiptError(receipt, &local);
    if (error) return ZFNoInputFailure(GameWheelMode, error);
    NSDictionary *binding = receipt[@"binding"];
    NSDictionary *current = ValidateBoundTargetOnce([binding[@"pid"] intValue], [binding[@"window_id"] intValue],
        [binding[@"x"] intValue], [binding[@"y"] intValue], [binding[@"width"] intValue],
        [binding[@"height"] intValue], [binding[@"owner_connection_id"] intValue]);
    if (![current[@"onscreen"] boolValue] || !ZFQuickBindingValid(binding)) {
        return ZFNoInputFailure(GameWheelMode, @"current_window_not_verified_onscreen");
    }
    CGEventRef frames[8] = {0};
    NSArray *constructed = GameWheelConstruct(binding, local, frames);
    NSDictionary *result = !constructed ? ZFNoInputFailure(GameWheelMode, @"pixel_phase_construction_failed") :
        send ? GameWheelSend(path, receipt, frames) :
        @{@"mode": GameWheelMode, @"error": NSNull.null, @"binding": binding, @"constructed": constructed,
          @"input_post_called": @NO, @"post_count": @0, @"global_post_called": @NO};
    for (NSUInteger i = 0; i <= WheelFrameCount; i++) if (frames[i]) CFRelease(frames[i]);
    return result;
}

// 离线仅构造测试帧。clock 为人工复核前的时间锚点，preflight 永不发送。
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "clock")) {
            WriteJSON(@{@"scene_monotonic_ns": @(CurrentMonotonicTimestampNanoseconds())});
            return 0;
        }
        if (argc == 2 && !strcmp(argv[1], "offline")) {
            NSDictionary *binding = @{@"pid": @313, @"window_id": @271, @"owner_connection_id": @811,
                @"x": @(-508), @"y": @33, @"width": @508, @"height": @949};
            CGEventRef frames[8] = {0};
            NSArray *constructed = GameWheelConstruct(binding, CGPointMake(240, 470), frames);
            for (NSUInteger i = 0; i <= WheelFrameCount; i++) if (frames[i]) CFRelease(frames[i]);
            WriteJSON(constructed ? @{@"mode": GameWheelMode, @"constructed": constructed, @"post_count": @0,
                @"input_post_called": @NO, @"global_post_called": @NO} :
                ZFNoInputFailure(GameWheelMode, @"pixel_phase_construction_failed"));
            return constructed ? 0 : 1;
        }
        if (argc == 3 && (!strcmp(argv[1], "preflight") || !strcmp(argv[1], "send"))) {
            NSDictionary *result = GameWheelRun(@(argv[2]), !strcmp(argv[1], "send"));
            WriteJSON(result);
            return result[@"error"] == NSNull.null ? 0 : 1;
        }
        WriteJSON(ZFNoInputFailure(GameWheelMode, @"clock | offline | preflight <receipt> | send <receipt>"));
        return 2;
    }
}
