// @ts-check
/// <reference path="../aria.d.ts" />

// Browsing history as a page at browser://history.
// Opens via the "history" command (⌘Y by default) or by visiting browser://history.

/** @param {string} value */
const norm = (value) => (value || "").toLowerCase();

/** @param {HistoryNode} node @param {string} q */
const nodeMatches = (node, q) =>
  norm(node.title).includes(q) || norm(node.displayUrl).includes(q) || norm(node.url).includes(q) || norm(node.host).includes(q);

/** @param {HistoryNode} node @param {string} q @returns {HistoryNode | null} */
const filterNode = (node, q) => {
  const children = /** @type {HistoryNode[]} */ (node.children.map((c) => filterNode(c, q)).filter(Boolean));
  if (nodeMatches(node, q) || children.length > 0) {
    return { ...node, children };
  }
  return null;
};

/** @param {HistoryNode} node @returns {number} */
const countNodes = (node) => 1 + node.children.reduce((sum, child) => sum + countNodes(child), 0);

/** @param {HistoryJourney} journey @returns {number} */
const journeyNodeCount = (journey) => journey.roots.reduce((sum, root) => sum + countNodes(root), 0);

/** @param {readonly HistoryNode[]} nodes @param {number} depth @returns {Child[]} */
const renderTreeNodes = (nodes, depth) => {
  /** @type {Child[]} */
  const rows = [];
  for (const node of nodes) {
    rows.push(
      row([
        depth > 0 ? row([], { width: Math.min(depth, 8) * 18 }) : null,
        depth > 0 ? icon("arrow.turn.down.right", { size: 10, color: "tertiary" }) : null,
        favicon(node.favicon, { size: 16 }),
        column([
          text(node.title, { size: 13, weight: "medium", lineLimit: 1 }),
          text(node.displayUrl, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle" }),
        ], { spacing: 2, grow: true }),
        text(node.time, { size: 11, color: "tertiary", monospaced: true }),
      ], {
        spacing: 8,
        padding: [10, 8],
        cornerRadius: 8,
        background: "primary/0.04",
        hoverBackground: "primary/0.09",
        border: "primary/0.06",
        action: sdk.page.navigate(node.url),
        help: node.url,
        menu: [
          { label: "Open", icon: "arrow.right.circle", action: sdk.page.navigate(node.url) },
          { label: "Open in New Tab", icon: "plus.square", action: sdk.pages.openAddress(node.url) },
          "divider",
          { label: "Copy URL", icon: "doc.on.doc", action: sdk.clipboard.copy(node.url) },
        ],
      })
    );
    if (node.children.length > 0) {
      rows.push(...renderTreeNodes(node.children, depth + 1));
    }
  }
  return rows;
};

/** @param {HistoryVisit} visit */
const visitRow = (visit) =>
  row([
    favicon(visit.favicon, { size: 16 }),
    column([
      text(visit.title, { size: 13, weight: "medium", lineLimit: 1 }),
      text(visit.displayUrl, { size: 11, color: "secondary", lineLimit: 1, truncate: "middle" }),
    ], { spacing: 2, grow: true }),
    text(visit.dateText, { size: 11, color: "secondary", monospaced: true }),
  ], {
    spacing: 10,
    padding: [12, 9],
    cornerRadius: 8,
    background: "primary/0.04",
    hoverBackground: "primary/0.09",
    border: "primary/0.06",
    action: sdk.page.navigate(visit.url),
    help: visit.url,
    menu: [
      { label: "Open", icon: "arrow.right.circle", action: sdk.page.navigate(visit.url) },
      { label: "Open in New Tab", icon: "plus.square", action: sdk.pages.openAddress(visit.url) },
      "divider",
      { label: "Copy URL", icon: "doc.on.doc", action: sdk.clipboard.copy(visit.url) },
    ],
  });

/** @param {string} message */
const emptyState = (message) =>
  column([
    spacer(),
    icon("clock", { size: 28, color: "tertiary" }),
    text(message, { size: 13, color: "secondary" }),
    spacer(),
  ], { align: "center", spacing: 8, grow: true, padding: [24, 24] });

export default defineComponent({
  name: "HistoryPage",
  group: "History",
  title: "History",
  icon: "clock",
  summary: "Browsing history and journeys at browser://history.",
  opensAs: "page",
  route: "history",
  uses: ["history"],
  hooks: [{ hook: "history.record", value: "allow" }],
  keys: { "cmd+y": sdk.components.open() },
  handles: {
    history: sdk.components.open(),
  },
  onOpen: sdk.history.refresh(),
  local: {
    mode: "journeys",
    query: "",
    selectedJourneyId: "",
  },
  render: (props, state, local) => {
    const mode = local.mode === "log" ? "log" : "journeys";
    const rawQuery = typeof local.query === "string" ? local.query : "";
    const q = rawQuery.trim().toLowerCase();
    const selectedId = typeof local.selectedJourneyId === "string" ? local.selectedJourneyId : "";

    const modeButton = (/** @type {string} */ id, /** @type {string} */ label, /** @type {string} */ symbol) =>
      button({
        icon: symbol,
        label,
        size: 11,
        weight: mode === id ? "semibold" : "medium",
        active: mode === id,
        background: mode === id ? "accent/0.24" : "clear",
        cornerRadius: 6,
        action: set("mode", id),
      });

    const header = row([
      icon("clock", { size: 15, weight: "semibold" }),
      text("History", { size: 16, weight: "semibold" }),
      spacer(),
      row([
        icon("magnifyingglass", { size: 12, color: "secondary" }),
        textField({
          bind: "query",
          placeholder: "Search history",
          size: 12,
          grow: true,
          onKey: { escape: set("query", "") },
        }),
        rawQuery ? button({ icon: "xmark.circle.fill", size: 11, color: "secondary", help: "Clear Search", action: set("query", "") }) : null,
      ], {
        spacing: 6,
        padding: [10, 5],
        width: 260,
        background: "primary/0.06",
        border: "primary/0.08",
        cornerRadius: 8,
      }),
      row([
        modeButton("journeys", "Journeys", "point.topleft.down.curvedto.point.bottomright.up"),
        modeButton("log", "Log", "list.bullet"),
      ], {
        spacing: 2,
        padding: [3, 3],
        background: "primary/0.06",
        cornerRadius: 8,
      }),
      button({ icon: "arrow.clockwise", size: 12, help: "Refresh", action: sdk.history.refresh() }),
      button({ icon: "xmark", size: 12, help: "Close", background: "primary/0.08", cornerRadius: 7, action: sdk.components.close() }),
    ], { spacing: 10, padding: [16, 12] });

    let body;
    if (mode === "journeys") {
      const journeys = state.history.journeys;
      const filteredJourneys = !q ? journeys : /** @type {HistoryJourney[]} */ (journeys.map((journey) => {
        if (norm(journey.title).includes(q)) return journey;
        const roots = /** @type {HistoryNode[]} */ (journey.roots.map((root) => filterNode(root, q)).filter(Boolean));
        return roots.length > 0 ? { ...journey, roots } : null;
      }).filter(Boolean));
      const activeJourney = filteredJourneys.find((j) => j.id === selectedId) ?? filteredJourneys[0] ?? null;

      body = filteredJourneys.length === 0
        ? emptyState(q ? `No journeys matching “${rawQuery.trim()}”.` : "No browsing history yet.")
        : row([
            scroll(filteredJourneys.map((journey) => {
              const isSelected = activeJourney && journey.id === activeJourney.id;
              const root = journey.roots[0];
              const count = journeyNodeCount(journey);
              return row([
                favicon(root ? root.favicon : "", { size: 16 }),
                column([
                  text(journey.title, { size: 12, weight: isSelected ? "semibold" : "medium", lineLimit: 1 }),
                  text(`${journey.dateText} · ${count} ${count === 1 ? "page" : "pages"}`, {
                    size: 10,
                    color: "secondary",
                    lineLimit: 1,
                  }),
                ], { spacing: 2, grow: true }),
              ], {
                spacing: 8,
                padding: [10, 8],
                cornerRadius: 8,
                background: isSelected ? "accent/0.22" : "primary/0.03",
                hoverBackground: isSelected ? "accent/0.26" : "primary/0.07",
                border: isSelected ? "accent/0.4" : "primary/0.05",
                action: set("selectedJourneyId", journey.id),
              });
            }), { spacing: 6, padding: [12, 12], width: 280, indicators: true }),
            divider(),
            activeJourney
              ? column([
                  row([
                    text(activeJourney.title, { size: 14, weight: "semibold", lineLimit: 1, grow: true }),
                    text(activeJourney.dateText, { size: 11, color: "secondary" }),
                  ], { padding: [16, 12] }),
                  divider(),
                  scroll(renderTreeNodes(activeJourney.roots, 0), { spacing: 6, padding: [16, 12], grow: true, indicators: true }),
                ], { spacing: 0, grow: true })
              : emptyState("Select a journey to inspect it."),
          ], { spacing: 0, align: "top", grow: true });
    } else {
      const visits = state.history.visits;
      const filteredVisits = !q ? visits : visits.filter((v) =>
        norm(v.title).includes(q) || norm(v.displayUrl).includes(q) || norm(v.url).includes(q) || norm(v.host).includes(q)
      );
      body = filteredVisits.length === 0
        ? emptyState(q ? `No visits matching “${rawQuery.trim()}”.` : "No browsing history yet.")
        : scroll(filteredVisits.map(visitRow), { spacing: 6, padding: [20, 16], grow: true, indicators: true });
    }

    return column([
      header,
      divider(),
      body,
    ], { spacing: 0, grow: true });
  },
});
