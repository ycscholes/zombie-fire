#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "zombie_window_activation_factory.h"

// 仅将坐标字段转成 JSON；读取值来自已构造事件，不访问桌面。
static NSDictionary *PointJSON(CGPoint point) {
  return @{@"x": @(point.x), @"y": @(point.y)};
}

// 只读取该 NSEvent 类型支持的字段：AppKitDefined 读 data1/2，鼠标事件读 eventNumber/clickCount/pressure。
static NSDictionary *NSEventWindowActivationReadback(NSEvent *event,
                                                       BOOL includeScreenArgument,
                                                       CGPoint screenArgument) {
  BOOL mouseEvent = event.type == NSEventTypeLeftMouseDown ||
    event.type == NSEventTypeLeftMouseUp;
  BOOL appKitDefined = event.type == (NSEventType)13;
  return @{
    @"type": @(event.type), @"subtype": @(event.subtype),
    @"subtype_raw16": @((uint16_t)event.subtype),
    @"timestamp_seconds": @(event.timestamp),
    @"window_number": @(event.windowNumber),
    @"location_in_window": PointJSON(event.locationInWindow),
    @"location_argument_screen": includeScreenArgument
      ? PointJSON(screenArgument) : (id)[NSNull null],
    @"modifier_flags": @(event.modifierFlags),
    @"data1": appKitDefined ? @(event.data1) : (id)[NSNull null],
    @"data2": appKitDefined ? @(event.data2) : (id)[NSNull null],
    @"event_number": mouseEvent ? @(event.eventNumber) : (id)[NSNull null],
    @"click_count": mouseEvent ? @(event.clickCount) : (id)[NSNull null],
    @"pressure": mouseEvent ? @(event.pressure) : (id)[NSNull null]
  };
}

// fixture 完成读回或构造失败后释放每个保留的 CGEvent 一次。
static void ReleaseWindowActivationEvents(NSArray<NSDictionary *> *events) {
  ZWA_ReleaseWindowActivationEvents(events);
}

// 采集实际 NSEvent 和 CGEvent 读回；window-local 字段没有 getter 时只记录 NSEvent 往返值。
static NSDictionary *WindowActivationEventReport(NSString *name, NSDictionary *eventRecord,
                                                  CGPoint localWindowPoint,
                                                  CGPoint screenPoint,
                                                  BOOL mouseEvent) {
  NSEvent *event = eventRecord[@"nsevent"];
  CGEventRef cgEvent = (CGEventRef)[eventRecord[@"cg_event"] pointerValue];
  NSEvent *roundTrip = cgEvent == NULL ? nil : [NSEvent eventWithCGEvent:cgEvent];
  if (event == nil || cgEvent == NULL) {
    return @{
      @"name": name, @"nsevent_created": @(event != nil),
      @"cg_event_nonnull": @(cgEvent != NULL), @"round_trip_created": @NO,
      @"error": @"NSEvent or its CGEvent was unavailable"
    };
  }

  NSMutableDictionary *cgReadback = [@{
    @"event_type": @(CGEventGetType(cgEvent)),
    @"flags": @(CGEventGetFlags(cgEvent)),
    @"location": PointJSON(CGEventGetLocation(cgEvent)),
    @"timestamp_ns": @(CGEventGetTimestamp(cgEvent)),
    @"field_3_button": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)3)),
    @"field_7_subtype": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)7)),
    @"field_51": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)51)),
    @"field_52": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)52)),
    @"field_91": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)91)),
    @"field_92": @(CGEventGetIntegerValueField(cgEvent, (CGEventField)92)),
    @"nsevent_round_trip_location_in_window": roundTrip == nil
      ? (id)[NSNull null] : PointJSON(roundTrip.locationInWindow),
    @"window_location_readback_source": @"NSEvent eventWithCGEvent locationInWindow",
    @"window_location_coordinate_semantics": @"observed_round_trip_only"
  } mutableCopy];
  cgReadback[@"window_location_set_argument"] =
    mouseEvent ? PointJSON(localWindowPoint) : (id)[NSNull null];

  return @{
    @"name": name,
    @"nsevent_created": @YES,
    @"nsevent_readback": NSEventWindowActivationReadback(event, mouseEvent, screenPoint),
    @"cg_event_nonnull": @YES,
    @"round_trip_created": @(roundTrip != nil),
    @"nsevent_round_trip": roundTrip == nil ? (id)[NSNull null]
      : NSEventWindowActivationReadback(roundTrip, NO, CGPointZero),
    @"cg_readback": cgReadback,
    @"error": [NSNull null]
  };
}

// 用真实 AppKit factory 构造 13/1；有效窗口点路径按静态证据追加 down/up，失败不自动回退。
static NSDictionary *BuildWindowActivationEvents(NSInteger windowNumber, CGRect frame,
                                                  BOOL pointAvailable, CGPoint screenPoint,
                                                  ZWA_CGEventSetWindowLocationFunction setWindowLocation) {
  return ZWA_BuildWindowActivationEvents(windowNumber, frame, pointAvailable,
    screenPoint, setWindowLocation);
}

// 离线 fixture 调用与实际构造相同的选择器和 AppKit factory，不把窗口外有限点误判为不可用。
static NSDictionary *BuildWindowActivationFixtureCase(NSString *caseName, NSInteger windowNumber,
                                                        CGRect frame, BOOL pointAvailable,
                                                        CGPoint point,
                                                        ZWA_CGEventSetWindowLocationFunction setWindowLocation) {
  BOOL pointFinite = pointAvailable && isfinite(point.x) && isfinite(point.y);
  NSDictionary *built = BuildWindowActivationEvents(windowNumber, frame,
    pointAvailable, point, setWindowLocation);
  NSArray<NSDictionary *> *eventRecords = built[@"events"];
  NSMutableArray<NSDictionary *> *eventReports = [NSMutableArray arrayWithCapacity:eventRecords.count];
  NSUInteger mouseEventCount = 0;
  CGPoint localWindowPoint = CGPointMake(point.x - CGRectGetMinX(frame),
    point.y - CGRectGetMinY(frame));
  for (NSUInteger index = 0; index < eventRecords.count; index++) {
    NSDictionary *eventRecord = eventRecords[index];
    NSEvent *event = eventRecord[@"nsevent"];
    BOOL isMouseEvent = event.type == NSEventTypeLeftMouseDown ||
      event.type == NSEventTypeLeftMouseUp;
    if (isMouseEvent) mouseEventCount++;
    NSString *eventName = index == 0
      ? ([built[@"route"] isEqual:@"window_activation_point"]
        ? @"application_activated_window" : @"application_activated_windowless")
      : (event.type == NSEventTypeLeftMouseDown
        ? @"activation_point_mouse_down" : @"activation_point_mouse_up");
    [eventReports addObject:WindowActivationEventReport(eventName, eventRecord,
      localWindowPoint, point, isMouseEvent)];
  }
  ReleaseWindowActivationEvents(eventRecords);
  return @{
    @"case": caseName,
    @"route": built[@"route"],
    @"input_window_number": @(windowNumber),
    @"input_point_available": @(pointAvailable),
    @"input_point_finite": @(pointFinite),
    @"input_point_screen": pointFinite ? PointJSON(point) : (id)[NSNull null],
    @"explicit_frame": @{
      @"x": @(frame.origin.x), @"y": @(frame.origin.y),
      @"width": @(frame.size.width), @"height": @(frame.size.height)
    },
    @"event_count": @(eventReports.count),
    @"mouse_event_count": @(mouseEventCount),
    @"events": eventReports,
    @"construction_error": built[@"construction_error"]
  };
}

// 运行非零/零窗口、缺失点和非有限点四种 fixture；只验证构造与读回，不投递事件。
static NSDictionary *RunWindowActivationFixture(void) {
  const NSInteger fixtureWindowNumber = 48879;
  CGRect fixtureFrame = CGRectMake(18, 33, 508, 949);
  CGPoint fixturePoint = CGPointMake(-1, 983);
  ZWA_CGEventSetWindowLocationFunction setWindowLocation = ZWA_ResolveWindowLocationSetter();
  NSDictionary *windowNonzero = BuildWindowActivationFixtureCase(@"window_nonzero",
    fixtureWindowNumber, fixtureFrame, YES, fixturePoint, setWindowLocation);
  NSDictionary *windowZero = BuildWindowActivationFixtureCase(@"window_zero",
    0, fixtureFrame, YES, fixturePoint, setWindowLocation);
  NSDictionary *pointMissing = BuildWindowActivationFixtureCase(@"point_missing",
    fixtureWindowNumber, fixtureFrame, NO, CGPointZero, setWindowLocation);
  NSDictionary *pointNonfinite = BuildWindowActivationFixtureCase(@"point_nonfinite",
    fixtureWindowNumber, fixtureFrame, YES, CGPointMake(NAN, 983), setWindowLocation);
  NSDictionary *cases = @{
    @"window_nonzero": windowNonzero, @"window_zero": windowZero,
    @"point_missing": pointMissing, @"point_nonfinite": pointNonfinite
  };

  NSArray<NSDictionary *> *windowedEvents = windowNonzero[@"events"];
  NSArray<NSDictionary *> *fallbackCases = @[ windowZero, pointMissing, pointNonfinite ];
  BOOL fallbackCasesPass = YES;
  for (NSDictionary *fixtureCase in fallbackCases) {
    NSArray<NSDictionary *> *events = fixtureCase[@"events"];
    NSDictionary *notice = events.count == 1 ? events[0] : nil;
    fallbackCasesPass = fallbackCasesPass &&
      [fixtureCase[@"route"] isEqual:@"windowless_application_activated"] &&
      [fixtureCase[@"event_count"] unsignedIntegerValue] == 1 &&
      [fixtureCase[@"mouse_event_count"] unsignedIntegerValue] == 0 &&
      [fixtureCase[@"construction_error"] isEqual:[NSNull null]] &&
      [notice[@"nsevent_readback"][@"type"] integerValue] == 13 &&
      [notice[@"nsevent_readback"][@"subtype"] integerValue] == 1 &&
      [notice[@"nsevent_readback"][@"window_number"] integerValue] == 0 &&
      [notice[@"nsevent_readback"][@"modifier_flags"] unsignedIntegerValue] == 0;
  }
  NSDictionary *activated = windowedEvents.count == 3 ? windowedEvents[0] : nil;
  BOOL windowedCasePass = [windowNonzero[@"route"] isEqual:@"window_activation_point"] &&
    [windowNonzero[@"event_count"] unsignedIntegerValue] == 3 &&
    [windowNonzero[@"mouse_event_count"] unsignedIntegerValue] == 2 &&
    [windowNonzero[@"construction_error"] isEqual:[NSNull null]] &&
    [activated[@"nsevent_readback"][@"type"] integerValue] == 13 &&
    [activated[@"nsevent_readback"][@"subtype"] integerValue] == 1 &&
    [activated[@"nsevent_readback"][@"window_number"] integerValue] == fixtureWindowNumber &&
    [activated[@"nsevent_readback"][@"modifier_flags"] unsignedIntegerValue] == 0xc0000 &&
    [windowedEvents[1][@"cg_readback"][@"field_91"] integerValue] == fixtureWindowNumber &&
    [windowedEvents[2][@"cg_readback"][@"field_92"] integerValue] == fixtureWindowNumber;
  BOOL passed = fallbackCasesPass && windowedCasePass;
  return @{ @"passed": @(passed), @"cases": cases,
    @"window_location_setter_resolved": @(setWindowLocation != NULL) };
}

// 用公开 NSEvent 工厂构造通知，读回真实 CGEvent 字段后立即释放持有的事件。
static NSDictionary *InspectNotification(NSString *name, NSInteger eventType,
                                          int16_t rawSubtype, uint64_t fixtureTimestamp) {
  NSEvent *created = nil;
  CGEventRef retainedEvent = NULL;
  @try {
    created = [NSEvent otherEventWithType:(NSEventType)eventType
                                  location:NSZeroPoint
                             modifierFlags:0
                                 timestamp:0.0
                              windowNumber:0
                                   context:nil
                                   subtype:(NSEventSubtype)rawSubtype
                                     data1:0
                                     data2:0];
    if (created == nil) {
      return @{
        @"name": name, @"nsevent_created": @NO, @"cg_event_nonnull": @NO,
        @"round_trip_created": @NO, @"error": @"NSEvent factory returned nil"
      };
    }

    CGEventRef borrowedEvent = created.CGEvent;
    if (borrowedEvent == NULL) {
      return @{
        @"name": name, @"nsevent_created": @YES, @"cg_event_nonnull": @NO,
        @"round_trip_created": @NO, @"nsevent_type": @(created.type),
        @"nsevent_subtype": @(created.subtype), @"error": @"NSEvent.CGEvent returned NULL"
      };
    }
    CFRetain(borrowedEvent);
    retainedEvent = borrowedEvent;

    // 假纳秒值只检验公开 setter 的离线读回，不代表系统事件时间或投递。
    CGEventSetTimestamp(retainedEvent, fixtureTimestamp);
    NSEvent *roundTrip = [NSEvent eventWithCGEvent:retainedEvent];
    CGPoint location = CGEventGetLocation(retainedEvent);
    int64_t mouseSubtypeField = CGEventGetIntegerValueField(retainedEvent, kCGMouseEventSubtype);
    int64_t targetPID = CGEventGetIntegerValueField(retainedEvent, kCGEventTargetUnixProcessID);
    int64_t field51 = CGEventGetIntegerValueField(retainedEvent, (CGEventField)51);
    int64_t field91 = CGEventGetIntegerValueField(retainedEvent, kCGMouseEventWindowUnderMousePointer);
    int64_t field92 = CGEventGetIntegerValueField(retainedEvent,
      kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent);

    return @{
      @"name": name,
      @"nsevent_created": @YES,
      @"nsevent_type": @(created.type),
      @"nsevent_subtype": @(created.subtype),
      @"nsevent_subtype_raw16": @((uint16_t)created.subtype),
      @"nsevent_timestamp_seconds": @(created.timestamp),
      @"nsevent_window_number": @(created.windowNumber),
      @"nsevent_location_in_window": PointJSON(created.locationInWindow),
      @"nsevent_modifier_flags": @(created.modifierFlags),
      @"nsevent_data1": @(created.data1),
      @"nsevent_data2": @(created.data2),
      @"cg_event_nonnull": @YES,
      @"round_trip_created": @(roundTrip != nil),
      @"round_trip_nsevent_type": roundTrip == nil ? [NSNull null] : @(roundTrip.type),
      @"round_trip_nsevent_subtype": roundTrip == nil ? [NSNull null] : @(roundTrip.subtype),
      @"round_trip_nsevent_timestamp_seconds": roundTrip == nil ? [NSNull null] : @(roundTrip.timestamp),
      @"round_trip_data1": roundTrip == nil ? [NSNull null] : @(roundTrip.data1),
      @"round_trip_data2": roundTrip == nil ? [NSNull null] : @(roundTrip.data2),
      @"factory_arguments": @{
        @"location": PointJSON(NSZeroPoint), @"modifier_flags": @0,
        @"timestamp_seconds": @0, @"window_number": @0, @"context_is_nil": @YES,
        @"data1": @0, @"data2": @0
      },
      @"cg_readback": @{
        @"event_type": @(CGEventGetType(retainedEvent)),
        @"field_7_kCGMouseEventSubtype": @(mouseSubtypeField),
        @"flags": @(CGEventGetFlags(retainedEvent)),
        @"location": PointJSON(location),
        @"timestamp_ns": @(CGEventGetTimestamp(retainedEvent)),
        @"target_pid": @(targetPID), @"field_51": @(field51),
        @"field_91": @(field91), @"field_92": @(field92)
      },
      @"cg_type_matches_nsevent_type": @(CGEventGetType(retainedEvent) == (CGEventType)created.type),
      @"field_7_matches_nsevent_subtype": @(mouseSubtypeField == created.subtype),
      @"error": [NSNull null]
    };
  } @catch (NSException *exception) {
    return @{
      @"name": name, @"nsevent_created": @(created != nil),
      @"cg_event_nonnull": @(retainedEvent != NULL), @"round_trip_created": @NO,
      @"exception_name": exception.name ?: @"NSException",
      @"error": @"AppKit threw while constructing or reading the event"
    };
  } @finally {
    if (retainedEvent != NULL) CFRelease(retainedEvent);
  }
}

// 构造 processNotification、AppKit 激活及 deactivate 对照，并汇总纯离线安全标记。
static NSDictionary *RunOfflineProbe(void) {
  const uint64_t fixtureTimestampBase = UINT64_C(9876543210);
  NSArray<NSDictionary *> *specifications = @[
    @{@"name": @"focus_returned", @"type": @21, @"subtype": @(-32768)},
    @{@"name": @"focus_removed_taken", @"type": @21, @"subtype": @16384},
    @{@"name": @"application_activated", @"type": @13, @"subtype": @1},
    @{@"name": @"deactivated_control", @"type": @13, @"subtype": @2}
  ];
  NSMutableArray<NSDictionary *> *events = [NSMutableArray arrayWithCapacity:specifications.count];
  BOOL roundTripPassed = YES;
  for (NSUInteger index = 0; index < specifications.count; index++) {
    NSDictionary *specification = specifications[index];
    NSDictionary *event = InspectNotification(specification[@"name"],
      [specification[@"type"] integerValue], (int16_t)[specification[@"subtype"] intValue],
      fixtureTimestampBase + index);
    [events addObject:event];
    if (![event[@"nsevent_created"] boolValue] || ![event[@"cg_event_nonnull"] boolValue] ||
        ![event[@"round_trip_created"] boolValue] ||
        [event[@"round_trip_nsevent_type"] integerValue] != [specification[@"type"] integerValue] ||
        [event[@"round_trip_nsevent_subtype"] integerValue] != [specification[@"subtype"] integerValue])
      roundTripPassed = NO;
  }
  NSDictionary *windowActivationFixture = RunWindowActivationFixture();
  roundTripPassed = roundTripPassed && [windowActivationFixture[@"passed"] boolValue];
  return @{
    @"mode": @"offline-construction", @"offline": @YES,
    @"nsevent_round_trip_passed": @(roundTripPassed),
    @"event_count": @(events.count), @"events": events,
    @"window_activation_fixture": windowActivationFixture,
    @"timestamp_source": @"offline fixture only; not a delivery timestamp",
    @"fixture_timestamp_base_ns": @(fixtureTimestampBase),
    @"post_count": @0, @"input_post_called": @NO,
    @"window_discovery_called": @NO, @"screen_sampling_called": @NO,
    @"activation_called": @NO, @"ax_write_called": @NO
  };
}

// 序列化 JSON 到指定流；仅处理内存中的结果对象。
static BOOL WriteJSON(NSDictionary *payload, FILE *stream) {
  NSError *error = nil;
  NSData *data = [NSJSONSerialization dataWithJSONObject:payload
    options:NSJSONWritingFragmentsAllowed error:&error];
  if (data == nil) return NO;
  return fwrite(data.bytes, 1, data.length, stream) == data.length && fputc('\n', stream) != EOF;
}

// CLI 只接受无参数默认离线构造或 --self-test；其余输入在构造前拒绝。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    BOOL accepted = argc == 1 || (argc == 2 && strcmp(argv[1], "--self-test") == 0);
    if (!accepted) {
      NSDictionary *rejected = @{
        @"rejected": @YES, @"error": @"only the default mode or --self-test is supported",
        @"event_count": @0, @"post_count": @0, @"input_post_called": @NO
      };
      WriteJSON(rejected, stderr);
      return 2;
    }
    NSDictionary *report = RunOfflineProbe();
    WriteJSON(report, stdout);
    return [report[@"nsevent_round_trip_passed"] boolValue] ? 0 : 1;
  }
}
