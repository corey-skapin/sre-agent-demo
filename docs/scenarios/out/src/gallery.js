/* Gallery page. Renders from the embedded catalog subset and the chooser mapping. */
(function () {
  'use strict';
  var D = U.D, esc = U.esc, rich = U.rich, $ = U.$, $$ = U.$$;
  var SC = D.scenarios, CH = D.chooser, byId = {};
  SC.forEach(function (s) { byId[s.id] = s; });
  var STATUSES = ['existing', 'to-build'];
  var F = { q: '', status: {}, arc: 'any', github: 'any', preview: 'any', aud: {}, tags: {} };
  var sel = [];

  function reWord(w) { return new RegExp('(^|[^A-Za-z0-9-])' + w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '($|[^A-Za-z0-9-])', 'i'); }
  function audMatch(s, chip) {
    var sigs = s.fit.signals || [];
    if (chip.signals.some(function (x) { return sigs.indexOf(x) >= 0; })) return true;
    return chip.words.some(function (w) { var r = reWord(w); return s.fit.audience.some(function (a) { return r.test(a); }); });
  }
  function hasPreview(s) { return !!(s.status.preview || (s.needs.previewFeatures && s.needs.previewFeatures.length)); }

  /* ---------- filtering ---------- */
  function visible(s) {
    var q = F.q.trim().toLowerCase();
    if (q) {
      var hay = (s.name + ' ' + s.pitch + ' ' + (s.fit.signals || []).join(' ')).toLowerCase();
      if (!q.split(/\s+/).every(function (t) { return hay.indexOf(t) >= 0; })) return false;
    }
    var st = Object.keys(F.status).filter(function (k) { return F.status[k]; });
    if (st.length && st.indexOf(s.status.state) < 0) return false;
    function tri(v, val) { return v === 'any' || (v === 'yes') === !!val; }
    if (!tri(F.arc, s.needs.arc.today) || !tri(F.github, s.needs.github) || !tri(F.preview, hasPreview(s))) return false;
    var au = Object.keys(F.aud).filter(function (k) { return F.aud[k]; });
    if (au.length && !au.some(function (id) { return audMatch(s, CH.audience.filter(function (c) { return c.id === id; })[0]); })) return false;
    var tg = Object.keys(F.tags).filter(function (k) { return F.tags[k]; });
    if (tg.length && !tg.some(function (t) { return (s.fit.signals || []).indexOf(t) >= 0; })) return false;
    return true;
  }

  function renderFilters() {
    var counts = {};
    SC.forEach(function (s) { counts[s.status.state] = (counts[s.status.state] || 0) + 1; });
    var h = '<div class="search"><input type="search" id="q" placeholder="Search name, pitch and signals" aria-label="Search scenarios"><button class="btn small" id="reset" type="button">Reset filters</button></div>';
    h += '<div class="fgroup"><span class="fl">Status</span>' + STATUSES.filter(function (k) { return counts[k]; }).map(function (k) {
      return '<button type="button" class="fchip" data-status="' + k + '" aria-pressed="false">' + esc(U.evLabel(k)) + ' <span class="n">' + counts[k] + '</span></button>';
    }).join('') + '</div>';
    [['arc', 'Needs Arc today'], ['github', 'Needs GitHub'], ['preview', 'Preview features']].forEach(function (x) {
      h += '<div class="fgroup"><span class="fl">' + x[1] + '</span><span class="seg" role="group" aria-label="' + x[1] + '">' +
        ['any', 'yes', 'no'].map(function (v) { return '<button type="button" data-tri="' + x[0] + '" data-v="' + v + '" aria-pressed="' + (v === 'any') + '">' + (v === 'any' ? 'Any' : v === 'yes' ? 'Yes' : 'No') + '</button>'; }).join('') + '</span></div>';
    });
    h += '<div class="fgroup"><span class="fl">Audience</span>' + CH.audience.map(function (c) {
      return '<button type="button" class="fchip" data-aud="' + c.id + '" aria-pressed="false">' + esc(c.label) + '</button>';
    }).join('') + '</div>';
    var sigs = {};
    SC.forEach(function (s) { (s.fit.signals || []).forEach(function (x) { sigs[x] = 1; }); });
    h += '<details><summary style="cursor:pointer;color:var(--accent);font-size:13.5px">All signal tags (' + Object.keys(sigs).length + ')</summary><div class="fgroup" style="margin-top:8px">' + Object.keys(sigs).sort().map(function (t) {
      return '<button type="button" class="fchip" data-tag="' + esc(t) + '" aria-pressed="false">' + esc(t) + '</button>';
    }).join('') + '</div></details>';
    $('#toolbar').innerHTML = h;
    $('#q').addEventListener('input', function (e) { F.q = e.target.value; renderCards(); });
    $('#reset').addEventListener('click', function () {
      F = { q: '', status: {}, arc: 'any', github: 'any', preview: 'any', aud: {}, tags: {} };
      $('#q').value = ''; syncFilterUI(); renderCards();
    });
    $$('[data-status]').forEach(function (b) { b.addEventListener('click', function () { var k = b.getAttribute('data-status'); F.status[k] = !F.status[k]; syncFilterUI(); renderCards(); }); });
    $$('[data-aud]').forEach(function (b) { b.addEventListener('click', function () { var k = b.getAttribute('data-aud'); F.aud[k] = !F.aud[k]; syncFilterUI(); renderCards(); }); });
    $$('[data-tag]').forEach(function (b) { b.addEventListener('click', function () { var k = b.getAttribute('data-tag'); F.tags[k] = !F.tags[k]; syncFilterUI(); renderCards(); }); });
    $$('[data-tri]').forEach(function (b) { b.addEventListener('click', function () { F[b.getAttribute('data-tri')] = b.getAttribute('data-v'); syncFilterUI(); renderCards(); }); });
  }
  function syncFilterUI() {
    $$('[data-status]').forEach(function (b) { b.setAttribute('aria-pressed', !!F.status[b.getAttribute('data-status')]); });
    $$('[data-aud]').forEach(function (b) { b.setAttribute('aria-pressed', !!F.aud[b.getAttribute('data-aud')]); });
    $$('[data-tag]').forEach(function (b) { b.setAttribute('aria-pressed', !!F.tags[b.getAttribute('data-tag')]); });
    $$('[data-tri]').forEach(function (b) { b.setAttribute('aria-pressed', F[b.getAttribute('data-tri')] === b.getAttribute('data-v')); });
  }

  /* ---------- cards ---------- */
  function card(s) {
    var a = s.fit.audience, shown = a.slice(0, 3), arc = s.needs.arc;
    var arcT = arc.today ? 'Yes' : 'No';
    var on = sel.indexOf(s.id) >= 0, full = sel.length >= 3 && !on;
    var h = '<article class="sc' + (s.status.state === 'to-build' ? ' nb' : '') + (on ? ' sel' : '') + '" data-id="' + s.id + '"><div class="body">';
    h += '<div class="chips">' + U.statusBadge(s.status.state) + (s.status.preview ? '<span class="badge preview">Preview feature</span>' : '') + '</div>';
    h += '<h2><a href="' + s.id + '.html">' + esc(s.name) + '</a></h2><p class="p">' + esc(s.pitch) + '</p>';
    h += '<p class="stsum" data-stsum="' + s.id + '">' + esc(s.status.summary) + '</p>';
    if (s.depths && s.depths.length) {
      h += '<ul class="dlist" aria-label="Depths">' + s.depths.map(function (d) {
        return '<li data-depth-status="' + esc(d.id) + '"><span class="dn">' + esc(d.name) + ' ' + U.statusBadge(d.state) + '</span><span class="dt">' + esc(d.tested) + '</span></li>';
      }).join('') + '</ul>';
    }
    h += '<div class="chips">' + shown.map(function (x) { return '<span class="tag" title="' + esc(x) + '">' + esc(x) + '</span>'; }).join('') + (a.length > 3 ? '<span class="tag" title="' + esc(a.slice(3).join('; ')) + '">+' + (a.length - 3) + ' more</span>' : '') + '</div>';
    h += '<dl><dt>Arc</dt><dd>' + esc(arcT) + '</dd><dt>Run time</dt><dd title="' + esc(s.run.runTime) + '">' + esc(s.run.runTime) + '</dd><dt>Approve clicks</dt><dd title="' + esc(s.run.approveClicks) + '">' + esc(s.run.approveClicks) + '</dd>' +
      '<dt>Switch</dt><dd>' + s.switches.map(function (x) { return '<span class="tag sw">' + esc(x) + '</span>'; }).join(' ') + '</dd></dl></div>';
    h += '<div class="foot2"><label><input type="checkbox" data-cmp="' + s.id + '"' + (on ? ' checked' : '') + (full ? ' disabled' : '') + '> Compare</label><a href="' + s.id + '.html">Open diagram &rarr;</a></div></article>';
    return h;
  }
  function renderCards() {
    var list = SC.filter(visible);
    $('#count').textContent = list.length + ' of ' + SC.length + ' scenarios';
    $('#grid').innerHTML = list.length ? list.map(card).join('') : '<div class="nores card" style="grid-column:1/-1">No scenario matches these filters. Try Reset filters.</div>';
    $$('[data-cmp]').forEach(function (c) {
      c.addEventListener('change', function () {
        var id = c.getAttribute('data-cmp'), i = sel.indexOf(id);
        if (c.checked && i < 0 && sel.length < 3) sel.push(id); else if (!c.checked && i >= 0) sel.splice(i, 1);
        updateCompareBtn(); renderCards();
      });
    });
  }
  function updateCompareBtn() {
    var b = $('#cmpbtn');
    b.textContent = 'Compare (' + sel.length + ' of 3)'; b.disabled = sel.length < 2;
    $('#cmpclear').hidden = sel.length === 0;
  }

  /* ---------- compare ---------- */
  function openCompare() {
    var L = sel.map(function (id) { return byId[id]; }), h = '';
    function row(label, fn) { return '<tr><th scope="row">' + label + '</th>' + L.map(function (s) { return '<td>' + fn(s) + '</td>'; }).join('') + '</tr>'; }
    function ul(a) { return '<ul>' + a.map(function (x) { return '<li>' + rich(x) + '</li>'; }).join('') + '</ul>'; }
    h += '<div class="modal" id="modal" role="dialog" aria-modal="true" aria-labelledby="mt"><div class="mbox"><div class="mh"><h2 id="mt">Compare scenarios</h2><button class="btn small" id="mclose" type="button">Close</button></div><div class="tbl-wrap"><table class="cmp"><thead><tr><th></th>' +
      L.map(function (s) { return '<th scope="col"><a href="' + s.id + '.html">' + esc(s.name) + '</a></th>'; }).join('') + '</tr></thead><tbody>';
    h += row('Pitch', function (s) { return esc(s.pitch); });
    h += row('Status', function (s) { return U.statusBadge(s.status.state) + '<p style="margin:6px 0 0;font-size:13px">' + esc(s.status.summary) + '</p>'; });
    if (L.some(function (s) { return s.depths && s.depths.length; })) {
      h += row('Depths', function (s) { return s.depths && s.depths.length ? '<ul>' + s.depths.map(function (d) { return '<li><b>' + esc(d.name) + '</b> ' + U.statusBadge(d.state) + '<br><span style="font-size:13px">' + esc(d.tested) + '</span></li>'; }).join('') + '</ul>' : 'None'; });
    }
    h += row('Audience', function (s) { return ul(s.fit.audience); });
    h += row('Good when', function (s) { return ul(s.fit.goodWhen); });
    h += row('Poor when', function (s) { return ul(s.fit.poorWhen); });
    h += row('Arc', function (s) { var a = s.needs.arc; return '<b>Needed:</b> ' + (a.today ? 'Yes' : 'No') + (a.note ? '<br><span style="color:var(--ink2)">' + rich(a.note) + '</span>' : ''); });
    h += row('GitHub', function (s) { return U.boolText(s.needs.github); });
    h += row('Time', function (s) { return '<b>Build:</b> ' + rich(s.run.buildTime) + '<br><b>Run:</b> ' + rich(s.run.runTime); });
    h += row('Approve clicks', function (s) { return rich(s.run.approveClicks); });
    h += row('Cost', function (s) { return s.run.cost ? rich(s.run.cost) : 'Not stated'; });
    h += row('Preview', function (s) { return hasPreview(s) ? '<b>Yes</b>' + (s.needs.previewFeatures && s.needs.previewFeatures.length ? ul(s.needs.previewFeatures) : '') : 'No'; });
    h += '</tbody></table></div></div></div>';
    var host = document.createElement('div'); host.id = 'modalhost'; host.innerHTML = h; document.body.appendChild(host);
    var close = function () { document.body.removeChild(host); document.removeEventListener('keydown', esck); $('#cmpbtn').focus(); };
    function esck(e) { if (e.key === 'Escape') close(); }
    document.addEventListener('keydown', esck);
    $('#mclose').addEventListener('click', close);
    $('#modal').addEventListener('click', function (e) { if (e.target.id === 'modal') close(); });
    $('#mclose').focus();
  }

  /* ---------- help me choose ---------- */
  var A = { aud: {}, story: {}, servers: 'unsure', github: 'unsure', preview: true, existing: false, time: 'any' };

  function score(s) {
    var parts = [], used = {}, sigs = s.fit.signals || [];
    function addSignals(chip, kind) {
      var m = chip.signals.filter(function (x) { return sigs.indexOf(x) >= 0 && !used[x]; });
      m.forEach(function (x) { used[x] = 1; });
      if (m.length) parts.push({ pts: m.length, text: 'Matches "' + chip.label + '" through its signals: ' + m.join(', ') });
      if (kind === 'aud') {
        var hit = null;
        chip.words.some(function (w) { var r = reWord(w); return s.fit.audience.some(function (a) { if (r.test(a)) { hit = a; return true; } return false; }); });
        if (hit) parts.push({ pts: 2, text: 'Its audience list names "' + hit + '"' });
      }
    }
    CH.audience.forEach(function (c) { if (A.aud[c.id]) addSignals(c, 'aud'); });
    CH.story.forEach(function (c) { if (A.story[c.id]) addSignals(c, 'story'); });
    if (A.servers === 'arc') addSignals({ label: 'They run Arc or on-premises servers', signals: CH.serversArc.signals }, 'x');
    if (A.servers === 'cloud' && (sigs.indexOf('arc') >= 0 || sigs.indexOf('on-premises') >= 0)) parts.push({ pts: -2, text: 'Centres on Arc or on-premises servers, and they are cloud only' });
    if (A.github === 'yes') addSignals({ label: 'They use GitHub', signals: CH.githubYes.signals }, 'x');
    if (A.github === 'no' && s.needs.github) parts.push({ pts: -1, text: 'Needs a GitHub account and they do not use GitHub' });
    if (!A.preview && hasPreview(s)) parts.push({ pts: -3, text: 'Relies on a preview feature and they are not comfortable with that' });
    var ev = s.status.state;
    if (A.existing && ev !== 'existing') parts.push({ pts: -3, text: 'To build, and you only want demos that exist' });
    var rd = CH.readiness[ev] || 0;
    if (rd) parts.push({ pts: rd, text: rd > 0 ? 'Existing, so ready to run' : 'To build, so not ready to run', ready: true });
    if (A.time !== 'any') {
      var lim = +A.time, t = CH.shortest[s.id];
      if (!t) parts.push({ pts: 0, text: 'No measured run time, so the time slot cannot be checked' });
      else if (t.minutes <= lim) parts.push({ pts: 1, text: 'Has a form of about ' + t.minutes + ' minutes, which fits the slot' });
      else parts.push({ pts: -2, text: 'Shortest form is about ' + t.minutes + ' minutes, longer than the slot' });
    }
    var total = parts.reduce(function (a, p) { return a + p.pts; }, 0);
    return { s: s, total: total, parts: parts };
  }
  function anyAnswer() {
    return Object.keys(A.aud).some(function (k) { return A.aud[k]; }) || Object.keys(A.story).some(function (k) { return A.story[k]; }) ||
      A.servers !== 'unsure' || A.github !== 'unsure' || !A.preview || A.existing || A.time !== 'any';
  }
  function radio(name, opts, cur) {
    return '<div class="chips">' + opts.map(function (o) {
      return '<label class="fchip" style="cursor:pointer"><input type="radio" name="' + name + '" value="' + o[0] + '"' + (cur === o[0] ? ' checked' : '') + '> ' + esc(o[1]) + '</label>';
    }).join('') + '</div>';
  }
  function renderChooser() {
    var h = '<h2>Help me choose</h2><p class="sub">Tick what you know. The ranking updates as you go. The score is a simple count, shown in full below.</p><div class="choose"><div>';
    h += '<div class="qgrp"><h3>Who is in the room</h3><div class="chips">' + CH.audience.map(function (c) { return '<button type="button" class="fchip" data-ca="' + c.id + '" aria-pressed="' + !!A.aud[c.id] + '">' + esc(c.label) + '</button>'; }).join('') + '</div></div>';
    h += '<div class="qgrp"><h3>The story you want to tell</h3><div class="chips">' + CH.story.map(function (c) { return '<button type="button" class="fchip" data-cs="' + c.id + '" aria-pressed="' + !!A.story[c.id] + '">' + esc(c.label) + '</button>'; }).join('') + '</div></div>';
    h += '<div class="qgrp"><h3>Their servers</h3>' + radio('servers', [['unsure', 'Not sure'], ['arc', 'Arc or on-premises servers'], ['cloud', 'Cloud only, no Arc']], A.servers) + '</div>';
    h += '<div class="qgrp"><h3>Do they use GitHub</h3>' + radio('github', [['unsure', 'Not sure'], ['yes', 'Yes'], ['no', 'No']], A.github) + '</div>';
    h += '<div class="qgrp"><h3>Preview features and what exists</h3><div class="chips"><label class="fchip" style="cursor:pointer"><input type="checkbox" id="prev"' + (A.preview ? ' checked' : '') + '> Comfortable with preview features</label><label class="fchip" style="cursor:pointer"><input type="checkbox" id="exist"' + (A.existing ? ' checked' : '') + '> Only show demos that exist</label></div></div>';
    h += '<div class="qgrp"><h3>Time available for the demo</h3>' + radio('time', [['any', 'Any'], ['5', '5 minutes or less'], ['10', 'About 10 minutes'], ['20', '20 minutes or more']], A.time) + '</div>';
    h += '</div><div><div id="ranking" aria-live="polite"></div></div></div>';
    h += '<details class="how-score"><summary>How the score is made, and what was assumed</summary><div id="howscore"></div></details>';
    $('#chooser').innerHTML = h;
    $$('[data-ca]').forEach(function (b) { b.addEventListener('click', function () { var k = b.getAttribute('data-ca'); A.aud[k] = !A.aud[k]; b.setAttribute('aria-pressed', !!A.aud[k]); renderRanking(); }); });
    $$('[data-cs]').forEach(function (b) { b.addEventListener('click', function () { var k = b.getAttribute('data-cs'); A.story[k] = !A.story[k]; b.setAttribute('aria-pressed', !!A.story[k]); renderRanking(); }); });
    $$('input[name=servers]').forEach(function (r) { r.addEventListener('change', function () { A.servers = r.value; renderRanking(); }); });
    $$('input[name=github]').forEach(function (r) { r.addEventListener('change', function () { A.github = r.value; renderRanking(); }); });
    $$('input[name=time]').forEach(function (r) { r.addEventListener('change', function () { A.time = r.value; renderRanking(); }); });
    $('#prev').addEventListener('change', function (e) { A.preview = e.target.checked; renderRanking(); });
    $('#exist').addEventListener('change', function (e) { A.existing = e.target.checked; renderRanking(); });
    renderHow(); renderRanking();
  }
  function sgn(n) { return (n > 0 ? '+' : n < 0 ? '\u2212' : '') + Math.abs(n); }
  function renderRanking() {
    var el = $('#ranking');
    if (!anyAnswer()) { el.innerHTML = '<div class="card"><p class="how" style="margin:0">Choose at least one thing on the left and the best fits appear here.</p></div>'; return; }
    var R = SC.map(score).map(function (r, i) { r.i = i; return r; }).sort(function (a, b) { return b.total - a.total || a.i - b.i; });
    var h = '<ol class="rank">';
    R.slice(0, 3).forEach(function (r, k) {
      var s = r.s, pos = r.parts.filter(function (p) { return p.pts > 0 && !p.ready; }).sort(function (a, b) { return b.pts - a.pts; }).slice(0, 3);
      var neg = r.parts.filter(function (p) { return p.pts < 0 && !p.ready; });
      h += '<li class="top"><div class="rh"><span class="tag">#' + (k + 1) + '</span><a href="' + s.id + '.html">' + esc(s.name) + '</a>' + U.statusBadge(s.status.state) + '<span class="score">Score ' + r.total + '</span></div>';
      h += '<p style="margin:6px 0 0;font-size:14px">' + esc(s.pitch) + '</p><ul>';
      pos.forEach(function (p) { h += '<li><b>' + sgn(p.pts) + '</b> ' + esc(p.text) + '</li>'; });
      if (!pos.length) h += '<li>No strong matches on what you ticked.</li>';
      neg.forEach(function (p) { h += '<li><b>' + sgn(p.pts) + '</b> ' + esc(p.text) + '</li>'; });
      h += '</ul>';
      var pair = [];
      if (s.needs.requires && s.needs.requires.length) pair.push('Also needs: ' + s.needs.requires.map(function (x) { return '<a href="' + x + '.html">' + esc(byId[x] ? byId[x].name : x) + '</a>'; }).join(', '));
      if (s.needs.worksBestWith && s.needs.worksBestWith.length) pair.push('Works best with: ' + s.needs.worksBestWith.map(function (x) { return '<a href="' + x + '.html">' + esc(byId[x] ? byId[x].name : x) + '</a>'; }).join(', '));
      if (pair.length) h += '<p style="margin:6px 0 0;font-size:13px;color:var(--ink2)">' + pair.join('<br>') + '</p>';
      h += '<details><summary>Full score breakdown</summary><ul>' + r.parts.map(function (p) { return '<li>' + sgn(p.pts) + ': ' + esc(p.text) + '</li>'; }).join('') + '</ul></details></li>';
    });
    h += '</ol><details class="how-score"><summary>All nine scores</summary><table class="tbl" style="margin-top:8px"><tbody>' +
      R.map(function (r) { return '<tr><td><a href="' + r.s.id + '.html">' + esc(r.s.name) + '</a></td><td>' + U.evLabel(r.s.status.state) + '</td><td style="text-align:right">' + r.total + '</td></tr>'; }).join('') + '</tbody></table></details>';
    el.innerHTML = h;
  }
  function renderHow() {
    var h = '<p>Each scenario starts at 0 and gains or loses points. Ties keep the catalog order.</p><table class="tbl"><thead><tr><th>Rule</th><th>Points</th></tr></thead><tbody>' +
      '<tr><td>A signal in the scenario\'s <code>fit.signals</code> matches a ticked audience, story, server or GitHub option (each signal counted once)</td><td>+1 each</td></tr>' +
      '<tr><td>A ticked audience option matches a line in the scenario\'s <code>fit.audience</code> (whole word match)</td><td>+2 each</td></tr>' +
      '<tr><td>Ready to run: existing / to build</td><td>+1 / \u22121</td></tr>' +
      '<tr><td>Cloud only, and the scenario centres on Arc or on-premises servers (signals <code>arc</code> or <code>on-premises</code>)</td><td>\u22122</td></tr>' +
      '<tr><td>No GitHub, and <code>needs.github</code> is true</td><td>\u22121</td></tr>' +
      '<tr><td>Not comfortable with preview features, and the scenario uses one</td><td>\u22123</td></tr>' +
      '<tr><td>Only demos that exist wanted, and the scenario is to build</td><td>\u22123</td></tr>' +
      '<tr><td>Time slot: shortest form fits / does not fit / not measured</td><td>+1 / \u22122 / 0</td></tr></tbody></table>';
    h += '<p><b>Assumptions.</b> The option groups below are my mapping onto the catalog\'s own signal tags and audience wording; the catalog has no audience categories of its own. Every scenario needs the Arc estate today, so Arc is scored on the customer\'s servers, not on your build.</p>';
    function map(title, arr) {
      return '<h4 style="margin:12px 0 4px">' + title + '</h4><table class="tbl"><tbody>' + arr.map(function (c) { return '<tr><td style="width:34%">' + esc(c.label) + '</td><td>Signals: ' + c.signals.map(esc).join(', ') + (c.words && c.words.length ? '<br>Audience words: ' + c.words.map(esc).join(', ') : '') + '</td></tr>'; }).join('') + '</tbody></table>';
    }
    h += map('Who is in the room', CH.audience) + map('The story you want', CH.story);
    h += map('Their servers and GitHub', [{ label: 'Arc or on-premises servers', signals: CH.serversArc.signals, words: [] }, { label: 'Uses GitHub', signals: CH.githubYes.signals, words: [] }]);
    h += '<h4 style="margin:12px 0 4px">Shortest demo form, taken from the catalog\'s own text</h4><table class="tbl"><tbody>' + SC.map(function (s) {
      var t = CH.shortest[s.id];
      return '<tr><td style="width:34%">' + esc(s.name) + '</td><td>' + (t ? 'About ' + t.minutes + ' minutes (' + esc(t.source) + ': "' + esc(t.quote) + '")' : 'Not measured, so no time check') + '</td></tr>';
    }).join('') + '</tbody></table>';
    $('#howscore').innerHTML = h;
  }

  /* ---------- go together ---------- */
  function renderTogether() {
    var inReq = {}, inBest = {};
    SC.forEach(function (s) {
      (s.needs.requires || []).forEach(function (x) { (inReq[x] = inReq[x] || []).push(s.id); });
      (s.needs.worksBestWith || []).forEach(function (x) { (inBest[x] = inBest[x] || []).push(s.id); });
    });
    function link(id) { return '<a href="' + id + '.html">' + esc(byId[id] ? byId[id].name : id) + '</a>'; }
    var hubs = Object.keys(inReq).sort(function (a, b) { return inReq[b].length - inReq[a].length; });
    var h = '';
    hubs.forEach(function (id) {
      h += '<p class="lead" style="font-size:16px;margin:0 0 10px"><b>' + link(id) + '</b> is the base: ' + inReq[id].length + ' scenarios require it (' + inReq[id].map(link).join(', ') + '). Run it first, then add the ones that build on it.</p>';
    });
    h += '<div class="together">';
    SC.forEach(function (s) {
      var rq = s.needs.requires || [], bw = s.needs.worksBestWith || [], cf = s.needs.conflicts || [];
      h += '<div class="tg"><h3>' + link(s.id) + '</h3>' +
        '<p><b>Requires:</b> ' + (rq.length ? rq.map(link).join(', ') : 'nothing else') + '</p>' +
        '<p><b>Works best with:</b> ' + (bw.length ? bw.map(link).join(', ') : 'no pairing listed') + '</p>' +
        (cf.length ? '<p><b>Conflicts with:</b> ' + cf.map(link).join(', ') + '</p>' : '') + '</div>';
    });
    h += '</div>';
    $('#together').innerHTML = h;
  }

  /* ---------- boot ---------- */
  function boot() {
    renderFilters(); renderCards(); renderChooser(); renderTogether(); updateCompareBtn();
    $('#cmpbtn').addEventListener('click', openCompare);
    $('#cmpclear').addEventListener('click', function () { sel = []; updateCompareBtn(); renderCards(); });
    var cb = $('#choosebtn'), dr = $('#chooser');
    cb.addEventListener('click', function () { var open = dr.hidden; dr.hidden = !open; cb.setAttribute('aria-expanded', open); if (open) dr.scrollIntoView({ block: 'nearest' }); });
    $('#asof').textContent = 'Catalog as of ' + D.asOf;
  }
  U.initTheme();
  boot();
})();
