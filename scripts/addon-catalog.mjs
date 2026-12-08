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
  // Like the app, only service add-ons are evaluated; components may touch \`sdk\` and other globals at load.
  if (!source.includes("defineAddon")) {
    if (!/defineComponent\s*\(/.test(source)) fail(`${fileName} doesn’t call defineAddon(...) or defineComponent(...)`);
    const field = (key) => source.match(new RegExp(`^\\s*${key}:\\s*"([^"]+)"`, "m"))?.[1];
    return { kind: "component", name: field("name"), version: field("version") || "1.0.0", title: field("title"),
             provides: {}, requires: {}, optionalRequires: {}, permissions: [] };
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

// Contracts add-ons bundled in the app provide. Aria no longer bundles any, so this is normally empty.
function coreContracts() {
  const dir = path.join(panelDefaults, "Addons");
  const contracts = new Set();
  if (!fs.existsSync(dir)) return contracts;
  for (const file of jsFiles(dir)) {
    for (const contract of Object.keys(probe(fs.readFileSync(path.join(dir, file), "utf8"), file).provides)) {
      contracts.add(contract);
    }
  }
  return contracts;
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
  const defaultMinAppVersion = features.minAppVersion || "1.0.0";
  const overrides = features.fileOverrides || {};

  const files = jsFiles(addonsDir);
  const provided = new Map();
  const requirements = [];
  const entries = files.map((file) => {
    if (!FILE_NAME.test(file)) fail(`${file}: invalid file name`);
    const data = fs.readFileSync(path.join(addonsDir, file));
    const manifest = probe(data.toString("utf8"), file);
    for (const contract of Object.keys(manifest.provides)) {
      if (provided.has(contract)) fail(`${file} and ${provided.get(contract)} both provide ${contract}`);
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
    ids.add(feature.id);
    for (const file of feature.files || []) {
      if (!files.includes(file)) fail(`feature ${feature.id} lists ${file}, which isn’t in Addons/`);
      listed.add(file);
    }
  }
  const core = coreContracts();
  for (const [file, contract] of requirements) {
    if (!provided.has(contract) && !core.has(contract)) {
      fail(`${file} requires ${contract}, which neither the app nor the catalog provides`);
    }
  }
  for (const file of files.filter((f) => !listed.has(f))) {
    console.warn(`warning: ${file} isn’t part of any feature; it can only be installed as a dependency`);
  }

  const text = stableStringify({ schema: 1, features: features.features, files: entries }) + "\n";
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

const commands = { keygen, build, verify };
const command = commands[process.argv[2]];
if (!command) {
  console.log("usage: node scripts/addon-catalog.mjs keygen|build|verify");
  process.exit(2);
}
command();
