// @ts-check
export default defineComponent({
  name: "ResearchSyncButton", title: "Sync research history", icon: "icloud.and.arrow.up",
  services: { researchHistory: "^1", "browser.history": "^1" }, uses: ["history"],
  width: 190, height: 32, instanced: true,
  render(_props, _state, local) {
    const result = local.replica;
    const count = result && typeof result === "object" && "articles" in result &&
      Array.isArray(result.articles) ? result.articles.length : undefined;
    return button({ label: count == null ? "Sync research articles" : count + " articles · Sync",
      icon: "icloud.and.arrow.up", action: sdk.service("researchHistory").sync(null, "replica") });
  },
});
