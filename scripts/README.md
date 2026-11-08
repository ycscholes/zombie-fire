# Script layout

研究用真实接收端入口为`zombie_receiver_probe.py`：构建临时自有App，以真实NSSlider和WKWebView比较三种监听方式，仅向同一runner的自有兄弟进程发送。它不操作微信，也不属于业务CLI。复现时`--output-dir`必须是新目录：

```bash
python3 scripts/zombie_receiver_probe.py --recording docs/evidence/background-input/2026-11-06-live-gesture-copy-armed.json --output-dir /tmp/zombie-real-receiver-new-run
```

诊断结果分开记录post、窗口/tap接收和实际控件状态；自有程序成功不能替代当前微信的单命令及并发验收。

`zombie_click.py` is the only CLI entry point. `zombie_common.py` owns the
shared safety boundary and input primitives, while `zombie_actions.py` owns
the calibrated action registry. Page-specific commands are split into
`zombie_tasks/{patrol,mechanical_shock,battle_pass,armed,mimic,home,legion,journey,base,shop,daily}.py`; shared named
task IDs and suffix selection live in `zombie_tasks/resume.py`.

The daily workflow has thirteen phases; gated `mechanical.shock`, `armed.descent`,
`mimic.card_library`, and `pass.daily` follow patrol in that
order. Legacy `--from-step 2`
through `8` still start at calendar through shop, so only a full run includes
the inserted phases. Use the repository unittest command from the root for
verification.

首页左侧入口可用 `--armed-entry-position`、`--mechanical-shock-entry-position`、
`--mimic-entry-position` 选择第 1 至 8 位，单命令和 `daily-rewards` 均支持。第 5 至 8 位会先滚到底，位置按首页共有 8 个入口（含顶部横幅）计算。
对应的 508×949 窗口内 y 坐标为 169、230、292、354；第 2、4 位为推算值，
实机使用前应确认。App 命令页面保存各自上次选择，并用于对应日常阶段；
直接使用 CLI 未指定时读取坐标配置中的位置。

Standalone `battle-pass-daily` defaults all three reward states to `available` as fixed
assumptions, not observations. Override them if the page differs:
`--free-claim-state available|claimed` and
`--work-plan-sign-state available|claimed`. Daily mode accepts
`--pass-free-claim-state` and `--pass-work-plan-sign-state`; these also default
to `available` in daily mode. The task claims only the green free one-click reward
and the current weekday's direct-free sign-in; it never targets paid offers or
make-up sign-in. On Sunday it performs one left-edge drag before the sign-in;
that path is visually inferred and still needs live validation. Before returning
home, the task opens 牌海列阵, waits one second, and uses the shared reward
cycle on its free one-click claim by default; use `--card-sea-claim-state claimed`
to skip it. Daily mode requires `--pass-card-sea-claim-state available`; missing state skips that claim
and marks the phase partial.

Standalone `armed-descent` defaults to `checked`, `available`, and 3 as fixed
assumptions, not observations. Override them with `--skip-animation-state`,
`--free-draw-state`, and `--task-claims` when the current page differs. In daily
mode, use the `--armed-` prefixed flags to provide current observations. Without
all gates the daily phase is skipped, later phases continue, and the run is
reported as partial. The free ad is attempted at most once; task claims repeat
only the current first claim row for the confirmed count.

`mimic-card-library` requires current-run evidence for all four gates:
`--mimic-skip-animation-state checked|unchecked`,
`--mimic-free-draw-state available|claimed`, `--mimic-task-claims N`, and
`--mimic-one-click-claim-state available|claimed`. Daily mode accepts the same
`--mimic-` flags; missing values skip that phase safely and make the daily
result partial. The red-dot page's one-click claim runs only when confirmed
available, and always uses the free green button.

The standalone `mechanical-shock` command defaults to the fixed assumptions
`checked`, `3`, and `available` for these three gates; pass explicit values to
override them when the current page differs:
`--mechanical-shock-skip-animation-state checked|unchecked`,
`--mechanical-shock-task-claims N` (0 through 3), and
`--mechanical-shock-mech-fight-claim-state available|claimed`. These defaults
are not observations of the current screen. `daily-rewards` still requires all
three flags explicitly; missing gates skip the phase and make the daily result
partial. Only an `unchecked` animation value clicks the box, the task list
claims the supplied number of current first rows, and the mech-fight one-click
reward is claimed only when its value is `available`. The flow closes the task
list, opens the bottom-right mech-fight tab, and returns to game home with
`back_bottom_left`.

Use `daily-rewards --from-task legion.shop_purchases` to resume at that
business task and continue through later daily phases. Existing
`daily-rewards --from-step N` remains available and cannot be combined with
`--from-task`. A selected task runs with later tasks in its route; earlier IDs
are reported as skipped and are not checked. The game must already be on the
selected task's entry page. `--dry-run` prints the selector plan without input.

Composite commands accept these local task IDs:

| Command | IDs | Entry page for the selected ID |
| --- | --- | --- |
| `patrol-full-from-home` | `claim`, `quick_patrol`, `ad_patrol` | Home for `claim`; patrol panel for the other two |
| `legion-daily-rewards` | `daily_cut`, `foreign_rewards`, `shop`, `journey_gifts` | Home for the first two; Legion page for the last two |
| `journey-daily-rewards` | `resources`, `purifier` | Home |
| `base-training-hall` | `cafeteria`, `global_rescue`, `global_expedition`, `deep_abyss`, `terminal_crisis`, `battlefield_contest`, `element_trial`, `play_shop` | Base page for `cafeteria`; training-hall list for the rest. Battlefield Contest and Element Trial auto-scroll to the bottom; `--skip-scroll` requires the list at bottom |
| `shop-training-hall` | `resource_gold`, `special_pack_gold` | Home for `resource_gold`; special-pack shop page for `special_pack_gold` |
| `legion-reward-claims` | `sweeps`, `legion_rewards`, `personal_rewards` | Home; foreign-challenge page; Legion rewards panel, respectively |
| `legion-shop-purchases` | `gun_blueprint`, `base_powder`, `enhancer` | Legion shop list scrolled to the selected item |
| `legion-journey-gifts` | `gift_claim`, `expedition` | Legion page; Journey gift page, respectively |
| `base-training-hall-shop` | `base_powder`, `gun_blueprint`, `base_materials` | Play shop at the selected item; the skill manual follows `base_materials` |

The CLI help and resume plan show the required entry page for each selected ID.
The daily IDs are `patrol.claim`, `patrol.quick_patrol`, `patrol.ad_patrol`,
`mechanical.shock`, `armed.descent`, `mimic.card_library`, `pass.daily`, `calendar`, `welfare`,
`mail`, `legion.daily_cut`, `legion.foreign_rewards`,
`legion.shop_purchases`, `legion.journey_gifts`, `journey.resources`,
`journey.purifier`, `base.cafeteria`, `base.global_rescue`,
`base.global_expedition`, `base.deep_abyss`, `base.terminal_crisis`, `base.battlefield_contest`,
`base.element_trial`, `base.play_shop`, `shop.resource_gold`, and
`shop.special_pack_gold`. For example, local selectors include
`legion-daily-rewards --from-task shop` and
`base-training-hall --from-task element_trial`. A repeated task starts at its
first iteration with the configured count; it cannot resume midway through a
batch. The play-shop random skill manual is purchased after base materials and
shares that suffix; it has no independent task ID.

On macOS, live input targets one uniquely identified, open, non-minimized game
window by process and window ID. The game can be on another Space; the script
does not activate it or move the global pointer. Missing or ambiguous targets,
or a missing native capability, stop the task without a foreground-input
fallback. `--fit` uses Accessibility window position/size controls, then
rediscovers and binds the target. The event helper uses the private
`CGEventSetWindowLocation` SPI; macOS changes can remove or alter it, in which
case the runtime capability check fails closed.

`journey-purifier-recruit` is the standalone free-only purifier task. It clicks
the current all-evolver 招募 button once without dragging or individually
claiming recruiter buttons. It is also included in the Journey phase of
`daily-rewards`, after the gold and wood resource claims.

`base-training-hall` runs the base route in order: cafeteria claim, Global
Rescue free reward, Global Expedition free reward, Deep Abyss challenge/fail
plus two sweeps, Terminal Crisis free sweep, then the existing Battlefield
Contest and Element Trial tasks. It returns to the base page when complete.
`base-training-hall-deep-abyss` runs only the Deep Abyss subtask; start it from
the training-hall list page. It returns to the training hall when complete.
`base-training-hall-global-rescue` claims the visible free reward and returns
to the training-hall list. `base-training-hall-global-expedition` does the
same for the Global Expedition free reward. `base-training-hall-terminal-crisis`,
`base-training-hall-battlefield-contest`, and
`base-training-hall-element-trial` run those routes independently. Each starts
from the open training-hall list and returns there. Battlefield Contest accepts
`--battle-times` (default `5`). These commands reuse the composite route's
actions; Terminal Crisis, Battlefield Contest, and Element Trial scroll to the
bottom when needed. They do not replenish attempts or add purchase/ad actions.
`base-training-hall-shop` starts from the already-open training hall and buys
base powder, gun blueprint, base materials, then the random skill manual from
the Legion tab. Every item uses the existing maximum-quantity purchase flow.

## Coordinate mapping

Computer Use coordinates are window-local coordinates from the game screenshot.
The `Action` registry uses the same canonical `508x949` window-local space.
The native helper scales that point to the bound game's window-local size; it
does not add the screen origin or move the global pointer:

```text
window_x = round(action.x * bounds.width / 508)
window_y = round(action.y * bounds.height / 949)
```

With a `508x949` target window, Computer Use `(358,513)` remains
`Action(358,513)` and is delivered at window-local `(358,513)`. Do not add a
title-bar offset or screen origin to the action coordinate; inspect the
conversion with `dry-run`.

### 任务组合规则

模块总任务优先调用已有子任务，不复制子任务的点击、领奖和等待循环。
军团每日任务按“每日一刀 → 异域挑战领奖 → 商店 → 征途赠礼”组合；
异域挑战领奖复用 `command_legion_sweep_batch`，首页广告巡逻复用
`command_patrol_ads_batch`。组合调用传入已校准窗口，清空子任务的续跑参数，
保留共享阶段进度，子任务失败向上抛出。

完整巡逻保留独立的普通和广告循环，因为其奖励关闭等待和广告返回游戏检查
与独立批次不同；不得为复用而省略这些检查或改变等待时间。

### 霍尔的藏书馆

`journey-library`：进入征途藏书馆 → 左上角任务 → 免费一键领取 → 关闭奖励 → 右上角关闭任务 → 左下角返回征途。已接入 `journey-daily-rewards` 末尾，支持 `--from-task library` 和 `--dry-run`。

### 角色

`character-synthesize`：底部角色页签 → 一键合成 → 合成 → 使用通用取消操作关闭当前弹窗。它是每日计划最后一个任务；合成可能消耗符合条件的背包物品，支持 `--dry-run` 预览步骤。

`auction-king` 在巡逻之后执行：一键领取竞拍任务奖励，然后打开商城首行天庭御符的购买框，复用最大数量、金币确认及弹窗关闭流程，最后返回首页。`--auction-entry-position` 可配置左侧位置；1–8 可选，第 5–8 位按首页共有 8 个入口时的底部位置定位。执行前须确认商品、金币价格和可购买状态。
