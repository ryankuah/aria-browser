// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "Omnibox",
  title: "Address prompt",
  group: "Navigation",
  icon: "text.magnifyingglass",
  opensAs: "none",
  blueprint: {
    "id": "address-panel",
    "type": "Panel",
    "layout": {"top": 72, "width": 500, "height": 320},
    "panel": {
      "title": "Address",
      "alwaysShowing": false,
      "animation": "slide",
      "background": "none",
      "border": "none",
      "cornerRadius": 12,
      "corners": "all",
      "slideFrom": "top",
    },
    "children": [
      {
        "id": "address-suggestions",
        "type": "ItemList",
        "layout": {"left": 0, "top": 0, "right": 0, "bottom": 0},
        "list": {
          "source": "component",
          "provider": "Suggestions",
          "grow": "down",
          "animation": "slide",
          "background": "glass",
          "border": "outline",
          "cornerRadius": 14,
          "limit": 8,
          "newestFirst": true,
          "padding": 4,
          "spacing": 2,
        },
        "children": [
          {
            "id": "address-header",
            "type": "Section",
            "section": {"height": 54, "show": "always", "position": "above"},
            "children": [
              {
                "id": "address-field",
                "type": "Field",
                "title": "Address prompt",
                "layout": {"left": 0, "top": 2, "right": 0, "height": 46},
                "props": {"content": "address", "linked": "list:Suggestions", "showIcon": true, "size": 18, "style": "prominent"},
              },
              {
                "id": "address-divider",
                "type": "Divider",
                "title": "Divider",
                "layout": {"left": 8, "right": 8, "bottom": 0, "height": 6},
                "props": {"direction": "horizontal"},
              },
            ],
          },
        ],
      },
    ],
  },
});
