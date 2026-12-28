// Read-only notes for Reports → About these numbers.
// The formulas here match the shop screens. This file does not change any math.

export const ABOUT_SECTIONS = [
  {
    id: "home",
    title: "Home",
    items: [
      {
        where: "Home · Parts",
        formula: "Count of parts that are still active.",
        math: "Parts = number of active parts",
        inputs: "Each part’s active or inactive mark.",
        purpose: "Shows how many parts are on the working list. Inactive parts are left out of this count and shown beside it when any exist."
      },
      {
        where: "Home · Units",
        formula: "Add new quantity and used quantity for every part, including inactive parts.",
        math: "Units = new qty + used qty, for every part",
        inputs: "New quantity and used quantity on each part.",
        purpose: "Shows how many pieces are on hand in the shop."
      },
      {
        where: "Home · Low",
        formula: "Count of active parts whose reorder level is above 0, and whose new quantity is above 0 and at or below that reorder level.",
        math: "Low when reorder > 0 and 0 < new qty ≤ reorder",
        inputs: "New quantity, reorder level, and whether the part is active.",
        purpose: "Flags parts that need reordering. A part at 0 is out of stock, not Low. A reorder level of 0 never counts as Low."
      },
      {
        where: "Home · Open Orders",
        formula: "Count of active parts marked as on order.",
        math: "Open Orders = active parts with an open order",
        inputs: "Open-order mark and whether the part is active.",
        purpose: "Shows how many active parts are waiting on a supplier."
      },
      {
        where: "Home · Inventory at Cost",
        formula: "For every part that is not excluded from valuation, add new quantity times buy price. Used quantity is not included. Inactive parts with stock still count. A missing buy price counts as $0.",
        math: "Cost = sum of (new qty × buy price), skipping excluded parts",
        inputs: "New quantity, buy price, and the exclude-from-valuation mark.",
        purpose: "The shop’s inventory asset value at cost."
      },
      {
        where: "Home · At Sell Price",
        formula: "For every part that is not excluded from valuation, add new quantity times sell price. Used quantity is not included.",
        math: "Sell value = sum of (new qty × sell price), skipping excluded parts",
        inputs: "New quantity, sell price, and the exclude-from-valuation mark.",
        purpose: "What the valued new stock would bring at the saved sell price."
      },
      {
        where: "Home · Potential Margin",
        formula: "At Sell Price minus Inventory at Cost.",
        math: "Margin = sell value − cost",
        inputs: "The two Home value totals above.",
        purpose: "The gap between cost and sell for valued new stock."
      },
      {
        where: "Home · Needs Delivery Date",
        formula: "Count of parts that are on order and have no estimated delivery date. Inactive parts are included in this count.",
        math: "Needs date = parts on order with a blank delivery date",
        inputs: "Open-order mark and estimated delivery date.",
        purpose: "Finds orders that still need a delivery date."
      },
      {
        where: "Home · excluded and inactive notes",
        formula: "Count parts marked exclude-from-valuation. Separately, count inactive parts that still have new or used quantity.",
        math: "Excluded = parts marked excluded. Inactive with stock = inactive parts with new qty + used qty > 0",
        inputs: "Exclude mark, inactive mark, new quantity, used quantity.",
        purpose: "Explains why the Home cost total may leave some parts out, and that inactive stock is still in the cost total."
      }
    ]
  },
  {
    id: "inventory",
    title: "Inventory list",
    items: [
      {
        where: "Inventory · Qty",
        formula: "Show the new quantity. If used quantity is above 0, also show that used count.",
        math: "On hand for status = new qty + used qty",
        inputs: "New quantity and used quantity.",
        purpose: "The row quantity. Out of stock uses new plus used. Low uses new quantity only."
      },
      {
        where: "Inventory · Value",
        formula: "If the part is excluded from valuation, the row says Not valued. Otherwise Value = new quantity × buy price. A missing buy price shows a dash.",
        math: "Value = new qty × buy price, unless the part is excluded",
        inputs: "New quantity, buy price, exclude-from-valuation mark.",
        purpose: "The cost of that part’s new stock. Used stock is not in this value."
      },
      {
        where: "Inventory · Low and out of stock",
        formula: "Out of stock when new plus used is 0 or less. Low when the Home Low rule is true.",
        math: "Out when new qty + used qty ≤ 0. Low when reorder > 0 and 0 < new qty ≤ reorder",
        inputs: "New quantity, used quantity, reorder level.",
        purpose: "The status on the part row and the Low / out filters."
      }
    ]
  },
  {
    id: "pricing",
    title: "Add / Edit part and pricing",
    items: [
      {
        where: "Add / Edit · Sell price from list",
        formula: "Sell dollars = list price times the sell factor, then rounded up to the next $5. A result that is already a multiple of $5 stays the same. Wynn list is pounds, FFS list is euros, Alu Design list is kroner. The factor turns that list into US dollars.",
        math: "Sell = round up to next $5 of (list × factor)",
        inputs: "List price, sell factor, and the part’s source.",
        purpose: "Fills Sell $ when a list price and factor are entered. Default Wynn factor is 2.585. Dollar parts use factor 1 unless another factor is typed."
      },
      {
        where: "Add / Edit · Buy price from list",
        formula: "Buy dollars = list price times the exchange rate, rounded to cents. Wynn and Alu Design then take 30% off (times 0.70). FFS has no discount. This runs for Wynn, FFS, and Alu Design when a rate is saved.",
        math: "Wynn and Alu: Buy = round to cents of (list × exchange rate × 0.70). FFS: Buy = round to cents of (list × exchange rate)",
        inputs: "List price, exchange rate for that source, and the 30% discount for Wynn and Alu only.",
        purpose: "Fills Buy $ from the foreign list price. The sell factor is not used for buy."
      },
      {
        where: "Add / Edit · saved prices",
        formula: "A typed buy or sell price is rounded to the nearest cent. A blank price stays blank. A negative price is refused.",
        math: "Saved price = nearest cent",
        inputs: "The typed buy or sell amount.",
        purpose: "Keeps stored prices in dollars and cents."
      },
      {
        where: "Shelves · Sell price from list",
        formula: "Same sell rule as Add / Edit: list times the part’s saved factor, or the source default factor, then up to the next $5.",
        math: "Sell = round up to next $5 of (list × factor)",
        inputs: "List price typed on the shelf card, and the part’s sell factor.",
        purpose: "Updates Sell on the shelf card when List changes."
      }
    ]
  },
  {
    id: "more",
    title: "More",
    items: [
      {
        where: "More · Apply sell factors",
        formula: "For each active Wynn or FFS part with a list price, Sell = list × the global factor, rounded up to the next $5. Buy is not changed. Inactive parts are skipped.",
        math: "Sell = round up to next $5 of (list × global factor)",
        inputs: "List price, Wynn factor, FFS factor, source, active mark.",
        purpose: "Updates sell prices after the shop changes a global factor."
      },
      {
        where: "More · Apply buy $",
        formula: "For each active Wynn, FFS, or Alu Design part with a list price, Buy = list × that currency’s exchange rate, rounded to cents. Wynn and Alu Design then take 30% off (times 0.70). FFS has no discount. Inactive parts are skipped.",
        math: "Wynn and Alu: Buy = round to cents of (list × exchange rate × 0.70). FFS: Buy = round to cents of (list × exchange rate)",
        inputs: "List price, GBP / EUR / NOK exchange rate, source, active mark.",
        purpose: "Updates buy prices after exchange rates change."
      },
      {
        where: "More · Costing method",
        formula: "FIFO uses the oldest remaining new-stock cost first. LIFO uses the newest remaining new-stock cost first. Used stock is stored at $0 and is never valued.",
        math: "Ending value = sum of (remaining new qty in each cost layer × that layer’s unit cost)",
        inputs: "Costing method, new-stock cost layers, used quantity.",
        purpose: "Chooses which cost is left on the shelf after stock goes out. The Ending inventory report uses this method."
      }
    ]
  },
  {
    id: "shelves",
    title: "Shelves",
    items: [
      {
        where: "Shelves · shelf and area counts",
        formula: "The main number is how many active parts are on that shelf or area. If inactive parts are also there, the label adds that inactive count.",
        math: "Shown count = active parts, plus “+ N inactive” when N > 0",
        inputs: "Area, shelf, and active or inactive mark.",
        purpose: "The number on each shelf button."
      },
      {
        where: "Shelves · Print count sheet item count",
        formula: "Count of active parts on that area and shelf.",
        math: "Item count = active parts on the shelf",
        inputs: "Area, shelf, active mark.",
        purpose: "The item count printed on the paper count sheet. Inactive parts are left off the sheet."
      }
    ]
  },
  {
    id: "stock",
    title: "Scan and stock changes",
    items: [
      {
        where: "Scan · Commit, and Inventory + / −",
        formula: "Add raises the chosen new or used count by the typed quantity. Remove lowers it by the typed quantity and is refused if that would go below zero. Set replaces the count with the typed quantity, including 0.",
        math: "Add: qty = qty + amount. Remove: qty = qty − amount. Set: qty = amount",
        inputs: "Current new or used quantity, the action, and the typed amount.",
        purpose: "The only stock changes from Scan and the Inventory plus and minus buttons. Home plus and minus change new quantity only."
      }
    ]
  },
  {
    id: "quote",
    title: "Quote",
    items: [
      {
        where: "Quote · line amount and quoted total",
        formula: "Each line amount = quantity × unit price, with the price in cents. The quoted total is the sum of the line amounts.",
        math: "Line = qty × unit price. Quoted total = sum of line amounts",
        inputs: "Line quantity and unit price.",
        purpose: "The Line column, the cart total, and the printed quote total."
      },
      {
        where: "Quote · wants / shelf",
        formula: "If a stock line asks for more than the live new quantity, the line shows wants and the shelf count. This is a warning only.",
        math: "Warn when line qty > new qty on the shelf",
        inputs: "Line quantity and the part’s current new quantity.",
        purpose: "Warns that the shelf is short. Save and print still work."
      },
      {
        where: "Quote · Valid Until",
        formula: "A new In-Mar Systems quote starts Valid Until at the quote date plus 30 days. In-Mar Solutions, and a quote with no company yet, start at the quote date plus 90 days. The day count beside Valid Until is the whole days from the quote date to Valid Until.",
        math: "Systems: Valid Until = date + 30 days. Solutions: date + 90 days. Days = Valid Until − quote date",
        inputs: "Quote date, company, and Valid Until.",
        purpose: "The default offer window, and the day count on the quote. Saving asks first if Valid Until is more than 180 days after the quote date."
      },
      {
        where: "Printed quote · card fee note",
        formula: "The printed quote notes a 3.5% fee if the customer later pays by card. The quoted total itself does not add that fee.",
        math: "Card fee note = 3.5%. Quoted total stays the merchandise total",
        inputs: "The quoted merchandise total.",
        purpose: "Tells the customer about a later card fee without changing the quote total."
      }
    ]
  },
  {
    id: "invoice",
    title: "Invoice",
    items: [
      {
        where: "Invoice · merchandise",
        formula: "Same as the quote: each line is quantity times unit price, and merchandise is the sum of those lines.",
        math: "Merchandise = sum of (qty × unit price)",
        inputs: "Invoice line quantity and unit price.",
        purpose: "The goods amount before fees."
      },
      {
        where: "Invoice · amount due",
        formula: "Goods = merchandise + shipping + duty + tariffs. If the card box is checked, the card fee is 3.5% of goods, rounded to cents. Amount due = goods + card fee.",
        math: "Due = merchandise + shipping + duty + tariffs + card fee. Card fee = 3.5% of that goods total when the card box is checked",
        inputs: "Merchandise, shipping, duty, tariffs, and the card checkbox.",
        purpose: "The preview on the invoice box and the printed amount due."
      },
      {
        where: "Invoice · due date",
        formula: "Until someone types a due date, Due date stays the same as the quote’s Valid Until.",
        math: "Due date = Valid Until, until edited",
        inputs: "Quote Valid Until.",
        purpose: "The starting payment date on a new invoice."
      }
    ]
  },
  {
    id: "po",
    title: "Purchase orders",
    items: [
      {
        where: "PO · line amount and PO total",
        formula: "A priced line amount = quantity × unit price, in cents. The PO total adds only the lines that have a price. A line with no price is left out of the total.",
        math: "Line = qty × unit price. PO total = sum of priced lines",
        inputs: "Line quantity and unit price.",
        purpose: "The amounts on the PO screen and the printed PO."
      }
    ]
  },
  {
    id: "find",
    title: "Find",
    items: [
      {
        where: "Find · line amount",
        formula: "On a found quote or invoice, line amount = quantity × unit price.",
        math: "Line = qty × unit price",
        inputs: "Saved line quantity and unit price.",
        purpose: "The amount shown on the Find detail."
      },
      {
        where: "Find · Last 7 days",
        formula: "From = Chicago today minus 6 days. To = Chicago today. Both ends are included.",
        math: "Last 7 days = today and the 6 days before it",
        inputs: "Today’s date in US Central.",
        purpose: "The date window for the Last 7 days button."
      }
    ]
  },
  {
    id: "reports",
    title: "Reports",
    items: [
      {
        where: "Reports · Inventory Valuation",
        formula: "Same totals as Home: Inventory at Cost, At Sell Price, Potential Margin, and Units on Hand.",
        math: "Cost = sum of (new qty × buy). Sell value = sum of (new qty × sell). Margin = sell value − cost. Units = new qty + used qty",
        inputs: "New quantity, used quantity, buy price, sell price, exclude-from-valuation mark.",
        purpose: "The four summary cards after Generate."
      },
      {
        where: "Reports · Total inventory valuation · line value",
        formula: "Line value = new quantity × buy price, or $0 if the part is excluded from valuation. Used quantity is not valued. Inactive parts with stock stay in the list and the total.",
        math: "Line value = new qty × buy price, or $0 if excluded",
        inputs: "New quantity, buy price, exclude mark, active or inactive mark.",
        purpose: "Each part’s cost on the valuation report."
      },
      {
        where: "Reports · Total inventory valuation · page total",
        formula: "Add the line values of the parts that match the filters. The shop Inventory at Cost total still uses every non-excluded part.",
        math: "Page total = sum of line values for the parts shown",
        inputs: "Line values and the status, source, area, and shelf filters.",
        purpose: "The total under the valuation list. Hiding the Line value column does not hide this total."
      },
      {
        where: "Reports · Total inventory valuation · asterisk",
        formula: "A star is added only when the part is marked exclude-from-valuation. Missing price or zero stock does not add a star.",
        math: "Star only if excluded from valuation",
        inputs: "Exclude-from-valuation mark.",
        purpose: "Marks consignment or other parts left out of inventory value. The star is the mark; color is not used for it."
      },
      {
        where: "Reports · Has stock, missing price",
        formula: "Keep parts whose new plus used quantity is above 0 and whose buy price is missing or not above 0. The note also says whether list price is missing.",
        math: "Show when (new qty + used qty) > 0 and buy price is missing or ≤ 0",
        inputs: "New quantity, used quantity, buy price, list price.",
        purpose: "The supplier list of parts that have stock and no buy price."
      },
      {
        where: "Reports · Ending inventory",
        formula: "For each part that is not excluded, add remaining new-stock layers times each layer’s unit cost. Used layers are left out. FIFO or LIFO decides which layers remain after stock goes out. If a part’s new quantity is higher than its remaining layers, an opening layer is added at the current buy price before the report is built.",
        math: "Part value = sum of (remaining new layer qty × layer unit cost)",
        inputs: "Costing method, remaining new-stock layers, buy price, exclude mark.",
        purpose: "Ending inventory at FIFO or LIFO cost. The report total is the sum of those part values."
      },
      {
        where: "Reports · Items Needing Attention",
        formula: "The default list is parts that are low, or on order with no delivery date. Other chips list out of stock (new + used ≤ 0), needs a date, low stock, or any open order. Inactive parts stay off unless Show inactive is checked.",
        math: "Default = low stock, or on order with no delivery date",
        inputs: "New quantity, used quantity, reorder level, open order, delivery date, inactive mark.",
        purpose: "The attention list after Generate."
      }
    ]
  },
  {
    id: "inactive",
    title: "Inactive parts",
    items: [
      {
        where: "Inactive parts · on hand",
        formula: "On hand = new quantity + used quantity.",
        math: "On hand = new qty + used qty",
        inputs: "New quantity and used quantity.",
        purpose: "The on-hand number on Inactive review and the inactive parts list."
      },
      {
        where: "Inactive review · lookback",
        formula: "Lookback start = today minus 6, 12, or 24 months. Activity on or after that day counts as inside the lookback.",
        math: "Lookback start = today − chosen months",
        inputs: "Today’s date and the 6 / 12 / 24 month choice.",
        purpose: "Decides whether a part had quote, invoice, or PO activity recently."
      },
      {
        where: "Inactive rules that change other numbers",
        formula: "Inactive parts drop out of Home Parts, Low, and Open Orders, shelf counts, labels, and the default Inventory list. They stay in Home Units, Inventory at Cost, At Sell Price, and Total inventory valuation when they still have stock.",
        math: "Working counts skip inactive parts. Value totals keep inactive parts with stock",
        inputs: "Active or inactive mark, and the quantities and prices above.",
        purpose: "Keeps retired parts off daily lists without dropping their remaining stock from inventory value."
      }
    ]
  },
  {
    id: "labels",
    title: "Labels",
    items: [
      {
        where: "Labels · selected count",
        formula: "Count of ticked parts in the label list.",
        math: "Selected = number of ticked parts",
        inputs: "The tick boxes.",
        purpose: "Shows how many labels will print."
      },
      {
        where: "Labels · letter pages",
        formula: "Letter paper prints 8 labels per page. Page count = selected labels divided by 8, rounded up.",
        math: "Pages = round up of (selected labels ÷ 8)",
        inputs: "Number of selected labels.",
        purpose: "The page count on the letter print sheet. Brother labels print one per page."
      }
    ]
  }
];

function escapeHtml(value) {
  return String(value == null ? "" : value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

export function aboutNumbersHtml() {
  const groups = ABOUT_SECTIONS.map(section => {
    const items = section.items.map(item => `
      <article class="about-item">
        <h3>${escapeHtml(item.where)}</h3>
        <dl>
          <div><dt>Where</dt><dd>${escapeHtml(item.where)}</dd></div>
          <div><dt>Formula</dt><dd>${escapeHtml(item.formula)}</dd></div>
          <div><dt>Math</dt><dd class="about-math">${escapeHtml(item.math)}</dd></div>
          <div><dt>Inputs</dt><dd>${escapeHtml(item.inputs)}</dd></div>
          <div><dt>Used for</dt><dd>${escapeHtml(item.purpose)}</dd></div>
        </dl>
      </article>`).join("");
    return `<section class="about-group" aria-labelledby="about-${escapeHtml(section.id)}">
      <h2 id="about-${escapeHtml(section.id)}">${escapeHtml(section.title)}</h2>
      ${items}
    </section>`;
  }).join("");
  return `<p class="hint">Each number below is listed with where it shows, the formula, the inputs, and what the shop uses it for. These notes do not change any calculation.</p>${groups}`;
}

export function renderAboutNumbers() {
  const root = document.getElementById("about-numbers-root");
  if (!root) return;
  root.innerHTML = aboutNumbersHtml();
}

export function installAboutNumbers() {
  window.renderAboutNumbers = renderAboutNumbers;
}
