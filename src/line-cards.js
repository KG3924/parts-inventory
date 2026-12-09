// Find detail lines. A table at wide widths, stacked cards on a phone screen.
// Print stays a table because the card rules are screen-only.

function text(escape, value) {
  const fn = typeof escape === "function" ? escape : (s => String(s == null ? "" : s));
  return fn(value == null ? "" : value);
}

export function lineCardsHtml(lines, escape) {
  const rows = (Array.isArray(lines) ? lines : []).map(line => {
    const src = line || {};
    const part = text(escape, src.part);
    const name = text(escape, src.name);
    const qty = text(escape, src.qtyText);
    const unit = text(escape, src.unitText);
    const amount = text(escape, src.amountText);
    return `<tr>
      <td class="lc-pn"><span class="lc-pn-text">${part}</span></td>
      <td class="lc-name">${name}</td>
      <td class="lc-qty">${qty}</td>
      <td class="lc-unit">${unit}</td>
      <td class="lc-amt">${amount}</td>
      <td class="lc-math"><span class="lc-bit">${qty}</span> <span class="lc-bit">×</span> <span class="lc-bit">${unit}</span> <span class="lc-bit">=</span> <span class="lc-bit">${amount}</span></td>
    </tr>`;
  }).join("");
  return `<table class="line-cards">
    <thead><tr><th>Part #</th><th>Description</th><th>Qty</th><th>Unit</th><th>Amount</th></tr></thead>
    <tbody>${rows}</tbody>
  </table>`;
}
