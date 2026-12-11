import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import vm from "node:vm";

// 使用真实 render，模拟 innerHTML 替换会销毁滚动容器的浏览器行为。
test("任务勾选、取消及批量更新后的重绘保持列表滚动位置", () => {
  let list = { scrollTop: 218 };
  const app = {
    set innerHTML(value) { list = value.includes('class="tasks-scroll"') ? { scrollTop: 0 } : null; },
  };
  const source = readFileSync(new URL("../src/main.js", import.meta.url), "utf8")
    .replace(/^import .*;\n/gm, "")
    .replace(/await init\(\);\s*$/, "");
  const context = vm.createContext({
    document: {
      getElementById: () => app,
      querySelector: () => list,
      addEventListener() {},
    },
    window: { addEventListener() {} },
    navigator: { platform: "MacIntel" },
  });
  vm.runInContext(source, context);
  vm.runInContext(`
    state.catalog = {};
    renderDaily = () => '<div class="tasks-scroll"></div>';
    renderCommand = () => '';
    for (const name of ['configNotice', 'interruptionNotice', 'renderPermissions', 'renderLogs', 'statusTone', 'statusLabel']) {
      eval(name + ' = () => ""');
    }
  `, context);
  for (const offset of [218, 509, 0]) {
    list.scrollTop = offset;
    vm.runInContext("render()", context);
    assert.equal(list.scrollTop, offset);
  }
  vm.runInContext("state.selectedView = 'command'; render(); state.selectedView = 'daily'; render()", context);
  assert.equal(list.scrollTop, 0);
});
