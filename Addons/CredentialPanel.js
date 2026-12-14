// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "CredentialPanel",
  title: "Sign-in suggestions",
  group: "Page content",
  icon: "key",
  opensAs: "none",
  placements: [
    {
      "slot": "page.overlays",
      "node": {
        "id": "autofill",
        "type": "Panel",
        "layout": {"left": 48, "top": 162, "width": 300, "height": 166},
        "panel": {
          "title": "Autofill",
          "background": "glass",
          "cornerRadius": 11,
          "corners": "all",
          "border": "outline",
          "alwaysShowing": true,
          "animation": "none",
          "anchor": "field",
        },
        "children": [
          {
            "id": "autofill-list",
            "type": "ItemList",
            "layout": {"left": 5, "top": 5, "right": 5, "bottom": 5},
            "list": {
              "source": "autofill",
              "grow": "down",
              "animation": "none",
              "background": "none",
              "border": "none",
              "cornerRadius": 14,
              "limit": 12,
              "newestFirst": true,
              "padding": 0,
              "spacing": 1,
            },
            "children": [
              {
                "id": "autofill-list-login",
                "type": "Item",
                "item": {"kind": "login", "height": 40, "background": "none", "cornerRadius": 7, "border": "none"},
                "children": [
                  {"id": "autofill-list-login-icon", "type": "ItemIcon", "layout": {"left": 6, "width": 26, "height": 26}},
                  {
                    "id": "autofill-list-login-title",
                    "type": "ItemTitle",
                    "layout": {"left": 40, "top": 5, "right": 8, "height": 16},
                  },
                  {
                    "id": "autofill-list-login-message",
                    "type": "ItemMessage",
                    "layout": {"left": 40, "top": 22, "right": 8, "height": 13},
                  },
                ],
              },
              {
                "id": "autofill-list-passkey",
                "type": "Item",
                "item": {"kind": "passkey", "height": 40, "background": "none", "cornerRadius": 7, "border": "none"},
                "children": [
                  {"id": "autofill-list-passkey-icon", "type": "ItemIcon", "layout": {"left": 6, "width": 26, "height": 26}},
                  {
                    "id": "autofill-list-passkey-title",
                    "type": "ItemTitle",
                    "layout": {"left": 40, "top": 5, "right": 8, "height": 16},
                  },
                  {
                    "id": "autofill-list-passkey-message",
                    "type": "ItemMessage",
                    "layout": {"left": 40, "top": 22, "right": 8, "height": 13},
                  },
                ],
              },
              {
                "id": "autofill-list-generate",
                "type": "Item",
                "item": {"kind": "generate", "height": 40, "background": "none", "cornerRadius": 7, "border": "none"},
                "children": [
                  {"id": "autofill-list-generate-icon", "type": "ItemIcon", "layout": {"left": 6, "width": 26, "height": 26}},
                  {
                    "id": "autofill-list-generate-title",
                    "type": "ItemTitle",
                    "layout": {"left": 40, "top": 5, "right": 8, "height": 16},
                  },
                  {
                    "id": "autofill-list-generate-message",
                    "type": "ItemMessage",
                    "layout": {"left": 40, "top": 22, "right": 8, "height": 13},
                  },
                ],
              },
              {
                "id": "autofill-list-manage",
                "type": "Item",
                "item": {"kind": "manage", "height": 30, "background": "none", "cornerRadius": 7, "border": "none"},
                "children": [
                  {"id": "autofill-list-manage-icon", "type": "ItemIcon", "layout": {"left": 9, "width": 18, "height": 18}},
                  {"id": "autofill-list-manage-title", "type": "ItemTitle", "layout": {"left": 36, "right": 8, "height": 15}},
                ],
              },
            ],
          },
        ],
      },
    },
  ],
});
