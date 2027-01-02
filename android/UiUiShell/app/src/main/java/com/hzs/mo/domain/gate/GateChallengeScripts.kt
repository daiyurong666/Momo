package com.hzs.mo.domain.gate

/**
 * 过门用 JS 脚本（来源与 Hentai-Park 的关系见 THIRD_PARTY_NOTICES.md）：
 *  - CHALLENGE_INPUT_SCRIPT：由 https://github.com/twobirdsfly/Hentai-Park 的
 *    BrowserChallengeInput.kt `challengeScript` 改写对象名（__parkChallengeInput → __momChallengeInput），
 *    保留 shadow root 采集、Turnstile iframe 可见性/尺寸/命中检测与 3 次/8 秒冷却逻辑；
 *  - CONFIRMATION_SCRIPT：由上游 native/park-ffi/src/confirmation.js 移植为 __momConfirmation，
 *    支持 selector / readySelector / clickSelector / checkSelector / birthDate / 多阶段 questionnaire、
 *    同源提交与表单安全校验；每个文档代次最多提交一次；
 *  - DOCUMENT_STATE_SCRIPT：无声明规则站点的通用挑战/确认状态与文本按钮兜底；
 *  - confirmationStateScript(...)：将当前站点规则与目标地址注入声明式确认脚本并返回状态。
 *
 * 注意：本版已移除自研的硬编码指纹覆盖脚本（真实 WebView 环境 + 真实 UA），
 * 避免伪造 platform/vendor/timezone/canvas 与真实设备不一致被站点风控识别。
 */
object GateChallengeScripts {

    const val CHALLENGE_INPUT_SCRIPT: String = """
(() => {
  if (window !== window.top || window.__momChallengeInput) return;
  const roots = new WeakMap();
  const attach = Element.prototype.attachShadow;
  Element.prototype.attachShadow = function(...args) {
    const root = Reflect.apply(attach, this, args);
    roots.set(this, root);
    return root;
  };
  const token = [...crypto.getRandomValues(new Uint32Array(4))].join('-');
  let attempts = 0, lastInput = -Infinity;
  const trusted = value => {
    try {
      const u = new URL(value);
      return u.protocol === 'https:' && u.hostname === 'challenges.cloudflare.com' &&
        !u.port && !u.username && !u.password;
    } catch (_) { return false; }
  };
  const snapshot = (expected, take = false) => {
    const attemptToken = token + '-' + attempts;
    if (attempts >= 3 || performance.now() - lastInput < 8000 ||
        (expected && expected !== attemptToken) || document.readyState !== 'complete') return null;
    const frames = [];
    let budget = 10000;
    const visit = (root, depth = 0) => {
      if (depth > 32) { budget = 0; return; }
      for (const el of root.querySelectorAll('*')) {
        if (--budget <= 0) return;
        if (el.tagName === 'IFRAME' && trusted(el.src)) frames.push(el);
        const shadow = roots.get(el) || el.shadowRoot;
        if (shadow) visit(shadow, depth + 1);
      }
    };
    visit(document);
    if (budget <= 0) return null;
    // Cloudflare may keep more than one challenge iframe in the document
    // while replacing the widget. Select the visible, correctly sized frame
    // that actually receives a hit instead of requiring exactly one iframe.
    let selected = null;
    for (const frame of frames) {
      const r = frame.getBoundingClientRect();
      if (r.width < 290 || r.width > 310 || r.height < 60 || r.height > 85 ||
          r.x < 0 || r.y < 0 || r.right > innerWidth || r.bottom > innerHeight) continue;
      let visible = true;
      for (let node = frame; node; node = node.parentElement || node.getRootNode().host) {
        const style = getComputedStyle(node);
        if (style.visibility !== 'visible' || style.display === 'none' || Number(style.opacity) === 0) { visible = false; break; }
      }
      if (!visible) continue;
      const x = r.x + 28, y = r.y + r.height / 2;
      let root = document, hit;
      for (let depth = 0; depth <= 32; depth++) {
        hit = root.elementFromPoint(x, y);
        if (!hit) break;
        const shadow = roots.get(hit) || hit.shadowRoot;
        if (!shadow) break;
        root = shadow;
      }
      if (hit === frame) { selected = {frame, r, x, y}; break; }
    }
    if (!selected) return null;
    const {frame, r, x, y} = selected;
    if (take) { attempts++; lastInput = performance.now(); }
    return {token: attemptToken, url: location.href, frame: frame.src, x, y,
      width: innerWidth, height: innerHeight};
  };
  Object.defineProperty(window, '__momChallengeInput', {
    value: Object.freeze({snapshot}), configurable: false, writable: false
  });
})();
"""

    /** 仅在检测到挑战标记时才请求 snapshot（与 Hentai-Park attempt 中的第一段 JS 等价）。 */
    const val CHALLENGE_SNAPSHOT_PROBE_SCRIPT: String = """(() => {
      const html = document.documentElement?.outerHTML || '';
      if (!/(?:window\.)?_cf_chl_opt\s*=|\bid\s*=\s*["'](?:challenge-form|cf-challenge-running)["']/i.test(html)
          && !/^(?:Just a moment|Attention Required)\b/i.test(document.title || '')) return false;
      return JSON.stringify(window.__momChallengeInput?.snapshot(null, false) || null);
    })()"""

    /**
     * 声明式确认引擎（移植自 Hentai-Park native/park-ffi/src/confirmation.js）：
     * 返回 READY:<doc> / WAITING / SUBMITTED / NO_GATE / NOT_MATCHED / ERROR / LOADING。
     * 仅在主框架 HTTPS、目标同源且为 HTML 文档时执行；点击/提交前校验同源 action 与 form 归属。
     */
    const val CONFIRMATION_SCRIPT: String = """
(() => {
  if (window !== window.top || window.__momConfirmation) return;
  const inspect = (conf, target, submitted) => {
    try {
      if (location.protocol !== 'https:' ||
          location.origin !== new URL(target).origin || document.contentType !== 'text/html') return 'ERROR';
      if (document.readyState && document.readyState !== 'complete') return 'LOADING';
      const sameOrigin = address => {
        const url = new URL(address, document.baseURI);
        return url.origin === location.origin && !url.username && !url.password;
      };
      const safeHref = raw => {
        if (!raw) return true;
        const trimmed = String(raw).trim();
        if (/^javascript:\s*(?:void\s*\(\s*0\s*\)|[A-Za-z_$][\w$]*\s*\(\s*\)\s*;?)\s*$/i.test(trimmed)) return true;
        return sameOrigin(trimmed);
      };
      const isVisible = el => {
        if (!el || el.closest('[hidden]') || el.style.display === 'none') return false;
        const view = el.ownerDocument && el.ownerDocument.defaultView;
        if (view && typeof view.getComputedStyle === 'function') {
          const style = view.getComputedStyle(el);
          if (style && (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) === 0)) return false;
        }
        if (typeof el.getClientRects === 'function' && view) {
          const rects = el.getClientRects();
          if (rects && rects.length === 0) return false;
        }
        return true;
      };
      const validSubmit = (form, button, allowDisabled = false) => {
        if (!button || (!allowDisabled && button.disabled) || button.form !== form || !sameOrigin(form.action)) return false;
        return !button.hasAttribute('formaction') || sameOrigin(button.formAction);
      };
      const auto = conf.auto || {};
      const norm = s => String(s || '').replace(/\s+/g, ' ').trim();
      const qOne = (root, sel) => {
        if (!sel) return null;
        try {
          const list = [...root.querySelectorAll(sel)];
          if (list.length === 1) return list[0];
          const visible = list.filter(isVisible);
          return visible.length === 1 ? visible[0] : null;
        } catch (_) { return null; }
      };
      const gateNodes = conf.selector ? [...document.querySelectorAll(conf.selector)] : [];
      const gate = gateNodes.length > 0 ? gateNodes[0] : null;
      const ready = conf.readySelector ? document.querySelector(conf.readySelector) : null;
      const hidden = gate && ready && gateNodes.every(el => !isVisible(el));
      if (hidden || (!gate && (!conf.readySelector || ready))) {
        const marker = window.__momConfirmationDocument ||= Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-');
        return 'READY:' + marker;
      }
      if (!gate) return 'NO_GATE';
      if (submitted || window.__momConfirmationSubmitted) return 'WAITING';

      const quest = auto.questionnaire;
      if (quest && quest.rowSelector) {
        let rows = [];
        try { rows = [...document.querySelectorAll(quest.rowSelector)].filter(isVisible); } catch (_) { return 'NOT_MATCHED'; }
        if (rows.length > 0) {
          const form = rows[0].closest('form');
          if (!form || !rows.every(r => r.closest('form') === form)) return 'NOT_MATCHED';
          const submitBtn = qOne(form, quest.submitSelector);
          if (!validSubmit(form, submitBtn)) return 'NOT_MATCHED';
          const answers = Array.isArray(quest.answers) ? quest.answers : [];
          const planned = [];
          for (const row of rows) {
            const inputs = [...row.querySelectorAll('input[type="radio"],input[type="checkbox"]')].filter(inp => !inp.disabled && isVisible(inp));
            if (!inputs.length) return 'NOT_MATCHED';
            const candidateTexts = new Set();
            try {
              const range = document.createRange();
              range.setStart(row, 0);
              range.setEndBefore(inputs[0]);
              const beforeFirst = norm(range.toString());
              if (beforeFirst) candidateTexts.add(beforeFirst);
            } catch (_) {}
            row.querySelectorAll('*').forEach(el => {
              if (!el.closest('label') && !el.querySelector('input,select')) {
                const t = norm(el.textContent);
                if (t) candidateTexts.add(t);
              }
            });
            let rowMinusLabels = '';
            row.childNodes.forEach(n => {
              if (n.nodeType === 3) rowMinusLabels += ' ' + n.textContent;
              else if (n.nodeType === 1 && !n.matches('label,select,input,button')) rowMinusLabels += ' ' + n.textContent;
            });
            const stripped = norm(rowMinusLabels);
            if (stripped) candidateTexts.add(stripped);
            const matched = answers.filter(a => {
              const q = norm(a && a.question);
              return q && (candidateTexts.has(q) || norm(row.textContent).startsWith(q));
            });
            if (matched.length !== 1) return 'NOT_MATCHED';
            const targetAns = norm(matched[0].answer);
            const options = inputs.filter(inp => {
              const lbl = inp.closest('label') || (inp.id ? row.querySelector('label[for="' + CSS.escape(inp.id) + '"]') : null);
              const candidates = [];
              if (lbl) candidates.push(norm(lbl.textContent));
              if (inp.nextSibling && inp.nextSibling.textContent) candidates.push(norm(inp.nextSibling.textContent));
              if (!lbl && !(inp.nextSibling && norm(inp.nextSibling.textContent)) && inp.parentElement) {
                candidates.push(norm(inp.parentElement.textContent));
              }
              return candidates.some(text => text === targetAns);
            });
            if (options.length !== 1) return 'NOT_MATCHED';
            planned.push(options[0]);
          }
          planned.forEach(opt => { if (!opt.checked) opt.click(); });
          window.__momConfirmationSubmitted = true;
          submitBtn.click();
          return 'SUBMITTED';
        }
      }

      if (auto.birthDate) {
        const bd = auto.birthDate;
        const setField = (el, val) => {
          if (el.tagName === 'SELECT') {
            const num = String(Number(val));
            const opt = [...el.options].find(o => o.value === val || o.value === num || norm(o.text) === val || norm(o.text) === num);
            if (!opt) return false;
            el.value = opt.value;
          } else {
            el.value = val;
          }
          el.dispatchEvent(new Event('input', {bubbles: true}));
          el.dispatchEvent(new Event('change', {bubbles: true}));
          return true;
        };
        const dateEl = qOne(document, bd.dateSelector);
        const yearEl = qOne(document, bd.yearSelector);
        const monthEl = qOne(document, bd.monthSelector);
        const dayEl = qOne(document, bd.daySelector);
        const btn = qOne(document, auto.clickSelector);
        const fields = dateEl ? [dateEl] : (yearEl && monthEl && dayEl ? [yearEl, monthEl, dayEl] : null);
        if (!fields || !btn) return 'NOT_MATCHED';
        const form = fields[0].closest('form');
        if (!form || !validSubmit(form, btn, !!auto.checkSelector) || !fields.every(f => f.form === form && !f.disabled)) return 'NOT_MATCHED';
        const chk = auto.checkSelector ? qOne(document, auto.checkSelector) : null;
        if (auto.checkSelector && (!chk || chk.form !== form || chk.type !== 'checkbox' || chk.disabled)) return 'NOT_MATCHED';
        const allowedSet = new Set([...fields, ...(chk ? [chk] : []), btn]);
        const unexpected = [...form.elements].some(el =>
          !allowedSet.has(el) && el.matches('input,select,textarea') && el.type !== 'hidden' && el.type !== 'submit' && el.type !== 'button'
        );
        if (unexpected) return 'NOT_MATCHED';
        if (dateEl ? !setField(dateEl, '1999-12-31') : !(setField(yearEl, '1999') && setField(monthEl, '12') && setField(dayEl, '31'))) return 'NOT_MATCHED';
        if (chk && !chk.checked) chk.click();
        if (btn.disabled) return 'NOT_MATCHED';
        window.__momConfirmationSubmitted = true;
        btn.click();
        return 'SUBMITTED';
      }

      if (auto.clickSelector) {
        let btn = qOne(document, auto.clickSelector);
        if (!btn) return 'NOT_MATCHED';
        if (btn.form && !validSubmit(btn.form, btn, !!auto.checkSelector)) return 'NOT_MATCHED';
        if (btn.href && !safeHref(btn.getAttribute ? btn.getAttribute('href') : btn.href)) return 'NOT_MATCHED';
        if (auto.checkSelector) {
          const chk = qOne(document, auto.checkSelector);
          if (!chk || chk.disabled || chk.type !== 'checkbox') return 'NOT_MATCHED';
          if (btn.form && chk.form && chk.form !== btn.form) return 'NOT_MATCHED';
          if (!chk.checked) chk.click();
          btn = qOne(document, auto.clickSelector) || btn;
        }
        if (!btn || btn.disabled || (btn.form && !validSubmit(btn.form, btn))) return 'NOT_MATCHED';
        window.__momConfirmationSubmitted = true;
        btn.click();
        return 'SUBMITTED';
      }
      return 'NOT_MATCHED';
    } catch (_) {
      return 'ERROR';
    }
  };
  Object.defineProperty(window, '__momConfirmation', {
    value: Object.freeze({inspect}), configurable: false, writable: false
  });
})();
"""

    /**
     * 无声明规则站点的通用状态脚本（保留原 MOM 自研年龄门/同意文本兜底）：
     *  - BLOCKED：Cloudflare 防火墙拦截页（1020/1006/1009 等）；
     *  - CHALLENGE：仍处于 CF 挑战文档；
     *  - LOADING：文档未完成；
     *  - SUBMITTED：本 document generation 首次命中年龄/同意按钮并已点击；
     *  - READY：文档稳定可读（document 标记用于 500ms 稳定判定）。
     */
    const val DOCUMENT_STATE_SCRIPT: String = """(() => {
      const html = document.documentElement?.outerHTML || '';
      const plain = html.replace(/<[^>]+>/g, ' ');
      if (/cf-error-details/i.test(html) &&
          (/you have been blocked|why have i been blocked/i.test(plain) ||
           /error(?:\s+code)?[\s:]*10(?:0[69]|20)\b/i.test(plain))) {
        return JSON.stringify({state: 'BLOCKED', url: location.href});
      }
      const blocked = /(?:window\.)?_cf_chl_opt\s*=|\bid\s*=\s*["'](?:challenge-form|cf-challenge-running)["']/i.test(html) ||
        /^(?:Just a moment|Attention Required)\b/i.test(document.title || '') ||
        html.includes('/cdn-cgi/challenge-platform') || html.includes('cf-browser-verification');
      if (blocked) return JSON.stringify({state: 'CHALLENGE', url: location.href});
      if (document.readyState !== 'complete' || !html) return JSON.stringify({state: 'LOADING', url: location.href});
      const root = document.documentElement;
      if (!root.__momConfirmChecked) {
        root.__momConfirmChecked = true;
        const patterns = [/我已满|我已年满|已满18|已成年|我同意|同意并继续|确认进入|进入网站|继续访问/i,
          /^\s*(?:i\s*am\s*(?:18|over)|i\s*agree|agree|enter|accept|confirm|continue)\s*$/i];
        const nodes = [...document.querySelectorAll('button, a, [role="button"], input[type="submit"], input[type="button"]')];
        for (const node of nodes) {
          const text = (node.innerText || node.value || node.getAttribute('aria-label') || '').trim();
          if (!text || text.length > 40) continue;
          if (!patterns.some(p => p.test(text))) continue;
          const r = node.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) continue;
          const style = getComputedStyle(node);
          if (style.visibility === 'hidden' || style.display === 'none' || Number(style.opacity) === 0) continue;
          try { node.click(); } catch (_) {}
          return JSON.stringify({state: 'SUBMITTED', url: location.href});
        }
      }
      if (!root.__momGateReadyDocument) {
        root.__momGateReadyDocument = (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random());
      }
      return JSON.stringify({state: 'READY', url: location.href, document: root.__momGateReadyDocument});
    })()"""

    /**
     * 生成带站点规则的状态探测脚本：先判断 BLOCKED/CHALLENGE/LOADING，
     * 再调用 __momConfirmation.inspect(规则, 目标地址, 本代次是否已提交)。
     * [submitted] 为 true 时只探测状态，不自动点击（手动验证页使用）。
     */
    fun confirmationStateScript(
        rule: GateSiteRule,
        targetUrl: String,
        submitted: Boolean,
    ): String {
        val confirmation = rule.confirmation ?: return DOCUMENT_STATE_SCRIPT
        val ruleJson = GateRuleRegistry.confirmationJson(confirmation)
        val targetJson = GateRuleRegistry.jsString(targetUrl)
        val submittedJs = if (submitted) "true" else "false"
        return """(() => {
          const html = document.documentElement?.outerHTML || '';
          const plain = html.replace(/<[^>]+>/g, ' ');
          if (/cf-error-details/i.test(html) &&
              (/you have been blocked|why have i been blocked/i.test(plain) ||
               /error(?:\s+code)?[\s:]*10(?:0[69]|20)\b/i.test(plain))) {
            return JSON.stringify({state: 'BLOCKED', url: location.href});
          }
          const blocked = /(?:window\.)?_cf_chl_opt\s*=|\bid\s*=\s*["'](?:challenge-form|cf-challenge-running)["']/i.test(html) ||
            /^(?:Just a moment|Attention Required)\b/i.test(document.title || '') ||
            html.includes('/cdn-cgi/challenge-platform') || html.includes('cf-browser-verification');
          if (blocked) return JSON.stringify({state: 'CHALLENGE', url: location.href});
          if (document.readyState !== 'complete' || !html) return JSON.stringify({state: 'LOADING', url: location.href});
          const root = document.documentElement;
          const marker = root.__momGateDocument ||
            (root.__momGateDocument = (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random()));
          let result = 'ERROR';
          try {
            result = window.__momConfirmation
              ? window.__momConfirmation.inspect($ruleJson, $targetJson, $submittedJs)
              : 'ERROR';
          } catch (_) { result = 'ERROR'; }
          return JSON.stringify({state: result, url: location.href, document: marker});
        })()"""
    }
}