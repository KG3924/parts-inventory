/** Buy $ from a foreign list price and its exchange rate to USD, rounded to cents.
 *  Wynn (£) and Alu (kr): list × rate × 0.70 (30% off).
 *  FFS (€): list × rate, with no discount.
 *  sourceOrCode is the part source ("Wynn", "FFS", "Fluid...") or its currency code (GBP, EUR, NOK).
 *  Returns null when the list price or rate is missing or not above 0. */
import { pricingProfile } from "./shelves.js";

export function buyFromListFx(list, fx, sourceOrCode) {
  const usd = Number(list) * Number(fx);
  if (!isFinite(usd) || usd <= 0) return null;
  const raw = String(sourceOrCode || "").trim().toUpperCase();
  const isFfs = raw === "EUR" || pricingProfile(sourceOrCode).code === "EUR";
  const discount = isFfs ? 1 : 0.70;
  return Math.round(usd * discount * 100) / 100;
}
