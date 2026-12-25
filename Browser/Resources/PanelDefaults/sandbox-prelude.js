"use strict";

const SECTIONS = [
  "pages",
  "platform",
  "session",
  "bookmarks",
  "downloads",
  "history",
  "page",
  "settings",
  "profiles",
  "db",
  "passwords",
  "console",
  "notices",
  "address",
  "inputs",
];

const prop = {
  number: (value = 0, options = {}) => ({ kind: "number", default: value, ...options }),
  choice: (options, value, extra = {}) => ({ kind: "choice", options, default: value ?? options[0], ...extra }),
  toggle: (value = false, options = {}) => ({ kind: "toggle", default: value, ...options }),
  text: (value = "", options = {}) => ({ kind: "text", default: value, ...options }),
};

const hover = (options = {}) => ({ kind: "hover", edge: "left", size: 6, ...options });
const button = (options = {}) => ({ kind: "button", ...options });
const shortcut = (keys) => ({ kind: "shortcut", keys: String(keys) });
const when = (test) => ({ kind: "when", test });
const stack = (kind) => (children = [], options = {}) => ({ kind, children, ...options });
const piece = (kind) => (options = {}) => ({ kind, ...options });
const target = (kind) => (name) => ({ kind, target: name == null ? "" : String(name) });

const makeAction = (kind, name, arg) => {
  const out = { kind, target: name == null ? "" : String(name) };
  if (arg !== undefined) out.arg = arg;
  return out;
};

const codeString = (code) =>
  typeof code === "function"
    ? "(" + code.toString() + ")(typeof aria !== 'undefined' ? aria : undefined);"
    : String(code ?? "");

const makeSDK = (emit) =>
  Object.freeze({
    // UI calls produce actions. Replies land in the instance-local key.
    service: (contract) => new Proxy(Object.create(null), {
      get(_target, method) {
        if (typeof method !== "string" || method === "then") return undefined;
        return (payload = null, key = contract) =>
          emit("command", "requestService", { contract, method, payload, key });
      },
    }),
    pages: Object.freeze({
      focus: (id) => emit("command", "focusPage", String(id)),
      open: (url, background = false, metadata) => emit("command", "openPage", { url, background, metadata }),
      openAddress: (address) => emit("openAddress", String(address)),
      new: (address) => emit("command", "newPage", address),
      close: (id) => emit("command", "closePage", id),
      restore: (id) => emit("command", "restorePage", id),
      move: (id, before) => emit("command", "movePage", { id, before }),
      navigate: (id, url) => emit("command", "navigatePage", { id, url }),
      mute: (id) => emit("command", "mutePage", id),
      workspace: (name, active) => emit("command", "useWorkspace", active === undefined ? name ?? "" : { name: name ?? "", active }),
      metadata: (id, value) => emit("command", "pageMetadata", { id, value }),
    }),
    downloads: Object.freeze({
      open: (id) => emit("command", "openDownload", String(id)),
      reveal: (id) => emit("command", "revealDownload", String(id)),
      cancel: (id) => emit("command", "cancelDownload", String(id)),
      retry: (id) => emit("command", "retryDownload", String(id)),
      copyPath: (id) => emit("command", "copyDownloadPath", String(id)),
      copySource: (id) => emit("command", "copyDownloadSource", String(id)),
      openFolder: () => emit("command", "openDownloadsFolder"),
      toggle: () => emit("command", "downloads"),
    }),
    history: Object.freeze({
      open: () => emit("command", "history"),
      refresh: (limit) => emit("command", "refreshHistory", limit == null ? undefined : Number(limit)),
    }),
    bookmarks: Object.freeze({
      save: (pageOrSite) => emit("command", "saveBookmark", pageOrSite),
      open: (id) => emit("command", "openBookmark", String(id)),
      edit: (id) => emit("command", "editBookmark", String(id)),
      copy: (id) => emit("command", "copyBookmark", String(id)),
      remove: (id) => emit("command", "removeBookmark", String(id)),
    }),
    page: Object.freeze({
      navigate: (address) => emit("navigate", String(address)),
      back: () => emit("command", "back"),
      forward: () => emit("command", "forward"),
      reload: () => emit("command", "reload"),
      stop: () => emit("command", "stop"),
      retry: () => emit("command", "retry"),
      zoomIn: () => emit("command", "zoomIn"),
      zoomOut: () => emit("command", "zoomOut"),
      resetZoom: () => emit("command", "resetZoom"),
      copyLink: () => emit("command", "copyLink"),
      togglePermission: (kind) => emit("command", "togglePermission", String(kind)),
      find: (query, options) =>
        emit(
          "command",
          "find",
          query === undefined
            ? undefined
            : options
              ? { query: String(query), backwards: Boolean(options.backwards) }
              : String(query)
        ),
      findNext: () => emit("command", "findNext"),
      findPrevious: () => emit("command", "findPrevious"),
      clearFind: () => emit("command", "clearFind"),
      editAddress: () => emit("command", "editAddress"),
      eval: (code, pageId) =>
        emit(
          "command",
          "evalPage",
          pageId == null ? { code: codeString(code) } : { code: codeString(code), pageId: String(pageId) }
        ),
      targetAction: (anchor, action, arg) =>
        emit(
          "command",
          "pageTargetAction",
          arg === undefined
            ? { anchor: String(anchor), action: String(action) }
            : { anchor: String(anchor), action: String(action), arg: json(arg) }
        ),
    }),
    profiles: Object.freeze({
      switch: (id) => emit("command", "switchProfile", String(id)),
      open: () => emit("command", "openProfiles"),
    }),
    db: Object.freeze({
      refresh: () => emit("command", "refreshDatabase"),
      query: (id, sql, params, limit) => {
        const payload = { id: String(id), sql: String(sql) };
        if (Array.isArray(params)) payload.params = json(params);
        if (limit != null) payload.limit = Number(limit);
        return emit("command", "queryDatabase", payload);
      },
      exec: (sql, params, refreshQueryId) => {
        const payload = { sql: String(sql) };
        if (Array.isArray(params)) payload.params = json(params);
        if (refreshQueryId != null) payload.refreshQueryId = String(refreshQueryId);
        return emit("command", "executeDatabase", payload);
      },
      clearQuery: (id) => emit("command", "clearDatabaseQuery", String(id)),
      set: (namespace, key, value) =>
        emit("command", "setDatabaseKV", { namespace: String(namespace), key: String(key), value: json(value) }),
      remove: (namespace, key) =>
        emit("command", "removeDatabaseKV", { namespace: String(namespace), key: String(key) }),
      clear: (namespace) => emit("command", "clearDatabaseKV", String(namespace)),
      setSetting: (key, value) =>
        emit("command", "setDatabaseSetting", { key: String(key), value: String(value ?? "") }),
      openFolder: () => emit("command", "openDatabaseFolder"),
    }),
    passwords: Object.freeze({
      refresh: () => emit("command", "refreshPasswords"),
      save: (payload) => emit("command", "savePassword", json(payload)),
      fill: (id) => emit("command", "fillPassword", String(id)),
      copyPassword: (id) => emit("command", "copyPassword", String(id)),
      copyUsername: (id) => emit("command", "copyPasswordUsername", String(id)),
      remove: (id) => emit("command", "deletePassword", String(id)),
    }),
    settings: Object.freeze({
      open: (section) => emit("command", "settings", section == null ? undefined : String(section)),
      setBezelStyle: (id) => emit("command", "setBezelStyle", String(id)),
      setSearchEngine: (id) => emit("command", "setSearchEngine", String(id)),
      makeDefaultBrowser: () => emit("command", "makeDefaultBrowser"),
    }),
    console: Object.freeze({
      toggle: () => emit("command", "console"),
      clear: () => emit("command", "clearConsole"),
      copy: () => emit("command", "copyConsole"),
    }),
    notices: Object.freeze({
      show: (options) => {
        const o = options && typeof options === "object" ? options : { title: String(options ?? "") };
        const payload = {
          id: o.id == null ? undefined : String(o.id),
          title: String(o.title ?? ""),
          message: String(o.message ?? ""),
          icon: o.icon == null ? undefined : String(o.icon),
          status: o.status == null ? undefined : String(o.status),
          duration: o.duration == null ? undefined : Number(o.duration),
          source: o.source == null ? undefined : String(o.source),
        };
        if (Array.isArray(o.actions)) {
          payload.actions = o.actions.filter(Boolean).map((item, idx) => {
            const rawAction = item.action;
            let actions;
            if (rawAction != null) {
              const list = Array.isArray(rawAction) ? rawAction : [rawAction];
              actions = list
                .filter((a) => a != null)
                .map((a) => {
                  if (typeof a === "function") {
                    throw Error(
                      "Notice button actions must be SDK action objects (like sdk.db.set(...) or open(...)), not functions."
                    );
                  }
                  return action(a, []);
                });
            }
            return {
              id: item.id == null ? String(idx) : String(item.id),
              label: String(item.label ?? ""),
              primary: Boolean(item.primary),
              destructive: Boolean(item.destructive),
              actions,
            };
          });
        }
        return emit("command", "showNotice", json(payload));
      },
      dismiss: (id) => emit("command", "dismissNotice", String(id)),
      respond: (id, actionId) => emit("command", "respondNotice", { id: String(id), actionId: String(actionId) }),
      clear: () => emit("command", "clearNotices"),
    }),
    clipboard: Object.freeze({
      copy: (text) => emit("command", "copy", String(text ?? "")),
    }),
    window: Object.freeze({
      customize: () => emit("command", "customize"),
    }),
    components: Object.freeze({
      open: (name) => emit("open", name),
      close: (name) => emit("close", name),
      toggle: (name) => emit("toggle", name),
    }),
    address: Object.freeze({
      edit: (text) => emit("command", "editAddress", text == null ? undefined : String(text)),
      type: (text) => emit("command", "typeAddress", text == null ? undefined : String(text)),
      submit: (text) => emit("command", "submitAddress", text == null ? undefined : String(text)),
      blur: () => emit("command", "blurAddress"),
      end: () => emit("command", "endAddress"),
      // Shows text in the address field without changing what's typed, so lists filtering by the
      // address don't change. Typing carries on from it. Leave the text out to show what's typed again.
      preview: (text) => emit("command", "previewAddress", text == null ? undefined : String(text)),
    }),
    lists: Object.freeze({
      move: (list, by) => emit("command", "moveSelection", { list: String(list), by: Number(by) }),
      choose: (list, otherwise) =>
        emit(
          "command",
          "chooseSelection",
          otherwise == null ? { list: String(list) } : { list: String(list), otherwise: String(otherwise) }
        ),
      key: (list, key) => emit("command", "listKey", { list: String(list), key: String(key) }),
    }),
    inputs: Object.freeze({
      // Without text, the event's: what was typed into the field.
      set: (name, text) =>
        emit("command", "setInput", text === undefined ? { name: String(name) } : { name: String(name), text: String(text ?? "") }),
      blur: (name) => emit("command", "blurInput", String(name)),
    }),
  });

const sdk = makeSDK(makeAction);
const api = {
  prop,
  hover,
  button,
  shortcut,
  when,
  sdk,
  row: stack("row"),
  column: stack("column"),
  layers: stack("layers"),
  scroll: (children = [], options = {}) => ({ kind: "scroll", children, direction: "column", ...options }),
  spacer: piece("spacer"),
  divider: piece("divider"),
  text: (value, options = {}) => ({ kind: "text", text: String(value), ...options }),
  icon: (name, options = {}) => ({ kind: "icon", icon: String(name), ...options }),
  favicon: (src, options = {}) => ({ kind: "favicon", src: src == null ? "" : String(src), ...options }),
  progress: (value, options = {}) => ({ kind: "progress", ...(value == null ? {} : { value: Number(value) }), ...options }),
  textField: (options = {}) => ({ kind: "textField", ...options }),
  switchControl: (options = {}) => ({ kind: "switch", ...options }),
  webview: (options = {}) => ({ kind: "webview", ...options }),
  dragRegion: piece("dragRegion"),
  open: target("open"),
  close: target("close"),
  toggle: target("toggle"),
  run: (command, arg) => ({ kind: "command", target: String(command), arg }),
  set: (key, value) => ({ kind: "set", target: String(key), arg: value }),
  openAddress: (address) => ({ kind: "openAddress", target: String(address) }),
  navigate: (address) => ({ kind: "navigate", target: String(address) }),
  defineComponent: (spec) => spec,
};

let cachedSource = null;
let cachedSpec = null;

function load(source) {
  if (source === cachedSource && cachedSpec) {
    return cachedSpec;
  }
  const body = source.replace(/^\s*export\s+default\s+/m, "return ");
  const spec = Function(...Object.keys(api), '"use strict";\n' + body)(...Object.values(api));
  if (!spec || typeof spec !== "object" || typeof spec.name !== "string") {
    throw Error("Export defineComponent({ name: ... }).");
  }
  const activate = spec.activate ?? [];
  if (!Array.isArray(activate) || activate.some((item) => !item || typeof item.kind !== "string")) {
    throw Error("activate is a list made with hover(), shortcut() and when().");
  }
  const resolved = { ...spec, activate };
  cachedSource = source;
  cachedSpec = resolved;
  return resolved;
}

function json(value) {
  if (value === undefined) return null;
  return JSON.parse(JSON.stringify(value));
}

function specAction(value, path) {
  if (value == null) return undefined;
  if (typeof value === "function") return { kind: "fn", target: path };
  return action(value, []);
}

function specActions(map, prefix) {
  if (map == null) return undefined;
  if (typeof map !== "object") throw Error(prefix + " maps names to actions.");
  const out = {};
  for (const [key, value] of Object.entries(map)) out[key] = specAction(value, prefix + "/" + key);
  return out;
}

function specPageScripts(list) {
  if (list == null) return undefined;
  if (!Array.isArray(list)) throw Error("pageScripts is a list of { matches, runAt, frames, code }.");
  return list.map((item, index) => {
    if (!item || typeof item !== "object") throw Error("pageScripts[" + index + "] must be an object.");
    const matches =
      item.matches == null ? undefined : Array.isArray(item.matches) ? item.matches.map(String) : [String(item.matches)];
    return {
      id: item.id == null ? undefined : String(item.id),
      matches,
      runAt: item.runAt == null ? undefined : String(item.runAt),
      frames: item.frames == null ? undefined : String(item.frames),
      code: codeString(item.code),
    };
  });
}

function describeRoles(roles) {
  if (roles == null) return undefined;
  if (Array.isArray(roles)) {
    return roles.map((role) => ({ role: String(role) }));
  }
  if (typeof roles !== "object") throw Error("roles is a list of role names or an object mapping role to { prop, equals }.");
  return Object.entries(roles).map(([role, rule]) => {
    if (rule === true) return { role };
    if (rule && typeof rule === "object") {
      return {
        role,
        prop: rule.prop == null ? undefined : String(rule.prop),
        equals: rule.equals == null ? undefined : String(rule.equals),
      };
    }
    throw Error("roles." + role + " must be true or { prop, equals }.");
  });
}

function describePreview(preview) {
  if (preview == null) return undefined;
  if (typeof preview !== "object") throw Error("preview must be an object or array of preview rules.");
  const list = Array.isArray(preview) ? preview : [preview];
  return list.map((item, index) => {
    if (!item || typeof item !== "object") throw Error("preview[" + index + "] must be an object.");
    return {
      prop: item.when?.prop == null ? undefined : String(item.when.prop),
      equals: item.when?.equals == null ? undefined : String(item.when.equals),
      kind: item.kind == null ? undefined : String(item.kind),
      state: item.state == null ? undefined : json(item.state),
    };
  });
}

function describe(spec) {
  const props = Object.entries(spec.props ?? {}).map(([name, p]) => ({ name, ...p }));
  const activate = spec.activate.map(({ test, ...rest }) => rest);
  if (spec.uses != null && !Array.isArray(spec.uses)) throw Error('uses is a list, like ["pages", "page"].');
  if (spec.local != null && typeof spec.local !== "object") throw Error("local is an object of starting values.");
  if (spec.presets != null && !Array.isArray(spec.presets)) throw Error("presets is a list of { title, props }.");
  return {
    ...spec,
    props,
    activate,
    presets: spec.presets == null ? undefined : json(spec.presets),
    keys: specActions(spec.keys, "keys"),
    handles: specActions(spec.handles, "handles"),
    pageScripts: specPageScripts(spec.pageScripts),
    onPageEvent: specActions(spec.onPageEvent, "onPageEvent"),
    onOpen: specAction(spec.onOpen, "onOpen"),
    onClose: specAction(spec.onClose, "onClose"),
    provides: describeProvides(spec.provides),
    roles: describeRoles(spec.roles),
    preview: describePreview(spec.preview),
    hasArrangement: typeof spec.arrange === "function",
    hasWorkspace: typeof spec.workspace === "function",
    hasItems: typeof spec.items === "function",
    select: specAction(spec.select, "select"),
    drop: specAction(spec.drop, "drop"),
    key: specAction(spec.key, "key"),
    highlight: specAction(spec.highlight, "highlight"),
    on: specActions(spec.on, "on"),
    uses: spec.uses == null ? undefined : spec.uses.map(String),
    local: spec.local == null ? undefined : json(spec.local),
    hasRender: typeof spec.render === "function",
  };
}

// Objects become lists of { name, value }, keeping the order they were written in.
function named(map, path) {
  if (map == null) return undefined;
  if (typeof map !== "object" || Array.isArray(map)) throw Error(path + " maps names to values.");
  return Object.entries(map).map(([name, value]) => ({ name, value: String(value) }));
}

function describeProvides(provides) {
  if (provides == null) return undefined;
  if (typeof provides !== "object") throw Error("provides is an object of { kinds, fields, inputs? }.");
  if (provides.kinds == null || provides.fields == null) throw Error("provides needs kinds and fields.");
  return {
    title: provides.title == null ? undefined : String(provides.title),
    summary: provides.summary == null ? undefined : String(provides.summary),
    style: provides.style == null ? undefined : String(provides.style),
    timeline: provides.timeline == null ? undefined : Boolean(provides.timeline),
    parts: Array.isArray(provides.parts) ? provides.parts.map(String) : undefined,
    inputs: named(provides.inputs, "provides.inputs"),
    kinds: named(provides.kinds, "provides.kinds"),
    fields: named(provides.fields, "provides.fields"),
    samples: provides.samples == null ? undefined : json(provides.samples),
  };
}

function padding(value) {
  if (typeof value === "number") return [value, value];
  if (Array.isArray(value) && value.length === 2) return value.map(Number);
  throw Error("padding is a number or [horizontal, vertical].");
}

function action(value, fns) {
  if (typeof value === "function") {
    fns.push(value);
    return { kind: "fn", target: "", index: fns.length - 1 };
  }
  if (typeof value === "string") return { kind: "command", target: value };
  if (value && typeof value.kind === "string") {
    const out = { kind: value.kind, target: String(value.target ?? "") };
    if (value.arg !== undefined) out.arg = json(value.arg);
    return out;
  }
  throw Error("An action is a command name, run(), set(), open(), close(), toggle() or a function.");
}

const stringKeys = [
  "text",
  "icon",
  "label",
  "help",
  "style",
  "align",
  "direction",
  "color",
  "background",
  "hoverBackground",
  "border",
  "drag",
  "weight",
  "truncate",
  "bind",
  "placeholder",
  "src",
  "followEnd",
  "tab",
  "url",
];
const numberKeys = [
  "spacing",
  "size",
  "width",
  "height",
  "badge",
  "minWidth",
  "maxWidth",
  "minHeight",
  "maxHeight",
  "cornerRadius",
  "opacity",
  "lineLimit",
  "value",
  "focusKey",
];
const boolKeys = [
  "grow",
  "enabled",
  "active",
  "hoverGroup",
  "showOnHover",
  "monospaced",
  "autofocus",
  "selectAll",
  "secure",
  "on",
  "indicators",
];
const actionKeys = ["action", "onDrop", "onSubmit", "onChange", "onFocus", "onBlur"];

function menuItem(item, fns) {
  if (item === "divider") return { divider: true };
  if (!item || typeof item !== "object") throw Error('A menu item is { label, action } or "divider".');
  const out = { label: String(item.label ?? "") };
  if (item.icon != null) out.icon = String(item.icon);
  if (item.action != null) out.action = action(item.action, fns);
  if (item.destructive != null) out.destructive = Boolean(item.destructive);
  if (item.enabled != null) out.enabled = Boolean(item.enabled);
  return out;
}

function tree(node, fns) {
  if (node == null || node === false || node === true) return null;
  if (typeof node === "string" || typeof node === "number") return { kind: "text", text: String(node) };
  if (Array.isArray(node)) {
    return { kind: "column", children: node.flat(Infinity).map((child) => tree(child, fns)).filter(Boolean) };
  }
  if (typeof node !== "object" || typeof node.kind !== "string") {
    throw Error("render returned something that isn't a piece.");
  }
  const out = { kind: node.kind };
  for (const key of stringKeys) if (node[key] != null) out[key] = String(node[key]);
  for (const key of numberKeys) {
    const value = Number(node[key]);
    if (node[key] != null && Number.isFinite(value)) out[key] = value;
  }
  for (const key of boolKeys) if (node[key] != null) out[key] = Boolean(node[key]);
  for (const key of actionKeys) if (node[key] != null) out[key] = action(node[key], fns);
  if (node.onKey != null) {
    out.onKey = {};
    for (const [key, value] of Object.entries(node.onKey)) if (value != null) out.onKey[key] = action(value, fns);
  }
  if (node.menu != null) {
    out.menu = [node.menu]
      .flat(Infinity)
      .filter((item) => item != null && item !== false)
      .map((item) => menuItem(item, fns));
  }
  if (node.padding != null) out.padding = padding(node.padding);
  if (node.popover != null) out.popover = [tree(node.popover, fns)].filter(Boolean);
  if (node.dropdown != null && node.dropdown !== false) out.dropdown = [tree(node.dropdown, fns)].filter(Boolean);
  if (node.children != null) {
    out.children = [node.children].flat(Infinity).map((child) => tree(child, fns)).filter(Boolean);
  }
  return out;
}

function render(spec, data, fns) {
  if (typeof spec.render !== "function") {
    if (spec.application || spec.opensAs === "none" || typeof spec.items === "function") return null;
    throw Error("render must be a function.");
  }
  return tree(spec.render(Object.freeze({ ...data.props }), data.state, data.local), fns);
}

function shallowFreeze(value) {
  return value && typeof value === "object" && !Object.isFrozen(value) ? Object.freeze(value) : value;
}

// Parts of the state a component didn't ask for explain how to get them.
function makeState(raw) {
  const state = { ...(raw ?? {}) };
  for (const name of SECTIONS) {
    if (name in state) continue;
    Object.defineProperty(state, name, {
      enumerable: false,
      get() {
        throw Error('state.' + name + ' needs uses: ["' + name + '"] in the component\'s file.');
      },
    });
  }
  return Object.freeze(state);
}

function specFunction(spec, path) {
  const [group, key] = path.split(/\/(.*)/s);
  const found = key === undefined ? spec[group] : (spec[group] ?? {})[key];
  if (typeof found !== "function") throw Error(path + " is no longer a function.");
  return found;
}

onmessage = ({ data }) => {
  // Answers carry the job's number, so the runner can tell them from anything left over from an earlier job.
  const postMessage = (message) => globalThis.postMessage({ ...message, seq: data.seq });
  try {
    const spec = load(data.source);
    const state = makeState(data.state);
    const local = shallowFreeze({ ...(data.local ?? {}) });
    if (data.mode === "describe") {
      postMessage({ value: JSON.stringify(describe(spec)) });
    } else if (data.mode === "render") {
      const conditions = spec.activate
        .filter((item) => item.kind === "when")
        .map((item) => {
          if (typeof item.test !== "function") throw Error("when() takes a function.");
          const result = item.test(state, local);
          if (typeof result !== "boolean") throw Error("A when() function must return true or false.");
          return result;
        });
      const rendered = render(spec, { ...data, state, local }, []);
      let items;
      if (typeof spec.items === "function") {
        const listed = spec.items(Object.freeze({ ...data.props }), state, shallowFreeze({ ...(data.input ?? {}) }), local);
        if (!Array.isArray(listed)) throw Error("items must return a list.");
        items = json(listed);
      }
      const workspace = typeof spec.workspace === "function" && state.pages?.workspace === spec.name
        ? spec.workspace({ ...state.pages, all: state.pages.all.filter(page => !page.internal) }, local, Object.freeze({ ...data.props })) : undefined;
      const arrangements = Object.create(null);
      if (typeof spec.arrange === "function") {
        for (const area of data.input?.$containers ?? []) {
          const plan = spec.arrange(area.children, Object.freeze({ ...data.props }), state, local, Object.freeze(area));
          if (!Array.isArray(plan)) throw Error("arrange must return child frames.");
          arrangements[area.id] = plan;
        }
      }
      postMessage({ value: JSON.stringify({ tree: rendered, conditions, items, workspace, arrangements }) });
    } else {
      let fn;
      if (data.path != null) {
        fn = specFunction(spec, data.path);
      } else {
        const fns = [];
        // Recreate the closures behind the displayed rows, even if browser
        // state has already moved on. The callback itself sees current state.
        const snapshot = data.snapshot;
        render(spec, { ...snapshot, state: makeState(snapshot.state), local: shallowFreeze(snapshot.local) }, fns);
        fn = fns[data.index];
        if (typeof fn !== "function") throw Error("That button's function no longer exists.");
      }
      const commands = [];
      const now = { ...local };
      const push = (kind, target, arg) => {
        const out = { kind, target: target == null ? "" : String(target) };
        if (arg !== undefined) out.arg = json(arg);
        commands.push(out);
      };
      const setOne = (key, value) => {
        now[key] = value;
        push("set", key, value);
      };
      const aria = {
        ...makeSDK(push),
        open: (name) => push("open", name),
        close: (name) => push("close", name),
        toggle: (name) => push("toggle", name),
        run: (command, arg) => push("command", command, arg),
        openAddress: (address) => push("openAddress", address),
        navigate: (address) => push("navigate", address),
        set: (key, value) => {
          if (key && typeof key === "object") {
            for (const [k, v] of Object.entries(key)) setOne(k, v);
          } else {
            setOne(String(key), value);
          }
        },
        find: (query, options = {}) =>
          push("command", "find", { query: String(query ?? ""), backwards: Boolean(options.backwards) }),
        copy: (text) => push("command", "copy", String(text ?? "")),
      };
      fn(
        aria,
        state,
        now,
        data.event === undefined ? null : data.event,
        Object.freeze({ ...(data.props ?? {}) }),
        Object.freeze({ ...(data.input ?? {}) }),
        data.keyItem ?? null
      );
      postMessage({ value: JSON.stringify(commands) });
    }
  } catch (error) {
    postMessage({ error: String(error) });
  }
};

postMessage({ ready: true });
