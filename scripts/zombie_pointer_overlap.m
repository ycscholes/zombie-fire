// 仅监听前台进程和系统鼠标流，按时间戳配对。只输出匹配时间与事件类型，不采集坐标、键盘或窗口内容。
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <stdio.h>
#include <mach/mach_time.h>

typedef struct { uint64_t time; CGEventType type; BOOL app; int64_t number, dx, dy; } Stamp;
static Stamp recent[512];
static unsigned count, received, matched, written;
static BOOL invalid;
static pid_t front;
static mach_timebase_info_data_t scale;

static CGEventRef observe(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *app) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        invalid = YES;
        return event;
    }
    if (!event) return event;
    if (CGEventGetIntegerValueField(event,kCGEventSourceStateID) != kCGEventSourceStateHIDSystemState) return event;
    uint64_t time = CGEventGetTimestamp(event);
    if (!time) return event;
    // HID 层使用 mach ticks，前台和 helper 使用纳秒。整数换算避免大时间戳浮点误差。
    if (!app) time = (uint64_t)((__uint128_t)time * scale.numer / scale.denom);
    if (app && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != front) return event;
    if (app) ++received; else ++count;
    // WindowServer 可改写时间戳。限 3ms 内类型、事件号和移动量完全相同的两个不同层事件，一对一消费。
    Stamp incoming = {time,type,app != NULL,CGEventGetIntegerValueField(event,kCGMouseEventNumber),
        CGEventGetIntegerValueField(event,kCGMouseEventDeltaX), CGEventGetIntegerValueField(event,kCGMouseEventDeltaY)};
    for (unsigned n=0; n<MIN(written,512u); ++n) {
        unsigned i = (written-1-n)%512;
        Stamp prior = recent[i];
        if (prior.time && prior.app != incoming.app && prior.type == type &&
            prior.number == incoming.number && prior.dx == incoming.dx && prior.dy == incoming.dy &&
            MAX(time,prior.time)-MIN(time,prior.time) <= 3000000) {
            ++matched;
            recent[i].time = 0;
            printf("%llu %u\n", (unsigned long long)(app ? time : prior.time), (unsigned)type);
            fflush(stdout);
            return event;
        }
    }
    recent[written++ % 512] = incoming;
    return event;
}

// 中文 CLI：只允许观察启动时的前台程序，最长 12 秒。失焦或任一监听失效即停止。
int main(int argc, char **argv) { @autoreleasepool {
    if (mach_timebase_info(&scale) != KERN_SUCCESS || !scale.denom) return 1;
    front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    if (argc != 2 || front <= 0 || atoi(argv[1]) != front) return 2;
    CGEventMask mask = CGEventMaskBit(kCGEventMouseMoved) | CGEventMaskBit(kCGEventLeftMouseDown)
        | CGEventMaskBit(kCGEventLeftMouseDragged) | CGEventMaskBit(kCGEventLeftMouseUp)
        | CGEventMaskBit(kCGEventScrollWheel);
    CFMachPortRef taps[] = {
        CGEventTapCreate(kCGHIDEventTap,kCGHeadInsertEventTap,kCGEventTapOptionListenOnly,mask,observe,NULL),
        CGEventTapCreateForPid(front,kCGTailAppendEventTap,kCGEventTapOptionListenOnly,mask,observe,&front)
    };
    for (int i=0;i<2;++i) {
        if (!taps[i]) return 3;
        CFRunLoopSourceRef src=CFMachPortCreateRunLoopSource(NULL,taps[i],0);
        if (!src) return 4;
        CFRunLoopAddSource(CFRunLoopGetCurrent(),src,kCFRunLoopDefaultMode);
        CFRelease(src);
        CGEventTapEnable(taps[i],true);
        if (!CGEventTapIsEnabled(taps[i])) return 5;
    }
    puts("ready"); fflush(stdout);
    double deadline = NSProcessInfo.processInfo.systemUptime + 12;
    while (!invalid && NSProcessInfo.processInfo.systemUptime < deadline) {
        @autoreleasepool {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode,.02,false);
            if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != front) invalid=YES;
        }
    }
    for (int i=0;i<2;++i) { CFMachPortInvalidate(taps[i]); CFRelease(taps[i]); }
    fprintf(stderr,"hid=%u front=%u matched=%u\n",count,received,matched);
    return invalid ? 6 : 0;
} }
