// Verify the reviewed Aria 3 kernel and SDK independently of the package catalog.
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
  [/\b(?:WebPages|NotesStore|Notebook|VaultLauncher|HistoryReplica|ResearchSyncButton|NoteButton|NavigationControls|PasswordManager)\b/, "hardcoded package export"],
  [/\b(?:importState|tabId|isBundled|isFromSafeModeBundle|migrateIfNeeded|setAccent|importCredentialDocuments)\b/, "removed API or compatibility path"],
  [/private static let (autofill|video) = #"""/, "embedded alternative detector"],
];
const record = process.argv.includes("--record");
const digest = createHash("sha256");
const inventory = JSON.parse(fs.readFileSync("Addons/catalog.json", "utf8"));
if (inventory.schema !== 3) throw Error("Expected package schema 3");
const featureFiles = new Set(inventory.files.map(f => f.name));
for (const file of entries.sort()) {
  if (featureFiles.has(path.basename(file))) throw Error("Feature in native target: " + file);
  const data = fs.readFileSync(file);
  if (/\.(?:swift|js|ts)$/.test(file)) {
    for (const [re, message] of banned) if (re.test(data.toString("utf8"))) throw Error(file + ": " + message);
  }
  digest.update(file + "\0").update(createHash("sha256").update(data).digest());
}
const hash = digest.digest("hex");
if (record) {
  fs.writeFileSync("tests/core.sha256", hash + "\n");
  console.log("Recorded Aria 3 kernel and SDK " + hash);
} else {
  if (fs.readFileSync("tests/core.sha256", "utf8").trim() !== hash) throw Error("The reviewed kernel or SDK changed.");
  console.log("Verified Aria 3 kernel and SDK " + hash);
}

// Optional artifact check. Detect accidental resource inclusion even when a
// project build phase obtains the JavaScript from outside Browser/.
for (const arg of process.argv.slice(2).filter(arg => arg.startsWith("--app="))) {
  const resources = path.join(arg.slice(6), "Contents/Resources");
  const actual = fs.readdirSync(resources, { recursive: true }).filter(file => file.endsWith(".js"));
  if (actual.length !== 1 || actual[0] !== "PanelDefaults/sandbox-prelude.js") {
    throw Error("Unexpected scripts in " + resources + ": " + actual.join(", "));
  }
  for (const file of ["sandbox-prelude.js", "aria.d.ts", "catalog-snapshot.json", "catalog-snapshot.json.sig"]) {
    const source = fs.readFileSync(path.join("Browser/Resources/PanelDefaults", file));
    if (!fs.readFileSync(path.join(resources, "PanelDefaults", file)).equals(source)) {
      throw Error("Bundled SDK or catalog differs from this checkout: " + file);
    }
  }
  console.log("Verified package-free resources in " + arg.slice(6));
}
