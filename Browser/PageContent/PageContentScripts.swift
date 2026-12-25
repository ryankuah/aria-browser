import WebKit

/// The scripts Aria adds to web pages: password autofill, passkeys and the video control.
///
/// Autofill and the video control run in their own content world, so pages can't see or call them.
/// The passkey bridge has to replace `navigator.credentials` for the page itself, so it runs in the
/// page's world and only forwards requests; Aria checks the frame's real origin and asks before using one.
/// It runs in every frame, and Aria accepts requests from frames with the page's own origin.
@MainActor
enum PageContentScripts {
    // Native endpoint types are a trust boundary. Each detector runs in its own isolated
    // content world, and only `autofillDetector` can ever issue credential messages.
    struct Detector: RawRepresentable, Hashable, Sendable {
        let rawValue: String

        static let field = Detector(rawValue: "autofillDetector")
        static let video = Detector(rawValue: "videoDetector")

        static func isValid(_ raw: String) -> Bool {
            raw.range(of: #"^[a-zA-Z][a-zA-Z0-9._-]{0,63}$"#, options: .regularExpression) != nil
        }

        var permission: String { "site-script:" + rawValue }
        @MainActor var world: WKContentWorld { .world(name: "Aria.Detector." + rawValue) }

        func accepts(_ type: String) -> Bool {
            if type == "frameScrolled" || type == "frameUnload" || type == "target" || type == "targetHide" {
                return true
            }
            if self == .field {
                return type.hasPrefix("autofill") || type == "submitted" || type == "username"
            }
            if self == .video {
                return type.hasPrefix("video")
            }
            return false
        }

        @MainActor var installed: Bool {
            let runtime = AddonRuntime.shared
            return runtime.isReady && !runtime.safeMode && runtime.detectorScripts[rawValue] != nil
        }

        @MainActor static var installedDetectors: [Detector] {
            let runtime = AddonRuntime.shared
            guard runtime.isReady && !runtime.safeMode else { return [] }
            return runtime.detectorScripts.keys.sorted().map(Detector.init(rawValue:))
        }

        @MainActor static var activeWorlds: [Detector] {
            var seen: Set<String> = [field.rawValue, video.rawValue]
            var result: [Detector] = [.field, .video]
            for detector in installedDetectors where seen.insert(detector.rawValue).inserted {
                result.append(detector)
            }
            return result
        }
    }
    /// Message handler for page detectors, in each detector's isolated `world`.
    static let handlerName = "ariaPageContent"
    /// Message handler for the passkey bridge, in the page's world.
    static let passkeyHandlerName = "ariaPasskey"

    static func userScripts(for settings: PageContentSettings) -> [WKUserScript] {
        let json = settings.scriptJSON
        var scripts: [WKUserScript] = []
        for detector in Detector.installedDetectors where !AddonRuntime.shared.safeMode {
            guard let source = AddonRuntime.shared.detectorScripts[detector.rawValue] else { continue }
            scripts.append(WKUserScript(source: frame, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: detector.world))
            scripts.append(WKUserScript(source: source.replacingOccurrences(of: "__ARIA_SETTINGS__", with: json),
                                        injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: detector.world))
        }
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
        return "globalThis.__ariaAutofill && globalThis.__ariaAutofill.update(\(json)); globalThis.__ariaVideo && globalThis.__ariaVideo.update(\(json)); globalThis.__ariaDetectorUpdate && globalThis.__ariaDetectorUpdate(\(json));"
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
