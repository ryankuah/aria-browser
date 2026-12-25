// @ts-check
/// <reference path="../aria.d.ts" />

// Sign-in and sign-up form detector add-on (`autofillDetector@1`).
// Runs inside WebKit's isolated `AriaPageContent` world and communicates with the kernel
// via `window.__ariaFrame` (frame-offset tracking stays native in the kernel).
// Edit this file to customize field classification, submission capture, or keyboard navigation.

const PAGE_SCRIPT = `(() => {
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
    || /user|e-?mail|login|account|identifier|phone|\\bid\\b/.test(words(el));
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

  let current = null, lastField = null, kind = null, count = 0, selected = -1, request = 0, generated = "", fieldSeq = 0;
  const fieldIDs = new WeakMap();
  const revealedFields = new WeakSet();
  const idOf = field => {
    let id = fieldIDs.get(field);
    if (!id) { id = "f" + ++fieldSeq; fieldIDs.set(field, id); }
    return id;
  };
  const restorePasswordType = field => {
    if (!field || !revealedFields.has(field)) return;
    revealedFields.delete(field);
    if (field.type === "text") field.type = "password";
  };
  const fieldSnapshot = (field, fieldKind) => {
    const passwordLike = fieldKind === "password" || fieldKind === "new" || isPassword(field) || revealedFields.has(field);
    const revealed = revealedFields.has(field);
    const state = {
      kind: fieldKind || "username",
      isPassword: passwordLike,
      isNewPassword: fieldKind === "new",
      hasValue: !!field.value,
      maxLength: field.maxLength > 0 ? field.maxLength : null,
      revealed,
      autocomplete: ac(field) || null,
    };
    const actions = [];
    if (passwordLike) {
      actions.push({
        id: "toggleReveal",
        title: revealed ? "Hide password" : "Show password",
        icon: revealed ? "eye.slash" : "eye",
        active: revealed,
        enabled: true,
      });
    }
    actions.push({ id: "clear", title: "Clear field", icon: "xmark.circle", enabled: !!field.value });
    return { state, actions };
  };
  const publishTarget = (field, fieldKind, rect) => {
    const snapshot = fieldSnapshot(field, fieldKind);
    send({
      type: "target",
      anchor: "field",
      id: idOf(field),
      rect,
      placement: "below",
      state: snapshot.state,
      actions: snapshot.actions,
    });
  };
  const isShown = () => count > 0;
  const rectOf = field => frameAPI.place(field.getBoundingClientRect());
  const hide = now => {
    if (isShown() || current) {
      send({ type: "autofillHide", now: !!now });
      send({ type: "targetHide", anchor: "field", linger: now ? 0 : 0.25 });
    }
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
    publishTarget(field, fieldKind, rect);
    const reply = await send({ type: "autofill", kind: sentKind, typed, rect, maxLength: field.maxLength });
    if (ticket !== request || document.activeElement !== field) return;
    count = (reply && reply.count) || 0;
    selected = -1;
  };
  let moving = 0;
  const move = () => {
    if (!current || moving) return;
    moving = setTimeout(async () => {
      moving = 0;
      if (!current) return;
      const rect = await rectOf(current);
      if (rect) {
        if (isShown()) send({ type: "autofillMove", rect });
        publishTarget(current, kind, rect);
      } else {
        hide(true);
      }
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
    const field = target(event);
    restorePasswordType(field);
    if (field === current) { cancelInputTimer(); request++; hide(false); lastField = current; current = null; }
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
    } else if (event.key === "Escape" || event.key === "Tab") {
      if (event.key === "Escape") event.stopPropagation();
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
    const signature = username + "\\n" + password;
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

  globalThis.__ariaDetectorCommand = (anchor, id, action) => {
    if (anchor !== "field") return null;
    const field = current || lastField;
    if (!field || idOf(field) !== id) return null;
    switch (action) {
      case "toggleReveal":
        if (revealedFields.has(field)) {
          restorePasswordType(field);
        } else if (isPassword(field)) {
          field.type = "text";
          revealedFields.add(field);
        }
        break;
      case "clear":
        setValue(field, "");
        break;
      default:
        return null;
    }
    const snapshot = fieldSnapshot(field, kind);
    return { state: snapshot.state, actions: snapshot.actions };
  };
  globalThis.__ariaAutofill = Object.freeze({
    update(next) { settings = next; request++; hide(true); },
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
})();`;

export default defineAddon({
  name: "AutofillDetector",
  version: "1.1.0",
  title: "Autofill Page Detector",
  icon: "key",
  summary: "Detects sign-in/sign-up fields in web pages, publishes non-secret field state and controls via page targets, and registers the 'field' page anchor.",
  provides: {
    autofillDetector: "1.0.0",
  },
  anchors: {
    field: {
      title: "Autofill",
      icon: "key",
      summary: "It hangs under the field being typed in. Double-click a row to move its parts.",
    },
  },
  permissions: ["site-script:autofillDetector"],

  async setup() {
    return {
      autofillDetector: {
        script() {
          return PAGE_SCRIPT;
        },
      },
    };
  },
});
