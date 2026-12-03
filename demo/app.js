// Music Box clickable demo: renders the design's screens (screens.js, made
// by demo/build.py) in one page and moves between them like a phone app.
//
// The design runtime used React; this replaces it with what the screens
// actually need: {{ path }} values, <sc-if>, <sc-for>, click / change
// handlers and a Component class with state + setState. A state change
// re-renders the screen and patches the page in place, so colours and
// switches can ease instead of being replaced.
"use strict";
(() => {
  const SCREENS = window.MB_SCREENS;
  const SVG = "http://www.w3.org/2000/svg";
  const BOOL = new Set(["checked", "disabled", "readonly", "selected", "hidden", "required", "multiple"]);
  const TABS = new Set(["Main", "Library", "Messages", "Routines", "More"]);
  const MODALS = new Set(["Record"]); // opens as a sheet from the bottom
  const ONBOARDING = new Set(["Welcome", "CreateAccount", "CreateProfile", "ConnectDevice", "SetupDone"]);
  const START = "Welcome";
  const MAX_KEPT = 8; // screens kept in the page (state, scroll) besides the back stack
  const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;

  const $ = (id) => document.getElementById(id);
  const device = $("device");
  const viewport = $("viewport");
  const toasts = $("toasts");

  // =============================================================== engine ==
  class DCLogic {
    constructor(update) {
      this.state = undefined;
      this._update = update;
    }
    setState(patch) {
      this.state = { ...(this.state || {}), ...patch };
      this._update();
    }
  }

  const compiled = new Map();
  function compile(name) {
    let c = compiled.get(name);
    if (c) return c;
    const tpl = document.createElement("template");
    tpl.innerHTML = SCREENS[name].html;
    let id = 0;
    // Every template node gets an id, so a re-render can find the node it
    // already drew; subtrees with nothing dynamic are copied as they are.
    (function mark(node) {
      let isStatic = true;
      for (const ch of node.childNodes) {
        ch._tid = ++id;
        if (ch.nodeType === 3) {
          if (ch.data.includes("{{")) isStatic = false;
        } else if (ch.nodeType === 1) {
          const own =
            !ch.localName.startsWith("sc-") &&
            ![...ch.attributes].some((a) => a.value.includes("{{") || a.name.startsWith("data-on-"));
          ch._static = mark(ch) && own;
          if (!ch._static) isStatic = false;
        }
      }
      return isStatic;
    })(tpl.content);
    const make = SCREENS[name].logic;
    c = { root: tpl.content, Logic: make ? make(DCLogic) : null };
    compiled.set(name, c);
    return c;
  }

  const lookup = (path, scope) => {
    if (path === "true") return true;
    if (path === "false") return false;
    if (/^-?\d+(\.\d+)?$/.test(path)) return Number(path);
    let v = scope;
    for (const k of path.split(".")) {
      if (v == null) return undefined;
      v = v[k];
    }
    return v;
  };
  const ONE = /^\s*\{\{\s*([^}]*?)\s*\}\}\s*$/;
  const ANY = /\{\{\s*([^}]*?)\s*\}\}/g;
  const evaluate = (text, scope) => {
    const one = ONE.exec(text);
    if (one) return lookup(one[1], scope);
    return text.replace(ANY, (_, p) => {
      const v = lookup(p, scope);
      return v == null || v === false ? "" : String(v);
    });
  };
  const truthy = (v) => !!v && v !== "false";

  function build(node, scope, out) {
    for (const t of node.childNodes) {
      if (t.nodeType === 3) {
        const v = t.data.includes("{{") ? evaluate(t.data, scope) : t.data;
        const text = document.createTextNode(v == null || v === false ? "" : String(v));
        text._tid = t._tid;
        out.appendChild(text);
        continue;
      }
      if (t.nodeType !== 1) continue;
      if (t._static) {
        const copy = t.cloneNode(true);
        copy._tid = t._tid;
        copy._static = true;
        out.appendChild(copy);
        continue;
      }
      const tag = t.localName;
      if (tag === "sc-if") {
        if (truthy(evaluate(t.getAttribute("value"), scope))) build(t, scope, out);
        continue;
      }
      if (tag === "sc-for") {
        const as = t.getAttribute("as");
        for (const item of evaluate(t.getAttribute("list"), scope) || []) build(t, { ...scope, [as]: item }, out);
        continue;
      }
      const el = t.namespaceURI === SVG ? document.createElementNS(SVG, tag) : document.createElement(tag);
      el._tid = t._tid;
      for (const a of t.attributes) {
        const v = a.value.includes("{{") ? evaluate(a.value, scope) : a.value;
        if (a.name === "data-on-click") el._onClick = v;
        else if (a.name === "data-on-change") el._onChange = v;
        else if (BOOL.has(a.name)) {
          if (truthy(v)) el.setAttribute(a.name, "");
        } else if (a.name.startsWith("aria-")) el.setAttribute(a.name, String(v));
        else if (v != null && v !== false) el.setAttribute(a.name, v === true ? "" : String(v));
      }
      build(t, scope, el);
      out.appendChild(el);
    }
  }

  // Patches `live` to match `fresh`, reusing nodes drawn from the same
  // template node. New nodes are collected in `added` (to fade them in).
  function patchChildren(live, fresh, added) {
    const pool = new Map();
    for (const n of live.childNodes) {
      if (!pool.has(n._tid)) pool.set(n._tid, []);
      pool.get(n._tid).push(n);
    }
    let ref = live.firstChild;
    for (const f of [...fresh.childNodes]) {
      const l = pool.get(f._tid)?.shift();
      let n = f;
      if (l) {
        patchNode(l, f, added);
        n = l;
      } else added.push(f);
      if (n === ref) ref = ref.nextSibling;
      else live.insertBefore(n, ref);
    }
    for (const left of pool.values()) for (const n of left) n.remove();
  }

  function patchNode(l, f, added) {
    if (l.nodeType === 3) {
      if (l.data !== f.data) l.data = f.data;
      return;
    }
    if (l._static) return;
    for (const a of [...l.attributes]) if (a.name !== "class" && !f.hasAttribute(a.name)) l.removeAttribute(a.name);
    for (const a of f.attributes) if (l.getAttribute(a.name) !== a.value) l.setAttribute(a.name, a.value);
    l._onClick = f._onClick;
    l._onChange = f._onChange;
    if (l.localName === "input" || l.localName === "textarea") {
      const v = f.getAttribute("value");
      if (v != null && l !== document.activeElement && l.value !== v) l.value = v;
      if (l.type === "checkbox" || l.type === "radio") l.checked = f.hasAttribute("checked");
    }
    patchChildren(l, f, added);
  }

  // =============================================================== screens ==
  const kept = new Map(); // name → screen
  let current = null;
  let screenH = 844;

  function screenFor(name) {
    let s = kept.get(name);
    if (s) return s;
    const { root, Logic } = compile(name);
    const wrap = document.createElement("div");
    wrap.className = "screen";
    const scroll = document.createElement("div");
    scroll.className = "scroll";
    const dim = document.createElement("div");
    dim.className = "dim";
    wrap.append(scroll, dim);
    s = { name, wrap, scroll, dim, root: null, used: 0, scrollTop: 0, seconds: 32 };
    let queued = false;
    s.render = () => {
      const vals = (s.logic && s.logic.renderVals()) || {};
      const fresh = document.createElement("div");
      build(root, vals, fresh);
      if (!s.root) {
        scroll.append(...fresh.childNodes);
        s.root = scroll.querySelector(":scope > div");
        s.root.classList.add("mb-root");
      } else {
        const added = [];
        patchChildren(scroll, fresh, added);
        fadeIn(added);
      }
      enhance(s);
    };
    s.logic = Logic
      ? new Logic(() => {
          if (queued) return;
          queued = true;
          queueMicrotask(() => {
            queued = false;
            s.render();
          });
        })
      : null;
    viewport.append(wrap);
    s.render();
    kept.set(name, s);
    return s;
  }

  function forget() {
    const keep = new Set(stack);
    const old = [...kept.values()].filter((s) => s !== current && !keep.has(s.name)).sort((a, b) => a.used - b.used);
    while (kept.size > MAX_KEPT + keep.size && old.length) {
      const s = old.shift();
      s.wrap.remove();
      kept.delete(s.name);
    }
  }

  function fadeIn(nodes) {
    if (reduced) return;
    for (const n of nodes) {
      if (n.nodeType !== 1 || n.closest(".mb-wave")) continue;
      const icon = n.localName === "svg";
      n.animate(
        icon
          ? [{ opacity: 0, transform: "scale(.6) rotate(-20deg)" }, { opacity: 1, transform: "none" }]
          : [{ opacity: 0, transform: "translateY(8px)" }, { opacity: 1, transform: "none" }],
        { duration: icon ? 220 : 300, easing: "cubic-bezier(.2,.8,.2,1)" },
      );
    }
  }

  // Things that need layout: room for the tab bar and for buttons pinned to
  // the bottom of the design, and how far each switch knob travels.
  function fit(s) {
    const root = s.root;
    const nav = root.querySelector('nav[aria-label="Main"]');
    root.style.setProperty("--mb-nav", (nav ? nav.offsetHeight : 0) + "px");
    let pad = 0;
    for (const el of root.querySelectorAll('[style*="position:absolute"][style*="bottom:"]')) {
      if (el === nav || el.offsetParent !== root || el.offsetWidth < root.clientWidth * 0.6) continue;
      pad = Math.max(pad, el.offsetHeight + parseFloat(getComputedStyle(el).bottom) + 12);
    }
    root.style.setProperty("--mb-pad", pad + "px");
    for (const sw of root.querySelectorAll('[role="switch"] > span')) {
      const knob = sw.firstElementChild;
      if (!knob || sw.style.getPropertyValue("--mb-travel")) continue;
      const cs = getComputedStyle(sw);
      const inner = sw.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
      sw.style.setProperty("--mb-travel", Math.max(0, inner - knob.offsetWidth) + "px");
    }
  }

  // After every render: recording and playback, which the design draws
  // standing still.
  function enhance(s) {
    if (s.name === "Record") record(s);
    else {
      const play = s.root.querySelector('button[aria-label^="Pause"], button[aria-label^="Play"]');
      const playing = !!play && /^Pause/.test(play.getAttribute("aria-label"));
      if (playing && !s.play) startPlayback(s, play);
      else if (!playing && s.play) stopPlayback(s, false);
      else if (s.play) s.play.draw();
    }
    if (s === current) fit(s);
  }

  const mmss = (t) => `${Math.floor(t / 60)}:${String(Math.floor(t) % 60).padStart(2, "0")}`;

  function record(s) {
    const main = s.root.querySelector('button[aria-label="Pause"], button[aria-label="Resume"]');
    if (!s.timerEl) {
      s.timerEl = [...s.root.querySelectorAll("p")].find((p) => /^\d+:\d\d$/.test(p.textContent.trim()));
      const wave = [...s.root.querySelectorAll("div")].find(
        (d) => d.children.length >= 20 && [...d.children].every((c) => c.style.width === "4px"),
      );
      if (wave) wave.classList.add("mb-wave");
    }
    if (main) main.classList.add("mb-pulse");
    if (s.timerEl) s.timerEl.textContent = mmss(s.seconds);
    s.recording = !main || main.getAttribute("aria-label") === "Pause";
    s.wrap.classList.toggle("mb-paused", !s.recording);
    tick(s);
  }

  function tick(s) {
    const run = s.name === "Record" && s.recording && s === current;
    if (run && !s.clock) {
      s.clock = setInterval(() => {
        s.seconds = Math.min(s.seconds + 1, 300);
        if (s.timerEl) s.timerEl.textContent = mmss(s.seconds);
      }, 1000);
    } else if (!run && s.clock) {
      clearInterval(s.clock);
      s.clock = null;
    }
  }

  function startPlayback(s, button) {
    const pair = [...s.root.querySelectorAll("div")].find(
      (d) =>
        d.children.length === 2 &&
        [...d.children].every((x) => x.localName === "span" && /^\d+:\d\d$/.test(x.textContent.trim())),
    );
    if (!pair) return;
    const [elapsedEl, totalEl] = pair.children;
    const secs = (t) => t.split(":").reduce((m, x) => m * 60 + Number(x), 0);
    const total = secs(totalEl.textContent.trim());
    const box = pair.previousElementSibling;
    const bars = box && box.children.length >= 20 ? [...box.children] : null;
    const fill = box && !bars ? [...box.querySelectorAll("div")].find((d) => d.style.width.endsWith("%")) : null;
    let t = s.playedTo ?? secs(elapsedEl.textContent.trim());
    if (t >= total) t = 0;
    const draw = () => {
      elapsedEl.textContent = mmss(t);
      const upTo = (t / total) * (bars ? bars.length : 1);
      if (bars) bars.forEach((b, i) => {
        b.classList.toggle("mb-played", i < upTo);
        b.classList.toggle("mb-unplayed", i >= upTo);
      });
      if (fill) fill.style.width = `${((t / total) * 100).toFixed(1)}%`;
    };
    if (fill) fill.style.transition = "width .25s linear";
    s.play = {
      button,
      draw,
      timer: setInterval(() => {
        t = Math.min(t + 0.25, total);
        s.playedTo = t;
        draw();
        if (t >= total) {
          s.playedTo = 0;
          stopPlayback(s, true);
        }
      }, 250),
    };
    draw();
  }

  function stopPlayback(s, pressPause) {
    if (!s.play) return;
    clearInterval(s.play.timer);
    const { button } = s.play;
    s.play = null;
    // Reached the end, or left the screen: press pause so the button resets.
    if (pressPause && /^Pause/.test(button.getAttribute("aria-label") || "")) button.click();
  }

  // ================================================================= taps ==
  const label = (el) =>
    (el.getAttribute("aria-label") || el.textContent || "").replace(/\s+/g, " ").trim().split(/(?<=[a-z])(?=[A-Z])/)[0];

  // What the buttons the design leaves without an action do in the demo.
  const ACTIONS = [
    [/^Send invitation/, { busy: 900, toast: "Invitation sent", go: "Family", back: true }],
    [/^(Send now|Schedule message|Send and link card)$/, { busy: 1000, toast: "Message on its way to Maria's box", go: "Messages", dismiss: true }],
    [/^Save draft$/, { toast: "Saved as a draft", go: "Messages", dismiss: true }],
    [/^Sync now/, { busy: 1400, toast: "Everything is up to date on the box" }],
    [/^Resend/, { busy: 700, toast: "Invitation sent again" }],
    [/^Start again/, { run: (s) => { s.seconds = 0; if (s.timerEl) s.timerEl.textContent = "0:00"; } }],
    [/^Send to the box/, { busy: 900, toast: "It's already on Maria's box" }],
    [/^Register a new card/, { toast: "Now place the card on the box…" }],
    [/^Pair again|^Change Wi-Fi/, { toast: "That needs the real box nearby" }],
    [/^Delete/, { toast: "Nothing is deleted in the demo" }],
  ];

  viewport.addEventListener("click", (e) => {
    const s = current;
    if (busy || !s || !s.wrap.contains(e.target)) return e.preventDefault();
    for (let n = e.target; n && n !== s.wrap; n = n.parentNode) {
      if (n._onClick) {
        if (n.localName === "a") e.preventDefault();
        return n._onClick(e);
      }
      if (n.localName === "a" && n.hasAttribute("href")) {
        e.preventDefault();
        const to = /^([A-Za-z]+)\.dc\.html$/.exec(n.getAttribute("href"));
        if (!to) return toast("That part isn't in the demo yet");
        return onNav(to[1], { back: /^(back|cancel)/i.test(n.getAttribute("aria-label") || "") });
      }
      if (n.localName === "button" || n.getAttribute?.("role") === "button") return act(s, n);
    }
  });

  function act(s, button) {
    const action = (ACTIONS.find(([re]) => re.test(label(button))) || [])[1];
    if (!action) return toast("Just a demo: this button does nothing here");
    if (action.run) return action.run(s);
    const finish = () => {
      button.classList.remove("mb-busy");
      if (action.toast) toast(action.toast);
      if (action.go) onNav(action.go, action);
    };
    if (!action.busy) return finish();
    button.classList.add("mb-busy");
    setTimeout(finish, action.busy);
  }

  // Text fields and sliders report every keystroke; ticks, radios and lists
  // report the change (both would flip a tick twice).
  const instant = (el) => el.localName === "textarea" || (el.localName === "input" && !/^(checkbox|radio)$/.test(el.type));
  viewport.addEventListener("input", (e) => instant(e.target) && e.target._onChange?.(e));
  viewport.addEventListener("change", (e) => !instant(e.target) && e.target._onChange?.(e));
  viewport.addEventListener("submit", (e) => e.preventDefault());

  // =========================================================== navigation ==
  let stack = [];

  // Like a phone app: deeper screens slide in, Back slides them out, tabs
  // cross-fade and the recorder opens as a sheet.
  function onNav(to, { back = false, dismiss = false } = {}) {
    if (!SCREENS[to]) return toast("That part isn't in the demo yet");
    const top = stack.length - 1;
    const from = stack[top];
    if (dismiss) {
      const base = stack.findIndex((n) => MODALS.has(n));
      if (base > 0 && stack[base - 1] === to) return goBack(base - 1, "dismiss");
      return show(to, "dismiss", [to], "replace");
    }
    const i = stack.lastIndexOf(to);
    if (i >= 0 && i < top) return goBack(i);
    if (back) return top > 0 ? goBack(top - 1) : show(to, "back", [to], "replace");
    if (TABS.has(to)) return show(to, ONBOARDING.has(from) ? "enter" : "tab", [to], "replace");
    if (MODALS.has(to)) return show(to, "modal", [...stack, to], "push");
    return show(to, "push", [...stack, to], "push");
  }

  // Back through the browser history, so the phone's own back button and
  // the app's Back links stay in step.
  let pendingBack = null;
  function goBack(i, kind) {
    const k = stack.length - 1 - i;
    kind = kind || (MODALS.has(stack[i + 1]) ? "dismiss" : "back");
    const newStack = stack.slice(0, i + 1);
    const depth = history.state?.depth || 1;
    if (k > 0 && depth - k >= 1) {
      pendingBack = { to: stack[i], kind, stack: newStack };
      history.go(-k);
    } else show(stack[i], kind, newStack, "replace");
  }

  let historyDepth = 1;
  addEventListener("popstate", (ev) => {
    if (pendingBack) {
      const p = pendingBack;
      pendingBack = null;
      return show(p.to, p.kind, p.stack, "replace");
    }
    const target = fromHash() || START;
    const depth = ev.state?.depth || 1;
    const i = stack.lastIndexOf(target);
    let kind, newStack;
    if (i >= 0 && i < stack.length - 1) {
      kind = MODALS.has(stack[i + 1]) ? "dismiss" : "back";
      newStack = stack.slice(0, i + 1);
    } else if (depth > historyDepth) {
      kind = MODALS.has(target) ? "modal" : "push";
      newStack = [...stack, target];
    } else {
      kind = "back";
      newStack = [target];
    }
    // The browser may already have animated the swipe itself.
    if (ev.hasUAVisualTransition) kind = "none";
    show(target, kind, newStack, "replace");
  });

  function remember(name, mode) {
    const url = "#/" + name;
    if (mode === "push") {
      historyDepth = (history.state?.depth || 1) + 1;
      history.pushState({ name, depth: historyDepth }, "", url);
    } else {
      historyDepth = history.state?.depth || 1;
      history.replaceState({ name, depth: historyDepth }, "", url);
    }
  }

  const fromHash = () => {
    const n = decodeURIComponent(location.hash.replace(/^#\/?/, ""));
    return SCREENS[n] ? n : null;
  };

  let busy = false;
  let queued = null;

  async function show(to, kind, newStack, mode) {
    if (busy) {
      queued = [to, kind, newStack, mode];
      return;
    }
    if (current && current.name === to) {
      stack = newStack;
      remember(to, mode === "push" ? "replace" : mode);
      return;
    }
    busy = true;
    const from = current;
    const next = screenFor(to);
    next.used = performance.now();
    if (from) {
      from.scrollTop = from.scroll.scrollTop;
      if (from.play) stopPlayback(from, true);
    }
    current = next;
    next.wrap.classList.add("on");
    next.scroll.scrollTop = next.scrollTop;
    fit(next);
    if (from) tick(from);
    tick(next);
    await transition(from, next, reduced && kind !== "none" ? "tab" : kind);
    stack = newStack;
    remember(to, mode);
    markTour(to);
    forget();
    busy = false;
    if (queued) {
      const q = queued;
      queued = null;
      show(...q);
    }
  }

  // How the incoming and outgoing screens move. `under`: the incoming one
  // waits below (Back, closing a sheet). `round`: the screen a sheet pushes
  // back gets rounded corners, like a card.
  const T = {
    push: { ms: 420, lift: "next", next: ["translateX(100%)", "none"], from: ["none", "translateX(-28%)"], fromDim: [0, 0.14] },
    back: { ms: 380, lift: "from", under: true, from: ["none", "translateX(100%)"], next: ["translateX(-28%)", "none"], nextDim: [0.14, 0] },
    modal: { ms: 440, lift: "next", round: "from", next: ["translateY(100%)", "none"], from: ["none", "scale(.93)"], fromDim: [0, 0.22] },
    dismiss: { ms: 400, lift: "from", under: true, round: "next", from: ["none", "translateY(100%)"], next: ["scale(.93)", "none"], nextDim: [0.22, 0] },
    tab: { ms: 200, ease: "ease-out", fade: true },
    enter: { ms: 460, ease: "cubic-bezier(.2,.8,.2,1)", fade: true, next: ["scale(1.04)", "none"] },
    none: { ms: 0 },
  };

  async function transition(from, next, kind) {
    const t = T[kind] || T.push;
    if (!from || !t.ms) {
      if (from) from.wrap.classList.remove("on");
      return;
    }
    from.wrap.style.zIndex = t.under ? 2 : 1;
    next.wrap.style.zIndex = t.under ? 1 : 2;
    from.wrap.classList.add("moving");
    next.wrap.classList.add("moving");
    if (t.lift) (t.lift === "next" ? next : from).wrap.classList.add("lift");
    const opts = { duration: t.ms, easing: t.ease || "cubic-bezier(.32,.72,0,1)", fill: "both" };
    const r = "16px";
    const corners = (who, i) => (t.round === who ? { borderRadius: (who === "from") === (i === 1) ? r : "0px" } : {});
    const anims = [];
    if (t.next || t.fade) {
      anims.push(next.wrap.animate([0, 1].map((i) => ({
        transform: t.next ? t.next[i] : "none",
        opacity: t.fade && !i ? 0 : 1,
        ...corners("next", i),
      })), opts));
    }
    if (t.from) anims.push(from.wrap.animate([0, 1].map((i) => ({ transform: t.from[i], ...corners("from", i) })), opts));
    if (t.fromDim) anims.push(from.dim.animate([{ opacity: t.fromDim[0] }, { opacity: t.fromDim[1] }], opts));
    if (t.nextDim) anims.push(next.dim.animate([{ opacity: t.nextDim[0] }, { opacity: t.nextDim[1] }], opts));
    await Promise.all(anims.map((a) => a.finished.catch(() => {})));
    from.wrap.classList.remove("on", "lift", "moving");
    next.wrap.classList.remove("lift", "moving");
    for (const a of anims) a.cancel();
    from.wrap.style.zIndex = next.wrap.style.zIndex = "";
  }

  // ================================================================ toast ==
  function toast(text) {
    while (toasts.children.length > 1) toasts.firstElementChild.remove();
    const el = document.createElement("div");
    el.className = "toast";
    el.textContent = text;
    toasts.append(el);
    el.animate([{ opacity: 0, transform: "translateY(14px) scale(.96)" }, { opacity: 1, transform: "none" }], {
      duration: 260,
      easing: "cubic-bezier(.2,.8,.2,1)",
    });
    setTimeout(() => {
      el.animate([{ opacity: 1 }, { opacity: 0, transform: "translateY(6px)" }], { duration: 200, fill: "forwards" })
        .finished.then(() => el.remove(), () => el.remove());
    }, 2600);
  }

  // =============================================================== layout ==
  // Phones: the page is 390 px wide (viewport meta), like the design. Big
  // screens: a 390 × 844 phone, zoomed down if the window is short.
  const framed = matchMedia("(min-width: 760px) and (min-height: 560px)");
  function layout() {
    const zoom = framed.matches ? Math.min(1, (innerHeight - 72) / 844) : 1;
    device.style.zoom = zoom;
    screenH = framed.matches ? 844 : device.clientHeight;
    device.style.setProperty("--screen-h", screenH + "px");
    if (current) fit(current);
  }
  addEventListener("resize", layout);
  layout();

  // ================================================================= tour ==
  const TOUR = [
    ["First-time setup", "Welcome"],
    ["Home", "Main"],
    ["Send a voice message", "Record", ["Messages"]],
    ["Music library", "Library"],
    ["Routines", "Routines"],
    ["Family and permissions", "Family", ["More"]],
    ["The box and its settings", "Device", ["More"]],
    ["When the box is offline", "MainOffline"],
  ];
  const tour = $("tour");
  for (const [text, name, base = []] of TOUR) {
    const b = document.createElement("button");
    b.type = "button";
    b.textContent = text;
    b.dataset.screen = name;
    b.addEventListener("click", () => show(name, "enter", [...base, name], "push"));
    tour.append(b);
  }
  function markTour(name) {
    for (const b of tour.children) b.setAttribute("aria-current", String(b.dataset.screen === name));
  }
  const qr = $("qr");
  qr.querySelector("img").addEventListener("load", () => (qr.hidden = false));

  // ================================================================ start ==
  const first = fromHash() || START;
  history.replaceState({ name: first, depth: 1 }, "", "#/" + first);
  show(first, "none", [first], "replace");
  document.fonts.ready.then(() => {
    if (current) fit(current);
    const splash = $("splash");
    setTimeout(() => {
      splash
        .animate([{ opacity: 1 }, { opacity: 0 }], { duration: reduced ? 1 : 360, easing: "ease-out", fill: "forwards" })
        .finished.then(() => splash.remove());
    }, 500);
  });
})();
