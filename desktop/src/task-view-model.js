export const PHASE_NAMES = {
  patrol: "巡逻收益",
  lucky_star: "无敌幸运星",
  auction_king: "竞拍之王",
  mechanical_shock: "机械震荡",
  armed_descent: "武装降临",
  mimic_card_library: "拟态牌库",
  battle_pass: "通行证",
  calendar: "日历礼包",
  welfare: "福利奖励",
  mail: "邮件奖励",
  home_elite: "精英战斗",
  legion: "军团事务",
  journey: "征途任务",
  base: "基地挑战",
  shop: "商城采购",
  character: "角色",
};

export const PHASE_ORDER = Object.keys(PHASE_NAMES);

// 左侧活动共用展示类目，保留业务阶段用于执行与参数读取。
const HOME_LEFT_PHASES = new Set(["lucky_star", "auction_king", "mechanical_shock", "armed_descent", "mimic_card_library"]);
const HOME_REWARD_PHASES = new Set(["battle_pass", "calendar", "welfare", "mail"]);
export const DAILY_CATEGORY_NAMES = Object.fromEntries(PHASE_ORDER.map((phase) => {
  const id = dailyCategoryId({ phase });
  return [id, id === "home_left" ? "首页左侧菜单" : id === "home_rewards" ? "首页奖励" : PHASE_NAMES[phase]];
}));

export function dailyCategoryId(task) {
  if (HOME_LEFT_PHASES.has(task.phase)) return "home_left";
  return HOME_REWARD_PHASES.has(task.phase) ? "home_rewards" : task.phase;
}

export const DAILY_PHASE_COMMANDS = {
  patrol: "patrol-full-from-home",
  lucky_star: "lucky-star",
  auction_king: "auction-king",
  mechanical_shock: "mechanical-shock",
  battle_pass: "battle-pass-daily",
  armed_descent: "armed-descent",
  mimic_card_library: "mimic-card-library",
  calendar: "calendar-claim",
  welfare: "welfare-claim",
  mail: "mail-claim",
  home_elite: "home-elite",
  legion: "legion-daily-rewards",
  journey: "journey-daily-rewards",
  base: "base-training-hall",
  shop: "shop-training-hall",
  character: "character-synthesize",
};

export const COMMAND_CATEGORY_NAMES = {
  character: "角色",
  daily: "每日综合",
  patrol: "巡逻",
  rewards: "奖励领取",
  legion: "军团",
  journey: "征途",
  base: "基地挑战",
  shop: "商城采购",
  character: "角色",
  other: "其他命令",
};

export function groupTasksByPhase(source) {
  const groups = [];
  for (const task of source) {
    let group = groups.at(-1);
    if (!group || group.phaseId !== dailyCategoryId(task)) {
      group = {
        phaseId: dailyCategoryId(task),
        phase: DAILY_CATEGORY_NAMES[dailyCategoryId(task)] || task.phase || "日常",
        tasks: [],
      };
      groups.push(group);
    }
    group.tasks.push(task);
  }
  return groups;
}

export function groupTasksByRoute(source) {
  const tabs = [];
  for (const task of source) {
    let tab = tabs.at(-1);
    if (!tab || tab.tab !== task.tab) {
      tab = { tabId: task.tab, tab: task.tab || "游戏", modules: [] };
      tabs.push(tab);
    }
    const moduleName = ["home_left", "home_rewards"].includes(dailyCategoryId(task)) ? DAILY_CATEGORY_NAMES[dailyCategoryId(task)] : task.module;
    let module = tab.modules.at(-1);
    if (!module || module.module !== moduleName) {
      module = { module: moduleName || task.phase || "日常", tasks: [] };
      tab.modules.push(module);
    }
    module.tasks.push(task);
  }
  return tabs;
}

export function migrateSharedCommandArgs(config, commands) {
  const migrated = { ...config, command_args: Object.fromEntries(Object.entries(config.command_args ?? {}).map(([id, values]) => [id, { ...values }])) };
  const shared = { ...(migrated.command_args.$shared ?? {}) };
  const candidates = new Map();
  for (const command of commands) {
    const values = migrated.command_args[command.id] ?? {};
    for (const arg of command.args ?? []) {
      if (!arg.shared_key || !Object.hasOwn(values, arg.name)) continue;
      if (!candidates.has(arg.shared_key)) candidates.set(arg.shared_key, []);
      candidates.get(arg.shared_key).push({ commandId: command.id, value: values[arg.name] });
    }
  }
  for (const [key, values] of candidates) {
    if (!Object.hasOwn(shared, key)) {
      const preferred = values.find((entry) => entry.commandId === config.last_command);
      shared[key] = preferred ? preferred.value : values[0].value;
    }
  }
  if (Object.hasOwn(shared, "input.backend") && ["auto", "cgclick", "quartz", "cliclick", "system-events"].includes(shared["input.backend"])) {
    shared["input.backend"] = "background";
  }
  for (const command of commands) {
    const values = migrated.command_args[command.id];
    if (!values) continue;
    for (const arg of command.args ?? []) if (arg.shared_key) delete values[arg.name];
  }
  migrated.command_args.$shared = shared;
  return migrated;
}

function argumentValue(config, command, arg) {
  const shared = config.command_args?.$shared ?? {};
  const commandValues = config.command_args?.[command.id] ?? {};
  const hasSavedValue = arg.shared_key && Object.hasOwn(shared, arg.shared_key)
    ? true
    : Object.hasOwn(commandValues, arg.name);
  if (!hasSavedValue) return arg.default;
  const savedValue = arg.shared_key && Object.hasOwn(shared, arg.shared_key)
    ? shared[arg.shared_key]
    : commandValues[arg.name];
  const isStartArgument = arg.name === "from_task" || arg.name === "from_step";
  if (!isStartArgument && Object.hasOwn(arg, "default") && (savedValue === null || savedValue === undefined || savedValue === "")) {
    return arg.default;
  }
  return savedValue;
}

// 页面确认仅用于本次运行，不沿用上次牌海领取状态。
export function clearCardSeaConfirmation(config) {
  delete config.command_args?.$shared?.["battle_pass.card_sea_claim_state"];
}
export function getCommandArgumentValue(config, command, arg) {
  return argumentValue(config, command, arg);
}

function commandArgumentTokens(command, config, excluded = new Set()) {
  const tokens = [];
  for (const arg of command.args ?? []) {
    if (excluded.has(arg.name)) continue;
    const value = argumentValue(config, command, arg);
    if (value === undefined || value === null || value === "") continue;
    const boolean = ["bool", "boolean", "flag"].includes(arg.type);
    if (boolean) {
      const enabled = value === true || value === "true" || value === 1;
      if (enabled) tokens.push(arg.flag ?? arg.name);
      else if (arg.false_flag || arg.negative_flag) tokens.push(arg.false_flag || arg.negative_flag);
    } else if (arg.flag) tokens.push(arg.flag, String(value));
    else tokens.push(String(value));
  }
  return tokens;
}

export function setCommandArgumentValue(config, command, argumentName, value) {
  const next = { ...config, command_args: { ...(config.command_args ?? {}) } };
  if (command.args?.find((arg) => arg.name === argumentName)?.shared_key) {
    const key = command.args.find((arg) => arg.name === argumentName).shared_key;
    next.command_args.$shared = { ...(next.command_args.$shared ?? {}), [key]: value };
  } else {
    next.command_args[command.id] = { ...(next.command_args[command.id] ?? {}), [argumentName]: value };
  }
  return next;
}

export function buildDailyPhaseArgs(dailyTasks, commands, config) {
  const commandById = new Map(commands.map((command) => [command.id, command]));
  const phases = [...new Set(dailyTasks.map((task) => task.phase))];
  return Object.fromEntries(phases.map((phase) => {
    const command = commandById.get(DAILY_PHASE_COMMANDS[phase]);
    const excluded = new Set(["from_task"]);
    // 每日任务复用单条命令的保存值和默认值；牌海确认未显式选择时不转发。
    if (phase === "battle_pass" && !Object.hasOwn(config.command_args?.$shared ?? {}, "battle_pass.card_sea_claim_state")) excluded.add("card_sea_claim_state");
    return [phase, command ? commandArgumentTokens(command, config, excluded) : []];
  }));
}

export function shouldRenderPermissionNotice(permissions, error = null) {
  error = error ?? permissions?.error ?? null;
  if (permissions?.platform !== "macos" && !error) return false;
  return !(permissions?.accessibility === "granted" && !error);
}

export function shouldExpandPermissionNotice(permissions, error = null) {
  error = error ?? permissions?.error ?? null;
  return !(permissions?.accessibility === "granted" && !error);
}

export function visibleCommands(source) {
  return source.filter((command) => command.id !== "patrol-ads-batch");
}

export function groupCommandsByCategory(source) {
  const groups = new Map();
  for (const command of source) {
    const categoryId = COMMAND_CATEGORY_NAMES[command.category] ? command.category : "other";
    let group = groups.get(categoryId);
    if (!group) {
      group = { categoryId, category: COMMAND_CATEGORY_NAMES[categoryId], commands: [] };
      groups.set(categoryId, group);
    }
    group.commands.push(command);
  }
  return [...groups.values()];
}

// 旧配置仍可读取，领奖关闭的固定时序不在业务等待设置中展示。
const REPLACED_REWARD_WAITS = new Set([
  "ad_close", "claim_refresh", "legion_sweep_confirm", "mail_claim_all",
  "patrol_ad_close", "patrol_claim", "play_shop_skill_manual", "quick_patrol_reward",
  "task_refresh", "welfare_entry",
]);

// 单条命令仅展示所属任务的等待组；综合每日命令包含全部组。
export function commandWaitGroups(commandId, waits) {
  const groupsWithActiveWaits = Object.fromEntries(Object.entries(waits).map(([group, values]) => [
    group, Object.fromEntries(Object.entries(values).filter(([name]) => !REPLACED_REWARD_WAITS.has(name))),
  ]));
  if (commandId === "daily-rewards") return Object.entries(groupsWithActiveWaits);
  const exact = {
    "armed-descent": ["armed"], "mimic-card-library": ["mimic"],
    "mechanical-shock": ["mechanical_shock"], "battle-pass-daily": ["battle_pass"],
    "calendar-claim": ["home"], "mail-claim": ["home"], "welfare-claim": ["home"],
    "legion-journey-gifts": ["legion_journey_gifts"],
    "legion-daily-rewards": ["legion", "legion_journey_gifts"],
  };
  const groups = exact[commandId] ?? (commandId.startsWith("patrol-") ? ["patrol"] : commandId.startsWith("journey-") || commandId === "character-synthesize" ? ["journey"] : commandId.startsWith("base-") ? ["base"] : commandId.startsWith("legion-") ? ["legion"] : []);
  const homeKeys = { "calendar-claim": ["calendar_top"], "mail-claim": ["right_menu", "mail_entry", "mail_close"], "welfare-claim": ["right_menu", "welfare_menu_drag", "welfare_reward_popup_dismiss"] };
  return groups.filter((group) => groupsWithActiveWaits[group]).map((group) => {
    const values = groupsWithActiveWaits[group];
    const keys = homeKeys[commandId];
    return [group, keys ? Object.fromEntries(Object.entries(values).filter(([name]) => keys.includes(name))) : values];
  });
}
