// Brother name sizing. Copied from the print window's inline script.
// The on-screen preview uses a different function and must stay separate.

export function fitDkLabelName(nameEl) {
  if (!nameEl || !nameEl.parentElement) return;
  var box = nameEl.parentElement;
  var w = box.clientWidth, h = box.clientHeight;
  if (w < 8 || h < 8) return;
  nameEl.style.margin = "0";
  nameEl.style.padding = "0";
  nameEl.style.fontWeight = "700";
  nameEl.style.lineHeight = "1.12";
  nameEl.style.overflow = "hidden";
  nameEl.style.display = "block";
  nameEl.style.wordBreak = "break-word";
  var minPx = 13, maxPx = Math.min(28, Math.floor(h / 1.12));
  function fits(px, lines) {
    nameEl.style.fontSize = px + "px";
    nameEl.style.whiteSpace = lines === 1 ? "nowrap" : "normal";
    var lh = px * 1.12;
    if (nameEl.scrollWidth > w + 1) return false;
    if (nameEl.scrollHeight > h + 1) return false;
    if (nameEl.scrollHeight > lh * lines + 2) return false;
    return true;
  }
  function bestFor(lines) {
    var lo = minPx, hi = maxPx, best = minPx, i, mid;
    for (i = 0; i < 18; i++) {
      mid = (lo + hi) / 2;
      if (fits(mid, lines)) { best = mid; lo = mid; }
      else hi = mid;
    }
    return best;
  }
  var one = bestFor(1), two = bestFor(2);
  if (one >= two && one >= 16) {
    nameEl.style.whiteSpace = "nowrap";
    nameEl.style.fontSize = one + "px";
  } else {
    nameEl.style.whiteSpace = "normal";
    nameEl.style.fontSize = two + "px";
  }
}

export function sizeLabelNames(root) {
  const scope = root || document;
  const nodes = scope.querySelectorAll(".dk-name");
  for (let i = 0; i < nodes.length; i++) fitDkLabelName(nodes[i]);
}

export function waitForLabelImages(root) {
  const imgs = Array.from((root && root.querySelectorAll && root.querySelectorAll("img")) || []);
  return new Promise(resolve => {
    let settled = false;
    const finish = (extra) => {
      if (settled) return;
      settled = true;
      if (extra) setTimeout(resolve, extra);
      else resolve();
    };
    const cap = setTimeout(() => finish(0), 2500);
    const done = () => {
      clearTimeout(cap);
      finish(150);
    };
    if (!imgs.length) {
      clearTimeout(cap);
      setTimeout(resolve, 150);
      return;
    }
    let left = imgs.length;
    const one = () => {
      left -= 1;
      if (left <= 0) done();
    };
    imgs.forEach(img => {
      if (img.complete) one();
      else {
        img.addEventListener("load", one);
        img.addEventListener("error", one);
      }
    });
  });
}

export async function prepareLabelSheet(root) {
  await waitForLabelImages(root);
  sizeLabelNames(root);
}
