import "./phone.css";
import { installQuote } from "./quote.js";
import { installCustomers } from "./customers.js";
import { installPo } from "./po.js";
import { installSearchBoxes } from "./search-clear.js";
import { splitLabelCss } from "./label-css.js";
import { prepareLabelSheet } from "./label-fit.js";
import { installPrintSheetCss } from "./print-sheet.js";

installPrintSheetCss();
window.splitLabelCss = splitLabelCss;
window.prepareLabelSheet = prepareLabelSheet;
installQuote();
installCustomers();
installPo();
installSearchBoxes(document);
