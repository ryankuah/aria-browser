#!/usr/bin/env node
// Builds, signs and verifies Aria's add-on catalog (`Addons/catalog.json`).
//
//   node scripts/addon-catalog.mjs keygen   # once: creates the signing key, prints the public key for Info.plist
//   node scripts/addon-catalog.mjs build    # after editing Addons/: regenerates and signs the catalog
//   node scripts/addon-catalog.mjs verify   # checks signatures and file hashes (run before pushing)
//
// The Ed25519 private key (base64 of the 32-byte seed) is read from $ARIA_ADDON_CATALOG_KEY, or
// signing/addon-catalog-ed25519.key (gitignored). `build` also copies the signed catalog into the app
// bundle as `catalog-snapshot.json`, so the setup screen can list features before the network is reachable.

import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const addonsDir = path.join(root, "Addons");
const featuresPath = path.join(addonsDir, "features.json");
const catalogPath = path.join(addonsDir, "catalog.json");
const signaturePath = catalogPath + ".sig";
const panelDefaults = path.join(root, "Browser/Resources/PanelDefaults");
const snapshotPath = path.join(panelDefaults, "catalog-snapshot.json");
const snapshotSignaturePath = snapshotPath + ".sig";
const infoPlistPath = path.join(root, "Browser/Info.plist");
const keyPath = process.env.ARIA_ADDON_CATALOG_KEY || path.join(root, "signing/addon-catalog-ed25519.key");
const FILE_NAME = /^[A-Za-z0-9_-]+\.js$/;
const PKCS8_ED25519_PREFIX = Buffer.from("302e020100300506032b657004220420", "hex");

function fail(message) {
  console.error(`error: ${message}`);
  process.exit(1);
}

const sha256 = (data) => crypto.createHash("sha256").update(data).digest("hex");
const readJSON = (file) => {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch (error) {
    fail(`couldn’t read ${path.relative(root, file)}: ${error.message}`);
  }
};
const jsFiles = (dir) => fs.readdirSync(dir).filter((f) => f.endsWith(".js")).sort();

/** Evaluates an add-on file with stub defineAddon/defineComponent and returns its manifest. */
function probe(source, fileName) {
  // Read exactly the declarations that the worker exposes, including UI services
  // and site scripts. Never embed executable source or property values in the catalog.
  if (!source.includes("defineAddon")) {
    const worker = vm.createContext({ onmessage: null, source, postMessage: undefined });
    const prelude = fs.readFileSync(path.join(panelDefaults, "sandbox-prelude.js"), "utf8");
    vm.runInContext("let answer; postMessage = r => { answer = r }; \n" + prelude +
      '\nonmessage({data:{seq:1,mode:"describe",source}});', worker, { filename: fileName, timeout: 2000 });
    const result = vm.runInContext("answer", worker);
    if (!result?.value || result.error) fail(fileName + ": " + (result?.error || "Missing UI description"));
    const spec = JSON.parse(result.value);
    const permissions = (spec.uses || []).map(section => "ui:" + section);
    if (spec.pageScripts?.length) permissions.push("site-scripts");
    if (spec.application) permissions.push("offline-app");
    return { kind: "component", name: spec.name,
             shortcuts: [...Object.keys(spec.keys ?? {}), ...spec.activate.filter(a => a.kind === "shortcut").map(a => a.keys)],
             version: spec.version || "1.0.0", title: spec.title,
             provides: {}, requires: spec.services || {}, optionalRequires: {}, permissions };
  }
  const body = source.replace(/^\s*export\s+default\s+/m, "return ");
  const sandbox = {
    defineAddon: (spec) => ({ __kind: "addon", spec }),
    defineComponent: (spec) => ({ __kind: "component", spec }),
  };
  let result;
  try {
    result = vm.runInNewContext(`"use strict";(function(){\n${body}\n})()`, sandbox, { filename: fileName, timeout: 2000 });
  } catch (error) {
    fail(`${fileName}: ${error.message}`);
  }
  if (!result || !result.__kind) fail(`${fileName} doesn’t export defineAddon(...) or defineComponent(...)`);
  const s = result.spec || {};
  const strings = (value) => Object.fromEntries(Object.entries(value || {}).filter(([, v]) => typeof v === "string"));
  return {
    kind: result.__kind,
    name: typeof s.name === "string" ? s.name : undefined,
    version: typeof s.version === "string" ? s.version : "1.0.0",
    title: typeof s.title === "string" ? s.title : undefined,
    provides: result.__kind === "addon" ? strings(s.provides) : {},
    requires: strings(s.requires),
    optionalRequires: strings(s.optionalRequires),
    permissions: Array.isArray(s.permissions) ? s.permissions.filter((p) => typeof p === "string") : [],
  };
}

function loadPrivateKey() {
  let seed;
  try {
    seed = Buffer.from(fs.readFileSync(keyPath, "utf8").trim(), "base64");
  } catch {
    fail(`no signing key at ${keyPath}. Run \`node scripts/addon-catalog.mjs keygen\` or set ARIA_ADDON_CATALOG_KEY.`);
  }
  if (seed.length !== 32) fail(`${keyPath} isn’t a base64 Ed25519 seed`);
  return crypto.createPrivateKey({ key: Buffer.concat([PKCS8_ED25519_PREFIX, seed]), format: "der", type: "pkcs8" });
}

function rawPublicKey(key) {
  const jwk = crypto.createPublicKey(key).export({ format: "jwk" });
  return Buffer.from(jwk.x, "base64url");
}

function plistPublicKey() {
  const plist = fs.readFileSync(infoPlistPath, "utf8");
  const match = plist.match(/<key>AriaAddonCatalogPublicKey<\/key>\s*<string>([^<]+)<\/string>/);
  if (!match) fail("Browser/Info.plist has no AriaAddonCatalogPublicKey");
  const raw = Buffer.from(match[1].trim(), "base64");
  if (raw.length !== 32) fail("AriaAddonCatalogPublicKey isn’t a base64 Ed25519 public key");
  return crypto.createPublicKey({ key: { kty: "OKP", crv: "Ed25519", x: raw.toString("base64url") }, format: "jwk" });
}

function keygen() {
  if (fs.existsSync(keyPath)) {
    fail(`${keyPath} already exists. Installed copies of Aria reject catalogs signed with a different key, so it isn’t replaced automatically.`);
  }
  const seed = crypto.randomBytes(32);
  fs.mkdirSync(path.dirname(keyPath), { recursive: true });
  fs.writeFileSync(keyPath, seed.toString("base64") + "\n", { mode: 0o600 });
  const key = crypto.createPrivateKey({ key: Buffer.concat([PKCS8_ED25519_PREFIX, seed]), format: "der", type: "pkcs8" });
  console.log(`Private key: ${keyPath} (keep a secure backup)`);
  console.log("Public key for Info.plist AriaAddonCatalogPublicKey:");
  console.log(rawPublicKey(key).toString("base64"));
}

/** JSON with sorted keys, so rebuilding unchanged files produces identical bytes. */
function stableStringify(value, indent = 0) {
  const pad = "  ".repeat(indent + 1);
  const end = "  ".repeat(indent);
  if (Array.isArray(value)) {
    if (value.length === 0) return "[]";
    return `[\n${value.map((v) => pad + stableStringify(v, indent + 1)).join(",\n")}\n${end}]`;
  }
  if (value && typeof value === "object") {
    const keys = Object.keys(value).filter((k) => value[k] !== undefined).sort();
    if (keys.length === 0) return "{}";
    return `{\n${keys.map((k) => `${pad}${JSON.stringify(k)}: ${stableStringify(value[k], indent + 1)}`).join(",\n")}\n${end}}`;
  }
  return JSON.stringify(value);
}

function build() {
  const features = readJSON(featuresPath);
  if (!Array.isArray(features.features)) fail("features.json has no features");
  if (features.schema !== 3) fail("Expected package catalog schema 3");
  const defaultMinAppVersion = features.minAppVersion;
  const overrides = features.fileOverrides || {};

  const files = jsFiles(addonsDir);
  const provided = new Map();
  const requirements = [];
  const shortcuts = new Map();
  const entries = files.map((file) => {
    if (!FILE_NAME.test(file)) fail(`${file}: invalid file name`);
    const data = fs.readFileSync(path.join(addonsDir, file));
    const manifest = probe(data.toString("utf8"), file);
    shortcuts.set(file, manifest.shortcuts ?? []);
    for (const contract of Object.keys(manifest.provides)) {
      // Multiple candidates are legitimate. Only the profile can select a provider.
      provided.set(contract, file);
    }
    for (const contract of Object.keys(manifest.requires)) requirements.push([file, contract]);
    return {
      name: file,
      kind: manifest.kind,
      addonName: manifest.name,
      title: manifest.title || manifest.name || file,
      version: manifest.version,
      sha256: sha256(data),
      size: data.length,
      minAppVersion: overrides[file]?.minAppVersion || defaultMinAppVersion,
      provides: manifest.provides,
      requires: manifest.requires,
      optionalRequires: manifest.optionalRequires,
      permissions: manifest.permissions,
    };
  });

  const ids = new Set();
  const listed = new Set();
  for (const feature of features.features) {
    if (!feature.id || ids.has(feature.id)) fail(`feature ids must be unique and non-empty (${feature.id})`);
    if (!/^[a-zA-Z][a-zA-Z0-9.-]*$/.test(feature.id) || !/^\d+\.\d+\.\d+$/.test(feature.version) || !feature.files?.length) fail("Invalid package " + feature.id);
    ids.add(feature.id);
    for (const file of feature.files || []) {
      if (!files.includes(file)) fail(`feature ${feature.id} lists ${file}, which isn’t in Addons/`);
      if (listed.has(file)) fail("More than one owner for " + file);
      listed.add(file);
    }
  }
  const resolved = new Set();
  function visit(id, stack) {
    if (resolved.has(id)) return;
    const pkg = features.features.find(feature => feature.id === id);
    if (!pkg || stack.includes(id)) fail("Invalid package dependency " + [...stack, id].join(" → "));
    for (const dep of pkg.dependencies || []) visit(dep, [...stack, id]);
    resolved.add(id);
  }
  for (const id of ids) visit(id, []);
  const systems = new Set();
  for (const system of features.systems) {
    const members = features.features.filter(f => f.system === system.id);
    const defaults = system.starter ?? members.filter(f => f.recommended).map(f => f.id);
    if (!system.id || !system.title || !system.icon || !system.summary || systems.has(system.id) ||
        !defaults.length || defaults.some(id => !members.some(f => f.id === id))) fail("Invalid system " + system.id);
    systems.add(system.id);
  }
  for (const feature of features.features) {
    if (!Array.isArray(feature.usage) || !feature.usage.length) fail("Missing usage for " + feature.id);
    const declared = new Set(feature.files.flatMap(file => shortcuts.get(file)));
    for (const tip of feature.usage) {
      if (!tip.text || (tip.when && (!ids.has(tip.when) || tip.when === feature.id))) fail("Invalid tip for " + feature.id);
      for (const key of tip.keys ?? []) {
        if (!declared.delete(key)) fail("Unknown or repeated shortcut " + key + " for " + feature.id);
      }
    }
    if (declared.size) fail("Undocumented shortcuts for " + feature.id + ": " + [...declared].join(", "));
    if (feature.system && (!systems.has(feature.system) || feature.requiredForSetup)) fail("Invalid system for " + feature.id);
    if (feature.splitFrom && !ids.has(feature.splitFrom)) fail("Unknown original package for " + feature.id);
    if (feature.providerFor && !entries.some(file => feature.files.includes(file.name) && file.provides[feature.providerFor])) {
      fail("Missing provider for " + feature.providerFor);
    }
  }
  const styleIds = new Set();
  for (const style of features.styles ?? []) {
    if (!style.id || style.id === "minimal" || styleIds.has(style.id)) fail("Invalid or duplicate shell id");
    if (!entries.some((item) => item.name === style.layout && item.kind === "component")) fail("Missing shell " + style.layout);
    if (style.preview) {
      const { position, ...slots } = style.preview;
      if (!["top", "leading", "trailing"].includes(position) || Object.values(slots).some(id => !ids.has(id))) {
        fail("Invalid preview for " + style.id);
      }
    }
    styleIds.add(style.id);
    if (listed.has(style.layout)) fail("More than one owner for " + style.layout);
    listed.add(style.layout);
  }
  for (const [file, contract] of requirements) {
    if (!provided.has(contract) && !contract.startsWith("browser.")) {
      fail(`${file} requires ${contract}, which neither the app nor the catalog provides`);
    }
  }
  for (const file of files.filter((f) => !listed.has(f))) {
    fail("Unowned file " + file);
  }

  const text = stableStringify({ schema: 3, systems: features.systems, features: features.features, styles: features.styles, files: entries }) + "\n";
  const signature = crypto.sign(null, Buffer.from(text), loadPrivateKey()).toString("base64") + "\n";
  for (const [file, contents] of [[catalogPath, text], [signaturePath, signature], [snapshotPath, text], [snapshotSignaturePath, signature]]) {
    fs.writeFileSync(file, contents);
  }
  console.log(`Signed catalog: ${entries.length} files, ${features.features.length} features → Addons/catalog.json and the app snapshot`);
}

function verify() {
  const key = plistPublicKey();
  for (const [file, sigFile] of [[catalogPath, signaturePath], [snapshotPath, snapshotSignaturePath]]) {
    let ok = false;
    try {
      ok = crypto.verify(null, fs.readFileSync(file), key, Buffer.from(fs.readFileSync(sigFile, "utf8").trim(), "base64"));
    } catch {}
    if (!ok) fail(`${path.relative(root, file)} isn’t signed by the key in Info.plist. Run \`node scripts/addon-catalog.mjs build\`.`);
  }
  if (!fs.readFileSync(catalogPath).equals(fs.readFileSync(snapshotPath))) {
    fail("the app’s catalog snapshot differs from Addons/catalog.json. Run `node scripts/addon-catalog.mjs build`.");
  }
  const catalog = readJSON(catalogPath);
  const source = readJSON(featuresPath);
  for (const key of ["systems", "features", "styles"]) {
    if (stableStringify(source[key]) !== stableStringify(catalog[key])) fail("Rebuild the catalog after editing " + key);
  }
  for (const entry of catalog.files) {
    const file = path.join(addonsDir, entry.name);
    if (!fs.existsSync(file) || sha256(fs.readFileSync(file)) !== entry.sha256) {
      fail(`${entry.name} changed since the catalog was built. Run \`node scripts/addon-catalog.mjs build\`.`);
    }
  }
  const catalogued = catalog.files.map((e) => e.name).sort().join(",");
  if (catalogued !== jsFiles(addonsDir).join(",")) {
    fail("Addons/ and the catalog list different files. Run `node scripts/addon-catalog.mjs build`.");
  }
  console.log(`Catalog OK: ${catalog.files.length} files verified`);
}

// Authoring command only. Like build(), it executes the author's declarations.
// Never execute a recipient's code to generate a review preview.
function fork() {
  verify();
  const [parent, edits, id, output] = process.argv.slice(3);
  const catalog = readJSON(catalogPath);
  const base = catalog.features.find(f => f.id === parent);
  if (!base || !edits || !output || !/^[a-zA-Z][a-zA-Z0-9.-]*$/.test(id) ||
      catalog.features.some(f => f.id === id) || fs.existsSync(output)) {
    fail("fork <signed feature id> <your edits folder> <new id> <new output folder>");
  }
  const changed = jsFiles(edits);
  if (!changed.length || changed.some(name => !base.files.includes(name))) fail("Expected edits to this feature's files only.");
  const files = new Map();
  const before = {}, hashes = {}, permissions = {}, requires = {};
  let patch = "";
  for (const name of base.files) {
    const original = path.join(addonsDir, name);
    const source = changed.includes(name) ? path.join(edits, name) : original;
    const info = fs.lstatSync(source);
    if (!info.isFile() || info.size > 4194304) fail("Expected an ordinary package file for " + name);
    const data = fs.readFileSync(source);
    const text = new TextDecoder("utf-8", { fatal: true }).decode(data);
    if (text.includes("\0")) fail("Expected JavaScript source in " + name);
    const spec = probe(text, name);
    before[name] = catalog.files.find(f => f.name === name).sha256;
    hashes[name] = sha256(data);
    permissions[name] = spec.permissions;
    requires[name] = spec.requires;
    files.set(name, data);
    if (before[name] !== hashes[name]) {
      const diff = spawnSync("diff", ["-u", original, "-"], { input: data, encoding: "utf8", maxBuffer: 16 * 1024 * 1024 });
      if (diff.status !== 1 || !diff.stdout.startsWith("--- ")) fail("Cannot compare " + name);
      patch += "--- a/" + name + "\n+++ b/" + name + "\n" + diff.stdout.split("\n").slice(2).join("\n");
    }
  }
  if (!patch) fail("No changes to share.");
  const manifest = { schema: 3, id, title: base.title + " (" + id + ")", version: "1.0.0", files: base.files,
    fork: { signed: false, parent: "aria." + base.id, version: base.version, base: before, hashes, permissions, requires } };
  fs.mkdirSync(output);
  for (const [name, data] of files) fs.writeFileSync(path.join(output, name), data, { flag: "wx" });
  fs.writeFileSync(path.join(output, "changes.patch"), patch, { flag: "wx" });
  fs.writeFileSync(path.join(output, "manifest.json"), stableStringify(manifest) + "\n", { flag: "wx" });
  console.log("Created unsigned local package " + id + ". Review the source before approval.");
}

const commands = { keygen, build, verify, fork };
const command = commands[process.argv[2]];
if (!command) {
  console.log("usage: node scripts/addon-catalog.mjs keygen|build|verify|fork");
  process.exit(2);
}
command();
