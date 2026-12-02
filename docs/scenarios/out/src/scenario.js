/* Scenario page. Everything renders from the embedded catalog data. */
(function () {
  'use strict';
  var D = U.D, S = D.scenario, LANES = D.lanes, esc = U.esc, rich = U.rich, $ = U.$, $$ = U.$$;
  var NB = S.status.evidence === 'not-built';
  var LANE_GLYPH = ['\u25CF', '\u25B2', '\u25C6', '\u25A0', '\u25AC'];
  var laneIdx = {};
  LANES.forEach(function (l, i) { laneIdx[l.id] = i; });
  var nameOf = {};
  (D.index || []).forEach(function (s) { nameOf[s.id] = s.name; });
  var TABS = [['timeline', 'Timeline'], ['build', 'What gets built'], ['value', 'Value'], ['fit', 'Fit'], ['run', 'Build and run']];
  var state = { tab: 'timeline', depth: S.depths && S.depths.length ? S.depths[0].id : null, step: -1 };

  function scenLink(id) {
    return nameOf[id] ? '<a href="' + esc(id) + '.html">' + esc(nameOf[id]) + '</a>' : esc(id);
  }
  function viewSteps() {
    if (!S.depths) return S.steps;
    return S.steps.filter(function (s) { return !s.depth || s.depth === state.depth; });
  }
  function laneStyle(laneId) {
    var i = laneIdx[laneId];
    var keys = ['you', 'trigger', 'agent', 'approver', 'screen'];
    return '--lc:var(--lane-' + (keys[i] || 'you') + ')';
  }

  /* ---------- header ---------- */
  function renderHeader() {
    document.title = S.name + ' | SRE Agent demo scenario';
    $('.meta').textContent = 'Catalog as of ' + D.asOf;
    var st = S.status, h = '';
    h += '<section class="hero"><div class="row"><h1>' + esc(S.name) + '</h1>' + U.statusBadge(st.evidence);
    if (st.preview) h += '<span class="badge preview" title="Relies on a preview Microsoft feature">Preview feature</span>';
    if (st.newInV2) h += '<span class="badge new">New in V2</span>';
    h += '</div><p class="pitch">' + esc(S.pitch) + '</p>';
    h += '<div class="statuscard"><div><b>Status</b></div><p class="sum">' + esc(st.summary) + '</p>';
    h += '<div class="sub">';
    if (st.lastRunLive) h += '<span><b>Last run live:</b> ' + esc(st.lastRunLive) + '</span>';
    else h += '<span><b>Last run live:</b> never</span>';
    h += '<span><b>Evidence:</b> ' + esc(U.evMeaning(st.evidence)) + '</span>';
    if (S.switches && S.switches.length) h += '<span><b>Switch:</b> ' + S.switches.map(function (x) { return '<span class="tag sw">' + esc(x) + '</span>'; }).join(' ') + '</span>';
    h += '</div></div>';
    if (NB) {
      h += '<div class="banner-nb" role="note">' + U.icon('hatch') + '<div><strong>Designed, not built</strong><p>This scenario has not been built or run. Every step below is drawn hatched and dashed, and no timing on this page is a measurement. Treat it as a plan.</p></div></div>';
    }
    h += '</section>';
    $('#head').innerHTML = h;
  }

  /* ---------- tabs ---------- */
  function renderTabs() {
    var t = '<div class="tabs" role="tablist" aria-label="Views">';
    TABS.forEach(function (x) {
      t += '<button class="tab" role="tab" id="tab-' + x[0] + '" aria-controls="pane-' + x[0] + '" data-tab="' + x[0] + '">' + x[1] + '</button>';
    });
    t += '</div>';
    $('#tabs').innerHTML = t;
    $$('.tab').forEach(function (b) {
      b.addEventListener('click', function () { setTab(b.getAttribute('data-tab')); });
      b.addEventListener('keydown', function (e) {
        var ids = TABS.map(function (x) { return x[0]; }), i = ids.indexOf(b.getAttribute('data-tab')), n = -1;
        if (e.key === 'ArrowRight') n = (i + 1) % ids.length;
        else if (e.key === 'ArrowLeft') n = (i + ids.length - 1) % ids.length;
        else if (e.key === 'Home') n = 0; else if (e.key === 'End') n = ids.length - 1;
        if (n >= 0) { e.preventDefault(); setTab(ids[n]); $('#tab-' + ids[n]).focus(); }
      });
    });
  }
  function setTab(id) {
    state.tab = id;
    TABS.forEach(function (x) {
      var sel = x[0] === id, b = $('#tab-' + x[0]), p = $('#pane-' + x[0]);
      b.setAttribute('aria-selected', sel); b.tabIndex = sel ? 0 : -1; p.hidden = !sel;
    });
    updateSheet(); writeHash();
    if (id === 'timeline' && state.step >= 0) centerActive(true);
  }
  function centerActive(instant) {
    var sc = $('#scroll'), a = state.step;
    if (!sc || a < 0) return;
    var x = LABW + PADX + a * COLW, cw = sc.clientWidth;
    var target = Math.max(0, x + NW / 2 - LABW - (cw - LABW) / 2);
    var reduce = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    sc.scrollTo({ left: target, behavior: (instant || reduce) ? 'auto' : 'smooth' });
  }

  /* ---------- timeline ---------- */
  var NW = 196, NH = 120, GAPX = 56, COLW = NW + GAPX, LABW = 140, LANEH = 144, PADX = 24;
  var nodes = [], edges = [], steps = [];

  function renderTimelineShell() {
    var h = '';
    if (S.depths) {
      h += '<div class="depths" role="tablist" aria-label="Depth of this scenario">';
      S.depths.forEach(function (d) {
        h += '<button class="depth' + (d.evidence === 'not-built' ? ' nb' : '') + '" role="tab" data-depth="' + esc(d.id) + '" aria-selected="false">' +
          '<span class="dn">' + esc(d.name) + ' ' + U.statusBadge(d.evidence) + '</span><span class="ds">' + esc(d.summary) + '</span></button>';
      });
      h += '</div><div id="depthnote"></div>';
    }
    h += '<div class="legend" aria-label="Legend">' +
      '<div class="grp"><span class="gl">Lanes</span>' + LANES.map(function (l, i) {
        return '<span class="sw" style="' + laneStyle(l.id) + '"><span class="glyph">' + LANE_GLYPH[i] + '</span>' + esc(l.label) + '</span>';
      }).join('') + '</div>' +
      '<div class="grp"><span class="gl">Evidence</span>' + ['measured', 'estimate', 'not-measured', 'not-built'].filter(function (e) { return S.steps.some(function (s) { return s.evidence === e; }); }).map(function (e) { return U.stepEv(e); }).join('') + '</div>' +
      '<div class="grp"><span class="gl">Marker</span><span class="sw"><span class="aflag" style="position:static;box-shadow:none">' + U.icon('pointer') + 'Approve click</span> a person clicks Approve</span></div></div>';
    h += '<div class="tl-layout"><div class="tl-main"><div class="tl-bar">' +
      '<button class="btn small" id="prev">\u25C0 Previous</button><span class="prog" id="prog" aria-live="polite"></span>' +
      '<button class="btn small primary" id="next">Next \u25B6</button><span class="hint">Use the left and right arrow keys to step through</span></div>' +
      '<p class="only-m">Swipe sideways to follow the steps. Lane names stay in view.</p><div class="tl-scroll" id="scroll" tabindex="-1"><div class="tl-inner" id="inner"></div></div></div>' +
      '<aside class="detail empty" id="detail" aria-label="Step detail"></aside></div>';
    $('#pane-timeline').innerHTML = h;
    $$('.depth').forEach(function (b) {
      b.addEventListener('click', function () { setDepth(b.getAttribute('data-depth')); });
    });
    $('#prev').addEventListener('click', function () { go(-1); });
    $('#next').addEventListener('click', function () { go(1); });
  }

  function elbow(x1, y1, x2, y2) {
    if (Math.abs(y1 - y2) < 1) return 'M' + x1 + ' ' + y1 + 'H' + x2;
    var xm = x2 - GAPX / 2, r = 12, d = y2 > y1 ? 1 : -1;
    return 'M' + x1 + ' ' + y1 + 'H' + (xm - r) + 'Q' + xm + ' ' + y1 + ' ' + xm + ' ' + (y1 + d * r) +
      'V' + (y2 - d * r) + 'Q' + xm + ' ' + y2 + ' ' + (xm + r) + ' ' + y2 + 'H' + x2;
  }

  function renderTimeline() {
    steps = viewSteps();
    var n = steps.length, W = LABW + PADX + n * COLW, H = LANES.length * LANEH;
    var inner = $('#inner'), h = '';
    inner.style.width = W + 'px'; inner.style.height = H + 'px';
    LANES.forEach(function (l, i) {
      h += '<div class="lane-row" style="' + laneStyle(l.id) + ';top:' + (i * LANEH) + 'px;height:' + LANEH + 'px">' +
        '<div class="lane-label" title="' + esc(l.who) + '"><b><span class="glyph" aria-hidden="true">' + LANE_GLYPH[i] + '</span><span>' + esc(l.label) + '</span></b><small>' + esc(l.who) + '</small></div></div>';
    });
    var idIdx = {};
    steps.forEach(function (s, i) { idIdx[s.id] = i; });
    edges = [];
    var paths = '';
    steps.forEach(function (s, i) {
      var preds = (s.after && s.after.length) ? s.after.map(function (a) { return idIdx[a]; }).filter(function (x) { return x !== undefined; }) : (i > 0 ? [i - 1] : []);
      preds.forEach(function (p) {
        var a = steps[p], x1 = LABW + PADX + p * COLW + NW, y1 = laneIdx[a.lane] * LANEH + LANEH / 2;
        var x2 = LABW + PADX + i * COLW - 2, y2 = laneIdx[s.lane] * LANEH + LANEH / 2;
        var nb = (a.evidence === 'not-built' || s.evidence === 'not-built') ? ' nb' : '';
        paths += '<path class="edge' + nb + '" data-from="' + p + '" data-to="' + i + '" d="' + elbow(x1, y1, x2, y2) + '" marker-end="url(#ah)"/>';
        edges.push({ from: p, to: i });
      });
    });
    h += '<svg class="tl-svg" width="' + W + '" height="' + H + '" aria-hidden="true"><defs>' +
      '<marker id="ah" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path class="ah" d="M0 0L10 5L0 10z"/></marker>' +
      '<marker id="ahh" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path class="ah-hot" d="M0 0L10 5L0 10z"/></marker></defs>' + paths + '</svg>';
    steps.forEach(function (s, i) {
      var li = laneIdx[s.lane], x = LABW + PADX + i * COLW, y = li * LANEH + (LANEH - NH) / 2;
      var lane = LANES[li], t = s.timing || '';
      var label = 'Step ' + (i + 1) + ' of ' + n + '. ' + lane.label + '. ' + s.title + '.' + (t ? ' Timing: ' + t + '.' : '') +
        ' Evidence: ' + U.evLabel(s.evidence) + '.' + (s.approve ? ' Approve click.' : '');
      h += '<button class="node' + (s.evidence === 'not-built' ? ' nb' : '') + (s.approve ? ' approve' : '') + '" data-i="' + i + '" data-step="' + esc(s.id) + '" style="' + laneStyle(s.lane) + ';left:' + x + 'px;top:' + y + 'px" aria-label="' + esc(label) + '">' +
        (s.approve ? '<span class="aflag" data-approve="1">' + U.icon('pointer') + 'Approve click</span>' : '') +
        '<span class="nt"><span class="num">' + (i + 1) + '</span><span class="ttl">' + esc(s.title) + '</span></span>' +
        '<span class="meta">' + (t ? '<span class="chip' + (s.evidence === 'measured' ? ' t-measured' : '') + '" title="' + esc(t) + '">' + U.icon(s.evidence === 'measured' ? 'clock' : s.evidence) + '<span>' + esc(t) + '</span></span>' : '') +
        U.stepEv(s.evidence) + '</span></button>';
    });
    inner.innerHTML = h;
    nodes = $$('.node', inner);
    nodes.forEach(function (b) {
      b.addEventListener('click', function () { select(+b.getAttribute('data-i'), true); });
    });
    $$('.depth').forEach(function (b) { b.setAttribute('aria-selected', b.getAttribute('data-depth') === state.depth); });
    var dn = $('#depthnote');
    if (dn && S.depths) {
      var d = S.depths.filter(function (x) { return x.id === state.depth; })[0];
      dn.innerHTML = d && d.evidence === 'not-built' ? '<p class="notice"><b>' + esc(d.name) + ' is designed, not built.</b> Its steps are hatched and no timing here is a measurement.</p>' : '';
    }
    $('#scroll').scrollLeft = 0;
    applyActive(false);
  }

  function setDepth(id) {
    if (state.depth === id) return;
    state.depth = id; state.step = -1;
    renderTimeline(); writeHash();
  }

  function applyActive(scroll) {
    var a = state.step, n = steps.length;
    nodes.forEach(function (b, i) {
      b.classList.toggle('active', i === a);
      b.classList.toggle('past', a >= 0 && i < a);
      if (i === a) b.setAttribute('aria-current', 'step'); else b.removeAttribute('aria-current');
    });
    $$('.edge', $('#inner')).forEach(function (p, k) {
      var e = edges[k], hot = a >= 0 && e.from === a;
      p.classList.toggle('hot', hot);
      p.classList.toggle('past', a >= 0 && e.to <= a);
      p.setAttribute('marker-end', hot ? 'url(#ahh)' : 'url(#ah)');
    });
    $('#prog').textContent = a < 0 ? n + ' steps' : 'Step ' + (a + 1) + ' of ' + n;
    $('#prev').disabled = a <= 0;
    $('#next').disabled = a >= n - 1;
    renderDetail();
    if (scroll && a >= 0) centerActive(false);
    updateSheet();
  }

  function select(i, scroll) {
    if (i < 0 || i >= steps.length) return;
    state.step = i; applyActive(scroll); writeHash();
  }
  function go(d) {
    var n = state.step < 0 ? (d > 0 ? 0 : steps.length - 1) : state.step + d;
    if (n < 0 || n >= steps.length) return;
    var hadFocus = document.activeElement && document.activeElement.classList && document.activeElement.classList.contains('node');
    select(n, true);
    if (hadFocus) nodes[n].focus({ preventScroll: true });
  }

  function renderDetail() {
    var el = $('#detail'), s = steps[state.step];
    if (!s) {
      el.className = 'detail empty';
      el.innerHTML = '<h3>Walk through the scenario</h3><p class="how">Click a step, or press <b>Next</b> to start. The step you pick is highlighted, earlier steps fade, and its detail appears here.</p>' +
        '<div class="dsec"><h4>Lanes</h4><ul class="how" style="padding-left:0;list-style:none;margin:0">' + LANES.map(function (l, i) {
          return '<li style="' + laneStyle(l.id) + ';margin:0 0 6px"><span class="glyph">' + LANE_GLYPH[i] + '</span> <b>' + esc(l.label) + '</b>: ' + esc(l.who) + '</li>';
        }).join('') + '</ul></div>' +
        '<div class="dnav"><button class="btn primary" id="start">Start walkthrough</button></div>';
      $('#start').addEventListener('click', function () { go(1); });
      return;
    }
    var lane = LANES[laneIdx[s.lane]], h = '';
    el.className = 'detail'; el.style.cssText = '';
    h += '<div class="dh"><span>Step ' + (state.step + 1) + ' of ' + steps.length + '</span><span class="lanepill" style="' + laneStyle(s.lane) + '"><span class="glyph">' + LANE_GLYPH[laneIdx[s.lane]] + '</span>' + esc(lane.label) + '</span>' + U.stepEv(s.evidence) +
      '<button class="btn small closer" id="close" style="margin-left:auto" aria-label="Close detail">Close</button></div>';
    h += '<h3>' + esc(s.title) + '</h3>';
    if (s.approve) h += '<div class="dsec approve-note">' + U.icon('pointer') + '<span>Approve click: a person clicks Approve here before the agent changes anything.</span></div>';
    h += '<div class="dsec"><h4>What happens</h4><p>' + rich(s.detail) + '</p></div>';
    if (s.onScreen) h += '<div class="dsec"><h4>What the room sees</h4><p>' + rich(s.onScreen) + '</p></div>';
    if (s.command) h += '<div class="dsec"><h4>Command</h4><pre class="cmd" id="cmdtext">' + esc(s.command) + '<button class="btn small copy" id="copy" aria-label="Copy command">Copy</button></pre></div>';
    if (s.timing) h += '<div class="dsec"><h4>Timing</h4><p>' + esc(s.timing) + '</p><p class="how" style="margin-top:4px">' + U.stepEv(s.evidence) + ' ' + esc(U.evMeaning(s.evidence)) + '</p></div>';
    else h += '<div class="dsec"><h4>Timing</h4><p class="how">No timing given. ' + U.stepEv(s.evidence) + ' ' + esc(U.evMeaning(s.evidence)) + '</p></div>';
    if (s.value) h += '<div class="dsec"><h4>Value showcased</h4><p>' + rich(s.value) + '</p></div>';
    if (s.risk) h += '<div class="dsec"><h4>What can go wrong</h4><p>' + rich(s.risk) + '</p></div>';
    h += '<div class="dnav"><button class="btn" id="dprev"' + (state.step <= 0 ? ' disabled' : '') + '>\u25C0 Previous</button><button class="btn primary" id="dnext"' + (state.step >= steps.length - 1 ? ' disabled' : '') + '>Next \u25B6</button></div>';
    el.innerHTML = h;
    var c = $('#copy', el);
    if (c) c.addEventListener('click', function () { U.copyText(s.command, c); });
    $('#dprev', el).addEventListener('click', function () { go(-1); });
    $('#dnext', el).addEventListener('click', function () { go(1); });
    $('#close', el).addEventListener('click', function () { state.step = -1; applyActive(false); writeHash(); });
  }

  function updateSheet() {
    document.body.classList.toggle('has-sheet', state.tab === 'timeline' && state.step >= 0 && window.matchMedia('(max-width:1180px)').matches);
  }
  window.addEventListener('resize', updateSheet);

  document.addEventListener('keydown', function (e) {
    if (state.tab !== 'timeline' || e.altKey || e.ctrlKey || e.metaKey) return;
    var t = e.target, tag = t && t.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return;
    if (t && t.getAttribute && t.getAttribute('role') === 'tab') return;
    if (e.key === 'ArrowRight') { e.preventDefault(); go(1); }
    else if (e.key === 'ArrowLeft') { e.preventDefault(); go(-1); }
  });

  /* ---------- hash state ---------- */
  function writeHash() {
    var p = ['tab=' + state.tab];
    if (state.depth) p.push('depth=' + state.depth);
    if (state.step >= 0 && steps[state.step]) p.push('step=' + steps[state.step].id);
    try { history.replaceState(null, '', '#' + p.join('&')); } catch (e) { /* file URLs may refuse */ }
  }
  function readHash() {
    var o = {};
    location.hash.replace(/^#/, '').split('&').forEach(function (kv) { var a = kv.split('='); if (a[0]) o[a[0]] = decodeURIComponent(a[1] || ''); });
    return o;
  }

  /* ---------- what gets built ---------- */
  var STATE_LABEL = { 'new': 'New', reused: 'Reused', estate: 'Existing estate', agent: 'On the agent' };
  var STATE_HELP = { 'new': 'Created for this scenario', reused: 'Already there from another scenario', estate: 'Comes from the existing arc-demo estate', agent: 'Lives on the SRE agent itself' };

  function archLayout() {
    var R = S.build.resources, L = S.build.links || [], idx = {};
    R.forEach(function (r, i) { idx[r.name] = i; });
    var units = [], gmap = {}, unitOf = [];
    R.forEach(function (r, i) {
      if (r.group) {
        if (gmap[r.group] === undefined) { gmap[r.group] = units.length; units.push({ name: r.group, nodes: [] }); }
        units[gmap[r.group]].nodes.push(i); unitOf[i] = gmap[r.group];
      } else { units.push({ name: null, nodes: [i] }); unitOf[i] = units.length - 1; }
    });
    var edges = [], seen = {};
    L.forEach(function (l) {
      var a = unitOf[idx[l.from]], b = unitOf[idx[l.to]];
      if (a === undefined || b === undefined || a === b) return;
      var k = a + '>' + b; if (!seen[k]) { seen[k] = 1; edges.push([a, b]); }
    });
    var indeg = units.map(function () { return 0; }), adj = units.map(function () { return []; }), deg = units.map(function () { return 0; });
    edges.forEach(function (e) { indeg[e[1]]++; adj[e[0]].push(e[1]); deg[e[0]]++; deg[e[1]]++; });
    var mark = units.map(function () { return 0; }), order = [], dag = [];
    function dfs(u) {
      mark[u] = 1;
      adj[u].forEach(function (v) { if (mark[v] === 1) return; dag.push([u, v]); if (mark[v] === 0) dfs(v); });
      mark[u] = 2; order.push(u);
    }
    units.forEach(function (_, u) { if (indeg[u] === 0 && mark[u] === 0 && deg[u] > 0) dfs(u); });
    units.forEach(function (_, u) { if (mark[u] === 0 && deg[u] > 0) dfs(u); });
    var layer = units.map(function () { return 0; });
    order.slice().reverse().forEach(function (u) {
      dag.forEach(function (e) { if (e[0] === u) layer[e[1]] = Math.max(layer[e[1]], layer[u] + 1); });
    });
    var maxL = 0;
    units.forEach(function (_, u) { if (deg[u] > 0) maxL = Math.max(maxL, layer[u]); });
    units.forEach(function (u, i) {
      if (deg[i] > 0) return;
      var st = R[u.nodes[0]].state, m = -1;
      units.forEach(function (v, j) { if (m < 0 && deg[j] > 0 && R[v.nodes[0]].state === st) m = j; });
      layer[i] = m >= 0 ? layer[m] : maxL;
    });
    // order nodes inside a group so linked nodes sit next to each other
    units.forEach(function (u) {
      if (u.nodes.length < 2) return;
      var rem = u.nodes.slice(), out = [];
      function preds(n) {
        return L.filter(function (l) { return idx[l.to] === n && u.nodes.indexOf(idx[l.from]) >= 0 && rem.indexOf(idx[l.from]) >= 0 && idx[l.from] !== n; }).length;
      }
      while (rem.length) {
        var ready = rem.filter(function (n) { return preds(n) === 0; }), last = out[out.length - 1];
        var follow = ready.filter(function (n) { return L.some(function (l) { return idx[l.from] === last && idx[l.to] === n; }); });
        var pick = follow.length ? follow[0] : ready[0];
        if (pick === undefined) pick = rem[0];
        out.push(pick); rem.splice(rem.indexOf(pick), 1);
      }
      u.nodes = out;
    });
    var W = 204, H = 72, VG = 34, UG = 34, GH = 30, PAD = 28, GP = 16;
    var cols = [];
    units.forEach(function (u, i) { (cols[layer[i]] = cols[layer[i]] || []).push(i); });
    var GAP = cols.length > 1 ? Math.max(128, Math.min(240, (1250 - 2 * PAD - cols.length * W) / (cols.length - 1))) : 128;
    cols = cols.map(function (c) { return c || []; });
    var colH = cols.map(function (c) {
      var h = 0;
      c.forEach(function (ui, k) {
        var u = units[ui], n = u.nodes.length;
        h += u.name ? GH + n * H + (n - 1) * VG + GP : H;
        if (k) h += UG;
      });
      return h;
    });
    var maxH = Math.max.apply(null, colH.concat([H]));
    var pos = {}, boxes = [], colNodes = [];
    cols.forEach(function (c, ci) {
      var y = PAD + (maxH - colH[ci]) / 2, x = PAD + ci * (W + GAP);
      colNodes[ci] = [];
      c.forEach(function (ui) {
        var u = units[ui];
        if (u.name) {
          var top = y; y += GH;
          u.nodes.forEach(function (n, k) { pos[n] = { x: x, y: y, col: ci }; colNodes[ci].push(n); y += H + (k < u.nodes.length - 1 ? VG : 0); });
          y += GP; boxes.push({ name: u.name, x: x - GP, y: top, w: W + 2 * GP, h: y - top });
        } else { pos[u.nodes[0]] = { x: x, y: y, col: ci }; colNodes[ci].push(u.nodes[0]); y += H; }
        y += UG;
      });
    });
    return { R: R, L: L, idx: idx, pos: pos, boxes: boxes, colNodes: colNodes, W: W, H: H,
      width: PAD * 2 + cols.length * W + (cols.length - 1) * GAP, height: maxH + PAD * 2 };
  }

  function renderBuild() {
    var A = archLayout(), R = A.R, h = '';
    h += '<h2 class="panel-h">What gets built</h2><p class="sub">Each box is a resource. Lines show how they connect. Select a resource to see its kind and note.</p>';
    h += '<div class="legend">' + ['new', 'reused', 'estate', 'agent'].map(function (k) {
      return '<span class="sw s-' + k + '" style="--sc:var(--st-' + k + ')"><i style="background:var(--sc)' + (k === 'reused' ? ';opacity:.8' : '') + '"></i><b>' + STATE_LABEL[k] + '</b>: ' + STATE_HELP[k] + '</span>';
    }).join('') + '</div>';
    h += '<p class="only-m">Swipe sideways to see the whole diagram.</p><div class="arch-wrap"><div class="arch" id="arch" style="width:' + A.width + 'px;height:' + A.height + 'px">';
    A.boxes.forEach(function (b) { h += '<div class="gbox" style="left:' + b.x + 'px;top:' + b.y + 'px;width:' + b.w + 'px;height:' + b.h + 'px"><span>' + esc(b.name) + '</span></div>'; });
    var paths = '', labels = '';
    function rect(i) { var p = A.pos[i]; return { l: p.x, r: p.x + A.W, t: p.y, b: p.y + A.H, cx: p.x + A.W / 2, cy: p.y + A.H / 2, col: p.col }; }
    A.L.forEach(function (l, k) {
      var ia = A.idx[l.from], ib = A.idx[l.to]; if (ia === undefined || ib === undefined) return;
      var a = rect(ia), b = rect(ib), d, lx, ly, side = false, left = false;
      if (a.col !== b.col) {
        var x1, x2;
        if (a.col < b.col) { x1 = a.r; x2 = b.l; } else { x1 = a.l; x2 = b.r; }
        var dx = Math.abs(x2 - x1) * 0.45 * (a.col < b.col ? 1 : -1);
        d = 'M' + x1 + ' ' + a.cy + 'C' + (x1 + dx) + ' ' + a.cy + ' ' + (x2 - dx) + ' ' + b.cy + ' ' + x2 + ' ' + b.cy;
        lx = (x1 + x2) / 2; ly = (a.cy + b.cy) / 2;
        // keep labels between columns even when the line runs backwards
      } else {
        var cn = A.colNodes[a.col], pa = cn.indexOf(ia), pb = cn.indexOf(ib);
        if (Math.abs(pa - pb) === 1) {
          var up = pa < pb;
          d = 'M' + a.cx + ' ' + (up ? a.b : a.t) + 'V' + (up ? b.t : b.b);
          lx = a.cx - 10; ly = (a.b + b.t) / 2; side = true; left = true;
        } else {
          d = 'M' + a.r + ' ' + a.cy + 'C' + (a.r + 70) + ' ' + a.cy + ' ' + (b.r + 70) + ' ' + b.cy + ' ' + b.r + ' ' + b.cy;
          lx = a.r + 56; ly = (a.cy + b.cy) / 2; side = true;
        }
      }
      paths += '<path class="lk" data-a="' + ia + '" data-b="' + ib + '" d="' + d + '" marker-end="url(#ahl)"/>';
      labels += '<div class="llabel' + (side ? ' side' : '') + '" data-a="' + ia + '" data-b="' + ib + '" style="left:' + lx + 'px;top:' + ly + 'px' + (side ? ';transform:translate(' + (left ? '-100%' : '0') + ',-50%)' : '') + '">' + esc(l.label) + '</div>';
    });
    h += '<svg width="' + A.width + '" height="' + A.height + '" aria-hidden="true"><defs>' +
      '<marker id="ahl" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path class="ahl" d="M0 0L10 5L0 10z"/></marker>' +
      '<marker id="ahlh" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path class="ahl-hot" d="M0 0L10 5L0 10z"/></marker></defs>' + paths + '</svg>';
    R.forEach(function (r, i) {
      var p = A.pos[i];
      h += '<button class="rnode s-' + esc(r.state) + '" data-r="' + i + '" style="left:' + p.x + 'px;top:' + p.y + 'px" aria-label="' + esc(r.name + '. ' + r.kind + '. ' + STATE_LABEL[r.state] + (r.note ? '. ' + r.note : '')) + '">' +
        '<span class="rs"><i></i>' + esc(STATE_LABEL[r.state]) + '</span><span class="rn">' + esc(r.name) + '</span><span class="rk">' + esc(r.kind) + '</span></button>';
    });
    h += labels + '</div></div>';
    h += '<div class="arch-info" id="archinfo" aria-live="polite"><span class="how">Hover or select a resource to see its kind and note.</span></div>';
    h += '<div class="two"><div class="card amber"><h3>What the agent is allowed to touch</h3>' + listOf(S.build.grants, 'dot') + '</div>' +
      '<div class="card green"><h3>What holds it back</h3>' + listOf(S.build.guardrails, 'check') + '</div></div>';
    $('#pane-build').innerHTML = h;
    var sel = -1;
    function show(i) {
      var r = R[i];
      $('#archinfo').innerHTML = '<b>' + esc(r.name) + '</b> <span class="badge new">' + esc(STATE_LABEL[r.state]) + '</span><br><span class="how"><b>Kind:</b> ' + esc(r.kind) + (r.group ? ' &middot; <b>Group:</b> ' + esc(r.group) : '') + '</span>' +
        (r.note ? '<br><span class="how"><b>Note:</b> ' + rich(r.note) + '</span>' : '<br><span class="how">No note in the catalog.</span>');
      $$('.rnode', $('#arch')).forEach(function (n) {
        var j = +n.getAttribute('data-r'), linked = j === i || A.L.some(function (l) { return (A.idx[l.from] === i && A.idx[l.to] === j) || (A.idx[l.to] === i && A.idx[l.from] === j); });
        n.classList.toggle('sel', j === i); n.classList.toggle('dim', !linked);
      });
      $$('.lk', $('#arch')).forEach(function (p) {
        var on = +p.getAttribute('data-a') === i || +p.getAttribute('data-b') === i;
        p.classList.toggle('hot', on); p.classList.toggle('dim', !on); p.setAttribute('marker-end', on ? 'url(#ahlh)' : 'url(#ahl)');
      });
      $$('.llabel', $('#arch')).forEach(function (p) { p.classList.toggle('hot', +p.getAttribute('data-a') === i || +p.getAttribute('data-b') === i); });
    }
    function clear() {
      $('#archinfo').innerHTML = '<span class="how">Hover or select a resource to see its kind and note.</span>';
      $$('.rnode', $('#arch')).forEach(function (n) { n.classList.remove('sel', 'dim'); });
      $$('.lk', $('#arch')).forEach(function (p) { p.classList.remove('hot', 'dim'); p.setAttribute('marker-end', 'url(#ahl)'); });
      $$('.llabel', $('#arch')).forEach(function (p) { p.classList.remove('hot'); });
    }
    $$('.rnode', $('#arch')).forEach(function (n) {
      var i = +n.getAttribute('data-r');
      n.addEventListener('mouseenter', function () { if (sel < 0) show(i); });
      n.addEventListener('mouseleave', function () { if (sel < 0) clear(); });
      n.addEventListener('focus', function () { if (sel < 0) show(i); });
      n.addEventListener('click', function () { if (sel === i) { sel = -1; clear(); } else { sel = i; show(i); } });
    });
  }

  function listOf(arr, ic) {
    if (!arr || !arr.length) return '<p class="how">Nothing listed in the catalog.</p>';
    return '<ul class="list">' + arr.map(function (x) { return '<li><span class="ic" style="color:' + (ic === 'check' ? 'var(--good)' : 'var(--warn)') + '">' + U.icon(ic) + '</span><span>' + rich(x) + '</span></li>'; }).join('') + '</ul>';
  }

  /* ---------- value ---------- */
  function renderValue() {
    var V = S.value, h = '', lit = {};
    (V.impressive || []).forEach(function (x) { lit[x.test] = x.how; });
    h += '<h2 class="panel-h">What this showcases</h2><p class="lead">' + rich(V.shows) + '</p>';
    h += '<div class="card"><h3>What it proves</h3><ul class="list checks">' + (V.proves || []).map(function (x) { return '<li><span class="ic" style="color:var(--good)">' + U.icon('check') + '</span><span>' + rich(x) + '</span></li>'; }).join('') + '</ul></div>';
    h += '<div class="sect"><h3>The six tests of an impressive demo</h3><p class="sub">Lit tests are the ones this scenario meets. Grey ones are not part of its story.</p><div class="tests">';
    (D.impressiveTests || []).forEach(function (t) {
      var on = lit[t.id] !== undefined;
      h += '<div class="test' + (on ? ' lit' : '') + '"><div class="th">' + U.icon(on ? 'check' : 'dot') + '<span>' + esc(t.label) + '</span><span class="sr-only">' + (on ? ' (met)' : ' (not met)') + '</span></div><div class="tm">' + esc(t.meaning) + '</div>' +
        (on ? '<div class="how">' + rich(lit[t.id]) + '</div>' : '<div class="nm">Not met by this scenario</div>') + '</div>';
    });
    h += '</div></div>';
    h += '<div class="two"><div class="card green"><h3>You can claim</h3><ul class="list">' + (V.canClaim || []).map(function (x) { return '<li><span class="ic" style="color:var(--good)">' + U.icon('check') + '</span><span>' + rich(x) + '</span></li>'; }).join('') + '</ul></div>' +
      '<div class="card red"><h3>Do not claim</h3><ul class="list">' + (V.mustNotClaim || []).map(function (x) { return '<li><span class="ic" style="color:var(--bad)">' + U.icon('cross') + '</span><span>' + rich(x) + '</span></li>'; }).join('') + '</ul></div></div>';
    if (V.realWorld) h += '<div class="sect"><div class="card blue"><h3>Where real teams do this</h3><p style="margin:0">' + rich(V.realWorld) + '</p></div></div>';
    $('#pane-value').innerHTML = h;
  }

  /* ---------- fit ---------- */
  function renderFit() {
    var F = S.fit, h = '';
    h += '<h2 class="panel-h">Who it is for</h2><div class="chips" style="margin:8px 0 18px">' + F.audience.map(function (a) { return '<span class="tag" style="font-size:14px;padding:4px 12px">' + esc(a) + '</span>'; }).join('') + '</div>';
    h += '<div class="two" style="margin-top:0"><div class="card green"><h3>Good when</h3><ul class="list">' + F.goodWhen.map(function (x) { return '<li><span class="ic" style="color:var(--good)">' + U.icon('check') + '</span><span>' + rich(x) + '</span></li>'; }).join('') + '</ul></div>' +
      '<div class="card amber"><h3>Poor when</h3><ul class="list">' + F.poorWhen.map(function (x) { return '<li><span class="ic" style="color:var(--warn)">' + U.icon('warn') + '</span><span>' + rich(x) + '</span></li>'; }).join('') + '</ul></div></div>';
    h += '<div class="sect"><div class="card blue"><h3>Questions to ask the customer</h3><ol style="margin:0;padding-left:22px;display:flex;flex-direction:column;gap:8px">' + F.questions.map(function (x) { return '<li>' + rich(x) + '</li>'; }).join('') + '</ol></div></div>';
    if (F.signals && F.signals.length) h += '<div class="sect"><h3>Signals</h3><div class="chips">' + F.signals.map(function (x) { return '<span class="tag">' + esc(x) + '</span>'; }).join('') + '</div></div>';
    $('#pane-fit').innerHTML = h;
  }

  /* ---------- build and run ---------- */
  function linkList(ids) {
    if (!ids || !ids.length) return '<p class="no">None</p>';
    return '<div class="chips">' + ids.map(function (i) { return '<span class="tag" style="font-size:14px">' + scenLink(i) + '</span>'; }).join('') + '</div>';
  }
  function renderRun() {
    var N = S.needs, R = S.run, h = '', arc = N.arc, arcText;
    if (arc.today && !arc.target) arcText = 'Needs the Arc estate today; the target design does not';
    else if (arc.today && arc.target) arcText = 'Needs the Arc estate today, and the target design does too';
    else if (!arc.today && arc.target) arcText = 'Does not need the Arc estate today; the target design does';
    else arcText = 'Does not need the Arc estate';
    h += '<h2 class="panel-h">What you need</h2><div class="kv" style="margin-top:10px">';
    h += '<div class="fact arcbox" style="grid-column:1/-1"><h4>Arc estate</h4><p class="big">' + esc(arcText) + '</p><p class="how" style="margin-top:4px">Today: <b class="' + (arc.today ? 'yes' : 'no') + '">' + (arc.today ? 'Yes' : 'No') + '</b> &middot; Target design: <b class="' + (arc.target ? 'yes' : 'no') + '">' + (arc.target ? 'Yes' : 'No') + '</b></p>' + (arc.note ? '<p style="margin-top:6px">' + rich(arc.note) + '</p>' : '') + '</div>';
    h += '<div class="fact"><h4>GitHub</h4><p class="big">' + U.boolText(N.github) + '</p></div>';
    h += '<div class="fact"><h4>App Service quota</h4><p class="big">' + U.boolText(N.appServiceQuota) + '</p></div>';
    h += '<div class="fact"><h4>Access level</h4><p>' + (N.accessLevel ? rich(N.accessLevel) : 'Not stated') + '</p></div>';
    h += '<div class="fact"><h4>Preview features</h4>' + (N.previewFeatures && N.previewFeatures.length ? '<ul class="list plain">' + N.previewFeatures.map(function (x) { return '<li>' + rich(x) + '</li>'; }).join('') + '</ul>' : '<p class="no">None</p>') + '</div>';
    h += '<div class="fact"><h4>Requires (must also be on)</h4>' + linkList(N.requires) + '</div>';
    h += '<div class="fact"><h4>Works best with</h4>' + linkList(N.worksBestWith) + '</div>';
    if (N.conflicts && N.conflicts.length) h += '<div class="fact"><h4>Conflicts with</h4>' + linkList(N.conflicts) + '</div>';
    h += '<div class="fact" style="grid-column:1/-1"><h4>Extra resources</h4>' + (N.extraResources && N.extraResources.length ? '<ul class="list plain">' + N.extraResources.map(function (x) { return '<li>' + rich(x) + '</li>'; }).join('') + '</ul>' : '<p class="no">None</p>') + '</div>';
    h += '</div>';
    h += '<div class="sect"><h2 class="panel-h">How it runs</h2><div class="kv" style="margin-top:10px">';
    [['Build time', R.buildTime], ['Run time', R.runTime], ['Lead time (start early)', R.leadTime], ['Approve clicks', R.approveClicks], ['Cost', R.cost], ['Reset time', R.resetTime]].forEach(function (x) {
      if (x[1]) h += '<div class="fact"><h4>' + x[0] + '</h4><p>' + rich(x[1]) + '</p></div>';
    });
    h += '</div></div>';
    h += '<div class="sect"><div class="card"><h3>Human steps</h3><ul class="list checks">' + R.humanSteps.map(function (x, i) { return '<li><input type="checkbox" id="hs' + i + '"><label for="hs' + i + '">' + rich(x) + '</label></li>'; }).join('') + '</ul></div></div>';
    var L = S.links || {};
    if (L.doc || L.runsheet || L.evidenceNote) {
      h += '<div class="sect"><div class="card"><h3>Repo documents</h3><ul class="list plain">';
      if (L.doc) h += '<li>Doc: <span class="mono">' + esc(L.doc) + '</span></li>';
      if (L.runsheet) h += '<li>Runsheet: <span class="mono">' + esc(L.runsheet) + '</span></li>';
      if (L.evidenceNote) h += '<li>Evidence note: <span class="mono">' + esc(L.evidenceNote) + '</span></li>';
      h += '</ul></div></div>';
    }
    $('#pane-run').innerHTML = h;
  }

  /* ---------- boot ---------- */
  function boot() {
    renderHeader(); renderTabs();
    $('#panes').innerHTML = TABS.map(function (t) { return '<section class="pane" id="pane-' + t[0] + '" role="tabpanel" aria-labelledby="tab-' + t[0] + '" hidden></section>'; }).join('');
    renderTimelineShell(); renderBuild(); renderValue(); renderFit(); renderRun();
    $('#foot').textContent = 'Generated from the scenario catalog (as of ' + D.asOf + '). Nothing on this page loads from the network.';
    var hs = readHash();
    if (S.depths && hs.depth && S.depths.some(function (d) { return d.id === hs.depth; })) state.depth = hs.depth;
    if (hs.step && S.depths) {
      var st = S.steps.filter(function (s) { return s.id === hs.step; })[0];
      if (st && st.depth) state.depth = st.depth;
    }
    renderTimeline();
    setTab(TABS.some(function (t) { return t[0] === hs.tab; }) ? hs.tab : 'timeline');
    if (hs.step) {
      var k = steps.map(function (s) { return s.id; }).indexOf(hs.step);
      if (k >= 0) { state.step = k; applyActive(true); writeHash(); }
    }
  }
  U.initTheme();
  boot();
})();
