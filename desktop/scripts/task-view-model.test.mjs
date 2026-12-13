import assert from "node:assert/strict";
import test from "node:test";
import {
  commandWaitGroups,
  clearCardSeaConfirmation,
  DAILY_CATEGORY_NAMES,
  dailyCategoryId,
  buildDailyPhaseArgs,
  groupCommandsByCategory,
  visibleCommands,
  groupTasksByPhase,
  groupTasksByRoute,
  getCommandArgumentValue,
  migrateSharedCommandArgs,
  setCommandArgumentValue,
  shouldExpandPermissionNotice,
  shouldRenderPermissionNotice,
} from "../src/task-view-model.js";

test("saved entry position is reused by daily phase", () => {
  const command = { id: "armed-descent", args: [{ name: "armed_entry_position", flag: "--armed-entry-position", shared_key: "armed.entry_position", default: 1 }] };
  const config = setCommandArgumentValue({ command_args: {} }, command, "armed_entry_position", "4");
  const restored = JSON.parse(JSON.stringify(config));
  assert.equal(getCommandArgumentValue(restored, command, command.args[0]), "4");
  assert.deepEqual(buildDailyPhaseArgs([{ phase: "armed_descent" }], [command], restored), { armed_descent: ["--armed-entry-position", "4"] });
});

test("daily pass only forwards an explicitly saved card sea state", () => {
  const command = { id: "battle-pass-daily", args: [{ name: "card_sea_claim_state", flag: "--card-sea-claim-state", shared_key: "battle_pass.card_sea_claim_state", default: "available" }] };
  const tasks = [{ phase: "battle_pass" }];
  assert.deepEqual(buildDailyPhaseArgs(tasks, [command], { command_args: {} }), { battle_pass: [] });
  const config = setCommandArgumentValue({ command_args: {} }, command, "card_sea_claim_state", "claimed");
  assert.deepEqual(buildDailyPhaseArgs(tasks, [command], config), { battle_pass: ["--card-sea-claim-state", "claimed"] });
});

test("consecutive tasks sharing a phase id render as one Chinese-labeled group", () => {
  const tasks = [
    { id: "patrol-claim", phase: "patrol" },
    { id: "patrol-quick", phase: "patrol" },
    { id: "calendar-claim", phase: "calendar" },
  ];

  assert.deepEqual(groupTasksByPhase(tasks), [
    { phaseId: "patrol", phase: "巡逻收益", tasks: tasks.slice(0, 2) },
    { phaseId: "home_rewards", phase: "首页奖励", tasks: tasks.slice(2) },
  ]);
});

test("route hierarchy preserves the supplied business task order across tabs", () => {
  const tasks = [
    { id: "patrol.claim", tab: "首页", module: "巡逻" },
    { id: "legion.daily_cut", tab: "军团", module: "军团日常" },
    { id: "patrol.ad_patrol", tab: "首页", module: "巡逻" },
    { id: "base.global_rescue", tab: "基地", module: "历练大厅" },
  ];

  const groups = groupTasksByRoute(tasks);
  assert.deepEqual(groups.map((tab) => tab.tab), ["首页", "军团", "首页", "基地"]);
  assert.deepEqual(groups.flatMap((tab) => tab.modules.flatMap((module) => module.tasks.map((task) => task.id))), tasks.map((task) => task.id));
  assert.equal(groups.at(-1).modules[0].module, "历练大厅");
});

test("command categories retain the first appearance order of the command catalog", () => {
  const groups = groupCommandsByCategory([
    { id: "daily-rewards", category: "daily" },
    { id: "patrol-full", category: "patrol" },
    { id: "mechanical-shock", category: "rewards" },
    { id: "calendar", category: "rewards" },
  ]);
  assert.deepEqual(groups.map((group) => group.categoryId), ["daily", "patrol", "rewards"]);
  assert.deepEqual(groups.at(-1).commands.map((command) => command.id), ["mechanical-shock", "calendar"]);
});

test("shared command arguments migrate without replacing explicit values and preserve zero and false", () => {
  const commands = [
    { id: "daily-rewards", args: [
      { name: "armed_task_claims", shared_key: "armed.task_claims", flag: "--armed-task-claims", type: "integer" },
      { name: "fit", shared_key: "window.fit", flag: "--fit", false_flag: "--no-fit", type: "boolean" },
    ] },
    { id: "armed-descent", args: [
      { name: "task_claims", shared_key: "armed.task_claims", flag: "--task-claims", type: "integer", default: 3 },
      { name: "backend", shared_key: "input.backend", flag: "--backend", type: "choice", default: "auto" },
    ] },
  ];
  const oldConfig = { last_command: "daily-rewards", command_args: {
    "daily-rewards": { armed_task_claims: "0", fit: false },
    "armed-descent": { task_claims: "2", backend: "quartz" },
  } };

  const migrated = migrateSharedCommandArgs(oldConfig, commands);
  assert.deepEqual(migrated.command_args.$shared, {
    "armed.task_claims": "0",
    "window.fit": false,
    "input.backend": "background",
  });
  assert.deepEqual(migrated.command_args["daily-rewards"], {});
  assert.deepEqual(migrated.command_args["armed-descent"], {});
  assert.deepEqual(migrateSharedCommandArgs({ command_args: { $shared: { "armed.task_claims": "1" }, "daily-rewards": { armed_task_claims: "0" } } }, commands).command_args.$shared, { "armed.task_claims": "1" });
});

test("saved legacy input backends migrate to the only supported background mode", () => {
  const commands = [{ id: "patrol-full-from-home", args: [
    { name: "backend", shared_key: "input.backend", type: "choice", default: "background" },
  ] }];
  for (const backend of ["auto", "cgclick", "quartz", "cliclick", "system-events"]) {
    const migrated = migrateSharedCommandArgs({ command_args: {
      "patrol-full-from-home": { backend },
    } }, commands);
    assert.equal(migrated.command_args.$shared["input.backend"], "background", backend);
    assert.deepEqual(migrated.command_args["patrol-full-from-home"], {}, backend);
  }
});

test("editing one command stores a single shared value used by daily task arguments", () => {
  const commands = [
    { id: "armed-descent", args: [
      { name: "skip_animation_state", shared_key: "armed.skip_animation_state", choices: ["checked", "unchecked"], default: "checked", flag: "--skip-animation-state" },
      { name: "task_claims", shared_key: "armed.task_claims", type: "integer", default: 3, flag: "--task-claims" },
      { name: "backend", shared_key: "input.backend", choices: ["background"], default: "background", flag: "--backend" },
    ] },
  ];
  const config = setCommandArgumentValue({ command_args: {} }, commands[0], "task_claims", "0");
  config.command_args.$shared["armed.skip_animation_state"] = "checked";
  config.command_args.$shared["input.backend"] = "background";

  assert.deepEqual(buildDailyPhaseArgs([{ id: "armed.descent", phase: "armed_descent" }], commands, config), {
    armed_descent: ["--skip-animation-state", "checked", "--task-claims", "0", "--backend", "background"],
  });
});

test("empty saved command values fall back to defaults while zero, false, and empty start values remain explicit", () => {
  const command = { id: "patrol-quick-batch", args: [
    { name: "times", shared_key: "patrol.quick_times", default: 3 },
    { name: "reward_wait", default: 0.5 },
    { name: "fit", default: true },
    { name: "from_task" },
    { name: "from_step" },
  ] };
  const config = { command_args: { $shared: { "patrol.quick_times": "" }, "patrol-quick-batch": {
    reward_wait: null, fit: false, from_task: "", from_step: null,
  } } };

  assert.equal(getCommandArgumentValue(config, command, command.args[0]), 3);
  assert.equal(getCommandArgumentValue(config, command, command.args[1]), 0.5);
  assert.equal(getCommandArgumentValue(config, command, command.args[2]), false);
  assert.equal(getCommandArgumentValue(config, command, command.args[3]), "");
  assert.equal(getCommandArgumentValue(config, command, command.args[4]), null);
});

test("permission notice depends on accessibility and keeps read errors visible", () => {
  assert.equal(shouldRenderPermissionNotice({ platform: "macos", accessibility: "granted", automation: "granted" }), false);
  assert.equal(shouldRenderPermissionNotice({ platform: "macos", accessibility: "granted", automation: "denied" }), false);
  assert.equal(shouldRenderPermissionNotice({ platform: "macos", accessibility: "granted", automation: "granted", error: "read failed" }), true);
  assert.equal(shouldRenderPermissionNotice({ platform: "macos", accessibility: "unavailable", automation: "timed_out" }), true);
});

test("permission notice collapses whenever accessibility is granted without a read error", () => {
  assert.equal(shouldExpandPermissionNotice({ platform: "macos", accessibility: "granted", automation: "not_checked" }), false);
  assert.equal(shouldExpandPermissionNotice({ platform: "macos", accessibility: "granted", automation: "granted" }), false);
  for (const automation of ["denied", "needs_authorization", "timed_out", "unavailable"]) {
    assert.equal(shouldExpandPermissionNotice({ platform: "macos", accessibility: "granted", automation }), false);
  }
  assert.equal(shouldExpandPermissionNotice({ platform: "macos", accessibility: "granted", automation: "not_checked" }, "read failed"), true);
  assert.equal(shouldExpandPermissionNotice({ platform: "macos", accessibility: "denied", automation: "not_checked" }), true);
});

test("command selection hides the internal patrol batch and retains the home entry", () => {
  assert.deepEqual(visibleCommands([{id: "patrol-ads-batch"}, {id: "patrol-ads-from-home"}]).map(c => c.id), ["patrol-ads-from-home"]);
});

test("首页左侧菜单合并显示，保留任务顺序与业务阶段", () => {
  const phases = ["lucky_star", "auction_king", "mechanical_shock", "armed_descent", "mimic_card_library"];
  const tasks = phases.map((phase) => ({ id: phase, phase, tab: "首页", module: phase }));
  assert.deepEqual(tasks.map(dailyCategoryId), phases.map(() => "home_left"));
  assert.equal(DAILY_CATEGORY_NAMES.home_left, "首页左侧菜单");
  assert.equal(groupTasksByPhase(tasks).length, 1);
  const modules = groupTasksByRoute(tasks)[0].modules;
  assert.equal(modules.length, 1);
  assert.equal(modules[0].module, "首页左侧菜单");
  assert.deepEqual(modules[0].tasks.map((task) => task.phase), phases);
  for (const phase of ["patrol", "legion"]) assert.equal(dailyCategoryId({ phase }), phase);
});

test("首页四项奖励合并为一组并保留业务阶段", () => {
  const phases = ["battle_pass", "calendar", "welfare", "mail"];
  const tasks = phases.map((phase) => ({ id: phase, phase, tab: "首页", module: phase }));
  assert.deepEqual(tasks.map(dailyCategoryId), phases.map(() => "home_rewards"));
  assert.equal(DAILY_CATEGORY_NAMES.home_rewards, "首页奖励");
  assert.equal(groupTasksByPhase(tasks).length, 1);
  const modules = groupTasksByRoute(tasks)[0].modules;
  assert.equal(modules.length, 1);
  assert.equal(modules[0].module, "首页奖励");
  assert.deepEqual(modules[0].tasks.map((task) => task.phase), phases);
});

test("业务等待随单条命令过滤，首页命令只显示相关项", () => {
  const waits = {
    home: { calendar_top: 0.3, mail_entry: 0.3, mail_claim_all: 0.5 },
    journey: { journey_tab: 3.5 },
    armed: { entry: 0.5, task_refresh: 0.5, ad_close: 2 },
  };
  const home = { calendar_top: 0.3, mail_entry: 0.3 };
  const armed = { entry: 0.5 };
  assert.deepEqual(commandWaitGroups("calendar-claim", waits), [["home", { calendar_top: 0.3 }]]);
  assert.deepEqual(commandWaitGroups("mail-claim", waits), [["home", { mail_entry: 0.3 }]]);
  assert.deepEqual(commandWaitGroups("journey-library", waits), [["journey", waits.journey]]);
  assert.deepEqual(commandWaitGroups("armed-descent", waits), [["armed", armed]]);
  assert.deepEqual(commandWaitGroups("lucky-star", waits), []);
  assert.deepEqual(commandWaitGroups("daily-rewards", waits), [["home", home], ["journey", waits.journey], ["armed", armed]]);
});

test("card sea confirmation is consumed without changing other saved settings", () => {
  const config = { command_args: { $shared: { "battle_pass.card_sea_claim_state": "available", "battle_pass.free_claim_state": "claimed" } } };
  clearCardSeaConfirmation(config);
  assert.deepEqual(config.command_args.$shared, { "battle_pass.free_claim_state": "claimed" });
});

test("daily pass only forwards an explicitly selected card sea state", () => {
  const command = { id: "battle-pass-daily", args: [{ name: "card_sea_claim_state", flag: "--card-sea-claim-state", shared_key: "battle_pass.card_sea_claim_state", default: "available" }] };
  assert.deepEqual(buildDailyPhaseArgs([{ phase: "battle_pass" }], [command], { command_args: {} }), { battle_pass: [] });
  const config = setCommandArgumentValue({ command_args: {} }, command, "card_sea_claim_state", "claimed");
  assert.deepEqual(buildDailyPhaseArgs([{ phase: "battle_pass" }], [command], config), { battle_pass: ["--card-sea-claim-state", "claimed"] });
});
