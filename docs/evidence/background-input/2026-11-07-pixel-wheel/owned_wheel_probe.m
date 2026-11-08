#define RC_RECEIVER_TEST
#include "zombie_receiver_probe.m"

// 在已核验的自有窗口内构造像素滚轮，并保留明确的起止阶段。
static CGEventRef MakeOwnedWheel(NSDictionary *binding, CGPoint local, int dx, int dy,
                                 CGScrollPhase phase) {
    CGEventSetWindowLocationFunction setLocal = ResolveWindowLocationSetter();
    if (!setLocal) return NULL;
    CGEventRef event = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 2, dy, dx, 0);
    if (!event) return NULL;
    int window = [binding[@"window_id"] intValue];
    CGEventSetFlags(event, 0);
    CGEventSetIntegerValueField(event, kCGScrollWheelEventScrollPhase, phase);
    CGEventSetIntegerValueField(event, kCGScrollWheelEventMomentumPhase, kCGMomentumScrollPhaseNone);
    CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, [binding[@"pid"] intValue]);
    CGEventSetIntegerValueField(event, (CGEventField)51, window);
    CGEventSetIntegerValueField(event, (CGEventField)52, [binding[@"owner_connection_id"] intValue]);
    CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, window);
    CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, window);
    CGEventSetLocation(event, CGPointMake([binding[@"x"] doubleValue] + local.x,
                                         [binding[@"y"] doubleValue] + local.y));
    setLocal(event, local);
    return event;
}

// 记录真实 AppKit 滚轮回调及增量，回调原样返回事件。
static NSDictionary *WheelReadback(NSEvent *event) {
    CGEventRef cg = event.CGEvent;
    return @{
        @"window": @(event.windowNumber),
        @"cg_window": @(CGEventGetIntegerValueField(cg, (CGEventField)51)),
        @"phase": @(event.phase),
        @"cg_phase": @(CGEventGetIntegerValueField(cg, kCGScrollWheelEventScrollPhase)),
        @"momentum_phase": @(event.momentumPhase),
        @"precise": @(event.hasPreciseScrollingDeltas),
        @"scrolling_dx": @(event.scrollingDeltaX),
        @"scrolling_dy": @(event.scrollingDeltaY),
        @"pressed_buttons": @(NSEvent.pressedMouseButtons),
        @"timestamp_ns": @(CGEventGetTimestamp(cg))
    };
}

// 单次完整滚轮序列只发送到当前实验的兄弟进程，阶段取消也复核同一身份。
static NSDictionary *SendOwnedWheel(NSString *readyPath, NSString *axis) {
    NSDictionary *ready = ZFReadRecording(readyPath);
    if (!RCOwnWindowValid(ready)) {
        return ZFNoInputFailure(@"owned-wheel", @"receiver_identity_unavailable");
    }
    if (![@[@"x", @"y"] containsObject:axis]) {
        return ZFNoInputFailure(@"owned-wheel", @"invalid_axis");
    }
    NSDictionary *binding = ready[@"binding"];
    NSDictionary *origin = ready[@"web_origin_local"];
    CGPoint local = CGPointMake([origin[@"x"] doubleValue], [origin[@"y"] doubleValue]);
    if (!CGRectContainsPoint(CGRectMake(0, 0, [binding[@"width"] doubleValue],
                                       [binding[@"height"] doubleValue]), local)) {
        return ZFNoInputFailure(@"owned-wheel", @"point_outside_receiver");
    }
    CGEventRef frames[8] = {0};
    NSMutableArray *constructed = [NSMutableArray array];
    BOOL horizontal = [axis isEqual:@"x"];
    for (NSUInteger i = 0; i < 8; i++) {
        CGScrollPhase phase = kCGScrollPhaseChanged;
        int delta = -12;
        if (i == 0) phase = kCGScrollPhaseBegan;
        if (i >= 6) {
            phase = i == 6 ? kCGScrollPhaseEnded : kCGScrollPhaseCancelled;
            delta = 0;
        }
        frames[i] = MakeOwnedWheel(binding, local, horizontal ? delta : 0,
                                   horizontal ? 0 : delta, phase);
        NSEvent *native = frames[i] ? [NSEvent eventWithCGEvent:frames[i]] : nil;
        if (!native || !native.hasPreciseScrollingDeltas) break;
        [constructed addObject:WheelReadback(native)];
    }
    if (constructed.count != 8) {
        for (NSUInteger i = 0; i < 8; i++) if (frames[i]) CFRelease(frames[i]);
        return ZFNoInputFailure(@"owned-wheel", @"pixel_phase_construction_failed");
    }
    if (!ZFWriteNewJSON([readyPath stringByAppendingString:@".wheel-attempt.json"],
                        @{@"axis": axis, @"binding": binding})) {
        for (NSUInteger i = 0; i < 8; i++) CFRelease(frames[i]);
        return ZFNoInputFailure(@"owned-wheel", @"attempt_already_reserved");
    }
    NSDictionary *before = Sample(@"before_owned_wheel");
    ZFGuardMonitor *monitor = [ZFGuardMonitor new];
    ZFStartGuardMonitor(monitor, ^BOOL { return RCOwnWindowValid(ready); });
    NSMutableArray *posts = [NSMutableArray array];
    NSString *failure = nil;
    if (!RCWaitForFreshGuard(monitor, 1000000000)) failure = @"initial_guard_unavailable";
    int pid = [binding[@"pid"] intValue];
    uint64_t deadline = CurrentMonotonicTimestampNanoseconds();
    NSDictionary *failedGuard = nil;
    for (NSUInteger i = 0; i < 7 && !failure; i++) {
        while (CurrentMonotonicTimestampNanoseconds() < deadline) usleep(200);
        uint64_t now = CurrentMonotonicTimestampNanoseconds();
        ZFGuardSnapshot guard = ZFReadGuard(monitor);
        if (!ZFGuardIsFresh(guard, now) || now - deadline > 10000000) {
            failure = !guard.valid ? @"identity_invalid" :
                now - guard.started > 10000000 ? @"identity_snapshot_stale" : @"deadline_missed";
            failedGuard = @{@"valid": @(guard.valid), @"started": @(guard.started),
                            @"finished": @(guard.finished), @"now": @(now), @"deadline": @(deadline)};
            break;
        }
        PostFreshEventToPid(pid, frames[i]);
        uint64_t posted = CurrentMonotonicTimestampNanoseconds();
        [posts addObject:@{
            @"index": @(i),
            @"timestamp_ns": @(CGEventGetTimestamp(frames[i])),
            @"deadline_lateness_ns": @(now - deadline),
            @"post_duration_ns": @(posted - now),
            @"hid_left": @(CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, 0)),
            @"combined_left": @(CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, 0))
        }];
        // 合成滚轮以实际发送完成为节奏基准，避免冷启动后的事件挤成一批。
        deadline = posted + 16000000;
    }
    BOOL stopped = ZFStopGuardMonitor(monitor);
    BOOL cancelled = NO;
    if (!stopped && !failure) failure = @"guard_monitor_stop_timeout";
    if (posts.count > 0 && posts.count < 7 && stopped && RCOwnWindowValid(ready)) {
        PostFreshEventToPid(pid, frames[7]);
        cancelled = YES;
    }
    for (NSUInteger i = 0; i < 8; i++) CFRelease(frames[i]);
    return @{
        @"axis": axis, @"binding": binding, @"constructed": constructed, @"posts": posts,
        @"post_count": @(posts.count), @"cancel_posted": @(cancelled), @"global_post_called": @NO,
        @"error": failure ?: (id)NSNull.null, @"before": before, @"after": Sample(@"after_owned_wheel"),
        @"failed_guard": failedGuard ?: (id)NSNull.null
    };
}

// 实验入口复用自有接收器。检查命令只读，发送命令只接受私有就绪记录。
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc == 6 && !strcmp(argv[1], "receiver")) {
            if (!ZFSessionNow()) return 2;
            [NSApplication sharedApplication];
            // 仅在自有窗口首次出现时避开实体指针，防止光标恰好在控件上影响对照。
            [NSNotificationCenter.defaultCenter
                addObserverForName:NSApplicationDidFinishLaunchingNotification object:NSApp queue:nil
                usingBlock:^(__unused NSNotification *notification) {
                    NSPoint mouse = NSEvent.mouseLocation;
                    for (NSWindow *window in NSApp.windows) {
                        if (![window isKindOfClass:RCEventPanel.class] || !NSPointInRect(mouse, window.frame)) continue;
                        NSRect screen = NSScreen.screens.firstObject.visibleFrame;
                        [window setFrameOrigin:NSMakePoint(NSMinX(screen) + 20, NSMinY(window.frame))];
                    }
                }];
            [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel
                handler:^NSEvent *(NSEvent *event) {
                    WriteJSON(WheelReadback(event));
                    fflush(stdout);
                    return event;
                }];
            return RCRunReceiver(@(argv[2]), @(argv[3]), @(argv[4]), @(argv[5]));
        }
        if (argc == 3 && !strcmp(argv[1], "check")) {
            NSDictionary *result = RCCheck(@(argv[2]));
            WriteJSON(result);
            return [result[@"valid"] boolValue] ? 0 : 1;
        }
        if (argc == 4 && !strcmp(argv[1], "wheel")) {
            NSDictionary *result = SendOwnedWheel(@(argv[2]), @(argv[3]));
            WriteJSON(result);
            return result[@"error"] == NSNull.null ? 0 : 1;
        }
        WriteJSON(ZFNoInputFailure(@"owned-wheel", @"receiver | check | wheel ready x/y"));
        return 2;
    }
}
