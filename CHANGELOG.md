# Changelog

## Unreleased
- Reorder groups, items inside groups and favorites by drag & drop (or Move up / down).
- Empty lists say so when the search box is filtering them.
- Log: adding to a trade asks how many only for entries of more than one.
- Log: "All log entries" shows only what isn't in a trade yet; deleting there removes only that unused part.
- Log: Break-even column for purchases (price per item to sell at without a loss after the 5% cut; tooltip also shows the goblin AH's 15%).
- Crafting profit uses the right AH cut: 5% Horde/Alliance, 15% goblin (Neutral) AH.
- Log: "Deleted entries" at the bottom of the Log list - restore log entries you deleted (kept 30 days, then removed for good).
- Log: "AH now" column in All log entries - the lowest AH price right now (green above your break-even, red below); those items are re-searched on the AH while the log is open. The table scrolls sideways (Shift + mouse wheel or the bar below it) when the window is too narrow.

## 1.0.0
First release.
- Price history from Auctionator full scans (summary and replicate mode), per
  auction house (Horde / Alliance / Neutral), shared by all characters.
- One-time import of Auctionator's own price history.
- Charts tab in the auction house + read-only window from the minimap / `/ahtc`.
- Ranges 1D–All with period navigation; per-range resolution (raw / hourly / daily).
- Favorites, groups, compare mode with relative %.
- Crafting groups: ingredient amounts, items per craft, vendor ingredients,
  sell price vs. craft cost with profit shading.
- Live price refresh on click and "Refresh all".
- Buying from the chart (stackables and single items).
- Trade log: purchases via the Buy window, sales from mailbox invoices,
  manual trades with spent / received / profit.
- XML export script (`tools/export_xml.py`).
