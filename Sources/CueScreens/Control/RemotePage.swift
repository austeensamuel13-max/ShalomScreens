import Foundation

/// The phone remote served at `/`. Self contained: no external resources.
enum RemotePage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#121212">
<title>Churchfront Screens Remote</title>
<style>
:root {
  --bg: #121212; --fg: #E6E7E8; --accent: #CAE7F9;
  --line: rgba(230,231,232,.16); --soft: rgba(230,231,232,.06); --dim: rgba(230,231,232,.62);
}
* { box-sizing: border-box; }
html, body { margin: 0; background: var(--bg); color: var(--fg); }
body {
  font-family: Figtree, Inter, -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif;
  -webkit-text-size-adjust: 100%; overflow-x: hidden;
  padding: 0 16px calc(96px + env(safe-area-inset-bottom));
}
main { max-width: 960px; margin: 0 auto; }
header { display: flex; align-items: baseline; justify-content: space-between; gap: 12px; padding: 16px 0 8px; }
h1 { font-size: 20px; font-weight: 800; margin: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
h2 { font-size: 13px; font-weight: 700; letter-spacing: .08em; text-transform: uppercase; color: var(--dim); margin: 24px 0 8px; }
.meta { font-size: 13px; color: var(--dim); white-space: nowrap; }
.now { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; }
.card { background: var(--soft); border: 1px solid var(--line); border-radius: 12px; padding: 12px; min-height: 88px; }
.card .k { font-size: 11px; font-weight: 700; letter-spacing: .08em; text-transform: uppercase; color: var(--dim); margin-bottom: 6px; }
.card .t { font-size: 16px; line-height: 1.3; white-space: pre-wrap; word-break: break-word; }
.card.cur { border-color: var(--accent); }
.pills { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 8px; font-size: 13px; }
.pill { border: 1px solid var(--line); border-radius: 999px; padding: 4px 10px; color: var(--dim); }
.pill b { color: var(--fg); font-weight: 700; }
.tiles { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 8px; }
.tile { text-align: left; background: var(--soft); border: 1px solid var(--line); border-left-width: 6px;
  border-radius: 10px; padding: 8px 10px; color: var(--fg); font: inherit; cursor: pointer; min-height: 72px; }
.tile .g { font-size: 11px; font-weight: 700; letter-spacing: .06em; text-transform: uppercase; color: var(--dim); }
.tile .x { font-size: 13px; line-height: 1.25; margin-top: 4px; display: -webkit-box; -webkit-line-clamp: 3;
  -webkit-box-orient: vertical; overflow: hidden; white-space: pre-wrap; word-break: break-word; }
.tile.live { background: var(--accent); color: var(--bg); border-color: var(--accent); }
.tile.live .g { color: var(--bg); }
.tile.off { opacity: .4; }
.buttons { display: grid; grid-template-columns: repeat(auto-fill, minmax(130px, 1fr)); gap: 8px; }
button.b { background: var(--soft); color: var(--fg); border: 1px solid var(--line); border-radius: 10px;
  padding: 12px 10px; font: inherit; font-size: 15px; font-weight: 600; cursor: pointer; min-height: 48px;
  overflow: hidden; text-overflow: ellipsis; }
button.b.on { background: var(--accent); color: var(--bg); border-color: var(--accent); }
button:active { transform: scale(.98); }
.row { display: flex; gap: 8px; }
.row input { flex: 1; min-width: 0; background: var(--soft); color: var(--fg); border: 1px solid var(--line);
  border-radius: 10px; padding: 12px; font: inherit; font-size: 16px; }
.row input:focus { outline: 2px solid var(--accent); outline-offset: 0; }
.dock { position: fixed; left: 0; right: 0; bottom: 0; background: var(--bg); border-top: 1px solid var(--line);
  padding: 10px 16px calc(10px + env(safe-area-inset-bottom)); }
.dock .in { max-width: 960px; margin: 0 auto; display: grid; grid-template-columns: 1fr 2fr; gap: 8px; }
.go { border: 0; border-radius: 14px; font: inherit; font-size: 22px; font-weight: 800; padding: 18px 0; cursor: pointer; }
.go.prev { background: var(--fg); color: var(--bg); }
.go.next { background: var(--accent); color: var(--bg); }
.empty { color: var(--dim); font-size: 14px; padding: 8px 0; }
#pw { display: none; margin-top: 24px; }
#pw.show { display: block; }
.err { color: var(--accent); font-size: 13px; min-height: 18px; margin-top: 6px; }
@media (max-width: 520px) {
  .now { grid-template-columns: 1fr; }
  .tiles { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .buttons { grid-template-columns: repeat(2, minmax(0, 1fr)); }
}
</style>
</head>
<body>
<main>
  <header><h1 id="title">Nothing live</h1><span class="meta" id="count"></span></header>

  <section id="pw">
    <h2>Password</h2>
    <div class="row"><input id="pwIn" type="password" autocomplete="current-password" placeholder="Remote password"><button class="b" id="pwGo">Unlock</button></div>
  </section>

  <section class="now">
    <div class="card cur"><div class="k" id="curK">Current</div><div class="t" id="cur"></div></div>
    <div class="card"><div class="k" id="nextK">Next</div><div class="t" id="next"></div></div>
  </section>
  <div class="pills" id="pills"></div>
  <div class="err" id="err"></div>

  <h2>Slides</h2>
  <div class="tiles" id="tiles"><div class="empty">No presentation selected.</div></div>

  <h2>Clear</h2>
  <div class="buttons">
    <button class="b" data-c="clear all">Clear all</button>
    <button class="b" data-c="clear slide">Slide</button>
    <button class="b" data-c="clear media">Media</button>
    <button class="b" data-c="clear props">Overlays</button>
    <button class="b" data-c="clear messages">Messages</button>
    <button class="b" data-c="clear announcements">Announcements</button>
    <button class="b" data-c="logo">Logo</button>
  </div>

  <h2>Looks</h2>
  <div class="buttons" id="looks"></div>

  <h2>Macros</h2>
  <div class="buttons" id="macros"></div>

  <h2>Stage message</h2>
  <div class="row"><input id="stageIn" type="text" placeholder="Message for the stage display" enterkeyhint="send"><button class="b" id="stageGo">Send</button></div>
  <div class="row" style="margin-top:8px"><button class="b" style="flex:1" data-c="hide stage">Hide stage message</button></div>
</main>

<div class="dock"><div class="in">
  <button class="go prev" data-c="previous">Previous</button>
  <button class="go next" data-c="next">Next</button>
</div></div>

<script>
(function () {
  // The password is kept for this tab only (sessionStorage), so it isn't left on a phone or a shared computer.
  var pw = '';
  try { localStorage.removeItem('cuescreens.remote.password'); } catch (e) {}
  try { pw = sessionStorage.getItem('cuescreens.remote.password') || ''; } catch (e) {}
  var $ = function (id) { return document.getElementById(id); };
  var shownID = '', shownMod = 0, liveIndex = -1, locked = false;

  function api(path, opts) {
    opts = opts || {};
    opts.headers = opts.headers || {};
    if (pw) opts.headers['X-Password'] = pw;
    return fetch(path, opts).then(function (r) {
      if (r.status === 401) { lock(); throw new Error('locked'); }
      if (r.status === 429) { $('err').textContent = 'Too many wrong passwords. Wait a minute, then try again.'; lock(); throw new Error('locked'); }
      return r.json();
    });
  }
  function lock() { locked = true; $('pw').classList.add('show'); }
  function unlock() {
    pw = $('pwIn').value;
    try { sessionStorage.setItem('cuescreens.remote.password', pw); } catch (e) {}
    locked = false; $('pw').classList.remove('show'); loadLists(); poll();
  }
  function cmd(c) {
    return api('/api/command', { method: 'POST', headers: { 'Content-Type': 'text/plain' }, body: c })
      .then(function (r) { $('err').textContent = r.ok ? '' : ('Not understood: ' + c); setTimeout(poll, 60); })
      .catch(function (e) { if (e.message !== 'locked') $('err').textContent = 'Not connected'; });
  }
  function el(tag, cls, text) { var e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }

  function renderStatus(s) {
    $('title').textContent = s.presentation || (s.logo ? 'Logo' : 'Nothing live');
    $('count').textContent = s.slideNumber ? (s.slideNumber + ' of ' + s.slideCount) : '';
    $('curK').textContent = s.group ? ('Current  ' + s.group) : 'Current';
    $('nextK').textContent = s.nextGroup ? ('Next  ' + s.nextGroup) : 'Next';
    $('cur').textContent = s.current || '';
    $('next').textContent = s.next || '';
    var pills = $('pills'); pills.textContent = '';
    function pill(k, v) { if (!v) return; var p = el('span', 'pill'); p.appendChild(document.createTextNode(k + ' ')); p.appendChild(el('b', null, v)); pills.appendChild(p); }
    pill('Look', s.look);
    (s.timers || []).forEach(function (t) { pill(t.name, t.value + (t.running ? '' : ' (stopped)')); });
    pill('Message', s.message);
    pill('Stage', s.stageMessage);
    pill('Announcement', s.announcement);
    Array.prototype.forEach.call(document.querySelectorAll('#looks button'), function (b) {
      b.classList.toggle('on', b.dataset.id === s.lookID);
    });
    var liveHere = s.presentationID && s.presentationID === s.shownPresentationID ? s.slideIndex : -1;
    if (s.shownPresentationID !== shownID || s.shownModified !== shownMod) {
      shownID = s.shownPresentationID; shownMod = s.shownModified; loadSlides();
    }
    if (liveHere !== liveIndex) { liveIndex = liveHere; markLive(true); }
  }

  function loadSlides() {
    var tiles = $('tiles');
    if (!shownID) { tiles.textContent = ''; tiles.appendChild(el('div', 'empty', 'No presentation selected.')); return; }
    api('/api/presentation?id=' + encodeURIComponent(shownID)).then(function (p) {
      tiles.textContent = '';
      (p.slides || []).forEach(function (s) {
        var t = el('button', 'tile' + (s.enabled ? '' : ' off'));
        t.style.borderLeftColor = s.color;
        t.dataset.index = s.index;
        t.appendChild(el('div', 'g', s.number + '  ' + (s.label || s.group)));
        t.appendChild(el('div', 'x', s.text || ' '));
        t.addEventListener('click', function () {
          api('/api/trigger?presentation=' + encodeURIComponent(p.id) + '&slide=' + s.number).then(function () { setTimeout(poll, 60); });
        });
        tiles.appendChild(t);
      });
      if (!(p.slides || []).length) tiles.appendChild(el('div', 'empty', 'This presentation has no slides.'));
      markLive(false);
    }).catch(function () {});
  }
  function markLive(scroll) {
    Array.prototype.forEach.call(document.querySelectorAll('.tile'), function (t) {
      var on = Number(t.dataset.index) === liveIndex;
      t.classList.toggle('live', on);
      if (on && scroll && t.scrollIntoView) t.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    });
  }

  function buttons(id, items, command) {
    var box = $(id); box.textContent = '';
    if (!items.length) { box.appendChild(el('div', 'empty', 'None yet.')); return; }
    items.forEach(function (m) {
      var b = el('button', 'b', m.name);
      b.dataset.id = m.id;
      b.addEventListener('click', function () { cmd(command + ' ' + m.id); });
      box.appendChild(b);
    });
  }
  function loadLists() {
    api('/api/looks').then(function (l) { buttons('looks', l, 'look'); }).catch(function () {});
    api('/api/macros').then(function (m) { buttons('macros', m, 'macro'); }).catch(function () {});
  }

  var timer = null;
  function poll() {
    clearTimeout(timer);
    if (locked) return;
    api('/api/status').then(function (s) { $('err').textContent = ''; renderStatus(s); })
      .catch(function (e) { if (e.message !== 'locked') $('err').textContent = 'Not connected'; })
      .then(function () { timer = setTimeout(poll, 500); });
  }

  document.addEventListener('click', function (e) {
    var b = e.target.closest ? e.target.closest('[data-c]') : null;
    if (b) cmd(b.dataset.c);
  });
  $('pwGo').addEventListener('click', unlock);
  $('pwIn').addEventListener('keydown', function (e) { if (e.key === 'Enter') unlock(); });
  function sendStage() { var v = $('stageIn').value.trim(); if (v) cmd('stage ' + v); }
  $('stageGo').addEventListener('click', sendStage);
  $('stageIn').addEventListener('keydown', function (e) { if (e.key === 'Enter') sendStage(); });
  document.addEventListener('keydown', function (e) {
    if (e.target.tagName === 'INPUT') return;
    if (e.key === 'ArrowRight' || e.key === ' ' || e.key === 'PageDown') { e.preventDefault(); cmd('next'); }
    if (e.key === 'ArrowLeft' || e.key === 'PageUp') { e.preventDefault(); cmd('previous'); }
  });
  loadLists();
  setInterval(loadLists, 15000);
  poll();
})();
</script>
</body>
</html>
"""#
}
