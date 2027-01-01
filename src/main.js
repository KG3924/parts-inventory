import "./phone.css";
import { installQuote } from "./quote.js";
import { installCustomers } from "./customers.js";
import { installPo } from "./po.js";
import { installSearchBoxes } from "./search-clear.js";
import {
  installShelves,
  pricingProfile,
  ceilTo5,
  sellFromListFactor,
  cardSellFactor,
  factorNotSet,
  factorNotSetNote,
  parseSellFactor,
  partNumberKey,
  findPartNumberClash,
  escapeLikeExact,
  areaList,
  canonicalArea,
  canonicalShelfInArea,
  groupByAreaThenShelf,
  labelShelfFilterValue,
  parseLabelShelfFilter,
  placeText,
  oldExportPlace,
  missingAreaColumn,
  areaText,
  areaKey,
  partsOnAreaShelf,
  historyAreaValue,
  areaFromHistory,
  SEED_AREAS,
  shelfCardDirty,
  shelfSavedLine,
  shelfUpdatedToday,
  shelfUpdatedMark
} from "./shelves.js";
import { buyFromListFx } from "./buy-price.js";
import { installInactive } from "./inactive.js";
import { splitLabelCss } from "./label-css.js";
import { prepareLabelSheet, fitPreviewLabels } from "./label-fit.js";
import { installPrintSheetCss } from "./print-sheet.js";
import { installVersionStamp } from "./version-stamp.js";
import { installValuationReport } from "./valuation-report.js";
import { installAboutNumbers } from "./about-numbers.js";
import { installWebsite } from "./website.js";
import "./website.css";
import { installWebRequests } from "./web-requests.js";
import { installBins } from "./bins.js";
import "./web-requests.css";
import "./vessels.css";
import "./followup.css";
import "./person-search.css";

installPrintSheetCss();
window.splitLabelCss = splitLabelCss;
window.prepareLabelSheet = prepareLabelSheet;
window.fitPreviewLabels = fitPreviewLabels;
installQuote();
installCustomers();
installPo();
installSearchBoxes(document);
window.ShelfKit = {
  buyFromListFx,
  pricingProfile,
  ceilTo5,
  sellFromListFactor,
  cardSellFactor,
  factorNotSet,
  factorNotSetNote,
  parseSellFactor,
  partNumberKey,
  findPartNumberClash,
  escapeLikeExact,
  areaList,
  canonicalArea,
  canonicalShelfInArea,
  groupByAreaThenShelf,
  labelShelfFilterValue,
  parseLabelShelfFilter,
  placeText,
  oldExportPlace,
  missingAreaColumn,
  areaText,
  areaKey,
  partsOnAreaShelf,
  historyAreaValue,
  areaFromHistory,
  SEED_AREAS,
  shelfCardDirty,
  shelfSavedLine,
  shelfUpdatedToday,
  shelfUpdatedMark
};
installShelves();
installInactive();
installVersionStamp();
installValuationReport();
installAboutNumbers();
installWebsite();
installWebRequests();
installBins();
window.BinKit.appendBinBulkButtons(
  document.getElementById("labels-bin-host"),
  "labels",
  () => (typeof window.shopLabelTickIds === "function" ? window.shopLabelTickIds() : []),
  changed => { if (typeof window.shopLabelsBinChanged === "function") window.shopLabelsBinChanged(changed); }
);
