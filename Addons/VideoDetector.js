// @ts-check
/// <reference path="../aria.d.ts" />

// HTML5 video detector & playback controller add-on (`videoDetector@1`).
// Runs inside WebKit's isolated `AriaPageContent` world and communicates with the kernel
// via `window.__ariaFrame`. Edit this file to customize speed steps, shortcuts, or detection.

const PAGE_SCRIPT = `(() => {
  if (globalThis.__ariaVideo || !/^(https?|file):$/.test(location.protocol)) return;
  const frameAPI = globalThis.__ariaFrame;
  const send = frameAPI ? frameAPI.send : () => Promise.resolve(null);
  let settings = __ARIA_SETTINGS__;
  let speed = settings.speed || 1;
  let previousSpeed = speed === 1 ? 1.5 : speed;
  let userChanged = false;
  const clamp = value => Math.min(4, Math.max(0.25, Math.round(value * 100) / 100));
  const videos = new Map();
  const expected = new WeakMap();
  const settling = new WeakMap();
  let counter = 0;

  const controlsSpeed = () => userChanged || settings.speed !== 1;
  const speedOf = video => controlsSpeed() ? speed : clamp(video.playbackRate);
  const apply = video => {
    if (Math.abs(video.playbackRate - speed) < 0.001) return;
    expected.set(video, speed);
    video.playbackRate = speed;
  };
  const settle = video => settling.set(video, Date.now() + 1500);
  const onRate = video => {
    const rate = video.playbackRate;
    if (Math.abs(rate - (expected.get(video) ?? -1)) < 0.001) return;
    if (controlsSpeed() && (settling.get(video) || 0) > Date.now()) return apply(video);
    speed = clamp(rate);
    expected.set(video, rate);
    if (shown === video) reveal(video, 1400);
  };
  const setSpeed = value => {
    const next = clamp(value);
    if (next !== 1) previousSpeed = next;
    speed = next;
    userChanged = true;
    videos.forEach((_, video) => apply(video));
    clearTimeout(setSpeed.timer);
    setSpeed.timer = setTimeout(() => send({ type: "videoSpeed", speed }), 700);
  };
  const toggleSpeed = video => {
    const current = speedOf(video);
    if (current !== 1) previousSpeed = current;
    setSpeed(current === 1 ? previousSpeed : 1);
  };

  const canPictureInPicture = video =>
    (typeof video.webkitSupportsPresentationMode === "function" && video.webkitSupportsPresentationMode("picture-in-picture"))
    || (document.pictureInPictureEnabled && !video.disablePictureInPicture);
  const togglePictureInPicture = video => {
    if (typeof video.webkitSetPresentationMode === "function") {
      video.webkitSetPresentationMode(video.webkitPresentationMode === "picture-in-picture" ? "inline" : "picture-in-picture");
    } else if (document.pictureInPictureElement === video) {
      document.exitPictureInPicture().catch(() => {});
    } else if (video.requestPictureInPicture) {
      video.requestPictureInPicture().catch(() => {});
    }
  };
  const skip = (video, seconds) => {
    video.currentTime = Math.min(video.duration || Infinity, Math.max(0, video.currentTime + seconds));
  };

  let shown = null;
  const targetSnapshot = video => {
    const rate = speedOf(video);
    const pipAllowed = !!settings.pip && canPictureInPicture(video);
    const isPiP = video.webkitPresentationMode === "picture-in-picture" || document.pictureInPictureElement === video;
    const state = {
      speed: rate,
      paused: !!video.paused,
      muted: !!video.muted,
      volume: Number.isFinite(video.volume) ? Math.round(video.volume * 100) / 100 : 1,
      currentTime: Number.isFinite(video.currentTime) ? Math.round(video.currentTime * 10) / 10 : 0,
      duration: Number.isFinite(video.duration) ? Math.round(video.duration * 10) / 10 : null,
      canPictureInPicture: pipAllowed,
      isPictureInPicture: isPiP,
    };
    const actions = [
      { id: "slower", title: "Slower", icon: "minus", enabled: rate > 0.25 },
      { id: "toggle", title: "Toggle speed", value: rate.toFixed(2) + "×", active: rate !== 1, enabled: true },
      { id: "faster", title: "Faster", icon: "plus", enabled: rate < 4 },
      { id: "playPause", title: video.paused ? "Play" : "Pause", icon: video.paused ? "play.fill" : "pause.fill", active: !video.paused, enabled: true },
      { id: "mute", title: video.muted ? "Unmute" : "Mute", icon: video.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", active: !!video.muted, enabled: true },
      { id: "back", title: "Back 10s", icon: "gobackward.10", enabled: true },
      { id: "forward", title: "Forward 10s", icon: "goforward.10", enabled: true },
    ];
    if (pipAllowed) {
      actions.push({ id: "pip", title: "Picture in Picture", icon: "pip", active: isPiP, enabled: true });
    }
    return { state, actions };
  };
  const reveal = async (video, ms) => {
    if (!frameAPI || !settings.videoController || !video.isConnected) return;
    const box = video.getBoundingClientRect();
    if (box.width < 200 || box.height < 110) return;
    const rect = await frameAPI.place(box);
    if (!rect) return;
    shown = video;
    const id = videos.get(video);
    const snapshot = targetSnapshot(video);
    const linger = ms / 1000;
    send({ type: "video", id, rect, speed: snapshot.state.speed, pip: snapshot.state.canPictureInPicture, linger });
    send({ type: "target", anchor: "video", id, rect, placement: "corner", state: snapshot.state, actions: snapshot.actions, linger });
  };
  const conceal = () => {
    if (!shown) return;
    shown = null;
    send({ type: "videoHide" });
    send({ type: "targetHide", anchor: "video", linger: 0.9 });
  };

  const attach = video => {
    if (videos.has(video)) return;
    videos.set(video, "v" + ++counter);
    const begin = () => {
      if (!controlsSpeed()) return;
      settle(video);
      apply(video);
    };
    for (const name of ["loadedmetadata", "play", "emptied"]) video.addEventListener(name, begin);
    video.addEventListener("ratechange", () => onRate(video));
    begin();
  };
  const detach = video => {
    if (video.isConnected) return;
    videos.delete(video);
    if (shown === video) conceal();
  };
  const scan = root => {
    if (root.id === "__browserPointerShields") return;
    if (root.tagName === "VIDEO") attach(root);
    else if (root.getElementsByTagName) {
      const found = root.getElementsByTagName("video");
      for (let i = 0; i < found.length; i++) attach(found[i]);
    }
  };
  const cleanup = root => {
    if (videos.size === 0 || root.id === "__browserPointerShields") return;
    if (root.tagName === "VIDEO") detach(root);
    else if (root.getElementsByTagName) {
      const found = root.getElementsByTagName("video");
      for (let i = 0; i < found.length; i++) detach(found[i]);
    }
  };
  scan(document);
  new MutationObserver(records => {
    for (const record of records) {
      for (const node of record.addedNodes) if (node.nodeType === 1) scan(node);
      if (videos.size > 0) for (const node of record.removedNodes) if (node.nodeType === 1) cleanup(node);
    }
  }).observe(document, { childList: true, subtree: true });

  let pointer = null, lastSent = 0, queued = 0;
  const videoAt = point => {
    for (const video of videos.keys()) {
      if (!video.isConnected) {
        videos.delete(video);
        if (shown === video) conceal();
        continue;
      }
      const r = video.getBoundingClientRect();
      if (point[0] >= r.left && point[0] <= r.right && point[1] >= r.top && point[1] <= r.bottom) return video;
    }
    return null;
  };
  const track = () => {
    queued = 0;
    const video = pointer && videoAt(pointer);
    if (!video) return conceal();
    lastSent = Date.now();
    reveal(video, 2200);
  };
  document.addEventListener("mousemove", event => {
    pointer = [event.clientX, event.clientY];
    if (!frameAPI || !settings.videoController || queued) return;
    if (videos.size === 0 && !shown) return;
    const video = videoAt(pointer);
    if (video !== shown) return track();
    if (!video) return;
    queued = setTimeout(track, Math.max(0, 150 - (Date.now() - lastSent)));
  }, { capture: true, passive: true });
  document.documentElement.addEventListener("mouseleave", () => { pointer = null; conceal(); }, { passive: true });
  let scrollTimer = 0;
  addEventListener("scroll", () => {
    if (!shown || scrollTimer) return;
    scrollTimer = setTimeout(() => { scrollTimer = 0; if (shown) reveal(shown, 1400); }, 80);
  }, { capture: true, passive: true });

  const isBigEnough = video => {
    const r = video.getBoundingClientRect();
    return r.width >= 200 && r.height >= 110;
  };
  const isInView = video => {
    const r = video.getBoundingClientRect();
    return r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
  };
  const isStillWatched = video => video.webkitPresentationMode === "picture-in-picture"
    || document.pictureInPictureElement === video
    || (!video.paused && !video.muted && video.volume > 0);
  const activeVideo = () => {
    const hovered = pointer && videoAt(pointer);
    if (hovered) return hovered;
    const visible = [...videos.keys()].filter(v => v.isConnected && isBigEnough(v) && (isInView(v) || isStillWatched(v)));
    return visible.find(v => !v.paused) || visible.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0] || null;
  };
  const isTyping = event => {
    let focused = document.activeElement;
    while (focused && focused.shadowRoot && focused.shadowRoot.activeElement) focused = focused.shadowRoot.activeElement;
    const path = event.composedPath ? event.composedPath() : [event.target];
    return [focused, path[0]].some(el => el && el.nodeType === 1 && (el.isContentEditable
      || /^(input|textarea|select)$/i.test(el.tagName)
      || /^(textbox|searchbox|combobox)$/i.test(el.getAttribute("role") || "")
      || (el.tagName.includes("-") && el === focused && !el.shadowRoot && !el.querySelector("video"))));
  };
  addEventListener("keydown", event => {
    if (!settings.videoShortcuts || !event.isTrusted || event.isComposing
      || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    const key = event.key.toLowerCase();
    if (!/^[sdrzx]$/.test(key) || isTyping(event)) return;
    setTimeout(() => {
      if (!settings.videoShortcuts || event.defaultPrevented || isTyping(event)) return;
      const video = activeVideo();
      if (!video) return;
      switch (key) {
        case "s": setSpeed(speedOf(video) - 0.25); break;
        case "d": setSpeed(speedOf(video) + 0.25); break;
        case "r": toggleSpeed(video); break;
        case "z": skip(video, -10); break;
        case "x": skip(video, 10); break;
      }
      if (frameAPI) reveal(video, 1400);
    }, 0);
  }, true);

  const runCommand = (id, action, arg) => {
    const video = [...videos.keys()].find(v => videos.get(v) === id);
    if (!video) return null;
    switch (action) {
      case "slower": setSpeed(speedOf(video) - 0.25); break;
      case "faster": setSpeed(speedOf(video) + 0.25); break;
      case "toggle": toggleSpeed(video); break;
      case "setSpeed": if (typeof arg === "number" && Number.isFinite(arg)) setSpeed(arg); break;
      case "playPause": if (video.paused) video.play().catch(() => {}); else video.pause(); break;
      case "mute": video.muted = !video.muted; break;
      case "pip": togglePictureInPicture(video); break;
      case "back": skip(video, -10); break;
      case "forward": skip(video, 10); break;
      case "seek": if (typeof arg === "number" && Number.isFinite(arg)) skip(video, arg); break;
    }
    const snapshot = targetSnapshot(video);
    return { speed: snapshot.state.speed, state: snapshot.state, actions: snapshot.actions };
  };
  globalThis.__ariaDetectorCommand = (anchor, id, action, arg) => {
    if (anchor !== "video") return null;
    return runCommand(id, action, arg);
  };
  globalThis.__ariaVideo = Object.freeze({
    update(next) {
      const startsAtNewSpeed = next.speed !== settings.speed;
      settings = next;
      if (startsAtNewSpeed && !userChanged) {
        speed = clamp(next.speed || 1);
        videos.forEach((_, video) => apply(video));
      }
      if (!settings.videoController) conceal(); else if (shown) reveal(shown, 1400);
    },
    command(id, action, arg) {
      return runCommand(id, action, arg);
    },
  });
})();`;

export default defineAddon({
  name: "VideoDetector",
  version: "1.1.0",
  title: "Video Page Detector",
  icon: "play.rectangle",
  summary: "Detects HTML5 videos in web pages, publishes live playback state and controls via page targets, and registers the 'video' anchor.",
  provides: {
    videoDetector: "1.0.0",
  },
  anchors: {
    video: {
      title: "Video Control",
      icon: "play.rectangle",
      summary: "It keeps to the video’s nearest corner. Double-click a row to move its parts.",
    },
  },
  permissions: ["site-script:videoDetector"],

  async setup() {
    return {
      videoDetector: {
        script() {
          return PAGE_SCRIPT;
        },
      },
    };
  },
});
