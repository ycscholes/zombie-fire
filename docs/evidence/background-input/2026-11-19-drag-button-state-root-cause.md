# 后台拖动无位移的根因闭环：全局左键状态（2026-11-19）

## 结论

后台定向拖动（`CGEventSetWindowLocation` + `CGEventPostToPid`）在 Chromium/WMPF 渲染层**不可能产生拖动语义**，原因不在事件字段，而在 Chromium 读的是系统全局按键状态：

```objc
// chromium/components/input/web_input_event_builders_mac.mm
NSUInteger pressed_buttons = [NSEvent pressedMouseButtons];   // 系统级 HID 状态
if (pressed_buttons & (1 << 0))
  modifiers |= blink::WebInputEvent::kLeftButtonDown;
```

定向投递绕过 HID 层，全局左键状态始终为"释放"，因此 `pointermove.buttons` 恒为 0，
拖动被当作悬停移动丢弃。要让全局状态置位只能走 HID 投递，而 HID 事件携带坐标，
必然移动真实光标——与"不抢鼠标"的最终目标直接冲突。

## 本轮实测证据

### 1. Chromium 页面接受同一套事件（决定性）

自建接收页（大字号回读，截图 OCR 判读，未用 DevTools）：
`down 1 / move 12 / up 1`、`trust 14`（全部 isTrusted）、`types pdown,pmove,m0,pup`、
`moveY 436->253`（坐标确认跨越 183px）、**`buttons 0`**、`scroll 0->0`。

即：事件完整送达、坐标在动、浏览器信任，但 buttons 为 0 → 不会触发拖动/滚动。

### 2. 游戏窗口内六种变体全部零位移

历练列表页（窗口 4923，PID 493），每次投递后截图 + Vision OCR 比对五个列表标题
（深渊挑战/深渊同行/寰球救援/寰球远征/寰球征途）纵向位置，全部 0 位移：

| 变体 | 说明 | 结果 |
| --- | --- | --- |
| `drag`（生产） | clickstate=1、pressure=NSEvent 默认 | 0 位移，起点弹道具说明浮层 |
| `drag-natural` | mouseMoved 预热 + drag 的 clickstate=0 + 递增 eventNumber + pressure=1.0 | 0 位移 |
| `drag-natural-flag` | 同上，另加 flags 左键位 0x1 | 0 位移 |
| `scroll`（行单位） | 生产滚轮 | 0 位移 |
| `scroll-source-probe` | HIDSystemState source | 0 位移 |
| `scroll-window-probe` | HID source + field 51 | 0 位移 |

另：真实光标 warp 到窗口内做悬停后再投递，同样 0 位移（悬停假设排除）；
warp 后立即还原，前台未切换。

### 3. 事件确实到达游戏进程

`observe-target-input` 在投递期间记录到 14 个事件（1 down + 12 dragged + 1 up），
窗口内坐标 249→549 逐点递增，`post_to_pid=493`。送达不是问题，消费才是。

### 4. 该列表本身只吃拖动

`2026-11-07-pixel-wheel/game-wheel-pilot.md` 已记录用户确认：实体滚轮和两指都推不动
历练列表。所以这个页面无法用滚轮替代拖动。

## 与既有记录的差异

此前把"投递成功 + 光标 0px"当作拖动成功是错的（用户 2026-11-19 指出）。本轮已把
`scripts/verify_pointer_isolation.py` 的判定改为三件事同时成立才算 pass：

1. `drag_posted`：路由序列 down 开头、恰好一个 up 收尾、无 safety_release；
2. `drag_path_displacement`：投递轨迹累计位移 ≥ `--min-path-px`（默认 100px）；
3. `business_effect`：投递后窗口截图 OCR 必须出现 `--expect-text` 指定文本。

示例（当前真实结果：轨迹 320px、业务 fail）：

```sh
python3 scripts/verify_pointer_isolation.py --drag 120,700,120,380 --local --expect-text 终末危机
# → business: 终末危机=absent | verdict: fail
```

## 可用与不可用

- 可用（纯后台，不碰光标/前台）：全部点击类动作。
- 不可用（结构性）：任何需要拖动/滚动的列表操作，包括历练列表进入终末危机、
  战场争霸扫荡前下滚、商店/军团商店列表下滚、通行证周日分支。
- 唯一可让拖动真实生效的方式是 HID 投递，用户 2026-11-19 明确否决（会抢鼠标）。

## 复现命令

```sh
# 1. 业务判定（含 OCR 证据）
python3 scripts/verify_pointer_isolation.py --drag 120,700,120,380 --local --expect-text 终末危机

# 2. 探针（仅协调者验证用，不接入生产）
python3 scripts/zombie_background_input.py drag-natural 493 4923 122 733 122 413 2 33 508 949
python3 scripts/zombie_background_input.py drag-natural-flag 493 4923 122 733 122 413 2 33 508 949
```
