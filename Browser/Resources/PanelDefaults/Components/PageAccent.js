// @ts-check
/// <reference path="../aria.d.ts" />

// Adapts each tab's window accent color to the website's theme color
// (<meta name="theme-color"> or top header/page background).
// Delete or edit this file to keep a static window accent.

export default defineComponent({
  name: "PageAccent",
  title: "Page accent",
  icon: "paintpalette",
  summary: "Tints the browser chrome to match each tab’s theme-color or top surface.",
  opensAs: "none",
  pageScripts: [
    {
      id: "detect-accent",
      matches: ["http://*/*", "https://*/*"],
      runAt: "document-end",
      frames: "main",
      code: (aria) => {
        const win = /** @type {any} */ (globalThis);
        const doc = win.document;
        if (!doc) return;

        /** @param {string | null | undefined} value @returns {string | null} */
        const toHex = (value) => {
          if (!value || typeof value !== "string") return null;
          const trimmed = value.trim();
          if (!trimmed || trimmed === "transparent") return null;

          const hexMatch = trimmed.match(/^#([0-9a-f]{3}|[0-9a-f]{6})$/i);
          if (hexMatch) {
            const raw = hexMatch[1];
            if (raw.length === 3) {
              return ("#" + raw[0] + raw[0] + raw[1] + raw[1] + raw[2] + raw[2]).toUpperCase();
            }
            return ("#" + raw).toUpperCase();
          }

          const rgbMatch = trimmed.match(/^rgba?\(\s*([\d.]+)\s*[,\s]\s*([\d.]+)\s*[,\s]\s*([\d.]+)(?:\s*[,/]\s*([\d.]+))?\s*\)$/i);
          if (rgbMatch) {
            const alpha = rgbMatch[4] === undefined ? 1 : Number(rgbMatch[4]);
            if (!Number.isFinite(alpha) || alpha < 0.6) return null;
            const parts = [rgbMatch[1], rgbMatch[2], rgbMatch[3]].map((n) => {
              const clamped = Math.max(0, Math.min(255, Math.round(Number(n))));
              return clamped.toString(16).padStart(2, "0");
            });
            return ("#" + parts.join("")).toUpperCase();
          }

          // Fallback via temporary canvas/element style normalization
          try {
            const el = doc.createElement("span");
            el.style.color = "";
            el.style.color = trimmed;
            if (!el.style.color) return null;
            el.style.display = "none";
            (doc.body || doc.documentElement).appendChild(el);
            const resolved = win.getComputedStyle(el).color;
            el.remove();
            if (resolved && resolved !== trimmed) return toHex(resolved);
          } catch {}
          return null;
        };

        const pickMetaThemeColor = () => {
          const metas = doc.querySelectorAll('meta[name="theme-color" i]');
          for (const meta of metas) {
            const content = meta.getAttribute("content");
            if (!content) continue;
            const media = meta.getAttribute("media");
            if (media && typeof win.matchMedia === "function") {
              try {
                if (!win.matchMedia(media).matches) continue;
              } catch {
                continue;
              }
            }
            const hex = toHex(content);
            if (hex) return hex;
          }
          return null;
        };

        const pickSurfaceColor = () => {
          const selectors = ["header", "nav", "[role='banner']"];
          for (const sel of selectors) {
            const el = doc.querySelector(sel);
            if (!el) continue;
            const rect = el.getBoundingClientRect();
            if (rect.top > 24 || rect.height < 24 || rect.width < (win.innerWidth || 0) * 0.5) continue;
            const bg = toHex(win.getComputedStyle(el).backgroundColor);
            if (bg) return bg;
          }
          for (const el of [doc.body, doc.documentElement]) {
            if (!el) continue;
            const bg = toHex(win.getComputedStyle(el).backgroundColor);
            if (bg) return bg;
          }
          return null;
        };

        /** @type {string | null | undefined} */
        let lastEmitted = undefined;
        /** @type {any} */
        let timer = null;

        const report = () => {
          const hex = pickMetaThemeColor() || pickSurfaceColor();
          if (hex === lastEmitted) return;
          lastEmitted = hex;
          aria.emit("pageAccent", { hex: hex ?? null });
        };

        const schedule = () => {
          if (timer) win.clearTimeout(timer);
          timer = win.setTimeout(report, 120);
        };

        report();
        win.addEventListener("load", schedule, { once: true });
        win.addEventListener("pageshow", schedule);

        if (typeof win.matchMedia === "function") {
          try {
            const mq = win.matchMedia("(prefers-color-scheme: dark)");
            if (typeof mq.addEventListener === "function") {
              mq.addEventListener("change", schedule);
            }
          } catch {}
        }

        if (typeof win.MutationObserver === "function" && doc.head) {
          const isThemeColorMeta = (node) =>
            node &&
            node.nodeType === 1 &&
            node.tagName === "META" &&
            String(node.getAttribute("name") || "").toLowerCase() === "theme-color";
          const observer = new win.MutationObserver((records) => {
            for (const record of records) {
              if (record.type === "attributes") {
                if (isThemeColorMeta(record.target)) {
                  schedule();
                  return;
                }
              } else {
                for (const node of record.addedNodes) {
                  if (isThemeColorMeta(node)) { schedule(); return; }
                }
                for (const node of record.removedNodes) {
                  if (isThemeColorMeta(node)) { schedule(); return; }
                }
              }
            }
          });
          observer.observe(doc.head, { childList: true, subtree: true, attributes: true, attributeFilter: ["content", "media"] });
        }
      },
    },
  ],
  onPageEvent: {
    pageAccent: (aria, state, local, event) => {
      if (!event || !event.tabId) return;
      const data = /** @type {{ hex?: string | null } | null} */ (event.data);
      const hex = typeof data?.hex === "string" && /^#[0-9A-Fa-f]{6}$/.test(data.hex) ? data.hex : null;
      aria.window.setAccent(hex, event.tabId);
    },
  },
});
