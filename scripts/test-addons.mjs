// Use the browser's actual component prelude and dispatch protocol, including replayed actions.
import assert from "node:assert/strict";
import fs from "node:fs";
import { execFileSync } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";
process.chdir(fileURLToPath(new URL("..", import.meta.url)));

let reply;
const context = vm.createContext({ onmessage: null, postMessage(value) { reply = value; } });
vm.runInContext(fs.readFileSync("Browser/Resources/PanelDefaults/sandbox-prelude.js", "utf8"), context);
const worker = (name, mode, payload = {}) => {
  const source = fs.readFileSync("Addons/" + name + ".js", "utf8");
  reply = null;
  context.onmessage({ data: { seq: 1, source, mode, ...structuredClone(payload) } });
  assert.ok(reply && !reply.error, name + " " + mode + " " + reply?.error);
  return JSON.parse(reply.value);
};
const render = (name, state, input, props, local) => worker(name, "render", { state, input, props, local });
const run = (name, path, state, event, extra) => worker(name, "action", { state, path, event, ...extra });
const commands = (actions) => actions.map(a => a.target);
const tab = { id: "a", host: "example.org", title: "Example", url: "https://example.org/a", focused: true, isAudible: true };
const site = { ...tab, id: "b" };
const state = {
  pages: { all: [tab], focused: "a", visible: ["a"], channels: {}, metadata: {} }, bookmarks: [site], history: { visits: [site, { ...site, id: "c" }] },
  address: { editing: true, mode: "new", pageId: "a" },
};
const navigate = { ...state, address: { ...state.address, mode: "navigate" } };
const input = { query: "ex" };
for (const [name, prop] of [["TabMatches", "tabs"], ["BookmarkMatches", "bookmarks"], ["HistoryMatches", "history"]]) {
  const { items } = render(name, state, input);
  const item = items.find(i => i.address === tab.url);
  assert.ok(item && item.keys.includes("tab"));
  assert.equal(items.filter(i => i.address === tab.url).length, 1);
  assert.equal(render(name, state, input, { [prop]: false }).items.length, 0);
  assert.equal(render(name, state, { query: "no match" }).items.length, 0);
  assert.deepEqual(run(name, "highlight", state, item), [{ kind: "command", target: "previewAddress", arg: "example.org/a" }]);
  assert.deepEqual(run(name, "highlight", state, null), [{ kind: "command", target: "previewAddress" }]);
  assert.deepEqual(run(name, "key", state, "tab", { input, keyItem: item }),
    [{ kind: "command", target: "typeAddress", arg: item.completion }]);
  assert.deepEqual(commands(run(name, "select", state, item)), [name === "TabMatches" ? "focusPage" : tab.url, "endAddress"]);
  assert.deepEqual(run(name, "select", navigate, item), [{ kind: "navigate", target: tab.url }, { kind: "command", target: "endAddress" }]);
}
assert.equal(render("HistoryMatches", state, input).items.find(i => i.id.startsWith("site:")).message, "2 visits");
assert.equal(render("Suggestions", state, input).items[0].fallback, true);
assert.deepEqual(commands(run("Suggestions", "select", state, {}, { input })), ["submitAddress"]);
assert.deepEqual(commands(run("Suggestions", "on/pageChanged", navigate, {})), ["endAddress"]);
assert.deepEqual(run("Suggestions", "on/pageChanged", state, {}), []);
assert.deepEqual(run("Suggestions", "on/pageFocused", state, { pageId: "a" }), []);
assert.deepEqual(commands(run("Suggestions", "on/pageFocused", state, { pageId: "b" })), ["endAddress"]);
console.log("✓ suggestions, completion, preview, fallback, navigation and tab changes");

const row = render("PageTabs", state).items[0];
assert.equal(row.iconAction, "mute");
const checkActions = (name, row, expected) => {
  for (const [action, command] of Object.entries(expected)) {
    assert.deepEqual(commands(run(name, "select", state, { ...row, action })), [command], name + " " + action);
  }
};
checkActions("PageTabs", row, { "": "focusPage", mute: "mutePage", dismiss: "closePage", unpin: "pins.release",
  bookmark: "saveBookmark", copy: "copy", reopen: "reopenPage" });
assert.deepEqual(run("PageTabs", "drop", state, { text: row.drag, before: "b" })[0].arg, { id: "a", before: "b" });
assert.deepEqual(run("PageTabs", "drop", state, { text: row.drag, before: null })[0].arg, { id: "a" });
assert.deepEqual(run("SavedSites", "drop", state, { text: "tab:forged" }), []);
for (const bookmarks of [[], state.bookmarks]) {
  assert.deepEqual(run("SavedSites", "drop", { ...state, bookmarks }, { text: row.drag, before: null }),
    [{ kind: "command", target: "saveBookmark", arg: tab.id }]);
}
const sidebarBody = worker("SidebarShell", "describe").shell.root.find(n => n.id === "sidebar")
  .children.find(n => n.id === "sidebar-body");
assert.equal(sidebarBody.panel.layoutProvider, "SidebarShell");
function sidebarFrames(count, height = 600, children = sidebarBody.children) {
  const area = { id: sidebarBody.id, width: 236, height, children };
  const plan = render("SidebarShell", { bookmarks: Array(count).fill(site) }, { $containers: [area] }).arrangements[area.id];
  return Object.fromEntries(plan.map(frame => [frame.id, {
    top: Math.round(frame.y * height), height: Math.round(frame.height * height),
  }]));
}
for (const [count, height] of [[0, 48], [1, 48], [3, 48], [4, 106], [6, 106], [7, 164], [10, 222], [2, 48]]) {
  const frames = sidebarFrames(count);
  assert.deepEqual(frames.bookmarks, { top: 4, height });
  assert.deepEqual(frames.tabs, { top: height + 16, height: 600 - height - 16 });
}
assert.equal(sidebarFrames(200, 250).tabs.height, 34);
assert.deepEqual(sidebarFrames(0, 600, [{id: "tabs"}]).tabs, { top: 4, height: 596 });
assert.equal(sidebarFrames(200, 250, [{id: "bookmarks"}]).bookmarks.height, 246);
console.log("✓ tab drops, bookmark grid growth and shrinking, short windows and optional lists");
const bound = { ...state, pages: { ...state.pages, channels: { "pins@1": {a: site.id} }, metadata: {a: site.id} } };
assert.equal(render("PageTabs", bound).items.length, 0);
assert.equal(render("PageTabs", { ...bound, bookmarks: [] }).items.length, 1);
assert.equal(render("SavedSites", state).items[0].dim, true);
assert.equal(render("SavedSites", bound).items[0].active, true);
assert.deepEqual(commands(run("Bookmarks", "handles/saveBookmark", state, "a")), ["pageMetadata"]);
assert.deepEqual(commands(run("Bookmarks", "handles/openBookmark", bound, "b")), ["focusPage"]);
assert.deepEqual(run("Bookmarks", "handles/openBookmark", state, "b")[0].arg, {url:tab.url, background:false, metadata:site.id});
assert.equal(run("Bookmarks", "keys/cmd+d", bound)[0].arg.value, null);
const changed = { ...bound, bookmarks: [{...site, url: "https://new.test"}] };
assert.deepEqual(run("Bookmarks", "on/bookmarksChanged", changed), []);
assert.equal(render("SavedSites", changed).items[0].active, true);
assert.deepEqual(commands(run("Bookmarks", "handles/openBookmark", changed, site.id)), ["focusPage"]);
const fragment = { ...state, pages: { ...state.pages, all: [{...tab, url:"https://EXAMPLE.org/a/#about"}] } };
assert.deepEqual(run("Bookmarks", "keys/cmd+d", fragment)[0].arg, {id: tab.id, value: site.id});
const repin = run("Bookmarks", "keys/cmd+d", changed);
assert.deepEqual(commands(repin), ["saveBookmark", "pageMetadata"]);
assert.deepEqual(repin[0].arg, { url: tab.url, title: tab.title });
const pendingState = { ...state, pages: { ...state.pages, metadata: { a: repin[1].arg.value } } };
assert.deepEqual(run("Bookmarks", "on/bookmarksChanged", pendingState)[0].arg, { id: tab.id, value: site.id });
assert.deepEqual(run("Bookmarks", "on/bookmarksChanged", { ...bound, bookmarks: [] })[0].arg, { id: tab.id, value: null });
assert.deepEqual(commands(run("Tabs", "keys/cmd+1", state)), ["openBookmark"]);
assert.deepEqual(commands(run("Tabs", "keys/cmd+2", state)), ["focusPage"]);
assert.deepEqual(commands(run("Tabs", "keys/cmd+2", bound)), []);
assert.deepEqual(commands(run("Session", "handles/reopenPage", {session: {recent: []}})), []);
assert.equal(run("Session", "handles/reopenPage", {session: {recent: [{id:"closed"}]}})[0].arg, "closed");
checkActions("SavedSites", render("SavedSites", bound).items[0], { "": "openBookmark", edit: "editBookmark",
  copy: "copyBookmark", remove: "removeBookmark", dismiss: "closePage" });
const downloads = [{ id: "d", status: "finished" }, { id: "e", status: "downloading", progress: 0.5, canCancel: true },
  { id: "f", status: "failed", canRetry: true }];
const [done, pending, failed] = render("DownloadShelf", { downloads }).items;
assert.equal(pending.progress, 0.5);
assert.deepEqual([pending, failed].map(i => i.actions[0].id), ["cancel", "retry"]);
checkActions("DownloadShelf", done, { "": "openDownload", reveal: "revealDownload", path: "copyDownloadPath", source: "copyDownloadSource" });
checkActions("DownloadShelf", pending, { cancel: "cancelDownload" });
checkActions("DownloadShelf", failed, { retry: "retryDownload" });
assert.equal(run("DownloadShelf", "select", state, failed).length, 0);
assert.deepEqual(worker("LinkGestures", "describe").linkRules, { cmd: "background", "cmd+shift": "foreground" });
console.log("✓ tab and bookmark menus, close, mute, drag, download commands and link gestures");

const answer = query => render("Calculator", state, { query }).items[0];
for (const [query, result] of [["6*7", "42"], ["10+20÷(2+3)", "14"], ["-2*-5", "10"],
  ["12.5% × 400", "50"], ["0.1 + 0.2", "0.3"], ["1-1", "0"]]) {
  const item = answer(query);
  assert.equal(item.title, result);
  assert.deepEqual(commands(run("Calculator", "select", state, item)), ["copy", "endAddress"]);
  assert.equal(run("Calculator", "key", state, "tab", { keyItem: item })[0].arg, result);
}
for (const q of ["", "6", "6*", "2/0", "search+2", "1+1;alert(0)", "1+2)", "(12+3", "1 + ".repeat(60)]) {
  assert.equal(answer(q), undefined);
}
const convert = query => render("UnitMatches", state, { query }).items[0]?.title;
assert.equal(convert("10 ft to m"), "3.048 m");
assert.equal(convert("100 °C in °F"), "212 f");
assert.equal(convert("10 ft to g"), undefined);
assert.equal(convert("10 constructor to constructor"), undefined);
console.log("✓ arithmetic grammar, invalid inputs, units, Tab and copy");

const workspaceNames = ["SplitView", "Follower", "CompareGrid", "PageCanvas", "LinkPeek", "ReferenceDesk"];
const makePages = (count, index, workspace) => {
  const all = Array.from({ length: count }, (_, i) => ({
    ...tab, id: String(i), title: "Page " + i, parentId: i ? String(i - 1) : null, focused: index === i, visible: index === i,
  }));
  return { all, focused: all[index]?.id ?? null, metadata: {}, workspace, workspaces: [] };
};
// Only a workspace that supplies the pair command opts tab centers into drops.
const pairPages = { ...makePages(5, 2, null), channels: {} };
const pairState = { ...state, pages: pairPages };
const centerDrop = { text: "tab:4", before: null, onto: "0" };
assert.equal(render("PageTabs", pairState).items[0].acceptsDrop, false);
assert.deepEqual(run("PageTabs", "drop", pairState, centerDrop), []);
pairPages.workspaces = [{ name: "SplitView", commands: ["split.pair"] }];
assert.equal(render("PageTabs", pairState).items[0].acceptsDrop, true);
assert.deepEqual(run("PageTabs", "drop", pairState, { text: "tab:4", before: "0" })[0].arg, {id: "4", before: "0"});
assert.deepEqual(run("PageTabs", "drop", pairState, { ...centerDrop, onto: "4" }), []);
assert.deepEqual(run("PageTabs", "drop", pairState, { ...centerDrop, text: "tab:missing" }), []);
pairPages.all[1].internal = true;
assert.deepEqual(run("PageTabs", "drop", pairState, { ...centerDrop, onto: "1" }), []);
const pairCommand = run("PageTabs", "drop", pairState, centerDrop)[0];
assert.deepEqual(pairCommand, { kind: "command", target: "split.pair", arg: ["0", "4"] });
const pairActions = run("SplitView", "handles/" + pairCommand.target, pairState, pairCommand.arg);
assert.deepEqual(commands(pairActions), ["pair", "focusPage", "useWorkspace"]);
assert.equal(pairActions[1].arg, "0");
assert.deepEqual(pairActions[2].arg, { name: "SplitView", active: true });
const paired = { local: { pair: pairActions[0].arg } };
assert.deepEqual(run("SplitView", "on/workspaceChanged", pairState, { name: "SplitView" }, paired), []);
assert.deepEqual(run("SplitView", "on/pageFocused", pairState, { pageId: "4" }, paired), []);
assert.equal(run("SplitView", "on/pageFocused", pairState, { pageId: "2" }, paired)[0].arg, null);
assert.equal(run("SplitView", "on/workspaceChanged", pairState, { name: null }, paired)[0].arg, null);
pairPages.workspace = "SplitView";
for (const focused of ["0", "4"]) {
  pairPages.focused = focused;
  for (const page of pairPages.all) page.focused = page.id === focused;
  const plan = render("SplitView", pairState, {}, {}, { pair: pairActions[0].arg }).workspace;
  assert.deepEqual(plan.panes.map(p => p.id), ["0", "4"]);
}
assert.deepEqual(run("SplitView", "handles/split.pair", pairState, ["0", "1"]), []);
assert.deepEqual(run("SplitView", "handles/split.pair", pairState, ["0", "missing"]), []);
console.log("✓ tab center drops pair the chosen web pages, edge drops still reorder");
for (const name of workspaceNames) {
  const def = worker(name, "describe");
  assert.ok(def.hasWorkspace && def.uses.includes("pages"));
  for (let count = 0; count <= 9; count++) {
    for (let index = -1; index < count; index++) {
      const pages = makePages(count, index, name);
      const plan = render(name, { pages }).workspace;
      if (index === -1 || (count === 1 && ["SplitView", "CompareGrid", "ReferenceDesk"].includes(name))) {
        assert.equal(plan, undefined);
        continue;
      }
      const ids = new Set(plan.panes.map(p => p.id));
      assert.equal(ids.size, plan.panes.length);
      assert.ok(ids.has(pages.focused));
      for (const p of plan.panes) {
        assert.ok(pages.all.some(page => page.id === p.id));
        assert.ok(p.x >= 0 && p.y >= 0 && p.width > 0 && p.height > 0);
        assert.ok(p.x + p.width <= 1.000001 && p.y + p.height <= 1.000001);
      }
      if (["SplitView", "CompareGrid"].includes(name)) {
        for (const p of pages.all) { p.focused = p.id === plan.panes[0].id; p.visible = ids.has(p.id); }
        pages.focused = plan.panes[0].id;
        assert.deepEqual(render(name, { pages }).workspace.panes, plan.panes, name + " moved on focus");
      }
    }
  }
}
const canvas = makePages(3, 1, "PageCanvas");
const moved = run("PageCanvas", "on/paneMoved", { pages: canvas }, { id: "1", x: 0.3, y: 0.5 });
assert.equal(moved[0].target, "pageMetadata");
canvas.metadata["1"] = moved[0].arg.value;
assert.equal(render("PageCanvas", { pages: canvas }).workspace.panes[1].x, 0.3);
assert.equal(render("PageCanvas", { pages: canvas }, {}, {}, { zoom: true }).workspace, undefined);
const peek = render("LinkPeek", { pages: makePages(3, 2, "LinkPeek") }).workspace;
assert.deepEqual(peek.panes.map(p => p.id), ["1", "2"]);
assert.equal(peek.links.opt, "foreground");
const tree = render("PageTree", { pages: canvas }, {}, {}, { query: "page 2" }).tree;
assert.equal(tree.children[2].children.length, 1);
assert.deepEqual(commands(run("PageStacks", "select", { pages: canvas }, { id: "0", kind: "page" })), ["focusPage"]);
assert.deepEqual(commands(run("PageStacks", "select", { pages: canvas }, { id: "0", kind: "page", action: "dismiss" })), ["closePage"]);
console.log("✓ 6 workspaces with 0–9 pages, stable focus, drag persistence, page tree and stack actions");

const chain = makePages(3, 1, "Follower");
chain.metadata["1"] = "0";
assert.deepEqual(run("Follower", "on/pageCreated", { pages: chain }, { id: "2" }), []);
chain.all.shift();
assert.deepEqual(run("Follower", "on/pageCreated", { pages: chain }, { id: "2" })[0].arg, { id: "2", value: "1" });
const picked = makePages(3, 2, "ReferenceDesk");
assert.deepEqual(run("ReferenceDesk", "on/workspaceChanged", {pages: picked}, {})[0].arg, {id:"2", value:true});
assert.deepEqual(run("ReferenceDesk", "keys/cmd+opt+a", {pages: picked}).at(-1).arg, {name:"",active:true});
picked.metadata["2"] = true;
picked.all.push({...tab, id:"next", focused:false});
assert.deepEqual(run("ReferenceDesk", "on/pageCreated", {pages: picked}, {}), []);
assert.equal(render("ReferenceDesk", {pages:picked}).workspace.panes[1].id, "2");
picked.all = picked.all.filter(p => p.id !== "2");
assert.deepEqual(run("ReferenceDesk", "on/pageClosed", {pages: picked}, {})[0].arg, {id:"next",value:true});
const desk = makePages(4, 2, "ReferenceDesk");
desk.metadata[desk.focused] = true;
desk.all[1].visible = true;
assert.deepEqual(render("ReferenceDesk", { pages: desk }).workspace.panes.map(p => p.id), ["1", "2"]);
desk.focused = "3";
assert.deepEqual(render("ReferenceDesk", { pages: desk }).workspace.panes.map(p => p.id), ["3", "2"]);
for (const [width, height] of [[560, 380], [410, 530]]) {
  for (let count = 0; count <= 6; count++) {
    const children = Array.from({ length: count }, (_, i) => ({ id: String(i) }));
    const area = { id: "pair", width, height, children, splitRatio: 0.6, spacing: 6 };
    const plan = render("AdaptivePair", {}, { $containers: [area] }).arrangements.pair;
    assert.equal(plan.length, count);
    let cursor = 0;
    for (const [i, frame] of plan.entries()) {
      assert.equal(frame.id, String(i));
      assert.ok(frame.width > 0 && frame.height > 0);
      const [origin, size] = width > height ? [frame.x, frame.width] : [frame.y, frame.height];
      assert.ok(origin >= cursor);
      cursor = origin + size;
    }
    if (count) assert.ok(Math.abs(cursor - 1) < 1e-6);
  }
}
assert.equal(worker("AdaptivePair", "describe").blueprint.children.length, 2);
const recent = { ...state, session: { recent: [site, { ...site, id: "q", title: "A different site", url: null }] } };
const [closed] = render("ClosedMatches", recent, { query: "@closed ExAmPle" }).items;
assert.equal(closed.id, "b");
assert.deepEqual(commands(run("ClosedMatches", "select", recent, closed)), ["endAddress", "restorePage"]);
assert.deepEqual(run("ClosedMatches", "select", { ...state, session: { recent: [] } }, closed), []);
assert.equal(render("ClosedMatches", recent, { query: "@closed" }).items.length, 2);
assert.deepEqual(render("ClosedMatches", recent, { query: "@closedbook" }).items, []);
const shelf = { entries: [site, {}, { title: "Unexpected protocol", url: "data:,text" }] };
const saved = render("ShelfMatches", state, { query: "@read ExAmPle" }, {}, { shelf }).items;
assert.equal(saved.length, 1);
assert.deepEqual(commands(run("ShelfMatches", "select", state, saved[0])), ["openPage", "endAddress"]);
assert.deepEqual(commands(run("ShelfMatches", "select", navigate, saved[0])), [site.url, "endAddress"]);
assert.deepEqual(render("ShelfMatches", state, input, {}, { shelf }).items, []);
assert.equal(worker("ShelfMatches", "describe").on.serviceChanged.arg.contract, "shelf");
const temporary = { ...state, pages: { ...state.pages, metadata: { a: true }, channels: { "temporary@1": { a: true } } } };
const [card] = render("TemporaryCards", temporary).items;
assert.equal(card.id, tab.id);
const keep = run("TemporaryCards", "select", temporary, card)[0];
assert.equal(keep.target, "temporary.keep");
assert.deepEqual(run("TemporaryPages", "handles/" + keep.target, temporary, keep.arg)[0].arg, { id: tab.id, value: null });
console.log("✓ sticky references, adaptive panes, closed search, reading suggestions and temporary pages");

// Invoke closures by replaying the displayed state, the same way the native renderer does.
const click = (name, snapshot, path) => {
  const node = path.reduce((n, i) => n.children[i], render(name, snapshot.state, null, null, snapshot.local).tree);
  assert.equal(node.action.kind, "fn");
  return worker(name, "action", { state: snapshot.state, snapshot, index: node.action.index });
};
const profiles = { items: [{ id: "a", name: "Personal", isActive: true }, { id: "b", name: "Work" }] };
assert.deepEqual(commands(click("ProfilePicker", { state: { profiles } }, [2, 0])), [""]);
const switchTo = click("ProfilePicker", { state: { profiles } }, [2, 1]);
assert.deepEqual(switchTo[1], { kind: "command", target: "switchProfile", arg: "b" });
assert.deepEqual(commands(click("ProfilePicker", { state: { profiles } }, [4])), ["", "openProfiles"]);
canvas.workspaces = [{ name: "Another", title: "External workspace", icon: "square" }];
const pick = click("WorkspacePicker", { state: { pages: canvas } }, [2, 1]);
assert.deepEqual(pick[0].arg, { name: "Another", active: true });
const open = click("ReadingShelf", { state: { pages: canvas }, local: { shelf: { entries: [site] } } }, [2, 0, 0]);
assert.deepEqual(open[0].arg, { url: site.url, background: false });
assert.equal(worker("ReadingShelf", "describe").onOpen.arg.contract, "shelf");
console.log("✓ profile switch and settings actions, newly discovered workspaces, reading list navigation");

const switcher = worker("SpaceSwitcher", "describe");
assert.deepEqual(switcher.services, { spaces: "^1" });
assert.deepEqual(run("SpaceSwitcher", "on/serviceChanged", state).map(a => a.arg.method), ["state", "contributions"]);
const populated = { draft: "New", spaces: { all: [{ id: "s", name: "Desk", pages: [] }], current: "s" },
  templates: [{ source: "ThirdParty", value: ["Project"] }] };
const tiles = render("SpaceSwitcher", state, {}, {}, populated).tree;
const allControls = node => [node, ...(node.children ?? []).flatMap(allControls)];
const serviceButtons = allControls(tiles).filter(n => n.action?.target === "requestService");
const payloadFor = label => serviceButtons.find(n => n.label === label).action.arg.payload;
assert.deepEqual(payloadFor("Project"), { name: "Project" });
assert.deepEqual(payloadFor("Rename"), { id: "s", name: "New" });
assert.deepEqual(payloadFor("Add current page"), { id: "s", page: "a" });
assert.deepEqual(serviceButtons.find(n => n.action.arg.method === "switch").action.arg.payload, "s");
console.log("✓ independent space consumer, template actions and current page assignment");

const notices = [{ kind: "custom", id: "n", title: "Refresh", actions: [{ id: "dismiss", label: "Later" }] },
  { kind: "login", id: "protected" }, { kind: "permission", id: "private" }];
const noticesState = { notices };
const [notice, idle] = render("ActivityFeed", noticesState).items;
assert.equal(idle.fallback, true);
assert.equal(notice.id, "n");
assert.equal(notice.actions[0].id, "button-dismiss");
assert.deepEqual(run("ActivityFeed", "select", noticesState, { ...notice, action: notice.actions[0].id })[0],
  { kind: "command", target: "respondNotice", arg: { id: "n", actionId: "dismiss" } });
assert.deepEqual(commands(run("ActivityFeed", "select", noticesState, { ...notice, action: "dismiss" })), ["dismissNotice"]);
const pages = makePages(3, 0);
pages.all[1].isMuted = true;
pages.all[2].url = "https://example.org/b";
const [duplicate] = render("DuplicateCards", { pages }).items;
assert.equal(duplicate.target, "1");
assert.equal(run("DuplicateCards", "select", { pages }, duplicate)[0].arg, "1");
const [playing, sound] = render("SoundCards", { pages }).items;
assert.equal(playing.actions[0].label, "Mute");
assert.equal(sound.actions[0].label, "Unmute");
assert.deepEqual(commands(run("SoundCards", "select", { pages }, { ...sound, action: "mute" })), ["mutePage"]);
console.log("✓ activity notifications, action identifiers, protected prompts excluded, duplicate and muted pages");

const flatten = node => node ? [node, ...(node.children ?? []).flatMap(flatten)] : [];
const controls = (name, state, local = {}) => flatten(render(name, state, null, null, local).tree);
const actions = nodes => nodes.flatMap(n => n.action ? [n.action] : []);
const menuActions = nodes => actions(nodes.flatMap(n => n.menu ?? []));
const failure = { url: tab.url, message: "Network unavailable", detail: "No route" };
const offline = { page: { failed: true, failure }, canGoBack: true };
const recovery = actions(controls("PageFailure", offline));
assert.deepEqual(commands(recovery), ["retry", "back", "copy", "showDetails"]);
assert.equal(recovery[2].arg, tab.url);
assert.equal(recovery[3].arg, true);
assert.equal(actions(controls("PageFailure", offline, { showDetails: true })).at(-1).arg, false);
assert.deepEqual(commands(actions(controls("PageFailure", { page: { failed: true, failure: {} } }))), ["retry"]);
assert.deepEqual(controls("PageFailure", { page: { failed: false } }), []);
const logs = controls("Console", { console: [{ id: "1", time: "12:34", source: "page", level: "warn", message: "Example" }] });
assert.deepEqual(commands(actions(logs)), ["copyConsole", "clearConsole", ""]);
assert.equal(actions(logs).at(-1).kind, "close");
assert.deepEqual(menuActions(logs), [{ kind: "command", target: "copy", arg: "Example" }]);
assert.ok(logs.some(n => n.followEnd === "1"));
console.log("✓ error recovery, back navigation, details, console follow, copy and clear");

const leaf = { ...site, id: "child", title: "Reference", url: "https://example.org/docs", children: [] };
const unwanted = { ...leaf, id: "unrelated", title: "News", url: "https://news.test/" };
const historyState = { history: {
  journeys: [{ id: "journey", title: "First search", roots: [{ ...site, children: [leaf, unwanted] }] }],
  visits: [site, leaf, unwanted],
} };
const treeMatches = controls("HistoryPage", historyState, { query: "REFerenCE" });
const logMatches = controls("HistoryPage", historyState, { mode: "log", query: "REFerenCE" });
const links = nodes => commands(actions(nodes).filter(a => a.kind === "navigate"));
assert.deepEqual(links(treeMatches), [site.url, leaf.url], "Keep the matched page's ancestry");
assert.deepEqual(links(logMatches), [leaf.url]);
assert.equal(menuActions(logMatches).find(a => a.kind === "openAddress").target, leaf.url);
assert.equal(menuActions(logMatches).find(a => a.target === "copy").arg, leaf.url);
const visit = render("VisitList", historyState).items[1];
assert.equal(run("VisitList", "select", historyState, visit)[0].arg.url, leaf.url);
assert.deepEqual(run("VisitList", "select", historyState, { ...visit, action: "here" }), [{ kind: "navigate", target: leaf.url }]);
assert.equal(run("VisitList", "select", historyState, { ...visit, action: "copy" })[0].arg, leaf.url);
console.log("✓ history journey ancestry, filtered log, open in current or new page and copy");

// Only synthetic metadata enters the worker. Native authentication is a separate check.
const login = { id: "here", origin: "https://example.org", host: tab.host, displayHost: tab.host, username: "alpha" };
const elsewhere = { id: "away", origin: "https://other.test", host: "other.test", displayHost: "other.test", username: "beta" };
const panel = { passwords: { currentOrigin: login.origin, matchingIds: [login.id], items: [elsewhere, login] } };
const loginMenus = local => menuActions(controls("PasswordManager", panel, local));
assert.deepEqual(loginMenus().filter(a => a.target === "fillPassword").map(a => a.arg), [login.id]);
assert.deepEqual(commands(loginMenus({ search: "BETA" })), ["copyPasswordUsername", "copyPassword", "deletePassword"]);
assert.equal(loginMenus({ search: "missing" }).length, 0);
const draft = { adding: true, newSite: "EXAMPLE.org/path", newUsername: " alpha ", newPassword: "fixture" };
const editLogin = controls("PasswordManager", panel, draft);
assert.equal(editLogin.find(n => n.bind === "newPassword").secure, true);
const saveLogin = local => worker("PasswordManager", "action", {
  state: panel, local, snapshot: { state: panel, local: draft }, index: editLogin.find(n => n.label === "Save Login").action.index,
});
assert.deepEqual(saveLogin({ ...draft, newPassword: "" }), []);
const saveActions = saveLogin(draft);
assert.equal(saveActions[0].target, "savePassword");
assert.deepEqual(saveActions[0].arg, { origin: login.origin, username: login.username, password: "fixture" });
assert.equal(saveActions.find(a => a.target === "newPassword")?.arg, "");
console.log("✓ login matching, search, secure input, submission and draft clearing");

// Smoke-test the general MCP server integration with a memory-only kernel. No tokens, sockets or real pages leave this test.
const agentSource = fs.readFileSync("Addons/MCPServer.js", "utf8").replace(/^\s*export default /m, "return ");
const agent = vm.runInNewContext("(function() {" + agentSource + "})()", { defineAddon: spec => spec });
const memory = new Map();
let handler;
const agentKernel = {
  now: () => 12345, uuid: randomUUID, browser: { pages: async () => [] },
  sqlite: { open: async () => ({
    query: async (sql, params) => {
      if (sql.includes("key LIKE 'token.%'")) {
        return { rows: [...memory.entries()].filter(([k]) => k === "token" || k.startsWith("token.")).map(([key, value]) => ({ key, value })) };
      }
      const keys = params.slice(1);
      return { rows: keys.map(key => ({ key, value: memory.get(key) })).filter(r => r.value !== undefined) };
    },
    exec: async (sql, params) => {
      if (sql.includes("SELECT")) return;
      const [, key, value] = params;
      if (sql.startsWith("DELETE")) memory.delete(key);
      if (sql.startsWith("INSERT") && (!sql.includes("OR IGNORE") || !memory.has(key))) memory.set(key, value);
    },
  }) },
  http: { serve: async (_settings, callback) => { handler = callback; return { close: () => { handler = null; } }; } },
  log: { info() {}, error(message) { throw Error(message); } },
};
const service = await agent.setup({ kernel: agentKernel });
const connection = service.agentConnection;
const requestMCP = (token, method = "tools/list", origin = "") => handler({
  method: "POST", path: "/mcp", headers: { authorization: "Bearer " + token, origin },
  body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params: { name: "list_tabs" } }),
});
assert.equal(Object.keys((await connection.configuration()).tokens).length, 0);
assert.equal((await requestMCP("")).status, 401);
await assert.rejects(connection.createToken("server"), /Invalid MCP client/);
await assert.rejects(connection.createToken("shared"), /Choose a client/);
const legacy = "fixture".repeat(9);
memory.set("token", JSON.stringify(legacy));
assert.equal((await requestMCP(legacy)).status, 200);
const pageName = "MCPServerPage";
const mcpPage = worker(pageName, "describe");
assert.equal(mcpPage.route, "mcp");
assert.equal(mcpPage.onOpen.arg.method, "configuration");
const pagePress = (local, label) => {
  const nodes = controls(pageName, {}, local);
  const action = nodes.find(n => n.label === label)?.action;
  assert.ok(action, label);
  if (action.kind !== "fn") return [action];
  return worker(pageName, "action", { state: {}, local, snapshot: { state: {}, local }, index: action.index });
};
for (const [id, label] of Object.entries({ claude: "Copy Command", codex: "Copy TOML", cursor: "Copy JSON",
  vscode: "Copy JSON", t3: "Copy Header Value", other: "Copy Header Value" })) {
  const local = { expanded: id, connection: await connection.configuration() };
  const create = pagePress(local, "Create Token").find(a => a.target === "requestService");
  assert.deepEqual(create.arg, { contract: "agentConnection", method: "createToken", payload: id, key: "connection" });
  local.connection = await connection.createToken(id);
  const { tokens, server: { url } } = local.connection;
  const auth = "Bearer " + tokens[id];
  assert.equal((await connection.createToken(id)).tokens[id], tokens[id]);
  const visible = JSON.stringify(controls(pageName, {}, local));
  assert.ok(Object.values(tokens).every(token => !visible.includes(token)));
  const copied = pagePress(local, label).find(a => a.target === "copy").arg;
  if (id === "codex") assert.equal(copied, `[mcp_servers.aria]\nurl = "${url}"\nhttp_headers = { Authorization = "${auth}" }\n`);
  else if (id === "claude") assert.equal(copied, `claude mcp add --transport http --scope user aria ${url} --header "Authorization: ${auth}"`);
  else if (id === "cursor") assert.deepEqual(JSON.parse(copied), { mcpServers: { aria: { url, headers: { Authorization: auth } } } });
  else if (id === "vscode") assert.deepEqual(JSON.parse(copied), { servers: { aria: { type: "http", url, headers: { Authorization: auth } } } });
  else assert.equal(copied, auth);
}
// Arbitrary custom MCP clients can be added, copied as MCP JSON or header, rotated, and revoked.
const addAction = pagePress({ newClient: "Windsurf IDE", connection: await connection.configuration() }, "Add Client")
  .find(a => a.target === "requestService");
assert.deepEqual(addAction.arg, { contract: "agentConnection", method: "createToken", payload: { id: "windsurf-ide", title: "Windsurf IDE" }, key: "connection" });
const customConfig = await connection.createToken(addAction.arg.payload);
assert.equal(customConfig.clients["windsurf-ide"], "Windsurf IDE");
const customCopied = pagePress({ expanded: "windsurf-ide", connection: customConfig }, "Copy MCP JSON").find(a => a.target === "copy").arg;
assert.deepEqual(JSON.parse(customCopied), {
  mcpServers: { aria: { url: customConfig.server.url, headers: { Authorization: "Bearer " + customConfig.tokens["windsurf-ide"] } } },
});
assert.equal((await requestMCP(customConfig.tokens["windsurf-ide"])).status, 200);
const { tokens } = await connection.configuration();
assert.equal(new Set(Object.values(tokens)).size, 8);
const replies = await Promise.all(Object.values(tokens).map(token => requestMCP(token)));
assert.ok(replies.every(reply => reply.status === 200 && reply.body.result.tools.length > 0));
assert.equal((await requestMCP(tokens.codex, "tools/call")).body.result.content[0].text, "No tabs are open.");
assert.equal((await requestMCP(tokens.codex, "initialize", "https://example.org")).status, 403);
const rotated = await connection.rotateToken("codex");
assert.equal((await requestMCP(tokens.codex)).status, 401);
assert.equal((await requestMCP(rotated.tokens.codex)).status, 200);
const revoke = pagePress({ expanded: "claude", connection: rotated, confirm: "revoke" }, "Revoke Token");
const command = revoke.find(a => a.target === "requestService").arg;
assert.equal(command.method, "revokeToken");
await connection.revokeToken(command.payload);
assert.equal((await requestMCP(tokens.claude)).status, 401);
const afterCustomRevoke = await connection.revokeToken("windsurf-ide");
assert.equal(afterCustomRevoke.clients["windsurf-ide"], undefined);
assert.equal((await requestMCP(customConfig.tokens["windsurf-ide"])).status, 401);
assert.equal((await requestMCP(legacy)).status, 200);
await connection.revokeToken("shared");
await service.teardown();
assert.equal(handler, null);
const restarted = await agent.setup({ kernel: agentKernel });
assert.equal((await requestMCP(legacy)).status, 401);
assert.equal((await requestMCP(tokens.claude)).status, 401);
assert.equal((await requestMCP(tokens.t3)).status, 200);
await restarted.teardown();
console.log("✓ MCP client setup, hidden tokens, simultaneous access, independent rotation, revocation and restart");

// Both independent packages use the normal worker and requestService envelope.
const extension = "../examples/extensions/";
const launcher = extension + "VaultLauncher/VaultButton";
const vaultButton = render(launcher, state).tree;
assert.ok(vaultButton.enabled);
assert.deepEqual(vaultButton.action.arg, {
  contract: "vaultLauncher", method: "present", payload: "example.org", key: "vaultLauncher",
});
for (const page of [{ ...tab, internal: true }, { ...tab, url: "http://example.org" }]) {
  assert.equal(render(launcher, { pages: { focused: tab.id, all: [page] } }).tree.enabled, false);
}
const sync = extension + "HistoryReplica/SyncButton";
assert.deepEqual(render(sync, state).tree.action.arg, {
  contract: "researchHistory", method: "sync", payload: null, key: "replica",
});
assert.match(render(sync, state, {}, {}, { replica: { articles: [{}, {}] } }).tree.label, /^2 articles/);
console.log("✓ independent vault and history controls, host filtering and service replies");

// Share only the files owned by the signed parent. One edited file is sufficient.
const scratch = fs.mkdtempSync(path.join(tmpdir(), "aria-fork-"));
try {
  const out = path.join(scratch, "result");
  const original = fs.readFileSync("Addons/NoteButton.js", "utf8");
  const edit = original.replace('name: "NoteButton"', 'name: "ClipButton"');
  assert.notEqual(edit, original);
  fs.writeFileSync(path.join(scratch, "NoteButton.js"), edit);
  const fork = () => execFileSync(process.execPath, ["scripts/addon-catalog.mjs", "fork", "notes", scratch,
    "my-notes", out], { stdio: "pipe" });
  fork();
  const manifest = JSON.parse(fs.readFileSync(path.join(out, "manifest.json"), "utf8"));
  assert.equal(manifest.id, "my-notes");
  assert.equal(manifest.fork.signed, false);
  assert.equal(manifest.fork.parent, "aria.notes");
  assert.equal(manifest.files.length, 3);
  const sha = data => createHash("sha256").update(data).digest("hex");
  for (const file of manifest.files) {
    assert.equal(sha(fs.readFileSync(path.join(out, file))), manifest.fork.hashes[file]);
    assert.equal(sha(fs.readFileSync(path.join("Addons", file))), manifest.fork.base[file]);
  }
  assert.ok(manifest.fork.permissions["Notebook.js"].includes("offline-app"));
  assert.match(fs.readFileSync(path.join(out, "changes.patch"), "utf8"), /^\+.*ClipButton/m);
  assert.throws(fork, /fork </);
  console.log("✓ unsigned fork, parent and output hashes, declared permissions, diff and overwrite refusal");
} finally {
  fs.rmSync(scratch, { recursive: true, force: true });
}
