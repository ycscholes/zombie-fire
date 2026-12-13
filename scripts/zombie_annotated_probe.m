// 独立研究入口：复用生产源里的严格窗口检查和 raw 事件构造，不进入生产 helper CLI。
#define main zombie_background_input_embedded_main
#include "zombie_background_input.m"
#undef main

// 检查 Annotated Session 候选是否碰到真实前台或物理光标。
static BOOL FrontOrCursorChanged(NSDictionary *baseline, NSDictionary *sample) {
  if ([baseline[@"frontmost_pid"] intValue] != [sample[@"frontmost_pid"] intValue] ||
      ![baseline[@"frontmost_bundle"] isEqual:sample[@"frontmost_bundle"]]) return YES;
  NSDictionary *firstCursor = baseline[@"cursor"];
  NSDictionary *nextCursor = sample[@"cursor"];
  return fabs([firstCursor[@"x"] doubleValue] - [nextCursor[@"x"] doubleValue]) > 0.5 ||
    fabs([firstCursor[@"y"] doubleValue] - [nextCursor[@"y"] doubleValue]) > 0.5;
}

// 仅在 Annotated Session tap 位置投递，记录本次实际调用并设置当前单调纳秒时间戳。
static BOOL PostAnnotatedEvent(pid_t pid, int windowID, CGEventRef event, NSString *name,
                               NSMutableArray *routes, CGEventTimestamp *lastTimestamp,
                               BOOL *timestampAdjusted) {
  CGEventTimestamp timestamp = CurrentMonotonicTimestampNanoseconds();
  if (timestamp == 0 && *lastTimestamp == 0) return NO;
  if (timestamp == 0 || timestamp <= *lastTimestamp) {
    timestamp = *lastTimestamp + 1;
    *timestampAdjusted = YES;
  }
  CGEventSetTimestamp(event, timestamp);
  CGEventPost(kCGAnnotatedSessionEventTap, event);
  *lastTimestamp = timestamp;
  NSMutableDictionary *route = [MouseRoute(name, pid, windowID, event) mutableCopy];
  route[@"post_route"] = @"CGEventPost(kCGAnnotatedSessionEventTap)";
  route[@"timestamp_set_immediately_before_post"] = @YES;
  [routes addObject:route];
  return YES;
}

// 纯离线构造检查：不查询窗口、不采样桌面、不 post，仅核对候选事件元数据。
static NSDictionary *AnnotatedOfflineSelfTest(void) {
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"annotated-offline-self-test", @"CGEventSetWindowLocation 不可用");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"annotated-offline-self-test", @"无法创建离线 HID source");
  const int fakePID = 424242, fakeWindowID = 424242, fakeOwnerConnection = 525252;
  CGEventRef event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDown,
    fakePID, fakeWindowID, fakeOwnerConnection, 432, 833, 2, 33, 60, setLocation);
  if (event == NULL) {
    CFRelease(source);
    return Failure(@"annotated-offline-self-test", @"无法构造离线 annotated candidate event");
  }
  CGEventTimestamp timestamp = CurrentMonotonicTimestampNanoseconds();
  if (timestamp > 0) CGEventSetTimestamp(event, timestamp);
  int64_t field101Readback = CGEventGetIntegerValueField(event, (CGEventField)101);
  BOOL passed = timestamp > 0 && CGEventGetTimestamp(event) == timestamp &&
    CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID) == fakePID &&
    CGEventGetIntegerValueField(event, (CGEventField)51) == fakeWindowID &&
    CGEventGetIntegerValueField(event, (CGEventField)52) == fakeOwnerConnection &&
    CGEventGetIntegerValueField(event, kCGMouseEventSubtype) == 0 &&
    CGEventGetIntegerValueField(event, kCGMouseEventClickState) == 1 &&
    CGEventGetFlags(event) == 0;
  NSDictionary *result = @{
    @"mode": @"annotated-offline-self-test", @"offline": @YES, @"passed": @(passed),
    @"window_discovery_called": @NO, @"screen_sampling_called": @NO,
    @"post_called": @NO, @"input_post_called": @NO, @"post_to_pid_called": @NO,
    @"candidate_route": @"CGEventPost(kCGAnnotatedSessionEventTap)",
    @"timestamp_ns": @(CGEventGetTimestamp(event)),
    @"field_40_pid": @(CGEventGetIntegerValueField(event, kCGEventTargetUnixProcessID)),
    @"field_51_window_id": @(CGEventGetIntegerValueField(event, (CGEventField)51)),
    @"field_52_owner_connection": @(CGEventGetIntegerValueField(event, (CGEventField)52)),
    @"field_101_requested_opaque_sample": @60,
    @"field_101_source_event_readback": @(field101Readback),
    @"field_101_source_event_readback_matches_request": @(field101Readback == 60),
    @"field_101_note": @"opaque field readback before post is diagnostic only; actual target delivery requires target tap verification",
    @"subtype": @(CGEventGetIntegerValueField(event, kCGMouseEventSubtype)),
    @"click_state": @(CGEventGetIntegerValueField(event, kCGMouseEventClickState)),
    @"flags": @(CGEventGetFlags(event))
  };
  CFRelease(event);
  CFRelease(source);
  return result;
}

// 对唯一绑定的游戏窗口执行一次列表拖动；每次观测到前台/物理光标变化就仅释放后停止。
static NSDictionary *AnnotatedDragProbe(int pid, int windowID, int x1, int y1, int x2, int y2,
                                        int bx, int by, int bw, int bh, int field101Value) {
  NSDictionary *target = ValidateTarget(pid, windowID, bx, by, bw, bh);
  if (target == nil) return Failure(@"annotated-drag-probe", @"游戏窗身份、几何或最小化状态已变化/不唯一");
  if (x1 < bx || x1 >= bx + bw || y1 < by || y1 >= by + bh ||
      x2 < bx || x2 >= bx + bw || y2 < by || y2 >= by + bh)
    return Failure(@"annotated-drag-probe", @"拖动端点超出目标窗口");
  if (field101Value <= 0)
    return Failure(@"annotated-drag-probe", @"field101 必须显式指定当前 HID tap 样本值");
  NSDictionary *owner = ResolveWindowOwner(windowID);
  if (![owner[@"owner_lookup_succeeded"] boolValue] || [owner[@"owner_pid"] intValue] != pid)
    return Failure(@"annotated-drag-probe", @"无法确认动态窗口 owner 属于目标 PID；没有 post");
  int ownerConnection = [owner[@"owner_connection_id"] intValue];
  CGEventSetWindowLocationFunction setLocation = ResolveWindowLocationSetter();
  if (setLocation == NULL) return Failure(@"annotated-drag-probe", @"CGEventSetWindowLocation 不可用；没有 post");
  CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  if (source == NULL) return Failure(@"annotated-drag-probe", @"无法创建 HID event source；没有 post");

  NSMutableArray<NSValue *> *events = [NSMutableArray arrayWithCapacity:15];
  NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:15];
  CGEventRef event = CreateHIDMirrorWindowMouseEvent(source, kCGEventMouseMoved, pid,
    windowID, ownerConnection, x1, y1, bx, by, field101Value, setLocation);
  BOOL created = event != NULL;
  if (created) { StoreOwnedEvent(events, event); [names addObject:@"mouse_moved_prime"]; }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDown, pid,
      windowID, ownerConnection, x1, y1, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [names addObject:@"left_mouse_down"]; }
  }
  for (int step = 1; created && step <= 12; step++) {
    double fraction = (double)step / 12.0;
    int x = (int)llround(x1 + (x2 - x1) * fraction);
    int y = (int)llround(y1 + (y2 - y1) * fraction);
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseDragged, pid,
      windowID, ownerConnection, x, y, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [names addObject:@"left_mouse_dragged"]; }
  }
  if (created) {
    event = CreateHIDMirrorWindowMouseEvent(source, kCGEventLeftMouseUp, pid,
      windowID, ownerConnection, x2, y2, bx, by, field101Value, setLocation);
    created = event != NULL;
    if (created) { StoreOwnedEvent(events, event); [names addObject:@"left_mouse_up"]; }
  }
  if (!created) {
    ReleaseStoredEvents(events);
    CFRelease(source);
    return Failure(@"annotated-drag-probe", @"raw HID 事件预构造失败；没有 post");
  }

  NSDictionary *before = Sample(@"before");
  NSMutableArray *samples = [NSMutableArray arrayWithObject:before];
  NSMutableArray *routes = [NSMutableArray arrayWithCapacity:events.count];
  CGEventTimestamp lastTimestamp = 0;
  BOOL timestampAdjusted = NO;
  NSUInteger posts = 0;
  NSString *stopReason = @"completed";
  BOOL abortForObservedChange = NO;
  BOOL stopAfterDown = NO;

  if (!PostAnnotatedEvent(pid, windowID, StoredEvent(events, 0), names[0], routes,
      &lastTimestamp, &timestampAdjusted)) {
    stopReason = @"monotonic timestamp unavailable before first post";
  } else {
    posts++;
    NSDictionary *afterPrime = Sample(@"after_mouse_moved_prime");
    [samples addObject:afterPrime];
    if (FrontOrCursorChanged(before, afterPrime)) {
      abortForObservedChange = YES;
      stopAfterDown = YES;
      stopReason = @"frontmost application or physical cursor changed after mouseMoved; stopped before down";
    } else if (!PostAnnotatedEvent(pid, windowID, StoredEvent(events, 1), names[1], routes,
        &lastTimestamp, &timestampAdjusted)) {
      stopReason = @"timestamp unavailable before down; no button-down post";
    } else {
      posts++;
      usleep(80000);
      NSDictionary *holding = Sample(@"holding");
      [samples addObject:holding];
      if (FrontOrCursorChanged(before, holding)) {
        abortForObservedChange = YES;
        stopAfterDown = YES;
        stopReason = @"frontmost application or physical cursor changed after down";
      }
      if (stopAfterDown) {
        if (PostAnnotatedEvent(pid, windowID, StoredEvent(events, 14),
            @"left_mouse_up_safety_release", routes, &lastTimestamp, &timestampAdjusted)) posts++;
        [samples addObject:Sample(@"after_safety_release")];
      } else {
        for (NSUInteger index = 2; index < 14; index++) {
          if (!PostAnnotatedEvent(pid, windowID, StoredEvent(events, index), names[index], routes,
              &lastTimestamp, &timestampAdjusted)) {
            stopAfterDown = YES;
            stopReason = @"timestamp unavailable during drag";
            break;
          }
          posts++;
          usleep(16000);
          NSString *phase = [NSString stringWithFormat:@"after_drag_%lu", (unsigned long)(index - 1)];
          NSDictionary *dragSample = Sample(phase);
          [samples addObject:dragSample];
          if (FrontOrCursorChanged(before, dragSample)) {
            abortForObservedChange = YES;
            stopAfterDown = YES;
            stopReason = @"frontmost application or physical cursor changed during drag";
            break;
          }
        }
        if (stopAfterDown) {
          if (PostAnnotatedEvent(pid, windowID, StoredEvent(events, 14),
              @"left_mouse_up_safety_release", routes, &lastTimestamp, &timestampAdjusted)) posts++;
          [samples addObject:Sample(@"after_safety_release")];
        } else {
          if (PostAnnotatedEvent(pid, windowID, StoredEvent(events, 14), names[14], routes,
              &lastTimestamp, &timestampAdjusted)) posts++;
          else stopReason = @"timestamp unavailable before up; release was not posted";
          NSDictionary *after = Sample(@"after");
          [samples addObject:after];
          if (FrontOrCursorChanged(before, after)) {
            abortForObservedChange = YES;
            stopReason = @"frontmost application or physical cursor changed by end of annotated drag";
          }
        }
      }
    }
  }

  ReleaseStoredEvents(events);
  CFRelease(source);
  NSMutableDictionary *result = [@{
    @"mode": @"annotated-drag-probe", @"target": target, @"samples": samples,
    @"routes": routes, @"post_route": @"CGEventPost(kCGAnnotatedSessionEventTap)",
    @"post_count": @(posts), @"post_to_pid_called": @NO,
    @"global_hid_post_called": @NO, @"global_session_post_called": @NO,
    @"activation_called": @NO, @"physical_cursor_warp_called": @NO,
    @"field_52_source": @"dynamic_sls_window_owner_connection",
    @"field_101_value": @(field101Value), @"field_101_semantics": @"opaque current-run HID sample",
    @"timestamp_source": @"mach_absolute_time converted to nanoseconds",
    @"timestamp_adjusted_for_strict_order": @(timestampAdjusted),
    @"front_or_cursor_change_detected": @(abortForObservedChange),
    @"possible_physical_input_interaction_observed": @(abortForObservedChange),
    @"stop_reason": stopReason,
    @"business_response": @"requires visible UI verification"
  } mutableCopy];
  [result addEntriesFromDictionary:owner];
  return result;
}

// 独立中文 CLI 只暴露一次 drag 和不投递的 self-test，不接入 production helper。
int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "--self-test") == 0) {
      NSDictionary *result = AnnotatedOfflineSelfTest();
      WriteJSON(result);
      return [result[@"passed"] boolValue] ? 0 : 1;
    }
    if (argc == 12) {
      int values[11] = { 0 };
      for (int index = 0; index < 11; index++) {
        if (!ParseInt(argv[index + 1], &values[index])) {
          WriteJSON(Failure(@"annotated-drag-probe", @"参数格式错误；没有 post"));
          return 2;
        }
      }
      NSDictionary *result = AnnotatedDragProbe(values[0], values[1], values[2], values[3],
        values[4], values[5], values[6], values[7], values[8], values[9], values[10]);
      WriteJSON(result);
      return result[@"error"] == nil ? 0 : 1;
    }
    WriteJSON(Failure(@"annotated-drag-probe", @"用法：zombie_annotated_probe --self-test | pid window_id x1 y1 x2 y2 bounds_x bounds_y bounds_width bounds_height field101_value"));
    return 2;
  }
}
