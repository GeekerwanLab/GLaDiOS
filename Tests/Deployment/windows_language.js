// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Exercise the actual offline page script without a browser, network or signing tools.
"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const html = fs.readFileSync(path.join(__dirname, "../../Tools/Deploy/gladios-deploy/Windows.html"), "utf8");
const script = html.split("<script>")[1].split("</script>")[0];
const store = new Map();

function openPage(languages, blocked = false, release = null) {
  const nodes = new Map();
  const listeners = {};
  for (const [, id] of html.matchAll(/\bid="([^"]+)"/g)) {
    nodes.set(id, {
      value: "", classList: {toggle() {}},
      setAttribute(key, value) { this[key] = value; },
      removeAttribute(key) { delete this[key]; },
    });
  }
  const el = id => nodes.get(id);
  const context = vm.createContext({
    navigator: {languages},
    document: {documentElement: {}, getElementById: el, querySelectorAll: () => []},
    window: {addEventListener(key, handler) { listeners[key] = handler; }},
    localStorage: blocked ? undefined : {
      getItem: key => store.get(key),
      setItem: (key, value) => store.set(key, value),
      removeItem: key => store.delete(key),
    },
  });
  const run = source => vm.runInContext(source, context);
  run(script.replace("const release = null;", "const release = " + JSON.stringify(release) + ";"));
  const choose = value => el("langToggle").onchange({target: {value}});
  const system = language => {
    context.navigator.languages = [language];
    listeners.languagechange();
  };
  return {run, el, choose, system};
}

async function check() {
  const {run, el, choose, system} = openPage(["zh-Hant-TW", "en"]);
  assert.equal(run("document.documentElement.lang"), "zh-CN");
  assert.equal(el("langToggle").value, "system");
  assert.equal(el("steps")["aria-label"], "安装步骤");
  const {en, zh} = run("I18N");
  assert.deepEqual(Object.keys(en).sort(), Object.keys(zh).sort());
  for (const [, key] of html.matchAll(/data-i18n(?:-html)?="([^"]+)"/g)) {
    assert.ok(en[key] && zh[key], key);
  }
  await el("next").onclick();
  assert.equal(el("status").textContent, zh.errSelect);
  system("ja-JP");
  assert.equal(el("status").textContent, en.errSelect);
  assert.equal(el("langToggle")["aria-label"], "Language");
  run('pick({name: "测试.ipa", size: 1048576}); message("busyVerify", true)');
  el("sha").value = "a".repeat(64);
  choose("zh");
  assert.equal(el("filename").textContent, "测试.ipa");
  assert.equal(el("sha").value, "a".repeat(64));
  assert.equal(el("status").textContent, zh.busyVerify);
  assert.equal(el("next").disabled, true);
  assert.equal(openPage(["en-US"]).run("lang"), "zh");
  system("fr-FR");
  assert.equal(run("lang"), "zh");
  choose("en");
  assert.equal(openPage(["zh-CN"]).run("lang"), "en");
  choose("system");
  assert.equal(store.size, 0);
  assert.equal(openPage(["ja", "zh-CN"]).run("lang"), "en");
  const pinned = {version: "v4.2.1-rc.2", build: "1023-local-dev", sha256: "b".repeat(64)};
  const guide = openPage(["en"], false, pinned);
  assert.equal(guide.el("intro").textContent, en.introPinned(pinned.version));
  guide.choose("zh");
  assert.equal(guide.el("intro").textContent, zh.introPinned(pinned.version));
  assert.equal(guide.el("sha").value, pinned.sha256);
  const legacy = openPage(["en"], false, {...pinned, version: undefined});
  assert.equal(legacy.el("intro").textContent, zh.introPinnedLegacy);
  legacy.choose("system");
  assert.equal(legacy.el("intro").textContent, en.introPinnedLegacy);
  assert.equal(legacy.el("sha").value, pinned.sha256);
  const privatePage = openPage(["zh_CN"], true);
  assert.equal(privatePage.run("lang"), "zh");
  privatePage.choose("en");
  assert.equal(privatePage.run("lang"), "en");
  privatePage.choose("system");
  assert.equal(privatePage.run("lang"), "zh");
}
check().catch(error => { console.error(error); process.exitCode = 1; });
