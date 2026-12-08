import WebKit

/// The scripts Aria adds to web pages: password autofill, passkeys and the video control.
///
/// Autofill and the video control run in their own content world, so pages can't see or call them.
/// The passkey bridge has to replace `navigator.credentials` for the page itself, so it runs in the
/// page's world and only forwards requests; Aria checks the frame's real origin and asks before using one.
/// It runs in every frame, and Aria accepts requests from frames with the page's own origin.
@MainActor
enum PageContentScripts {
    static let world = WKContentWorld.world(name: "AriaPageContent")
    /// Message handler for autofill and video, in `world`.
    static let handlerName = "ariaPageContent"
    /// Message handler for the passkey bridge, in the page's world.
    static let passkeyHandlerName = "ariaPasskey"

    static func userScripts(for settings: PageContentSettings) -> [WKUserScript] {
        let json = settings.scriptJSON
        let autofillSource = AddonRuntime.shared.detectorScripts["autofillDetector"] ?? autofill
        let videoSource = AddonRuntime.shared.detectorScripts["videoDetector"] ?? video
        var scripts = [
            WKUserScript(source: frame, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: world),
            WKUserScript(source: autofillSource.replacingOccurrences(of: "__ARIA_SETTINGS__", with: json),
                         injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: world),
            WKUserScript(source: videoSource.replacingOccurrences(of: "__ARIA_SETTINGS__", with: json),
                         injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: world),
        ]
        if settings.passkeysEnabled {
            // In every frame: without it, a frame would fall through to WebKit's own WebAuthn, which
            // does nothing in an app without Apple's browser entitlement.
            scripts.append(WKUserScript(source: passkeys, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
        return scripts
    }

    /// Applies changed settings to a page that's already open.
    static func liveUpdate(_ settings: PageContentSettings) -> String {
        let json = settings.scriptJSON
        return "globalThis.__ariaAutofill && globalThis.__ariaAutofill.update(\(json)); globalThis.__ariaVideo && globalThis.__ariaVideo.update(\(json));"
    }

    // MARK: - Frames

    /// Where a frame is on the tab's page. Aria draws the autofill list and video control over the
    /// page, so a frame's script asks the frame holding it where it is, all the way up to the page.
    /// Each frame's scripts also send a token, so Aria can answer the frame that asked.
    private static let frame = #"""
    (() => {
      if (globalThis.__ariaFrame) return;
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ariaPageContent;
      if (!handler) return;
      const KEY = "__ariaFrameOffset";
      const token = Array.from(crypto.getRandomValues(new Uint8Array(12)), n => n.toString(16).padStart(2, "0")).join("");
      const isTop = window === top;
      const pending = new Map();
      let counter = 0;
      const send = message => handler.postMessage(Object.assign({ token }, message)).catch(() => null);

      const offset = () => {
        if (isTop) return Promise.resolve({ x: 0, y: 0 });
        return new Promise(resolve => {
          const id = token + "-" + ++counter;
          pending.set(id, resolve);
          try { parent.postMessage({ [KEY]: "ask", id }, "*"); } catch (_) { pending.delete(id); return resolve(null); }
          setTimeout(() => { if (pending.delete(id)) resolve(null); }, 600);
        });
      };
      let hasChildOverlay = false;
      addEventListener("message", event => {
        const data = event.data;
        if (!data || typeof data !== "object" || typeof data.id !== "string") return;
        if (data[KEY] === "ask") {
          hasChildOverlay = true;
          const source = event.source;
          const element = Array.from(document.querySelectorAll("iframe, frame")).find(f => f.contentWindow === source);
          if (!element) return;
          const rect = element.getBoundingClientRect();
          const style = getComputedStyle(element);
          const x = rect.left + element.clientLeft + (parseFloat(style.paddingLeft) || 0);
          const y = rect.top + element.clientTop + (parseFloat(style.paddingTop) || 0);
          offset().then(o => {
            if (o) source.postMessage({ [KEY]: "answer", id: data.id, x: o.x + x, y: o.y + y }, "*");
          });
        } else if (data[KEY] === "answer" && event.source === parent) {
          const resolve = pending.get(data.id);
          if (resolve && Number.isFinite(data.x) && Number.isFinite(data.y)) {
            pending.delete(data.id);
            resolve({ x: data.x, y: data.y });
          }
        }
      });
      // A rectangle in this frame, on the tab's page, as [x, y, width, height]; null when it can't be found.
      const place = async rect => {
        const o = await offset();
        return o ? [rect.left + o.x, rect.top + o.y, rect.width, rect.height] : null;
      };
      // Frames inside this one move with it, which they can't see; Aria lets go of what they show.
      let scrolled = 0;
      addEventListener("scroll", () => {
        if (!hasChildOverlay) return;
        const now = Date.now();
        if (now - scrolled < 200) return;
        if (document.getElementsByTagName("iframe").length === 0 && document.getElementsByTagName("frame").length === 0) {
          hasChildOverlay = false;
          return;
        }
        scrolled = now;
        send({ type: "frameScrolled" });
      }, { capture: true, passive: true });
      if (!isTop) {
        addEventListener("pagehide", () => send({ type: "frameUnload" }), { once: true });
      }
      globalThis.__ariaFrame = Object.freeze({ token, isTop, send, place });
    })();
    """#

    // MARK: - Autofill

    private static let autofill = #"""
    (() => {
      if (globalThis.__ariaAutofill || !/^https?:$/.test(location.protocol)) return;
      const frameAPI = globalThis.__ariaFrame;
      if (!frameAPI) return;
      let settings = __ARIA_SETTINGS__;
      const send = frameAPI.send;

      // Which fields are part of a sign-in or sign-up form.
      const textTypes = new Set(["text", "email", "tel", ""]);
      const typeOf = el => String(el.getAttribute("type") || "text").toLowerCase();
      const ac = el => String(el.getAttribute("autocomplete") || "").toLowerCase();
      const words = el => [el.name, el.id, el.getAttribute("placeholder"), el.getAttribute("aria-label"), ac(el)]
        .join(" ").toLowerCase();
      const isVisible = el => {
        if (!el || el.disabled || el.readOnly) return false;
        const rect = el.getBoundingClientRect();
        if (rect.width < 8 || rect.height < 8) return false;
        const style = getComputedStyle(el);
        return style.visibility !== "hidden" && style.display !== "none";
      };
      const isPassword = el => el instanceof HTMLInputElement && typeOf(el) === "password";
      const scopeOf = el => el.form || el.closest("form") || document;
      const passwordsIn = scope => Array.from(scope.querySelectorAll('input[type="password"]')).filter(isVisible);
      const textInputsIn = scope => Array.from(scope.querySelectorAll("input")).filter(i => textTypes.has(typeOf(i)) && isVisible(i));
      const looksLikeUsername = el => typeOf(el) === "email"
        || /username|email|webauthn/.test(ac(el))
        || /user|e-?mail|login|account|identifier|phone|\bid\b/.test(words(el));
      const usernameFor = (scope, password) => {
        const inputs = textInputsIn(scope);
        if (password) {
          const all = Array.from(scope.querySelectorAll("input"));
          for (let i = all.indexOf(password) - 1; i >= 0; i--) if (inputs.includes(all[i])) return all[i];
        }
        return inputs.find(i => /username/.test(ac(i))) || inputs.find(looksLikeUsername) || null;
      };
      const isNewPassword = field => {
        const auto = ac(field);
        if (auto.includes("new-password")) return true;
        if (auto.includes("current-password")) return false;
        const scope = scopeOf(field);
        if (passwordsIn(scope).length >= 2) return true;
        const formWords = scope === document ? "" : [scope.id, scope.getAttribute("name"), scope.getAttribute("action")].join(" ");
        return /sign.?up|register|create|join|new.?pass|confirm/i.test(words(field) + " " + formWords);
      };
      const classify = el => {
        if (!(el instanceof HTMLInputElement) || !isVisible(el)) return null;
        if (isPassword(el)) return isNewPassword(el) ? "new" : "password";
        if (!textTypes.has(typeOf(el))) return null;
        const scope = scopeOf(el);
        const passwords = passwordsIn(scope);
        if (passwords.length) {
          if (passwords.some(isNewPassword) || usernameFor(scope, passwords[0]) !== el) return null;
          return "username";
        }
        // A username on its own, as on the first step of a two-step sign in.
        if (/username|webauthn/.test(ac(el))) return "username";
        if (looksLikeUsername(el) && scope !== document && textInputsIn(scope).length === 1) return "username";
        return null;
      };

      // Filling.
      const valueSetter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
      const setValue = (el, value) => {
        valueSetter.call(el, value);
        el.dispatchEvent(new Event("input", { bubbles: true }));
        el.dispatchEvent(new Event("change", { bubbles: true }));
      };
      const fillLogin = (field, username, password) => {
        const scope = scopeOf(field);
        const passwordField = isPassword(field) ? field : passwordsIn(scope)[0] || null;
        const userField = isPassword(field) ? usernameFor(scope, field) : field;
        if (userField && username) setValue(userField, username);
        if (passwordField && password) setValue(passwordField, password);
      };
      const fillNewPassword = (field, password) => {
        for (const input of passwordsIn(scopeOf(field))) {
          if (!ac(input).includes("current-password")) setValue(input, password);
        }
      };

      // The autofill list. Aria draws it under the field; this says where the field is and handles the keys.
      let current = null, lastField = null, kind = null, count = 0, selected = -1, request = 0, generated = "";
      const isShown = () => count > 0;
      const rectOf = field => frameAPI.place(field.getBoundingClientRect());
      const hide = now => {
        if (isShown() || current) send({ type: "autofillHide", now: !!now });
        count = 0;
        selected = -1;
      };
      const show = async field => {
        const fieldKind = classify(field);
        if (!fieldKind) return hide(true);
        current = field;
        kind = fieldKind;
        const ticket = ++request;
        if (kind === "new" ? !settings.generate : !(settings.fill || settings.passkeys)) return hide(true);
        const rect = await rectOf(field);
        if (ticket !== request || document.activeElement !== field) return;
        if (!rect) return hide(true);
        const sentKind = kind === "password" && field.value ? "filledPassword" : kind;
        const typed = kind === "username" ? field.value.trim() : "";
        const reply = await send({ type: "autofill", kind: sentKind, typed, rect, maxLength: field.maxLength });
        if (ticket !== request || document.activeElement !== field) return;
        count = (reply && reply.count) || 0;
        selected = -1;
      };
      let moving = 0;
      const move = () => {
        if (!isShown() || !current || moving) return;
        moving = setTimeout(async () => {
          moving = 0;
          if (!isShown() || !current) return;
          const rect = await rectOf(current);
          if (rect) send({ type: "autofillMove", rect }); else hide(true);
        }, 16);
      };
      const select = index => {
        selected = index;
        send({ type: "autofillSelect", index });
      };

      const target = event => {
        const path = event.composedPath ? event.composedPath() : [];
        return path[0] || event.target;
      };
      let inputTimer = 0;
      const cancelInputTimer = () => { if (inputTimer) { clearTimeout(inputTimer); inputTimer = 0; } };
      document.addEventListener("focusin", event => {
        cancelInputTimer();
        const field = target(event);
        if (field !== current) { hide(true); current = null; }
        if (settings.fill || settings.generate || settings.passkeys) show(field);
      }, true);
      document.addEventListener("focusout", event => {
        if (target(event) === current) { cancelInputTimer(); request++; hide(false); lastField = current; current = null; }
      }, true);
      document.addEventListener("mousedown", event => {
        const field = target(event);
        if (event.isTrusted && field === current && document.activeElement === field && !isShown()) show(field);
      }, true);
      document.addEventListener("input", event => {
        const field = target(event);
        if (!event.isTrusted || field !== current) return;
        cancelInputTimer();
        if (kind === "username") {
          inputTimer = setTimeout(() => {
            inputTimer = 0;
            if (current === field && document.activeElement === field) show(field);
          }, 80);
        } else { request++; hide(true); }
      }, true);
      document.addEventListener("keydown", event => {
        if (!event.isTrusted || target(event) !== current) return;
        if (!isShown()) {
          if (event.key === "ArrowDown") show(current);
          return;
        }
        if (event.key === "ArrowDown" || event.key === "ArrowUp") {
          event.preventDefault();
          event.stopPropagation();
          let next = selected + (event.key === "ArrowDown" ? 1 : -1);
          if (next >= count) next = 0;
          if (next < 0) next = count - 1;
          select(next);
        } else if (event.key === "Enter" && selected >= 0) {
          event.preventDefault();
          event.stopPropagation();
          send({ type: "autofillChoose", index: selected });
          count = 0;
          selected = -1;
        } else if (event.key === "Escape") {
          event.stopPropagation();
          request++;
          hide(true);
        } else if (event.key === "Tab") {
          request++;
          hide(true);
        }
      }, true);
      addEventListener("scroll", move, { capture: true, passive: true });
      addEventListener("resize", move, { passive: true });

      // Offering to save after a sign in.
      let lastSent = "", lastSentAt = 0;
      const capture = scope => {
        if (!settings.save) return;
        const root = scope || document;
        const passwords = Array.from(root.querySelectorAll('input[type="password"]')).filter(input => input.value && isVisible(input));
        if (!passwords.length) {
          const user = Array.from(root.querySelectorAll("input")).find(i =>
            textTypes.has(typeOf(i)) && i.value.trim() && (/username|webauthn/.test(ac(i)) || looksLikeUsername(i)) && isVisible(i)
          );
          if (user) send({ type: "username", username: user.value.trim() });
          return;
        }
        const newer = passwords.filter(input => !ac(input).includes("current-password"));
        const password = (newer.length ? newer[newer.length - 1] : passwords[0]).value;
        const user = usernameFor(root, passwords[0]);
        const username = user ? user.value.trim() : "";
        const signature = username + "\n" + password;
        if (signature === lastSent && Date.now() - lastSentAt < 5000) return;
        lastSent = signature;
        lastSentAt = Date.now();
        send({ type: "submitted", username, password, generated: password === generated });
      };
      document.addEventListener("submit", event => capture(event.target), true);
      document.addEventListener("keydown", event => {
        const field = target(event);
        if (event.key === "Enter" && !event.defaultPrevented && field instanceof HTMLInputElement) capture(scopeOf(field));
      }, true);
      document.addEventListener("click", event => {
        if (!event.isTrusted) return;
        const button = target(event).closest && target(event).closest('button, input[type="submit"], [role="button"]');
        if (!button) return;
        const label = [button.textContent, button.value, button.getAttribute("aria-label")].join(" ");
        if (button.type === "submit" || /log|sign|next|continue|submit|create|join|register|save|update|change|confirm/i.test(label)) {
          capture(button.form || button.closest("form") || document);
        }
      }, true);

      globalThis.__ariaAutofill = Object.freeze({
        update(next) {
          settings = next;
          request++;
          hide(true);
        },
        // Aria hid the list, or a row of it was chosen.
        hidden() { count = 0; selected = -1; },
        fill(username, password) {
          if (current || lastField) fillLogin(current || lastField, String(username || ""), String(password || ""));
        },
        fillNew(password) {
          const field = current || lastField;
          if (!field) return;
          generated = String(password || "");
          fillNewPassword(field, generated);
        },
      });
      if (document.activeElement && document.activeElement !== document.body) show(document.activeElement);
    })();
    """#

    // MARK: - Video

    private static let video = #"""
    (() => {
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

      // Until someone picks a speed, here or as the starting speed, a video's speed is the site's business.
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
        // Players often reset the speed as they load; keep Aria's for a moment, then follow the player.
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

      // Aria draws the control over the video; this says where the video is, for `linger` seconds.
      let shown = null;
      const reveal = async (video, ms) => {
        if (!frameAPI || !settings.videoController || !video.isConnected) return;
        const box = video.getBoundingClientRect();
        if (box.width < 200 || box.height < 110) return;
        const rect = await frameAPI.place(box);
        if (!rect) return;
        shown = video;
        send({ type: "video", id: videos.get(video), rect, speed: speedOf(video), pip: !!settings.pip && canPictureInPicture(video), linger: ms / 1000 });
      };
      const conceal = () => {
        if (!shown) return;
        shown = null;
        send({ type: "videoHide" });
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
        if (root.tagName === "VIDEO") {
          attach(root);
        } else if (root.getElementsByTagName) {
          const found = root.getElementsByTagName("video");
          for (let i = 0; i < found.length; i++) attach(found[i]);
        }
      };
      const cleanup = root => {
        if (videos.size === 0 || root.id === "__browserPointerShields") return;
        if (root.tagName === "VIDEO") {
          detach(root);
        } else if (root.getElementsByTagName) {
          const found = root.getElementsByTagName("video");
          for (let i = 0; i < found.length; i++) detach(found[i]);
        }
      };
      scan(document);
      new MutationObserver(records => {
        for (const record of records) {
          for (const node of record.addedNodes) {
            if (node.nodeType === 1) scan(node);
          }
          if (videos.size > 0) {
            for (const node of record.removedNodes) {
              if (node.nodeType === 1) cleanup(node);
            }
          }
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
        // Entering or leaving a video goes at once; moving over one, a few times a second.
        if (video !== shown) return track();
        if (!video) return;
        queued = setTimeout(track, Math.max(0, 150 - (Date.now() - lastSent)));
      }, { capture: true, passive: true });
      document.documentElement.addEventListener("mouseleave", () => { pointer = null; conceal(); }, { passive: true });
      let scrollTimer = 0;
      addEventListener("scroll", () => {
        if (!shown || scrollTimer) return;
        scrollTimer = setTimeout(() => {
          scrollTimer = 0;
          if (shown) reveal(shown, 1400);
        }, 80);
      }, { capture: true, passive: true });

      // The video the keys work on: one in view, or one that's scrolled away but still heard or popped out.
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
      // Someone is typing: focus is in a field, however deep in shadow trees, or in something that acts as one.
      const isTyping = event => {
        let focused = document.activeElement;
        while (focused && focused.shadowRoot && focused.shadowRoot.activeElement) focused = focused.shadowRoot.activeElement;
        const path = event.composedPath ? event.composedPath() : [event.target];
        return [focused, path[0]].some(el => el && el.nodeType === 1 && (el.isContentEditable
          || /^(input|textarea|select)$/i.test(el.tagName)
          || /^(textbox|searchbox|combobox)$/i.test(el.getAttribute("role") || "")
          // Focus in a closed shadow tree shows only as its host, unless that's a player.
          || (el.tagName.includes("-") && el === focused && !el.shadowRoot && !el.querySelector("video"))));
      };
      // The keys always go to the page as well. Aria waits for it, and leaves the video alone when the page
      // used the key itself or moved focus into a field, as type-to-search does.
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
        // A button of the control Aria draws. Returns the speed it leaves videos at.
        command(id, action) {
          const video = [...videos.keys()].find(v => videos.get(v) === id);
          if (!video) return null;
          switch (action) {
            case "slower": setSpeed(speedOf(video) - 0.25); break;
            case "faster": setSpeed(speedOf(video) + 0.25); break;
            case "toggle": toggleSpeed(video); break;
            case "pip": togglePictureInPicture(video); break;
            case "back": skip(video, -10); break;
            case "forward": skip(video, 10); break;
          }
          return { speed: speedOf(video) };
        },
      });
    })();
    """#

    // MARK: - Passkeys

    private static let passkeys = #"""
    (() => {
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ariaPasskey;
      const container = navigator.credentials;
      if (!handler || !container || !window.isSecureContext) return;
      const post = handler.postMessage.bind(handler);
      const nativeCreate = container.create.bind(container);
      const nativeGet = container.get.bind(container);
      const Credential = window.PublicKeyCredential;
      const AttestationResponse = window.AuthenticatorAttestationResponse;
      const AssertionResponse = window.AuthenticatorAssertionResponse;
      const toBase64 = window.btoa.bind(window), fromBase64 = window.atob.bind(window);
      const NATIVE = {};

      const bytes = source => {
        if (source instanceof ArrayBuffer) return new Uint8Array(source);
        if (ArrayBuffer.isView(source)) return new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
        return null;
      };
      const encode = source => {
        const data = bytes(source);
        if (!data) return null;
        let text = "";
        for (let i = 0; i < data.length; i++) text += String.fromCharCode(data[i]);
        return toBase64(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
      };
      const decode = text => {
        const value = String(text);
        const raw = fromBase64(value.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((value.length + 3) % 4));
        const out = new Uint8Array(raw.length);
        for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
        return out.buffer;
      };
      const define = (proto, props) => {
        const object = Object.create(proto || Object.prototype);
        for (const key of Object.keys(props)) {
          Object.defineProperty(object, key, { value: props[key], enumerable: typeof props[key] !== "function" });
        }
        return object;
      };
      const failure = (name, message) => new DOMException(message || "The operation either timed out or was not allowed.", name || "NotAllowedError");
      const aborted = signal => signal.reason !== undefined ? signal.reason : failure("AbortError", "The operation was aborted.");

      let counter = 0;
      const ask = (message, signal) => new Promise((resolve, reject) => {
        if (signal && signal.aborted) return reject(aborted(signal));
        const requestId = ++counter + "-" + Math.random().toString(36).slice(2);
        let done = false;
        const onAbort = () => {
          if (done) return;
          done = true;
          post({ type: "abort", requestId }).catch(() => {});
          reject(aborted(signal));
        };
        if (signal) signal.addEventListener("abort", onAbort, { once: true });
        post(Object.assign({ requestId }, message)).then(reply => {
          if (done) return;
          done = true;
          if (signal) signal.removeEventListener("abort", onAbort);
          if (reply && reply.native) return resolve(NATIVE);
          if (!reply || reply.error) return reject(failure(reply && reply.error && reply.error.name, reply && reply.error && reply.error.message));
          resolve(reply.credential);
        }, () => {
          if (done) return;
          done = true;
          reject(failure());
        });
      });

      const credential = c => {
        const clientDataJSON = decode(c.clientDataJSON);
        let response;
        if (c.attestationObject) {
          const authenticatorData = decode(c.authenticatorData), publicKey = decode(c.publicKey);
          const json = { clientDataJSON: c.clientDataJSON, attestationObject: c.attestationObject, authenticatorData: c.authenticatorData,
            publicKey: c.publicKey, publicKeyAlgorithm: -7, transports: ["hybrid", "internal"] };
          response = define(AttestationResponse && AttestationResponse.prototype, {
            clientDataJSON, attestationObject: decode(c.attestationObject),
            getTransports: () => ["hybrid", "internal"],
            getAuthenticatorData: () => authenticatorData,
            getPublicKey: () => publicKey,
            getPublicKeyAlgorithm: () => -7,
            toJSON: () => json,
          });
        } else {
          const json = { clientDataJSON: c.clientDataJSON, authenticatorData: c.authenticatorData, signature: c.signature, userHandle: c.userHandle };
          response = define(AssertionResponse && AssertionResponse.prototype, {
            clientDataJSON, authenticatorData: decode(c.authenticatorData), signature: decode(c.signature),
            userHandle: c.userHandle ? decode(c.userHandle) : null,
            toJSON: () => json,
          });
        }
        const extensions = c.extensions || {};
        return define(Credential && Credential.prototype, {
          id: c.id, rawId: decode(c.id), type: "public-key", response, authenticatorAttachment: "platform",
          getClientExtensionResults: () => extensions,
          toJSON: () => ({ id: c.id, rawId: c.id, type: "public-key", response: response.toJSON(),
            authenticatorAttachment: "platform", clientExtensionResults: extensions }),
        });
      };
      const ids = list => Array.from(list || [], item => encode(item && item.id)).filter(Boolean);
      const text = value => value === undefined || value === null ? "" : String(value);

      const create = function (options) {
        const pk = options && options.publicKey;
        if (!pk) return nativeCreate(options);
        const challenge = encode(pk.challenge), userID = encode(pk.user && pk.user.id);
        if (!challenge || !userID || !pk.rp) return Promise.reject(new TypeError("publicKey needs a challenge, rp and user.id."));
        return ask({
          type: "create",
          rpId: pk.rp.id === undefined ? null : text(pk.rp.id),
          rpName: text(pk.rp.name),
          userId: userID, userName: text(pk.user.name), userDisplayName: text(pk.user.displayName),
          challenge,
          algorithms: Array.from(pk.pubKeyCredParams || [], p => Number(p && p.alg)),
          exclude: ids(pk.excludeCredentials),
          credProps: !!(pk.extensions && pk.extensions.credProps),
        }, options.signal).then(c => (c === NATIVE ? nativeCreate(options) : credential(c)));
      };
      const get = function (options) {
        const pk = options && options.publicKey;
        if (!pk) return nativeGet(options);
        const challenge = encode(pk.challenge);
        if (!challenge) return Promise.reject(new TypeError("publicKey needs a challenge."));
        return ask({
          type: "get",
          rpId: pk.rpId === undefined ? null : text(pk.rpId),
          challenge,
          allow: ids(pk.allowCredentials),
          conditional: options.mediation === "conditional",
        }, options.signal).then(c => (c === NATIVE ? nativeGet(options) : credential(c)));
      };
      Object.defineProperty(container, "create", { value: create, configurable: true, writable: true });
      Object.defineProperty(container, "get", { value: get, configurable: true, writable: true });

      if (Credential) {
        const available = () => post({ type: "available" }).then(reply => reply?.available === true, () => false);
        const statics = {
          isUserVerifyingPlatformAuthenticatorAvailable: available,
          isConditionalMediationAvailable: available,
          getClientCapabilities: () => available().then(verified => ({
            conditionalCreate: false, conditionalGet: verified, hybridTransport: false, passkeyPlatformAuthenticator: verified,
            userVerifyingPlatformAuthenticator: verified, relatedOrigins: false, signalAllAcceptedCredentials: false,
            signalCurrentUserDetails: false, signalUnknownCredential: false, "extension:credProps": true,
          })),
        };
        for (const name of Object.keys(statics)) {
          try { Object.defineProperty(Credential, name, { value: statics[name], configurable: true, writable: true }); } catch (_) {}
        }
      }
    })();
    """#
}
