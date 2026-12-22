/* Tiny template runtime for the booking site. The page's <template id="tpl"> holds the markup with {{ holes }}, <sc-if> and
   <sc-for>; a component's renderVals() gives the values. Every render patches the live DOM by key, so inputs keep their text and
   running animations are not restarted. No dependency, no eval. */
(function (w) {
  'use strict';
  var HOLE = /\{\{\s*([\w.]+)\s*\}\}/g, ONE = /^\s*\{\{\s*([\w.]+)\s*\}\}\s*$/;
  function look(ctx, path) { var p = path.split('.'), v = ctx; for (var i = 0; i < p.length; i++) { if (v == null) return undefined; v = v[p[i]]; } return v; }
  function fill(s, ctx) { return s.replace(HOLE, function (_, p) { var v = look(ctx, p); return v == null || v === false ? '' : v; }); }
  function walk(nodes, ctx, key, out) {
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i], k = key + '.' + i;
      if (n.nodeType === 3) { var t = n.nodeValue; if (!/\S/.test(t) && t.indexOf('\n') >= 0) continue; out.push({ k: k, t: t.indexOf('{{') < 0 ? t : fill(t, ctx) }); continue; }
      if (n.nodeType !== 1) continue;
      var tag = n.localName;
      if (tag === 'sc-if') { if (look(ctx, ONE.exec(n.getAttribute('value'))[1])) walk(n.childNodes, ctx, k, out); continue; }
      if (tag === 'sc-for') {
        var list = look(ctx, ONE.exec(n.getAttribute('list'))[1]) || [], as = n.getAttribute('as');
        for (var j = 0; j < list.length; j++) { var c = Object.create(ctx); c[as] = list[j]; walk(n.childNodes, c, k + '#' + j, out); }
        continue;
      }
      var at = {}, ev = null;
      for (var a = 0; a < n.attributes.length; a++) {
        var x = n.attributes[a], m = ONE.exec(x.value), v = m ? look(ctx, m[1]) : x.value.indexOf('{{') < 0 ? x.value : fill(x.value, ctx);
        if (/^on/.test(x.name)) (ev = ev || {})[x.name.slice(2)] = v; else at[x.name] = v;
      }
      var kids = []; walk(n.childNodes, ctx, '', kids);
      out.push({ k: k, tag: tag, ns: n.namespaceURI, at: at, ev: ev, kids: kids });
    }
  }
  function setAttr(el, name, v) {
    if (name === 'value') { v = v == null ? '' : String(v); if (el.value !== v) el.value = v; return; }
    if (name.indexOf('aria-') !== 0 && typeof v === 'boolean') v = v ? '' : null;
    if (v == null) { if (el.hasAttribute(name)) el.removeAttribute(name); return; }
    v = String(v); if (el.getAttribute(name) !== v) el.setAttribute(name, v);
  }
  function apply(el, v) {
    var old = el.__at || {}, k;
    for (k in old) if (!(k in v.at)) el.removeAttribute(k);
    for (k in v.at) setAttr(el, k, v.at[k]);
    el.__at = v.at; el.__ev = v.ev || {};
    el.__on = el.__on || {};
    Object.keys(el.__ev).forEach(function (e) { if (!el.__on[e]) { el.__on[e] = 1; el.addEventListener(e, function (x) { var f = el.__ev[e]; if (typeof f === 'function') f(x); }, e.indexOf('touch') === 0 ? { passive: true } : false); } });
  }
  function make(v) {
    if (v.tag === undefined) { var t = document.createTextNode(v.t); t.__k = v.k; return t; }
    var el = document.createElementNS(v.ns, v.tag); el.__k = v.k; el.__tag = v.tag; patch(el, v.kids); apply(el, v); return el;
  }
  function patch(host, list) {
    var have = {}, n = host.firstChild, i;
    for (; n; n = n.nextSibling) if (n.__k !== undefined) have[n.__k] = n;
    var at = host.firstChild;
    for (i = 0; i < list.length; i++) {
      var v = list[i], el = have[v.k];
      if (el && el.__tag === v.tag) { delete have[v.k]; if (v.tag === undefined) { if (el.nodeValue !== v.t) el.nodeValue = v.t; } else { patch(el, v.kids); apply(el, v); } }
      else el = make(v);
      if (el === at) at = at.nextSibling; else host.insertBefore(el, at);
    }
    for (i in have) if (have[i].parentNode === host) host.removeChild(have[i]);
  }
  function Logic() { this.state = {}; }
  Logic.prototype.setState = function (s) {
    var me = this; Object.assign(me.state, typeof s === 'function' ? s(me.state) : s);
    if (me.onState) me.onState();
    if (!me._q) { me._q = 1; Promise.resolve().then(function () { me._q = 0; me.render(); }); }
  };
  Logic.prototype.render = function () { var out = []; walk(this.tpl, this.renderVals(), '', out); patch(this.host, out); if (this.after) this.after(); };
  Logic.prototype.mount = function (tpl, host) { this.tpl = tpl.content.childNodes; this.host = host; host.textContent = ''; this.render(); if (this.ready) this.ready(); };
  w.DCLogic = Logic;
})(window);
