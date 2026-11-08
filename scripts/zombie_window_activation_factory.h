#pragma once

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

typedef void (*ZWA_CGEventSetWindowLocationFunction)(const void *event, CGPoint location);

// 动态解析 CGEventSetWindowLocation 窗口位置 setter；这里只准备内存事件，不查询桌面或投递。
static ZWA_CGEventSetWindowLocationFunction ZWA_ResolveWindowLocationSetter(void) {
  void *symbol = dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation");
  ZWA_CGEventSetWindowLocationFunction function = NULL;
  if (symbol != NULL) memcpy(&function, &symbol, sizeof(function));
  return function;
}

// 仅非零显式窗口、有限点和有效 frame 可选带 ActivationPoint 的窗口事件路径。
static BOOL ZWA_UsesWindowActivationPointPath(NSInteger windowNumber, CGRect frame,
    BOOL pointAvailable, CGPoint point) {
  BOOL frameValid = isfinite(frame.origin.x) && isfinite(frame.origin.y) &&
    isfinite(frame.size.width) && isfinite(frame.size.height) &&
    frame.size.width > 0 && frame.size.height > 0 &&
    isfinite(frame.origin.x + frame.size.width) &&
    isfinite(frame.origin.y + frame.size.height);
  return windowNumber > 0 && frameValid && pointAvailable &&
    isfinite(point.x) && isfinite(point.y);
}

// 保留 AppKit 借出的同一 CGEvent，让后续实际投递复用离线验证过的对象。
static NSDictionary *ZWA_RetainWindowActivationEvent(NSEvent *event) {
  CGEventRef borrowedEvent = event == nil ? NULL : event.CGEvent;
  if (borrowedEvent == NULL) return nil;
  CFRetain(borrowedEvent);
  return @{
    @"nsevent": event,
    @"cg_event": [NSValue valueWithPointer:(const void *)borrowedEvent]
  };
}

// 构造失败或 fixture 完成后，每个 builder 持有的 CGEvent 只释放一次。
static void ZWA_ReleaseWindowActivationEvents(NSArray<NSDictionary *> *events) {
  for (NSDictionary *record in events) {
    CGEventRef event = (CGEventRef)[record[@"cg_event"] pointerValue];
    if (event != NULL) CFRelease(event);
  }
}

// 共享真实 13/1 与 ActivationPoint down/up factory；窗口路径不写入 raw field 52。
static NSDictionary *ZWA_BuildWindowActivationEvents(NSInteger windowNumber, CGRect frame,
    BOOL pointAvailable, CGPoint screenPoint,
    ZWA_CGEventSetWindowLocationFunction setWindowLocation) {
  BOOL windowed = ZWA_UsesWindowActivationPointPath(windowNumber, frame,
    pointAvailable, screenPoint);
  NSString *route = windowed ? @"window_activation_point" : @"windowless_application_activated";
  NSInteger eventWindowNumber = windowed ? windowNumber : 0;
  NSEventModifierFlags flags = windowed ? (NSEventModifierFlags)0xc0000 : 0;
  if (windowed && setWindowLocation == NULL)
    return @{ @"route": route, @"events": @[],
      @"construction_error": @"CGEventSetWindowLocation unavailable" };

  NSEvent *activated = [NSEvent otherEventWithType:(NSEventType)13
    location:NSZeroPoint modifierFlags:flags timestamp:0.0
    windowNumber:eventWindowNumber context:nil subtype:(NSEventSubtype)1 data1:0 data2:0];
  if (activated == nil)
    return @{ @"route": route, @"events": @[],
      @"construction_error": @"AppKit activation factory returned nil" };
  NSDictionary *activatedRecord = ZWA_RetainWindowActivationEvent(activated);
  if (activatedRecord == nil)
    return @{ @"route": route, @"events": @[],
      @"construction_error": @"AppKit activation CGEvent was unavailable" };
  NSMutableArray<NSDictionary *> *events = [NSMutableArray arrayWithObject:activatedRecord];
  if (!windowed)
    return @{ @"route": route, @"events": [events copy], @"construction_error": [NSNull null] };

  NSArray<NSNumber *> *types = @[ @(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp) ];
  CGPoint localPoint = CGPointMake(screenPoint.x - CGRectGetMinX(frame),
    screenPoint.y - CGRectGetMinY(frame));
  for (NSUInteger index = 0; index < types.count; index++) {
    NSEvent *mouseEvent = [NSEvent mouseEventWithType:(NSEventType)types[index].integerValue
      location:screenPoint modifierFlags:0 timestamp:0.0 windowNumber:windowNumber
      context:nil eventNumber:(NSInteger)index + 1 clickCount:1 pressure:1.0];
    NSDictionary *record = ZWA_RetainWindowActivationEvent(mouseEvent);
    if (record == nil) {
      ZWA_ReleaseWindowActivationEvents(events);
      return @{ @"route": route, @"events": @[],
        @"construction_error": @"AppKit mouse factory returned nil" };
    }
    CGEventRef event = (CGEventRef)[record[@"cg_event"] pointerValue];
    CGEventSetFlags(event, 0);
    CGEventSetLocation(event, screenPoint);
    CGEventSetIntegerValueField(event, (CGEventField)3, 0);
    CGEventSetIntegerValueField(event, (CGEventField)7, 3);
    CGEventSetIntegerValueField(event, (CGEventField)91, windowNumber);
    CGEventSetIntegerValueField(event, (CGEventField)92, windowNumber);
    setWindowLocation((const void *)event, localPoint);
    [events addObject:record];
  }
  return @{ @"route": route, @"events": [events copy], @"construction_error": [NSNull null] };
}
