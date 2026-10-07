// Small DOM helpers: element builder, file save, debounce, toast.

export function h(tag, attrs, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k === 'dataset') Object.assign(el.dataset, v);
    else if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2).toLowerCase(), v);
    else if (k === 'value') el.value = v;
    else if (k === 'checked') el.checked = Boolean(v);
    else if (k === 'text') el.textContent = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat(Infinity)) {
    if (c === null || c === undefined || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}

/** True when the page runs inside the claude.ai artifact viewer rather than from a local file. */
export const hosted = typeof window !== 'undefined' && Boolean(window.claude?.use);
let downloadsCap;

/**
 * Save text as a file. ICEGATE files must keep ASCII 29 and CRLF exactly, so no conversion
 * (the text is plain ASCII, so the bytes are the same however it is encoded).
 * Opened from disk this is an ordinary browser download. Inside the claude.ai viewer the
 * viewer confirms each save, and only some extensions are allowed there: other files get
 * ".txt" added. Resolves { saved, filename, code }.
 */
/** `text` may also be a Blob (e.g. a PDF). */
export async function saveFile(name, text, type = 'text/plain') {
  if (hosted) {
    downloadsCap ||= window.claude.use('downloads').catch(() => null);
    const dl = await downloadsCap;
    if (dl) {
      const filename = /\.(json|html|txt|csv|md|pdf)$/i.test(name) ? name : `${name}.txt`;
      try {
        await dl.save({ filename, data: text });
        return { saved: true, filename };
      } catch (e) {
        return { saved: false, filename, code: e?.code || 'unavailable' };
      }
    }
  }
  const blob = text instanceof Blob ? text : new Blob([text], { type: `${type};charset=utf-8` });
  const url = URL.createObjectURL(blob);
  const a = h('a', { href: url, download: name });
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  return { saved: true, filename: name };
}

export function debounce(fn, ms) {
  let t;
  return (...args) => { clearTimeout(t); t = setTimeout(() => fn(...args), ms); };
}

let toastTimer;
export function toast(message) {
  document.querySelector('.toast')?.remove();
  const el = h('div', { class: 'toast', role: 'status' }, message);
  document.body.append(el);
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.remove(), 2600);
}

export const store = {
  get(key) { try { return localStorage.getItem(key); } catch { return null; } },
  set(key, value) { try { localStorage.setItem(key, value); return true; } catch { return false; } },
};
