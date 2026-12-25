// Types for Aria's add-on files (UI components and service add-ons).
// Aria rewrites this file on launch so it always matches the app.
//
// Both UI components (`defineComponent`) and service add-ons (`defineAddon`) live in Addons/.
// Aria installs them from its add-on catalog when you choose features, and never updates or
// overwrites your add-on files on its own.
//
// The basic controls (Button, Text, Field, Picker and Divider) are drawn by Aria itself. A component
// file with one of those names replaces it everywhere it's placed, using the same props; remove the
// file to get the native control back.
//
// Start each file in Addons/ with:
//   // @ts-check
//   /// <reference path="../aria.d.ts" />
//
// A file can define helper functions and constants above `export default`.

type JSONValue = string | number | boolean | null;
type JSONData = JSONValue | readonly JSONData[] | { readonly [key: string]: JSONData };

// MARK: Props

interface PropOptions {
  /** The label shown in the layout editor. Defaults to the prop's name. */
  label?: string;
}

interface PropDeclaration<T extends JSONValue> {
  readonly kind: "number" | "choice" | "toggle" | "text";
  readonly default: T;
}

/** Declares a prop. Each kind becomes a control in the layout editor's inspector. */
declare const prop: {
  /** A slider with a number field. */
  number(value?: number, options?: PropOptions & { min?: number; max?: number; step?: number }): PropDeclaration<number>;
  /** A menu of options. */
  choice<T extends string>(options: readonly T[], value?: T, extra?: PropOptions): PropDeclaration<T>;
  /** A switch. */
  toggle(value?: boolean, options?: PropOptions): PropDeclaration<boolean>;
  /** A text field. */
  text(value?: string, options?: PropOptions): PropDeclaration<string>;
};

// MARK: Browser state

/** A token for favicon(): a tab's, a bookmark's, or a history entry's. */
type FaviconToken = string;

interface Bookmark {
  readonly id: string;
  readonly title: string;
  readonly url: string;
  readonly host: string;
  readonly favicon: FaviconToken;
}

interface Download {
  readonly id: string;
  readonly name: string;
  readonly status: "downloading" | "finished" | "failed";
  /** 0 to 1, or null while the size is unknown. */
  readonly progress: number | null;
  readonly receivedBytes: number;
  readonly expectedBytes: number | null;
  readonly speedBytesPerSecond: number | null;
  /** Sizes, speed or where it was saved, written out. */
  readonly detail: string;
  readonly canCancel: boolean;
  readonly canRetry: boolean;
  readonly source: string | null;
}

interface PageFailure {
  readonly title: string;
  readonly message: string;
  readonly detail: string;
  readonly url: string;
  readonly isCertificateError: boolean;
}

/** An action advertised by a page detector add-on for a live detected target. */
interface PageTargetAction {
  readonly id: string;
  readonly title?: string;
  readonly icon?: string;
  readonly value?: string;
  readonly active?: boolean;
  readonly enabled: boolean;
  readonly arg?: JSONData;
}

/** A detected interactive element published by a page detector add-on, keyed by its anchor id. */
interface PageTarget {
  readonly anchor: string;
  readonly id: string;
  readonly detector: string;
  readonly placement: "corner" | "below";
  /** The element's rectangle in the tab's page CSS pixels. */
  readonly rect: { readonly x: number; readonly y: number; readonly width: number; readonly height: number };
  /** Detector-published state (for example speed/muted/paused for a video, or non-secret field metadata). */
  readonly state: Readonly<Record<string, JSONData>>;
  /** Controls advertised by the detector that UI components can invoke via `page.targetAction(...)`. */
  readonly actions: readonly PageTargetAction[];
}

interface PageState {
  /** 1 is actual size. */
  readonly zoom: number;
  readonly zoomText: string;
  /** The zoom, written out, for a moment after it changes. Otherwise null. */
  readonly zoomFlash: string | null;
  readonly security: "none" | "secure" | "local" | "insecure" | "certificateError";
  readonly securityLabel: string;
  /** An SF Symbol for the security state. */
  readonly securityIcon: string;
  /** There is a page to give camera and microphone permissions for. */
  readonly canSetPermissions: boolean;
  readonly camera: boolean;
  readonly microphone: boolean;
  /** The last find in page. `matched` is null before a search. */
  readonly find: { readonly query: string; readonly matched: boolean | null; readonly focus: number };
  /** The page failed to load. */
  readonly failed: boolean;
  /** Failure details when `failed` is true; otherwise null. */
  readonly failure: PageFailure | null;
  /** Live page targets reported by active detector add-ons on the focused page, keyed by anchor id. */
  readonly targets: Readonly<Record<string, PageTarget>>;
}

/** Shared state for address editing across address fields and suggestions. */
interface AddressState {
  readonly editing: boolean;
  readonly mode: "navigate" | "new";
  /** What the address field shows: what was typed, or text an add-on previews with `address.preview`. */
  readonly text: string;
  /** What was typed. Lists that filter by the address read this, so a preview doesn't change their rows. */
  readonly query: string;
  readonly focus: number;
  /** The tab that was active when editing started, or null. */
  readonly pageId: string | null;
}

interface Option {
  readonly id: string;
  readonly label: string;
}

interface SettingsState {
  readonly bezelStyle: string;
  /** The bezel styles this Mac can show. */
  readonly bezelStyles: readonly Option[];
  readonly searchEngine: string;
  readonly searchEngines: readonly Option[];
  readonly isDefaultBrowser: boolean;
  readonly downloadsFolder: string;
}

interface BrowserProfileSummary {
  readonly id: string;
  readonly name: string;
  readonly icon: string;
  readonly accent: string;
  readonly isActive: boolean;
  readonly isDefault: boolean;
}

interface ProfilesState {
  readonly activeId: string;
  readonly activeName: string;
  readonly items: readonly BrowserProfileSummary[];
}

interface DatabaseTable {
  readonly name: string;
  readonly columns: readonly string[];
  readonly rowCount: number;
}

interface DatabaseQueryResult {
  readonly sql: string;
  readonly columns: readonly string[];
  readonly rows: readonly Readonly<Record<string, JSONData>>[];
  readonly rowCount: number;
  readonly truncated: boolean;
  readonly error: string | null;
}

interface DatabaseState {
  /** Absolute path to the browser SQLite database file. */
  readonly path: string;
  /** Home-relative display path to the browser SQLite database file. */
  readonly displayPath: string;
  readonly tables: readonly DatabaseTable[];
  /** Named query results populated by sdk.db.query(id, sql, params?, limit?). */
  readonly queries: Readonly<Record<string, DatabaseQueryResult>>;
  /** Persistent key/value namespaces stored in the `addon_kv` table. */
  readonly kv: Readonly<Record<string, Readonly<Record<string, JSONData>>>>;
  /** Raw key/value rows from the `settings` table. */
  readonly settings: Readonly<Record<string, string>>;
  readonly lastError: string | null;
  readonly lastChanges: number;
}

interface ConsoleMessage {
  readonly id: string;
  readonly level: string;
  readonly source: string;
  readonly message: string;
  readonly url: string | null;
  readonly time: string;
}

interface NoticeAction {
  readonly id: string;
  readonly label: string;
  readonly primary: boolean;
  readonly destructive: boolean;
}

/** A notification from Aria (downloads, permissions) or any add-on via `sdk.notices.show(...)`. */
interface Notice {
  readonly id: string;
  /** "dialog" is a page's alert, confirm or prompt, or a question from Aria; "login" a site asking to sign in. */
  readonly kind: "download" | "permission" | "dialog" | "login" | "custom";
  readonly title: string;
  readonly message: string;
  readonly icon: string;
  readonly status: "info" | "pending" | "success" | "failure";
  readonly progress: number | null;
  readonly downloadId: string | null;
  readonly source: string | null;
  readonly actions: readonly NoticeAction[];
}

interface HistoryVisit {
  readonly id: string;
  readonly title: string;
  readonly url: string;
  readonly displayUrl: string;
  readonly host: string;
  readonly visitedAt: number;
  readonly dateText: string;
  readonly time: string;
  readonly favicon: FaviconToken;
}

interface HistoryNode {
  readonly id: string;
  readonly title: string;
  readonly url: string;
  readonly displayUrl: string;
  readonly host: string;
  readonly visitedAt: number;
  readonly dateText: string;
  readonly time: string;
  readonly favicon: FaviconToken;
  readonly children: readonly HistoryNode[];
}

interface HistoryJourney {
  readonly id: string;
  readonly title: string;
  readonly startedAt: number;
  readonly lastVisitedAt: number;
  readonly dateText: string;
  readonly roots: readonly HistoryNode[];
}

interface HistoryState {
  /** Visits newest first. */
  readonly visits: readonly HistoryVisit[];
  readonly journeys: readonly HistoryJourney[];
}

interface PasswordItem {
  readonly id: string;
  readonly origin: string;
  readonly scheme: string;
  readonly host: string;
  readonly displayHost: string;
  readonly port: number | null;
  readonly username: string;
  readonly updatedAt: number;
  readonly lastUsedAt: number | null;
}

interface PasswordsState {
  /** Exact normalized origin (`scheme://host[:port]`) of the active page, or null. */
  readonly currentOrigin: string | null;
  /** IDs of saved logins whose origin matches `currentOrigin` exactly. */
  readonly matchingIds: readonly string[];
  /** Metadata for all saved logins in the active profile (passwords stay encrypted in the profile's database). */
  readonly items: readonly PasswordItem[];
  readonly lastError: string | null;
}

/** The parts of the state a component names in `uses` to read them. */
type StateSection = "pages" | "address" | "inputs" | "platform" | "session" | "bookmarks" | "downloads" | "history" | "page" | "settings" | "profiles" | "db" | "passwords" | "console" | "notices";

/**
 * What render, when() rules and functions can read. The first group is always
 * there. The rest only when the component lists it in `uses`, so components
 * redraw only when what they read changes; reading one that isn't listed throws.
 */
interface BrowserPage {
  readonly id: string;
  readonly parentId: string | null;
  readonly internal: boolean;
  readonly subtitle: string;
  readonly title: string;
  readonly url: string;
  readonly host: string | null;
  readonly favicon: FaviconToken;
  readonly focused: boolean;
  readonly visible: boolean;
  readonly isLoading: boolean;
  readonly isAudible: boolean;
  readonly isMuted: boolean;
}
interface PagesState {
  /** Live web pages in this window, including bookmarked pages. */
  readonly all: readonly BrowserPage[];
  readonly visible: readonly string[];
  readonly channels: Readonly<Record<string, Readonly<Record<string, JSONData>>>>;
  readonly focused: string | null;
  readonly workspace: string | null;
  readonly workspaces: readonly { name: string; title: string; icon: string; commands: readonly string[] }[];
  /** Scoped to this component and restored with the page. Up to 16 KiB per page and 256 KiB per component. */
  readonly metadata: Readonly<Record<string, JSONData>>;
}
type LinkRules = Partial<Record<string, "source" | "foreground" | "background" | "adjacent">>;
interface WorkspacePlan {
  /** Normalized fractions of the page area. Include the focused page exactly once. */
  panes: readonly { id: string; x: number; y: number; width: number; height: number; movable?: boolean }[];
  links?: LinkRules;
  /** Specific pane to receive links with the adjacent disposition. */
  adjacent?: string;
}
interface BrowserState {
  /** Requires uses: ["pages"]. */
  readonly pages: PagesState;
  readonly pageCount: number;
  readonly session: { recent: readonly {id: string; url: string | null; title: string; position: number}[] };
  readonly platform: { version: number; contracts: Record<string, ServiceDescription>; sections: string[]; events: string[];
    hooks: Record<string, string[]>; routing: Record<string, string>; providers: Record<string, string>;
    components: Record<string, JSONData>[]; services: Record<string, JSONData>[] };
  readonly activeDownloadCount: number;
  /** There is an active tab. */
  readonly hasPage: boolean;
  readonly canGoBack: boolean;
  readonly canGoForward: boolean;
  readonly isLoading: boolean;
  readonly url: string;
  readonly host: string;
  readonly title: string;
  /** A video or other element is fullscreen. Components are hidden meanwhile. */
  readonly isFullscreen: boolean;
  /** The system's: whether macOS is in dark mode, and its accent color as "#RRGGBB". */
  readonly appearance: { readonly dark: boolean; readonly accent: string };

  /** Shared address editing state. Needs uses: ["address"]. */
  readonly address: AddressState;
  /** What's typed into Fields set up as named inputs, by name. Needs uses: ["inputs"]. */
  readonly inputs: Readonly<Record<string, string>>;
  /** Needs uses: ["bookmarks"]. */
  readonly bookmarks: readonly Bookmark[];
  /** Newest first. Needs uses: ["downloads"]. */
  readonly downloads: readonly Download[];
  /** Browsing history visits and journeys. Needs uses: ["history"]. */
  readonly history: HistoryState;
  /** The active page. Needs uses: ["page"]. */
  readonly page: PageState;
  /** Needs uses: ["settings"]. */
  readonly settings: SettingsState;
  /** User profiles and active profile info. Needs uses: ["profiles"]. */
  readonly profiles: ProfilesState;
  /** Browser SQLite database tables, query results, addon KV store, and raw settings. Needs uses: ["db"]. */
  readonly db: DatabaseState;
  /** Saved login metadata; passwords stay encrypted in the profile's database. Needs uses: ["passwords"]. */
  readonly passwords: PasswordsState;
  /** The latest 500 messages. Needs uses: ["console"]. */
  readonly console: readonly ConsoleMessage[];
  /** Needs uses: ["notices"]. */
  readonly notices: readonly Notice[];
  /**
   * For a component placed inside a list item: the row it's drawn for. Each row draws the
   * component again, with its own state, so a button can act on its own download or tab.
   */
  readonly item?: ListRow;
}

/** A component's own state: what it set with set(), over its file's `local`. Cleared when it closes. */
type Local = { readonly [key: string]: JSONData };

// MARK: Actions

/**
 * Commands Aria runs. Those that take an argument are written run("name", arg).
 *
 * Page: back, forward, reload (stops while loading), stop, retry, zoomIn, zoomOut,
 *   resetZoom, copyLink, copy (text), togglePermission ("camera" | "microphone"),
 *   find ({ query, backwards } or the query), findNext, findPrevious, clearFind,
 *   evalPage ({ code, pageId? } or code string; interactive actions only).
 * Pages: newPage, closePage, movePage, focusPage, navigatePage, mutePage, restorePage.
 * Add-ons can register arbitrary namespaced commands with handles.
 * Bookmarks: openBookmark, editBookmark, copyBookmark, removeBookmark (each takes an id).
 * Downloads: openDownload (direct click only), revealDownload, cancelDownload, retryDownload,
 *   copyDownloadPath, copyDownloadSource (each takes an id), openDownloadsFolder.
 * Notices: showNotice (options), dismissNotice (id), respondNotice ({ id, actionId }; direct click only),
 *   setNoticeField ({ id, field, value }: what's typed into a dialog's field), clearNotices.
 * History: refreshHistory (reloads history visits and journeys from disk).
 * Settings: setBezelStyle (id), setSearchEngine (id), makeDefaultBrowser.
 * Console: clearConsole, copyConsole.
 * Windows: settings (optional SettingsSection),
 *   customize (opens Settings -> Layout), openKeybinds.
 * Prompts, pages and panels Aria doesn't draw, which do nothing until an active component `handles` them:
 *   console, editAddress, history, downloads.
 * Lists: moveSelection ({ list, by }), chooseSelection ({ list, otherwise? }: picks the row the arrow keys
 *   are on, else runs `otherwise`), listKey ({ list, key }: a key for the list's provider), setInput ({ name, text }), blurInput (name).
 *
 * Any command can be taken over: see `handles`.
 */
type Command =
  | `${string}.${string}`
  | "useWorkspace" | "openPage" | "pageMetadata" | "closePage" | "focusPage" | "requestService"
  | "back" | "forward" | "reload" | "stop" | "retry" | "zoomIn" | "zoomOut" | "resetZoom" | "copyLink" | "copy"
  | "togglePermission" | "find" | "findNext" | "findPrevious" | "clearFind" | "evalPage" | "pageTargetAction"
  | "newPage" | "closePage" | "reopenPage" | "restorePage" | "movePage" | "navigatePage"
  | "mutePage" | "saveBookmark"
  | "switchProfile" | "openProfiles" | "openKeybinds" | "resetLayout"
  | "refreshDatabase" | "queryDatabase" | "executeDatabase" | "clearDatabaseQuery"
  | "setDatabaseKV" | "removeDatabaseKV" | "clearDatabaseKV" | "setDatabaseSetting" | "openDatabaseFolder"
  | "refreshPasswords" | "savePassword" | "fillPassword" | "copyPassword" | "copyPasswordUsername" | "deletePassword"
  | "openBookmark" | "editBookmark" | "copyBookmark" | "removeBookmark"
  | "openDownload" | "revealDownload" | "cancelDownload" | "retryDownload" | "copyDownloadPath" | "copyDownloadSource"
  | "openDownloadsFolder" | "showNotice" | "dismissNotice" | "respondNotice" | "setNoticeField" | "clearNotices" | "refreshHistory"
  | "setBezelStyle" | "setSearchEngine" | "makeDefaultBrowser"
  | "clearConsole" | "copyConsole" | "history" | "settings" | "customize" | "console" | "editAddress"
  | "typeAddress" | "submitAddress" | "blurAddress" | "endAddress" | "downloads"
  | "moveSelection" | "chooseSelection" | "listKey" | "setInput" | "blurInput";

interface ActionValue {
  readonly kind: "open" | "close" | "toggle" | "command" | "set" | "openAddress" | "navigate";
  readonly target: string;
}

/** Opens a component by name. Leave the name out for the component it's in. */
declare function open(name?: string): ActionValue;
/** Closes a component by name. Leave the name out for the component it's in. */
declare function close(name?: string): ActionValue;
/** Opens a component if it's closed, and closes it if it's open. */
declare function toggle(name?: string): ActionValue;
/** Runs a command with an argument. A bare command name works too, like action: "back". */
declare function run(command: Command, arg?: JSONData): ActionValue;
/** Sets a key of the component's own state. Without a value, it takes the event's: the text typed, say. */
declare function set(key: string, value?: JSONData): ActionValue;
/** Opens an address or search in a new tab. */
declare function openAddress(address: string): ActionValue;
/** Opens an address or search in the active tab. */
declare function navigate(address: string): ActionValue;

// MARK: Aria SDK

interface DownloadsAPI<R> {
  /** Opens a finished download file. Requires a direct pointer click. */
  open(id: string): R;
  /** Reveals a download in Finder. */
  reveal(id: string): R;
  /** Cancels an in-progress download. */
  cancel(id: string): R;
  /** Retries a failed download. */
  retry(id: string): R;
  /** Copies the download's destination path to the clipboard. */
  copyPath(id: string): R;
  /** Copies the download's source URL to the clipboard. */
  copySource(id: string): R;
  /** Opens the downloads folder in Finder. */
  openFolder(): R;
  /** Opens or toggles the active Downloads add-on. */
  toggle(): R;
}

interface HistoryAPI<R> {
  /** Opens the active History add-on (browser://history by default). */
  open(): R;
  /** Reloads browsing history visits and journeys from disk. */
  refresh(limit?: number): R;
}

interface BookmarksAPI<R> {
  save(pageOrSite?: string | {url:string;title?:string}): R;
  open(id: string): R;
  edit(id: string): R;
  copy(id: string): R;
  remove(id: string): R;
}

interface PageAPI<R> {
  navigate(address: string): R;
  back(): R;
  forward(): R;
  reload(): R;
  stop(): R;
  retry(): R;
  zoomIn(): R;
  zoomOut(): R;
  resetZoom(): R;
  copyLink(): R;
  togglePermission(kind: "camera" | "microphone"): R;
  find(query?: string, options?: { backwards?: boolean }): R;
  findNext(): R;
  findPrevious(): R;
  clearFind(): R;
  editAddress(): R;
  /** Evaluates JavaScript in the active tab (or `pageId`). Interactive actions only. */
  eval(code: string | (() => void), pageId?: string): R;
  /** Invokes an action advertised by a page detector on its live target for `anchor`. Direct click only. */
  targetAction(anchor: string, action: string, arg?: JSONData): R;
}

interface ProfilesAPI<R> {
  /** Switches the browser to another profile by id. */
  "switch"(id: string): R;
  /** Opens Settings -> Profiles to manage profiles. */
  open(): R;
}

interface DatabaseAPI<R> {
  /** Reloads table metadata, addon KV entries, and raw settings from `browser.sqlite`. */
  refresh(): R;
  /** Runs a SQL query and stores its result under `state.db.queries[id]`. */
  query(id: string, sql: string, params?: readonly JSONData[], limit?: number): R;
  /** Executes a SQL write statement (`INSERT`/`UPDATE`/`DELETE`/`CREATE`/etc.), optionally re-running a query id. */
  exec(sql: string, params?: readonly JSONData[], refreshQueryId?: string): R;
  /** Removes a cached query result from `state.db.queries`. */
  clearQuery(id: string): R;
  /** Stores a JSON value in the persistent `addon_kv` table under `(namespace, key)`. */
  set(namespace: string, key: string, value: JSONData): R;
  /** Removes a key from the persistent `addon_kv` table. */
  remove(namespace: string, key: string): R;
  /** Deletes all keys for a namespace in the persistent `addon_kv` table. */
  clear(namespace: string): R;
  /** Writes a raw string entry into the `settings` table. */
  setSetting(key: string, value: string): R;
  /** Reveals `browser.sqlite` in Finder. Interactive actions only. */
  openFolder(): R;
}

interface SavePasswordPayload {
  origin: string;
  username?: string;
  password: string;
  usernameFieldName?: string;
  passwordFieldName?: string;
}

interface PasswordsAPI<R> {
  /** Reloads saved login metadata for the active profile. Requires uses: ["passwords"]. */
  refresh(): R;
  /** Saves or updates a login for the exact origin. Requires uses: ["passwords"]. */
  save(payload: SavePasswordPayload): R;
  /** Fills a saved login into the active page if its origin matches exactly. Interactive actions only. */
  fill(id: string): R;
  /** Copies a saved password to the concealed pasteboard. Interactive actions only. */
  copyPassword(id: string): R;
  /** Copies a saved username to the clipboard. Interactive actions only. */
  copyUsername(id: string): R;
  /** Deletes a saved login. Interactive actions only. */
  remove(id: string): R;
}

type SettingsSection = "general" | "addons" | "layout" | "pages" | "keybinds" | "profiles";

interface SettingsAPI<R> {
  open(section?: SettingsSection): R;
  setBezelStyle(id: string): R;
  setSearchEngine(id: string): R;
  makeDefaultBrowser(): R;
}

interface ConsoleAPI<R> {
  toggle(): R;
  clear(): R;
  copy(): R;
}

interface ShowNoticeAction {
  /** Optional identifier (defaults to array index). */
  id?: string;
  label: string;
  primary?: boolean;
  destructive?: boolean;
  /** One or more declarative SDK actions (e.g. `sdk.db.set(...)`, `sdk.pages.openAddress(...)`, `open(...)`). */
  action?: Command | ActionValue | readonly (Command | ActionValue)[];
}

interface ShowNoticeOptions {
  /** Optional deduplication tag; showing another notice with the same id replaces it. */
  id?: string;
  title: string;
  message?: string;
  /** SF Symbol name. Defaults to `"bell.fill"`. */
  icon?: string;
  status?: "info" | "pending" | "success" | "failure";
  /** Auto-dismiss delay in seconds (`0` keeps it open until dismissed; defaults to 5s when no actions are given). */
  duration?: number;
  /** Optional add-on source name displayed or filtered by notice renderers. */
  source?: string;
  actions?: readonly ShowNoticeAction[];
}

interface NoticesAPI<R> {
  /** Displays a notification in `state.notices`. A notification area in the layout shows it as a card. */
  show(options: ShowNoticeOptions | string): R;
  /** Dismisses a notification by id. */
  dismiss(id: string): R;
  /** Triggers an action button on a notification. Requires a direct pointer click. */
  respond(id: string, actionId: string): R;
  /** Clears all active notifications. */
  clear(): R;
}

interface ClipboardAPI<R> {
  copy(text: string): R;
}

interface WindowAPI<R> {
  customize(): R;

}

/**
 * Opens and closes components, by name, or this component when the name is left out.
 * A component that is always open where it's placed, inside a panel that opens on demand,
 * opens and closes with that panel: `sdk.components.toggle()` in the downloads list
 * toggles the Downloads panel around it.
 */
interface ComponentsAPI<R> {
  open(name?: string): R;
  close(name?: string): R;
  toggle(name?: string): R;
}

interface AddressAPI<R> {
  /** Begins editing the current page's address. */
  edit(text?: string): R;
  /** Updates the address text while typing. */
  type(text?: string): R;
  /** Navigates or opens a tab using the typed address. */
  submit(text?: string): R;
  /** Signals that an address field lost keyboard focus. */
  blur(): R;
  /** Ends address editing and closes linked panels. */
  end(): R;
  /** Shows `text` in the address field without changing what was typed, so lists that filter by the
   *  address keep their rows. Typing carries on from the shown text. Leave `text` out to show what was typed. */
  preview(text?: string): R;
}

/**
 * Steers a list from the keyboard, by its name: "list:<Provider>" for a list a component provides,
 * like "list:Suggestions". Every list with that name moves together.
 */
interface ListsAPI<R> {
  /** Moves the highlighted row by `by` rows, wrapping around, and opens the list. */
  move(list: string, by: number): R;
  /** Picks the highlighted row, running its provider's `select`. With no row highlighted it runs
   *  `otherwise`, a command, or picks the first row when there's none. */
  choose(list: string, otherwise?: Command): R;
  /** Sends a key the list doesn't use itself, like "tab", to its provider's `key`. */
  key(list: string, key: string): R;
}

/** Named text that Fields set up as inputs write, and list providers read. */
interface InputsAPI<R> {
  /** Sets an input. Leave `text` out to use the event's: what was typed. */
  set(name: string, text?: string): R;
  /** Signals that a named input field lost keyboard focus and can close its linked panel. */
  blur(name: string): R;
}

/** Structured SDK exposing browser capabilities to add-ons. */
interface AriaSDK<R> {
  /** The service response replaces local[key]. Automatic requests can read state, describe, metadata and contributions. Actions need user input. */
  /** Versioned contract proxy. Replies are written to local[key], defaulting to the contract name. */
  service(contract: string): Record<string, (payload?: JSONData, key?: string) => R>;
  readonly pages: {
    focus(id: string): R;
    open(url: string, background?: boolean, metadata?: JSONData): R;
    openAddress(address: string): R;
    new(address?: string): R;
    close(id?: string): R;
    restore(id: string): R;
    move(id: string, before?: string | null): R;
    navigate(id: string, url: string): R;
    mute(id?: string): R;
    /** Toggle a workspace or pass null for the built-in single pane. */
    workspace(name: string | null, active?: boolean): R;
    metadata(id: string, value: JSONData): R;
  };
  readonly address: AddressAPI<R>;
  readonly lists: ListsAPI<R>;
  readonly inputs: InputsAPI<R>;
  readonly downloads: DownloadsAPI<R>;
  readonly history: HistoryAPI<R>;
  readonly bookmarks: BookmarksAPI<R>;
  readonly page: PageAPI<R>;
  readonly profiles: ProfilesAPI<R>;
  readonly db: DatabaseAPI<R>;
  readonly passwords: PasswordsAPI<R>;
  readonly settings: SettingsAPI<R>;
  readonly console: ConsoleAPI<R>;
  readonly notices: NoticesAPI<R>;
  readonly clipboard: ClipboardAPI<R>;
  readonly window: WindowAPI<R>;
  readonly components: ComponentsAPI<R>;
}

/** Declarative SDK builders returning ActionValues for `action`, `menu`, `handles`, `keys`, `onOpen`, and `onClose`. */
declare const sdk: AriaSDK<ActionValue>;

/** What a function can ask Aria to do. It all happens once the function returns. */
interface Aria extends AriaSDK<void> {
  open(name?: string): void;
  close(name?: string): void;
  toggle(name?: string): void;
  run(command: Command, arg?: JSONData): void;
  openAddress(address: string): void;
  navigate(address: string): void;
  /** Sets one key of the component's own state, or several from an object. */
  set(key: string, value: JSONData): void;
  set(values: { [key: string]: JSONData }): void;
  /** Finds text in the page. find next and previous repeat it. */
  find(query: string, options?: { backwards?: boolean }): void;
  /** Copies text to the clipboard. */
  copy(text: string): void;
}

/**
 * A function the component's file runs when the action happens. `event` is what
 * happened: the text in a text field, what was dropped, or a command's argument.
 */
type ActionFunction = (
  aria: Aria,
  state: BrowserState,
  local: Local,
  event: JSONData,
  props?: Readonly<Record<string, JSONValue>>,
  /** For a list provider's `select` and `key`: the inputs the list reads, by the provider's names. */
  input?: Readonly<Record<string, string>>
) => void;

type Action = Command | ActionValue | ActionFunction;

// MARK: Pieces

/** Colours: "primary", "secondary", "tertiary", "accent", "red", "orange", "yellow", "green",
 *  "blue", "purple", "pink", "gray", "white", "black", "clear" or "#RRGGBB(AA)". Add "/0.2"
 *  for opacity, like "primary/0.08". */
type Color = string;

interface MenuItem {
  label: string;
  /** An SF Symbol name. */
  icon?: string;
  action?: Action;
  destructive?: boolean;
  enabled?: boolean;
}

/** Options every piece takes. */
interface PieceOptions {
  /** Take the leftover space along the row or column this piece is in. */
  grow?: boolean;
  width?: number;
  height?: number;
  minWidth?: number;
  maxWidth?: number;
  minHeight?: number;
  maxHeight?: number;
  /** Space around the piece: one number, or [horizontal, vertical]. */
  padding?: number | [number, number];
  /** Text and icon colour. */
  color?: Color;
  /** A colour, or "glass". */
  background?: Color | "glass";
  /** The background while the pointer is over the piece. */
  hoverBackground?: Color;
  /** A colour for a hairline around the piece. */
  border?: Color;
  /** For the background, border and hover. Defaults to 7. */
  cornerRadius?: number;
  opacity?: number;
  /** Shown when the pointer rests on the piece. */
  help?: string;
  /** Runs when the piece is clicked. Buttons, switches and text fields use it their own way. */
  action?: Action;
  /** A right-click menu. Use "divider" between groups. */
  menu?: (MenuItem | "divider" | null | false)[];
  /** Makes the piece draggable. The text is what a drop receives, like "tab:" + tab.id. */
  drag?: string;
  /** Accepts drops. The event is the dropped text: another piece's `drag`, a link, or text. */
  onDrop?: Action;
  /** Tracks the pointer, for pieces inside marked showOnHover. */
  hoverGroup?: boolean;
  /** Shown only while the pointer is over the nearest hoverGroup around it. */
  showOnHover?: boolean;
  /**
   * A floating panel under this piece, as wide as it, drawn above the page and other components.
   * It shows whenever it's given, so return it only while it should be open, like suggestions
   * while an address field is being edited. Give it its own background, such as "glass".
   */
  dropdown?: Child;
}

interface Piece {
  readonly kind: string;
}

type Child = Piece | string | number | null | undefined | false | Child[];

interface StackOptions extends PieceOptions {
  /** Space between children. Defaults to 8. */
  spacing?: number;
  /** Columns: "leading", "center" or "trailing". Rows: "top", "center" or "bottom". */
  align?: "leading" | "center" | "trailing" | "top" | "bottom";
}

interface TextOptions extends PieceOptions {
  style?: "body" | "title" | "caption" | "secondary";
  /** A point size. It overrides the style's. */
  size?: number;
  weight?: "light" | "regular" | "medium" | "semibold" | "bold" | "heavy";
  lineLimit?: number;
  /** Where long text is cut. Defaults to "tail". */
  truncate?: "head" | "middle" | "tail";
  /** Digits line up, for numbers that change. */
  monospaced?: boolean;
}

interface ButtonOptions extends PieceOptions {
  /** An SF Symbol name. */
  icon?: string;
  label?: string;
  weight?: TextOptions["weight"];
  enabled?: boolean;
  /** Show the button as pressed. Buttons that toggle an open component do this themselves. */
  active?: boolean;
  /** A number shown in the corner when it's above zero. */
  badge?: number;
  /** The icon's size. */
  size?: number;
  /** More to draw in the button, after its icon and label. */
  children?: Child[];
  /** Shown hanging from the button while it's pressed, in a system popover. Clicking elsewhere closes it. */
  popover?: Child;
}

/** Key names onKey takes. */
type FieldKey = "up" | "down" | "escape" | "tab" | "shift+tab" | "shift+enter";

interface TextFieldOptions extends PieceOptions {
  /** The key of the component's own state that holds the text. Defaults to "text". */
  bind?: string;
  /** Controlled text value driven by browser state instead of local state. */
  text?: string;
  /** Incrementing token that requests keyboard focus (and selects all when `selectAll` is true). */
  focusKey?: number;
  placeholder?: string;
  /** A point size. Defaults to 13. */
  size?: number;
  weight?: TextOptions["weight"];
  /** Focus the field when it appears. */
  autofocus?: boolean;
  /** Select its text when it appears. */
  selectAll?: boolean;
  /** Mask characters as a password field (`SecureField`). */
  secure?: boolean;
  enabled?: boolean;
  /** Runs on Return. The event is the text. */
  onSubmit?: Action;
  /** Runs as the text changes. The event is the text. */
  onChange?: Action;
  /** Runs on keys the field would otherwise keep. The event is the text. */
  onKey?: Partial<Record<FieldKey, Action>>;
  /** Runs when the field gains keyboard focus. The event is the text. */
  onFocus?: Action;
  /**
   * Runs when the field loses keyboard focus, or disappears while focused. A click in the field's
   * own dropdown finishes first. The event is the text.
   */
  onBlur?: Action;
}

/** Children side by side. */
declare function row(children: Child[], options?: StackOptions): Piece;
/** Children top to bottom. They take the column's full width. */
declare function column(children: Child[], options?: StackOptions): Piece;
/** Children on top of each other, the first at the back. `align` places them. */
declare function layers(children: Child[], options?: StackOptions): Piece;
/** Children in a column, or a row with direction: "row", that scrolls when they don't fit. */
/** Supply a changing followEnd token to scroll to the newest entry. */
declare function scroll(children: Child[], options?: StackOptions & { direction?: "row" | "column"; indicators?: boolean; followEnd?: string }): Piece;
/** Takes up leftover space in a row or column. */
declare function spacer(options?: PieceOptions): Piece;
declare function divider(options?: PieceOptions): Piece;
declare function text(value: string | number, options?: TextOptions): Piece;
/** An SF Symbol. */
declare function icon(name: string, options?: PieceOptions & { size?: number; weight?: TextOptions["weight"] }): Piece;
/** A favicon from the state, like tab.favicon. `icon` is the SF Symbol shown without one; it defaults to a globe. */
declare function favicon(token: FaviconToken, options?: PieceOptions & { size?: number; icon?: string }): Piece;
/** A progress bar, 0 to 1. Null or nothing shows it moving, for progress of unknown length. */
declare function progress(value?: number | null, options?: PieceOptions): Piece;
/** A text field. Its text lives in the component's own state, under `bind`. */
declare function textField(options?: TextFieldOptions): Piece;
/** An on-off switch. It shows `on`, and runs its action when flipped. */
declare function switchControl(options: PieceOptions & { on: boolean; label?: string; size?: number; enabled?: boolean }): Piece;
/** A button. Give it an action to run, a popover to show, or both. */
declare function button(options: ButtonOptions): Piece;
/** An area that moves the window when dragged, for a custom title bar. */
declare function dragRegion(options?: PieceOptions): Piece;
// MARK: Activators

interface Activator {
  readonly kind: "hover" | "shortcut" | "when";
}

/**
 * An invisible area you place in the layout editor. The component opens while
 * the pointer is over it, and stays open while the pointer is over the component.
 * A new hover area runs along `edge`, `size` points thick. An area on the edge of
 * the page reaches the window's edge. The component closes `closeDelay` seconds
 * after the pointer leaves; the default is 0.1.
 */
declare function hover(options?: { edge?: "left" | "right" | "top" | "bottom"; size?: number; closeDelay?: number }): Activator;
/** A keyboard shortcut that opens and closes the component, like "cmd+shift+d". */
declare function shortcut(keys: string): Activator;
/** Keeps the component open while the function returns true. */
declare function when(test: (state: BrowserState, local: Local) => boolean): Activator;

// MARK: Components

type Edge = "left" | "right" | "top" | "bottom";

/** Bridge available inside `pageScripts` (both as parameter and in lexical scope as `aria`). */
interface PageScriptBridge {
  /** Sends a named event with JSON-serializable data back to this component's `onPageEvent[name]` handler. */
  emit(name: string, data?: JSONData): void;
}

/** Event payload received by `onPageEvent` handlers when a pageScript calls `aria.emit(name, data)`. */
interface PageEvent {
  readonly component: string;
  readonly name: string;
  readonly data: JSONData;
  /** WKFrameInfo-verified origin of the emitting frame (`scheme://host[:port]`). */
  readonly origin: string;
  /** WKFrameInfo-verified URL of the emitting frame. */
  readonly href: string;
  /** Whether the emitting frame is the tab's top-level main frame. */
  readonly isMainFrame: boolean;
  readonly pageId: string;
  readonly isFocusedPage: boolean;
}

/** JavaScript injected into matching web pages by a component. */
interface PageScriptSpec {
  /** Optional identifier for debugging. */
  id?: string;
  /** URL wildcard patterns (`*://example.com/*`, `<all_urls>`). Defaults to `["<all_urls>"]`. */
  matches?: string | readonly string[];
  /** When to inject into matching pages. Defaults to `"document-end"`. */
  runAt?: "document-start" | "document-end";
  /** Which frames receive the script. Defaults to `"main"`. */
  frames?: "main" | "all";
  /** JavaScript source string or a self-contained function serialized and invoked in the page. */
  code: string | ((aria: PageScriptBridge) => void);
}

interface ComponentPreset<Props extends Record<string, PropDeclaration<JSONValue>>> {
  readonly title: string;
  readonly icon?: string;
  readonly group?: string;
  readonly summary?: string;
  readonly width?: number;
  readonly height?: number;
  readonly props: Partial<{ readonly [K in keyof Props]: Props[K]["default"] }> & Readonly<Record<string, JSONValue>>;
}

interface ComponentSpec<Props extends Record<string, PropDeclaration<JSONValue>>> {
  priority?: number;
  /** Publish this component's private per-page annotations on a discoverable channel. */
  publishes?: string;
  hooks?: readonly ({host?: string; tag?: string; workspace?: string; focused?: boolean; gesture?: string; crossOrigin?: boolean} & (
    { hook: "link.route"; value: "source" | "background" | "foreground" | "adjacent" } |
    { hook: "page.insert"; value: "afterSource" | "beforeSource" | "first" | "last" } |
    { hook: "page.afterClose"; value: "opener" | "previous" | "next" | "first" | "last" | "lastFocused" } |
    { hook: "session.focus"; value: "saved" | "first" | "last" } |
    { hook: "page.remember" | "session.capture" | "session.restore" | "history.record"; value: "allow" | "skip" }
  ))[];
  arrange?(children: readonly {id:string; type:string; width:number|null; height:number|null}[],
           props: ResolvedProps<Props>, state: BrowserState, local: Local,
           area: { id: string; width: number; height: number; spacing: number; splitRatio: number }):
             readonly {id:string; x:number; y:number; width:number; height:number}[];
  /** A host and its providers use the same area name and version. */
  accepts?: string;
  merge?: { ranked?: boolean; sharedKeys?: boolean; bestKeys?: readonly string[] };
  contributes?: string;
  /** Declarative Item nodes keyed by the provider's own row kind. */
  templates?: Record<string, JSONData>;
  /** Public service contracts, e.g. { "ui.reading": "^1" }. */
  services?: Record<string, string>;
  /** Self-contained HTML for a page or a placed view. Only its package's declared managed contract is exposed. */
  application?: { html: string; contract: string };
  /** An editable Panel subtree available to drag into the layout editor. */
  blueprint?: JSONData;
  /** Starting layout. A Panel or WebView may name a child slot with a "slot" property. */
  shell?: { id: string; root: readonly JSONData[]; props?: Record<string, Record<string, JSONValue>>;
            features?: Record<string, readonly string[]>; rules?: readonly JSONData[] };
  /** A placement can itself introduce a slot. The root window accepts "window". */
  placements?: readonly { slot: string; contract?: string; node: JSONData; order?: number; styles?: readonly string[] }[];
  /** Keys are click or a chord in cmd+shift+opt+ctrl order. */
  linkRules?: LinkRules;
  workspace?(pages: PagesState, local: Local, props: ResolvedProps<Props>): WorkspacePlan | undefined;
  /** The component's name. Starts with a capital letter; letters and digits only. */
  name: string;
  /** File version used by the signed add-on catalog. Defaults to 1.0.0. */
  version?: string;
  /** The name shown in the layout editor. Defaults to `name`. */
  title?: string;
  /** An SF Symbol name. */
  icon?: string;
  summary?: string;
  /** The layout editor tab and Keybinds section it's listed under, like "Navigation" or "Sidebar". Defaults to "Other". */
  group?: string;
  /** When true, each placement gets its own title and props in the layout file. */
  instanced?: boolean;
  /** Pre-configured placements shown in the layout editor library. */
  presets?: readonly ComponentPreset<Props>[];
  /** The parts of the state it reads, beyond the basics. */
  uses?: StateSection[];
  /**
   * What opens it, besides buttons in other components. With none, it is always
   * open where it's placed: in the window, or inside a panel.
   */
  activate?: Activator[];
  /** Set false for a component only buttons, commands or keys open. */
  alwaysOpen?: boolean;
  /**
   * "placed": where you place it in the layout editor (the default).
   * "overlay": over the window, while something has it open.
   * "page": as a browser tab at `browser://<route>`.
   * "none": nowhere, for a component that only adds keys, handles commands, or injects pageScripts.
   * For a popover, render a button with a `popover`.
   */
  opensAs?: "placed" | "overlay" | "page" | "none";
  /**
   * Overlay positioning scope when `opensAs: "overlay"`.
   * "window" (default): centered/top over the whole window.
   * "webview": constrained inside the active WebView frame so browser chrome and Settings stay interactive.
   */
  scope?: "window" | "webview";
  /**
   * The `browser://<route>` slug when `opensAs: "page"`. Defaults to the lowercased component name.
   * Must be lowercase letters, digits and hyphens.
   */
  route?: string;
  /** Its size when it opens as an overlay, or when it's first placed in the window or a panel. */
  width?: number;
  height?: number;
  /** How it appears. "slide" comes in from `slideFrom`, its hover edge, or the edge it sits nearest. */
  transition?: "fade" | "slide" | "scale" | "none";
  slideFrom?: Edge;
  /** An overlay's backdrop, which closes it when clicked. "none" leaves the window usable. */
  scrim?: "dim" | "accent" | "none";
  /** Where an overlay sits. */
  align?: "center" | "top" | "top-left" | "top-right" | "bottom" | "bottom-left" | "bottom-right";
  /** Clicks pass through it, for something that only shows information. */
  clickThrough?: boolean;
  /** Defaults for the style props every component gets. The background defaults to "none". */
  background?: "glass" | "solid" | "none";
  cornerRadius?: number;
  /** Which corners are rounded. */
  corners?: "all" | Edge;
  /** A hairline on one edge, or all around. */
  border?: "none" | "outline" | Edge;
  paddingX?: number;
  paddingY?: number;
  props?: Props;
  /** Its own state when it opens. set() changes it; it goes back to this when the component closes. */
  local?: { [key: string]: JSONData };
  /** Keys it binds, like { "cmd+l": run("editAddress") }. Write "+" as "plus". They work while it's closed. */
  keys?: { [keys: string]: Action };
  /**
   * Commands it takes over, from menus, keys and other components, like
   * { newPage: open() }. The event is the command's argument. When the component
   * runs a command it handles, Aria runs it, so it can take one over and still use it.
   */
  handles?: Partial<Record<Command, Action>>;
  /** Scripts injected into matching web pages while this component is active in the layout. */
  pageScripts?: readonly PageScriptSpec[];
  /**
   * Handlers invoked when one of this component's `pageScripts` calls `aria.emit(name, data)`.
   * Receives a `PageEvent` as `event`. Use `"*"` as a catch-all handler.
   */
  onPageEvent?: Record<string, Command | ActionValue | ((aria: Aria, state: BrowserState, local: Local, event: PageEvent) => void)>;
  /** Runs when it opens. */
  onOpen?: Action;
  /** Runs when it closes. */
  onClose?: Action;
  /**
   * Draws the component. Aria runs it again when its props, its own state or the
   * state it uses change. Optional for `opensAs: "none"`.
   *
   * A component draws one thing, like a button or the tab list. The layout editor
   * places components freely in the window or inside panels, so put each piece
   * you want to move on its own in its own file.
   */
  render?(props: ResolvedProps<Props>, state: BrowserState, local: Local): Child;
  /**
   * Declares browser roles this component fills (e.g. `"address"`, `"find"`, `"input"`, `"downloads"`),
   * either unconditionally (`["address"]`) or conditionally on a prop (`{ address: { prop: "content", equals: "address" } }`).
   */
  roles?: readonly string[] | Readonly<Record<string, true | { readonly prop?: string; readonly equals?: string }>>;
  /**
   * Preview state hints for the layout editor while this component (or its panel) is selected.
   */
  preview?: ComponentPreviewRule | readonly ComponentPreviewRule[];
  /**
   * Makes it a list provider: the layout editor lists a "<title>" list for it, and each list placed
   * runs it with that list's own settings (its `props`). The provider decides which rows show and
   * what picking one does; how each kind of row looks is designed in the editor.
   */
  provides?: ProviderSpec;
  /**
   * A provider's rows. Each has an `id`, a `kind` (one of `provides.kinds`, picking the item the layout
   * draws it as) and the fields `provides.fields` declares, which the item's parts show. `input` holds
   * the inputs `provides.inputs` names, as the list's bindings fill them. Aria marks the row the arrow
   * keys are on as `selected`, and shows as many as the list's "Most at once".
   */
  items?(props: ResolvedProps<Props>, state: BrowserState, input: Readonly<Record<string, string>>, local: Local): readonly ListItem[];
  /** A provider's row was clicked, or picked with Return. If an item action or dismiss button was clicked,
   *  `item.action` holds the button's `id` (or `"dismiss"`). */
  select?(aria: Aria, state: BrowserState, local: Local, item: ListItem, props: ResolvedProps<Props>,
          input: Readonly<Record<string, string>>): void;
  /** A gap supplies the next row id (null at the end). A center drop supplies onto instead. */
  drop?(aria: Aria, state: BrowserState, local: Local, event: { text: string; before: string | null; onto?: string }): void;
  /** A key the list doesn't use itself, like "tab", from a Field steering it. */
  key?(aria: Aria, state: BrowserState, local: Local, key: string, props: ResolvedProps<Props>,
       input: Readonly<Record<string, string>>, item: ListItem | null): void;
  /** The arrow keys moved onto a provider's row (`item`), or off every row (`item` is null). */
  highlight?(aria: Aria, state: BrowserState, local: Local, item: ListItem | null, props: ResolvedProps<Props>,
             input: Readonly<Record<string, string>>): void;
  /**
   * Runs when something happens in the browser, while the component is active:
   * - `pageChanged`: the active tab committed a navigation to another page. The event is `{ pageId, url }`.
   * - `pageFocused`: another tab became active. The event is `{ pageId }`.
   */
  on?: Partial<Record<"pageChanged" | "pageFocused" | "pageCreated" | "pageClosed" | "pagesReordered" | "workspaceChanged" | "paneMoved" | "serviceChanged" | "bookmarksChanged" | "downloadsChanged" | "historyChanged" | "sessionChanged" | "credentialsChanged" | "profileChanged" | "visibilityChanged" | "metadataChanged", Action>>;
}

interface ComponentPreviewRule {
  readonly when?: { readonly prop?: string; readonly equals?: string };
  /** Built-in interactive preview mode, such as `"zoom"` or `"find"`. */
  readonly kind?: string;
  /** Partial state sections merged into the editor preview state while selected. */
  readonly state?: Readonly<Record<string, JSONData>>;
}

/**
 * What a list provider declares. Rows only carry data: a provider can't attach native actions to them,
 * so clicks always come back to its `select`.
 */
interface ProviderSpec {
  /** The list's name in the editor's library. Defaults to "<title> list". */
  title?: string;
  summary?: string;
  /** "card" rows use bolder titles and show symbols on a soft square. Defaults to "plain". */
  style?: "plain" | "card";
  /** Whether rows arrive over time so the editor offers newest-first / newest-last ordering. */
  timeline?: boolean;
  /** Optional extra item parts this provider's rows support: `"ItemActions"`, `"ItemDismiss"`, `"ItemProgress"`. */
  parts?: readonly ("ItemActions" | "ItemDismiss" | "ItemProgress")[];
  /**
   * The inputs it reads, by its own name, with the input each reads unless a list binds it to another:
   * "address" (the address being typed), "find" (Find in Page's text), or the name of a Field set up as an input.
   */
  inputs?: { readonly [name: string]: string };
  /** Its kinds of row and their names in the editor. Each list has an item design for each. */
  kinds: { readonly [kind: string]: string };
  /**
   * The fields its rows carry, and what each is, so the editor offers the right ones to each part:
   * "text" for titles, details and labels, "symbol" (an SF Symbol name) for icons, and "image"
   * (a favicon token from the state, or a data: URL) for site icons. Rows can carry more fields than
   * these, for `select` and for components placed in items (`state.item`).
   */
  fields: { readonly [field: string]: "text" | "symbol" | "image" };
  /** An example row of each kind, which the editor shows. */
  samples?: { readonly [kind: string]: { readonly [field: string]: JSONData } };
}

/** One declarative button on a provider's row (for `ItemActions`). Clicking invokes `select` with `item.action = id`. */
type ListItemAction = {
  readonly id: string;
  readonly label: string;
  readonly primary?: boolean;
  readonly destructive?: boolean;
}

/** One thing a list shows. See `items`. */
interface ListItem {
  /** The highlighted matching row (or first match when merge.bestKeys allows it) is the seventh argument of key(). */
  readonly keys?: readonly string[];
  readonly menu?: readonly ({ id: string; label: string; icon?: string; destructive?: boolean; enabled?: boolean } | { divider: true })[];
  readonly drag?: string;
  /** Allow a drop onto this row as well as insertion between rows. */
  readonly acceptsDrop?: boolean;
  readonly iconAction?: string;
  readonly closeOnHover?: boolean;
  readonly score?: number;
  readonly deduplicate?: string;
  readonly fallback?: boolean;
  readonly id: string;
  readonly kind: string;
  readonly title?: string;
  readonly message?: string | null;
  readonly icon?: string | null;
  readonly favicon?: FaviconToken;
  readonly badge?: string | null;
  /** Progress fraction 0..1 for `ItemProgress`. */
  readonly progress?: number | null;
  /** Declarative buttons for `ItemActions`. Clicking invokes `select` with `item.action` set to the button's `id`. */
  readonly actions?: readonly ListItemAction[];
  /** Set to `true` to show `ItemDismiss` (clicking invokes `select` with `item.action = "dismiss"`). */
  readonly dismissible?: boolean;
  /** Highlighted, like the suggestion the arrow keys are on. Aria sets it on providers' rows. */
  readonly selected?: boolean;
  /** Set by Aria when a row's declarative action or dismiss button triggered `select`. */
  readonly action?: string;
  readonly [field: string]: JSONData | undefined;
}

/**
 * The row a component placed inside a list item is drawn for: `state.item`. Besides what every
 * list row has, each source adds its own: a tab's or bookmark's `pageId` and `url`, a download's
 * `downloadId`, `status` and `progress`, a notice's `source` and `actions`, a visit's `url`.
 */
interface ListRow extends ListItem {
  /** The current tab, bookmark or profile. */
  readonly active?: boolean;
  readonly pageId?: string | null;
  readonly url?: string;
  readonly downloadId?: string | null;
  readonly status?: "info" | "pending" | "success" | "failure";
  readonly progress?: number | null;
  readonly source?: string | null;
  readonly [key: string]: JSONData | undefined;
}

type ResolvedProps<Props extends Record<string, PropDeclaration<JSONValue>>> =
  { readonly [K in keyof Props]: Props[K]["default"] } & Readonly<Record<string, JSONValue>>;

interface WebViewOptions extends PieceOptions {
  /** Tab ID to display in this embedded WebView, or omit for the active tab. */
  tab?: string;
  /** Optional initial URL hint. */
  url?: string;
  /** Fired when the user clicks/focuses this WebView pane (useful for split-view add-ons). */
  onFocus?: Action;
}

/** An embedded live WebView pane (engine-neutral primitive for split view, peek panels, and web panels). */
declare function webview(options?: WebViewOptions): Piece;

/**
 * Declares a component. Every component also gets `background`, `cornerRadius`,
 * `corners`, `border`, `paddingX` and `paddingY` props unless it declares its own.
 */
declare function defineComponent<Props extends Record<string, PropDeclaration<JSONValue>>>(
  spec: ComponentSpec<Props>
): ComponentSpec<Props>;

// MARK: Service Add-ons (defineAddon)

interface StorageIndexSpec {
  readonly name: string;
  readonly fields: readonly string[];
  readonly unique?: boolean;
}

interface StorageCollectionSchema {
  /** Primary identifier field. Defaults to `"id"`. */
  readonly keyPath?: string;
  readonly indexes?: readonly StorageIndexSpec[];
  /** Document string fields searched when `query({ search })` is used. */
  readonly textFields?: readonly string[];
}

interface StorageFieldOperators {
  readonly eq?: JSONData;
  readonly ne?: JSONData;
  readonly gt?: number | string;
  readonly gte?: number | string;
  readonly lt?: number | string;
  readonly lte?: number | string;
  readonly in?: readonly JSONData[];
  readonly prefix?: string;
  readonly contains?: string;
  readonly isNull?: boolean;
  readonly notNull?: boolean;
}

type StorageFilter = Readonly<Record<string, JSONData | StorageFieldOperators>>;

interface StorageOrderBy {
  readonly field: string;
  readonly dir?: "asc" | "desc";
}

interface StorageQueryOptions {
  readonly where?: StorageFilter;
  readonly search?: string;
  readonly orderBy?: readonly StorageOrderBy[];
  readonly limit?: number;
  readonly offset?: number;
}

interface StorageQueryResult<T = Record<string, any>> {
  readonly items: T[];
  readonly total?: number;
  readonly nextOffset?: number | null;
}

/** Async document store contract (`storage@1`). */
interface StorageService {
  ensureCollection(name: string, schema?: StorageCollectionSchema): Promise<void>;
  get(collection: string, id: string): Promise<Record<string, any> | null>;
  put(collection: string, doc: Record<string, any>): Promise<Record<string, any>>;
  putMany(collection: string, docs: Record<string, any>[]): Promise<Record<string, any>[]>;
  delete(collection: string, id: string): Promise<boolean>;
  deleteWhere(collection: string, where: StorageFilter): Promise<number>;
  query(collection: string, options?: StorageQueryOptions): Promise<StorageQueryResult>;
  count(collection: string, where?: StorageFilter): Promise<number>;
  clear(collection: string): Promise<number>;
  collections(): Promise<string[]>;
}

/** Optional raw SQL contract (`sql@1`) provided by SQLite-backed storage add-ons. */
interface SQLService {
  query(sql: string, params?: readonly any[], limit?: number): Promise<{
    readonly columns: string[];
    readonly rows: Record<string, any>[];
    readonly rowCount: number;
    readonly truncated: boolean;
  }>;
  exec(sql: string, params?: readonly any[]): Promise<{
    readonly changes: number;
    readonly lastInsertRowId: number;
  }>;
  transaction(ops: readonly { readonly sql: string; readonly params?: readonly any[] }[]): Promise<Array<{
    readonly changes: number;
    readonly lastInsertRowId: number;
  }>>;
  tables(): Promise<Array<{ readonly name: string; readonly columns: string[]; readonly rowCount: number }>>;
}

interface KernelSQLiteHandle {
  query(sql: string, params?: readonly any[], limit?: number): Promise<{
    readonly columns: string[];
    readonly rows: Record<string, any>[];
    readonly rowCount: number;
    readonly truncated: boolean;
  }>;
  exec(sql: string, params?: readonly any[]): Promise<{
    readonly changes: number;
    readonly lastInsertRowId: number;
  }>;
  transaction(ops: readonly { readonly sql: string; readonly params?: readonly any[] }[]): Promise<Array<{
    readonly changes: number;
    readonly lastInsertRowId: number;
  }>>;
  tables(): Promise<Array<{ readonly name: string; readonly columns: string[]; readonly rowCount: number }>>;
  close(): Promise<void>;
}

interface KernelFetchResponse {
  readonly ok: boolean;
  readonly status: number;
  readonly statusText: string;
  readonly headers: Readonly<Record<string, string>>;
  readonly text: string;
  readonly json: JSONData;
}

interface KernelBrowserPage {
  readonly id: string;
  readonly title: string;
  readonly url: string | null;
  /** The active tab of its window. */
  readonly active: boolean;
  readonly loading: boolean;
  readonly canGoBack: boolean;
  readonly canGoForward: boolean;
  /** Which window it's in, counting from 0. */
  readonly window: number;
}

interface KernelBrowserTarget {
  /** A tab id from `pages()`. Defaults to the active tab of the front window. */
  pageId?: string;
}

interface KernelBrowserWait extends KernelBrowserTarget {
  /** Wait for the page to finish loading (default true). */
  wait?: boolean;
  timeoutMs?: number;
}

/**
 * Tabs and pages, for add-ons with the `"browser"` permission. Addresses must be http(s) or search words;
 * Aria's own `browser://` pages can't be opened, read, scripted or captured.
 */
interface KernelBrowser {
  pages(): Promise<KernelBrowserPage[]>;
  open(options: { url: string; background?: boolean; wait?: boolean; timeoutMs?: number }): Promise<KernelBrowserPage>;
  navigate(options: KernelBrowserWait & { url: string }): Promise<KernelBrowserPage>;
  back(options?: KernelBrowserWait): Promise<KernelBrowserPage>;
  forward(options?: KernelBrowserWait): Promise<KernelBrowserPage>;
  reload(options?: KernelBrowserWait): Promise<KernelBrowserPage>;
  select(options: { pageId: string }): Promise<KernelBrowserPage>;
  close(options: { pageId: string }): Promise<boolean>;
  /** Resolves once the tab isn't loading (after a short grace period for a load that hasn't started). */
  waitForLoad(options?: KernelBrowserTarget & { timeoutMs?: number }): Promise<KernelBrowserPage>;
  /**
   * Runs `code` in the page as the body of an async function and resolves with what it returns
   * (JSON values only). Each key of `args` is a parameter of that function. It runs in a separate
   * script world shared by `kernel.browser` calls, unless `world` is `"page"`. Default timeout 10 s.
   */
  eval(options: KernelBrowserTarget & {
    code: string;
    args?: Record<string, JSONData>;
    world?: "isolated" | "page";
    timeoutMs?: number;
  }): Promise<any>;
  /** A JPEG of what the tab shows, base64-encoded, scaled down to `maxWidth` (default 1280). */
  screenshot(options?: KernelBrowserTarget & { maxWidth?: number }): Promise<{
    readonly mimeType: string;
    readonly data: string;
    readonly width: number;
    readonly height: number;
  }>;
  /** The latest console messages of the tab's window, oldest first. */
  console(options?: KernelBrowserTarget & { level?: string; limit?: number }): Promise<Array<{
    readonly level: string;
    readonly message: string;
    readonly url: string | null;
    readonly source: string;
    readonly time: number;
  }>>;
}

interface KernelHTTPRequest {
  readonly method: string;
  /** Without the query, like "/mcp". */
  readonly path: string;
  /** What follows "?", or "". */
  readonly query: string;
  /** Header names are lowercase. */
  readonly headers: Readonly<Record<string, string>>;
  /** The body as UTF-8 text. */
  readonly body: string;
}

/**
 * What a `kernel.http.serve` handler returns: `{ status?, headers?, body? }`, or just a body. A body that
 * isn't a string is sent as JSON.
 */
type KernelHTTPResponse =
  | { status?: number; headers?: Record<string, string>; body?: string | JSONData }
  | string
  | JSONData;

interface KernelHTTPServerHandle {
  readonly port: number;
  close(): void;
}

interface AddonKernel {
  uuid(): string;
  now(): number;
  readonly log: {
    info(message: string): void;
    warn(message: string): void;
    error(message: string): void;
  };
  readonly events: {
    emit(name: string, payload?: any): void;
    on(name: string, handler: (payload: any) => void): () => void;
  };
  /** Requires `"sqlite"` permission. */
  readonly sqlite: {
    open(name: string): Promise<KernelSQLiteHandle>;
  };
  /** Requires `"fs"` permission. Jailed to `<profile>/AddonData/<addonName>/`. */
  readonly fs: {
    readText(path: string): Promise<string | null>;
    writeText(path: string, text: string): Promise<boolean>;
    readJSON(path: string): Promise<any>;
    writeJSON(path: string, value: any): Promise<boolean>;
    exists(path: string): Promise<boolean>;
    remove(path: string): Promise<boolean>;
    list(path?: string): Promise<string[]>;
  };
  /** Requires `"net:<host-pattern>"` permission. */
  fetch(url: string, options?: {
    method?: string;
    headers?: Record<string, string>;
    body?: any;
    timeoutMs?: number;
  }): Promise<KernelFetchResponse>;
  /** Requires `"secrets"` permission. AES-256-GCM sealing backed by the profile's Keychain key. */
  readonly crypto: {
    seal(plaintext: string): Promise<string>;
    open(sealedBase64: string): Promise<string>;
    randomBytes(count?: number): Promise<string>;
  };
  /** Requires `"secrets"` permission. Prompts for Touch ID or macOS login password. */
  readonly auth: {
    verifyUser(reason?: string): Promise<boolean>;
  };
  /** Requires `"browser"` permission. */
  readonly browser: KernelBrowser;
  /** Requires `"serve:<port>"` permission (or `"serve:*"`). */
  readonly http: {
    /**
     * Serves HTTP on `127.0.0.1:<port>` (this Mac only) until `close()` or the add-on reloads. Each request
     * goes to `handler`; answer within 150 s. Anything on this Mac, including web pages, can reach the port,
     * so check an `Origin` header and a token yourself.
     */
    serve(options: { port: number }, handler: (request: KernelHTTPRequest) => KernelHTTPResponse | Promise<KernelHTTPResponse>): Promise<KernelHTTPServerHandle>;
  };

}

interface AddonAnchorSpec {
  readonly title: string;
  readonly icon?: string;
  readonly summary?: string;
}

interface KnownServiceContracts {
  storage: StorageService;
  sql: SQLService;
  [contract: string]: any;
}

interface AddonSetupContext<Deps = Partial<KnownServiceContracts> & Record<string, any>> {
  readonly deps: Deps;
  readonly kernel: AddonKernel;
  readonly addon: {
    readonly name: string;
    readonly version: string;
    readonly title: string;
  };
}

/** Aria keeps one JSON document per service in the active profile. Schema and state
 * keys must match when replacing a provider. Null initial values are nullable or polymorphic. */
interface ServiceDeclaration {
  schema: string;
  initial: Record<string, JSONData>;
  actions: readonly string[];
  packageQueries?: readonly string[];
  packageActions?: readonly string[];
  events?: readonly string[];
  hooks?: readonly string[];
  metadata?: boolean;
  contributions?: readonly string[];
}
interface ServiceExtension {
  hooks?: readonly string[];
  contributions?: readonly string[];
}
interface ServiceDescription extends ServiceExtension {
  version: string; schema: string; provider: string | null; candidates: string[];
  eventChannel: string; stateType?: string; pointerOnly?: string[];
  state: string[]; actions: string[]; events: string[]; metadata: boolean;
  uses: StateSection | null; storage: "contract" | "browser";
  replacement: "provider" | "ordering" | "protected"; orderedField: string | null;
  extensions: (ServiceExtension & { id: string })[];
}
interface ServiceContext<T> {
  state: T;
  caller: { component?: string; instance?: string; origin?: string; windowId?: string; service?: string };
}
interface ServiceUpdate<T> { state: T; event?: string }
interface AddonSpec {
  /** Public contract keyed by a name in provides. Action methods return {state, event?}. */
  readonly contracts?: Readonly<Record<string, ServiceDeclaration>>;
  /** Join points on a versioned dependency. Export matching callbacks under the target key. */
  readonly extends?: Readonly<Record<string, ServiceExtension>>;
  readonly name: string;
  readonly version?: string;
  readonly title?: string;
  readonly icon?: string;
  readonly summary?: string;
  /** Contracts this add-on implements and their semver versions, e.g. `{ storage: "1.0.0" }`. */
  readonly provides?: Readonly<Record<string, string>>;
  /** Required contracts and semver ranges, e.g. `{ storage: "^1" }`. */
  readonly requires?: Readonly<Record<string, string>>;
  /** Optional contracts injected as `null` when unavailable. */
  readonly optionalRequires?: Readonly<Record<string, string>>;
  /** Kernel capabilities requested: `"sqlite"`, `"fs"`, `"secrets"`, `"browser"`, `"serve:<port>"`, `"events"`, `"site-script:<contract>"`, or `"net:<host-pattern>"`. */
  /** read:browser.history, read:browser.bookmarks, read:browser.downloads, read:browser.settings
   * and read:browser.profiles grant the named section without granting page automation. */
  readonly permissions?: readonly string[];
  /** Page overlay anchors registered by this add-on for discovery in the Layout Editor. */
  readonly anchors?: Readonly<Record<string, AddonAnchorSpec>>;
  setup(ctx: AddonSetupContext): Promise<Record<string, any>> | Record<string, any>;
}

/** Declares a service add-on running in Aria's JavaScriptCore add-on kernel. */
declare function defineAddon(spec: AddonSpec): AddonSpec;
