/* COPYCAT! Type what nobody else will. Last cat standing wins. */
(() => {
"use strict";
const $ = (s, el = document) => el.querySelector(s);
const db = window.supabase.createClient(COPYCAT.url, COPYCAT.key);
const LOBBY = 10, QLEN = 18, ANS = 12.5, NQ = 5, GAME = NQ * QLEN; // a match id = epoch second its first question opens
const LEVELS = ["Warm up", "Getting tricky", "Harder", "Very hard", "FINAL ROUND"];

/* ---------- art ---------- */
const catImg = skin => `img/cat${(skin | 0) % 8}.webp`;
function img(src, cls) { const i = document.createElement("img"); i.src = src; i.alt = ""; i.draggable = false; if (cls) i.className = cls; return i; }
["mimi-sniff","mimi-safe","mimi-boom","mimi-crown","boom"].concat([0,1,2,3,4,5,6,7].map(i => "cat" + i)).forEach(n => { new Image().src = `img/${n}.webp`; });
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };

/* ---------- sound ---------- */
let actx = null, muted = localStorage.getItem("cc_mute") === "1";
const muteBtn = $("#mute");
muteBtn.textContent = muted ? "🔇" : "🔊";
muteBtn.onclick = () => { muted = !muted; localStorage.setItem("cc_mute", muted ? "1" : "0"); muteBtn.textContent = muted ? "🔇" : "🔊"; };
function tone(f, t = 0, d = .12, type = "sine", v = .15, f2) {
  if (muted) return;
  try {
    actx = actx || new (window.AudioContext || window.webkitAudioContext)();
    const o = actx.createOscillator(), g = actx.createGain(), s = actx.currentTime + t;
    o.type = type; o.frequency.setValueAtTime(f, s); if (f2) o.frequency.exponentialRampToValueAtTime(f2, s + d);
    g.gain.setValueAtTime(v, s); g.gain.exponentialRampToValueAtTime(.001, s + d);
    o.connect(g).connect(actx.destination); o.start(s); o.stop(s + d + .02);
  } catch (e) {}
}
const sfx = {
  pop: () => tone(600, 0, .08, "triangle", .12, 900),
  tick: () => tone(1000, 0, .05, "square", .06),
  go: () => [523, 659, 784, 1046].forEach((f, i) => tone(f, i * .08, .2, "triangle", .14)),
  safe: () => [660, 880, 1320].forEach((f, i) => tone(f, i * .1, .3, "sine", .14)),
  boom: () => { tone(120, 0, .5, "sawtooth", .3, 30); tone(700, .35, .4, "triangle", .12, 350); },
  win: () => [523, 659, 784, 659, 784, 1046].forEach((f, i) => tone(f, i * .12, .25, "triangle", .15)),
};
document.addEventListener("pointerdown", e => { if (e.target.closest("button")) sfx.pop(); }, true);

/* ---------- state ---------- */
let me = JSON.parse(localStorage.getItem("cc_me") || "null") || {};
me = { name: me.name || "", skin: Number.isInteger(me.skin) ? me.skin : Math.floor(Math.random() * 8) };
let key = localStorage.getItem("cc_key");
if (!key) { key = crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random(); localStorage.setItem("cc_key", key); }
let myId = localStorage.getItem("cc_pid"), myMatch = null, lobbyMatch = null, offset = 0;
let st = null, stFor = null, lastView = "", myAnswers = {}, celebrated = {};
const save = () => localStorage.setItem("cc_me", JSON.stringify(me));
const now = () => Date.now() / 1000 + offset;
const mm = s => { s = Math.max(0, Math.ceil(s)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; };
function toast(msg) { const t = $("#toast"); t.textContent = msg; t.classList.remove("hidden"); clearTimeout(toast.t); toast.t = setTimeout(() => t.classList.add("hidden"), 3000); }
const errMsg = e => (e && e.message) || "Something went wrong. Try again!";

/* ---------- home ---------- */
const nameIn = $("#nameIn"), myCatBtn = $("#myCat");
nameIn.value = me.name;
const drawMyCat = () => { myCatBtn.textContent = ""; myCatBtn.append(img(catImg(me.skin))); };
drawMyCat();
myCatBtn.onclick = () => { me.skin = (me.skin + 1) % 8; save(); drawMyCat(); myCatBtn.classList.remove("spin"); void myCatBtn.offsetWidth; myCatBtn.classList.add("spin"); };
$("#joinForm").onsubmit = async e => {
  e.preventDefault();
  me.name = nameIn.value.trim().slice(0, 16);
  if (!me.name) { nameIn.focus(); nameIn.classList.add("wiggle"); setTimeout(() => nameIn.classList.remove("wiggle"), 500); return toast("Give your cat a name first!"); }
  save();
  if (myMatch != null && now() < myMatch + GAME) return openArena();
  await join();
};
async function join() {
  const b = $("#playBtn"); b.disabled = true;
  const { data, error } = await db.rpc("enter", { p_key: key, p_name: me.name, p_skin: me.skin });
  b.disabled = false;
  if (error) return toast(errMsg(error));
  offset = data.now - Date.now() / 1000;
  myId = data.player_id; localStorage.setItem("cc_pid", myId);
  myMatch = data.match; lobbyMatch = data.match; myAnswers = {}; st = null; lastView = "";
  openArena(); fetchState(true);
}
function tickHome() {
  const open = lobbyMatch != null && lobbyMatch > now();
  $("#nextLabel").textContent = open ? "Next game starts in" : "Hit PLAY · a game starts in";
  $("#nextClock").textContent = mm(open ? lobbyMatch - now() : LOBBY);
  $("#nextClock").classList.toggle("soon", open);
}
function drawLobby(state) {
  const box = $("#lobbyCats"), list = (state && state.entrants) || [];
  const sig = list.map(e => e.player_id).join();
  if (box.dataset.sig === sig) return; box.dataset.sig = sig; box.textContent = "";
  list.slice(-14).forEach((e, i) => { const d = el("div", "lc"); d.style.animationDelay = (i * 30) + "ms"; d.append(img(catImg(e.skin)), el("span", "", (e.bot ? "🤖 " : "") + e.name)); box.append(d); });
  $("#lobbyCount").textContent = list.length ? `${list.length} cat${list.length > 1 ? "s" : ""} waiting for the next game` : "Be the first cat in!";
}

/* ---------- server state ---------- */
let fetching = false;
async function fetchState(force) {
  if (fetching && !force) return; fetching = true;
  const inGame = myMatch != null && !$("#arena").classList.contains("hidden");
  const target = inGame ? myMatch : null;
  const { data, error } = inGame ? await db.rpc("game_state", { p_match: target }) : await db.rpc("lobby_state");
  fetching = false;
  if (error || !data) return;
  offset = data.now - Date.now() / 1000;
  if (inGame) { if (target === myMatch) { st = data; stFor = target; } }
  else { lobbyMatch = data.match; drawLobby(data.match != null ? data : null); }
  feedFrom(data);
}
function analyse(s, upto) {
  // who is alive after each revealed question
  const ents = (s && s.entrants) || [], reveals = (s && s.reveals) || [];
  const byQ = {}; reveals.forEach(r => (byQ[r.q] = byQ[r.q] || []).push(r));
  const qs = ((s && s.questions) || []).filter(q => upto == null || q.q < upto);
  let alive = ents.map(e => e.player_id), lastQ = -1, winners = null;
  const t = now();
  for (const q of qs) {
    if (t < q.start + ANS) break;
    if (!byQ[q.q] && t < q.start + ANS + 1.5 && (s.now || 0) < q.start + ANS) break; // not fetched yet
    const ok = (byQ[q.q] || []).filter(r => !r.house && r.same === 1).map(r => r.player_id);
    const prev = alive; alive = ok; lastQ = q.q;
    if (!winners && ents.length > 1 && alive.length <= 1) winners = alive.length ? alive : prev;
    if (!winners && ents.length <= 1 && alive.length === 0) winners = [];
    if (winners) break;
  }
  if (!winners && lastQ === NQ - 1) winners = alive;
  return { alive, lastQ, winners, byQ, ents };
}

/* ---------- arena ---------- */
const arena = $("#arena"), stage = $("#arStage");
function openArena() { arena.classList.remove("hidden"); document.body.classList.add("in-game"); lastView = ""; }
// Leaving drops you out of this match for good: PLAY then joins a fresh game instead of reopening this one.
function leaveArena() {
  arena.classList.add("hidden"); document.body.classList.remove("in-game");
  myMatch = null; st = null; stFor = null; myAnswers = {}; lastView = "";
  stage.textContent = ""; $("#arCats").textContent = ""; $("#arCats").dataset.sig = "";
  fetchState(true);
}
$("#arExit").onclick = leaveArena;
document.addEventListener("keydown", e => { if (e.key === "Escape" && !arena.classList.contains("hidden")) leaveArena(); });
function phase() {
  const rel = now() - myMatch;
  if (rel < 0) return { k: "lobby", left: -rel };
  if (rel < GAME) {
    const q = Math.floor(rel / QLEN), inq = rel - q * QLEN;
    return inq < ANS ? { k: "ask", q, left: ANS - inq } : { k: "reveal", q, left: QLEN - inq };
  }
  return { k: "end", left: 0 };
}
function tickArena() {
  if (arena.classList.contains("hidden") || myMatch == null) return;
  const p = phase(), a = st && stFor === myMatch ? analyse(st) : null;
  const iAmAlive = !a || a.lastQ < 0 || a.alive.includes(myId);
  let view;
  if (p.k === "lobby") view = p.left <= 4 ? "count" + Math.ceil(p.left - 1) : "lobby";
  else if (a && a.winners && !(p.k === "reveal" && a.lastQ === p.q)) view = "win";
  else if (p.k === "ask") view = (iAmAlive ? "ask" : "watch") + p.q;
  else if (p.k === "reveal") view = "rev" + p.q + (a && a.lastQ >= p.q ? "ok" : "wait");
  else view = a && a.winners ? "win" : "end";
  // header + timer
  $("#arAlive").textContent = a ? (a.lastQ < 0 ? a.ents.length : a.alive.length) : "…";
  $("#arRound").textContent = p.k === "lobby" ? "LOBBY" : (view === "win" || view === "end") ? "GAME OVER" : `ROUND ${p.q + 1}/5 · ${LEVELS[p.q]}`;
  const total = p.k === "lobby" ? LOBBY : p.k === "ask" ? ANS : p.k === "reveal" ? QLEN - ANS : 1;
  const bar = $("#arBar");
  bar.style.transform = `scaleX(${Math.max(0, Math.min(1, p.left / total))})`;
  bar.className = p.k === "ask" && p.left < 4 ? "hurry" : "";
  if (p.k === "ask" && iAmAlive && p.left < 3.2 && Math.ceil(p.left) !== tickArena.lt) { tickArena.lt = Math.ceil(p.left); sfx.tick(); }
  // live bits that change without re-rendering
  const tl = $(".big-left", stage); if (tl) tl.textContent = Math.max(0, Math.ceil(p.left));
  const ac = $(".answered", stage); if (ac && st && p.q != null) { const n = (st.answered || {})[p.q] || 0; ac.textContent = `${n} answer${n === 1 ? "" : "s"} locked in`; }
  drawArenaCats(a);
  if (view === lastView) return;
  lastView = view;
  render(view, p, a);
}
function drawArenaCats(a) {
  const box = $("#arCats"); if (!a) return;
  const sig = a.ents.map(e => e.player_id + (a.lastQ < 0 || a.alive.includes(e.player_id) ? 1 : 0)).join();
  if (box.dataset.sig === sig) return; box.dataset.sig = sig; box.textContent = "";
  a.ents.forEach((e, i) => {
    const alive = a.lastQ < 0 || a.alive.includes(e.player_id);
    const d = el("div", "ac" + (alive ? "" : " dead") + (e.player_id === myId ? " me" : ""));
    d.style.animationDelay = (i % 7) * 0.15 + "s";
    d.append(img(alive ? catImg(e.skin) : "img/boom.webp"), el("span", "", (e.bot ? "🤖 " : "") + e.name)); box.append(d);
  });
}
function render(view, p, a) {
  stage.textContent = "";
  const card = el("div", "ar-card pop-in"); stage.append(card);
  if (view === "lobby") {
    card.append(img("img/mimi-sniff.webp", "ar-mimi bob"), el("h2", "ar-h", "Get ready!"),
      el("p", "ar-sub", "5 questions · 12 seconds each · type anything"),
      el("div", "big-left", Math.ceil(p.left)), el("p", "ar-hint", "Tip: house cats already took the obvious answers 😼"));
  } else if (view.startsWith("count")) {
    const n = Math.ceil(p.left - 1); card.classList.add("countdown");
    card.append(el("div", "count-num", n > 0 ? String(n) : "GO!"));
    n > 0 ? tone(440 + (4 - n) * 110, 0, .15, "triangle", .14) : sfx.go();
  } else if (view.startsWith("ask")) {
    const q = st && st.questions ? st.questions[p.q] : null;
    if (!q) { lastView = ""; fetchState(); }
    card.classList.add("ask");
    card.append(el("div", "level lv" + p.q, `Round ${p.q + 1} · ${LEVELS[p.q]}`), el("h2", "question", q ? q.text : "Loading question…"));
    const f = el("form", "answer-form"); f.autocomplete = "off";
    const inp = el("input", "answer-in"); inp.maxLength = 30; inp.placeholder = "Type something original…"; inp.setAttribute("aria-label", "Your answer"); inp.enterKeyHint = "send";
    const btn = el("button", "btn lock", "LOCK IT IN"); btn.type = "submit";
    const locked = el("p", "locked-note", myAnswers[p.q] ? `Locked in: "${myAnswers[p.q]}" ✓ (you can still change it)` : "");
    f.append(inp, btn);
    f.onsubmit = async ev => {
      ev.preventDefault(); const v = inp.value.trim(); if (!v) return inp.focus();
      btn.disabled = true;
      const { error } = await db.rpc("answer", { p_key: key, p_match: myMatch, p_q: p.q, p_text: v });
      btn.disabled = false;
      if (error) return toast(errMsg(error));
      myAnswers[p.q] = v; locked.textContent = `Locked in: "${v}" ✓ (you can still change it)`;
      card.classList.remove("locked"); void card.offsetWidth; card.classList.add("locked"); sfx.safe(); burst(btn, 14);
    };
    const foot = el("div", "ask-foot"); foot.append(el("span", "big-left", Math.ceil(p.left)), el("span", "answered", ""));
    card.append(f, locked, foot);
    setTimeout(() => inp.focus({ preventScroll: true }), 60);
  } else if (view.startsWith("watch")) {
    const q = st && st.questions ? st.questions[p.q] : null;
    const foot = el("div", "ask-foot"); foot.append(el("span", "big-left", Math.ceil(p.left)), el("span", "answered", ""));
    card.append(img("img/mimi-boom.webp", "ar-mimi"), el("div", "level lv" + p.q, `Round ${p.q + 1} · ${LEVELS[p.q]}`), el("h2", "question", q ? q.text : ""),
      el("p", "ar-sub", "You exploded, so you're watching. What would you have typed? 👀"), foot);
  } else if (view.startsWith("rev")) {
    renderReveal(card, p, a, view.endsWith("ok"));
  } else if (view === "win") {
    renderWin(card, a);
  } else {
    card.append(img("img/mimi.webp", "ar-mimi bob"), el("h2", "ar-h", "That's the game!"), el("p", "ar-sub", "Hit PLAY AGAIN · the next game starts in 10 seconds or less"));
    const again = el("button", "btn mega", "PLAY AGAIN ▶"); again.onclick = join; card.append(again);
  }
}
function renderReveal(card, p, a, ready) {
  const q = st && st.questions ? st.questions[p.q] : null;
  card.classList.add("reveal");
  card.append(el("div", "level lv" + p.q, `Round ${p.q + 1} results`), el("h2", "question small", q ? q.text : ""));
  if (!ready) { card.append(img("img/mimi-sniff.webp", "ar-mimi sniffing"), el("p", "ar-sub", "Sniffing out the copycats…")); fetchState(true); setTimeout(() => fetchState(true), 800); return; }
  const rows = a.byQ[p.q] || [];
  const mine = rows.find(r => r.player_id === myId);
  const before = analyse(st, p.q);
  const wasAlive = before.lastQ < 0 ? a.ents.some(e => e.player_id === myId) : before.alive.includes(myId);
  const k2 = myMatch + ":" + p.q;
  if (wasAlive) {
    const ban = el("div", "my-banner");
    let boom = true, msg;
    if (!mine) msg = "BOOM! No answer, no cat.";
    else if (mine.house) msg = `BOOM! A house cat already took "${mine.answer}".`;
    else if (mine.same > 1) msg = `COPYCAT! You and ${rows.filter(r => r.norm === mine.norm && r.player_id !== myId).map(r => r.name).join(", ")} both said "${mine.answer}".`;
    else { boom = false; msg = `SAFE! Nobody else said "${mine.answer}".`; }
    ban.classList.add(boom ? "boom" : "safe");
    ban.append(img(boom ? "img/mimi-boom.webp" : "img/mimi-safe.webp"), el("div", "", msg));
    card.append(ban);
    if (!celebrated[k2]) { celebrated[k2] = 1; if (boom) boomFx(); else { sfx.safe(); confetti(); } }
  }
  const groups = {}; rows.forEach(r => (groups[r.norm] = groups[r.norm] || []).push(r));
  const list = Object.values(groups).sort((x, y) => (y.length > 1 || y[0].house) - (x.length > 1 || x[0].house));
  const grid = el("div", "ans-grid");
  if (!list.length) grid.append(el("p", "ar-sub", "Nobody answered! Everyone goes BOOM 💥"));
  list.forEach((g, i) => {
    const bad = g.length > 1 || g[0].house;
    const c = el("div", "ans " + (bad ? "bad" : "good")); c.style.animationDelay = (i * 90) + "ms";
    c.append(el("b", "", g[0].answer), el("small", "", bad ? (g[0].house ? "🤖 house cat had it · " : "") + g.map(r => r.name).join(" + ") + " 💥" : "✨ " + g[0].name));
    if (bad) c.append(img("img/boom.webp", "ans-boom"));
    grid.append(c);
  });
  card.append(grid, el("p", "ar-sub", `${a.alive.length} cat${a.alive.length === 1 ? "" : "s"} still standing`));
}
function renderWin(card, a) {
  const names = a.ents.filter(e => a.winners.includes(e.player_id)).map(e => e.name);
  card.classList.add("win");
  card.append(img("img/mimi-crown.webp", "ar-mimi crowned"));
  if (!names.length) card.append(el("h2", "ar-h", "Everyone exploded! 💥"), el("p", "ar-sub", "Nobody survived. The crown stays with Mimi."));
  else {
    card.append(el("p", "ar-sub", names.length > 1 ? "Shared crown! Last cats standing:" : "Last cat standing:"), el("h2", "winner-name", names.join(" & ")));
    if (a.winners.includes(myId)) card.append(el("p", "you-won", "That's YOU! Most Original Cat 👑"));
  }
  card.append(el("p", "ar-sub", "Hit PLAY AGAIN · the next game starts in 10 seconds or less"));
  const again = el("button", "btn mega", "PLAY AGAIN ▶"); again.onclick = join; card.append(again);
  const k = "win" + myMatch; if (!celebrated[k]) { celebrated[k] = 1; sfx.win(); confetti(); setTimeout(confetti, 600); }
}

/* ---------- feed + hall of fame ---------- */
const feedEl = $("#feed"), seen = new Set();
function feedFrom(s) {
  if (!s || !s.reveals) return;
  const groups = {};
  s.reveals.forEach(r => { const k = s.match + ":" + r.q + ":" + r.norm; (groups[k] = groups[k] || []).push(r); });
  Object.entries(groups).forEach(([k, g]) => {
    if (seen.has(k)) return;
    if (!(g.length > 1 || g[0].house)) return; seen.add(k);
    const txt = g[0].house && g.length === 1 ? `${g[0].name} typed "${g[0].answer}". A house cat had it. BOOM!`
      : `${g.map(r => r.name).join(" and ")} ${g.length === 2 ? "both" : "all"} typed "${g[0].answer}". BOOM!`;
    if (feedEl.querySelector(".muted")) feedEl.textContent = "";
    feedEl.prepend(el("li", "", txt));
    while (feedEl.children.length > 6) feedEl.lastChild.remove();
  });
}
async function loadHall() {
  const { data } = await db.rpc("hall"); if (!data) return;
  const ol = $("#board"); ol.textContent = "";
  if (!data.length) { ol.append(el("li", "muted", "No winners yet. The crown is up for grabs.")); return; }
  data.slice(0, 6).forEach((w, i) => {
    const li = el("li"); li.append(img(catImg(w.skin), "bimg"), el("span", "nm", (i === 0 ? "👑 " : "") + w.name), el("span", "sc", `${w.rounds}/5 rounds`)); ol.append(li);
  });
}

/* ---------- fx ---------- */
function confetti() {
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const fx = $("#fx"), cols = ["#12B5A6", "#FF5A4E", "#FFD23F", "#fff", "#7EC8FF", "#FF9EC7"];
  for (let i = 0; i < 70; i++) {
    const d = el("div", "conf"); d.style.left = Math.random() * 100 + "vw"; d.style.background = cols[i % cols.length];
    d.style.animationDelay = Math.random() * .4 + "s"; d.style.animationDuration = 1.3 + Math.random() + "s";
    fx.append(d); setTimeout(() => d.remove(), 3000);
  }
}
function burst(target, n) {
  const r = target.getBoundingClientRect(), fx = $("#fx");
  for (let i = 0; i < n; i++) {
    const d = el("div", "spark", ["✨", "⭐", "💫"][i % 3]); d.style.left = r.left + r.width / 2 + "px"; d.style.top = r.top + r.height / 2 + "px";
    const ang = Math.PI * 2 * i / n; d.style.setProperty("--dx", Math.cos(ang) * 90 + "px"); d.style.setProperty("--dy", Math.sin(ang) * 90 + "px");
    fx.append(d); setTimeout(() => d.remove(), 800);
  }
}
function boomFx() {
  sfx.boom(); if (navigator.vibrate) navigator.vibrate([80, 40, 160]);
  arena.classList.remove("shake"); void arena.offsetWidth; arena.classList.add("shake");
  const b = img("img/boom.webp", "big-boom"); $("#fx").append(b); setTimeout(() => b.remove(), 1300);
}

/* ---------- loop ---------- */
async function boot() {
  const { data, error } = await db.rpc("server_now");
  if (error) toast("Can't reach the game server. Did you run the new schema.sql?");
  else offset = data - Date.now() / 1000;
  fetchState(); loadHall();
  db.channel("lobby").on("postgres_changes", { event: "INSERT", schema: "public", table: "entrants" }, p => {
    if (p.new && p.new.player_id !== myId && !String(p.new.player_id).startsWith("b0000000")) toast(`🐱 ${p.new.name} just joined!`);
    fetchState(true);
  }).subscribe();
  setInterval(() => fetchState(), 1500);
  setInterval(loadHall, 12000);
}
setInterval(() => { tickHome(); tickArena(); }, 200);
boot();
})();
