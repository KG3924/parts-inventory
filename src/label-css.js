// Label CSS stays the main strings. Only the page rule and the body rules move.

function dropHeightOverflow(decls) {
  return String(decls || "")
    .split(";")
    .map(part => part.trim())
    .filter(part => part && !/^height\s*:/i.test(part) && !/^overflow\s*:/i.test(part))
    .join("; ");
}

export function splitLabelCss(source) {
  const raw = String(source || "");
  const pageMatch = raw.match(/@page\s*\{[^}]*\}/);
  const pageText = pageMatch ? pageMatch[0] : "";
  let rest = pageMatch ? raw.replace(pageMatch[0], "") : raw;
  const kept = [];
  rest = rest.replace(/html\s*,\s*body\s*\{([^}]*)\}/, (_, decls) => {
    kept.push(dropHeightOverflow(decls));
    return "";
  });
  rest = rest.replace(/(^|[^.\w-])body\s*\{([^}]*)\}/, (full, pre, decls) => {
    kept.push(String(decls || "").trim());
    return pre || "";
  });
  const parts = kept.map(part => String(part || "").trim()).filter(Boolean);
  const wrapperCss = parts.length ? ".doc-wrap { " + parts.join(" ") + " }" : "";
  return {
    pageText,
    pageCss: pageText ? "@media print { " + pageText + " }" : "",
    shadowCss: rest,
    wrapperCss
  };
}

export function labelScreenCss(mode) {
  if (mode === "brother") {
    return "@media screen { .doc-wrap { width: 3.5in; max-width: none; } }";
  }
  return "@media screen { .doc-wrap { width: 7.7in; max-width: none; } }";
}
