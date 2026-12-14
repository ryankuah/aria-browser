// @ts-check
/// <reference path="../aria.d.ts" />

export default defineComponent({
  name: "MediaPanel",
  title: "Video controls",
  group: "Page content",
  icon: "play.rectangle",
  opensAs: "none",
  placements: [
    {
      "slot": "page.overlays",
      "node": {
        "id": "video",
        "type": "Panel",
        "layout": {"left": 378, "top": 66, "width": 150, "height": 38},
        "panel": {
          "title": "Video control",
          "background": "glass",
          "cornerRadius": 10,
          "corners": "all",
          "border": "none",
          "alwaysShowing": true,
          "animation": "none",
          "anchor": "video",
        },
        "children": [
          {
            "id": "video-list",
            "type": "ItemList",
            "layout": {"left": 4, "top": 4, "right": 4, "bottom": 4},
            "list": {
              "source": "video",
              "grow": "down",
              "animation": "none",
              "background": "none",
              "border": "none",
              "cornerRadius": 14,
              "limit": 1,
              "newestFirst": true,
              "padding": 0,
              "spacing": 0,
            },
            "children": [
              {
                "id": "video-list-video",
                "type": "Item",
                "item": {"kind": "video", "height": 30, "background": "none", "cornerRadius": 0, "border": "none"},
                "children": [
                  {"id": "video-list-video-slower", "type": "ItemSlower", "layout": {"left": 2, "width": 26, "height": 26}},
                  {"id": "video-list-video-speed", "type": "ItemSpeed", "layout": {"left": 30, "width": 54, "height": 26}},
                  {"id": "video-list-video-faster", "type": "ItemFaster", "layout": {"left": 86, "width": 26, "height": 26}},
                  {
                    "id": "video-list-video-pictureinpicture",
                    "type": "ItemPictureInPicture",
                    "layout": {"left": 114, "width": 26, "height": 26},
                  },
                ],
              },
            ],
          },
        ],
      },
    },
  ],
});
