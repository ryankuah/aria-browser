// Compare the native application + UI runtime with the baseline taken before building packages.
// The catalog snapshot is signed generated discovery data. It contains no executable code.
import fs from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";

process.chdir(fileURLToPath(new URL("..", import.meta.url)));
const excluded = new Set(["catalog-snapshot.json", "catalog-snapshot.json.sig", ".DS_Store"]);
const entries = fs.readdirSync("Browser", { recursive: true })
  .filter((file) => !excluded.has(path.basename(file)))
  .map((file) => path.join("Browser", file))
  .filter((file) => fs.statSync(file).isFile());
entries.push("Browser.xcodeproj/project.pbxproj", "scripts/addon-catalog.mjs");
const banned = [
  [/\b(BrowserTab|AddonServiceBridge|selectedTabID|visibleTabs)\b/, "second page model or fallback store"],
  [/state\.tabs\b|\btabs:\s*Object\.freeze\(|interface TabsAPI/, "private tab projection"],
  [/\b(?:PageTabs|SavedSites|TabMatches|BookmarkMatches|HistoryMatches|SplitView|WorkbenchShell|PageCanvas|DownloadShelf|ReferenceDesk|TemporaryPages|TemporaryCards|PageStacks|ActivityFeed|Follower|PageTree|AdaptivePair|CompareGrid|LinkPeek|ClosedMatches|ShelfMatches|QuickSettings|CredentialPanel|Spaces|SpaceSwitcher|SpaceTemplates|RecentSpaces|AlphabeticalBookmarks)\b/, "dependency on optional UX"],
];
const record = process.argv.includes("--record");
const corrections = record ? {} : JSON.parse(fs.readFileSync("tests/core-corrections.json", "utf8"));
// Keep the requested service architecture change separate from the earlier
// package migration fixes. Walk both changes backwards to verify the freeze.
const upgrade = record ? {} : JSON.parse(fs.readFileSync("tests/service-upgrade.json", "utf8"));
const baseline = createHash("sha256");
const digest = createHash("sha256");
for (const file of Object.keys({ ...corrections, ...upgrade })) {
  if (!entries.includes(file)) throw Error("Unknown corrected file " + file);
}
for (const file of entries.sort()) {
  const data = fs.readFileSync(file);
  if (/\.(?:swift|js|ts)$/.test(file)) {
    const source = data.toString("utf8").replace(/\/\/ Only the importer knows[^]*?\n        } else \{/, "");
    for (const [re, message] of banned) if (re.test(source)) throw Error(file + ": " + message);
  }
  const actual = createHash("sha256").update(data).digest();
  let earlier = actual.toString("hex");
  for (const stage of [upgrade, corrections]) {
    const change = stage[file];
    if (!change) continue;
    if (!change.reason || (change.before !== null && !/^[0-9a-f]{64}$/.test(change.before)) ||
        change.before === change.after || earlier !== change.after) {
      throw Error("Unrecorded platform change in " + file);
    }
    earlier = change.before;
  }
  if (earlier !== null) baseline.update(file + "\0").update(Buffer.from(earlier, "hex"));
  digest.update(file + "\0").update(actual);
}
const hash = digest.digest("hex");
if (record) {
  fs.writeFileSync("tests/core.sha256", hash + "\n");
  fs.writeFileSync("tests/core-corrections.json", "{}\n");
  fs.writeFileSync("tests/service-upgrade.json", "{}\n");
  console.log("Recorded core baseline " + hash);
} else {
  if (fs.readFileSync("tests/core.sha256", "utf8").trim() !== baseline.digest("hex")) {
    throw Error("The native application or SDK changed outside the reviewed corrections.");
  }
  console.log("Verified original freeze, %d corrected files, %d service upgrade files.", Object.keys(corrections).length, Object.keys(upgrade).length);
  console.log("Verified core " + hash);
}
