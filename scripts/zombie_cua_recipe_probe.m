#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// 复用既有的只读游戏窗校验、SkyLight owner 查询、桌面采样和 JSON 输出。
#define main zombie_background_input_embedded_main
#include "zombie_background_input.m"
#undef main
#include "zombie_window_activation_factory.h"

typedef void (*SkyLightPostToPidFunction)(pid_t, CGEventRef);
typedef void (*SkyLightSetIntegerFieldFunction)(CGEventRef, uint32_t, int64_t);

typedef struct {
  void *handle;
  SkyLightPostToPidFunction post;
  SkyLightSetIntegerFieldFunction setIntegerField;
} CuaSkyLightRoute;

typedef enum {
  CuaMove,
  CuaPrimerDown,
  CuaPrimerUp,
  CuaDown,
  CuaDragged,
  CuaUp
} CuaEventKind;

typedef enum {
  CuaTrycuaRecipe,
  CuaNativeRecipe,
  CuaSkyObservedRecipe
} CuaRecipeMode;

typedef struct {
  CuaEventKind kind;
  CGPoint point;
  int64_t phase;
  int64_t clickState;
  unsigned int delayAfterMs;
  int64_t eventNumber;
} CuaRecipeStep;

// runtime 候选显式绑定外层游戏窗与当前 WeChatAppEx 窗口，拖动点固定在屏幕全局坐标。
typedef struct {
  pid_t outerPID;
  int outerWindowID;
  int outerX;
  int outerY;
  int outerWidth;
  int outerHeight;
  pid_t runtimePID;
  int runtimeWindowID;
} CuaRuntimeTargetSpec;

typedef NS_ENUM(NSUInteger, CuaFocusNotificationExperiment) {
  CuaReturnedRuntimeNotification,
  CuaApplicationActivationRuntime,
  CuaApplicationActivationHost,
  CuaHostActivatedSkyDrag,
  CuaHostWindowActivatedSkyDrag
};

// 按显式研究模式选择 receiver；host 实验精确复现外层 WeChat app，不自动回退到 runtime。
static pid_t FocusNotificationReceiverPID(const CuaRuntimeTargetSpec *spec,
    CuaFocusNotificationExperiment experiment) {
  return experiment == CuaApplicationActivationHost ||
      experiment == CuaHostActivatedSkyDrag ||
      experiment == CuaHostWindowActivatedSkyDrag ? spec->outerPID : spec->runtimePID;
}

static int FocusNotificationReceiverWindowID(const CuaRuntimeTargetSpec *spec,
    CuaFocusNotificationExperiment experiment) {
  return experiment == CuaApplicationActivationHost ||
      experiment == CuaHostActivatedSkyDrag ||
      experiment == CuaHostWindowActivatedSkyDrag ? spec->outerWindowID : spec->runtimeWindowID;
}

enum {
  kCuaDragStepCount = 12,
  kCuaRecipeEventCount = 17,
  kCuaNativeRecipeEventCount = 15,
  kCuaSafetyReleaseCount = 13,
  kCuaSkyObservedEventCount = 8,
  kCuaSkyObservedCoreSafetyReleaseCount = 4,
  kCuaFocusParentMaxDepth = 16
};
static const int64_t kSelfTestGestureID = 42424242;
static const int64_t kSkyObservedOwnerConnectionFixture = 616161;
static const int kRuntimeDragStartX = 432;
static const int kRuntimeDragStartY = 833;
static const int kRuntimeDragEndX = 432;
static const int kRuntimeDragEndY = 333;

// 只解析固定 SkyLight 私有符号；任一函数缺失就关闭句柄并拒绝实验。
static CuaSkyLightRoute ResolveCuaSkyLightRoute(void) {
  CuaSkyLightRoute route = { NULL, NULL, NULL };
  void *handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
    RTLD_LAZY | RTLD_LOCAL);
  if (handle == NULL) return route;
  void *postSymbol = dlsym(handle, "SLEventPostToPid");
  void *setSymbol = dlsym(handle, "SLEventSetIntegerValueField");
  if (postSymbol == NULL || setSymbol == NULL) {
    dlclose(handle);
    return route;
  }
  memcpy(&route.post, &postSymbol, sizeof(route.post));
  memcpy(&route.setIntegerField, &setSymbol, sizeof(route.setIntegerField));
  if (route.post == NULL || route.setIntegerField == NULL) {
    dlclose(handle);
    return (CuaSkyLightRoute){ NULL, NULL, NULL };
  }
  route.handle = handle;
  return route;
}

static NSString *CuaKindName(CuaEventKind kind) {
  switch (kind) {
    case CuaMove: return @"move";
    case CuaPrimerDown: return @"primer_down";
    case CuaPrimerUp: return @"primer_up";
    case CuaDown: return @"down";
    case CuaDragged: return @"dragged";
    case CuaUp: return @"up";
  }
  return @"unknown";
}

static CGEventType CuaEventType(CuaEventKind kind) {
  switch (kind) {
    case CuaMove: return kCGEventMouseMoved;
    case CuaPrimerDown: case CuaDown: return kCGEventLeftMouseDown;
    case CuaPrimerUp: case CuaUp: return kCGEventLeftMouseUp;
    case CuaDragged: return kCGEventLeftMouseDragged;
  }
  return kCGEventNull;
}

static int64_t CuaSubtype(CuaEventKind kind) {
  return kind == CuaMove || kind == CuaPrimerDown || kind == CuaPrimerUp ? 3 : 0;
}

static NSDictionary *PointJSON(CGPoint point) {
  return @{ @"x": @(point.x), @"y": @(point.y) };
}

static NSString *CuaKindNameForStep(CuaRecipeStep step) {
  return CuaKindName(step.kind);
}

// 用纯数据生成与上游相同的五个固定动作和十二个插值拖动点。
static NSUInteger BuildCuaRecipe(CGPoint start, CGPoint end, CGPoint primer,
                                 CuaRecipeStep *steps, NSUInteger capacity) {
  if (steps == NULL || capacity < kCuaRecipeEventCount) return 0;
  NSUInteger index = 0;
  steps[index++] = (CuaRecipeStep){ CuaMove, start, 2, 0, 15, 0 };
  steps[index++] = (CuaRecipeStep){ CuaPrimerDown, primer, 1, 1, 1, 0 };
  steps[index++] = (CuaRecipeStep){ CuaPrimerUp, primer, 2, 1, 100, 0 };
  steps[index++] = (CuaRecipeStep){ CuaDown, start, 3, 1, 30, 0 };
  for (NSUInteger step = 1; step <= kCuaDragStepCount; step++) {
    double fraction = (double)step / (double)kCuaDragStepCount;
    CGPoint point = CGPointMake(start.x + (end.x - start.x) * fraction,
      start.y + (end.y - start.y) * fraction);
    unsigned int delay = step == kCuaDragStepCount ? 50 : 300 / (unsigned int)kCuaDragStepCount;
    steps[index++] = (CuaRecipeStep){ CuaDragged, point, 3, 1, delay, 0 };
  }
  steps[index++] = (CuaRecipeStep){ CuaUp, end, 3, 1, 100, 0 };
  return index;
}

// 构造只含鼠标释放的候选点，覆盖实际按下和十二个可能的拖动位置。
static NSUInteger BuildSafetyReleasePoints(CGPoint start, CGPoint end, CGPoint *points,
                                            NSUInteger capacity) {
  if (points == NULL || capacity < kCuaSafetyReleaseCount) return 0;
  points[0] = start;
  for (NSUInteger step = 1; step <= kCuaDragStepCount; step++) {
    double fraction = (double)step / (double)kCuaDragStepCount;
    points[step] = CGPointMake(start.x + (end.x - start.x) * fraction,
      start.y + (end.y - start.y) * fraction);
  }
  return kCuaSafetyReleaseCount;
}

// Native 对照复用生产拖动的整数插值和节奏，不加入 trycua 的 primer 或字段阶段。
static CGPoint NativeDragPoint(CGPoint start, CGPoint end, NSUInteger step) {
  double fraction = (double)step / (double)kCuaDragStepCount;
  return CGPointMake(llround(start.x + (end.x - start.x) * fraction),
    llround(start.y + (end.y - start.y) * fraction));
}

static NSUInteger BuildNativeCuaRecipe(CGPoint start, CGPoint end, CuaRecipeStep *steps,
                                       NSUInteger capacity) {
  if (steps == NULL || capacity < kCuaNativeRecipeEventCount) return 0;
  NSUInteger index = 0;
  steps[index++] = (CuaRecipeStep){ CuaMove, start, 0, 0, 100, 0 };
  steps[index++] = (CuaRecipeStep){ CuaDown, start, 0, 0, 80, 0 };
  for (NSUInteger step = 1; step <= kCuaDragStepCount; step++)
    steps[index++] = (CuaRecipeStep){ CuaDragged, NativeDragPoint(start, end, step), 0, 0, 16, 0 };
  steps[index++] = (CuaRecipeStep){ CuaUp, end, 0, 0, 0, 0 };
  return index;
}

// 按真实 tap 的八事件形状构造序列；三点拖动保留起点零位移与终点事件。
static NSUInteger BuildSkyObservedCuaRecipe(CGPoint start, CGPoint end, CGPoint primer,
                                             CuaRecipeStep *steps, NSUInteger capacity) {
  if (steps == NULL || capacity < kCuaSkyObservedEventCount) return 0;
  CGPoint midpoint = CGPointMake((start.x + end.x) / 2.0, (start.y + end.y) / 2.0);
  NSUInteger index = 0;
  steps[index++] = (CuaRecipeStep){ CuaMove, start, 0, 1, 30, 150 };
  steps[index++] = (CuaRecipeStep){ CuaPrimerDown, primer, 0, 1, 30, 1 };
  steps[index++] = (CuaRecipeStep){ CuaPrimerUp, primer, 0, 1, 30, 2 };
  steps[index++] = (CuaRecipeStep){ CuaDown, start, 0, 1, 30, 151 };
  steps[index++] = (CuaRecipeStep){ CuaDragged, start, 0, 0, 30, 152 };
  steps[index++] = (CuaRecipeStep){ CuaDragged, midpoint, 0, 0, 30, 152 };
  steps[index++] = (CuaRecipeStep){ CuaDragged, end, 0, 0, 30, 152 };
  steps[index++] = (CuaRecipeStep){ CuaUp, end, 0, 1, 0, 151 };
  return index;
}

// 为核心按下和三个拖动位置分别预构造唯一 up；primer 释放复用序列中的 primer_up。
static NSUInteger BuildSkyObservedSafetyReleasePoints(CGPoint start, CGPoint end,
                                                        CGPoint *points, NSUInteger capacity) {
  if (points == NULL || capacity < kCuaSkyObservedCoreSafetyReleaseCount) return 0;
  points[0] = start;
  points[1] = start;
  points[2] = CGPointMake((start.x + end.x) / 2.0, (start.y + end.y) / 2.0);
  points[3] = end;
  return kCuaSkyObservedCoreSafetyReleaseCount;
}

static NSUInteger BuildNativeSafetyReleasePoints(CGPoint start, CGPoint end, CGPoint *points,
                                                  NSUInteger capacity) {
  if (points == NULL || capacity < kCuaSafetyReleaseCount) return 0;
  points[0] = start;
  for (NSUInteger step = 1; step <= kCuaDragStepCount; step++)
    points[step] = NativeDragPoint(start, end, step);
  return kCuaSafetyReleaseCount;
}

// 计算严格落在每台显示器之外的 primer 点；本函数不读取真实显示器。
static BOOL ComputeOffscreenPrimer(const CGRect *displays, size_t count, CGRect target,
                                   CGPoint *primer) {
  if (displays == NULL || count == 0 || primer == NULL) return NO;
  CGFloat minX = INFINITY, minY = INFINITY;
  for (size_t index = 0; index < count; index++) {
    CGRect bounds = displays[index];
    if (!isfinite(bounds.origin.x) || !isfinite(bounds.origin.y) ||
        !isfinite(bounds.size.width) || !isfinite(bounds.size.height) ||
        bounds.size.width <= 0 || bounds.size.height <= 0) return NO;
    minX = fmin(minX, CGRectGetMinX(bounds));
    minY = fmin(minY, CGRectGetMinY(bounds));
  }
  CGPoint candidate = CGPointMake(floor(minX) - 1024.0, floor(minY) - 1024.0);
  if (!isfinite(candidate.x) || !isfinite(candidate.y) || CGRectContainsPoint(target, candidate)) return NO;
  for (size_t index = 0; index < count; index++)
    if (CGRectContainsPoint(displays[index], candidate)) return NO;
  *primer = candidate;
  return YES;
}

// 查询活动显示器一次；错误、数量变化、重复 ID 或无效矩形均 fail-closed。
static BOOL ReadActiveDisplayBounds(CGRect **outBounds, size_t *outCount, NSString **error) {
  if (outBounds == NULL || outCount == NULL) return NO;
  *outBounds = NULL;
  *outCount = 0;
  uint32_t count = 0;
  CGError status = CGGetActiveDisplayList(0, NULL, &count);
  if (status != kCGErrorSuccess || count == 0 || count > 32) {
    if (error != NULL) *error = @"活动显示器数量不可用或超出安全上限";
    return NO;
  }
  CGDirectDisplayID *identifiers = calloc(count, sizeof(CGDirectDisplayID));
  CGRect *bounds = calloc(count, sizeof(CGRect));
  if (identifiers == NULL || bounds == NULL) {
    free(identifiers); free(bounds);
    if (error != NULL) *error = @"无法分配显示器快照";
    return NO;
  }
  uint32_t returned = 0;
  status = CGGetActiveDisplayList(count, identifiers, &returned);
  if (status != kCGErrorSuccess || returned != count) {
    free(identifiers); free(bounds);
    if (error != NULL) *error = @"活动显示器列表在读取期间变化";
    return NO;
  }
  for (uint32_t index = 0; index < count; index++) {
    for (uint32_t previous = 0; previous < index; previous++) {
      if (identifiers[index] == identifiers[previous]) {
        free(identifiers); free(bounds);
        if (error != NULL) *error = @"活动显示器 ID 重复";
        return NO;
      }
    }
    bounds[index] = CGDisplayBounds(identifiers[index]);
    CGRect rect = bounds[index];
    if (!isfinite(rect.origin.x) || !isfinite(rect.origin.y) ||
        !isfinite(rect.size.width) || !isfinite(rect.size.height) ||
        rect.size.width <= 0 || rect.size.height <= 0) {
      free(identifiers); free(bounds);
      if (error != NULL) *error = @"活动显示器边界无效";
      return NO;
    }
  }
  free(identifiers);
  *outBounds = bounds;
  *outCount = count;
  return YES;
}

static NSArray<NSDictionary *> *DisplayBoundsJSON(const CGRect *bounds, size_t count) {
  NSMutableArray *items = [NSMutableArray arrayWithCapacity:count];
  for (size_t index = 0; index < count; index++) {
    CGRect rect = bounds[index];
    [items addObject:@{ @"x": @(rect.origin.x), @"y": @(rect.origin.y),
      @"width": @(rect.size.width), @"height": @(rect.size.height) }];
  }
  return items;
}

// 按上游原始整数 setter 写入字段；字段 58 写入后绝不再调用 CGEventSetTimestamp。
static CGEventRef CreateCuaEvent(CGEventSourceRef source, CuaRecipeStep step, pid_t pid,
                                 int windowID, int64_t gestureID, BOOL stampGestureID,
                                 SkyLightSetIntegerFieldFunction setField,
                                 CGEventSetWindowLocationFunction setWindowLocation) {
  if (source == NULL || setField == NULL || setWindowLocation == NULL || windowID <= 0 || pid <= 0)
    return NULL;
  CGEventRef event = CGEventCreateMouseEvent(source, CuaEventType(step.kind), step.point, kCGMouseButtonLeft);
  if (event == NULL) return NULL;
  CGEventSetLocation(event, step.point);
  setField(event, 0, step.phase);
  setField(event, 1, step.clickState);
  setField(event, 3, 0);
  setField(event, 7, CuaSubtype(step.kind));
  setField(event, 40, pid);
  setField(event, 51, windowID);
  setField(event, 91, windowID);
  setField(event, 92, windowID);
  if (stampGestureID) setField(event, 58, gestureID);
  setWindowLocation((const void *)event, CGEventGetLocation(event));
  CGEventSetFlags(event, 0);
  return event;
}

static CGEventRef CreateSafetyRelease(CGEventSourceRef source, CGPoint point, pid_t pid,
                                      int windowID, int64_t gestureID, BOOL stampGestureID,
                                      SkyLightSetIntegerFieldFunction setField,
                                      CGEventSetWindowLocationFunction setWindowLocation) {
  CuaRecipeStep release = { CuaUp, point, 3, 1, 100, 0 };
  return CreateCuaEvent(source, release, pid, windowID, gestureID, stampGestureID,
    setField, setWindowLocation);
}

// 将候选步骤映射到现有生产 NSEvent 构造器；Native 路径不写 trycua 私有字段。
static CGEventRef CreateNativeCuaEvent(CuaRecipeStep step, pid_t pid, int windowID,
                                       int boundsX, int boundsY, NSUInteger flags,
                                       CGEventSetWindowLocationFunction setWindowLocation) {
  NSEventType type = NSEventTypeMouseMoved;
  switch (step.kind) {
    case CuaMove: type = NSEventTypeMouseMoved; break;
    case CuaDown: case CuaPrimerDown: type = NSEventTypeLeftMouseDown; break;
    case CuaUp: case CuaPrimerUp: type = NSEventTypeLeftMouseUp; break;
    case CuaDragged: type = NSEventTypeLeftMouseDragged; break;
  }
  if (step.point.x < INT_MIN || step.point.x > INT_MAX ||
      step.point.y < INT_MIN || step.point.y > INT_MAX) return NULL;
  CGEventRef event = NULL;
  if (!CreateWindowMouseEvent(type, pid, windowID, (int)step.point.x, (int)step.point.y,
      boundsX, boundsY, flags, setWindowLocation, &event)) return NULL;
  return event;
}

// 用公开 NSEvent factory 创建真实 tap 形状；参数允许指定 CGEventSetWindowLocation 的坐标戳。
static CGEventRef CreateSkyObservedNativeEventWithWindowStamp(CuaRecipeStep step, pid_t pid,
    int windowID, int ownerConnectionID,
    CGEventSetWindowLocationFunction setWindowLocation, CGPoint windowStamp) {
  if (pid <= 0 || windowID <= 0 || ownerConnectionID <= 0 ||
      step.eventNumber < 0 || setWindowLocation == NULL ||
      !isfinite(windowStamp.x) || !isfinite(windowStamp.y)) return NULL;
  NSEvent *nativeEvent = [NSEvent mouseEventWithType:(NSEventType)CuaEventType(step.kind)
    location:step.point modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
    windowNumber:windowID context:nil eventNumber:(NSInteger)step.eventNumber
    clickCount:1 pressure:1.0];
  if (nativeEvent == nil || nativeEvent.CGEvent == NULL || nativeEvent.windowNumber != windowID)
    return NULL;
  CGEventRef event = nativeEvent.CGEvent;
  CFRetain(event);
  CGEventSetIntegerValueField(event, kCGEventTargetUnixProcessID, pid);
  CGEventSetIntegerValueField(event, kCGMouseEventNumber, step.eventNumber);
  CGEventSetIntegerValueField(event, kCGMouseEventClickState, step.clickState);
  CGEventSetIntegerValueField(event, kCGMouseEventSubtype, 3);
  CGEventSetIntegerValueField(event, (CGEventField)51, windowID);
  CGEventSetIntegerValueField(event, (CGEventField)52, ownerConnectionID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer, windowID);
  CGEventSetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, windowID);
  CGEventSetDoubleValueField(event, kCGMouseEventPressure, 1.0);
  CGEventSetLocation(event, step.point);
  setWindowLocation((const void *)event, windowStamp);
  CGEventSetFlags(event, 0);
  return event;
}

// 旧 Sky observer 模式继续沿用历史 screen-space setter 坐标戳。
static CGEventRef CreateSkyObservedNativeEvent(CuaRecipeStep step, pid_t pid, int windowID,
    int ownerConnectionID, CGEventSetWindowLocationFunction setWindowLocation) {
  return CreateSkyObservedNativeEventWithWindowStamp(step, pid, windowID,
    ownerConnectionID, setWindowLocation, step.point);
}

// 新窗口关联候选按静态 AX target 路径的 flipped=false 规则写 host-window-local stamp。
static CGEventRef CreateHostWindowActivatedSkyObservedEvent(CuaRecipeStep step, pid_t pid,
    int windowID, int ownerConnectionID, CGRect hostFrame,
    CGEventSetWindowLocationFunction setWindowLocation) {
  if (!isfinite(hostFrame.origin.x) || !isfinite(hostFrame.origin.y) ||
      !isfinite(hostFrame.size.width) || !isfinite(hostFrame.size.height) ||
      hostFrame.size.width <= 0 || hostFrame.size.height <= 0) return NULL;
  CGPoint localStamp = CGPointMake(step.point.x - CGRectGetMinX(hostFrame),
    step.point.y - CGRectGetMinY(hostFrame));
  return CreateSkyObservedNativeEventWithWindowStamp(step, pid, windowID,
    ownerConnectionID, setWindowLocation, localStamp);
}

// 构造后逐事件核实 host/runtime PID、window、动态 owner、Sky 字段与原始全局点。
static BOOL ValidateSkyObservedPrebuiltEvent(CuaRecipeStep step, CGEventRef event,
    pid_t pid, int windowID, int ownerConnectionID) {
  NSEvent *readback = event == NULL ? nil : [NSEvent eventWithCGEvent:event];
  CGPoint actualPoint = event == NULL ? CGPointZero : CGEventGetLocation(event);
  return event != NULL && readback != nil && readback.windowNumber == windowID &&
    CGEventGetType(event) == CuaEventType(step.kind) &&
    CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) == pid &&
    CGEventGetIntegerValueField(event, kCGMouseEventNumber) == step.eventNumber &&
    CGEventGetIntegerValueField(event, kCGMouseEventClickState) == step.clickState &&
    CGEventGetIntegerValueField(event, (CGEventField)51) == windowID &&
    CGEventGetIntegerValueField(event, (CGEventField)52) == ownerConnectionID &&
    CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer) == windowID &&
    CGEventGetIntegerValueField(event,
      kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent) == windowID &&
    CGEventGetDoubleValueField(event, kCGMouseEventPressure) == 1.0 &&
    CGEventGetIntegerValueField(event, kCGMouseEventSubtype) == 3 &&
    CGEventGetFlags(event) == 0 &&
    Near(actualPoint.x, step.point.x) && Near(actualPoint.y, step.point.y);
}

// Native 时间戳统一从当前单调时钟开始递增，先给所有业务事件与释放事件盖戳。
static BOOL StampNativeEvents(CGEventRef *events, NSUInteger eventCount,
                              CGEventRef *releases, NSUInteger releaseCount,
                              CGEventTimestamp firstTimestamp) {
  uint64_t totalCount = (uint64_t)eventCount + (uint64_t)releaseCount;
  if (events == NULL || releases == NULL || totalCount == 0 || firstTimestamp == 0 ||
      (uint64_t)firstTimestamp > UINT64_MAX - (totalCount - 1)) return NO;
  uint64_t stamp = (uint64_t)firstTimestamp;
  for (NSUInteger index = 0; index < eventCount; index++, stamp++) {
    if (events[index] == NULL) return NO;
    CGEventSetTimestamp(events[index], (CGEventTimestamp)stamp);
    if (CGEventGetTimestamp(events[index]) != stamp) return NO;
  }
  for (NSUInteger index = 0; index < releaseCount; index++, stamp++) {
    if (releases[index] == NULL) return NO;
    CGEventSetTimestamp(releases[index], (CGEventTimestamp)stamp);
    if (CGEventGetTimestamp(releases[index]) != stamp) return NO;
  }
  return YES;
}

// 每次 Native 事件投递前重新取单调时钟，并保证它晚于先前已投递事件。
static BOOL StampNativeEventNow(CGEventRef event, uint64_t *previousTimestamp) {
  if (event == NULL || previousTimestamp == NULL || *previousTimestamp == UINT64_MAX) return NO;
  uint64_t now = (uint64_t)CurrentMonotonicTimestampNanoseconds();
  if (now == 0) return NO;
  uint64_t next = MAX(now, *previousTimestamp + 1);
  CGEventSetTimestamp(event, (CGEventTimestamp)next);
  if ((uint64_t)CGEventGetTimestamp(event) != next) return NO;
  *previousTimestamp = next;
  return YES;
}

static NSDictionary *NativeEventReport(CuaRecipeStep step, CGEventRef event,
                                       pid_t pid, int windowID, BOOL safetyRelease) {
  NSEvent *readback = event == NULL ? nil : [NSEvent eventWithCGEvent:event];
  CGPoint global = event == NULL ? CGPointZero : CGEventGetLocation(event);
  return @{
    @"event": CuaKindNameForStep(step), @"safety_release": @(safetyRelease),
    @"construction": @"production CreateWindowMouseEvent (NSEvent)",
    @"post_route": @"CGEventPostToPid(pid,event)",
    @"target_pid": @(pid), @"target_pid_field_readback": event == NULL ? @-1 :
      @(CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID)),
    @"window_id": @(windowID), @"nsevent_window_number": @(readback == nil ? -1 : readback.windowNumber),
    @"window_91_readback": event == NULL ? @-1 :
      @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer)),
    @"window_92_readback": event == NULL ? @-1 :
      @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
    @"event_type": event == NULL ? @-1 : @(CGEventGetType(event)),
    @"global_location": PointJSON(global),
    @"location_in_window": readback == nil ? (id)[NSNull null] : PointJSON(readback.locationInWindow),
    @"event_number": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, kCGMouseEventNumber)),
    @"click_state": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, kCGMouseEventClickState)),
    @"pressure": readback == nil ? @-1 : @(readback.pressure),
    @"timestamp_ns": event == NULL ? @0 : @(CGEventGetTimestamp(event)),
    @"flags": event == NULL ? @-1 : @(CGEventGetFlags(event)),
    @"delay_after_ms": @(step.delayAfterMs)
  };
}

// 离线记录 Sky 观察序列的 CG 全局点、AppKit readback 与动态路由字段，不推断假窗口坐标语义。
static NSDictionary *SkyObservedEventReport(CuaRecipeStep step, CGEventRef event,
                                            pid_t pid, int windowID, BOOL safetyRelease) {
  NSEvent *readback = event == NULL ? nil : [NSEvent eventWithCGEvent:event];
  return @{
    @"event": CuaKindNameForStep(step), @"safety_release": @(safetyRelease),
    @"construction": @"NSEvent mouseEventWithType factory",
    @"post_route": @"CGEventPostToPid(pid,event)",
    @"target_pid": @(pid), @"target_pid_field_readback": event == NULL ? @-1 :
      @(CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID)),
    @"window_id": @(windowID), @"nsevent_window_number": @(readback == nil ? -1 : readback.windowNumber),
    @"window_51_readback": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, (CGEventField)51)),
    @"owner_connection_id_field_52": event == NULL ? @-1 :
      @(CGEventGetIntegerValueField(event, (CGEventField)52)),
    @"window_91_readback": event == NULL ? @-1 :
      @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer)),
    @"window_92_readback": event == NULL ? @-1 :
      @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
    @"event_type": event == NULL ? @-1 : @(CGEventGetType(event)),
    @"global_location": PointJSON(event == NULL ? CGPointZero : CGEventGetLocation(event)),
    @"nsevent_location_in_window": readback == nil ? (id)[NSNull null] : PointJSON(readback.locationInWindow),
    @"event_number": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, kCGMouseEventNumber)),
    @"click_state": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, kCGMouseEventClickState)),
    @"pressure": event == NULL ? @-1 : @(CGEventGetDoubleValueField(event, kCGMouseEventPressure)),
    @"nsevent_pressure": readback == nil ? @-1 : @(readback.pressure),
    @"subtype": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, kCGMouseEventSubtype)),
    @"flags": event == NULL ? @-1 : @(CGEventGetFlags(event)),
    @"timestamp_ns": event == NULL ? @0 : @(CGEventGetTimestamp(event)),
    @"delay_after_ms": @(step.delayAfterMs)
  };
}

// 报告新候选的全局 CG 点和传给 window setter 的局部点，坐标来源仅限静态反汇编证据。
static NSDictionary *HostWindowActivatedSkyObservedEventReport(CuaRecipeStep step,
    CGEventRef event, pid_t pid, int windowID, CGRect hostFrame, BOOL safetyRelease) {
  NSMutableDictionary *report = [SkyObservedEventReport(step, event, pid, windowID,
    safetyRelease) mutableCopy];
  CGPoint localStamp = CGPointMake(step.point.x - CGRectGetMinX(hostFrame),
    step.point.y - CGRectGetMinY(hostFrame));
  report[@"window_location_set_argument"] = PointJSON(localStamp);
  report[@"window_uses_flipped_coordinates"] = @NO;
  report[@"coordinate_policy"] = @"CGEventSetLocation uses screen point; window setter uses global minus host frame origin; flipped=false";
  report[@"coordinate_policy_evidence"] = @"static Sky disassembly: mouseEvent local conversion/setter 0x10075dc20/0x10075dcbc; flip read 0x10075dc88; MouseEventTarget bit getter 0x10070ef14; AX target factory clears bit at 0x10070fac8..0x10070fafc; sendClick reads it at 0x100706050; moveMouse local/flip path 0x10075e184..0x10075e230";
  return report;
}

static NSDictionary *CuaEventReport(CuaRecipeStep step, CGEventRef event, int64_t gestureID) {
  CGPoint actualPoint = event == NULL ? CGPointZero : CGEventGetLocation(event);
  return @{
    @"kind": CuaKindNameForStep(step),
    @"event_type": event == NULL ? @-1 : @(CGEventGetType(event)),
    @"point": PointJSON(step.point),
    @"global_location": PointJSON(actualPoint),
    @"delay_after_ms": @(step.delayAfterMs),
    @"field_0_phase": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)0)),
    @"field_1_click_state": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)1)),
    @"field_3_button": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, (CGEventField)3)),
    @"field_7_subtype": event == NULL ? @-1 : @(CGEventGetIntegerValueField(event, (CGEventField)7)),
    @"field_40_target_pid": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)40)),
    @"field_51_window_id": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)51)),
    @"field_91_window_id": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)91)),
    @"field_92_window_id": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)92)),
    @"field_58_readback": event == NULL ? @0 : @(CGEventGetIntegerValueField(event, (CGEventField)58)),
    @"field_58_source": @"SkyLight SLEventSetIntegerValueField",
    @"field_58_group_value": @(gestureID),
    @"cg_timestamp": event == NULL ? @0 : @(CGEventGetTimestamp(event)),
    @"flags": event == NULL ? @-1 : @(CGEventGetFlags(event))
  };
}

static NSArray<NSDictionary *> *CuaReleaseReports(CGPoint *points, CGEventRef *events,
                                                 int64_t gestureID) {
  NSMutableArray *reports = [NSMutableArray arrayWithCapacity:kCuaSafetyReleaseCount];
  for (NSUInteger index = 0; index < kCuaSafetyReleaseCount; index++) {
    CuaRecipeStep step = { CuaUp, points[index], 3, 1, 100, 0 };
    [reports addObject:CuaEventReport(step, events[index], gestureID)];
  }
  return reports;
}

static void ReleaseEventArray(CGEventRef *events, NSUInteger count) {
  if (events == NULL) return;
  for (NSUInteger index = 0; index < count; index++) {
    if (events[index] != NULL) CFRelease(events[index]);
    events[index] = NULL;
  }
}

static NSDictionary *RecipeSelfTestFailure(NSString *error) {
  return @{
    @"mode": @"self-test", @"offline": @YES, @"passed": @NO, @"error": error ?: @"self-test failed",
    @"window_discovery_called": @NO, @"target_owner_lookup_called": @NO,
    @"runtime_identity_queries_called": @NO, @"runtime_execute_authorized": @NO,
    @"screen_sampling_called": @NO, @"display_query_called": @NO,
    @"input_post_called": @NO, @"global_post_called": @NO,
    @"activation_called": @NO, @"cursor_warp_called": @NO, @"post_count": @0
  };
}

// 使用固定假 PID/window 离线验证 Native 事件、公开时间戳和释放队列；此处没有输入投递。
static NSDictionary *RunNativeRecipeSelfTest(CGEventSetWindowLocationFunction setLocation) {
  CuaRecipeStep steps[kCuaNativeRecipeEventCount] = { 0 };
  CGPoint start = CGPointMake(123, 456), end = CGPointMake(234, 567);
  NSUInteger eventCount = BuildNativeCuaRecipe(start, end, steps, kCuaNativeRecipeEventCount);
  CGPoint releasePoints[kCuaSafetyReleaseCount] = { 0 };
  NSUInteger releaseCount = BuildNativeSafetyReleasePoints(start, end,
    releasePoints, kCuaSafetyReleaseCount);
  CGEventRef events[kCuaNativeRecipeEventCount] = { NULL };
  CGEventRef releases[kCuaSafetyReleaseCount] = { NULL };
  BOOL built = setLocation != NULL && eventCount == kCuaNativeRecipeEventCount &&
    releaseCount == kCuaSafetyReleaseCount;
  for (NSUInteger index = 0; built && index < eventCount; index++) {
    events[index] = CreateNativeCuaEvent(steps[index], 424242, 525252,
      12, 33, 0, setLocation);
    built = events[index] != NULL;
  }
  for (NSUInteger index = 0; built && index < releaseCount; index++) {
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 0, 0, 0 };
    releases[index] = CreateNativeCuaEvent(release, 424242, 525252,
      12, 33, 0, setLocation);
    built = releases[index] != NULL;
  }
  BOOL timestampsMatch = built && StampNativeEvents(events, eventCount,
    releases, releaseCount, (CGEventTimestamp)kSelfTestGestureID);
  BOOL identityMatch = built && timestampsMatch;
  uint64_t previousTimestamp = 0;
  NSMutableArray *eventReports = [NSMutableArray arrayWithCapacity:eventCount];
  NSMutableArray *releaseReports = [NSMutableArray arrayWithCapacity:releaseCount];
  for (NSUInteger index = 0; index < eventCount; index++) {
    NSEvent *nativeEvent = events[index] == NULL ? nil : [NSEvent eventWithCGEvent:events[index]];
    uint64_t timestamp = events[index] == NULL ? 0 : CGEventGetTimestamp(events[index]);
    identityMatch = identityMatch && events[index] != NULL && nativeEvent != nil &&
      nativeEvent.windowNumber == 525252 && CGEventGetType(events[index]) == CuaEventType(steps[index].kind) &&
      CGEventGetIntegerValueField(events[index], kCGEventTargetUnixProcessID) == 424242 &&
      CGEventGetIntegerValueField(events[index], kCGMouseEventWindowUnderMousePointer) == 525252 &&
      CGEventGetIntegerValueField(events[index], kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 525252 &&
      timestamp > previousTimestamp;
    previousTimestamp = timestamp;
    [eventReports addObject:NativeEventReport(steps[index], events[index], 424242, 525252, NO)];
  }
  for (NSUInteger index = 0; index < releaseCount; index++) {
    NSEvent *nativeRelease = releases[index] == NULL ? nil : [NSEvent eventWithCGEvent:releases[index]];
    uint64_t timestamp = releases[index] == NULL ? 0 : CGEventGetTimestamp(releases[index]);
    identityMatch = identityMatch && releases[index] != NULL && nativeRelease != nil &&
      nativeRelease.windowNumber == 525252 && CGEventGetType(releases[index]) == kCGEventLeftMouseUp &&
      CGEventGetIntegerValueField(releases[index], kCGEventTargetUnixProcessID) == 424242 &&
      CGEventGetIntegerValueField(releases[index], kCGMouseEventWindowUnderMousePointer) == 525252 &&
      CGEventGetIntegerValueField(releases[index], kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 525252 &&
      timestamp > previousTimestamp;
    previousTimestamp = timestamp;
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 0, 0, 0 };
    [releaseReports addObject:NativeEventReport(release, releases[index], 424242, 525252, YES)];
  }
  NSDictionary *result = @{
    @"passed": @(built && timestampsMatch && identityMatch),
    @"recipe": @"native_nsevent_15_event_drag",
    @"event_count": @(eventCount), @"safety_release_count": @(releaseCount),
    @"route": @"CGEventPostToPid(pid,event)", @"post_count": @0,
    @"receiver_pid_fixture": @424242, @"receiver_window_fixture": @525252,
    @"uses_nsevent_constructor": @YES,
    @"window_and_pid_match": @(identityMatch),
    @"timestamps_strictly_increasing": @(timestampsMatch && identityMatch),
    @"events": eventReports, @"safety_releases": releaseReports
  };
  ReleaseEventArray(events, kCuaNativeRecipeEventCount);
  ReleaseEventArray(releases, kCuaSafetyReleaseCount);
  return result;
}

// 固定 tap 样本和动态 owner fixture 只构造事件；这里不读取桌面身份或投递输入。
static NSDictionary *RunSkyObservedRecipeSelfTest(CGEventSetWindowLocationFunction setLocation) {
  CGRect displays[] = { CGRectMake(-2560, -900, 2560, 1440), CGRectMake(0, 0, 1920, 1080) };
  CGRect target = CGRectMake(2, 33, 508, 949);
  CGPoint primer = CGPointZero, start = CGPointMake(432, 833), end = CGPointMake(432, 333);
  BOOL primerValid = ComputeOffscreenPrimer(displays, 2, target, &primer);
  CuaRecipeStep steps[kCuaSkyObservedEventCount] = { 0 };
  NSUInteger eventCount = primerValid
    ? BuildSkyObservedCuaRecipe(start, end, primer, steps, kCuaSkyObservedEventCount) : 0;
  CGPoint releasePoints[kCuaSkyObservedCoreSafetyReleaseCount] = { 0 };
  NSUInteger releaseCount = BuildSkyObservedSafetyReleasePoints(start, end, releasePoints,
    kCuaSkyObservedCoreSafetyReleaseCount);
  CGEventRef events[kCuaSkyObservedEventCount] = { NULL };
  CGEventRef releases[kCuaSkyObservedCoreSafetyReleaseCount] = { NULL };
  BOOL built = setLocation != NULL && eventCount == kCuaSkyObservedEventCount &&
    releaseCount == kCuaSkyObservedCoreSafetyReleaseCount;
  for (NSUInteger index = 0; built && index < eventCount; index++) {
    events[index] = CreateSkyObservedNativeEvent(steps[index], 424242, 525252,
      (int)kSkyObservedOwnerConnectionFixture, setLocation);
    built = events[index] != NULL;
  }
  for (NSUInteger index = 0; built && index < releaseCount; index++) {
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
    releases[index] = CreateSkyObservedNativeEvent(release, 424242, 525252,
      (int)kSkyObservedOwnerConnectionFixture, setLocation);
    built = releases[index] != NULL;
  }
  BOOL timestampsMatch = built && StampNativeEvents(events, eventCount, releases,
    releaseCount, (CGEventTimestamp)kSelfTestGestureID);
  BOOL fieldsMatch = built && timestampsMatch;
  uint64_t previousTimestamp = 0;
  NSMutableArray *eventReports = [NSMutableArray arrayWithCapacity:eventCount];
  NSMutableArray *releaseReports = [NSMutableArray arrayWithCapacity:releaseCount];
  for (NSUInteger index = 0; index < eventCount; index++) {
    CGEventRef event = events[index];
    NSEvent *readback = event == NULL ? nil : [NSEvent eventWithCGEvent:event];
    uint64_t timestamp = event == NULL ? 0 : CGEventGetTimestamp(event);
    fieldsMatch = fieldsMatch && event != NULL && readback != nil && readback.windowNumber == 525252 &&
      CGEventGetType(event) == CuaEventType(steps[index].kind) &&
      CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) == 424242 &&
      CGEventGetIntegerValueField(event, kCGMouseEventNumber) == steps[index].eventNumber &&
      CGEventGetIntegerValueField(event, kCGMouseEventClickState) == steps[index].clickState &&
      CGEventGetIntegerValueField(event, (CGEventField)51) == 525252 &&
      CGEventGetIntegerValueField(event, (CGEventField)52) == kSkyObservedOwnerConnectionFixture &&
      CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer) == 525252 &&
      CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 525252 &&
      CGEventGetDoubleValueField(event, kCGMouseEventPressure) == 1.0 &&
      CGEventGetIntegerValueField(event, kCGMouseEventSubtype) == 3 &&
      CGEventGetFlags(event) == 0 && timestamp > previousTimestamp;
    previousTimestamp = timestamp;
    [eventReports addObject:SkyObservedEventReport(steps[index], event, 424242, 525252, NO)];
  }
  for (NSUInteger index = 0; index < releaseCount; index++) {
    CGEventRef event = releases[index];
    uint64_t timestamp = event == NULL ? 0 : CGEventGetTimestamp(event);
    fieldsMatch = fieldsMatch && event != NULL && CGEventGetType(event) == kCGEventLeftMouseUp &&
      CGEventGetIntegerValueField(event, kCGMouseEventClickState) == 1 &&
      CGEventGetIntegerValueField(event, (CGEventField)52) == kSkyObservedOwnerConnectionFixture &&
      CGEventGetDoubleValueField(event, kCGMouseEventPressure) == 1.0 &&
      CGEventGetIntegerValueField(event, kCGMouseEventSubtype) == 3 &&
      CGEventGetFlags(event) == 0 && timestamp > previousTimestamp;
    previousTimestamp = timestamp;
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
    [releaseReports addObject:SkyObservedEventReport(release, event, 424242, 525252, YES)];
  }
  BOOL zeroDistanceDrag = eventCount == kCuaSkyObservedEventCount &&
    CGPointEqualToPoint(steps[3].point, steps[4].point);
  BOOL primerOutsideAllDisplays = primerValid && !CGRectContainsPoint(target, primer);
  for (NSUInteger index = 0; primerOutsideAllDisplays && index < 2; index++)
    primerOutsideAllDisplays = !CGRectContainsPoint(displays[index], primer);
  BOOL releasePointsMatch = releaseCount == kCuaSkyObservedCoreSafetyReleaseCount &&
    CGPointEqualToPoint(releasePoints[0], start) && CGPointEqualToPoint(releasePoints[1], start) &&
    CGPointEqualToPoint(releasePoints[2], steps[5].point) && CGPointEqualToPoint(releasePoints[3], end);
  NSDictionary *result = @{
    @"offline": @YES, @"passed": @(built && timestampsMatch && fieldsMatch && primerOutsideAllDisplays &&
      zeroDistanceDrag && releasePointsMatch),
    @"recipe": @"sky_observed_8_event_drag",
    @"route": @"CGEventPostToPid(pid,event)",
    @"event_number_policy": @"fixed observed relative trace replay values; not a universal requirement",
    @"delay_policy": @"fixed 30ms between posts as an experiment setting, not inferred from capture; 300ms after up",
    @"timestamp_policy": @"offline fixture stamps only; live path sets current monotonic time immediately before each post",
    @"event_count": @(eventCount), @"core_event_count": @5,
    @"receiver_pid_fixture": @424242, @"receiver_window_fixture": @525252,
    @"owner_connection_fixture": @(kSkyObservedOwnerConnectionFixture),
    @"uses_nsevent_constructor": @YES, @"uses_skylight_raw_setter": @NO,
    @"window_location_argument_semantics": @"screen-space; same global point as CGEvent location",
    @"nsevent_location_in_window_semantics": @"AppKit eventWithCGEvent readback only; offline fixture does not establish live window mapping",
    @"nsevent_location_in_window_readback_only": @YES,
    @"primer_point": PointJSON(primer),
    @"fixture_displays": DisplayBoundsJSON(displays, 2),
    @"primer_outside_all_displays_and_target": @(primerOutsideAllDisplays),
    @"zero_distance_drag_preserved": @(zeroDistanceDrag),
    @"prepared_safety_release_count": @(releaseCount + 1),
    @"core_safety_release_count": @(releaseCount),
    @"primer_release_reuses_primer_up": @YES,
    @"release_events_prebuilt": @(built && fieldsMatch),
    @"release_mapping": @[
      @{ @"after": @"core_down_start", @"location": PointJSON(releasePoints[0]) },
      @{ @"after": @"dragged_start", @"location": PointJSON(releasePoints[1]) },
      @{ @"after": @"dragged_mid", @"location": PointJSON(releasePoints[2]) },
      @{ @"after": @"dragged_end", @"location": PointJSON(releasePoints[3]) },
      @{ @"after": @"primer_down", @"reuses_event_index": @2 }
    ],
    @"events": eventReports, @"core_safety_releases": releaseReports,
    @"timestamps_strictly_increasing": @(timestampsMatch && fieldsMatch),
    @"delay_between_posts_ms": @30, @"settle_after_up_ms": @300,
    @"post_count": @0, @"input_post_called": @NO,
    @"global_post_called": @NO, @"activation_called": @NO, @"cursor_warp_called": @NO
  };
  ReleaseEventArray(events, kCuaSkyObservedEventCount);
  ReleaseEventArray(releases, kCuaSkyObservedCoreSafetyReleaseCount);
  return result;
}

static BOOL CuaTargetIsUnminimizedBackgroundWindow(NSDictionary *target, pid_t pid,
                                                    NSDictionary *sample);
static BOOL CuaRuntimeTargetIsUnminimizedBackgroundWindow(NSDictionary *target,
    pid_t outerPID, pid_t runtimePID, NSDictionary *sample);

// 纯布尔前置门：目标身份、完整全局 AX、外部前台、左键释放与双次绑定必须同时成立。
static BOOL FocusNotificationPreflightAllowed(BOOL runtimeIdentityValid,
    BOOL globalAXBaselineComplete, BOOL externalFrontmost, BOOL buttonsClear,
    BOOL runtimeIdentityUnchanged, BOOL globalProtectionUnchanged) {
  return runtimeIdentityValid && globalAXBaselineComplete && externalFrontmost && buttonsClear &&
    runtimeIdentityUnchanged && globalProtectionUnchanged;
}

// 在 CGEventPostToPid 返回后立刻记录已投递事实，后续日志异常也不能让 finally 漏掉 cleanup。
static void RecordFocusNotificationPost(BOOL *postedOut, NSUInteger *postCount) {
  if (postedOut != NULL) *postedOut = YES;
  if (postCount != NULL) (*postCount)++;
}

typedef struct {
  NSUInteger postCount;
  NSUInteger corePostCount;
  NSUInteger safetyUpCount;
  BOOL downHeld;
  BOOL safetyUpAttempted;
  NSUInteger releaseIndex;
} CuaPostAccounting;

// 计算单调时间耗时；时钟不可用或倒退时返回 nil，不参与输入安全门。
static NSNumber *CuaMonotonicElapsedNanoseconds(uint64_t start, uint64_t end) {
  return start > 0 && end >= start ? @(end - start) : nil;
}

// 统一记录通知、mouse 与 safety-up 的真实 post 时间，并把配置延迟单独保留。
static NSDictionary *CuaPostTimingFields(NSArray *routes, uint64_t start, uint64_t end,
    id configuredDelayAfterMs, NSNumber *guardElapsedNs) {
  NSDictionary *previous = [routes.lastObject isKindOfClass:[NSDictionary class]]
    ? routes.lastObject : nil;
  id previousStartValue = previous[@"post_start_monotonic_ns"];
  id previousEndValue = previous[@"post_end_monotonic_ns"];
  BOOL previousStartKnown = [previousStartValue isKindOfClass:[NSNumber class]];
  BOOL previousEndKnown = [previousEndValue isKindOfClass:[NSNumber class]];
  uint64_t previousStart = previousStartKnown ? [previousStartValue unsignedLongLongValue] : 0;
  uint64_t previousEnd = previousEndKnown ? [previousEndValue unsignedLongLongValue] : 0;
  NSNumber *startInterval = start > 0 && previousStartKnown && start >= previousStart
    ? @(start - previousStart) : nil;
  NSNumber *endGap = start > 0 && previousEndKnown && start >= previousEnd
    ? @(start - previousEnd) : nil;
  return @{
    @"post_start_monotonic_ns": start > 0 ? @(start) : [NSNull null],
    @"post_end_monotonic_ns": end > 0 ? @(end) : [NSNull null],
    @"post_duration_ns": CuaMonotonicElapsedNanoseconds(start, end) ?: (id)[NSNull null],
    @"interval_from_previous_post_start_ns": startInterval ?: (id)[NSNull null],
    @"gap_since_previous_post_end_ns": endGap ?: (id)[NSNull null],
    @"configured_delay_after_ms": configuredDelayAfterMs ?: (id)[NSNull null],
    @"guard_elapsed_ns": guardElapsedNs ?: (id)[NSNull null]
  };
}

// 用固定单调时钟样本验证共用 timing 记录器，不调用任何输入 post 路径。
static NSDictionary *CuaPostTimingOfflineFixture(void) {
  NSMutableArray *records = [NSMutableArray arrayWithCapacity:3];
  NSArray<NSDictionary *> *fixtures = @[
    @{ @"event": @"application_activated", @"start": @1000000, @"end": @1001000,
       @"delay": @50, @"guard": @200 },
    @{ @"event": @"dragged", @"start": @32000000, @"end": @32002000,
       @"delay": @30, @"guard": @400 },
    @{ @"event": @"gesture_safety_release", @"start": @63000000, @"end": @63001500,
       @"delay": @0, @"guard": @900 }
  ];
  for (NSDictionary *fixture in fixtures) {
    NSMutableDictionary *record = [@{ @"event": fixture[@"event"] } mutableCopy];
    id configuredDelay = fixture[@"delay"] == [NSNull null] ? nil : fixture[@"delay"];
    [record addEntriesFromDictionary:CuaPostTimingFields(records,
      [fixture[@"start"] unsignedLongLongValue], [fixture[@"end"] unsignedLongLongValue],
      configuredDelay, fixture[@"guard"] )];
    [records addObject:record];
  }
  BOOL fixturePassed = [records[0][@"post_duration_ns"] unsignedLongLongValue] == 1000 &&
    records[0][@"interval_from_previous_post_start_ns"] == [NSNull null] &&
    [records[0][@"configured_delay_after_ms"] unsignedIntValue] == 50 &&
    [records[1][@"interval_from_previous_post_start_ns"] unsignedLongLongValue] == 31000000 &&
    [records[1][@"gap_since_previous_post_end_ns"] unsignedLongLongValue] == 30999000 &&
    [records[1][@"configured_delay_after_ms"] unsignedIntValue] == 30 &&
    [records[0][@"configured_delay_after_ms"] unsignedLongLongValue] * 1000000 !=
      [records[1][@"interval_from_previous_post_start_ns"] unsignedLongLongValue] &&
    [records[1][@"guard_elapsed_ns"] unsignedLongLongValue] == 400 &&
    [records[2][@"interval_from_previous_post_start_ns"] unsignedLongLongValue] == 31000000 &&
    [records[2][@"guard_elapsed_ns"] unsignedLongLongValue] == 900;
  return @{
    @"offline": @YES, @"real_post_called": @NO, @"post_count": @0,
    @"fixture_record_count": @(records.count), @"passed": @(fixturePassed),
    @"records": records
  };
}

// 在任何 route JSON 分配前记录投递与按键状态，异常时 finally 才能发对应安全 up。
static void RecordCuaPostFact(CuaPostAccounting *accounting, CuaRecipeStep step,
    NSUInteger eventIndex, NSUInteger draggedReleaseIndex, BOOL safetyRelease) {
  if (accounting == NULL) return;
  accounting->postCount++;
  if (safetyRelease) {
    accounting->safetyUpCount++;
    accounting->safetyUpAttempted = YES;
    accounting->downHeld = NO;
    return;
  }
  accounting->corePostCount++;
  if (step.kind == CuaPrimerDown) {
    accounting->downHeld = YES;
    accounting->releaseIndex = NSUIntegerMax;
  } else if (step.kind == CuaPrimerUp || step.kind == CuaUp) {
    accounting->downHeld = NO;
  } else if (step.kind == CuaDown) {
    accounting->downHeld = YES;
    accounting->releaseIndex = 0;
  } else if (step.kind == CuaDragged) {
    accounting->releaseIndex = draggedReleaseIndex;
  }
  (void)eventIndex;
}

// 第一条 focus notification 已调用且尚未记录 Deactivated 时，由 finally 决定是否安全 cleanup。
static BOOL FocusNotificationCleanupRequired(BOOL firstEventPosted, BOOL deactivatedPosted) {
  return firstEventPosted && !deactivatedPosted;
}

// 当前 focus-only CLI 的退出码：无投递为拒绝 2；完整安全配对为 0；其余已投递场景为 1。
static int FocusNotificationExitStatus(NSUInteger postCount, BOOL firstEventPosted,
    BOOL deactivatedPosted, BOOL researchStopped, BOOL cleanupSkipped,
    BOOL cleanupVerified, BOOL hasError) {
  if (postCount == 0) return 2;
  BOOL completedPair = postCount == 2 && firstEventPosted && deactivatedPosted &&
    !researchStopped && !cleanupSkipped && cleanupVerified && !hasError;
  return completedPair ? 0 : 1;
}

// 当前观察到保护或目标身份变化时停止研究，但仍可单独依据cleanup安全门撤销目标状态。
static BOOL FocusNotificationResearchStopRequired(BOOL protectionsUnchanged,
    BOOL hostAndRuntimeBackground, BOOL runtimeIdentityUnchanged) {
  return !protectionsUnchanged || !hostAndRuntimeBackground || !runtimeIdentityUnchanged;
}

// cleanup 与继续实验分门：只要目标身份稳定且 host/runtime 均未获焦，AX 可确认不指向目标即可撤销。
static BOOL FocusNotificationCleanupAllowed(BOOL firstEventPosted,
    BOOL hostAndRuntimeBackground, BOOL runtimeIdentityUnchanged, BOOL globalAXKnown,
    BOOL globalAXExcludesTarget) {
  return firstEventPosted && hostAndRuntimeBackground && runtimeIdentityUnchanged &&
    globalAXKnown && globalAXExcludesTarget;
}

// 离线状态机 fixture 覆盖 baseline 缺失、focus 副作用撤销与必须跳过 cleanup 的分支。
static NSDictionary *FocusNotificationOfflineFixture(void) {
  BOOL baselineMissingAllowed = FocusNotificationPreflightAllowed(YES, NO, YES, YES, YES, YES);
  BOOL cleanPreflight = FocusNotificationPreflightAllowed(YES, YES, YES, YES, YES, YES);
  BOOL cleanCleanup = FocusNotificationCleanupAllowed(YES, YES, YES, YES, YES);
  BOOL cursorChangedCleanup = FocusNotificationCleanupAllowed(YES, YES, YES, YES, YES);
  BOOL externalFocusChangedCleanup = FocusNotificationCleanupAllowed(YES, YES, YES, YES, YES);
  BOOL hostOrRuntimeCleanup = FocusNotificationCleanupAllowed(YES, NO, YES, YES, YES);
  BOOL runtimeChangedCleanup = FocusNotificationCleanupAllowed(YES, YES, NO, YES, YES);
  BOOL targetAXFocusCleanup = FocusNotificationCleanupAllowed(YES, YES, YES, YES, NO);
  BOOL unknownAXCleanup = FocusNotificationCleanupAllowed(YES, YES, YES, NO, NO);
  BOOL lateProtectionChangeStops = FocusNotificationResearchStopRequired(NO, YES, YES);
  int successfulPairExit = FocusNotificationExitStatus(2, YES, YES, NO, NO, YES, NO);
  int zeroPostExit = FocusNotificationExitStatus(0, NO, NO, YES, YES, NO, YES);
  int partialPostExit = FocusNotificationExitStatus(1, YES, NO, YES, YES, NO, YES);
  int protectionFailureExit = FocusNotificationExitStatus(2, YES, YES, YES, NO, YES, YES);
  int cleanupUnverifiedExit = FocusNotificationExitStatus(2, YES, YES, NO, NO, NO, YES);
  return @{
    @"offline": @YES, @"runtime_validation_called": @NO, @"global_ax_query_called": @NO,
    @"post_count": @0, @"input_post_called": @NO,
    @"events": @[
      @{ @"name": @"focus_returned", @"nsevent_type": @21, @"nsevent_subtype": @(-32768),
         @"raw_subtype_16": @0x8000, @"route": @"CGEventPostToPid(pid,event)" },
      @{ @"name": @"deactivated_cleanup", @"nsevent_type": @13, @"nsevent_subtype": @2,
         @"raw_subtype_16": @2, @"route": @"CGEventPostToPid(pid,event)" }
    ],
    @"decisions": @{
      @"baseline_missing": @{
        @"returned_allowed": @(baselineMissingAllowed), @"fixture_post_count": @0,
        @"cleanup_allowed": @NO, @"research_stopped": @YES
      },
      @"clean_external_background": @{
        @"returned_allowed": @(cleanPreflight), @"cleanup_allowed": @(cleanCleanup),
        @"sequence": @[@"focus_returned", @"deactivated_cleanup"],
        @"fixture_post_count": @(cleanPreflight && cleanCleanup ? 2 : 0),
        @"research_stopped": @NO
      },
      @"cursor_changed_external_focus_same": @{
        @"returned_allowed": @YES, @"cleanup_allowed": @(cursorChangedCleanup),
        @"research_stopped": @YES, @"cursor_changed": @YES,
        @"external_focus_changed": @NO, @"fixture_post_count": @(cursorChangedCleanup ? 2 : 1)
      },
      @"external_focus_changed_cursor_same": @{
        @"returned_allowed": @YES, @"cleanup_allowed": @(externalFocusChangedCleanup),
        @"research_stopped": @YES, @"cursor_changed": @NO,
        @"external_focus_changed": @YES, @"fixture_post_count": @(externalFocusChangedCleanup ? 2 : 1)
      },
      @"cleanup_preflight_protection_changed_after_return_sample": @{
        @"after_returned_sample_unchanged": @YES,
        @"cleanup_preflight_protection_changed": @YES,
        @"research_stopped": @(lateProtectionChangeStops),
        @"cleanup_allowed": @YES, @"fixture_post_count": @2
      },
      @"host_or_runtime_frontmost": @{
        @"returned_allowed": @YES, @"cleanup_allowed": @(hostOrRuntimeCleanup),
        @"fixture_post_count": @1, @"research_stopped": @YES
      },
      @"runtime_binding_changed": @{
        @"returned_allowed": @YES, @"cleanup_allowed": @(runtimeChangedCleanup),
        @"fixture_post_count": @1, @"research_stopped": @YES
      },
      @"ax_focus_target": @{
        @"returned_allowed": @YES, @"cleanup_allowed": @(targetAXFocusCleanup),
        @"fixture_post_count": @1, @"research_stopped": @YES
      },
      @"ax_focus_unknown": @{
        @"returned_allowed": @YES, @"cleanup_allowed": @(unknownAXCleanup),
        @"fixture_post_count": @1, @"research_stopped": @YES
      }
    },
    @"exit_status": @{
      @"successful_pair": @(successfulPairExit), @"zero_post_rejection": @(zeroPostExit),
      @"partial_post": @(partialPostExit), @"protection_failure": @(protectionFailureExit),
      @"cleanup_unverified": @(cleanupUnverifiedExit)
    }
  };
}

// host 激活拖动只在 Activated 已记账且保护与双绑定仍稳定时放行首个鼠标事件。
static BOOL HostActivatedSkyDragMouseGateAllowed(BOOL activatedPosted,
    BOOL protectionsUnchanged, BOOL runtimeAndHostOwnerUnchanged) {
  return activatedPosted && protectionsUnchanged && runtimeAndHostOwnerUnchanged;
}

// Activated 前只允许通过保护与双身份检查；该决策不假设首条通知已投递。
static BOOL HostActivatedSkyDragActivationPreflightAllowed(BOOL activatedAlreadyPosted,
    BOOL protectionsUnchanged, BOOL runtimeAndHostOwnerUnchanged) {
  return !activatedAlreadyPosted && protectionsUnchanged && runtimeAndHostOwnerUnchanged;
}

// 持有状态尚未释放时只允许一次已预构造的对应位置 safety up。
static BOOL HostActivatedSkyDragSafetyUpRequired(BOOL downHeld, BOOL safetyUpAttempted) {
  return downHeld && !safetyUpAttempted;
}

// 完成条件同时要求两条通知、八个核心鼠标事件及稳定的 finally cleanup 区间。
static int HostActivatedSkyDragExitStatus(NSUInteger totalPostCount,
    NSUInteger notificationPostCount, BOOL activatedPosted, NSUInteger mousePostCount,
    BOOL researchStopped, BOOL cleanupSkipped, BOOL deactivatedPosted,
    BOOL cleanupVerified, BOOL hasError) {
  if (totalPostCount == 0) return 2;
  BOOL complete = totalPostCount == 10 && notificationPostCount == 2 && activatedPosted &&
    mousePostCount == kCuaSkyObservedEventCount && deactivatedPosted &&
    !researchStopped && !cleanupSkipped && cleanupVerified && !hasError;
  return complete ? 0 : 1;
}

// ActivationPoint 必须是有限点且严格位于目标窗与每台活动显示器闭矩形之外。
static BOOL HostWindowActivationPointValid(BOOL pointAvailable, CGPoint point,
    CGRect targetRect, const CGRect *displays, size_t displayCount) {
  if (!pointAvailable || !isfinite(point.x) || !isfinite(point.y) ||
      displays == NULL || displayCount == 0 || targetRect.size.width <= 0 ||
      targetRect.size.height <= 0) return NO;
  BOOL targetContains = point.x >= CGRectGetMinX(targetRect) &&
    point.x <= CGRectGetMaxX(targetRect) && point.y >= CGRectGetMinY(targetRect) &&
    point.y <= CGRectGetMaxY(targetRect);
  if (targetContains) return NO;
  for (size_t index = 0; index < displayCount; index++) {
    CGRect display = displays[index];
    if (!isfinite(display.origin.x) || !isfinite(display.origin.y) ||
        !isfinite(display.size.width) || !isfinite(display.size.height) ||
        display.size.width <= 0 || display.size.height <= 0) return NO;
    BOOL contains = point.x >= CGRectGetMinX(display) && point.x <= CGRectGetMaxX(display) &&
      point.y >= CGRectGetMinY(display) && point.y <= CGRectGetMaxY(display);
    if (contains) return NO;
  }
  return YES;
}

// 窗口点与显示器布局必须逐次保持原始值；点变化或布局变化都关闭后续输入门。
static BOOL HostWindowActivationPointAndLayoutStable(CGPoint initialPoint, CGPoint currentPoint,
    NSArray *initialLayout, NSArray *currentLayout, CGRect targetRect,
    const CGRect *currentDisplays, size_t currentDisplayCount) {
  return initialPoint.x == currentPoint.x && initialPoint.y == currentPoint.y &&
    initialLayout != nil && [initialLayout isEqualToArray:currentLayout] &&
    HostWindowActivationPointValid(YES, currentPoint, targetRect,
      currentDisplays, currentDisplayCount);
}

// 只在成功读取有限 typed CGPoint 后输出坐标；未知或错类型一律保留 JSON null。
static NSDictionary *HostWindowActivationPointReportFields(BOOL activationPointKnown,
    CGPoint activationPoint) {
  BOOL validPoint = activationPointKnown && isfinite(activationPoint.x) &&
    isfinite(activationPoint.y);
  return @{
    @"activation_point_known": @(validPoint),
    @"activation_point": validPoint ? PointJSON(activationPoint) : (id)[NSNull null]
  };
}

// 新窗口激活通知只可在首个 move 已成功记账且该时点保护仍通过后尝试。
static BOOL HostWindowActivationGateAfterMoveAllowed(BOOL firstMovePosted,
    BOOL protectionStillPassed) {
  return firstMovePosted && protectionStillPassed;
}

// live 与离线fixture共用正常结果组装，允许通知路由缺少鼠标专属 safety_release 字段。
static NSMutableDictionary *BuildCuaRecipeReport(NSDictionary *fields,
    NSArray *eventReports, NSArray *routes, NSArray *samples,
    NSArray *globalAXGuardSamples) {
  NSMutableDictionary *report = [fields mutableCopy];
  NSArray *safeRoutes = routes ?: @[];
  NSArray *releaseRoutes = [safeRoutes filteredArrayUsingPredicate:
    [NSPredicate predicateWithFormat:@"safety_release == YES"]];
  report[@"events"] = eventReports ?: @[];
  report[@"routes"] = safeRoutes;
  report[@"samples"] = samples ?: @[];
  report[@"release_post_count"] = @(releaseRoutes.count);
  if (globalAXGuardSamples != nil)
    report[@"global_ax_guard_samples"] = globalAXGuardSamples;
  return report;
}

// 离线模拟 post 已返回后日志异常：同一状态helper必须触发一次cleanup并阻止重复投递。
static NSDictionary *FocusNotificationPostExceptionFixture(void) {
  BOOL returnedPosted = NO, deactivatedPosted = NO;
  NSUInteger postCount = 0, duplicatePostCount = 0;
  RecordFocusNotificationPost(&returnedPosted, &postCount);
  BOOL cleanupRequiredAfterReturnedReportException =
    FocusNotificationCleanupRequired(returnedPosted, deactivatedPosted);
  NSUInteger countAfterReturned = postCount;
  if (cleanupRequiredAfterReturnedReportException)
    RecordFocusNotificationPost(&deactivatedPosted, &postCount);
  BOOL cleanupRequiredAfterDeactivatedReportException =
    FocusNotificationCleanupRequired(returnedPosted, deactivatedPosted);
  if (cleanupRequiredAfterDeactivatedReportException) duplicatePostCount++;
  return @{
    @"offline": @YES, @"real_post_called": @NO, @"report_exception_simulated": @YES,
    @"after_returned_report_exception": @{
      @"returned_posted": @(returnedPosted),
      @"cleanup_required": @(cleanupRequiredAfterReturnedReportException),
      @"post_count": @(countAfterReturned)
    },
    @"after_deactivated_report_exception": @{
      @"deactivated_posted": @(deactivatedPosted),
      @"cleanup_required": @(cleanupRequiredAfterDeactivatedReportException),
      @"post_count": @(postCount)
    },
    @"duplicate_post_count": @(duplicatePostCount)
  };
}

// 离线复用相同前置门与cleanup决策，覆盖 ApplicationActivated 的精确配对及异常恢复。
static NSDictionary *ApplicationActivationNotificationFixture(void) {
  CuaRuntimeTargetSpec fixtureTarget = {
    .outerPID = 424242, .outerWindowID = 525252,
    .runtimePID = 434343, .runtimeWindowID = 535353
  };
  BOOL preflightAllowed = FocusNotificationPreflightAllowed(YES, YES, YES, YES, YES, YES);
  BOOL cleanupAllowed = FocusNotificationCleanupAllowed(YES, YES, YES, YES, YES);
  BOOL protectionChangeStops = FocusNotificationResearchStopRequired(NO, YES, YES);
  BOOL targetFrontmostStops = FocusNotificationResearchStopRequired(YES, NO, YES);
  BOOL targetFrontmostCleanup = FocusNotificationCleanupAllowed(YES, NO, YES, YES, YES);
  BOOL externalAppChangeStops = FocusNotificationResearchStopRequired(NO, YES, YES);
  BOOL targetAXCleanup = FocusNotificationCleanupAllowed(YES, YES, YES, YES, NO);
  BOOL unknownAXCleanup = FocusNotificationCleanupAllowed(YES, YES, YES, NO, NO);
  BOOL targetAXStops = !targetAXCleanup;
  BOOL unknownAXStops = !unknownAXCleanup;
  BOOL activatedPosted = NO, deactivatedPosted = NO;
  NSUInteger postCount = 0;
  RecordFocusNotificationPost(&activatedPosted, &postCount);
  BOOL cleanupAfterActivationException =
    FocusNotificationCleanupRequired(activatedPosted, deactivatedPosted);
  if (cleanupAfterActivationException)
    RecordFocusNotificationPost(&deactivatedPosted, &postCount);
  return @{
    @"offline": @YES, @"runtime_validation_called": @NO, @"global_ax_query_called": @NO,
    @"post_count": @0, @"input_post_called": @NO,
    @"receiver_layers": @{
      @"host": @{@"pid": @(FocusNotificationReceiverPID(&fixtureTarget,
        CuaApplicationActivationHost)), @"window_id": @(FocusNotificationReceiverWindowID(
        &fixtureTarget, CuaApplicationActivationHost))},
      @"runtime": @{@"pid": @(FocusNotificationReceiverPID(&fixtureTarget,
        CuaApplicationActivationRuntime)), @"window_id": @(FocusNotificationReceiverWindowID(
        &fixtureTarget, CuaApplicationActivationRuntime))}
    },
    @"events": @[
      @{@"name": @"application_activated", @"nsevent_type": @13,
        @"nsevent_subtype": @1, @"raw_subtype_16": @1},
      @{@"name": @"deactivated_cleanup", @"nsevent_type": @13,
        @"nsevent_subtype": @2, @"raw_subtype_16": @2}
    ],
    @"decisions": @{
      @"clean_external_background": @{
        @"activated_allowed": @(preflightAllowed), @"cleanup_allowed": @(cleanupAllowed),
        @"sequence": @[@"application_activated", @"deactivated_cleanup"],
        @"fixture_post_count": @(preflightAllowed && cleanupAllowed ? 2 : 0),
        @"research_stopped": @NO
      },
      @"after_activation_protection_change": @{
        @"activated_posted": @YES,
        @"research_stopped": @(protectionChangeStops), @"cleanup_allowed": @(cleanupAllowed),
        @"fixture_post_count": @2
      },
      @"after_activation_external_app_change": @{
        @"activated_posted": @YES, @"research_stopped": @(externalAppChangeStops),
        @"cleanup_allowed": @(cleanupAllowed), @"fixture_post_count": @2
      },
      @"after_activation_target_frontmost": @{
        @"research_stopped": @(targetFrontmostStops),
        @"cleanup_allowed": @(targetFrontmostCleanup), @"fixture_post_count": @1
      },
      @"after_activation_ax_focus_target": @{
        @"research_stopped": @(targetAXStops), @"cleanup_allowed": @(targetAXCleanup),
        @"fixture_post_count": @1
      },
      @"after_activation_ax_unknown": @{
        @"research_stopped": @(unknownAXStops), @"cleanup_allowed": @(unknownAXCleanup),
        @"fixture_post_count": @1
      },
      @"after_activation_exception": @{
        @"cleanup_required": @(cleanupAfterActivationException),
        @"activated_posted": @(activatedPosted), @"deactivated_posted": @(deactivatedPosted),
        @"post_count": @(postCount)
      }
    }
  };
}

static NSDictionary *CreateFocusNotificationEvent(NSString *name, NSEventType type,
    NSEventSubtype subtype, CGEventRef *eventOut);
static NSDictionary *HostWindowActivationEventReport(NSString *name,
    NSDictionary *record, NSInteger windowID, CGPoint screenPoint, CGRect frame);
static BOOL HostWindowActivationEventsValid(NSArray<NSDictionary *> *events,
    NSInteger windowID, CGPoint point);
static BOOL CuaExtractValidatedActivationPoint(NSDictionary *binding, CGPoint *pointOut);

// 离线构造同一八事件 Sky batch 与 safety up，并复用生产门函数模拟中断与 finally cleanup。
static NSDictionary *HostActivatedSkyDragOfflineFixture(void) {
  const pid_t hostPID = 424242, runtimePID = 434343;
  const int hostWindowID = 525252, runtimeWindowID = 535353;
  CuaRuntimeTargetSpec fixtureTarget = {
    .outerPID = hostPID, .outerWindowID = hostWindowID,
    .runtimePID = runtimePID, .runtimeWindowID = runtimeWindowID
  };
  CGRect displays[] = { CGRectMake(-2560, -900, 2560, 1440), CGRectMake(0, 0, 1920, 1080) };
  CGRect targetRect = CGRectMake(2, 33, 508, 949);
  CGPoint start = CGPointMake(kRuntimeDragStartX, kRuntimeDragStartY);
  CGPoint end = CGPointMake(kRuntimeDragEndX, kRuntimeDragEndY);
  CGPoint primer = CGPointZero;
  BOOL primerValid = ComputeOffscreenPrimer(displays, 2, targetRect, &primer);
  CuaRecipeStep steps[kCuaRecipeEventCount] = { 0 };
  NSUInteger eventCount = primerValid
    ? BuildSkyObservedCuaRecipe(start, end, primer, steps, kCuaRecipeEventCount) : 0;
  CGPoint releasePoints[kCuaSkyObservedCoreSafetyReleaseCount] = { 0 };
  NSUInteger releaseCount = BuildSkyObservedSafetyReleasePoints(start, end, releasePoints,
    kCuaSkyObservedCoreSafetyReleaseCount);
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  CGEventRef candidate[kCuaSkyObservedEventCount] = { NULL };
  CGEventRef releases[kCuaSkyObservedCoreSafetyReleaseCount] = { NULL };
  BOOL built = setLocation != NULL && eventCount == kCuaSkyObservedEventCount &&
    releaseCount == kCuaSkyObservedCoreSafetyReleaseCount;
  for (NSUInteger index = 0; built && index < eventCount; index++) {
    candidate[index] = CreateSkyObservedNativeEvent(steps[index], hostPID, hostWindowID,
      (int)kSkyObservedOwnerConnectionFixture, setLocation);
    built = candidate[index] != NULL;
  }
  for (NSUInteger index = 0; built && index < releaseCount; index++) {
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
    releases[index] = CreateSkyObservedNativeEvent(release, hostPID, hostWindowID,
      (int)kSkyObservedOwnerConnectionFixture, setLocation);
    built = releases[index] != NULL;
  }
  BOOL timestampsMatch = built && StampNativeEvents(candidate, eventCount, releases,
    releaseCount, (CGEventTimestamp)kSelfTestGestureID);
  NSMutableArray *mousePlan = [NSMutableArray arrayWithCapacity:eventCount];
  BOOL fieldsMatch = timestampsMatch;
  for (NSUInteger index = 0; index < eventCount; index++) {
    CGEventRef event = candidate[index];
    [mousePlan addObject:SkyObservedEventReport(steps[index], event, hostPID, hostWindowID, NO)];
    fieldsMatch = fieldsMatch && event != NULL &&
      CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) == hostPID &&
      CGEventGetIntegerValueField(event, (CGEventField)51) == hostWindowID &&
      CGEventGetIntegerValueField(event, (CGEventField)52) == kSkyObservedOwnerConnectionFixture &&
      CGEventGetIntegerValueField(event, kCGMouseEventClickState) == steps[index].clickState;
  }
  NSMutableArray *releaseReports = [NSMutableArray arrayWithCapacity:releaseCount];
  for (NSUInteger index = 0; index < releaseCount; index++) {
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
    [releaseReports addObject:SkyObservedEventReport(release, releases[index],
      hostPID, hostWindowID, YES)];
  }
  CGEventRef activatedEvent = NULL, deactivatedEvent = NULL;
  NSDictionary *activatedBuild = CreateFocusNotificationEvent(@"application_activated",
    NSEventTypeAppKitDefined, (NSEventSubtype)1, &activatedEvent);
  NSDictionary *deactivatedBuild = CreateFocusNotificationEvent(@"deactivated_cleanup",
    NSEventTypeAppKitDefined, (NSEventSubtype)2, &deactivatedEvent);
  NSArray *notifications = @[
    @{ @"name": @"application_activated", @"nsevent_type": activatedBuild[@"nsevent_type"] ?: @13,
       @"nsevent_subtype": activatedBuild[@"nsevent_subtype"] ?: @1 },
    @{ @"name": @"deactivated_cleanup", @"nsevent_type": deactivatedBuild[@"nsevent_type"] ?: @13,
       @"nsevent_subtype": deactivatedBuild[@"nsevent_subtype"] ?: @2 }
  ];

  BOOL activatedPosted = NO, deactivatedPosted = NO;
  NSUInteger notificationPostCount = 0;
  CuaPostAccounting successAccounting = { 0 };
  RecordFocusNotificationPost(&activatedPosted, &notificationPostCount);
  NSMutableArray *successOrder = [NSMutableArray arrayWithObject:@"application_activated"];
  for (NSUInteger index = 0; index < eventCount; index++) {
    RecordCuaPostFact(&successAccounting, steps[index], index,
      index >= 3 ? index - 3 : 0, NO);
    [successOrder addObject:CuaKindName(steps[index].kind)];
  }
  RecordFocusNotificationPost(&deactivatedPosted, &notificationPostCount);
  [successOrder addObject:@"deactivated_cleanup"];
  NSMutableArray *sharedRoutes = [NSMutableArray arrayWithObject:@{
    @"event": @"application_activated", @"receiver_layer": @"host"
  }];
  [sharedRoutes addObjectsFromArray:mousePlan];
  [sharedRoutes addObject:@{@"event": @"deactivated_cleanup", @"receiver_layer": @"host"}];
  NSArray *fixtureGuardSamples = @[@{@"stage": @"after_host_application_activated_50ms"}];
  NSDictionary *fixtureReportFields = @{
    @"mode": @"host-activated-sky-drag-live", @"receiver_layer": @"host",
    @"post_count": @10
  };
  NSMutableDictionary *normalReport = BuildCuaRecipeReport(fixtureReportFields,
    mousePlan, sharedRoutes, @[], fixtureGuardSamples);
  NSDictionary *normalReportSummary = @{
    @"receiver_layer": normalReport[@"receiver_layer"],
    @"event_count": @([normalReport[@"events"] count]),
    @"route_count": @([normalReport[@"routes"] count]),
    @"post_order": [normalReport[@"routes"] valueForKey:@"event"],
    @"release_post_count": normalReport[@"release_post_count"],
    @"global_ax_guard_samples_preserved": @(
      [normalReport[@"global_ax_guard_samples"] isEqualToArray:fixtureGuardSamples])
  };
  NSUInteger successTotal = notificationPostCount + successAccounting.postCount;
  int successExit = HostActivatedSkyDragExitStatus(successTotal, notificationPostCount,
    activatedPosted, successAccounting.corePostCount, NO, NO, deactivatedPosted, YES, NO);

  CuaPostAccounting heldAccounting = { 0 };
  BOOL heldActivatedPosted = NO, heldDeactivatedPosted = NO;
  NSUInteger heldNotificationCount = 0;
  RecordFocusNotificationPost(&heldActivatedPosted, &heldNotificationCount);
  RecordCuaPostFact(&heldAccounting, steps[0], 0, 0, NO);
  RecordCuaPostFact(&heldAccounting, steps[1], 1, 0, NO);
  BOOL heldSafetyRequired = HostActivatedSkyDragSafetyUpRequired(
    heldAccounting.downHeld, heldAccounting.safetyUpAttempted);
  if (heldSafetyRequired) RecordCuaPostFact(&heldAccounting, steps[2], 2, 0, YES);
  BOOL heldCleanupAllowed = FocusNotificationCleanupAllowed(
    heldActivatedPosted, YES, YES, YES, YES);
  if (heldCleanupAllowed) RecordFocusNotificationPost(&heldDeactivatedPosted, &heldNotificationCount);
  int heldExit = HostActivatedSkyDragExitStatus(
    heldNotificationCount + heldAccounting.postCount, heldNotificationCount,
    heldActivatedPosted, heldAccounting.corePostCount, YES, NO,
    heldDeactivatedPosted, YES, YES);

  BOOL unsafeCleanupAllowed = FocusNotificationCleanupAllowed(YES, NO, YES, YES, YES);
  BOOL activationPreflightAllowed = HostActivatedSkyDragActivationPreflightAllowed(NO, YES, YES);
  BOOL activationAlreadyPostedRejected =
    !HostActivatedSkyDragActivationPreflightAllowed(YES, YES, YES);
  BOOL activationProtectionFailureRejected =
    !HostActivatedSkyDragActivationPreflightAllowed(NO, NO, YES);
  BOOL fixtureActivatedPosted = NO;
  NSUInteger fixtureActivationNotificationCount = 0;
  if (activationPreflightAllowed)
    RecordFocusNotificationPost(&fixtureActivatedPosted, &fixtureActivationNotificationCount);
  BOOL failedGateActivatedPosted = NO;
  NSUInteger failedGateNotificationCount = 0;
  if (HostActivatedSkyDragActivationPreflightAllowed(NO, NO, YES))
    RecordFocusNotificationPost(&failedGateActivatedPosted, &failedGateNotificationCount);
  BOOL axChangeAllowsMouse = HostActivatedSkyDragMouseGateAllowed(YES, NO, YES);
  BOOL axChangeCleanupAllowed = FocusNotificationCleanupAllowed(YES, YES, YES, YES, YES);
  BOOL loggerActivatedPosted = NO, loggerDeactivatedPosted = NO;
  NSUInteger loggerNotificationCount = 0;
  RecordFocusNotificationPost(&loggerActivatedPosted, &loggerNotificationCount);
  BOOL loggerCleanupRequired = FocusNotificationCleanupRequired(loggerActivatedPosted,
    loggerDeactivatedPosted);
  if (loggerCleanupRequired)
    RecordFocusNotificationPost(&loggerDeactivatedPosted, &loggerNotificationCount);

  // 模拟 mouse route 已返回但其日志异常：outer accounting 仍须触发 safety up 与 Deactivated。
  CuaPostAccounting mouseLoggerAccounting = { .releaseIndex = 0 };
  BOOL mouseLoggerActivatedPosted = NO, mouseLoggerDeactivatedPosted = NO;
  NSUInteger mouseLoggerNotificationCount = 0;
  RecordFocusNotificationPost(&mouseLoggerActivatedPosted, &mouseLoggerNotificationCount);
  RecordCuaPostFact(&mouseLoggerAccounting, steps[1], 1, 0, NO);
  BOOL mouseLoggerSafetyRequired = HostActivatedSkyDragSafetyUpRequired(
    mouseLoggerAccounting.downHeld, mouseLoggerAccounting.safetyUpAttempted);
  if (mouseLoggerSafetyRequired)
    RecordCuaPostFact(&mouseLoggerAccounting, steps[2], 2, 0, YES);
  if (FocusNotificationCleanupRequired(mouseLoggerActivatedPosted,
      mouseLoggerDeactivatedPosted))
    RecordFocusNotificationPost(&mouseLoggerDeactivatedPosted, &mouseLoggerNotificationCount);
  NSUInteger mouseLoggerTotal = mouseLoggerNotificationCount + mouseLoggerAccounting.postCount;
  int mouseLoggerExit = HostActivatedSkyDragExitStatus(mouseLoggerTotal,
    mouseLoggerNotificationCount, mouseLoggerActivatedPosted,
    mouseLoggerAccounting.corePostCount, YES, NO, mouseLoggerDeactivatedPosted, YES, YES);

  NSDictionary *fixture = @{
    @"offline": @YES, @"runtime_validation_called": @NO, @"global_ax_query_called": @NO,
    @"post_count": @0, @"notification_post_count": @0, @"mouse_post_count": @0,
    @"total_post_count": @0, @"receiver_layer": @"host",
    @"receiver_layers": @{
      @"host": @{
        @"pid": @(FocusNotificationReceiverPID(&fixtureTarget, CuaHostActivatedSkyDrag)),
        @"window_id": @(FocusNotificationReceiverWindowID(&fixtureTarget, CuaHostActivatedSkyDrag))
      },
      @"runtime": @{
        @"pid": @(FocusNotificationReceiverPID(&fixtureTarget, CuaApplicationActivationRuntime)),
        @"window_id": @(FocusNotificationReceiverWindowID(
          &fixtureTarget, CuaApplicationActivationRuntime))
      }
    },
    @"notifications": notifications, @"mouse_plan": mousePlan,
    @"primer_point": PointJSON(primer), @"safety_release_plan": releaseReports,
    @"prebuilt_event_count": @(eventCount), @"prebuilt_safety_up_count": @(releaseCount + 1),
    @"prebuilt_events_valid_for_host_owner": @(built && fieldsMatch && primerValid &&
      activatedEvent != NULL && deactivatedEvent != NULL),
    @"prebuilt_batch_is_reused_by_execution_path": @YES,
    @"report_fixture": @{
      @"offline": @YES, @"post_count": @0,
      @"normal_report_built": @(normalReport != nil),
      @"normal_report": normalReportSummary
    },
    @"success": @{
      @"notification_post_count": @(notificationPostCount),
      @"mouse_post_count": @(successAccounting.corePostCount),
      @"safety_up_count": @(successAccounting.safetyUpCount),
      @"total_post_count": @(successTotal), @"exit_status": @(successExit),
      @"post_order": successOrder
    },
    @"decisions": @{
      @"activation_gate_failed": @{
        @"activation_preflight_allowed": @(HostActivatedSkyDragActivationPreflightAllowed(NO, NO, YES)),
        @"activated_posted": @(failedGateActivatedPosted),
        @"notification_post_count": @(failedGateNotificationCount),
        @"mouse_post_count": @0, @"exit_status": @2
      },
      @"activation_preflight_initial_false": @{
        @"activated_already_posted": @NO,
        @"preflight_allowed": @(activationPreflightAllowed),
        @"already_posted_rejected": @(activationAlreadyPostedRejected),
        @"protection_failure_rejected": @(activationProtectionFailureRejected),
        @"activated_posted": @(fixtureActivatedPosted),
        @"notification_post_count": @(fixtureActivationNotificationCount)
      },
      @"mid_held_exception": @{
        @"safety_up_posted": @(heldAccounting.safetyUpCount == 1),
        @"safety_up_count": @(heldAccounting.safetyUpCount),
        @"activated_posted": @(heldActivatedPosted),
        @"deactivated_posted": @(heldDeactivatedPosted), @"exit_status": @(heldExit)
      },
      @"unsafe_target_skips_deactivated": @{
        @"cleanup_skipped": @(!unsafeCleanupAllowed), @"deactivated_posted": @NO
      },
      @"global_ax_change_stops_mouse": @{
        @"research_stopped": @(!axChangeAllowsMouse), @"mouse_post_count": @0,
        @"cleanup_allowed": @(axChangeCleanupAllowed)
      },
      @"first_post_logger_exception": @{
        @"activated_posted": @(loggerActivatedPosted),
        @"cleanup_required": @(loggerCleanupRequired),
        @"deactivated_posted": @(loggerDeactivatedPosted),
        @"notification_post_count": @(loggerNotificationCount)
      },
      @"mouse_post_logger_exception": @{
        @"activated_posted": @(mouseLoggerActivatedPosted),
        @"core_mouse_post_count": @(mouseLoggerAccounting.corePostCount),
        @"safety_up_required": @(mouseLoggerSafetyRequired),
        @"safety_up_count": @(mouseLoggerAccounting.safetyUpCount),
        @"deactivated_posted": @(mouseLoggerDeactivatedPosted),
        @"notification_post_count": @(mouseLoggerNotificationCount),
        @"mouse_post_count": @(mouseLoggerAccounting.postCount),
        @"total_post_count": @(mouseLoggerTotal), @"exit_status": @(mouseLoggerExit)
      }
    }
  };
  if (activatedEvent != NULL) CFRelease(activatedEvent);
  if (deactivatedEvent != NULL) CFRelease(deactivatedEvent);
  ReleaseEventArray(candidate, kCuaSkyObservedEventCount);
  ReleaseEventArray(releases, kCuaSkyObservedCoreSafetyReleaseCount);
  return fixture;
}

// 离线复用共享 window factory、Sky core builder 和 gate/accounting 决策，精确覆盖新序列与中断清理。
static NSDictionary *HostWindowActivatedSkyDragOfflineFixture(void) {
  const pid_t hostPID = 424242;
  const int hostWindowID = 525252;
  const int ownerConnectionID = 616161;
  CGRect frame = CGRectMake(18, 33, 508, 949);
  CGRect targetRect = frame;
  CGRect displays[] = { CGRectMake(0, 0, 1920, 1080) };
  CGRect changedDisplays[] = { CGRectMake(0, 0, 1919, 1080) };
  CGPoint activationPoint = CGPointMake(-1, 983);
  CGPoint start = CGPointMake(kRuntimeDragStartX, kRuntimeDragStartY);
  CGPoint end = CGPointMake(kRuntimeDragEndX, kRuntimeDragEndY);
  BOOL pointValid = HostWindowActivationPointValid(YES, activationPoint,
    targetRect, displays, 1);
  NSArray *displayLayout = DisplayBoundsJSON(displays, 1);
  NSArray *changedLayout = DisplayBoundsJSON(changedDisplays, 1);
  BOOL displayChangeRejected = !HostWindowActivationPointAndLayoutStable(
    activationPoint, activationPoint, displayLayout, changedLayout,
    targetRect, changedDisplays, 1);
  BOOL pointChangeRejected = !HostWindowActivationPointAndLayoutStable(
    activationPoint, CGPointMake(-2, 983), displayLayout, displayLayout,
    targetRect, displays, 1);
  BOOL pointMissingRejected = !HostWindowActivationPointValid(NO, CGPointZero,
    targetRect, displays, 1);
  BOOL pointInsideDisplayRejected = !HostWindowActivationPointValid(YES,
    CGPointMake(500, 500), targetRect, displays, 1);
  NSDictionary *validPointBinding = @{
    @"runtime_validation_passed": @YES,
    @"ax_window": @{
      @"backreferences_outer": @YES,
      @"activation_point": @{
        @"read_error": @0, @"is_ax_value": @YES, @"is_cgpoint_type": @YES,
        @"point_finite": @YES, @"valid": @YES,
        @"point": PointJSON(activationPoint)
      }
    }
  };
  NSDictionary *missingPointBinding = @{
    @"runtime_validation_passed": @YES,
    @"ax_window": @{
      @"backreferences_outer": @YES,
      @"activation_point": @{
        @"read_error": @-25212, @"is_ax_value": @NO,
        @"is_cgpoint_type": @NO, @"point_finite": @NO, @"valid": @NO,
        @"point": [NSNull null]
      }
    }
  };
  NSDictionary *wrongTypeBinding = @{
    @"runtime_validation_passed": @YES,
    @"ax_window": @{
      @"backreferences_outer": @YES,
      @"activation_point": @{
        @"read_error": @0, @"is_ax_value": @YES,
        @"is_cgpoint_type": @NO, @"point_finite": @NO, @"valid": @NO,
        @"point": [NSNull null]
      }
    }
  };
  NSDictionary *nonfinitePointBinding = @{
    @"runtime_validation_passed": @YES,
    @"ax_window": @{
      @"backreferences_outer": @YES,
      @"activation_point": @{
        @"read_error": @0, @"is_ax_value": @YES, @"is_cgpoint_type": @YES,
        @"point_finite": @NO, @"valid": @NO,
        @"point": @{ @"x": @(NAN), @"y": @(983) }
      }
    }
  };
  CGPoint extractedPoint = CGPointZero;
  BOOL validTypedPointExtracted = CuaExtractValidatedActivationPoint(
    validPointBinding, &extractedPoint);
  BOOL missingTypedPointRejected = !CuaExtractValidatedActivationPoint(
    missingPointBinding, NULL);
  BOOL wrongTypedPointRejected = !CuaExtractValidatedActivationPoint(
    wrongTypeBinding, NULL);
  BOOL nonfiniteTypedPointRejected = !CuaExtractValidatedActivationPoint(
    nonfinitePointBinding, NULL);

  NSDictionary *factory = ZWA_BuildWindowActivationEvents(hostWindowID, frame,
    pointValid, activationPoint, ZWA_ResolveWindowLocationSetter());
  NSArray<NSDictionary *> *activationRecords = factory[@"events"];
  NSArray *factoryLabels = @[@"application_activated_window",
    @"activation_point_mouse_down", @"activation_point_mouse_up"];
  NSMutableArray *factoryReports = [NSMutableArray arrayWithCapacity:activationRecords.count];
  for (NSUInteger index = 0; index < activationRecords.count; index++)
    [factoryReports addObject:HostWindowActivationEventReport(factoryLabels[index],
      activationRecords[index], hostWindowID, activationPoint, frame)];
  BOOL factoryValid = pointValid && [factory[@"route"] isEqual:@"window_activation_point"] &&
    [factory[@"construction_error"] isEqual:[NSNull null]] &&
    HostWindowActivationEventsValid(activationRecords, hostWindowID, activationPoint);

  CuaRecipeStep steps[kCuaSkyObservedEventCount] = { 0 };
  NSUInteger stepCount = factoryValid
    ? BuildSkyObservedCuaRecipe(start, end, activationPoint, steps, kCuaSkyObservedEventCount) : 0;
  CGPoint releasePoints[kCuaSkyObservedCoreSafetyReleaseCount] = { 0 };
  NSUInteger releaseCount = BuildSkyObservedSafetyReleasePoints(start, end, releasePoints,
    kCuaSkyObservedCoreSafetyReleaseCount);
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  CGEventRef candidate[kCuaSkyObservedEventCount] = { NULL };
  CGEventRef releases[kCuaSkyObservedCoreSafetyReleaseCount] = { NULL };
  BOOL built = factoryValid && stepCount == kCuaSkyObservedEventCount &&
    releaseCount == kCuaSkyObservedCoreSafetyReleaseCount && setLocation != NULL;
  for (NSUInteger index = 0; built && index < stepCount; index++) {
    if (index == 1 || index == 2) {
      candidate[index] = (CGEventRef)[activationRecords[index][@"cg_event"] pointerValue];
      CFRetain(candidate[index]);
    } else {
      candidate[index] = CreateHostWindowActivatedSkyObservedEvent(steps[index], hostPID,
        hostWindowID, ownerConnectionID, frame, setLocation);
    }
    built = candidate[index] != NULL && ((index == 1 || index == 2)
      ? YES : ValidateSkyObservedPrebuiltEvent(steps[index], candidate[index],
        hostPID, hostWindowID, ownerConnectionID));
  }
  for (NSUInteger index = 0; built && index < releaseCount; index++) {
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
    releases[index] = CreateHostWindowActivatedSkyObservedEvent(release, hostPID,
      hostWindowID, ownerConnectionID, frame, setLocation);
    built = releases[index] != NULL && ValidateSkyObservedPrebuiltEvent(release,
      releases[index], hostPID, hostWindowID, ownerConnectionID);
  }

  NSMutableArray *mousePlan = [NSMutableArray arrayWithCapacity:stepCount];
  BOOL mouseFieldsMatch = built;
  for (NSUInteger index = 0; index < stepCount; index++) {
    NSDictionary *eventReport = HostWindowActivatedSkyObservedEventReport(steps[index],
      candidate[index], hostPID, hostWindowID, frame, NO);
    if (index == 1 || index == 2) {
      NSMutableDictionary *activationPointReport = [eventReport mutableCopy];
      activationPointReport[@"event"] = index == 1
        ? @"activation_point_mouse_down" : @"activation_point_mouse_up";
      activationPointReport[@"constructed_by_shared_window_activation_factory"] = @YES;
      activationPointReport[@"coordinate_policy"] = @"shared window factory stamps global minus host frame origin in the window coordinate setter";
      activationPointReport[@"window_uses_flipped_coordinates"] = @NO;
      activationPointReport[@"coordinate_policy_evidence"] = @"static Sky AX target path: bit cleared at 0x10070fac8..0x10070fafc; sendClick consumes bit at 0x100706050";
      eventReport = activationPointReport;
    }
    [mousePlan addObject:eventReport];
    mouseFieldsMatch = mouseFieldsMatch && candidate[index] != NULL &&
      CGEventGetType(candidate[index]) == CuaEventType(steps[index].kind) &&
      Near(CGEventGetLocation(candidate[index]).x, steps[index].point.x) &&
      Near(CGEventGetLocation(candidate[index]).y, steps[index].point.y);
  }
  NSMutableArray *safetyReleasePlan = [NSMutableArray arrayWithCapacity:releaseCount + 1];
  [safetyReleasePlan addObject:HostWindowActivatedSkyObservedEventReport(steps[2],
    candidate[2], hostPID, hostWindowID, frame, YES)];
  for (NSUInteger index = 0; index < releaseCount; index++) {
    CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
    [safetyReleasePlan addObject:HostWindowActivatedSkyObservedEventReport(release,
      releases[index], hostPID, hostWindowID, frame, YES)];
  }

  CGEventRef deactivatedEvent = NULL;
  NSDictionary *deactivatedBuild = CreateFocusNotificationEvent(@"deactivated_cleanup",
    NSEventTypeAppKitDefined, (NSEventSubtype)2, &deactivatedEvent);
  // 成功路径必须是 move 后先过 activation gate，再投递通知和复用窗口 down/up。
  CuaPostAccounting successAccounting = { 0 };
  BOOL activatedPosted = NO, deactivatedPosted = NO;
  NSUInteger notificationCount = 0;
  NSMutableArray *postOrder = [NSMutableArray arrayWithCapacity:10];
  BOOL preactivationMoveGuardAllowed = HostActivatedSkyDragActivationPreflightAllowed(NO, YES, YES);
  if (preactivationMoveGuardAllowed) {
    RecordCuaPostFact(&successAccounting, steps[0], 0, 0, NO);
    [postOrder addObject:@"move"];
  }
  BOOL activationGateAllowed = HostWindowActivationGateAfterMoveAllowed(
    successAccounting.postCount == 1,
    HostActivatedSkyDragActivationPreflightAllowed(NO, YES, YES));
  if (activationGateAllowed) {
    RecordFocusNotificationPost(&activatedPosted, &notificationCount);
    [postOrder addObject:@"application_activated"];
  }
  for (NSUInteger index = 1; activationGateAllowed && index < stepCount; index++) {
    RecordCuaPostFact(&successAccounting, steps[index], index,
      index >= 3 ? index - 3 : 0, NO);
    [postOrder addObject:mousePlan[index][@"event"]];
  }
  if (FocusNotificationCleanupRequired(activatedPosted, deactivatedPosted))
    RecordFocusNotificationPost(&deactivatedPosted, &notificationCount);
  if (deactivatedPosted) [postOrder addObject:@"deactivated_cleanup"];
  NSUInteger successTotal = notificationCount + successAccounting.postCount;
  int successExit = HostActivatedSkyDragExitStatus(successTotal, notificationCount,
    activatedPosted, successAccounting.corePostCount, NO, NO, deactivatedPosted, YES, NO);

  // move 已投递但激活 gate 保护失败时，notification 与 ActivationPoint pair 都保持零。
  CuaPostAccounting failedGateAccounting = { 0 };
  if (preactivationMoveGuardAllowed)
    RecordCuaPostFact(&failedGateAccounting, steps[0], 0, 0, NO);
  BOOL failedGateAllowed = HostWindowActivationGateAfterMoveAllowed(
    failedGateAccounting.postCount == 1,
    HostActivatedSkyDragActivationPreflightAllowed(NO, NO, YES));
  NSUInteger failedGateNotifications = 0;
  BOOL failedGateActivated = NO;
  if (failedGateAllowed)
    RecordFocusNotificationPost(&failedGateActivated, &failedGateNotifications);
  int failedGateExit = HostActivatedSkyDragExitStatus(
    failedGateNotifications + failedGateAccounting.postCount, failedGateNotifications,
    failedGateActivated, failedGateAccounting.corePostCount, YES, NO, NO, NO, YES);

  // down 后模拟中断，复用同批 activation-point up 完成 safety up，再由 finally 配对 Deactivated。
  CuaPostAccounting heldAccounting = { 0 };
  BOOL heldActivated = NO, heldDeactivated = NO;
  NSUInteger heldNotifications = 0;
  RecordCuaPostFact(&heldAccounting, steps[0], 0, 0, NO);
  RecordFocusNotificationPost(&heldActivated, &heldNotifications);
  RecordCuaPostFact(&heldAccounting, steps[1], 1, 0, NO);
  BOOL heldSafetyRequired = HostActivatedSkyDragSafetyUpRequired(
    heldAccounting.downHeld, heldAccounting.safetyUpAttempted);
  if (heldSafetyRequired)
    RecordCuaPostFact(&heldAccounting, steps[2], 2, 0, YES);
  if (FocusNotificationCleanupRequired(heldActivated, heldDeactivated))
    RecordFocusNotificationPost(&heldDeactivated, &heldNotifications);
  int heldExit = HostActivatedSkyDragExitStatus(heldNotifications + heldAccounting.postCount,
    heldNotifications, heldActivated, heldAccounting.corePostCount, YES, NO,
    heldDeactivated, YES, YES);

  NSMutableArray *sharedRoutes = [NSMutableArray arrayWithArray:@[
    @{ @"event": @"move", @"receiver_layer": @"host" },
    @{ @"event": @"application_activated", @"receiver_layer": @"host" }
  ]];
  for (NSUInteger index = 1; index < mousePlan.count; index++)
    [sharedRoutes addObject:mousePlan[index]];
  [sharedRoutes addObject:@{ @"event": @"deactivated_cleanup", @"receiver_layer": @"host" }];
  NSMutableDictionary *normalReport = BuildCuaRecipeReport(@{
    @"mode": @"host-window-activated-sky-drag-live", @"receiver_layer": @"host",
    @"receiver_pid": @(hostPID), @"receiver_window_id": @(hostWindowID),
    @"post_count": @10, @"activation_point": PointJSON(activationPoint),
    @"coordinate_policy": @"global CG point plus host-frame-local window stamp; flipped=false",
    @"coordinate_policy_evidence": @"static AX target construction evidence; no live bit sample"
  }, mousePlan, sharedRoutes, @[], @[@{ @"stage": @"after_activation_50ms" }]);
  NSDictionary *reportSummary = @{
    @"receiver_layer": normalReport[@"receiver_layer"],
    @"event_count": @([normalReport[@"events"] count]),
    @"route_count": @([normalReport[@"routes"] count]),
    @"post_order": [normalReport[@"routes"] valueForKey:@"event"],
    @"release_post_count": normalReport[@"release_post_count"],
    @"global_ax_guard_samples_preserved": @([normalReport[@"global_ax_guard_samples"] count] == 1)
  };

  NSDictionary *fixture = @{
    @"offline": @YES, @"runtime_validation_called": @NO, @"global_ax_query_called": @NO,
    @"post_count": @0, @"notification_post_count": @0, @"mouse_post_count": @0,
    @"receiver_layer": @"host", @"receiver_pid_fixture": @(hostPID),
    @"receiver_window_fixture": @(hostWindowID), @"activation_point": PointJSON(activationPoint),
    @"coordinate_policy": @{
      @"name": @"global CG point; local host-window stamp; flipped=false",
      @"evidence": @"static constructor addresses 0x10075dc20, 0x10075dc88, 0x10075dcbc; AX target addresses 0x10070ef14, 0x10070fac8..0x10070fafc, 0x100706050; moveMouse 0x10075e184..0x10075e230; scoped to this AX target path",
      @"frame_origin": PointJSON(frame.origin),
      @"global_start": PointJSON(start),
      @"local_start": PointJSON(CGPointMake(start.x - CGRectGetMinX(frame),
        start.y - CGRectGetMinY(frame))),
      @"global_and_local_are_distinct": @(!Near(start.x, start.x - CGRectGetMinX(frame)) ||
        !Near(start.y, start.y - CGRectGetMinY(frame)))
    },
    @"activation_display_layout": displayLayout,
    @"activation_factory": @{
      @"route": factory[@"route"] ?: @"none", @"event_count": @(factoryReports.count),
      @"events": factoryReports, @"construction_error": factory[@"construction_error"] ?: @"missing",
      @"events_validated": @(factoryValid)
    },
    @"mouse_plan": mousePlan, @"mouse_event_count": @(stepCount),
    @"safety_release_plan": safetyReleasePlan,
    @"prebuilt_event_count": @(stepCount + factoryReports.count - 2 + 1),
    @"prebuilt_safety_up_count": @(releaseCount + 1),
    @"prebuilt_batch_is_reused_by_execution_path": @YES,
    @"prebuilt_events_valid": @(built && mouseFieldsMatch && factoryValid &&
      deactivatedEvent != NULL && [deactivatedBuild[@"prebuilt"] boolValue]),
    @"report_fixture": @{
      @"offline": @YES, @"normal_report_built": @(normalReport != nil),
      @"normal_report": reportSummary,
      @"missing_point_report": HostWindowActivationPointReportFields(NO, CGPointZero),
      @"nonfinite_point_report": HostWindowActivationPointReportFields(YES,
        CGPointMake(NAN, activationPoint.y))
    },
    @"success": @{
      @"notification_post_count": @(notificationCount),
      @"mouse_post_count": @(successAccounting.corePostCount),
      @"total_post_count": @(successTotal), @"exit_status": @(successExit),
      @"post_order": postOrder
    },
    @"decisions": @{
      @"point_missing": @{@"preflight_allowed": @(!pointMissingRejected)},
      @"point_inside_display": @{@"preflight_allowed": @(!pointInsideDisplayRejected)},
      @"typed_point_metadata": @{
        @"valid_extracted": @(validTypedPointExtracted),
        @"extracted_point": PointJSON(extractedPoint),
        @"missing_rejected": @(missingTypedPointRejected),
        @"wrong_type_rejected": @(wrongTypedPointRejected),
        @"nonfinite_rejected": @(nonfiniteTypedPointRejected)
      },
      @"activation_point_changed": @{@"preflight_allowed": @(!pointChangeRejected)},
      @"display_layout_changed": @{@"activation_gate_allowed": @(!displayChangeRejected)},
      @"move_before_activation": @{
        @"preactivation_guard_allowed": @(preactivationMoveGuardAllowed),
        @"activated_posted": @NO, @"mouse_post_count": @1
      },
      @"activation_gate_fails_after_move": @{
        @"activation_preflight_allowed": @NO, @"activated_posted": @(failedGateActivated),
        @"notification_post_count": @(failedGateNotifications),
        @"mouse_post_count": @(failedGateAccounting.postCount),
        @"exit_status": @(failedGateExit)
      },
      @"held_exception_cleanup": @{
        @"safety_up_count": @(heldAccounting.safetyUpCount),
        @"deactivated_posted": @(heldDeactivated), @"exit_status": @(heldExit)
      }
    }
  };
  if (deactivatedEvent != NULL) CFRelease(deactivatedEvent);
  ZWA_ReleaseWindowActivationEvents(activationRecords);
  ReleaseEventArray(candidate, kCuaSkyObservedEventCount);
  ReleaseEventArray(releases, kCuaSkyObservedCoreSafetyReleaseCount);
  return fixture;
}

typedef struct {
  BOOL elementTypeValid;
  BOOL pidRead;
  pid_t pid;
  AXError pidError;
  BOOL roleRead;
  CFStringRef role;
  AXError roleError;
  BOOL equalsAppFocusedWindow;
  BOOL cycleDetected;
  BOOL parentQueryComplete;
  AXError parentError;
  BOOL parentTypeValid;
} CuaFocusParentNode;

typedef struct {
  BOOL terminal;
  BOOL accepted;
  NSUInteger depth;
  NSUInteger parentQueries;
  NSString *reason;
} CuaFocusParentDecision;

// 判定焦点父链；只接受同 PID、AXWindow 且与 appFocusedWindow 原引用 CFEqual 的节点。
static CuaFocusParentDecision EvaluateFocusParentNodes(const CuaFocusParentNode *nodes,
    NSUInteger nodeCount, pid_t focusedAppPID, BOOL directWindowAttempted,
    AXError directWindowError) {
  CuaFocusParentDecision result = {
    .terminal = YES, .accepted = NO, .depth = 0, .parentQueries = 0,
    .reason = @"parent_chain_unavailable"
  };
  if (nodes == NULL || nodeCount == 0) return result;

  if (directWindowAttempted && directWindowError == kAXErrorSuccess) {
    const CuaFocusParentNode node = nodes[0];
    if (!node.elementTypeValid) result.reason = @"ax_window_type_invalid";
    else if (node.cycleDetected) result.reason = @"cycle_detected";
    else if (!node.pidRead) result.reason = @"focused_app_pid_unreadable";
    else if (node.pid != focusedAppPID) result.reason = @"focused_app_pid_changed";
    else if (!node.roleRead || node.role == NULL) result.reason = @"role_unreadable";
    else if (!CFEqual(node.role, CFSTR("AXWindow"))) result.reason = @"ax_window_role_invalid";
    else if (!node.equalsAppFocusedWindow) result.reason = @"window_not_equal_to_app_focused_window";
    else {
      result.accepted = YES;
      result.reason = @"accepted_ax_window";
    }
    return result;
  }
  if (directWindowAttempted && directWindowError != kAXErrorNoValue &&
      directWindowError != kAXErrorAttributeUnsupported) {
    result.reason = @"ax_window_query_error";
    return result;
  }

  result.terminal = NO;
  result.reason = @"parent_query_pending";
  for (NSUInteger depth = 0; depth < nodeCount; depth++) {
    const CuaFocusParentNode node = nodes[depth];
    result.depth = depth;
    if (!node.elementTypeValid) {
      result.terminal = YES;
      result.reason = @"parent_type_invalid";
      return result;
    }
    if (!node.pidRead) {
      result.terminal = YES;
      result.reason = @"focused_app_pid_unreadable";
      return result;
    }
    if (node.pid != focusedAppPID) {
      result.terminal = YES;
      result.reason = @"focused_app_pid_changed";
      return result;
    }
    if (!node.roleRead || node.role == NULL) {
      result.terminal = YES;
      result.reason = @"role_unreadable";
      return result;
    }
    if (CFEqual(node.role, CFSTR("AXWindow"))) {
      result.terminal = YES;
      result.accepted = node.equalsAppFocusedWindow;
      result.reason = result.accepted ? @"accepted_parent_window" :
        @"window_not_equal_to_app_focused_window";
      return result;
    }
    if (depth >= kCuaFocusParentMaxDepth) {
      result.terminal = YES;
      result.reason = @"max_parent_depth";
      return result;
    }
    if (!node.parentQueryComplete) {
      result.terminal = NO;
      result.reason = @"parent_query_pending";
      return result;
    }
    result.parentQueries++;
    if (node.parentError == kAXErrorNoValue ||
        node.parentError == kAXErrorAttributeUnsupported) {
      result.terminal = YES;
      result.reason = @"no_parent";
      return result;
    }
    if (node.parentError != kAXErrorSuccess) {
      result.terminal = YES;
      result.reason = @"parent_query_error";
      return result;
    }
    if (!node.parentTypeValid) {
      result.terminal = YES;
      result.reason = @"parent_type_invalid";
      return result;
    }
    if (node.cycleDetected) {
      result.terminal = YES;
      result.reason = @"cycle_detected";
      return result;
    }
    if (depth + 1 >= nodeCount) {
      result.terminal = NO;
      result.reason = @"parent_query_pending";
      return result;
    }
  }
  return result;
}

// 将采样前台 PID 与随后 AX app/element PID 对照，不改变父链本身的接受规则。
static BOOL FocusParentPIDsMatchFrontmost(pid_t frontmostPID, pid_t focusedAppPID,
    AXError focusedAppPIDError, pid_t focusedElementPID, AXError focusedElementPIDError) {
  return frontmostPID > 0 && focusedAppPIDError == kAXErrorSuccess &&
    focusedElementPIDError == kAXErrorSuccess && focusedAppPID == frontmostPID &&
    focusedElementPID == frontmostPID;
}

// 用同一父链判定函数离线覆盖原引用、同 PID 路径及循环、跨进程、类型、深度和缺失分支。
static NSDictionary *RunFocusParentOfflineFixture(void) {
  CuaFocusParentNode direct = {
    .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
    .roleRead = YES, .role = CFSTR("AXWindow"), .roleError = kAXErrorSuccess,
    .equalsAppFocusedWindow = YES
  };
  CuaFocusParentNode samePIDChain[] = {
    { .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXOutline"), .roleError = kAXErrorSuccess,
      .parentQueryComplete = YES, .parentError = kAXErrorSuccess, .parentTypeValid = YES },
    { .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXGroup"), .roleError = kAXErrorSuccess,
      .parentQueryComplete = YES, .parentError = kAXErrorSuccess, .parentTypeValid = YES },
    { .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXWindow"), .roleError = kAXErrorSuccess,
      .equalsAppFocusedWindow = YES }
  };
  CuaFocusParentNode crossPID[] = {
    { .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXOutline"), .roleError = kAXErrorSuccess,
      .parentQueryComplete = YES, .parentError = kAXErrorSuccess, .parentTypeValid = YES },
    { .elementTypeValid = YES, .pidRead = YES, .pid = 8181, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXWindow"), .roleError = kAXErrorSuccess,
      .equalsAppFocusedWindow = YES }
  };
  CuaFocusParentNode cycle[] = {
    { .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXOutline"), .roleError = kAXErrorSuccess,
      .cycleDetected = YES, .parentQueryComplete = YES,
      .parentError = kAXErrorSuccess, .parentTypeValid = YES }
  };
  CuaFocusParentNode depthLimit[kCuaFocusParentMaxDepth + 1] = { 0 };
  for (NSUInteger index = 0; index <= kCuaFocusParentMaxDepth; index++) {
    depthLimit[index].elementTypeValid = YES;
    depthLimit[index].pidRead = YES;
    depthLimit[index].pid = 4242;
    depthLimit[index].pidError = kAXErrorSuccess;
    depthLimit[index].roleRead = YES;
    depthLimit[index].role = CFSTR("AXGroup");
    depthLimit[index].roleError = kAXErrorSuccess;
    if (index < kCuaFocusParentMaxDepth) {
      depthLimit[index].parentQueryComplete = YES;
      depthLimit[index].parentError = kAXErrorSuccess;
      depthLimit[index].parentTypeValid = YES;
    }
  }
  CuaFocusParentNode noWindow[] = {
    { .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXGroup"), .roleError = kAXErrorSuccess,
      .parentQueryComplete = YES, .parentError = kAXErrorNoValue, .parentTypeValid = YES }
  };
  CuaFocusParentNode invalidParent[] = {
    { .elementTypeValid = YES, .pidRead = YES, .pid = 4242, .pidError = kAXErrorSuccess,
      .roleRead = YES, .role = CFSTR("AXGroup"), .roleError = kAXErrorSuccess,
      .parentQueryComplete = YES, .parentError = kAXErrorSuccess, .parentTypeValid = NO }
  };
  CuaFocusParentDecision decisions[] = {
    EvaluateFocusParentNodes(&direct, 1, 4242, YES, kAXErrorSuccess),
    EvaluateFocusParentNodes(samePIDChain, sizeof(samePIDChain) / sizeof(samePIDChain[0]),
      4242, YES, kAXErrorNoValue),
    EvaluateFocusParentNodes(crossPID, sizeof(crossPID) / sizeof(crossPID[0]),
      4242, YES, kAXErrorNoValue),
    EvaluateFocusParentNodes(cycle, 1, 4242, YES, kAXErrorNoValue),
    EvaluateFocusParentNodes(depthLimit, kCuaFocusParentMaxDepth + 1,
      4242, YES, kAXErrorNoValue),
    EvaluateFocusParentNodes(noWindow, 1, 4242, YES, kAXErrorNoValue),
    EvaluateFocusParentNodes(invalidParent, 1, 4242, YES, kAXErrorNoValue)
  };
  NSArray *names = @[@"ax_window_direct", @"same_pid_parent_chain", @"cross_pid",
    @"cycle", @"depth_limit", @"no_window", @"parent_type_error"];
  NSMutableDictionary *cases = [NSMutableDictionary dictionaryWithCapacity:7];
  for (NSUInteger index = 0; index < sizeof(decisions) / sizeof(decisions[0]); index++) {
    CuaFocusParentDecision decision = decisions[index];
    cases[names[index]] = @{
      @"accepted": @(decision.accepted), @"reason": decision.reason,
      @"accepted_depth": decision.accepted ? @(decision.depth) : (id)[NSNull null],
      @"parent_queries": @(decision.parentQueries)
    };
  }
  BOOL matchingPIDs = FocusParentPIDsMatchFrontmost(4242, 4242, kAXErrorSuccess,
    4242, kAXErrorSuccess);
  BOOL elementPIDMismatch = FocusParentPIDsMatchFrontmost(4242, 4242, kAXErrorSuccess,
    8181, kAXErrorSuccess);
  BOOL missingFrontmostPID = FocusParentPIDsMatchFrontmost(0, 4242, kAXErrorSuccess,
    4242, kAXErrorSuccess);
  return @{
    @"offline": @YES, @"diagnostic_called": @NO, @"post_count": @0,
    @"global_focus_parent_query_called": @NO, @"cases": cases,
    @"frontmost_consistency": @{
      @"matching_pids": @(matchingPIDs),
      @"element_pid_mismatch": @(elementPIDMismatch),
      @"missing_frontmost_pid": @(missingFrontmostPID)
    }
  };
}

// 离线检查固定事件方案、原始 setter 的字段映射和释放事件，不查询或操作桌面。
static NSDictionary *RunCuaRecipeSelfTest(void) {
  CuaSkyLightRoute route = ResolveCuaSkyLightRoute();
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (route.post == NULL || route.setIntegerField == NULL || setLocation == NULL) {
    if (route.handle != NULL) dlclose(route.handle);
    return RecipeSelfTestFailure(@"SkyLight raw setter/post route 或 CGEventSetWindowLocation 不可用");
  }
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) {
    dlclose(route.handle);
    return RecipeSelfTestFailure(@"无法创建离线 HID event source");
  }

  CGRect fixtureDisplays[] = { CGRectMake(-2560, -900, 2560, 1440), CGRectMake(0, 0, 1920, 1080) };
  CGRect fakeTarget = CGRectMake(12, 33, 508, 949);
  CGPoint primer = CGPointZero;
  BOOL primerValid = ComputeOffscreenPrimer(fixtureDisplays, 2, fakeTarget, &primer);
  CGPoint start = CGPointMake(123, 456), end = CGPointMake(234, 567);
  CuaRecipeStep steps[kCuaRecipeEventCount] = { 0 };
  NSUInteger stepCount = primerValid ? BuildCuaRecipe(start, end, primer, steps, kCuaRecipeEventCount) : 0;
  CGPoint releasePoints[kCuaSafetyReleaseCount] = { 0 };
  NSUInteger releaseCount = BuildSafetyReleasePoints(start, end, releasePoints, kCuaSafetyReleaseCount);
  CGEventRef candidate[kCuaRecipeEventCount] = { NULL };
  CGEventRef releases[kCuaSafetyReleaseCount] = { NULL };
  BOOL built = stepCount == kCuaRecipeEventCount && releaseCount == kCuaSafetyReleaseCount;
  for (NSUInteger index = 0; built && index < stepCount; index++) {
    candidate[index] = CreateCuaEvent(source, steps[index], 424242, 525252,
      kSelfTestGestureID, YES, route.setIntegerField, setLocation);
    built = candidate[index] != NULL;
  }
  for (NSUInteger index = 0; built && index < releaseCount; index++) {
    releases[index] = CreateSafetyRelease(source, releasePoints[index], 424242, 525252,
      kSelfTestGestureID, YES, route.setIntegerField, setLocation);
    built = releases[index] != NULL;
  }
  if (!built) {
    ReleaseEventArray(candidate, kCuaRecipeEventCount);
    ReleaseEventArray(releases, kCuaSafetyReleaseCount);
    CFRelease(source);
    dlclose(route.handle);
    return RecipeSelfTestFailure(@"离线配方或安全释放事件构造失败");
  }

  NSMutableArray *eventReports = [NSMutableArray arrayWithCapacity:stepCount];
  BOOL fieldsMatch = YES;
  for (NSUInteger index = 0; index < stepCount; index++) {
    CGEventRef event = candidate[index];
    [eventReports addObject:CuaEventReport(steps[index], event, kSelfTestGestureID)];
    fieldsMatch = fieldsMatch &&
      CGEventGetIntegerValueField(event, (CGEventField)0) == steps[index].phase &&
      CGEventGetIntegerValueField(event, (CGEventField)1) == steps[index].clickState &&
      CGEventGetIntegerValueField(event, (CGEventField)3) == 0 &&
      CGEventGetIntegerValueField(event, (CGEventField)7) == CuaSubtype(steps[index].kind) &&
      CGEventGetIntegerValueField(event, (CGEventField)40) == 424242 &&
      CGEventGetIntegerValueField(event, (CGEventField)51) == 525252 &&
      CGEventGetIntegerValueField(event, (CGEventField)91) == 525252 &&
      CGEventGetIntegerValueField(event, (CGEventField)92) == 525252 &&
      CGEventGetIntegerValueField(event, (CGEventField)58) == kSelfTestGestureID &&
      CGEventGetFlags(event) == 0;
  }
  BOOL releasesMatch = YES;
  for (NSUInteger index = 0; index < releaseCount; index++) {
    releasesMatch = releasesMatch &&
      CGEventGetType(releases[index]) == kCGEventLeftMouseUp &&
      CGEventGetIntegerValueField(releases[index], (CGEventField)0) == 3 &&
      CGEventGetIntegerValueField(releases[index], (CGEventField)1) == 1 &&
      CGEventGetIntegerValueField(releases[index], (CGEventField)7) == 0 &&
      CGEventGetIntegerValueField(releases[index], (CGEventField)58) == kSelfTestGestureID;
  }

  NSDictionary *rawReadback = [eventReports firstObject];
  CGEventRef publicTimestampProbe = CGEventCreateMouseEvent(source, kCGEventMouseMoved,
    CGPointMake(50, 60), kCGMouseButtonLeft);
  if (publicTimestampProbe != NULL) CGEventSetTimestamp(publicTimestampProbe, (CGEventTimestamp)kSelfTestGestureID);
  NSDictionary *timestampMeasurement = @{
    @"field_58_fixture_value": @(kSelfTestGestureID),
    @"raw_setter_field_58": rawReadback[@"field_58_readback"] ?: @0,
    @"raw_setter_cg_timestamp": rawReadback[@"cg_timestamp"] ?: @0,
    @"public_setter_field_58": publicTimestampProbe == NULL ? @0 :
      @(CGEventGetIntegerValueField(publicTimestampProbe, (CGEventField)58)),
    @"public_setter_cg_timestamp": publicTimestampProbe == NULL ? @0 :
      @(CGEventGetTimestamp(publicTimestampProbe)),
    @"raw_setter_after_write_no_timestamp_reset": @YES
  };
  if (publicTimestampProbe != NULL) CFRelease(publicTimestampProbe);

  NSArray *releaseReports = CuaReleaseReports(releasePoints, releases, kSelfTestGestureID);
  NSDictionary *nativeRecipe = RunNativeRecipeSelfTest(setLocation);
  NSDictionary *skyObservedRecipe = RunSkyObservedRecipeSelfTest(setLocation);
  NSDictionary *focusNotificationFixture = FocusNotificationOfflineFixture();
  NSDictionary *focusNotificationPostExceptionFixture = FocusNotificationPostExceptionFixture();
  NSDictionary *applicationActivationNotificationFixture = ApplicationActivationNotificationFixture();
  NSDictionary *hostActivatedSkyDragFixture = HostActivatedSkyDragOfflineFixture();
  NSDictionary *hostActivatedSkyDragReportFixture = hostActivatedSkyDragFixture[@"report_fixture"];
  NSDictionary *hostWindowActivatedSkyDragFixture = HostWindowActivatedSkyDragOfflineFixture();
  NSDictionary *postTimingFixture = CuaPostTimingOfflineFixture();
  NSDictionary *globalFocusParentFixture = RunFocusParentOfflineFixture();
  NSDictionary *fixture = @{
    @"fixture_displays": @[
      @{ @"x": @(-2560), @"y": @(-900), @"width": @2560, @"height": @1440 },
      @{ @"x": @0, @"y": @0, @"width": @1920, @"height": @1080 }
    ],
    @"primer_point": PointJSON(primer),
    @"primer_outside_target": @(primerValid && !CGRectContainsPoint(fakeTarget, primer))
  };
  NSDictionary *offscreenTarget = @{
    @"onscreen": @NO, @"minimized_known": @YES, @"minimized": @NO,
    @"bundle": @"com.example.currentwechat"
  };
  NSDictionary *minimizedTarget = @{
    @"onscreen": @NO, @"minimized_known": @YES, @"minimized": @YES,
    @"bundle": @"com.example.currentwechat"
  };
  NSDictionary *backgroundSample = @{@"frontmost_pid": @525252};
  NSDictionary *targetFrontmostSample = @{@"frontmost_pid": @424242};
  BOOL offscreenUnminimizedAllowed =
    CuaTargetIsUnminimizedBackgroundWindow(offscreenTarget, 424242, backgroundSample);
  BOOL minimizedRejected =
    !CuaTargetIsUnminimizedBackgroundWindow(minimizedTarget, 424242, backgroundSample);
  BOOL targetFrontmostRejected =
    !CuaTargetIsUnminimizedBackgroundWindow(offscreenTarget, 424242, targetFrontmostSample);
  BOOL backgroundGateMatches = offscreenUnminimizedAllowed && minimizedRejected && targetFrontmostRejected;
  NSDictionary *runtimeTarget = @{
    @"minimized_known": @YES, @"minimized": @NO, @"bundle": @"com.tencent.xinWeChat"
  };
  NSDictionary *externalAppSample = @{
    @"frontmost_pid": @525252, @"frontmost_bundle": @"com.apple.Calculator"
  };
  NSDictionary *outerWeChatSample = @{
    @"frontmost_pid": @80645, @"frontmost_bundle": @"com.tencent.xinWeChat"
  };
  NSDictionary *runtimeFrontSample = @{
    @"frontmost_pid": @13398, @"frontmost_bundle": @"com.tencent.WeChatAppEx"
  };
  BOOL runtimeExternalAppAllowed = CuaRuntimeTargetIsUnminimizedBackgroundWindow(
    runtimeTarget, 80645, 13398, externalAppSample);
  BOOL runtimeOuterFrontRejected = !CuaRuntimeTargetIsUnminimizedBackgroundWindow(
    runtimeTarget, 80645, 13398, outerWeChatSample);
  BOOL runtimeFrontRejected = !CuaRuntimeTargetIsUnminimizedBackgroundWindow(
    runtimeTarget, 80645, 13398, runtimeFrontSample);
  BOOL runtimeBackgroundGateMatches = runtimeExternalAppAllowed && runtimeOuterFrontRejected && runtimeFrontRejected;
  NSDictionary *backgroundWindowGate = @{
    @"fixture_target_onscreen": @NO,
    @"offscreen_unminimized_allowed": @(offscreenUnminimizedAllowed),
    @"minimized_rejected": @(minimizedRejected),
    @"target_frontmost_rejected": @(targetFrontmostRejected),
    @"runtime_external_app_allowed": @(runtimeExternalAppAllowed),
    @"runtime_outer_wechat_frontmost_rejected": @(runtimeOuterFrontRejected),
    @"runtime_frontmost_rejected": @(runtimeFrontRejected)
  };
  BOOL passed = primerValid && fieldsMatch && releasesMatch && publicTimestampProbe != NULL &&
    backgroundGateMatches && runtimeBackgroundGateMatches && [nativeRecipe[@"passed"] boolValue] &&
    [skyObservedRecipe[@"passed"] boolValue] &&
    [hostActivatedSkyDragFixture[@"prebuilt_events_valid_for_host_owner"] boolValue] &&
    [hostWindowActivatedSkyDragFixture[@"prebuilt_events_valid"] boolValue];
  passed = passed && [hostActivatedSkyDragReportFixture[@"normal_report_built"] boolValue];
  passed = passed && [postTimingFixture[@"passed"] boolValue];
  NSMutableDictionary *result = [@{
    @"mode": @"self-test", @"offline": @YES, @"passed": @(passed),
    @"route": @"SkyLight SLEventPostToPid(pid,event)",
    @"setter": @"SkyLight SLEventSetIntegerValueField(event,field,value)",
    @"raw_setter_symbol_resolved": @YES, @"post_symbol_resolved_read_only": @YES,
    @"window_location_setter_resolved_read_only": @YES,
    @"window_discovery_called": @NO, @"target_owner_lookup_called": @NO,
    @"runtime_identity_queries_called": @NO, @"runtime_execute_authorized": @NO,
    @"screen_sampling_called": @NO, @"display_query_called": @NO,
    @"input_post_called": @NO, @"global_post_called": @NO,
    @"activation_called": @NO, @"cursor_warp_called": @NO,
    @"post_count": @0, @"event_count": @(stepCount), @"events": eventReports,
    @"native_route_post_called": @NO, @"native_recipe": nativeRecipe,
    @"sky_observed_recipe": skyObservedRecipe,
    @"focus_notification_fixture": focusNotificationFixture,
    @"focus_notification_post_exception_fixture": focusNotificationPostExceptionFixture,
    @"application_activation_notification_fixture": applicationActivationNotificationFixture,
    @"host_activated_sky_drag_fixture": hostActivatedSkyDragFixture,
    @"host_activated_sky_drag_report_fixture": hostActivatedSkyDragReportFixture,
    @"host_window_activated_sky_drag_fixture": hostWindowActivatedSkyDragFixture,
    @"post_timing_fixture": postTimingFixture,
    @"global_focus_parent_fixture": globalFocusParentFixture,
    @"global_focus_parent_query_called": @NO,
    @"field_58_fixture_value": @(kSelfTestGestureID), @"timestamp_measurement": timestampMeasurement,
    @"prepared_safety_release_count": @(releaseCount), @"release_events_prebuilt": @(releasesMatch),
    @"safety_releases": releaseReports,
    @"background_window_gate": backgroundWindowGate,
    @"fixture_displays": fixture[@"fixture_displays"], @"primer_point": fixture[@"primer_point"],
    @"primer_outside_target": fixture[@"primer_outside_target"],
    @"event_fields_match": @(fieldsMatch), @"release_fields_match": @(releasesMatch),
    @"requires_visible_ui_verification": @YES
  } mutableCopy];
  ReleaseEventArray(candidate, kCuaRecipeEventCount);
  ReleaseEventArray(releases, kCuaSafetyReleaseCount);
  CFRelease(source);
  dlclose(route.handle);
  return result;
}

static BOOL CuaFrontOrCursorChanged(NSDictionary *baseline, NSDictionary *sample) {
  if ([baseline[@"frontmost_pid"] intValue] != [sample[@"frontmost_pid"] intValue] ||
      ![baseline[@"frontmost_bundle"] isEqual:sample[@"frontmost_bundle"]]) return YES;
  NSDictionary *before = baseline[@"cursor"], *after = sample[@"cursor"];
  return fabs([before[@"x"] doubleValue] - [after[@"x"] doubleValue]) > 0.5 ||
    fabs([before[@"y"] doubleValue] - [after[@"y"] doubleValue]) > 0.5;
}

static BOOL CuaLeftButtonActive(NSDictionary *sample) {
  return [sample[@"left_button_hid_system_state_read_only"] boolValue] ||
    [sample[@"left_button_combined_session_state_read_only"] boolValue];
}

// AX onscreen 可能随桌面窗口分组变化，后台候选继续由最小化、身份和另一前台应用约束。
static BOOL CuaTargetIsUnminimizedBackgroundWindow(NSDictionary *target, pid_t pid,
                                                    NSDictionary *sample) {
  return [target[@"minimized_known"] boolValue] &&
    ![target[@"minimized"] boolValue] && [target[@"bundle"] isKindOfClass:[NSString class]] &&
    [target[@"bundle"] length] > 0 && [sample[@"frontmost_pid"] intValue] != pid;
}

// runtime 候选要求宿主 WeChat 与接收 runtime 都不在最前台，并在后续样本中保持基线身份。
static BOOL CuaRuntimeTargetIsUnminimizedBackgroundWindow(NSDictionary *target,
    pid_t outerPID, pid_t runtimePID, NSDictionary *sample) {
  int frontmostPID = [sample[@"frontmost_pid"] intValue];
  NSString *frontmostBundle = [sample[@"frontmost_bundle"] isKindOfClass:[NSString class]]
    ? sample[@"frontmost_bundle"] : @"";
  return [target[@"minimized_known"] boolValue] && ![target[@"minimized"] boolValue] &&
    [target[@"bundle"] isEqual:@"com.tencent.xinWeChat"] && frontmostPID > 0 &&
    frontmostBundle.length > 0 && ![frontmostBundle isEqual:@"com.tencent.xinWeChat"] &&
    frontmostPID != outerPID && frontmostPID != runtimePID;
}

typedef struct {
  AXUIElementRef focusedApplication;
  AXUIElementRef applicationWindow;
  AXUIElementRef focusedElement;
  AXUIElementRef elementWindow;
  CFStringRef focusedElementRole;
  CFStringRef focusedElementSubrole;
  pid_t applicationPID;
  pid_t focusedElementPID;
  AXError systemWideError;
  AXError applicationError;
  AXError applicationWindowError;
  AXError focusedElementError;
  AXError focusedElementWindowError;
  AXError applicationPIDError;
  AXError focusedElementPIDError;
  AXError roleError;
  AXError subroleError;
  BOOL applicationWindowMatchesElementWindow;
  BOOL complete;
} CuaGlobalFocusSnapshot;

// 只把 AX 属性作为 AXUIElement 引用返回；类型不匹配、缺失值与失败值均释放并拒绝。
static AXError CopyFocusAXElement(AXUIElementRef source, CFStringRef attribute,
                                   AXUIElementRef *elementOut) {
  if (elementOut == NULL) return kAXErrorIllegalArgument;
  *elementOut = NULL;
  if (source == NULL) return kAXErrorFailure;
  CFTypeRef value = NULL;
  AXError error = AXUIElementCopyAttributeValue(source, attribute, &value);
  if (error == kAXErrorSuccess && value != NULL && CFGetTypeID(value) == AXUIElementGetTypeID()) {
    *elementOut = (AXUIElementRef)value;
    return error;
  }
  if (value != NULL) CFRelease(value);
  return error == kAXErrorSuccess ? kAXErrorIllegalArgument : error;
}

// 仅读取 role/subrole 元数据以验证 focused element 身份，不读取任何用户界面内容。
static AXError CopyFocusAXString(AXUIElementRef source, CFStringRef attribute,
                                  CFStringRef *stringOut) {
  if (stringOut == NULL) return kAXErrorIllegalArgument;
  *stringOut = NULL;
  if (source == NULL) return kAXErrorFailure;
  CFTypeRef value = NULL;
  AXError error = AXUIElementCopyAttributeValue(source, attribute, &value);
  if (error == kAXErrorSuccess && value != NULL && CFGetTypeID(value) == CFStringGetTypeID()) {
    *stringOut = (CFStringRef)value;
    return error;
  }
  if (value != NULL) CFRelease(value);
  return error == kAXErrorSuccess ? kAXErrorIllegalArgument : error;
}

// 读取 AXParent 且保留错误与类型有效性，避免把错误类型误当作缺失父节点。
static AXError CopyFocusAXParent(AXUIElementRef source, CFStringRef attribute,
                                  AXUIElementRef *parentOut,
                                  BOOL *parentTypeValidOut) {
  if (parentOut == NULL || parentTypeValidOut == NULL) return kAXErrorIllegalArgument;
  *parentOut = NULL;
  *parentTypeValidOut = NO;
  if (source == NULL) return kAXErrorFailure;
  CFTypeRef value = NULL;
  AXError error = AXUIElementCopyAttributeValue(source, attribute, &value);
  if (error != kAXErrorSuccess) {
    if (value != NULL) CFRelease(value);
    return error;
  }
  if (value != NULL && CFGetTypeID(value) == AXUIElementGetTypeID()) {
    *parentOut = (AXUIElementRef)value;
    *parentTypeValidOut = YES;
    return kAXErrorSuccess;
  }
  if (value != NULL) CFRelease(value);
  return kAXErrorSuccess;
}

// 只读取当前父链节点的 PID、role 和其与 appFocusedWindow 的原引用相等性。
static void PopulateFocusParentNode(AXUIElementRef element, AXUIElementRef appFocusedWindow,
                                     CuaFocusParentNode *node) {
  if (node == NULL) return;
  memset(node, 0, sizeof(*node));
  node->elementTypeValid = element != NULL &&
    CFGetTypeID(element) == AXUIElementGetTypeID();
  if (node->elementTypeValid) AXUIElementSetMessagingTimeout(element, 0.75f);
  node->pidError = node->elementTypeValid
    ? AXUIElementGetPid(element, &node->pid) : kAXErrorFailure;
  node->pidRead = node->pidError == kAXErrorSuccess;
  node->roleError = node->elementTypeValid
    ? CopyFocusAXString(element, kAXRoleAttribute, &node->role) : kAXErrorFailure;
  node->roleRead = node->roleError == kAXErrorSuccess && node->role != NULL;
  node->equalsAppFocusedWindow = node->elementTypeValid && appFocusedWindow != NULL &&
    CFEqual(element, appFocusedWindow);
}

// 将父链节点限制为 PID、role、错误和原引用相等性；不输出任何界面内容。
static NSDictionary *FocusParentNodeReport(CuaFocusParentNode node) {
  id role = node.roleRead && node.role != NULL
    ? (id)(__bridge NSString *)node.role : (id)[NSNull null];
  return @{
    @"pid": node.pidRead ? @(node.pid) : (id)[NSNull null],
    @"role": role,
    @"equals_app_focused_window": @(node.equalsAppFocusedWindow),
    @"error": @{
      @"pid": @(node.pidError),
      @"role": @(node.roleError),
      @"parent": node.parentQueryComplete ? @(node.parentError) : (id)[NSNull null],
      @"parent_type_invalid": @(node.parentQueryComplete && !node.parentTypeValid),
      @"cycle_detected": @(node.cycleDetected)
    }
  };
}

// 用同一个 system-wide AX 根对象采集 focused app/window/element 引用，保留原始对象供后续 CFEqual。
static NSDictionary *CaptureFocusGlobalAXSnapshot(AXUIElementRef systemWide, NSDictionary *sample,
                                                   CuaGlobalFocusSnapshot *snapshot) {
  memset(snapshot, 0, sizeof(*snapshot));
  snapshot->applicationPID = -1;
  snapshot->focusedElementPID = -1;
  snapshot->systemWideError = systemWide == NULL ? kAXErrorFailure : kAXErrorSuccess;
  if (systemWide != NULL) {
    AXUIElementSetMessagingTimeout(systemWide, 0.75f);
    snapshot->applicationError = CopyFocusAXElement(systemWide,
      kAXFocusedApplicationAttribute, &snapshot->focusedApplication);
    snapshot->focusedElementError = CopyFocusAXElement(systemWide,
      kAXFocusedUIElementAttribute, &snapshot->focusedElement);
    if (snapshot->focusedApplication != NULL) {
      AXUIElementSetMessagingTimeout(snapshot->focusedApplication, 0.75f);
      snapshot->applicationWindowError = CopyFocusAXElement(snapshot->focusedApplication,
        kAXFocusedWindowAttribute, &snapshot->applicationWindow);
      snapshot->applicationPIDError = AXUIElementGetPid(snapshot->focusedApplication,
        &snapshot->applicationPID);
    } else {
      snapshot->applicationWindowError = kAXErrorFailure;
      snapshot->applicationPIDError = kAXErrorFailure;
    }
    if (snapshot->focusedElement != NULL) {
      AXUIElementSetMessagingTimeout(snapshot->focusedElement, 0.75f);
      snapshot->focusedElementWindowError = CopyFocusAXElement(snapshot->focusedElement,
        kAXWindowAttribute, &snapshot->elementWindow);
      snapshot->focusedElementPIDError = AXUIElementGetPid(snapshot->focusedElement,
        &snapshot->focusedElementPID);
      snapshot->roleError = CopyFocusAXString(snapshot->focusedElement, kAXRoleAttribute,
        &snapshot->focusedElementRole);
      snapshot->subroleError = CopyFocusAXString(snapshot->focusedElement, kAXSubroleAttribute,
        &snapshot->focusedElementSubrole);
    } else {
      snapshot->focusedElementWindowError = kAXErrorFailure;
      snapshot->focusedElementPIDError = kAXErrorFailure;
      snapshot->roleError = kAXErrorFailure;
      snapshot->subroleError = kAXErrorNoValue;
    }
  } else {
    snapshot->applicationError = kAXErrorFailure;
    snapshot->applicationWindowError = kAXErrorFailure;
    snapshot->focusedElementError = kAXErrorFailure;
    snapshot->focusedElementWindowError = kAXErrorFailure;
    snapshot->applicationPIDError = kAXErrorFailure;
    snapshot->focusedElementPIDError = kAXErrorFailure;
    snapshot->roleError = kAXErrorFailure;
    snapshot->subroleError = kAXErrorNoValue;
  }

  snapshot->applicationWindowMatchesElementWindow = snapshot->applicationWindow != NULL &&
    snapshot->elementWindow != NULL && CFEqual(snapshot->applicationWindow, snapshot->elementWindow);
  snapshot->complete = systemWide != NULL && snapshot->focusedApplication != NULL &&
    snapshot->applicationWindow != NULL && snapshot->focusedElement != NULL &&
    snapshot->elementWindow != NULL && snapshot->applicationPIDError == kAXErrorSuccess &&
    snapshot->focusedElementPIDError == kAXErrorSuccess && snapshot->roleError == kAXErrorSuccess &&
    snapshot->applicationWindowMatchesElementWindow;
  return @{
    @"complete": @(snapshot->complete), @"systemwide_error": @(snapshot->systemWideError),
    @"focused_application_error": @(snapshot->applicationError),
    @"application_window_error": @(snapshot->applicationWindowError),
    @"focused_element_error": @(snapshot->focusedElementError),
    @"element_window_error": @(snapshot->focusedElementWindowError),
    @"application_pid_error": @(snapshot->applicationPIDError),
    @"focused_element_pid_error": @(snapshot->focusedElementPIDError),
    @"focused_element_role_error": @(snapshot->roleError),
    @"focused_element_subrole_error": @(snapshot->subroleError),
    @"application_pid": @(snapshot->applicationPID),
    @"focused_element_pid": @(snapshot->focusedElementPID),
    @"focused_element_role": snapshot->focusedElementRole == NULL ? (id)[NSNull null]
      : (__bridge NSString *)snapshot->focusedElementRole,
    @"focused_element_subrole": snapshot->focusedElementSubrole == NULL ? (id)[NSNull null]
      : (__bridge NSString *)snapshot->focusedElementSubrole,
    @"application_window_matches_element_window": @(snapshot->applicationWindowMatchesElementWindow),
    @"matches_frontmost_pid": @(snapshot->complete &&
      snapshot->applicationPID == [sample[@"frontmost_pid"] intValue] &&
      snapshot->focusedElementPID == [sample[@"frontmost_pid"] intValue])
  };
}

// 释放一次 global AX 快照持有的所有原始引用，避免异常与 cleanup 分支泄漏。
static void ReleaseFocusGlobalAXSnapshot(CuaGlobalFocusSnapshot *snapshot) {
  if (snapshot == NULL) return;
  if (snapshot->focusedElementSubrole != NULL) CFRelease(snapshot->focusedElementSubrole);
  if (snapshot->focusedElementRole != NULL) CFRelease(snapshot->focusedElementRole);
  if (snapshot->elementWindow != NULL) CFRelease(snapshot->elementWindow);
  if (snapshot->focusedElement != NULL) CFRelease(snapshot->focusedElement);
  if (snapshot->applicationWindow != NULL) CFRelease(snapshot->applicationWindow);
  if (snapshot->focusedApplication != NULL) CFRelease(snapshot->focusedApplication);
  memset(snapshot, 0, sizeof(*snapshot));
}

// 按 key-focus 探针逻辑逐项比较基线 app/window/element 引用及 PID/role 元数据。
static BOOL FocusGlobalAXSnapshotMatches(const CuaGlobalFocusSnapshot *before,
                                          const CuaGlobalFocusSnapshot *after) {
  BOOL subrolesMatch = (before->focusedElementSubrole == NULL && after->focusedElementSubrole == NULL) ||
    (before->focusedElementSubrole != NULL && after->focusedElementSubrole != NULL &&
      CFEqual(before->focusedElementSubrole, after->focusedElementSubrole));
  return before->complete && after->complete &&
    CFEqual(before->focusedApplication, after->focusedApplication) &&
    CFEqual(before->applicationWindow, after->applicationWindow) &&
    CFEqual(before->focusedElement, after->focusedElement) &&
    CFEqual(before->elementWindow, after->elementWindow) &&
    before->applicationPID == after->applicationPID &&
    before->focusedElementPID == after->focusedElementPID &&
    CFEqual(before->focusedElementRole, after->focusedElementRole) && subrolesMatch;
}

// 前台与全局 AX 的 PID 必须一致，且 focused app/window/element/window 引用完整。
static BOOL FocusGlobalAXSnapshotCoherent(NSDictionary *sample,
                                           const CuaGlobalFocusSnapshot *snapshot) {
  return snapshot->complete && [sample[@"frontmost_pid"] intValue] > 0 &&
    [[sample[@"frontmost_bundle"] description] length] > 0 &&
    snapshot->applicationPID == [sample[@"frontmost_pid"] intValue] &&
    snapshot->focusedElementPID == [sample[@"frontmost_pid"] intValue];
}

// 比较前台、物理 cursor、左右键与 AX 引用，任何观察差异都停止后续实验。
static BOOL FocusNotificationProtectionsUnchanged(NSDictionary *baselineSample,
    NSDictionary *currentSample, const CuaGlobalFocusSnapshot *baselineFocus,
    const CuaGlobalFocusSnapshot *currentFocus) {
  return !CuaFrontOrCursorChanged(baselineSample, currentSample) &&
    !CuaLeftButtonActive(currentSample) && FocusGlobalAXSnapshotMatches(baselineFocus, currentFocus);
}

// cleanup 后只和 cleanup 前快照比较，验证撤销窗口内状态稳定，不要求回到最初前台或光标。
static BOOL FocusNotificationCleanupStateUnchanged(NSDictionary *beforeSample,
    NSDictionary *afterSample, const CuaGlobalFocusSnapshot *beforeFocus,
    const CuaGlobalFocusSnapshot *afterFocus) {
  return !CuaFrontOrCursorChanged(beforeSample, afterSample) &&
    [beforeSample[@"left_button_hid_system_state_read_only"]
      isEqual:afterSample[@"left_button_hid_system_state_read_only"]] &&
    [beforeSample[@"left_button_combined_session_state_read_only"]
      isEqual:afterSample[@"left_button_combined_session_state_read_only"]] &&
    FocusGlobalAXSnapshotMatches(beforeFocus, afterFocus);
}

// 只有显式宿主 WeChat 与 runtime 都在后台时才允许进行第一条通知或 cleanup。
static BOOL FocusNotificationExternalFrontmost(NSDictionary *target,
    const CuaRuntimeTargetSpec *spec, NSDictionary *sample) {
  return spec != NULL && CuaRuntimeTargetIsUnminimizedBackgroundWindow(target,
    spec->outerPID, spec->runtimePID, sample);
}

typedef AXError (*CuaAXGetWindowFunction)(AXUIElementRef, CGWindowID *);
typedef CGError (*CuaSLSGetWindowBoundsFunction)(int, uint32_t, CGRect *);

// 只读取 AXValue point/size，并把值类型、读取错误及原始坐标数值写入报告。
static NSDictionary *CuaReadAXGeometry(AXUIElementRef element, CFStringRef attribute,
                                        AXValueType expectedType, CGFloat *first, CGFloat *second) {
  if (first != NULL) *first = NAN;
  if (second != NULL) *second = NAN;
  AXError readError = kAXErrorFailure;
  id value = CopyAXValue(element, attribute, &readError);
  BOOL isAXValue = value != nil && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID();
  AXValueType actualType = isAXValue ? AXValueGetType((__bridge AXValueRef)value) : (AXValueType)0;
  BOOL typeMatches = isAXValue && actualType == expectedType;
  CGPoint point = CGPointZero;
  CGSize size = CGSizeZero;
  BOOL valid = NO;
  if (typeMatches && expectedType == kAXValueCGPointType) {
    valid = AXValueGetValue((__bridge AXValueRef)value, kAXValueCGPointType, &point) &&
      isfinite(point.x) && isfinite(point.y);
    if (valid && first != NULL) *first = point.x;
    if (valid && second != NULL) *second = point.y;
  } else if (typeMatches && expectedType == kAXValueCGSizeType) {
    valid = AXValueGetValue((__bridge AXValueRef)value, kAXValueCGSizeType, &size) &&
      isfinite(size.width) && isfinite(size.height);
    if (valid && first != NULL) *first = size.width;
    if (valid && second != NULL) *second = size.height;
  }
  return @{
    @"read_error": @(readError), @"is_ax_value": @(isAXValue),
    @"actual_ax_value_type": isAXValue ? @(actualType) : (id)[NSNull null],
    @"type_matches_expected": @(typeMatches), @"geometry_valid": @(valid),
    @"coordinate_semantics": expectedType == kAXValueCGPointType ? @"unclassified" : (id)[NSNull null],
    @"value": valid && expectedType == kAXValueCGPointType
      ? @{ @"x": @(point.x), @"y": @(point.y) }
      : (valid && expectedType == kAXValueCGSizeType
        ? @{ @"width": @(size.width), @"height": @(size.height) } : (id)[NSNull null])
  };
}

// 只读查询 runtime window 的 SkyLight bounds；失败时保留错误码并以空 rect 报告。
static NSDictionary *CuaReadRuntimeSLSBounds(int windowID) {
  void *handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
  if (handle == NULL) return @{
    @"framework_loaded": @NO, @"symbol_resolved": @NO, @"lookup_attempted": @NO,
    @"error": @(-1), @"bounds_valid": @NO, @"coordinate_semantics": @"unclassified",
    @"bounds": [NSNull null]
  };
  void *mainSymbol = dlsym(handle, "SLSMainConnectionID");
  void *boundsSymbol = dlsym(handle, "SLSGetWindowBounds");
  SLSMainConnectionIDFunction mainFunction = NULL;
  CuaSLSGetWindowBoundsFunction boundsFunction = NULL;
  if (mainSymbol != NULL) memcpy(&mainFunction, &mainSymbol, sizeof(mainFunction));
  if (boundsSymbol != NULL) memcpy(&boundsFunction, &boundsSymbol, sizeof(boundsFunction));
  int connectionID = mainFunction != NULL ? mainFunction() : 0;
  BOOL attempted = mainFunction != NULL && boundsFunction != NULL && connectionID > 0 && windowID > 0;
  CGRect rect = CGRectZero;
  CGError error = attempted ? boundsFunction(connectionID, (uint32_t)windowID, &rect) : kCGErrorFailure;
  BOOL valid = attempted && error == kCGErrorSuccess &&
    isfinite(rect.origin.x) && isfinite(rect.origin.y) &&
    isfinite(rect.size.width) && isfinite(rect.size.height);
  NSDictionary *report = @{
    @"framework_loaded": @YES, @"symbol_resolved": @(boundsFunction != NULL),
    @"lookup_attempted": @(attempted), @"main_connection_id": @(connectionID),
    @"window_id": @(windowID), @"error": @(error), @"bounds_valid": @(valid),
    @"coordinate_semantics": @"unclassified",
    @"bounds": valid ? @{
      @"x": @(rect.origin.x), @"y": @(rect.origin.y),
      @"width": @(rect.size.width), @"height": @(rect.size.height)
    } : (id)[NSNull null]
  };
  dlclose(handle);
  return report;
}

// 只汇总显式 runtime window ID 的 CG 记录，不把其他窗口 ID 或内容写入输出。
static NSDictionary *CuaReadRuntimeCGSummary(int windowID, int expectedPID,
    int x, int y, int width, int height) {
  CFArrayRef rawInfo = windowID > 0
    ? CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, (CGWindowID)windowID) : NULL;
  BOOL arrayIsNull = rawInfo == NULL;
  NSArray *entries = arrayIsNull ? @[] : CFBridgingRelease(rawInfo);
  NSUInteger matches = 0;
  int ownerPID = -1;
  BOOL boundsValid = NO, boundsMatch = NO;
  for (NSDictionary *entry in entries) {
    if ([entry[(id)kCGWindowNumber] intValue] != windowID) continue;
    matches++;
    ownerPID = [entry[(id)kCGWindowOwnerPID] intValue];
    CGRect bounds = CGRectZero;
    id rawBounds = entry[(id)kCGWindowBounds];
    boundsValid = rawBounds != nil &&
      CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)rawBounds, &bounds);
    boundsMatch = boundsValid && Near(bounds.origin.x, x) && Near(bounds.origin.y, y) &&
      Near(bounds.size.width, width) && Near(bounds.size.height, height);
  }
  BOOL ownerMatch = matches == 1 && ownerPID == expectedPID;
  BOOL allowed = matches == 0 || (ownerMatch && boundsMatch);
  return @{
    @"array_is_null": @(arrayIsNull), @"array_total_count": @(entries.count),
    @"target_id_match_count": @(matches),
    @"target_owner_pid": matches == 1 ? @(ownerPID) : (id)[NSNull null],
    @"target_bounds_valid": @(matches == 1 && boundsValid),
    @"target_bounds_match_outer": @(matches == 1 && boundsMatch),
    @"target_owner_matches_runtime": @(ownerMatch),
    @"missing_target_metadata_supplemented_by_skylight": @(matches == 0),
    @"gate_passed": @(allowed)
  };
}

// 仅在 outer WeChat 窗口绑定后核验显式 runtime 身份、hit、owner 和 bounds。
// 可选只读读取已回指 host AXWindow 的 AXActivationPoint；旧模式保持原查询集合。
static NSDictionary *ValidateRuntimeCuaTargetInternal(const CuaRuntimeTargetSpec *spec,
    BOOL readActivationPoint) {
  NSMutableDictionary *report = [@{
    @"runtime_validation_passed": @NO,
    @"outer_pid": @(spec == NULL ? 0 : spec->outerPID),
    @"outer_window_id": @(spec == NULL ? 0 : spec->outerWindowID),
    @"runtime_pid": @(spec == NULL ? 0 : spec->runtimePID),
    @"runtime_window_id": @(spec == NULL ? 0 : spec->runtimeWindowID),
    @"required_runtime_path": @"/Applications/微信.app/Contents/MacOS/WeChatAppEx.app/Contents/MacOS/WeChatAppEx",
    @"hit_test_point": PointJSON(CGPointMake(kRuntimeDragStartX, kRuntimeDragStartY))
  } mutableCopy];
  if (spec == NULL || spec->outerPID <= 0 || spec->outerWindowID <= 0 ||
      spec->runtimePID <= 0 || spec->runtimeWindowID <= 0 ||
      spec->outerWidth <= 0 || spec->outerHeight <= 0) {
    report[@"error"] = @"explicit_runtime_target_arguments_invalid";
    return report;
  }
  NSDictionary *outer = ValidateTarget(spec->outerPID, spec->outerWindowID,
    spec->outerX, spec->outerY, spec->outerWidth, spec->outerHeight);
  if (outer == nil) {
    report[@"error"] = @"outer_currentWeChat_window_identity_geometry_or_unminimized_gate_failed";
    return report;
  }
  report[@"outer_target"] = outer;
  BOOL outerBundleMatch = [outer[@"bundle"] isEqual:@"com.tencent.xinWeChat"];
  BOOL outerUnminimized = [outer[@"minimized_known"] boolValue] && ![outer[@"minimized"] boolValue];
  NSDictionary *outerOwner = ResolveWindowOwner(spec->outerWindowID);
  BOOL outerOwnerMatch = [outerOwner[@"owner_lookup_succeeded"] boolValue] &&
    [outerOwner[@"owner_pid"] intValue] == spec->outerPID;
  report[@"outer_bundle_matches_wechat"] = @(outerBundleMatch);
  report[@"outer_unminimized"] = @(outerUnminimized);
  report[@"outer_window_owner"] = outerOwner;
  if (!outerBundleMatch || !outerUnminimized || !outerOwnerMatch) {
    report[@"error"] = @"outer_bundle_unminimized_or_owner_check_failed";
    return report;
  }

  char processPath[PROC_PIDPATHINFO_MAXSIZE] = { 0 };
  int pathLength = proc_pidpath(spec->runtimePID, processPath, sizeof(processPath));
  NSString *actualPath = pathLength > 0 ? [NSString stringWithUTF8String:processPath] : nil;
  NSString *expectedPath = report[@"required_runtime_path"];
  BOOL pathMatch = actualPath != nil && [actualPath isEqualToString:expectedPath];
  report[@"runtime_path_matches"] = @(pathMatch);
  if (!pathMatch) {
    report[@"runtime_path_error"] = pathLength > 0 ? @"runtime_path_mismatch" : @"runtime_path_unavailable";
    report[@"error"] = @"runtime_process_path_check_failed";
    return report;
  }

  NSMutableArray *ancestry = [NSMutableArray array];
  pid_t currentPID = spec->runtimePID;
  BOOL ancestryReadable = YES, outerAncestorFound = NO;
  for (NSUInteger depth = 0; depth < 4; depth++) {
    struct proc_bsdinfo info = { 0 };
    int infoLength = proc_pidinfo(currentPID, PROC_PIDTBSDINFO, 0, &info, sizeof(info));
    if (infoLength < (int)sizeof(info) || info.pbi_pid != (uint32_t)currentPID) {
      ancestryReadable = NO;
      break;
    }
    pid_t parentPID = (pid_t)info.pbi_ppid;
    [ancestry addObject:@{ @"pid": @(currentPID), @"parent_pid": @(parentPID) }];
    if (parentPID == spec->outerPID) { outerAncestorFound = YES; break; }
    if (parentPID <= 0 || parentPID == currentPID) break;
    currentPID = parentPID;
  }
  report[@"runtime_ancestry_readable"] = @(ancestryReadable);
  report[@"outer_found_within_four_ancestors"] = @(outerAncestorFound);
  report[@"runtime_ancestor_chain"] = ancestry;
  if (!ancestryReadable || !outerAncestorFound) {
    report[@"error"] = @"runtime_parent_chain_does_not_match_outer_pid";
    return report;
  }

  NSDictionary *runtimeOwner = ResolveWindowOwner(spec->runtimeWindowID);
  report[@"runtime_window_owner"] = runtimeOwner;
  BOOL runtimeOwnerMatch = [runtimeOwner[@"owner_lookup_succeeded"] boolValue] &&
    [runtimeOwner[@"owner_pid"] intValue] == spec->runtimePID;
  NSDictionary *slsBounds = CuaReadRuntimeSLSBounds(spec->runtimeWindowID);
  report[@"runtime_sls_bounds"] = slsBounds;
  NSDictionary *cgSummary = CuaReadRuntimeCGSummary(spec->runtimeWindowID, spec->runtimePID,
    spec->outerX, spec->outerY, spec->outerWidth, spec->outerHeight);
  report[@"runtime_cg_window_summary"] = cgSummary;
  NSDictionary *slsRect = slsBounds[@"bounds"];
  BOOL slsBoundsMatch = [slsBounds[@"bounds_valid"] boolValue] &&
    [slsRect isKindOfClass:[NSDictionary class]] &&
    Near([slsRect[@"x"] doubleValue], spec->outerX) &&
    Near([slsRect[@"y"] doubleValue], spec->outerY) &&
    Near([slsRect[@"width"] doubleValue], spec->outerWidth) &&
    Near([slsRect[@"height"] doubleValue], spec->outerHeight);
  report[@"runtime_sls_bounds_match_outer"] = @(slsBoundsMatch);
  if (!runtimeOwnerMatch || !slsBoundsMatch || ![cgSummary[@"gate_passed"] boolValue]) {
    report[@"error"] = @"runtime_window_owner_or_bounds_did_not_match_explicit_outer_window";
    return report;
  }

  AXUIElementRef application = AXUIElementCreateApplication(spec->outerPID);
  if (application == NULL) {
    report[@"error"] = @"outer_application_ax_unavailable";
    return report;
  }
  AXUIElementSetMessagingTimeout(application, 0.75f);
  AXUIElementRef hitElement = NULL;
  AXError hitTestError = AXUIElementCopyElementAtPosition(application,
    (float)kRuntimeDragStartX, (float)kRuntimeDragStartY, &hitElement);
  pid_t hitPID = -1;
  if (hitElement != NULL) AXUIElementSetMessagingTimeout(hitElement, 0.75f);
  AXError hitPIDError = hitElement == NULL ? kAXErrorFailure : AXUIElementGetPid(hitElement, &hitPID);
  CuaAXGetWindowFunction getWindow = NULL;
  void *getWindowSymbol = dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow");
  if (getWindowSymbol != NULL) memcpy(&getWindow, &getWindowSymbol, sizeof(getWindow));
  CGWindowID hitWindowID = 0;
  AXError hitWindowError = hitElement == NULL || getWindow == NULL
    ? kAXErrorFailure : getWindow(hitElement, &hitWindowID);
  BOOL hitIdentityMatch = hitTestError == kAXErrorSuccess && hitPIDError == kAXErrorSuccess &&
    hitWindowError == kAXErrorSuccess && hitPID == spec->runtimePID &&
    hitWindowID == (CGWindowID)spec->runtimeWindowID;
  report[@"ax_hit_test_error"] = @(hitTestError);
  report[@"ax_hit_pid_error"] = @(hitPIDError);
  report[@"ax_hit_window_id_error"] = @(hitWindowError);
  report[@"ax_hit_pid"] = hitPIDError == kAXErrorSuccess ? @(hitPID) : (id)[NSNull null];
  report[@"ax_hit_window_id"] = hitWindowError == kAXErrorSuccess ? @(hitWindowID) : (id)[NSNull null];
  report[@"ax_hit_matches_runtime"] = @(hitIdentityMatch);
  if (!hitIdentityMatch) {
    if (hitElement != NULL) CFRelease(hitElement);
    CFRelease(application);
    report[@"error"] = @"fixed_drag_start_hit_did_not_match_explicit_runtime_identity";
    return report;
  }

  CGFloat hitX = NAN, hitY = NAN, hitWidth = NAN, hitHeight = NAN;
  NSDictionary *hitPosition = CuaReadAXGeometry(hitElement, kAXPositionAttribute,
    kAXValueCGPointType, &hitX, &hitY);
  NSDictionary *hitSize = CuaReadAXGeometry(hitElement, kAXSizeAttribute,
    kAXValueCGSizeType, &hitWidth, &hitHeight);
  report[@"runtime_hit_position"] = hitPosition;
  report[@"runtime_hit_size"] = hitSize;
  BOOL hitBoundsMatch = [hitPosition[@"geometry_valid"] boolValue] &&
    [hitSize[@"geometry_valid"] boolValue] && Near(hitX, spec->outerX) &&
    Near(hitY, spec->outerY) && Near(hitWidth, spec->outerWidth) &&
    Near(hitHeight, spec->outerHeight);
  report[@"runtime_hit_geometry_matches_outer"] = @(hitBoundsMatch);

  AXError axWindowAttributeError = kAXErrorFailure;
  id rawAXWindow = CopyAXValue(hitElement, kAXWindowAttribute, &axWindowAttributeError);
  BOOL axWindowIsElement = rawAXWindow != nil &&
    CFGetTypeID((__bridge CFTypeRef)rawAXWindow) == AXUIElementGetTypeID();
  AXUIElementRef axWindow = axWindowIsElement ? (__bridge AXUIElementRef)rawAXWindow : NULL;
  if (axWindow != NULL) AXUIElementSetMessagingTimeout(axWindow, 0.75f);
  pid_t axWindowPID = -1;
  AXError axWindowPIDError = axWindow != NULL ? AXUIElementGetPid(axWindow, &axWindowPID) : kAXErrorFailure;
  CGWindowID axWindowID = 0;
  AXError axWindowIDError = axWindow != NULL && getWindow != NULL
    ? getWindow(axWindow, &axWindowID) : kAXErrorFailure;
  BOOL axWindowBackrefMatch = axWindowAttributeError == kAXErrorSuccess && axWindowIsElement &&
    axWindowPIDError == kAXErrorSuccess && axWindowIDError == kAXErrorSuccess &&
    axWindowPID == spec->outerPID && axWindowID == (CGWindowID)spec->outerWindowID;
  NSMutableDictionary *axWindowReport = [@{
    @"attribute_error": @(axWindowAttributeError), @"is_ax_element": @(axWindowIsElement),
    @"pid": axWindowPIDError == kAXErrorSuccess ? @(axWindowPID) : (id)[NSNull null],
    @"pid_error": @(axWindowPIDError),
    @"window_id": axWindowIDError == kAXErrorSuccess ? @(axWindowID) : (id)[NSNull null],
    @"window_id_error": @(axWindowIDError), @"backreferences_outer": @(axWindowBackrefMatch),
    @"metadata_read_after_identity_match": @NO
  } mutableCopy];
  if (axWindowBackrefMatch) {
    CGFloat axWindowX = NAN, axWindowY = NAN, axWindowWidth = NAN, axWindowHeight = NAN;
    axWindowReport[@"position"] = CuaReadAXGeometry(axWindow, kAXPositionAttribute,
      kAXValueCGPointType, &axWindowX, &axWindowY);
    axWindowReport[@"size"] = CuaReadAXGeometry(axWindow, kAXSizeAttribute,
      kAXValueCGSizeType, &axWindowWidth, &axWindowHeight);
    AXError minimizedError = kAXErrorFailure;
    id minimizedValue = CopyAXValue(axWindow, kAXMinimizedAttribute, &minimizedError);
    BOOL minimizedBoolean = minimizedError == kAXErrorSuccess && minimizedValue != nil &&
      CFGetTypeID((__bridge CFTypeRef)minimizedValue) == CFBooleanGetTypeID();
    axWindowReport[@"minimized"] = @{
      @"read_error": @(minimizedError), @"is_boolean": @(minimizedBoolean),
      @"value": minimizedBoolean ? @([minimizedValue boolValue]) : (id)[NSNull null]
    };
    if (readActivationPoint) {
      AXError activationPointError = kAXErrorFailure;
      id activationPointValue = CopyAXValue(axWindow, CFSTR("AXActivationPoint"),
        &activationPointError);
      BOOL activationPointIsAXValue = activationPointValue != nil &&
        CFGetTypeID((__bridge CFTypeRef)activationPointValue) == AXValueGetTypeID();
      AXValueType activationPointType = activationPointIsAXValue
        ? AXValueGetType((__bridge AXValueRef)activationPointValue) : (AXValueType)0;
      BOOL activationPointIsCGPoint = activationPointIsAXValue &&
        activationPointType == kAXValueCGPointType;
      CGPoint activationPoint = CGPointZero;
      BOOL activationPointExtracted = activationPointIsCGPoint &&
        AXValueGetValue((__bridge AXValueRef)activationPointValue,
          kAXValueCGPointType, &activationPoint);
      BOOL activationPointFinite = activationPointExtracted &&
        isfinite(activationPoint.x) && isfinite(activationPoint.y);
      axWindowReport[@"activation_point"] = @{
        @"read_error": @(activationPointError),
        @"is_ax_value": @(activationPointIsAXValue),
        @"actual_ax_value_type": activationPointIsAXValue
          ? @(activationPointType) : (id)[NSNull null],
        @"is_cgpoint_type": @(activationPointIsCGPoint),
        @"point_extracted": @(activationPointExtracted),
        @"point_finite": @(activationPointFinite),
        @"point": activationPointFinite ? PointJSON(activationPoint) : (id)[NSNull null],
        @"valid": @(activationPointFinite)
      };
    }
    axWindowReport[@"metadata_read_after_identity_match"] = @YES;
  }
  report[@"ax_window"] = axWindowReport;
  CFRelease(hitElement);
  CFRelease(application);
  if (!hitBoundsMatch || !axWindowBackrefMatch) {
    report[@"error"] = @"runtime_hit_geometry_or_AXWindow_backreference_check_failed";
    return report;
  }

  report[@"bundle"] = outer[@"bundle"] ?: @"";
  report[@"minimized_known"] = outer[@"minimized_known"] ?: @NO;
  report[@"minimized"] = outer[@"minimized"] ?: @YES;
  report[@"runtime_window_owner"] = runtimeOwner;
  NSDictionary *identity = @{
    @"outer_pid": @(spec->outerPID), @"outer_window_id": @(spec->outerWindowID),
    @"runtime_pid": @(spec->runtimePID), @"runtime_window_id": @(spec->runtimeWindowID),
    @"runtime_path_matches": @(pathMatch), @"runtime_ancestor_chain": ancestry,
    @"runtime_owner_pid": runtimeOwner[@"owner_pid"] ?: [NSNull null],
    @"runtime_sls_bounds": slsRect,
    @"ax_hit_pid": @(hitPID), @"ax_hit_window_id": @(hitWindowID),
    @"ax_hit_position": hitPosition[@"value"], @"ax_hit_size": hitSize[@"value"],
    @"ax_window_pid": @(axWindowPID), @"ax_window_id": @(axWindowID)
  };
  report[@"runtime_binding_identity"] = identity;
  report[@"runtime_validation_passed"] = @YES;
  return report;
}

// 普通研究模式继续读取既有元数据；只有窗口激活候选请求新增的 typed point。
static NSDictionary *ValidateRuntimeCuaTarget(const CuaRuntimeTargetSpec *spec) {
  return ValidateRuntimeCuaTargetInternal(spec, NO);
}

// 窗口激活 mode 使用同一完整身份校验，并在 AXWindow 回指后读取 typed AXActivationPoint。
static NSDictionary *ValidateRuntimeCuaTargetWithActivationPoint(
    const CuaRuntimeTargetSpec *spec) {
  return ValidateRuntimeCuaTargetInternal(spec, YES);
}

// 从强校验结果中提取有限 typed CGPoint；不能用零点或缓存点代替 AX 缺失值。
static BOOL CuaExtractValidatedActivationPoint(NSDictionary *binding, CGPoint *pointOut) {
  if (pointOut != NULL) *pointOut = CGPointZero;
  NSDictionary *window = binding[@"ax_window"];
  NSDictionary *metadata = window[@"activation_point"];
  NSDictionary *value = metadata[@"point"];
  if (![binding[@"runtime_validation_passed"] boolValue] ||
      ![window[@"backreferences_outer"] boolValue] ||
      ![metadata[@"valid"] boolValue] ||
      ![value isKindOfClass:[NSDictionary class]]) return NO;
  id rawX = value[@"x"], rawY = value[@"y"];
  if (![rawX isKindOfClass:[NSNumber class]] || ![rawY isKindOfClass:[NSNumber class]]) return NO;
  CGPoint point = CGPointMake([rawX doubleValue], [rawY doubleValue]);
  if (!isfinite(point.x) || !isfinite(point.y)) return NO;
  if (pointOut != NULL) *pointOut = point;
  return YES;
}

// 汇总共享 factory 构造的同一 NSEvent/CGEvent，供离线验证和 live 结果报告。
static NSDictionary *HostWindowActivationEventReport(NSString *name,
    NSDictionary *record, NSInteger windowID, CGPoint screenPoint, CGRect frame) {
  NSEvent *event = record[@"nsevent"];
  CGEventRef cgEvent = (CGEventRef)[record[@"cg_event"] pointerValue];
  NSEvent *roundTrip = cgEvent == NULL ? nil : [NSEvent eventWithCGEvent:cgEvent];
  BOOL mouse = event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeLeftMouseUp;
  CGPoint local = CGPointMake(screenPoint.x - CGRectGetMinX(frame),
    screenPoint.y - CGRectGetMinY(frame));
  NSDictionary *cg = cgEvent == NULL ? @{} : @{
    @"event_type": @(CGEventGetType(cgEvent)), @"flags": @(CGEventGetFlags(cgEvent)),
    @"location": PointJSON(CGEventGetLocation(cgEvent)),
    @"timestamp_ns": @(CGEventGetTimestamp(cgEvent)),
    @"field_3_button": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)3)),
    @"field_7_subtype": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)7)),
    @"field_51": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)51)),
    @"field_52": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)52)),
    @"field_91": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)91)),
    @"field_92": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)92)),
    @"window_location_set_argument": mouse ? PointJSON(local) : (id)[NSNull null],
    @"window_location_readback_source": @"NSEvent eventWithCGEvent locationInWindow",
    @"window_location_coordinate_semantics": @"observed_round_trip_only",
    @"nsevent_round_trip_location_in_window": roundTrip == nil
      ? (id)[NSNull null] : PointJSON(roundTrip.locationInWindow)
  };
  NSDictionary *ns = event == nil ? @{} : @{
    @"type": @(event.type), @"subtype": @(event.subtype),
    @"timestamp_seconds": @(event.timestamp), @"window_number": @(event.windowNumber),
    @"location_in_window": PointJSON(event.locationInWindow),
    @"location_argument_screen": mouse ? PointJSON(screenPoint) : (id)[NSNull null],
    @"modifier_flags": @(event.modifierFlags),
    @"data1": event.type == (NSEventType)13 ? @(event.data1) : (id)[NSNull null],
    @"data2": event.type == (NSEventType)13 ? @(event.data2) : (id)[NSNull null],
    @"event_number": mouse ? @(event.eventNumber) : (id)[NSNull null],
    @"click_count": mouse ? @(event.clickCount) : (id)[NSNull null],
    @"pressure": mouse ? @(event.pressure) : (id)[NSNull null]
  };
  return @{
    @"name": name, @"prebuilt": @(event != nil && cgEvent != NULL && roundTrip != nil),
    @"nsevent_type": event == nil ? (id)[NSNull null] : @(event.type),
    @"nsevent_subtype": event == nil ? (id)[NSNull null] : @(event.subtype),
    @"nsevent_readback": ns, @"nsevent_round_trip": roundTrip == nil
      ? (id)[NSNull null] : @{ @"type": @(roundTrip.type), @"subtype": @(roundTrip.subtype),
        @"window_number": @(roundTrip.windowNumber),
        @"location_in_window": PointJSON(roundTrip.locationInWindow) },
    @"cg_readback": cg, @"error": [NSNull null],
    @"explicit_window_id": @(windowID)
  };
}

// 在第一条通知前逐字段确认 factory 真正生成了窗口关联三事件，不把报告值当成 event 输入。
static BOOL HostWindowActivationEventsValid(NSArray<NSDictionary *> *events,
    NSInteger windowID, CGPoint point) {
  if (events.count != 3) return NO;
  NSEvent *activated = events[0][@"nsevent"];
  CGEventRef activatedCG = (CGEventRef)[events[0][@"cg_event"] pointerValue];
  if (activated == nil || activatedCG == NULL || activated.type != (NSEventType)13 ||
      activated.subtype != (NSEventSubtype)1 || activated.windowNumber != windowID ||
      activated.modifierFlags != (NSEventModifierFlags)0xc0000 ||
      activated.data1 != 0 || activated.data2 != 0 ||
      CGEventGetType(activatedCG) != (CGEventType)13 ||
      CGEventGetFlags(activatedCG) != (CGEventFlags)0xc0000) return NO;
  const NSEventType expectedTypes[] = { NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp };
  for (NSUInteger index = 0; index < 2; index++) {
    NSDictionary *record = events[index + 1];
    NSEvent *event = record[@"nsevent"];
    CGEventRef cg = (CGEventRef)[record[@"cg_event"] pointerValue];
    if (event == nil || cg == NULL || event.type != expectedTypes[index] ||
        event.windowNumber != windowID || event.eventNumber != (NSInteger)index + 1 ||
        event.clickCount != 1 || event.pressure != 1.0 ||
        CGEventGetType(cg) != CuaEventType(index == 0 ? CuaPrimerDown : CuaPrimerUp) ||
        CGEventGetFlags(cg) != 0 ||
        CGEventGetIntegerValueField(cg, (CGEventField)3) != 0 ||
        CGEventGetIntegerValueField(cg, (CGEventField)7) != 3 ||
        CGEventGetIntegerValueField(cg, (CGEventField)91) != windowID ||
        CGEventGetIntegerValueField(cg, (CGEventField)92) != windowID ||
        CGEventGetIntegerValueField(cg, (CGEventField)52) != 0 ||
        !Near(CGEventGetLocation(cg).x, point.x) ||
        !Near(CGEventGetLocation(cg).y, point.y)) return NO;
  }
  return YES;
}

// 用公开 NSEvent 工厂预构造指定通知，并验证 CGEvent 与 NSEvent 往返；不设置鼠标字段或窗口 tag。
static NSDictionary *CreateFocusNotificationEvent(NSString *name, NSEventType type,
    NSEventSubtype subtype, CGEventRef *eventOut) {
  if (eventOut == NULL) return @{@"name": name, @"prebuilt": @NO,
    @"error": @"event output pointer missing"};
  *eventOut = NULL;
  CGEventRef retainedEvent = NULL;
  NSEvent *created = nil;
  @try {
    created = [NSEvent otherEventWithType:type location:NSZeroPoint modifierFlags:0
      timestamp:0.0 windowNumber:0 context:nil subtype:subtype data1:0 data2:0];
    if (created == nil) return @{@"name": name, @"prebuilt": @NO,
      @"error": @"NSEvent factory returned nil"};
    CGEventRef borrowedEvent = created.CGEvent;
    if (borrowedEvent == NULL) return @{@"name": name, @"prebuilt": @NO,
      @"nsevent_type": @(created.type), @"nsevent_subtype": @(created.subtype),
      @"error": @"NSEvent.CGEvent returned NULL"};
    CFRetain(borrowedEvent);
    retainedEvent = borrowedEvent;
    NSEvent *roundTrip = [NSEvent eventWithCGEvent:retainedEvent];
    CGEventType cgType = CGEventGetType(retainedEvent);
    int64_t mouseSubtypeField = CGEventGetIntegerValueField(retainedEvent, kCGMouseEventSubtype);
    BOOL roundTripMatches = roundTrip != nil && roundTrip.type == created.type &&
      roundTrip.subtype == created.subtype && cgType == (CGEventType)created.type;
    NSDictionary *report = @{
      @"name": name, @"prebuilt": @(roundTripMatches),
      @"nsevent_type": @(created.type), @"nsevent_subtype": @(created.subtype),
      @"nsevent_subtype_raw16": @((uint16_t)created.subtype),
      @"nsevent_timestamp_seconds": @(created.timestamp),
      @"nsevent_window_number": @(created.windowNumber),
      @"nsevent_location_in_window": PointJSON(created.locationInWindow),
      @"nsevent_modifier_flags": @(created.modifierFlags),
      @"nsevent_data1": @(created.data1), @"nsevent_data2": @(created.data2),
      @"cg_event_nonnull": @YES, @"cg_event_type": @(cgType),
      @"cg_mouse_subtype_field_7": @(mouseSubtypeField),
      @"cg_flags": @(CGEventGetFlags(retainedEvent)),
      @"cg_location": PointJSON(CGEventGetLocation(retainedEvent)),
      @"cg_timestamp_before_post_ns": @(CGEventGetTimestamp(retainedEvent)),
      @"round_trip_created": @(roundTrip != nil),
      @"round_trip_nsevent_type": roundTrip == nil ? (id)[NSNull null] : @(roundTrip.type),
      @"round_trip_nsevent_subtype": roundTrip == nil ? (id)[NSNull null] : @(roundTrip.subtype),
      @"factory_arguments": @{
        @"location": PointJSON(NSZeroPoint), @"modifier_flags": @0,
        @"timestamp_seconds": @0, @"window_number": @0, @"context_is_nil": @YES,
        @"data1": @0, @"data2": @0
      },
      @"mouse_subtype_field_was_set": @NO,
      @"window_tag_was_set": @NO
    };
    if (roundTripMatches) {
      *eventOut = retainedEvent;
      retainedEvent = NULL;
    }
    return report;
  } @catch (NSException *exception) {
    return @{
      @"name": name, @"prebuilt": @NO, @"cg_event_nonnull": @(retainedEvent != NULL),
      @"exception_name": exception.name ?: @"NSException",
      @"error": @"AppKit threw during event construction or round trip"
    };
  } @finally {
    if (retainedEvent != NULL) CFRelease(retainedEvent);
  }
}

// 比较两轮严格 runtime 绑定，包含 process/window/geometry/owner 与 AX hit 结果。
static BOOL FocusNotificationRuntimeBindingMatches(NSDictionary *before, NSDictionary *after) {
  NSDictionary *beforeOwner = before[@"runtime_window_owner"];
  NSDictionary *afterOwner = after[@"runtime_window_owner"];
  return [before[@"runtime_validation_passed"] boolValue] &&
    [after[@"runtime_validation_passed"] boolValue] &&
    [before[@"runtime_binding_identity"] isEqual:after[@"runtime_binding_identity"]] &&
    [beforeOwner[@"owner_lookup_succeeded"] boolValue] &&
    [afterOwner[@"owner_lookup_succeeded"] boolValue] &&
    [beforeOwner[@"owner_pid"] intValue] == [afterOwner[@"owner_pid"] intValue] &&
    [beforeOwner[@"owner_connection_id"] intValue] == [afterOwner[@"owner_connection_id"] intValue];
}

// host drag 独立确认外层 window owner PID 与动态 connection，不借用 runtime owner 字段。
static BOOL FocusHostWindowOwnerMatches(NSDictionary *before, NSDictionary *after,
    pid_t hostPID) {
  return [before[@"owner_lookup_succeeded"] boolValue] &&
    [after[@"owner_lookup_succeeded"] boolValue] &&
    [before[@"owner_pid"] intValue] == hostPID &&
    [after[@"owner_pid"] intValue] == hostPID &&
    [before[@"owner_connection_id"] intValue] > 0 &&
    [before[@"owner_connection_id"] intValue] ==
      [after[@"owner_connection_id"] intValue];
}

typedef struct {
  const CuaRuntimeTargetSpec *spec;
  NSDictionary *initialBinding;
  NSDictionary *initialHostOwner;
  NSDictionary *baselineSample;
  CuaGlobalFocusSnapshot *baselineFocus;
  AXUIElementRef systemWide;
  NSMutableArray *samples;
  NSMutableArray *guardSamples;
  NSMutableArray *routes;
  CGEventRef activatedEvent;
  NSDictionary *activatedBuild;
  pid_t receiverPID;
  int receiverWindowID;
  uint64_t *previousTimestamp;
  BOOL *activatedPosted;
  NSUInteger *notificationPostCount;
  CuaPostAccounting *mouseAccounting;
  BOOL windowActivationPointMode;
  CGPoint activationPoint;
  CGRect targetRect;
  NSArray *activationDisplayLayout;
  CGEventRef activationPointDownEvent;
  CGEventRef activationPointUpEvent;
  BOOL *researchStopped;
  NSString * __strong *errorText;
} CuaHostActivatedDragContext;

// 复核 typed ActivationPoint 与活动显示器布局；刷新结果只返回点和布局，不触发 AX action。
static BOOL HostActivatedDragPointAndDisplayCheck(CuaHostActivatedDragContext *context,
    NSDictionary *binding, CGPoint *currentPointOut, NSArray **currentLayoutOut) {
  if (currentPointOut != NULL) *currentPointOut = CGPointZero;
  if (currentLayoutOut != NULL) *currentLayoutOut = @[];
  CGPoint currentPoint = CGPointZero;
  BOOL pointKnown = CuaExtractValidatedActivationPoint(binding, &currentPoint);
  CGRect *displayBounds = NULL;
  size_t displayCount = 0;
  NSString *displayError = nil;
  BOOL displaysRead = ReadActiveDisplayBounds(&displayBounds, &displayCount, &displayError);
  NSArray *layout = displaysRead ? DisplayBoundsJSON(displayBounds, displayCount) : @[];
  BOOL stable = pointKnown && displaysRead && HostWindowActivationPointAndLayoutStable(
    context->activationPoint, currentPoint, context->activationDisplayLayout, layout,
    context->targetRect, displayBounds, displayCount);
  free(displayBounds);
  if (currentPointOut != NULL && pointKnown) *currentPointOut = currentPoint;
  if (currentLayoutOut != NULL) *currentLayoutOut = layout;
  (void)displayError;
  return stable;
}

typedef enum {
  CuaHostDragActivationPreflight,
  CuaHostDragMousePost,
  CuaHostDragSafetyUp
} CuaHostDragGuardPurpose;

typedef BOOL (*CuaHostDragProtectionCheck)(void *, NSString *, CuaHostDragGuardPurpose, BOOL *);
typedef BOOL (*CuaHostDragActivationGate)(void *);

// recipe runner 的可选上下文；旧 runtime/native/sky recipe 传 NULL，行为不变。
typedef struct {
  BOOL hostReceiver;
  BOOL windowActivationPointMode;
  CGEventRef activationPointDownEvent;
  CGEventRef activationPointUpEvent;
  CuaHostDragProtectionCheck protectionCheck;
  CuaHostDragActivationGate activationGate;
  void *context;
  NSMutableArray *sharedRoutes;
  uint64_t *sharedTimestamp;
} CuaRecipeExecutionOptions;

static NSDictionary *RunCuaRecipeProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
    int boundsX, int boundsY, int boundsWidth, int boundsHeight,
    const CuaRuntimeTargetSpec *runtimeSpec, CuaRecipeMode recipeMode,
    CuaRecipeExecutionOptions *executionOptions);

// configuredDelayAfterMs 只记录调用点紧随 post 的既有 usleep，不触发或改变等待行为。
static BOOL PostFocusNotification(CGEventRef notification, NSString *name,
    NSDictionary *eventReport, pid_t receiverPID, int receiverWindowID,
    NSString *receiverLayer, uint64_t *previousTimestamp,
    unsigned int configuredDelayAfterMs, NSNumber *guardElapsedNs, BOOL *postedOut,
    NSUInteger *postCount, NSMutableArray *routes, NSString **error) {
  if (postedOut == NULL) {
    if (error != NULL) *error = @"post 状态输出缺失；该通知没有投递";
    return NO;
  }
  *postedOut = NO;
  if (!StampNativeEventNow(notification, previousTimestamp)) {
    if (error != NULL) *error = @"当前单调时间戳不可用或未严格递增；该通知没有投递";
    return NO;
  }
  uint64_t postStartedNs = (uint64_t)CurrentMonotonicTimestampNanoseconds();
  CGEventPostToPid(receiverPID, notification);
  uint64_t postFinishedNs = (uint64_t)CurrentMonotonicTimestampNanoseconds();
  RecordFocusNotificationPost(postedOut, postCount);
  if (routes != nil) {
    NSMutableDictionary *route = [@{
    @"event": name, @"post_route": @"CGEventPostToPid(pid,event)",
    @"receiver_layer": receiverLayer ?: @"runtime",
    @"receiver_pid": @(receiverPID), @"receiver_window_id": @(receiverWindowID),
    @"post_called": @YES,
    @"event_type": @(CGEventGetType(notification)),
    @"subtype_field_7_kCGMouseEventSubtype": @(
      CGEventGetIntegerValueField(notification, kCGMouseEventSubtype)),
    @"timestamp_ns": @(CGEventGetTimestamp(notification)),
    @"flags": @(CGEventGetFlags(notification)),
    @"target_pid_field": @(
      CGEventGetIntegerValueField(notification, kCGEventTargetUnixProcessID)),
    @"nsevent_type": eventReport[@"nsevent_type"] ?: [NSNull null],
    @"nsevent_subtype": eventReport[@"nsevent_subtype"] ?: [NSNull null]
    } mutableCopy];
    [route addEntriesFromDictionary:CuaPostTimingFields(routes, postStartedNs,
      postFinishedNs, @(configuredDelayAfterMs), guardElapsedNs)];
    [routes addObject:route];
  }
  return YES;
}

// 在 host drag 的每个检查点重读 global AX 与双身份；未知焦点会停止后续鼠标事件。
static BOOL HostActivatedDragProtectionCheck(void *opaque, NSString *stage,
    CuaHostDragGuardPurpose purpose, BOOL *safeUpAllowed) {
  CuaHostActivatedDragContext *context = opaque;
  if (safeUpAllowed != NULL) *safeUpAllowed = NO;
  if (context == NULL || context->spec == NULL || context->baselineFocus == NULL) return NO;
  uint64_t guardStartedNs = (uint64_t)CurrentMonotonicTimestampNanoseconds();
  CuaGlobalFocusSnapshot currentFocus = { 0 };
  @try {
  NSDictionary *sample = Sample(stage ?: @"host_drag_guard");
  [context->samples addObject:sample];
  NSDictionary *binding = context->windowActivationPointMode
    ? ValidateRuntimeCuaTargetWithActivationPoint(context->spec)
    : ValidateRuntimeCuaTarget(context->spec);
  NSDictionary *hostOwner = ResolveWindowOwner(context->spec->outerWindowID);
  BOOL runtimeUnchanged = FocusNotificationRuntimeBindingMatches(
    context->initialBinding, binding);
  BOOL hostOwnerUnchanged = FocusHostWindowOwnerMatches(
    context->initialHostOwner, hostOwner, context->spec->outerPID);
  BOOL identityUnchanged = runtimeUnchanged && hostOwnerUnchanged;
  BOOL externalFrontmost = FocusNotificationExternalFrontmost(binding, context->spec, sample);
  CGPoint currentActivationPoint = CGPointZero;
  NSArray *currentDisplayLayout = @[];
  BOOL activationPointAndLayoutUnchanged = !context->windowActivationPointMode ||
    HostActivatedDragPointAndDisplayCheck(context, binding,
      &currentActivationPoint, &currentDisplayLayout);
  NSDictionary *globalAX = CaptureFocusGlobalAXSnapshot(
    context->systemWide, sample, &currentFocus);
  BOOL axCoherent = FocusGlobalAXSnapshotCoherent(sample, &currentFocus);
  BOOL protectionsUnchanged = FocusNotificationProtectionsUnchanged(
    context->baselineSample, sample, context->baselineFocus, &currentFocus) && axCoherent;
  BOOL protectionsAllowProgress = protectionsUnchanged && externalFrontmost &&
    !CuaLeftButtonActive(sample) && activationPointAndLayoutUnchanged;
  BOOL mouseAllowed = purpose == CuaHostDragActivationPreflight
    ? HostActivatedSkyDragActivationPreflightAllowed(
        context->activatedPosted != NULL && *context->activatedPosted,
        protectionsAllowProgress, identityUnchanged)
    : (purpose == CuaHostDragSafetyUp ? identityUnchanged
      : HostActivatedSkyDragMouseGateAllowed(
          context->activatedPosted != NULL && *context->activatedPosted,
          protectionsAllowProgress, identityUnchanged));
  uint64_t guardFinishedNs = (uint64_t)CurrentMonotonicTimestampNanoseconds();
  NSMutableDictionary *guardReport = [@{
    @"stage": stage ?: @"host_drag_guard", @"sample": sample, @"global_ax": globalAX,
    @"guard_started_monotonic_ns": guardStartedNs > 0 ? @(guardStartedNs) : (id)[NSNull null],
    @"guard_finished_monotonic_ns": guardFinishedNs > 0 ? @(guardFinishedNs) : (id)[NSNull null],
    @"guard_elapsed_ns": CuaMonotonicElapsedNanoseconds(guardStartedNs, guardFinishedNs) ?: (id)[NSNull null],
    @"guard_completed": @YES,
    @"runtime_binding_unchanged": @(runtimeUnchanged),
    @"host_window_owner_unchanged": @(hostOwnerUnchanged),
    @"host_and_runtime_background": @(externalFrontmost),
    @"global_ax_references_coherent_and_unchanged": @(protectionsUnchanged),
    @"activation_point_finite_and_unchanged": @(activationPointAndLayoutUnchanged),
    @"activation_point": context->windowActivationPointMode
      ? PointJSON(currentActivationPoint) : (id)[NSNull null],
    @"display_layout_unchanged": @(activationPointAndLayoutUnchanged),
    @"display_layout": context->windowActivationPointMode
      ? currentDisplayLayout : (id)[NSNull null],
    @"left_buttons_clear": @(!CuaLeftButtonActive(sample)),
    @"mouse_post_allowed": @(mouseAllowed),
    @"safety_up_identity_allowed": @(identityUnchanged),
    @"guard_purpose": @(purpose),
    @"safety_up_check": @(purpose == CuaHostDragSafetyUp)
  } mutableCopy];
  [context->guardSamples addObject:guardReport];
  // 只有 identity 与完整 guard report 都成功后才允许使用预构造 safety up。
  if (safeUpAllowed != NULL && purpose == CuaHostDragSafetyUp)
    *safeUpAllowed = identityUnchanged;
  if (!mouseAllowed) {
    if (context->researchStopped != NULL) *context->researchStopped = YES;
    if (context->errorText != NULL && *context->errorText == nil) {
      *context->errorText = identityUnchanged
        ? @"host mouse guard 检测到全局 AX、前台、cursor 或 buttons 变化"
        : @"host mouse guard 检测到 runtime 双绑定或外层 host owner PID/connection 变化";
    }
  }
  return mouseAllowed;
  } @catch (NSException *exception) {
    uint64_t guardFinishedNs = (uint64_t)CurrentMonotonicTimestampNanoseconds();
    @try {
      [context->guardSamples addObject:@{
        @"stage": stage ?: @"host_drag_guard",
        @"guard_started_monotonic_ns": guardStartedNs > 0 ? @(guardStartedNs) : (id)[NSNull null],
        @"guard_finished_monotonic_ns": guardFinishedNs > 0 ? @(guardFinishedNs) : (id)[NSNull null],
        @"guard_elapsed_ns": CuaMonotonicElapsedNanoseconds(guardStartedNs, guardFinishedNs) ?: (id)[NSNull null],
        @"guard_completed": @NO,
        @"exception_name": exception.name ?: @"NSException"
      }];
    } @catch (NSException *reportException) {
      (void)reportException;
    }
    if (context->researchStopped != NULL) *context->researchStopped = YES;
    if (context->errorText != NULL && *context->errorText == nil)
      *context->errorText = @"host guard/sample/log exception; safety decision unknown";
    return NO;
  } @finally {
    ReleaseFocusGlobalAXSnapshot(&currentFocus);
  }
}

// 读取最近一次 host guard 耗时，供紧随其后的实际通知或鼠标 post 记录。
static NSNumber *CuaLastGuardElapsedNanoseconds(CuaHostActivatedDragContext *context) {
  if (context == NULL) return nil;
  NSDictionary *lastGuard = context->guardSamples.lastObject;
  id elapsed = lastGuard[@"guard_elapsed_ns"];
  return [elapsed isKindOfClass:[NSNumber class]] ? elapsed : nil;
}

// 所有八个鼠标事件和安全 up 已预构造后才发 Activated；50ms 后仍须通过保护门。
static BOOL HostActivatedDragActivationGate(void *opaque) {
  CuaHostActivatedDragContext *context = opaque;
  if (context == NULL || context->activatedEvent == NULL ||
      context->activatedPosted == NULL) return NO;
  if (context->windowActivationPointMode && !HostWindowActivationGateAfterMoveAllowed(
      context->mouseAccounting != NULL && context->mouseAccounting->postCount == 1,
      context->researchStopped == NULL || !*context->researchStopped)) {
    if (context->researchStopped != NULL) *context->researchStopped = YES;
    if (context->errorText != NULL && *context->errorText == nil)
      *context->errorText = @"首个 move 未成功投递或此前保护已停止；窗口激活 gate 未运行";
    return NO;
  }
  if (!HostActivatedDragProtectionCheck(context, @"before_host_application_activated",
      CuaHostDragActivationPreflight, NULL)) return NO;
  NSNumber *guardElapsedNs = CuaLastGuardElapsedNanoseconds(context);
  NSString *postError = nil;
  if (!PostFocusNotification(context->activatedEvent, @"application_activated",
      context->activatedBuild, context->receiverPID, context->receiverWindowID, @"host",
      context->previousTimestamp, 50, guardElapsedNs, context->activatedPosted,
      context->notificationPostCount, context->routes, &postError)) {
    if (context->errorText != NULL && *context->errorText == nil)
      *context->errorText = postError ?: @"host Activated timestamp unavailable";
    return NO;
  }
  usleep(50000);
  return HostActivatedDragProtectionCheck(context,
    @"after_host_application_activated_50ms", CuaHostDragMousePost, NULL);
}

// 显式 focus-only PoC：共用严格保护与finally cleanup，只按mode选择首条事件和明确receiver。
static NSDictionary *RunFocusNotificationPair(const CuaRuntimeTargetSpec *spec,
    CuaFocusNotificationExperiment experiment) {
  BOOL applicationActivationMode = experiment != CuaReturnedRuntimeNotification;
  BOOL hostActivatedSkyDragMode = experiment == CuaHostActivatedSkyDrag;
  BOOL hostWindowActivatedSkyDragMode = experiment == CuaHostWindowActivatedSkyDrag;
  BOOL hostActivatedDragMode = hostActivatedSkyDragMode || hostWindowActivatedSkyDragMode;
  pid_t receiverPID = FocusNotificationReceiverPID(spec, experiment);
  int receiverWindowID = FocusNotificationReceiverWindowID(spec, experiment);
  NSString *firstEventName = applicationActivationMode ? @"application_activated" : @"focus_returned";
  NSString *firstPostKey = applicationActivationMode ? @"activated_post_called" : @"returned_post_called";
  NSString *modeName = hostWindowActivatedSkyDragMode ? @"host-window-activated-sky-drag-live" :
    (hostActivatedSkyDragMode ? @"host-activated-sky-drag-live" :
    (experiment == CuaApplicationActivationHost ? @"host-app-activation-live" :
      (experiment == CuaApplicationActivationRuntime ? @"runtime-app-activation-live" :
        @"runtime-focus-notifications-live")));
  NSString *receiverLayer = experiment == CuaApplicationActivationHost || hostActivatedDragMode
    ? @"host" : @"runtime";
  NSMutableDictionary *result = [@{
    @"mode": modeName,
    @"receiver_layer": receiverLayer,
    @"route": @"CGEventPostToPid(pid,event)",
    @"requested_route": @"CGEventPostToPid(pid,event)", @"actual_route": @"none",
    @"post_count": @0, @"input_post_called": @NO,
    @"runtime_validation_called": @NO, @"global_ax_query_called": @NO,
    @"window_discovery_called": @NO, @"screen_sampling_called": @NO,
    @"mouse_event_constructed": @NO, @"global_post_called": @NO,
    @"notification_post_count": @0, @"mouse_post_count": @0,
    @"core_mouse_event_post_count": @0, @"safety_up_count": @0,
    @"total_post_count": @0,
    @"activation_called": @NO, @"raise_called": @NO, @"ax_write_called": @NO,
    @"deactivated_post_called": @NO,
    @"cleanup_attempted": @NO, @"cleanup_skipped": @NO,
    @"cleanup_verified": @NO, @"research_stopped": @NO,
    @"activation_point_used": @(hostWindowActivatedSkyDragMode),
    @"activation_factory_route": hostWindowActivatedSkyDragMode
      ? @"window_activation_point" : (id)[NSNull null],
    @"focus_restoration_claimed": @NO,
    @"interpretation": @"只记录通知投递调用与全局焦点保护；不证明指定接收应用成为 key，也不证明焦点恢复"
  } mutableCopy];
  if (hostWindowActivatedSkyDragMode)
    [result addEntriesFromDictionary:HostWindowActivationPointReportFields(NO, CGPointZero)];
  result[firstPostKey] = @NO;
  CGEventRef firstEvent = NULL, deactivatedEvent = NULL;
  AXUIElementRef systemWide = NULL;
  CuaGlobalFocusSnapshot baselineFocus = { 0 };
  CuaGlobalFocusSnapshot preflightFocus = { 0 };
  CuaGlobalFocusSnapshot afterReturnedFocus = { 0 };
  CuaGlobalFocusSnapshot cleanupFocus = { 0 };
  CuaGlobalFocusSnapshot afterCleanupFocus = { 0 };
  NSDictionary *baselineSample = nil;
  NSDictionary *initialBinding = nil;
  NSDictionary *initialHostOwner = nil;
  NSDictionary *firstBuild = nil, *deactivatedBuild = nil;
  NSMutableArray *events = [NSMutableArray arrayWithCapacity:2];
  NSMutableArray *routes = [NSMutableArray arrayWithCapacity:2];
  NSMutableArray *samples = [NSMutableArray arrayWithCapacity:4];
  NSMutableArray *guardSamples = [NSMutableArray array];
  NSArray<NSDictionary *> *windowActivationEventRecords = nil;
  NSDictionary *activationFactoryReport = nil;
  CGPoint activationPoint = CGPointZero;
  NSArray *activationDisplayLayout = nil;
  CGEventRef activationPointDownEvent = NULL, activationPointUpEvent = NULL;
  NSUInteger postCount = 0;
  NSUInteger mousePostCount = 0, coreMousePostCount = 0, safetyUpCount = 0;
  uint64_t previousTimestamp = 0;
  BOOL firstEventPosted = NO, deactivatedPosted = NO;
  BOOL cleanupAttempted = NO, cleanupSkipped = NO, cleanupVerified = NO;
  BOOL researchStopped = NO;
  BOOL activationPointKnown = NO;
  NSString *errorText = nil, *cleanupSkipReason = nil;
  NSNumber *initialPreflightGuardElapsedNs = nil;
  CuaPostAccounting mouseAccounting = { .releaseIndex = 0 };

  @try {
    result[@"runtime_validation_called"] = @YES;
    initialBinding = hostWindowActivatedSkyDragMode
      ? ValidateRuntimeCuaTargetWithActivationPoint(spec)
      : ValidateRuntimeCuaTarget(spec);
    result[@"runtime_binding_initial"] = initialBinding;
    if (![initialBinding[@"runtime_validation_passed"] boolValue]) {
      errorText = initialBinding[@"error"] ?: @"严格 runtime PID/window/owner/bounds/AX 回指检查失败";
    } else {
      if (hostActivatedDragMode) {
        initialHostOwner = ResolveWindowOwner(spec->outerWindowID);
        if (![initialHostOwner[@"owner_lookup_succeeded"] boolValue] ||
            [initialHostOwner[@"owner_pid"] intValue] != spec->outerPID ||
            [initialHostOwner[@"owner_connection_id"] intValue] <= 0) {
          errorText = @"外层 host window owner PID/connection 无法只读确认；0 post";
        }
      }
      if (errorText != nil) {
        result[@"host_window_owner_initial"] = initialHostOwner ?: [NSNull null];
      } else {
      NSEventType firstEventType = applicationActivationMode ?
        NSEventTypeAppKitDefined : (NSEventType)21;
      NSEventSubtype firstEventSubtype = applicationActivationMode ?
        (NSEventSubtype)1 : (NSEventSubtype)(int16_t)-32768;
      if (hostWindowActivatedSkyDragMode) {
        activationPointKnown = CuaExtractValidatedActivationPoint(initialBinding, &activationPoint);
        CGRect targetRect = CGRectMake(spec->outerX, spec->outerY,
          spec->outerWidth, spec->outerHeight);
        CGRect *displayBounds = NULL;
        size_t displayCount = 0;
        NSString *displayError = nil;
        BOOL displaysRead = ReadActiveDisplayBounds(&displayBounds, &displayCount, &displayError);
        activationDisplayLayout = displaysRead
          ? DisplayBoundsJSON(displayBounds, displayCount) : @[];
        BOOL pointSafe = displaysRead && HostWindowActivationPointValid(activationPointKnown,
          activationPoint, targetRect, displayBounds, displayCount);
        if (!pointSafe) {
          errorText = !activationPointKnown
            ? @"AXActivationPoint 缺失、类型错误或非有限；0 post 且不使用 fallback"
            : (displayError ?: @"AXActivationPoint 位于显示器或游戏窗内；0 post 且不使用 fallback");
        } else {
          NSDictionary *built = ZWA_BuildWindowActivationEvents(receiverWindowID,
            targetRect, YES, activationPoint, ZWA_ResolveWindowLocationSetter());
          windowActivationEventRecords = built[@"events"];
          BOOL factoryValid = [built[@"route"] isEqual:@"window_activation_point"] &&
            [built[@"construction_error"] isEqual:[NSNull null]] &&
            HostWindowActivationEventsValid(windowActivationEventRecords,
              receiverWindowID, activationPoint);
          NSArray *labels = @[@"application_activated_window",
            @"activation_point_mouse_down", @"activation_point_mouse_up"];
          NSMutableArray *factoryEvents = [NSMutableArray arrayWithCapacity:windowActivationEventRecords.count];
          for (NSUInteger index = 0; index < windowActivationEventRecords.count; index++)
            [factoryEvents addObject:HostWindowActivationEventReport(labels[index],
              windowActivationEventRecords[index], receiverWindowID, activationPoint, targetRect)];
          activationFactoryReport = @{
            @"route": built[@"route"] ?: @"none",
            @"event_count": @(factoryEvents.count), @"events": factoryEvents,
            @"construction_error": built[@"construction_error"] ?: @"factory report missing",
            @"events_validated": @(factoryValid), @"screen_point": PointJSON(activationPoint),
            @"explicit_window_frame": @{
              @"x": @(spec->outerX), @"y": @(spec->outerY),
              @"width": @(spec->outerWidth), @"height": @(spec->outerHeight)
            }, @"display_layout": activationDisplayLayout
          };
          if (factoryValid) {
            firstEvent = (CGEventRef)[windowActivationEventRecords[0][@"cg_event"] pointerValue];
            CFRetain(firstEvent);
            activationPointDownEvent = (CGEventRef)[windowActivationEventRecords[1][@"cg_event"] pointerValue];
            activationPointUpEvent = (CGEventRef)[windowActivationEventRecords[2][@"cg_event"] pointerValue];
            firstBuild = factoryEvents[0];
            [events addObject:firstBuild];
            [events addObject:CreateFocusNotificationEvent(@"deactivated_cleanup",
              NSEventTypeAppKitDefined, (NSEventSubtype)2, &deactivatedEvent)];
            deactivatedBuild = events.lastObject;
          } else {
            errorText = built[@"construction_error"] == [NSNull null]
              ? @"windowed Activated 与 AXActivationPoint down/up 读回不符合静态字段；0 post"
              : built[@"construction_error"];
          }
        }
        free(displayBounds);
        result[@"activation_factory"] = activationFactoryReport ?: [NSNull null];
        [result addEntriesFromDictionary:HostWindowActivationPointReportFields(
          activationPointKnown, activationPoint)];
        result[@"activation_display_layout_initial"] = activationDisplayLayout ?: (id)[NSNull null];
      } else {
        firstBuild = CreateFocusNotificationEvent(firstEventName, firstEventType,
          firstEventSubtype, &firstEvent);
        deactivatedBuild = CreateFocusNotificationEvent(@"deactivated_cleanup",
          NSEventTypeAppKitDefined, (NSEventSubtype)2, &deactivatedEvent);
        [events addObject:firstBuild];
        [events addObject:deactivatedBuild];
      }
      if (errorText == nil && (firstEvent == NULL || deactivatedEvent == NULL ||
          ![firstBuild[@"prebuilt"] boolValue] || ![deactivatedBuild[@"prebuilt"] boolValue])) {
        errorText = @"首条通知或 Deactivated NSEvent/CGEvent 预构造与往返验证失败；没有投递";
      }
      if (errorText == nil) {
        baselineSample = Sample(@"before");
        [samples addObject:baselineSample];
        result[@"global_ax_query_called"] = @YES;
        systemWide = AXUIElementCreateSystemWide();
        if (systemWide != NULL) AXUIElementSetMessagingTimeout(systemWide, 0.75f);
        NSDictionary *baselineAX = CaptureFocusGlobalAXSnapshot(systemWide, baselineSample, &baselineFocus);
        BOOL baselineComplete = FocusGlobalAXSnapshotCoherent(baselineSample, &baselineFocus);
        BOOL externalFrontmost = FocusNotificationExternalFrontmost(
          initialBinding, spec, baselineSample);
        BOOL buttonsClear = !CuaLeftButtonActive(baselineSample);
        result[@"baseline"] = @{
          @"sample": baselineSample, @"global_ax": baselineAX,
          @"global_ax_complete_and_matches_frontmost": @(baselineComplete),
          @"host_and_runtime_background": @(externalFrontmost),
          @"left_buttons_clear": @(buttonsClear)
        };
        if (hostActivatedDragMode)
          result[@"host_window_owner_initial"] = initialHostOwner;
        if (!baselineComplete || !externalFrontmost || !buttonsClear) {
          errorText = @"完整 global AX baseline、外部前台或双左键释放门失败；0 post";
        } else {
          result[@"runtime_validation_called"] = @YES;
          uint64_t preflightGuardStartedNs =
            (uint64_t)CurrentMonotonicTimestampNanoseconds();
          NSDictionary *preflightBinding = hostWindowActivatedSkyDragMode
            ? ValidateRuntimeCuaTargetWithActivationPoint(spec)
            : ValidateRuntimeCuaTarget(spec);
          NSString *preflightLabel = applicationActivationMode ?
            @"immediately_before_activation" : @"immediately_before_returned";
          NSDictionary *preflightSample = Sample(preflightLabel);
          [samples addObject:preflightSample];
          result[@"global_ax_query_called"] = @YES;
          NSDictionary *preflightAX = CaptureFocusGlobalAXSnapshot(systemWide, preflightSample, &preflightFocus);
          BOOL bindingUnchanged = FocusNotificationRuntimeBindingMatches(initialBinding, preflightBinding);
          BOOL protectionUnchanged = FocusNotificationProtectionsUnchanged(
            baselineSample, preflightSample, &baselineFocus, &preflightFocus) &&
            FocusGlobalAXSnapshotCoherent(preflightSample, &preflightFocus);
          CGPoint preflightActivationPoint = CGPointZero;
          CGRect *preflightDisplays = NULL;
          size_t preflightDisplayCount = 0;
          NSString *preflightDisplayError = nil;
          BOOL preflightDisplaysRead = !hostWindowActivatedSkyDragMode ||
            ReadActiveDisplayBounds(&preflightDisplays, &preflightDisplayCount, &preflightDisplayError);
          NSArray *preflightDisplayLayout = !hostWindowActivatedSkyDragMode ? nil :
            (preflightDisplaysRead ? DisplayBoundsJSON(preflightDisplays, preflightDisplayCount) : @[]);
          BOOL activationPointStable = !hostWindowActivatedSkyDragMode ||
            (CuaExtractValidatedActivationPoint(preflightBinding, &preflightActivationPoint) &&
             HostWindowActivationPointAndLayoutStable(activationPoint, preflightActivationPoint,
               activationDisplayLayout, preflightDisplayLayout,
               CGRectMake(spec->outerX, spec->outerY, spec->outerWidth, spec->outerHeight),
               preflightDisplays, preflightDisplayCount));
          free(preflightDisplays);
          BOOL preflightAllowed = FocusNotificationPreflightAllowed(
            [preflightBinding[@"runtime_validation_passed"] boolValue],
            FocusGlobalAXSnapshotCoherent(preflightSample, &preflightFocus),
            FocusNotificationExternalFrontmost(preflightBinding, spec, preflightSample),
            !CuaLeftButtonActive(preflightSample), bindingUnchanged, protectionUnchanged);
          preflightAllowed = preflightAllowed && activationPointStable;
          uint64_t preflightGuardFinishedNs =
            (uint64_t)CurrentMonotonicTimestampNanoseconds();
          initialPreflightGuardElapsedNs =
            CuaMonotonicElapsedNanoseconds(preflightGuardStartedNs, preflightGuardFinishedNs);
          result[applicationActivationMode ? @"immediately_before_activation" :
            @"immediately_before_returned"] = @{
            @"sample": preflightSample, @"global_ax": preflightAX,
            @"guard_started_monotonic_ns": preflightGuardStartedNs > 0
              ? @(preflightGuardStartedNs) : (id)[NSNull null],
            @"guard_finished_monotonic_ns": preflightGuardFinishedNs > 0
              ? @(preflightGuardFinishedNs) : (id)[NSNull null],
            @"guard_elapsed_ns": initialPreflightGuardElapsedNs ?: (id)[NSNull null],
            @"runtime_binding_unchanged": @(bindingUnchanged),
            @"global_ax_refs_and_frontmost_cursor_buttons_unchanged": @(protectionUnchanged),
            @"preflight_allowed": @(preflightAllowed),
            @"activation_point_stable": @(activationPointStable),
            @"activation_point": hostWindowActivatedSkyDragMode
              ? PointJSON(preflightActivationPoint) : (id)[NSNull null],
            @"display_layout_unchanged": @(activationPointStable),
            @"display_layout": hostWindowActivatedSkyDragMode
              ? preflightDisplayLayout : (id)[NSNull null]
          };
          ReleaseFocusGlobalAXSnapshot(&preflightFocus);
          if (!preflightAllowed) {
            errorText = @"第一条通知前 runtime identity 或全局焦点保护已变化；0 post";
          } else if (hostActivatedDragMode) {
            CuaHostActivatedDragContext dragContext = {
              .spec = spec, .initialBinding = initialBinding,
              .initialHostOwner = initialHostOwner, .baselineSample = baselineSample,
              .baselineFocus = &baselineFocus, .systemWide = systemWide,
              .samples = samples, .guardSamples = guardSamples, .routes = routes,
              .activatedEvent = firstEvent, .activatedBuild = firstBuild,
              .receiverPID = receiverPID, .receiverWindowID = receiverWindowID,
              .previousTimestamp = &previousTimestamp, .activatedPosted = &firstEventPosted,
              .notificationPostCount = &postCount, .researchStopped = &researchStopped,
              .mouseAccounting = &mouseAccounting,
              .windowActivationPointMode = hostWindowActivatedSkyDragMode,
              .activationPoint = activationPoint,
              .targetRect = CGRectMake(spec->outerX, spec->outerY,
                spec->outerWidth, spec->outerHeight),
              .activationDisplayLayout = activationDisplayLayout,
              .activationPointDownEvent = activationPointDownEvent,
              .activationPointUpEvent = activationPointUpEvent,
              .errorText = &errorText
            };
            CuaRecipeExecutionOptions executionOptions = {
              .hostReceiver = YES,
              .windowActivationPointMode = hostWindowActivatedSkyDragMode,
              .activationPointDownEvent = activationPointDownEvent,
              .activationPointUpEvent = activationPointUpEvent,
              .protectionCheck = HostActivatedDragProtectionCheck,
              .activationGate = HostActivatedDragActivationGate,
              .context = &dragContext, .sharedRoutes = routes,
              .sharedTimestamp = &previousTimestamp
            };
            NSDictionary *mouseResult = RunCuaRecipeProbe(receiverPID, receiverWindowID,
              kRuntimeDragStartX, kRuntimeDragStartY, kRuntimeDragEndX, kRuntimeDragEndY,
              spec->outerX, spec->outerY, spec->outerWidth, spec->outerHeight, spec,
              CuaSkyObservedRecipe, &executionOptions);
            result[@"mouse_result"] = mouseResult ?: [NSNull null];
            result[@"mouse_event_constructed"] =
              @([mouseResult[@"prebuilt_event_count"] unsignedIntegerValue] == kCuaSkyObservedEventCount);
            result[@"activation_factory"] = activationFactoryReport ?: (id)[NSNull null];
            result[@"global_ax_guard_samples"] = guardSamples;
            mousePostCount = mouseAccounting.postCount;
            coreMousePostCount = mouseAccounting.corePostCount;
            safetyUpCount = mouseAccounting.safetyUpCount;
            if ([mouseResult[@"status"] isEqual:@"stopped"]) researchStopped = YES;
            if ([mouseResult[@"error"] length] > 0 && errorText == nil)
              errorText = mouseResult[@"error"];
            if (firstEventPosted) result[firstPostKey] = @YES;
          } else if (!PostFocusNotification(firstEvent, firstEventName,
              firstBuild, receiverPID, receiverWindowID, receiverLayer,
              &previousTimestamp, 50, initialPreflightGuardElapsedNs, &firstEventPosted,
              &postCount, routes, &errorText)) {
            // 时间戳失败在首个 post 前停止。
          } else {
            result[firstPostKey] = @YES;
            usleep(50000);
            NSString *afterFirstLabel = applicationActivationMode ?
              @"after_activation_50ms" : @"after_returned_50ms";
            NSDictionary *afterFirstSample = Sample(afterFirstLabel);
            [samples addObject:afterFirstSample];
            result[@"global_ax_query_called"] = @YES;
            NSDictionary *afterFirstAX = CaptureFocusGlobalAXSnapshot(
              systemWide, afterFirstSample, &afterReturnedFocus);
            BOOL protectedAfterFirst = FocusNotificationProtectionsUnchanged(
              baselineSample, afterFirstSample, &baselineFocus, &afterReturnedFocus) &&
              FocusGlobalAXSnapshotCoherent(afterFirstSample, &afterReturnedFocus);
            BOOL externalAfterFirst = FocusNotificationExternalFrontmost(
              initialBinding, spec, afterFirstSample);
            result[applicationActivationMode ? @"after_activation" : @"after_returned"] = @{
              @"sample": afterFirstSample, @"global_ax": afterFirstAX,
              @"frontmost_cursor_buttons_and_global_ax_unchanged": @(protectedAfterFirst),
              @"host_and_runtime_background": @(externalAfterFirst)
            };
            if (!protectedAfterFirst || !externalAfterFirst) {
              researchStopped = YES;
              errorText = applicationActivationMode ?
                @"ApplicationActivated 后保护状态变化；停止研究，cleanup 仅由 finally 安全门决定" :
                @"Returned 后保护状态变化；停止研究，cleanup 仅由 finally 安全门决定";
            }
            ReleaseFocusGlobalAXSnapshot(&afterReturnedFocus);
          }
        }
      }
      }
    }
  } @catch (NSException *exception) {
    errorText = [NSString stringWithFormat:@"focus notification PoC 捕获异常 %@；finally 仍核验安全 cleanup",
      exception.name ?: @"NSException"];
    if (firstEventPosted) researchStopped = YES;
  } @finally {
    if (FocusNotificationCleanupRequired(firstEventPosted, deactivatedPosted)) {
      cleanupAttempted = YES;
      @try {
        uint64_t cleanupGuardStartedNs =
          (uint64_t)CurrentMonotonicTimestampNanoseconds();
        result[@"runtime_validation_called"] = @YES;
        NSDictionary *cleanupBinding = hostWindowActivatedSkyDragMode
          ? ValidateRuntimeCuaTargetWithActivationPoint(spec)
          : ValidateRuntimeCuaTarget(spec);
        NSDictionary *cleanupHostOwner = hostActivatedDragMode
          ? ResolveWindowOwner(spec->outerWindowID) : nil;
        NSDictionary *cleanupSample = Sample(@"immediately_before_deactivated_cleanup");
        [samples addObject:cleanupSample];
        result[@"global_ax_query_called"] = @YES;
        NSDictionary *cleanupAX = CaptureFocusGlobalAXSnapshot(systemWide, cleanupSample, &cleanupFocus);
        BOOL runtimeUnchanged = FocusNotificationRuntimeBindingMatches(initialBinding, cleanupBinding);
        BOOL hostOwnerUnchanged = !hostActivatedDragMode ||
          FocusHostWindowOwnerMatches(initialHostOwner, cleanupHostOwner, spec->outerPID);
        runtimeUnchanged = runtimeUnchanged && hostOwnerUnchanged;
        BOOL externalFrontmost = FocusNotificationExternalFrontmost(
          cleanupBinding, spec, cleanupSample);
        CGPoint cleanupActivationPoint = CGPointZero;
        CGRect *cleanupDisplays = NULL;
        size_t cleanupDisplayCount = 0;
        NSString *cleanupDisplayError = nil;
        BOOL cleanupDisplaysRead = !hostWindowActivatedSkyDragMode ||
          ReadActiveDisplayBounds(&cleanupDisplays, &cleanupDisplayCount, &cleanupDisplayError);
        NSArray *cleanupDisplayLayout = !hostWindowActivatedSkyDragMode ? nil :
          (cleanupDisplaysRead ? DisplayBoundsJSON(cleanupDisplays, cleanupDisplayCount) : @[]);
        BOOL activationPointStableAtCleanup = !hostWindowActivatedSkyDragMode ||
          (CuaExtractValidatedActivationPoint(cleanupBinding, &cleanupActivationPoint) &&
           HostWindowActivationPointAndLayoutStable(activationPoint, cleanupActivationPoint,
             activationDisplayLayout, cleanupDisplayLayout,
             CGRectMake(spec->outerX, spec->outerY, spec->outerWidth, spec->outerHeight),
             cleanupDisplays, cleanupDisplayCount));
        free(cleanupDisplays);
        BOOL protectionsUnchanged = FocusNotificationProtectionsUnchanged(
          baselineSample, cleanupSample, &baselineFocus, &cleanupFocus) &&
          FocusGlobalAXSnapshotCoherent(cleanupSample, &cleanupFocus) &&
          activationPointStableAtCleanup;
        BOOL axFocusKnown = cleanupFocus.complete && cleanupFocus.applicationPID > 0 &&
          cleanupFocus.focusedElementPID > 0 &&
          FocusGlobalAXSnapshotCoherent(cleanupSample, &cleanupFocus);
        BOOL axFocusExcludesTarget = axFocusKnown &&
          cleanupFocus.applicationPID != spec->outerPID &&
          cleanupFocus.applicationPID != spec->runtimePID &&
          cleanupFocus.focusedElementPID != spec->outerPID &&
          cleanupFocus.focusedElementPID != spec->runtimePID;
        if (FocusNotificationResearchStopRequired(
            protectionsUnchanged, externalFrontmost, runtimeUnchanged)) {
          researchStopped = YES;
          if (errorText == nil)
            errorText = @"cleanup preflight 检测到前台、cursor、按键、global AX 或 runtime 身份变化；停止研究并单独评估安全 cleanup";
        }
        BOOL cleanupAllowed = FocusNotificationCleanupAllowed(
          firstEventPosted, externalFrontmost, runtimeUnchanged, axFocusKnown, axFocusExcludesTarget);
        uint64_t cleanupGuardFinishedNs =
          (uint64_t)CurrentMonotonicTimestampNanoseconds();
        NSNumber *cleanupGuardElapsedNs =
          CuaMonotonicElapsedNanoseconds(cleanupGuardStartedNs, cleanupGuardFinishedNs);
        NSMutableDictionary *cleanupPreflight = [@{
          @"sample": cleanupSample, @"global_ax": cleanupAX,
          @"guard_started_monotonic_ns": cleanupGuardStartedNs > 0
            ? @(cleanupGuardStartedNs) : (id)[NSNull null],
          @"guard_finished_monotonic_ns": cleanupGuardFinishedNs > 0
            ? @(cleanupGuardFinishedNs) : (id)[NSNull null],
          @"guard_elapsed_ns": cleanupGuardElapsedNs ?: (id)[NSNull null],
          @"host_and_runtime_background": @(externalFrontmost),
          @"runtime_identity_unchanged": @(runtimeUnchanged),
          @"host_window_owner_unchanged": @(hostOwnerUnchanged),
          @"global_ax_focus_known": @(axFocusKnown),
          @"global_ax_application_pid": @(cleanupFocus.applicationPID),
          @"global_ax_element_pid": @(cleanupFocus.focusedElementPID),
          @"global_ax_excludes_host_and_runtime": @(axFocusExcludesTarget),
          @"activation_point_stable": @(activationPointStableAtCleanup),
          @"activation_point": hostWindowActivatedSkyDragMode
            ? PointJSON(cleanupActivationPoint) : (id)[NSNull null],
          @"display_layout_unchanged": @(activationPointStableAtCleanup),
          @"display_layout": hostWindowActivatedSkyDragMode
            ? cleanupDisplayLayout : (id)[NSNull null],
          @"deactivated_allowed": @(cleanupAllowed)
        } mutableCopy];
        cleanupPreflight[applicationActivationMode ?
          @"protection_unchanged_since_initial_activation" :
          @"protection_unchanged_since_initial_returned"] = @(protectionsUnchanged);
        result[@"cleanup_preflight"] = cleanupPreflight;
        if (cleanupAllowed) {
          if (PostFocusNotification(deactivatedEvent, @"deactivated_cleanup",
              deactivatedBuild, receiverPID, receiverWindowID, receiverLayer,
              &previousTimestamp, 50, cleanupGuardElapsedNs, &deactivatedPosted,
              &postCount, routes, &errorText)) {
            result[@"deactivated_post_called"] = @YES;
            usleep(50000);
            NSDictionary *afterCleanupSample = Sample(@"after_deactivated_50ms");
            [samples addObject:afterCleanupSample];
            result[@"global_ax_query_called"] = @YES;
            NSDictionary *afterCleanupAX = CaptureFocusGlobalAXSnapshot(
              systemWide, afterCleanupSample, &afterCleanupFocus);
            cleanupVerified = FocusNotificationCleanupStateUnchanged(
              cleanupSample, afterCleanupSample, &cleanupFocus, &afterCleanupFocus);
            if (hostWindowActivatedSkyDragMode) {
              NSDictionary *afterCleanupBinding = ValidateRuntimeCuaTargetWithActivationPoint(spec);
              CGPoint afterCleanupPoint = CGPointZero;
              CGRect *afterCleanupDisplays = NULL;
              size_t afterCleanupDisplayCount = 0;
              NSString *afterCleanupDisplayError = nil;
              BOOL afterCleanupDisplaysRead = ReadActiveDisplayBounds(&afterCleanupDisplays,
                &afterCleanupDisplayCount, &afterCleanupDisplayError);
              NSArray *afterCleanupDisplayLayout = afterCleanupDisplaysRead
                ? DisplayBoundsJSON(afterCleanupDisplays, afterCleanupDisplayCount) : @[];
              BOOL activationPointStableAfterCleanup =
                CuaExtractValidatedActivationPoint(afterCleanupBinding, &afterCleanupPoint) &&
                HostWindowActivationPointAndLayoutStable(cleanupActivationPoint,
                  afterCleanupPoint, cleanupDisplayLayout, afterCleanupDisplayLayout,
                  CGRectMake(spec->outerX, spec->outerY, spec->outerWidth, spec->outerHeight),
                  afterCleanupDisplays, afterCleanupDisplayCount);
              free(afterCleanupDisplays);
              cleanupVerified = cleanupVerified && activationPointStableAtCleanup &&
                activationPointStableAfterCleanup;
            }
            result[@"after_deactivated"] = @{
              @"sample": afterCleanupSample, @"global_ax": afterCleanupAX,
              @"frontmost_cursor_ax_references_and_button_samples_unchanged_during_cleanup": @(cleanupVerified),
              @"left_buttons_clear_after_cleanup": @(!CuaLeftButtonActive(afterCleanupSample)),
              @"verification_scope": @"cleanup interval stability only; not key-window or focus restoration"
            };
            if (!cleanupVerified) {
              researchStopped = YES;
              if (errorText == nil) errorText = @"Deactivated 后 cleanup 区间的前台、光标、AX 引用或按键样本变化";
            }
            ReleaseFocusGlobalAXSnapshot(&afterCleanupFocus);
          } else {
            cleanupSkipped = YES;
            cleanupSkipReason = errorText ?: @"Deactivated timestamp unavailable";
            researchStopped = YES;
          }
        } else {
          cleanupSkipped = YES;
          if (!externalFrontmost) cleanupSkipReason = @"host_or_runtime_no_longer_background";
          else if (!runtimeUnchanged) cleanupSkipReason = @"runtime_PID_window_or_owner_binding_changed";
          else if (!axFocusKnown) cleanupSkipReason = @"global_AX_focused_app_or_element_unknown";
          else cleanupSkipReason = @"global_AX_focus_is_host_or_runtime";
          researchStopped = YES;
        }
        ReleaseFocusGlobalAXSnapshot(&cleanupFocus);
      } @catch (NSException *cleanupException) {
        NSString *cleanupExceptionName = cleanupException.name ?: @"NSException";
        result[@"cleanup_exception"] = cleanupExceptionName;
        if (!deactivatedPosted) {
          cleanupSkipped = YES;
          cleanupSkipReason = [NSString stringWithFormat:@"cleanup_exception_%@", cleanupExceptionName];
        } else {
          errorText = [NSString stringWithFormat:@"Deactivated 已投递，但验证阶段抛出 %@", cleanupExceptionName];
        }
        researchStopped = YES;
      }
    }
    ReleaseFocusGlobalAXSnapshot(&baselineFocus);
    ReleaseFocusGlobalAXSnapshot(&preflightFocus);
    ReleaseFocusGlobalAXSnapshot(&afterReturnedFocus);
    ReleaseFocusGlobalAXSnapshot(&cleanupFocus);
    ReleaseFocusGlobalAXSnapshot(&afterCleanupFocus);
    if (systemWide != NULL) CFRelease(systemWide);
    if (firstEvent != NULL) CFRelease(firstEvent);
    if (deactivatedEvent != NULL) CFRelease(deactivatedEvent);
    ZWA_ReleaseWindowActivationEvents(windowActivationEventRecords);
  }

  if (FocusNotificationCleanupRequired(firstEventPosted, deactivatedPosted) && !cleanupSkipped) {
    cleanupSkipped = YES;
    cleanupSkipReason = @"deactivated_cleanup_not_attempted";
  }
  if (hostActivatedDragMode) {
    // 即使 recipe 报告组装异常，也用 post 后立即记录的外层事实汇总实际鼠标投递数。
    mousePostCount = mouseAccounting.postCount;
    coreMousePostCount = mouseAccounting.corePostCount;
    safetyUpCount = mouseAccounting.safetyUpCount;
    result[@"global_ax_guard_samples"] = guardSamples;
  }
  if (errorText != nil) result[@"error"] = errorText;
  result[@"events"] = events;
  if (hostWindowActivatedSkyDragMode) {
    result[@"activation_factory"] = activationFactoryReport ?: (id)[NSNull null];
    [result addEntriesFromDictionary:HostWindowActivationPointReportFields(
      activationPointKnown, activationPoint)];
    result[@"activation_display_layout_initial"] = activationDisplayLayout ?: (id)[NSNull null];
    result[@"activation_factory_route"] = activationFactoryReport[@"route"] ?: @"none";
    result[@"mouse_plan_order"] = @[
      @"move", @"activation_point_mouse_down", @"activation_point_mouse_up",
      @"down", @"dragged", @"dragged", @"dragged", @"up"
    ];
  }
  result[@"routes"] = routes;
  result[@"samples"] = samples;
  result[@"receiver_pid"] = @(spec == NULL ? 0 : receiverPID);
  result[@"receiver_window_id"] = @(spec == NULL ? 0 : receiverWindowID);
  NSUInteger totalPostCount = hostActivatedDragMode ? postCount + mousePostCount : postCount;
  result[@"notification_post_count"] = @(postCount);
  result[@"mouse_post_count"] = @(mousePostCount);
  result[@"core_mouse_event_post_count"] = @(coreMousePostCount);
  result[@"safety_up_count"] = @(safetyUpCount);
  result[@"total_post_count"] = @(totalPostCount);
  result[@"post_count"] = @(totalPostCount);
  result[@"input_post_called"] = @(totalPostCount > 0);
  result[@"actual_route"] = totalPostCount > 0 ? @"CGEventPostToPid(pid,event)" : @"none";
  result[firstPostKey] = @(firstEventPosted);
  result[@"deactivated_post_called"] = @(deactivatedPosted);
  result[@"cleanup_attempted"] = @(cleanupAttempted);
  result[@"cleanup_skipped"] = @(cleanupSkipped);
  result[@"cleanup_skip_reason"] = cleanupSkipReason ?: (id)[NSNull null];
  result[@"cleanup_verified"] = @(cleanupVerified);
  result[@"research_stopped"] = @(researchStopped);
  result[@"post_order"] = [routes valueForKey:@"event"];
  result[@"exit_status"] = @(hostActivatedDragMode
    ? HostActivatedSkyDragExitStatus(totalPostCount, postCount, firstEventPosted,
        coreMousePostCount, researchStopped, cleanupSkipped, deactivatedPosted,
        cleanupVerified, errorText != nil)
    : FocusNotificationExitStatus(postCount, firstEventPosted,
        deactivatedPosted, researchStopped, cleanupSkipped, cleanupVerified, errorText != nil));
  return result;
}

// 只读检查全局焦点元素能否在 AXWindow 缺失时沿 kAXParentAttribute 回到原 appFocusedWindow。
static NSDictionary *InspectGlobalFocusParents(void) {
  AXUIElementRef systemWide = NULL;
  AXUIElementRef focusedApplication = NULL;
  AXUIElementRef applicationWindow = NULL;
  AXUIElementRef focusedElement = NULL;
  AXUIElementRef directWindow = NULL;
  AXUIElementRef chainElements[kCuaFocusParentMaxDepth + 1] = { NULL };
  NSUInteger chainElementCount = 0;
  CuaFocusParentNode pathNodes[kCuaFocusParentMaxDepth + 1] = { 0 };
  NSUInteger pathNodeCount = 0;
  NSMutableArray *nodeReports = [NSMutableArray array];
  NSDictionary *beforeFocusSample = nil;
  AXError focusedApplicationError = kAXErrorFailure;
  AXError applicationPIDError = kAXErrorFailure;
  AXError applicationWindowError = kAXErrorFailure;
  AXError applicationWindowPIDError = kAXErrorFailure;
  AXError focusedElementError = kAXErrorFailure;
  AXError focusedElementPIDError = kAXErrorFailure;
  AXError directWindowError = kAXErrorFailure;
  pid_t applicationPID = -1;
  pid_t applicationWindowPID = -1;
  pid_t focusedElementPID = -1;
  pid_t sampledFrontmostPID = 0;
  BOOL queryCalled = NO;
  BOOL windowListQueryCalled = NO;
  BOOL windowListNonNull = NO;
  BOOL frontmostConsistent = NO;
  BOOL decisionReady = NO;
  NSString *candidateSource = @"none";
  NSString *exceptionText = nil;
  CuaFocusParentDecision decision = {
    .terminal = YES, .accepted = NO, .depth = 0, .parentQueries = 0,
    .reason = @"focus_reference_unavailable"
  };
  NSMutableDictionary *report = [@{
    @"mode": @"inspect-global-focus-parents",
    @"post_count": @0, @"input_post_called": @NO, @"global_post_called": @NO,
    @"ax_write_called": @NO, @"activation_called": @NO,
    @"global_focus_parent_query_called": @NO
  } mutableCopy];

  @try {
    beforeFocusSample = Sample(@"before_global_focus_parent_query");
    sampledFrontmostPID = [beforeFocusSample[@"frontmost_pid"] intValue];
    windowListQueryCalled = YES;
    CFArrayRef rawWindowInfo = CGWindowListCopyWindowInfo(
      kCGWindowListOptionAll, kCGNullWindowID);
    windowListNonNull = rawWindowInfo != NULL;
    if (rawWindowInfo != NULL) CFRelease(rawWindowInfo);
    systemWide = AXUIElementCreateSystemWide();
    if (systemWide != NULL) {
      queryCalled = YES;
      AXUIElementSetMessagingTimeout(systemWide, 0.75f);
      focusedApplicationError = CopyFocusAXElement(systemWide,
        kAXFocusedApplicationAttribute, &focusedApplication);
      focusedElementError = CopyFocusAXElement(systemWide,
        kAXFocusedUIElementAttribute, &focusedElement);
      if (focusedApplication != NULL) {
        AXUIElementSetMessagingTimeout(focusedApplication, 0.75f);
        applicationPIDError = AXUIElementGetPid(focusedApplication, &applicationPID);
        applicationWindowError = CopyFocusAXElement(focusedApplication,
          kAXFocusedWindowAttribute, &applicationWindow);
        if (applicationWindow != NULL) {
          AXUIElementSetMessagingTimeout(applicationWindow, 0.75f);
          applicationWindowPIDError = AXUIElementGetPid(applicationWindow,
            &applicationWindowPID);
        }
      }
      if (focusedElement != NULL) {
        AXUIElementSetMessagingTimeout(focusedElement, 0.75f);
        focusedElementPIDError = AXUIElementGetPid(focusedElement, &focusedElementPID);
      }
    }

    report[@"system_wide_available"] = @(systemWide != NULL);
    report[@"focused_application_error"] = @(focusedApplicationError);
    report[@"focused_application_pid"] =
      applicationPIDError == kAXErrorSuccess ? @(applicationPID) : (id)[NSNull null];
    report[@"focused_application_pid_error"] = @(applicationPIDError);
    report[@"app_focused_window_error"] = @(applicationWindowError);
    report[@"app_focused_window_pid"] =
      applicationWindowPIDError == kAXErrorSuccess ? @(applicationWindowPID) : (id)[NSNull null];
    report[@"app_focused_window_pid_error"] = @(applicationWindowPIDError);
    report[@"focused_element_error"] = @(focusedElementError);
    report[@"focused_element_pid"] =
      focusedElementPIDError == kAXErrorSuccess ? @(focusedElementPID) : (id)[NSNull null];
    report[@"focused_element_pid_error"] = @(focusedElementPIDError);

    if (systemWide == NULL) {
      decision.reason = @"system_wide_ax_unavailable";
    } else if (focusedApplicationError != kAXErrorSuccess || focusedApplication == NULL ||
        focusedElementError != kAXErrorSuccess || focusedElement == NULL) {
      decision.reason = @"focused_application_or_element_unavailable";
    } else if (applicationPIDError != kAXErrorSuccess) {
      decision.reason = @"focused_app_pid_unreadable";
    } else if (applicationWindowError != kAXErrorSuccess || applicationWindow == NULL ||
        applicationWindowPIDError != kAXErrorSuccess) {
      decision.reason = @"app_focused_window_unavailable";
    } else if (applicationWindowPID != applicationPID) {
      decision.reason = @"app_focused_window_pid_changed";
    } else if (focusedElementPIDError != kAXErrorSuccess) {
      decision.reason = @"focused_element_pid_unreadable";
    } else if (focusedElementPID != applicationPID) {
      decision.reason = @"focused_app_pid_changed";
    } else {
      directWindowError = CopyFocusAXElement(focusedElement, kAXWindowAttribute,
        &directWindow);
      report[@"ax_window_attribute_error"] = @(directWindowError);
      if (directWindowError == kAXErrorSuccess && directWindow != NULL) {
        candidateSource = @"ax_window";
        pathNodeCount = 1;
        PopulateFocusParentNode(directWindow, applicationWindow, &pathNodes[0]);
        [nodeReports addObject:FocusParentNodeReport(pathNodes[0])];
        decision = EvaluateFocusParentNodes(pathNodes, pathNodeCount, applicationPID,
          YES, directWindowError);
        decisionReady = YES;
      } else if (directWindowError == kAXErrorNoValue ||
                 directWindowError == kAXErrorAttributeUnsupported) {
        candidateSource = @"ax_parent";
        chainElements[0] = focusedElement;
        focusedElement = NULL;
        chainElementCount = 1;
        for (NSUInteger depth = 0; depth <= kCuaFocusParentMaxDepth; depth++) {
          pathNodeCount = depth + 1;
          PopulateFocusParentNode(chainElements[depth], applicationWindow, &pathNodes[depth]);
          decision = EvaluateFocusParentNodes(pathNodes, pathNodeCount, applicationPID,
            NO, directWindowError);
          if (decision.terminal) {
            [nodeReports addObject:FocusParentNodeReport(pathNodes[depth])];
            decisionReady = YES;
            break;
          }

          AXUIElementRef parent = NULL;
          BOOL parentTypeValid = NO;
          pathNodes[depth].parentError = CopyFocusAXParent(chainElements[depth],
            kAXParentAttribute, &parent, &parentTypeValid);
          pathNodes[depth].parentQueryComplete = YES;
          pathNodes[depth].parentTypeValid = parentTypeValid;
          if (pathNodes[depth].parentError == kAXErrorSuccess && parentTypeValid) {
            BOOL cycleDetected = NO;
            for (NSUInteger seenIndex = 0; seenIndex < chainElementCount; seenIndex++) {
              if (CFEqual(parent, chainElements[seenIndex])) {
                cycleDetected = YES;
                break;
              }
            }
            if (cycleDetected) {
              CFRelease(parent);
              pathNodes[depth].cycleDetected = YES;
              decision = EvaluateFocusParentNodes(pathNodes, pathNodeCount,
                applicationPID, NO, directWindowError);
              [nodeReports addObject:FocusParentNodeReport(pathNodes[depth])];
              decisionReady = YES;
              break;
            }
            chainElements[depth + 1] = parent;
            chainElementCount++;
          }
          decision = EvaluateFocusParentNodes(pathNodes, pathNodeCount,
            applicationPID, NO, directWindowError);
          [nodeReports addObject:FocusParentNodeReport(pathNodes[depth])];
          if (decision.terminal) {
            decisionReady = YES;
            break;
          }
        }
      } else {
        candidateSource = @"ax_window";
        decision.reason = @"ax_window_query_error";
      }
    }
  } @catch (NSException *exception) {
    exceptionText = exception.name ?: @"NSException";
    decision.reason = @"diagnostic_exception";
  } @finally {
    for (NSUInteger index = 0; index < chainElementCount; index++) {
      if (chainElements[index] != NULL) CFRelease(chainElements[index]);
    }
    for (NSUInteger index = 0; index < pathNodeCount; index++) {
      if (pathNodes[index].role != NULL) CFRelease(pathNodes[index].role);
    }
    if (directWindow != NULL) CFRelease(directWindow);
    if (focusedElement != NULL) CFRelease(focusedElement);
    if (applicationWindow != NULL) CFRelease(applicationWindow);
    if (focusedApplication != NULL) CFRelease(focusedApplication);
    if (systemWide != NULL) CFRelease(systemWide);
  }

  frontmostConsistent = FocusParentPIDsMatchFrontmost(sampledFrontmostPID,
    applicationPID, applicationPIDError, focusedElementPID, focusedElementPIDError);
  BOOL parentChainAccepted = decisionReady && decision.accepted;
  report[@"global_focus_parent_query_called"] = @(queryCalled);
  report[@"cg_window_list_initialization_called"] = @(windowListQueryCalled);
  report[@"cg_window_list_nonnull"] = @(windowListNonNull);
  report[@"before_global_focus_parent_query_sample"] =
    beforeFocusSample ?: (id)[NSNull null];
  report[@"frontmost_pid"] = sampledFrontmostPID > 0
    ? @(sampledFrontmostPID) : (id)[NSNull null];
  report[@"frontmost_pid_matches_ax_app_and_element"] = @(frontmostConsistent);
  report[@"frontmost_consistency_required"] = @YES;
  report[@"candidate_source"] = candidateSource;
  report[@"nodes"] = nodeReports;
  report[@"parent_chain_accepted"] = @(parentChainAccepted);
  report[@"accepted"] = @(parentChainAccepted && frontmostConsistent);
  report[@"equal_strength_app_focused_window_evidence"] =
    @(parentChainAccepted);
  report[@"parent_chain_reason"] = decision.reason ?: @"parent_chain_unavailable";
  report[@"reason"] = parentChainAccepted && !frontmostConsistent
    ? @"focused_app_or_element_pid_mismatch_frontmost"
    : (decision.reason ?: @"parent_chain_unavailable");
  report[@"accepted_depth"] = parentChainAccepted
    ? @(decision.depth) : (id)[NSNull null];
  report[@"parent_query_count"] = @(decision.parentQueries);
  if (exceptionText != nil) report[@"exception_name"] = exceptionText;
  return report;
}

static NSDictionary *CuaRouteRecord(NSString *name, pid_t pid, int windowID,
                                    CGEventRef event, BOOL safetyRelease,
                                    BOOL nativeRecipe, NSString *receiverLayer) {
  CGPoint point = CGEventGetLocation(event);
  if (nativeRecipe) {
    return @{
      @"event": name, @"post_route": @"CGEventPostToPid(pid,event)",
      @"receiver_layer": receiverLayer ?: @"runtime",
      @"target_pid": @(pid), @"window_id": @(windowID), @"safety_release": @(safetyRelease),
      @"event_type": @(CGEventGetType(event)), @"global_location": PointJSON(point),
      @"timestamp_ns": @(CGEventGetTimestamp(event)), @"flags": @(CGEventGetFlags(event)),
      @"target_pid_field_readback": @(CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID)),
      @"window_91_readback": @(CGEventGetIntegerValueField(event, kCGMouseEventWindowUnderMousePointer)),
      @"window_92_readback": @(CGEventGetIntegerValueField(event,
        kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent)),
      @"event_number": @(CGEventGetIntegerValueField(event, kCGMouseEventNumber)),
      @"click_state": @(CGEventGetIntegerValueField(event, kCGMouseEventClickState)),
      @"subtype": @(CGEventGetIntegerValueField(event, kCGMouseEventSubtype)),
      @"pressure": @(CGEventGetDoubleValueField(event, kCGMouseEventPressure)),
      @"window_51_readback": @(CGEventGetIntegerValueField(event, (CGEventField)51)),
      @"owner_connection_id_field_52": @(CGEventGetIntegerValueField(event, (CGEventField)52))
    };
  }
  return @{
    @"event": name, @"post_route": @"SLEventPostToPid(pid,event)",
    @"receiver_layer": receiverLayer ?: @"runtime",
    @"target_pid": @(pid), @"window_id": @(windowID), @"safety_release": @(safetyRelease),
    @"event_type": @(CGEventGetType(event)), @"global_window_location": PointJSON(point),
    @"field_0_phase": @(CGEventGetIntegerValueField(event, (CGEventField)0)),
    @"field_1_click_state": @(CGEventGetIntegerValueField(event, (CGEventField)1)),
    @"field_7_subtype": @(CGEventGetIntegerValueField(event, (CGEventField)7)),
    @"field_58_group_value": @(CGEventGetIntegerValueField(event, (CGEventField)58)),
    @"cg_timestamp": @(CGEventGetTimestamp(event)),
    @"flags": @(CGEventGetFlags(event))
  };
}

// 每次只经当前 recipe 明确指定的 PID 路由投递一个预构造事件并记录结果。
static BOOL PostCuaEvent(CuaSkyLightRoute *route, pid_t pid, int windowID,
                         CGEventRef event, NSString *name, BOOL safetyRelease,
                         BOOL nativeRecipe, uint64_t *previousNativeTimestamp,
                         CuaRecipeStep step, NSUInteger eventIndex,
                         CuaPostAccounting *accounting, NSNumber *guardElapsedNs,
                         BOOL *postedOut,
                         NSString *receiverLayer, NSMutableArray *routes) {
  if (postedOut != NULL) *postedOut = NO;
  if (nativeRecipe) {
    if (!StampNativeEventNow(event, previousNativeTimestamp)) return NO;
  } else {
    if (route == NULL || route->post == NULL) return NO;
  }
  uint64_t postStartedNs = (uint64_t)CurrentMonotonicTimestampNanoseconds();
  if (nativeRecipe) CGEventPostToPid(pid, event);
  else route->post(pid, event);
  uint64_t postFinishedNs = (uint64_t)CurrentMonotonicTimestampNanoseconds();
  if (postedOut != NULL) *postedOut = YES;
  NSUInteger draggedReleaseIndex = nativeRecipe
    ? (eventIndex > 0 ? eventIndex - 1 : 0)
    : (eventIndex >= 3 ? eventIndex - 3 : 0);
  RecordCuaPostFact(accounting, step, eventIndex, draggedReleaseIndex, safetyRelease);
  NSMutableDictionary *routeRecord = [CuaRouteRecord(name, pid, windowID, event,
    safetyRelease, nativeRecipe, receiverLayer) mutableCopy];
  [routeRecord addEntriesFromDictionary:CuaPostTimingFields(routes, postStartedNs,
    postFinishedNs, @(step.delayAfterMs), guardElapsedNs)];
  [routes addObject:routeRecord];
  return YES;
}

static NSDictionary *RecipeFailure(NSString *error, NSUInteger postCount) {
  return @{
    @"mode": @"live", @"error": error ?: @"candidate refused",
    @"requested_route": @"SLEventPostToPid(pid,event)",
    @"actual_route": postCount > 0 ? @"SLEventPostToPid(pid,event)" : @"none",
    @"post_count": @(postCount), @"input_post_called": @(postCount > 0),
    @"automatic_retry": @NO, @"global_post_called": @NO,
    @"activation_called": @NO, @"cursor_warp_called": @NO,
    @"requires_visible_ui_verification": @YES
  };
}

static NSDictionary *RecipeFailureForNative(NSString *error, NSUInteger postCount,
                                            BOOL nativeRecipe) {
  if (!nativeRecipe) return RecipeFailure(error, postCount);
  return @{
    @"mode": @"runtime-native-live", @"error": error ?: @"candidate refused",
    @"requested_route": @"CGEventPostToPid(pid,event)",
    @"actual_route": postCount > 0 ? @"CGEventPostToPid(pid,event)" : @"none",
    @"post_count": @(postCount), @"input_post_called": @(postCount > 0),
    @"automatic_retry": @NO, @"global_post_called": @NO,
    @"activation_called": @NO, @"cursor_warp_called": @NO,
    @"requires_visible_ui_verification": @YES
  };
}

// 按 recipe 类型保留准确路由与模式名；所有失败都报告本次实际投递数且不重试。
static NSDictionary *RecipeFailureForMode(NSString *error, NSUInteger postCount,
                                          CuaRecipeMode recipeMode) {
  if (recipeMode == CuaTrycuaRecipe) return RecipeFailure(error, postCount);
  if (recipeMode == CuaNativeRecipe) return RecipeFailureForNative(error, postCount, YES);
  return @{
    @"mode": @"runtime-sky-observed-live", @"error": error ?: @"candidate refused",
    @"requested_route": @"CGEventPostToPid(pid,event)",
    @"actual_route": postCount > 0 ? @"CGEventPostToPid(pid,event)" : @"none",
    @"post_count": @(postCount), @"input_post_called": @(postCount > 0),
    @"automatic_retry": @NO, @"global_post_called": @NO,
    @"activation_called": @NO, @"cursor_warp_called": @NO,
    @"requires_visible_ui_verification": @YES
  };
}

// 单次有界拖动候选：先核对显式窗口，再预构造全套事件，异常时只发一次对应释放。
static NSDictionary *RunCuaRecipeProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                       int boundsX, int boundsY, int boundsWidth, int boundsHeight,
                                       const CuaRuntimeTargetSpec *runtimeSpec,
                                       CuaRecipeMode recipeMode,
                                       CuaRecipeExecutionOptions *executionOptions) {
  BOOL nativeRecipe = recipeMode == CuaNativeRecipe;
  BOOL skyObservedRecipe = recipeMode == CuaSkyObservedRecipe;
  BOOL cgPostRecipe = nativeRecipe || skyObservedRecipe;
  BOOL hostReceiver = executionOptions != NULL && executionOptions->hostReceiver;
  BOOL windowActivationPointMode = executionOptions != NULL &&
    executionOptions->windowActivationPointMode;
  CuaHostActivatedDragContext *hostContext = hostReceiver && executionOptions != NULL
    ? executionOptions->context : NULL;
  pid_t receiverPID = hostReceiver && runtimeSpec != NULL ? runtimeSpec->outerPID : pid;
  int receiverWindowID = hostReceiver && runtimeSpec != NULL
    ? runtimeSpec->outerWindowID : windowID;
  NSString *receiverLayer = hostReceiver ? @"host" : (runtimeSpec != NULL ? @"runtime" : @"target");
  if (hostReceiver && (runtimeSpec == NULL || !skyObservedRecipe))
    return RecipeFailureForMode(@"host receiver 仅允许带严格双绑定的 sky-observed 拖动候选", 0, recipeMode);
  if (windowActivationPointMode && (!hostReceiver || hostContext == NULL ||
      executionOptions->activationPointDownEvent == NULL ||
      executionOptions->activationPointUpEvent == NULL))
    return RecipeFailureForMode(@"窗口激活候选缺少共享 factory 的预构造事件或 host 上下文", 0, recipeMode);
  NSDictionary *target = runtimeSpec != NULL
    ? (windowActivationPointMode ? ValidateRuntimeCuaTargetWithActivationPoint(runtimeSpec)
      : ValidateRuntimeCuaTarget(runtimeSpec))
    : ValidateTarget(pid, windowID, boundsX, boundsY, boundsWidth, boundsHeight);
  if (runtimeSpec != NULL && ![target[@"runtime_validation_passed"] boolValue]) {
    NSMutableDictionary *failure = [RecipeFailureForMode(
      target[@"error"] ?: @"runtime target validation failed", 0, recipeMode) mutableCopy];
    if (recipeMode == CuaTrycuaRecipe) failure[@"mode"] = @"runtime-live";
    failure[@"runtime_binding"] = target;
    return failure;
  }
  if (target == nil) return RecipeFailureForMode(@"游戏窗身份、标题、几何或最小化状态不符合唯一目标", 0, recipeMode);
  if (runtimeSpec == NULL &&
      (![target[@"bundle"] isKindOfClass:[NSString class]] || [target[@"bundle"] length] == 0))
    return RecipeFailureForMode(@"目标游戏窗缺少 bundle 身份", 0, recipeMode);
  if (boundsWidth <= 0 || boundsHeight <= 0 ||
      x1 < boundsX || x1 >= (int64_t)boundsX + boundsWidth ||
      y1 < boundsY || y1 >= (int64_t)boundsY + boundsHeight ||
      x2 < boundsX || x2 >= (int64_t)boundsX + boundsWidth ||
      y2 < boundsY || y2 >= (int64_t)boundsY + boundsHeight)
    return RecipeFailureForMode(@"拖动端点必须落在显式目标窗口内", 0, recipeMode);
  NSDictionary *owner = hostReceiver ? ResolveWindowOwner(receiverWindowID) :
    (runtimeSpec != NULL ? target[@"runtime_window_owner"] : ResolveWindowOwner(windowID));
  if (![owner[@"owner_lookup_succeeded"] boolValue] ||
      [owner[@"owner_pid"] intValue] != receiverPID)
    return RecipeFailureForMode(@"无法只读确认接收 window owner PID 与显式 receiver PID 一致", 0, recipeMode);
  int ownerConnectionID = [owner[@"owner_connection_id"] intValue];
  if (skyObservedRecipe && ownerConnectionID <= 0)
    return RecipeFailureForMode(hostReceiver
      ? @"host window 当前 SLS owner connection ID 不可用"
      : @"runtime 窗口当前 SLS owner connection ID 不可用", 0, recipeMode);
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return RecipeFailureForMode(@"CGEventSetWindowLocation 不可用", 0, recipeMode);
  CuaSkyLightRoute route = { NULL, NULL, NULL };
  if (recipeMode == CuaTrycuaRecipe) route = ResolveCuaSkyLightRoute();
  if (recipeMode == CuaTrycuaRecipe && (route.post == NULL || route.setIntegerField == NULL))
    return RecipeFailureForMode(@"SkyLight raw setter 或 PID 投递符号不可用", 0, recipeMode);
  NSString *displayError = nil;
  CGRect *displayBounds = NULL;
  size_t displayCount = 0;
  if (!ReadActiveDisplayBounds(&displayBounds, &displayCount, &displayError)) {
    if (route.handle != NULL) dlclose(route.handle);
    return RecipeFailureForMode(displayError ?: @"无法安全读取活动显示器边界", 0, recipeMode);
  }
  CGRect targetRect = CGRectMake(boundsX, boundsY, boundsWidth, boundsHeight);
  CGPoint primer = CGPointZero;
  BOOL activationPointValid = NO;
  if (windowActivationPointMode) {
    CGPoint validatedPoint = CGPointZero;
    activationPointValid = CuaExtractValidatedActivationPoint(target, &validatedPoint) &&
      validatedPoint.x == hostContext->activationPoint.x &&
      validatedPoint.y == hostContext->activationPoint.y &&
      HostWindowActivationPointValid(YES, validatedPoint, targetRect, displayBounds, displayCount);
    if (activationPointValid) primer = validatedPoint;
  }
  BOOL primerValid = windowActivationPointMode ? activationPointValid :
    ComputeOffscreenPrimer(displayBounds, displayCount, targetRect, &primer);
  NSArray *displayJSON = DisplayBoundsJSON(displayBounds, displayCount);
  free(displayBounds);
  if (!primerValid) {
    if (route.handle != NULL) dlclose(route.handle);
    return RecipeFailureForMode(windowActivationPointMode
      ? @"AXActivationPoint 缺失、变化或不严格位于所有活动显示器及游戏窗外；拒绝无窗口/换点 fallback"
      : @"无法证明 primer 点位于所有活动显示器与目标窗口之外", 0, recipeMode);
  }
  int64_t gestureID = 0;
  CGEventSourceRef source = cgPostRecipe ? NULL : CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (!cgPostRecipe && source == NULL) {
    if (route.handle != NULL) dlclose(route.handle);
    return RecipeFailureForMode(@"无法创建 HID event source", 0, recipeMode);
  }

  CGPoint start = CGPointMake(x1, y1), end = CGPointMake(x2, y2);
  CuaRecipeStep steps[kCuaRecipeEventCount] = { 0 };
  NSUInteger expectedStepCount = skyObservedRecipe ? kCuaSkyObservedEventCount :
    (nativeRecipe ? kCuaNativeRecipeEventCount : kCuaRecipeEventCount);
  NSUInteger stepCount = skyObservedRecipe
    ? BuildSkyObservedCuaRecipe(start, end, primer, steps, kCuaRecipeEventCount)
    : (nativeRecipe ? BuildNativeCuaRecipe(start, end, steps, kCuaRecipeEventCount)
      : BuildCuaRecipe(start, end, primer, steps, kCuaRecipeEventCount));
  CGPoint releasePoints[kCuaSafetyReleaseCount] = { 0 };
  NSUInteger expectedReleaseCount = skyObservedRecipe ? kCuaSkyObservedCoreSafetyReleaseCount : kCuaSafetyReleaseCount;
  NSUInteger releaseCount = skyObservedRecipe
    ? BuildSkyObservedSafetyReleasePoints(start, end, releasePoints, kCuaSafetyReleaseCount)
    : (nativeRecipe ? BuildNativeSafetyReleasePoints(start, end, releasePoints, kCuaSafetyReleaseCount)
      : BuildSafetyReleasePoints(start, end, releasePoints, kCuaSafetyReleaseCount));
  CGEventRef candidate[kCuaRecipeEventCount] = { NULL };
  CGEventRef releases[kCuaSafetyReleaseCount] = { NULL };
  BOOL built = stepCount == expectedStepCount && releaseCount == expectedReleaseCount;
  NSUInteger nativeFlags = NSEventModifierFlagCommand;
  for (NSUInteger index = 0; built && index < stepCount; index++) {
    if (windowActivationPointMode && (index == 1 || index == 2)) {
      candidate[index] = index == 1 ? executionOptions->activationPointDownEvent
        : executionOptions->activationPointUpEvent;
      CFRetain(candidate[index]);
    } else {
      candidate[index] = skyObservedRecipe
      ? (windowActivationPointMode
        ? CreateHostWindowActivatedSkyObservedEvent(steps[index], receiverPID,
            receiverWindowID, ownerConnectionID, targetRect, setLocation)
        : CreateSkyObservedNativeEvent(steps[index], receiverPID, receiverWindowID,
            ownerConnectionID, setLocation))
      : (nativeRecipe
        ? CreateNativeCuaEvent(steps[index], receiverPID, receiverWindowID,
            boundsX, boundsY, nativeFlags, setLocation)
        : CreateCuaEvent(source, steps[index], receiverPID, receiverWindowID, gestureID,
            NO, route.setIntegerField, setLocation));
    }
    built = candidate[index] != NULL && (!skyObservedRecipe ||
      ((windowActivationPointMode && (index == 1 || index == 2))
        ? YES : ValidateSkyObservedPrebuiltEvent(steps[index], candidate[index], receiverPID,
            receiverWindowID, ownerConnectionID)));
  }
  for (NSUInteger index = 0; built && index < releaseCount; index++) {
    if (skyObservedRecipe) {
      CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
      releases[index] = windowActivationPointMode
        ? CreateHostWindowActivatedSkyObservedEvent(release, receiverPID, receiverWindowID,
            ownerConnectionID, targetRect, setLocation)
        : CreateSkyObservedNativeEvent(release, receiverPID, receiverWindowID,
            ownerConnectionID, setLocation);
    } else if (nativeRecipe) {
      CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 0, 0, 0 };
      releases[index] = CreateNativeCuaEvent(release, receiverPID, receiverWindowID,
        boundsX, boundsY, nativeFlags, setLocation);
    } else {
      releases[index] = CreateSafetyRelease(source, releasePoints[index], receiverPID, receiverWindowID,
        gestureID, NO, route.setIntegerField, setLocation);
    }
    CuaRecipeStep releaseStep = { CuaUp, releasePoints[index], 0,
      skyObservedRecipe ? 1 : 0, 0, skyObservedRecipe ? 151 : 0 };
    built = releases[index] != NULL && (!skyObservedRecipe ||
      ValidateSkyObservedPrebuiltEvent(releaseStep, releases[index], receiverPID,
        receiverWindowID, ownerConnectionID));
  }
  if (!built) {
    ReleaseEventArray(candidate, kCuaRecipeEventCount);
    ReleaseEventArray(releases, kCuaSafetyReleaseCount);
    if (source != NULL) CFRelease(source);
    if (route.handle != NULL) dlclose(route.handle);
    return RecipeFailureForMode(@"配方事件或释放事件预构造失败；没有投递", 0, recipeMode);
  }

  // 预构造耗时后再核对窗口与显示器快照，确保第一条事件仍绑定同一身份和离屏点。
  NSString *latestDisplayError = nil;
  CGRect *latestDisplayBounds = NULL;
  size_t latestDisplayCount = 0;
  BOOL latestDisplaysRead = ReadActiveDisplayBounds(&latestDisplayBounds, &latestDisplayCount, &latestDisplayError);
  NSArray *latestDisplayJSON = latestDisplaysRead
    ? DisplayBoundsJSON(latestDisplayBounds, latestDisplayCount) : @[];
  CGPoint latestPrimer = CGPointZero;
  BOOL latestPrimerValid = latestDisplaysRead && (windowActivationPointMode
    ? HostWindowActivationPointValid(activationPointValid, primer, targetRect,
        latestDisplayBounds, latestDisplayCount)
    : ComputeOffscreenPrimer(latestDisplayBounds, latestDisplayCount, targetRect, &latestPrimer));
  BOOL displaysUnchanged = latestPrimerValid && [displayJSON isEqualToArray:latestDisplayJSON] &&
    (windowActivationPointMode
      ? HostWindowActivationPointAndLayoutStable(hostContext->activationPoint, primer,
          hostContext->activationDisplayLayout, latestDisplayJSON, targetRect,
          latestDisplayBounds, latestDisplayCount)
      : (Near(primer.x, latestPrimer.x) && Near(primer.y, latestPrimer.y)));
  free(latestDisplayBounds);
  NSDictionary *latestTarget = runtimeSpec != NULL
    ? (windowActivationPointMode ? ValidateRuntimeCuaTargetWithActivationPoint(runtimeSpec)
      : ValidateRuntimeCuaTarget(runtimeSpec))
    : ValidateTarget(pid, windowID, boundsX, boundsY, boundsWidth, boundsHeight);
  NSDictionary *latestOwner = hostReceiver ? ResolveWindowOwner(receiverWindowID) :
    (runtimeSpec != NULL ? latestTarget[@"runtime_window_owner"] : ResolveWindowOwner(windowID));
  BOOL identityUnchanged = NO;
  if (runtimeSpec != NULL) {
    BOOL ownerConnectionUnchanged = !skyObservedRecipe ||
      (hostReceiver
        ? FocusHostWindowOwnerMatches(owner, latestOwner, receiverPID)
        : [owner[@"owner_connection_id"] isEqual:latestOwner[@"owner_connection_id"]]);
    BOOL activationPointUnchanged = YES;
    if (windowActivationPointMode) {
      CGPoint latestPoint = CGPointZero;
      activationPointUnchanged = CuaExtractValidatedActivationPoint(latestTarget, &latestPoint) &&
        latestPoint.x == hostContext->activationPoint.x && latestPoint.y == hostContext->activationPoint.y;
    }
    identityUnchanged = [latestTarget[@"runtime_validation_passed"] boolValue] &&
      [target[@"runtime_binding_identity"] isEqual:latestTarget[@"runtime_binding_identity"]] &&
      [latestOwner[@"owner_lookup_succeeded"] boolValue] &&
      [latestOwner[@"owner_pid"] intValue] == receiverPID &&
      ownerConnectionUnchanged && activationPointUnchanged;
  } else {
    identityUnchanged = latestTarget != nil &&
      [latestTarget[@"bundle"] isEqual:target[@"bundle"]] &&
      [latestOwner[@"owner_lookup_succeeded"] boolValue] &&
      [latestOwner[@"owner_pid"] intValue] == receiverPID;
  }
  if (!displaysUnchanged || !identityUnchanged) {
    ReleaseEventArray(candidate, kCuaRecipeEventCount);
    ReleaseEventArray(releases, kCuaSafetyReleaseCount);
    if (source != NULL) CFRelease(source);
    if (route.handle != NULL) dlclose(route.handle);
    NSString *reason = !displaysUnchanged
      ? (latestDisplayError ?: @"显示器边界在事件预构造期间变化")
      : @"窗口身份或 receiver owner PID/connection 在事件预构造期间变化";
    NSMutableDictionary *failure = [RecipeFailureForMode(reason, 0, recipeMode) mutableCopy];
    if (runtimeSpec != NULL && recipeMode == CuaTrycuaRecipe) {
      failure[@"mode"] = @"runtime-live";
    }
    if (runtimeSpec != NULL) {
      failure[@"runtime_binding_initial"] = target;
      failure[@"runtime_binding_recheck"] = latestTarget ?: [NSNull null];
    }
    return failure;
  }
  target = latestTarget;
  owner = latestOwner;

  NSDictionary *baseline = Sample(@"before");
  NSMutableArray *samples = [NSMutableArray arrayWithObject:baseline];
  NSMutableArray *routes = executionOptions != NULL && executionOptions->sharedRoutes != nil
    ? executionOptions->sharedRoutes : [NSMutableArray array];
  CuaPostAccounting localAccounting = { .releaseIndex = 0 };
  CuaPostAccounting *accounting = &localAccounting;
  if (hostReceiver && executionOptions != NULL && executionOptions->context != NULL) {
    CuaHostActivatedDragContext *context = executionOptions->context;
    if (context->mouseAccounting != NULL) accounting = context->mouseAccounting;
  }
  BOOL stopped = NO, frontOrCursorChanged = NO;
  BOOL leftButtonBecameActive = NO;
  NSString *stopReason = @"planned recipe completed; business response requires visible UI verification";
  BOOL activationGatePassed = !windowActivationPointMode && (executionOptions == NULL ||
    executionOptions->activationGate == NULL);
  uint64_t localPreviousNativeTimestamp = 0;
  uint64_t *previousNativeTimestamp = executionOptions != NULL &&
      executionOptions->sharedTimestamp != NULL
    ? executionOptions->sharedTimestamp : &localPreviousNativeTimestamp;
  BOOL backgroundTargetValid = runtimeSpec != NULL
    ? CuaRuntimeTargetIsUnminimizedBackgroundWindow(target, runtimeSpec->outerPID, runtimeSpec->runtimePID, baseline)
    : CuaTargetIsUnminimizedBackgroundWindow(target, receiverPID, baseline);
  if (!backgroundTargetValid) {
    stopped = YES;
    stopReason = runtimeSpec != NULL
      ? @"outer WeChat and runtime must both remain unminimized in the background while another app stays frontmost"
      : @"target must remain unminimized in the background while another app stays frontmost";
  } else if (CuaLeftButtonActive(baseline)) {
    stopped = YES;
    stopReason = @"physical or combined left button was already active; refused before first post";
  }
  if (!stopped && !cgPostRecipe) {
    CGEventTimestamp sharedTimestamp = CurrentMonotonicTimestampNanoseconds();
    if (sharedTimestamp == 0 || sharedTimestamp > INT64_MAX) {
      stopped = YES;
      stopReason = @"current monotonic nanosecond timestamp unavailable; refused before first post";
    } else {
      gestureID = (int64_t)sharedTimestamp;
      BOOL allStampsMatch = YES;
      for (NSUInteger index = 0; index < stepCount; index++) {
        route.setIntegerField(candidate[index], 58, gestureID);
        setLocation((const void *)candidate[index], CGEventGetLocation(candidate[index]));
        CGEventSetFlags(candidate[index], 0);
        allStampsMatch = allStampsMatch &&
          CGEventGetIntegerValueField(candidate[index], (CGEventField)58) == gestureID;
      }
      for (NSUInteger index = 0; index < releaseCount; index++) {
        route.setIntegerField(releases[index], 58, gestureID);
        setLocation((const void *)releases[index], CGEventGetLocation(releases[index]));
        CGEventSetFlags(releases[index], 0);
        allStampsMatch = allStampsMatch &&
          CGEventGetIntegerValueField(releases[index], (CGEventField)58) == gestureID;
      }
      if (!allStampsMatch) {
        stopped = YES;
        stopReason = @"shared field 58 could not be applied to every prebuilt event";
      }
    }
  }
  @try {
    if (!windowActivationPointMode && !stopped && executionOptions != NULL &&
        executionOptions->activationGate != NULL) {
      activationGatePassed = executionOptions->activationGate(executionOptions->context);
      if (!activationGatePassed) {
        stopped = YES;
        stopReason = @"host Activated preflight / 50ms post-sample 未通过；没有 mouse event";
      }
    }
    for (NSUInteger index = 0; !stopped && index < stepCount; index++) {
      CuaRecipeStep step = steps[index];
      CGEventRef event = candidate[index];
      if (windowActivationPointMode && index == 1 && executionOptions != NULL &&
          executionOptions->activationGate != NULL) {
        activationGatePassed = executionOptions->activationGate(executionOptions->context);
        if (!activationGatePassed) {
          stopped = YES;
          stopReason = @"首个 move 已完成，但窗口激活 gate 未通过；跳过 ActivationPoint mouse down/up";
          break;
        }
      }
      NSString *eventName = windowActivationPointMode && index == 1
        ? @"activation_point_mouse_down" : (windowActivationPointMode && index == 2
          ? @"activation_point_mouse_up" : CuaKindName(step.kind));
      CuaHostDragGuardPurpose eventGuardPurpose = windowActivationPointMode && index == 0
        ? CuaHostDragActivationPreflight : CuaHostDragMousePost;
      if (executionOptions != NULL && executionOptions->protectionCheck != NULL &&
          !executionOptions->protectionCheck(executionOptions->context,
            [NSString stringWithFormat:@"before_mouse_%lu_%@",
              (unsigned long)index, eventName], eventGuardPurpose, NULL)) {
        stopped = YES;
        stopReason = @"mouse post 前 global AX、外部前台、cursor、buttons 或双身份 guard 失败";
        break;
      }
      NSNumber *guardElapsedNs = executionOptions != NULL && executionOptions->hostReceiver
        ? CuaLastGuardElapsedNanoseconds(
            (CuaHostActivatedDragContext *)executionOptions->context) : nil;
      BOOL posted = NO;
      if (!PostCuaEvent(&route, receiverPID, receiverWindowID, event, eventName, NO,
          cgPostRecipe, previousNativeTimestamp, step, index, accounting,
          guardElapsedNs, &posted,
          receiverLayer, routes)) {
        stopped = YES;
        stopReason = @"Native 当前单调时间戳不可用或不能严格递增；没有发送当前事件";
        break;
      }

      NSDictionary *immediate = Sample([NSString stringWithFormat:@"after_%@_immediate", CuaKindName(step.kind)]);
      [samples addObject:immediate];
      frontOrCursorChanged = CuaFrontOrCursorChanged(baseline, immediate);
      leftButtonBecameActive = CuaLeftButtonActive(immediate);
      if (frontOrCursorChanged || leftButtonBecameActive) {
        stopped = YES;
        stopReason = frontOrCursorChanged
          ? @"frontmost app or physical cursor changed immediately after an event"
          : @"physical or combined left button became active immediately after an event";
      }
      if (executionOptions != NULL && executionOptions->protectionCheck != NULL) {
        BOOL protectionAfterPost = executionOptions->protectionCheck(executionOptions->context,
          [NSString stringWithFormat:@"after_mouse_%lu_%@",
            (unsigned long)index, eventName], eventGuardPurpose, NULL);
        if (!protectionAfterPost) {
          stopped = YES;
          stopReason = @"mouse post 后 global AX、外部前台、cursor、buttons 或双身份 guard 失败";
        }
      }
      if (!stopped && step.delayAfterMs > 0) {
        usleep(step.delayAfterMs * 1000U);
        NSDictionary *afterDelay = Sample([NSString stringWithFormat:@"after_%@_%ums",
          CuaKindName(step.kind), step.delayAfterMs]);
        [samples addObject:afterDelay];
        frontOrCursorChanged = CuaFrontOrCursorChanged(baseline, afterDelay);
        leftButtonBecameActive = CuaLeftButtonActive(afterDelay);
        if (frontOrCursorChanged || leftButtonBecameActive) {
          stopped = YES;
          stopReason = frontOrCursorChanged
            ? @"frontmost app or physical cursor changed after an event delay"
            : @"physical or combined left button became active after an event delay";
        }
        if (!stopped && executionOptions != NULL && executionOptions->protectionCheck != NULL &&
            !executionOptions->protectionCheck(executionOptions->context,
              [NSString stringWithFormat:@"after_mouse_%lu_delay",
                (unsigned long)index], eventGuardPurpose, NULL)) {
          stopped = YES;
          stopReason = @"event delay 后 global AX、外部前台、cursor、buttons 或双身份 guard 失败";
        }
      }
      if (!stopped && skyObservedRecipe && step.kind == CuaUp) {
        usleep(300000);
        NSDictionary *afterSettle = Sample(@"after_up_300ms");
        [samples addObject:afterSettle];
        frontOrCursorChanged = CuaFrontOrCursorChanged(baseline, afterSettle);
        leftButtonBecameActive = CuaLeftButtonActive(afterSettle);
        if (frontOrCursorChanged || leftButtonBecameActive) {
          stopped = YES;
          stopReason = frontOrCursorChanged
            ? @"frontmost app or physical cursor changed during the 300ms UI settle"
            : @"physical or combined left button became active during the 300ms UI settle";
        }
        if (!stopped && executionOptions != NULL && executionOptions->protectionCheck != NULL &&
            !executionOptions->protectionCheck(executionOptions->context,
              @"after_up_300ms", CuaHostDragMousePost, NULL)) {
          stopped = YES;
          stopReason = @"300ms settle 后 global AX、外部前台、cursor、buttons 或双身份 guard 失败";
        }
      }
    }
  } @catch (NSException *exception) {
    stopped = YES;
    stopReason = [NSString stringWithFormat:@"recipe post/report exception %@; finally checks safety up",
      exception.name ?: @"NSException"];
  } @finally {
    if (HostActivatedSkyDragSafetyUpRequired(accounting->downHeld,
        accounting->safetyUpAttempted)) {
      NSUInteger safetyReleaseIndex = accounting->releaseIndex;
      BOOL primerRelease = safetyReleaseIndex == NSUIntegerMax;
      BOOL safetyUpAllowed = NO;
      if (executionOptions != NULL && executionOptions->protectionCheck != NULL) {
        @try {
          (void)executionOptions->protectionCheck(executionOptions->context,
            @"before_unique_safety_up", CuaHostDragSafetyUp, &safetyUpAllowed);
        } @catch (NSException *guardException) {
          safetyUpAllowed = NO;
          stopped = YES;
          stopReason = [NSString stringWithFormat:
            @"唯一安全 up 前身份/AX guard 异常 %@；跳过盲发，外层 Deactivated 仍独立核验",
            guardException.name ?: @"NSException"];
        }
      } else if (executionOptions == NULL || executionOptions->protectionCheck == NULL) {
        safetyUpAllowed = executionOptions == NULL;
      }
      if (safetyUpAllowed) {
        CGEventRef releaseEvent = primerRelease ? candidate[2] : releases[safetyReleaseIndex];
        CuaRecipeStep releaseStep = primerRelease ? steps[2] :
          (CuaRecipeStep){ CuaUp, releasePoints[safetyReleaseIndex], 0, 1, 0, 151 };
        NSString *releaseName = primerRelease ? @"primer_safety_release" : @"gesture_safety_release";
        NSNumber *guardElapsedNs = executionOptions != NULL && executionOptions->hostReceiver
          ? CuaLastGuardElapsedNanoseconds(
              (CuaHostActivatedDragContext *)executionOptions->context) : nil;
        BOOL safetyPosted = NO;
        @try {
          if (PostCuaEvent(&route, receiverPID, receiverWindowID, releaseEvent, releaseName, YES,
              cgPostRecipe, previousNativeTimestamp, releaseStep, safetyReleaseIndex,
              accounting, guardElapsedNs, &safetyPosted, receiverLayer, routes)) {
            NSDictionary *releaseSample = Sample(@"after_unique_safety_release");
            [samples addObject:releaseSample];
            frontOrCursorChanged = frontOrCursorChanged ||
              CuaFrontOrCursorChanged(baseline, releaseSample);
            leftButtonBecameActive = CuaLeftButtonActive(releaseSample);
            if (executionOptions != NULL && executionOptions->protectionCheck != NULL)
              (void)executionOptions->protectionCheck(executionOptions->context,
                @"after_unique_safety_up", CuaHostDragSafetyUp, NULL);
          } else {
            stopReason = @"唯一安全 up 时间戳不可用；合成按键状态未知";
          }
        } @catch (NSException *releaseException) {
          stopped = YES;
          stopReason = [NSString stringWithFormat:@"唯一安全 up route/report exception %@",
            releaseException.name ?: @"NSException"];
        }
      } else {
        accounting->safetyUpAttempted = YES;
        stopped = YES;
        if (stopReason == nil || [stopReason isEqual:@"planned recipe completed; business response requires visible UI verification"])
          stopReason = @"host owner/runtime 双绑定或安全 up guard 未能确认，跳过不安全的安全 up";
      }
    }
  }

  NSMutableDictionary *result = nil;
  @try {
    NSMutableArray *eventReports = [NSMutableArray arrayWithCapacity:stepCount];
    for (NSUInteger index = 0; index < stepCount; index++) {
      NSDictionary *eventReport = skyObservedRecipe
        ? (windowActivationPointMode
          ? HostWindowActivatedSkyObservedEventReport(steps[index], candidate[index],
              receiverPID, receiverWindowID, targetRect, NO)
          : SkyObservedEventReport(steps[index], candidate[index], receiverPID, receiverWindowID, NO))
        : (nativeRecipe ? NativeEventReport(steps[index], candidate[index],
            receiverPID, receiverWindowID, NO)
          : CuaEventReport(steps[index], candidate[index], gestureID));
      if (windowActivationPointMode && (index == 1 || index == 2)) {
        NSMutableDictionary *activationMouseReport = [eventReport mutableCopy];
        activationMouseReport[@"event"] = index == 1
          ? @"activation_point_mouse_down" : @"activation_point_mouse_up";
        activationMouseReport[@"constructed_by_shared_window_activation_factory"] = @YES;
        activationMouseReport[@"window_uses_flipped_coordinates"] = @NO;
        activationMouseReport[@"coordinate_policy_evidence"] = @"static AX target path clears flippedCoordinates at 0x10070fac8..0x10070fafc; sendClick reads it at 0x100706050";
        eventReport = activationMouseReport;
      }
      [eventReports addObject:eventReport];
    }
    NSString *routeName = cgPostRecipe ? @"CGEventPostToPid(pid,event)" :
      @"SkyLight SLEventPostToPid(pid,event)";
    NSString *setterName = cgPostRecipe ? @"CGEventSetTimestamp immediately before each post" :
      @"SkyLight SLEventSetIntegerValueField(event,field,value)";
    NSDictionary *reportFields = @{
      @"mode": windowActivationPointMode ? @"host-window-activated-sky-drag-live" :
        (hostReceiver ? @"host-activated-sky-drag-live" :
        (skyObservedRecipe ? @"runtime-sky-observed-live" :
          (nativeRecipe ? @"runtime-native-live" :
            (runtimeSpec != NULL ? @"runtime-live" : @"live")))),
      @"status": stopped ? @"stopped" : @"posted",
      @"stop_reason": stopReason, @"target": target, @"window_owner": owner,
      @"receiver_layer": receiverLayer,
      @"receiver_pid": @(receiverPID), @"receiver_window_id": @(receiverWindowID),
      @"runtime_owner_connection_id_used": skyObservedRecipe && !hostReceiver
        ? @(ownerConnectionID) : (id)[NSNull null],
      @"host_owner_connection_id_used": hostReceiver ? @(ownerConnectionID) : (id)[NSNull null],
      @"outer_wechat_pid": runtimeSpec != NULL ? @(runtimeSpec->outerPID) : (id)[NSNull null],
      @"outer_wechat_window_id": runtimeSpec != NULL ? @(runtimeSpec->outerWindowID) : (id)[NSNull null],
      @"target_selection": runtimeSpec != NULL
        ? @"explicit WeChat outer PID/window and runtime PID/window; no automatic target selection"
        : @"explicit currentWeChat PID and window ID; no automatic target selection",
      @"mouse_target_layer": receiverLayer,
      @"runtime_input_points_fixed": runtimeSpec != NULL ? @YES : @NO,
      @"runtime_input_post_called": @NO,
      @"recipe": skyObservedRecipe ? @"sky_observed_8_event_drag" :
        (nativeRecipe ? @"native_nsevent_15_event_drag" : @"trycua_raw_17_event_drag"),
      @"event_number_policy": skyObservedRecipe
        ? @"fixed observed relative trace replay values; not a universal requirement" : (id)[NSNull null],
      @"delay_policy": skyObservedRecipe
        ? @"30ms between observed posts and 300ms after up; experiment timing only" : (id)[NSNull null],
      @"route": routeName, @"setter": setterName,
      @"requested_route": routeName,
      @"actual_route": accounting->postCount > 0 ? routeName : @"none",
      @"skylight_raw_setter_used": @(!cgPostRecipe),
      @"field_58_group_value": cgPostRecipe ? (id)[NSNull null] : @(gestureID),
      @"field_58_group_value_source": cgPostRecipe ? (id)[NSNull null] :
        @"CurrentMonotonicTimestampNanoseconds() sampled once after prebuild",
      @"clock_policy": cgPostRecipe ? @"current_monotonic_timestamp_before_each_post_strictly_increasing" :
        @"shared_current_uptime_timestamp",
      @"native_event_flags_policy": skyObservedRecipe ? @"zero_flags" :
        (nativeRecipe ? @"NSEventModifierFlagCommand for external foreground app" : (id)[NSNull null]),
      @"frontmost_baseline_pid": baseline[@"frontmost_pid"] ?: [NSNull null],
      @"frontmost_baseline_bundle": baseline[@"frontmost_bundle"] ?: [NSNull null],
      @"frontmost_baseline_is_external_app": runtimeSpec != NULL
        ? @(CuaRuntimeTargetIsUnminimizedBackgroundWindow(target,
          runtimeSpec->outerPID, runtimeSpec->runtimePID, baseline)) : (id)[NSNull null],
      @"planned_event_count": @(stepCount), @"prebuilt_event_count": @(stepCount),
      @"post_count": @(accounting->postCount), @"mouse_post_count": @(accounting->postCount),
      @"core_mouse_event_post_count": @(accounting->corePostCount),
      @"safety_up_count": @(accounting->safetyUpCount),
      @"total_post_count": @(accounting->postCount),
      @"activation_gate_passed": @(activationGatePassed),
      @"safety_release_events_prebuilt": @(skyObservedRecipe ? releaseCount + 1 : releaseCount),
      @"prebuilt_safety_up_count": @(skyObservedRecipe ? releaseCount + 1 : releaseCount),
      @"core_safety_release_events_prebuilt": skyObservedRecipe ? @(releaseCount) : (id)[NSNull null],
      @"primer_release_reuses_primer_up": @(skyObservedRecipe),
      @"prebuilt_batch_reused": @(hostReceiver),
      @"synthetic_button_held_at_end": @(accounting->downHeld),
      @"display_bounds": displayJSON,
      @"primer_used": @(!nativeRecipe && !windowActivationPointMode),
      @"primer_point": nativeRecipe || windowActivationPointMode
        ? (id)[NSNull null] : PointJSON(primer),
      @"primer_verified_outside_all_displays_and_target": @(!nativeRecipe && !windowActivationPointMode),
      @"activation_point_used": @(windowActivationPointMode),
      @"activation_point": windowActivationPointMode ? PointJSON(primer) : (id)[NSNull null],
      @"activation_point_verified_outside_all_displays_and_target": @(windowActivationPointMode),
      @"frontmost_and_cursor_preserved": @(!frontOrCursorChanged),
      @"left_button_active_at_last_sample": @(CuaLeftButtonActive(samples.lastObject)),
      @"requires_visible_ui_verification": @YES,
      @"automatic_retry": @NO, @"global_post_called": @NO,
      @"activation_called": @NO, @"cursor_warp_called": @NO
    };
    NSArray *globalAXGuardSamples = nil;
    if (hostReceiver && executionOptions != NULL && executionOptions->context != NULL) {
      CuaHostActivatedDragContext *context = executionOptions->context;
      globalAXGuardSamples = context->guardSamples ?: @[];
    }
    result = BuildCuaRecipeReport(reportFields, eventReports, routes, samples,
      globalAXGuardSamples);
    if (windowActivationPointMode) {
      NSMutableArray *safetyReleaseReports = [NSMutableArray arrayWithCapacity:releaseCount + 1];
      [safetyReleaseReports addObject:HostWindowActivatedSkyObservedEventReport(steps[2],
        candidate[2], receiverPID, receiverWindowID, targetRect, YES)];
      for (NSUInteger index = 0; index < releaseCount; index++) {
        CuaRecipeStep release = { CuaUp, releasePoints[index], 0, 1, 0, 151 };
        [safetyReleaseReports addObject:HostWindowActivatedSkyObservedEventReport(release,
          releases[index], receiverPID, receiverWindowID, targetRect, YES)];
      }
      result[@"coordinate_policy"] = @"CGEventSetLocation uses screen coordinates; CGEventSetWindowLocation uses global minus host-frame origin; flipped=false";
      result[@"coordinate_policy_evidence"] = @"Static AX target path only: mouseEvent local conversion/setter 0x10075dc20/0x10075dcbc; flip read 0x10075dc88; MouseEventTarget bit getter 0x10070ef14; AX factory clears bit at 0x10070fac8..0x10070fafc; sendClick reads it at 0x100706050; moveMouse local/flip branch 0x10075e184..0x10075e230";
      result[@"window_uses_flipped_coordinates"] = @NO;
      result[@"safety_release_events"] = safetyReleaseReports;
    }
  } @catch (NSException *exception) {
    stopped = YES;
    NSString *reportError = [NSString stringWithFormat:@"recipe report exception %@ after post_count=%lu",
      exception.name ?: @"NSException", (unsigned long)accounting->postCount];
    result = [@{
      @"mode": windowActivationPointMode ? @"host-window-activated-sky-drag-live" :
        (hostReceiver ? @"host-activated-sky-drag-live" : @"runtime-sky-observed-live"),
      @"status": @"stopped", @"error": reportError, @"stop_reason": reportError,
      @"receiver_layer": receiverLayer, @"receiver_pid": @(receiverPID),
      @"receiver_window_id": @(receiverWindowID),
      @"post_count": @(accounting->postCount), @"mouse_post_count": @(accounting->postCount),
      @"core_mouse_event_post_count": @(accounting->corePostCount),
      @"safety_up_count": @(accounting->safetyUpCount),
      @"total_post_count": @(accounting->postCount), @"routes": routes,
      @"events": @[], @"samples": samples,
      @"prebuilt_event_count": @(stepCount), @"automatic_retry": @NO,
      @"global_post_called": @NO, @"runtime_input_post_called": @NO
    } mutableCopy];
  } @finally {
    ReleaseEventArray(candidate, kCuaRecipeEventCount);
    ReleaseEventArray(releases, kCuaSafetyReleaseCount);
    if (source != NULL) CFRelease(source);
    if (route.handle != NULL) dlclose(route.handle);
  }
  return result;
}

static BOOL ParseCuaInt(const char *text, int *result) {
  if (text == NULL || result == NULL || *text == '\0') return NO;
  errno = 0;
  char *end = NULL;
  long value = strtol(text, &end, 10);
  if (errno != 0 || end == text || *end != '\0' || value < INT_MIN || value > INT_MAX) return NO;
  *result = (int)value;
  return YES;
}

// 中文 CLI：无参数与 self-test 仅运行离线验证；runtime recipe 必须显式使用 --execute 并传入当前身份。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    // 中文 CLI：仅在显式诊断参数下读取全局 AX 焦点父链，结果只用于引用等同性判断。
    if (argc == 2 && strcmp(argv[1], "--inspect-global-focus-parents") == 0) {
      NSDictionary *result = InspectGlobalFocusParents();
      WriteJSON(result);
      return [result[@"accepted"] boolValue] ? 0 : 1;
    }
    if (argc == 1 || (argc == 2 && strcmp(argv[1], "--self-test") == 0)) {
      NSDictionary *result = RunCuaRecipeSelfTest();
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    // 中文 CLI：仅显式通知模式进入配对实验；host/runtime receiver 由参数明确选择，不自动回退。
    if (argc == 12 && strcmp(argv[1], "--execute") == 0 &&
        (strcmp(argv[2], "runtime") == 0 || strcmp(argv[2], "runtime-native") == 0 ||
         strcmp(argv[2], "runtime-sky-observed") == 0 ||
         strcmp(argv[2], "runtime-focus-notifications") == 0 ||
         strcmp(argv[2], "runtime-app-activation") == 0 ||
         strcmp(argv[2], "host-app-activation") == 0 ||
         strcmp(argv[2], "host-activated-sky-drag") == 0 ||
         strcmp(argv[2], "host-window-activated-sky-drag") == 0) &&
        strcmp(argv[3], "currentWeChat") == 0) {
      BOOL nativeRecipe = strcmp(argv[2], "runtime-native") == 0;
      BOOL skyObservedRecipe = strcmp(argv[2], "runtime-sky-observed") == 0;
      BOOL focusNotificationMode = strcmp(argv[2], "runtime-focus-notifications") == 0;
      BOOL runtimeAppActivationMode = strcmp(argv[2], "runtime-app-activation") == 0;
      BOOL hostAppActivationMode = strcmp(argv[2], "host-app-activation") == 0;
      BOOL hostActivatedSkyDragMode = strcmp(argv[2], "host-activated-sky-drag") == 0;
      BOOL hostWindowActivatedSkyDragMode =
        strcmp(argv[2], "host-window-activated-sky-drag") == 0;
      BOOL focusOnlyMode = focusNotificationMode || runtimeAppActivationMode ||
        hostAppActivationMode || hostActivatedSkyDragMode || hostWindowActivatedSkyDragMode;
      CuaFocusNotificationExperiment focusExperiment = hostWindowActivatedSkyDragMode
        ? CuaHostWindowActivatedSkyDrag : (hostActivatedSkyDragMode
        ? CuaHostActivatedSkyDrag : (hostAppActivationMode ? CuaApplicationActivationHost :
          (runtimeAppActivationMode ? CuaApplicationActivationRuntime :
            CuaReturnedRuntimeNotification)));
      CuaRecipeMode recipeMode = skyObservedRecipe ? CuaSkyObservedRecipe :
        (nativeRecipe ? CuaNativeRecipe : CuaTrycuaRecipe);
      int values[8] = { 0 };
      BOOL parsed = YES;
      for (NSUInteger index = 0; index < 8; index++)
        parsed = parsed && ParseCuaInt(argv[index + 4], &values[index]);
      if (!parsed || values[0] <= 0 || values[1] <= 0 || values[4] <= 0 ||
          values[5] <= 0 || values[6] <= 0 || values[7] <= 0 || values[0] == values[6]) {
        NSMutableDictionary *failure = focusOnlyMode ? [@{
          @"mode": hostWindowActivatedSkyDragMode ? @"host-window-activated-sky-drag-live" :
            (hostActivatedSkyDragMode ? @"host-activated-sky-drag-live" :
            (hostAppActivationMode ? @"host-app-activation-live" :
              (runtimeAppActivationMode ? @"runtime-app-activation-live" :
                @"runtime-focus-notifications-live"))),
          @"receiver_layer": hostAppActivationMode || hostActivatedSkyDragMode ||
            hostWindowActivatedSkyDragMode ? @"host" : @"runtime",
          @"error": @"runtime 参数无效；需要正 PID/window ID 与正窗口宽高，且外层与 runtime PID 不同",
          @"post_count": @0, @"input_post_called": @NO,
          @"notification_post_count": @0, @"mouse_post_count": @0,
          @"core_mouse_event_post_count": @0, @"safety_up_count": @0,
          @"total_post_count": @0, @"exit_status": @2,
          @"runtime_validation_called": @NO, @"global_ax_query_called": @NO,
          @"actual_route": @"none", @"global_post_called": @NO,
          @"activation_called": @NO, @"raise_called": @NO, @"ax_write_called": @NO
        } mutableCopy] : [RecipeFailureForMode(
          @"runtime 参数无效；需要正 PID/window ID 与正窗口宽高，且外层与 runtime PID 不同",
          0, recipeMode) mutableCopy];
        if (hostActivatedSkyDragMode || hostWindowActivatedSkyDragMode ||
            hostAppActivationMode || runtimeAppActivationMode)
          failure[@"activated_post_called"] = @NO;
        else if (focusNotificationMode)
          failure[@"returned_post_called"] = @NO;
        WriteJSON(failure);
        return 2;
      }
      CuaRuntimeTargetSpec spec = {
        .outerPID = values[0], .outerWindowID = values[1],
        .outerX = values[2], .outerY = values[3],
        .outerWidth = values[4], .outerHeight = values[5],
        .runtimePID = values[6], .runtimeWindowID = values[7]
      };
      NSDictionary *result = focusOnlyMode
        ? RunFocusNotificationPair(&spec, focusExperiment)
        : RunCuaRecipeProbe(spec.runtimePID, spec.runtimeWindowID,
            kRuntimeDragStartX, kRuntimeDragStartY, kRuntimeDragEndX, kRuntimeDragEndY,
            spec.outerX, spec.outerY, spec.outerWidth, spec.outerHeight, &spec,
            recipeMode, NULL);
      WriteJSON(result);
      if (focusOnlyMode) return [result[@"exit_status"] intValue];
      return [result[@"error"] length] == 0 ? 0 : ([result[@"post_count"] unsignedIntegerValue] > 0 ? 0 : 2);
    }
    if (argc == 13 && strcmp(argv[1], "live") == 0 && strcmp(argv[2], "currentWeChat") == 0) {
      int values[10] = { 0 };
      BOOL parsed = YES;
      for (NSUInteger index = 0; index < 10; index++) parsed = parsed && ParseCuaInt(argv[index + 3], &values[index]);
      if (!parsed || values[0] <= 0 || values[1] <= 0 || values[8] <= 0 || values[9] <= 0) {
        WriteJSON(RecipeFailure(@"参数无效；需要正 PID/window ID/窗口宽高与整数坐标", 0));
        return 2;
      }
      NSDictionary *result = RunCuaRecipeProbe(values[0], values[1], values[2], values[3],
        values[4], values[5], values[6], values[7], values[8], values[9], NULL,
        CuaTrycuaRecipe, NULL);
      WriteJSON(result);
      return [result[@"error"] length] == 0 ? 0 : ([result[@"post_count"] unsignedIntegerValue] > 0 ? 0 : 2);
    }
    WriteJSON(Failure(@"usage", @"用法：无参数或 --self-test 执行离线验证；--inspect-global-focus-parents 只读诊断全局 AX focused element 的 AXWindow/AXParent 引用链；--execute runtime-focus-notifications currentWeChat outer_pid outer_window_id bounds_x bounds_y bounds_width bounds_height runtime_pid runtime_window_id 仅发送 Returned→Deactivated 配对；--execute runtime-app-activation currentWeChat 参数相同，仅发送 runtime 的 AppKit ApplicationActivated→Deactivated 配对；--execute host-app-activation currentWeChat 参数相同，仅发送 host AppKit ApplicationActivated→Deactivated 配对；--execute host-activated-sky-drag currentWeChat 参数相同，按 host Activated→预构造八事件 Sky mouse plan→finally Deactivated 执行且逐步保护；--execute host-window-activated-sky-drag currentWeChat 参数相同，读取已绑定 host AXActivationPoint，按 move→windowed Activated→ActivationPoint down/up→核心五鼠标事件→finally Deactivated 执行；--execute runtime currentWeChat 参数相同，使用既有 raw recipe；--execute runtime-native currentWeChat 参数相同，使用既有 NSEvent/CGEventPostToPid 对照；--execute runtime-sky-observed currentWeChat 参数相同，重放本机观察到的八事件 Sky 形状；live currentWeChat pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height 为既有明确单次候选"));
    return 2;
  }
}
