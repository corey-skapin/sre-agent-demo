/* Shared helpers. No network, no libraries. */
var U = (function () {
  'use strict';
  var D = JSON.parse(document.getElementById('data').textContent);

  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }
  function rich(s) { return esc(s).replace(/`([^`]+)`/g, '<code>$1</code>'); }
  function $(s, r) { return (r || document).querySelector(s); }
  function $$(s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); }

  var EV = {};
  (D.evidenceLevels || []).forEach(function (e) { EV[e.id] = e; });
  function evLabel(id) { return EV[id] ? EV[id].label : id; }
  function evMeaning(id) { return EV[id] ? EV[id].meaning : ''; }

  var ICONS = {
    proven: '<svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="7" fill="currentColor"/><path d="M4.6 8.2l2.4 2.4 4.4-4.9" fill="none" stroke="#fff" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    'partly-proven': '<svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6.2" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M8 1.8a6.2 6.2 0 0 1 0 12.4z" fill="currentColor"/></svg>',
    rehearsed: '<svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6.2" fill="none" stroke="currentColor" stroke-width="1.8"/><circle cx="8" cy="8" r="2" fill="currentColor"/></svg>',
    'not-built': '<svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6.2" fill="none" stroke="currentColor" stroke-width="1.6" stroke-dasharray="2.6 2.2"/></svg>',
    measured: '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 8.5l3 3 6-7" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    estimate: '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M2.5 6c1.6-1.6 3.4-1.6 5.5 0s3.9 1.6 5.5 0M2.5 10.5c1.6-1.6 3.4-1.6 5.5 0s3.9 1.6 5.5 0" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/></svg>',
    'not-measured': '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M6 6.2c0-1.3 1-2.1 2.1-2.1s2 .8 2 1.9c0 1.7-2.1 1.8-2.1 3.4M8 12.4v.1" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/></svg>',
    clock: '<svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M8 4.5V8l2.4 1.6" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/></svg>',
    pointer: '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M5.5 2.5v7.2L4.2 8.4c-.6-.6-1.6 0-1.2.9L5 13.4c.4.7 1.1 1.1 1.9 1.1h3.6c1.1 0 2-.8 2.2-1.9l.4-2.8c.1-.7-.3-1.3-1-1.4l-2.4-.4V4.7a1.2 1.2 0 0 0-2.4 0" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/><path d="M12.5 1.5l1 1M14.5 4l-1.2.3M10 1v1.2" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>',
    check: '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="9" fill="currentColor"/><path d="M5.8 10.3l2.8 2.8 5.6-6.2" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    cross: '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="9" fill="currentColor"/><path d="M6.6 6.6l6.8 6.8M13.4 6.6l-6.8 6.8" stroke="#fff" stroke-width="2" stroke-linecap="round"/></svg>',
    warn: '<svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 1.8l8.6 15H1.4z" fill="currentColor" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/><path d="M10 7.4v4.6M10 14.6v.1" stroke="#fff" stroke-width="2" stroke-linecap="round"/></svg>',
    dot: '<svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="none" stroke="currentColor" stroke-width="2"/></svg>',
    hatch: '<svg viewBox="0 0 28 28" aria-hidden="true"><rect x="2" y="2" width="24" height="24" rx="5" fill="none" stroke="currentColor" stroke-width="2" stroke-dasharray="4 3"/><path d="M8 20L20 8M12 22L22 12M6 14L14 6" stroke="currentColor" stroke-width="1.6"/></svg>'
  };
  function icon(k) { return ICONS[k] || ''; }

  function statusBadge(ev) {
    return '<span class="badge st-' + esc(ev) + '">' + icon(ev) + esc(evLabel(ev)) + '</span>';
  }
  function stepEv(ev) {
    return '<span class="ev ev-' + esc(ev) + '">' + icon(ev) + esc(evLabel(ev)) + '</span>';
  }

  function copyText(text, btn) {
    function done(ok) {
      if (!btn) return;
      var old = btn.textContent;
      btn.textContent = ok ? 'Copied' : 'Press Ctrl+C';
      setTimeout(function () { btn.textContent = old; }, 1400);
    }
    try {
      if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(text).then(function () { done(true); }, function () { fallback(); });
        return;
      }
    } catch (e) { /* fall through */ }
    fallback();
    function fallback() {
      var ta = document.createElement('textarea');
      ta.value = text; ta.setAttribute('readonly', ''); ta.style.position = 'fixed'; ta.style.opacity = '0';
      document.body.appendChild(ta); ta.select();
      var ok = false;
      try { ok = document.execCommand('copy'); } catch (e) { ok = false; }
      document.body.removeChild(ta); done(ok);
    }
  }

  /* theme */
  function applyTheme(t) {
    if (t === 'light' || t === 'dark') document.documentElement.setAttribute('data-theme', t);
    else document.documentElement.removeAttribute('data-theme');
  }
  function currentTheme() {
    var a = document.documentElement.getAttribute('data-theme');
    if (a) return a;
    return window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  }
  function initTheme() {
    var saved = null;
    try { saved = localStorage.getItem('sre-diagram-theme'); } catch (e) { /* ignore */ }
    applyTheme(saved);
    var b = $('#theme');
    if (!b) return;
    function label() { b.textContent = currentTheme() === 'dark' ? 'Light mode' : 'Dark mode'; b.setAttribute('aria-pressed', currentTheme() === 'dark'); }
    label();
    b.addEventListener('click', function () {
      var n = currentTheme() === 'dark' ? 'light' : 'dark';
      applyTheme(n);
      try { localStorage.setItem('sre-diagram-theme', n); } catch (e) { /* ignore */ }
      label();
    });
  }

  function boolText(v) { return v === true ? 'Yes' : v === false ? 'No' : 'Not stated'; }

  return { D: D, esc: esc, rich: rich, $: $, $$: $$, evLabel: evLabel, evMeaning: evMeaning, icon: icon,
    statusBadge: statusBadge, stepEv: stepEv, copyText: copyText, initTheme: initTheme, boolText: boolText };
})();
