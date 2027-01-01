// One clear button and one set of attributes for every search box.

const NAMES = {
  "find-q": "find-lookup",
  "search": "inventory-lookup",
  "price-hist-q": "price-history-lookup",
  "label-search": "label-lookup",
  "search-q": "archive-lookup",
  "cust-search": "customer-lookup",
  "person-search": "person-lookup",
  "po-search": "po-part-lookup",
  "po-picker-q": "po-link-lookup",
  "quote-part-search": "quote-part-lookup",
  "quotes-search": "quote-list-lookup",
  "shelf-add-search": "shelf-add-lookup",
  "shelf-find": "shelf-find-lookup"
};

const SUGGEST = {
  "po-search": "po-matches",
  "quote-part-search": "quote-part-matches",
  "cust-search": "cust-results"
};

export function searchAttrsFor(id) {
  return {
    type: "search",
    autocomplete: "off",
    autocorrect: "off",
    autocapitalize: "off",
    spellcheck: "false",
    enterkeyhint: "search",
    name: NAMES[id] || ""
  };
}

function applyAttrs(input) {
  input.setAttribute("autocomplete", "off");
  input.setAttribute("autocorrect", "off");
  input.setAttribute("autocapitalize", "off");
  input.setAttribute("spellcheck", "false");
  input.setAttribute("enterkeyhint", "search");
  const name = NAMES[input.id];
  if (name) input.setAttribute("name", name);
}

function listFor(input) {
  const id = SUGGEST[input.id];
  return id ? document.getElementById(id) : null;
}

function closeSuggest(input) {
  input.dataset.suggestClosed = "1";
  const list = listFor(input);
  if (list) list.innerHTML = "";
}

function ensureClear(input) {
  if (input.dataset.clearReady === "1") return;
  input.dataset.clearReady = "1";
  applyAttrs(input);
  const parent = input.parentNode;
  if (!parent) return;
  let wrap = input.closest(".pw-field.has-clear");
  if (!wrap) {
    wrap = document.createElement("div");
    wrap.className = "pw-field has-clear";
    parent.insertBefore(wrap, input);
    wrap.appendChild(input);
  } else if (!wrap.classList.contains("has-clear")) {
    wrap.classList.add("has-clear");
  }
  let btn = wrap.querySelector(".search-clear");
  if (!btn) {
    btn = document.createElement("button");
    btn.type = "button";
    btn.className = "pw-toggle search-clear";
    btn.setAttribute("aria-label", "Clear search");
    btn.textContent = "×";
    wrap.appendChild(btn);
  }
  const sync = () => { btn.hidden = !String(input.value || ""); };
  sync();
  input.addEventListener("input", () => {
    delete input.dataset.suggestClosed;
    sync();
  }, true);
  btn.addEventListener("click", () => {
    input.value = "";
    delete input.dataset.suggestClosed;
    input.focus();
    sync();
    input.dispatchEvent(new Event("input", { bubbles: true }));
  });
  if (SUGGEST[input.id]) {
    input.addEventListener("focus", () => {
      if (input.dataset.suggestClosed === "1" && String(input.value || "").trim().length >= 2) {
        delete input.dataset.suggestClosed;
        input.dispatchEvent(new Event("input", { bubbles: true }));
      }
    });
  }
}

function scan(root) {
  const scope = root && root.querySelectorAll ? root : document;
  if (scope.matches && scope.matches('input[type="search"]')) ensureClear(scope);
  scope.querySelectorAll('input[type="search"]').forEach(ensureClear);
}

let listening = false;

function onPointerDown(e) {
  Object.keys(SUGGEST).forEach(id => {
    const input = document.getElementById(id);
    if (!input) return;
    const wrap = input.closest(".pw-field") || input;
    const list = listFor(input);
    if (wrap.contains(e.target)) return;
    if (list && list.contains(e.target)) return;
    closeSuggest(input);
  });
}

function onKey(e) {
  if (e.key !== "Escape") return;
  if (document.getElementById("print-sheet")) return;
  const active = document.activeElement;
  if (!active || !active.matches || !active.matches('input[type="search"]')) return;
  if (SUGGEST[active.id]) {
    closeSuggest(active);
    return;
  }
  if (!active.value) return;
  active.value = "";
  delete active.dataset.suggestClosed;
  active.dispatchEvent(new Event("input", { bubbles: true }));
}

export function installSearchBoxes(root) {
  scan(root || document);
  if (listening || typeof document === "undefined") return;
  listening = true;
  document.addEventListener("pointerdown", onPointerDown);
  document.addEventListener("keydown", onKey);
  const obs = new MutationObserver(records => {
    records.forEach(record => {
      record.addedNodes.forEach(node => {
        if (node && node.querySelectorAll) scan(node);
      });
    });
  });
  if (document.body) obs.observe(document.body, { childList: true, subtree: true });
}

export function suggestIsClosed(input) {
  return !!(input && input.dataset && input.dataset.suggestClosed === "1");
}
