# AH Trade Charts

Auction house price history charts for **WoW Forever**, built on top of
[Auctionator](https://www.curseforge.com/wow/addons/auctionator) scans — plus
crafting profit, buying straight from the chart, and a trade log to see what
you really earned.

## Requirements
- WoW Forever client (Interface 16001, modern auction house)
- **Auctionator** (for full scans and its price history import)

## Installation
Copy the `AHTradeCharts` folder into `Interface/AddOns/` (or install from CurseForge)
and restart the game.

## Getting started
1. Open the auction house, go to Auctionator's tab and click **Full Scan**.
   When it finishes, chat shows `recorded N items from a full scan`.
2. Click the **Charts** tab (after Auctionator's tabs). Away from the AH, the
   **minimap coin** or `/ahtc` opens the same view (read-only: refreshing prices
   and buying need the AH open).

The first time you open an AH, Auctionator's own price history (last ~21 days,
one lowest price per day) is imported so the charts aren't empty.

## Features
- **Price history** per auction house (Horde, Alliance, Neutral/goblin), shared
  by all your characters. Items are tracked by full name, so "…of the Owl" and
  "…of the Bear" are separate.
- **Charts:** lowest buyout (gold line) and quantity listed (grey bars).
  Ranges 1D / 7D / 14D / 30D / 90D / All with `<` `>` to step back in time.
  1D shows every data point, 7D one point per hour, 14D+ one point per day.
- **Favorites and groups.** Right-click an item for options; Ctrl+click up to 8
  items to compare them (with *Relative %* for items at different price levels).
- **Reorder by drag & drop** in the Favorites tab: drag groups, items inside a group, or
  favorites; drop a favorite on a group to add it. *Move up / down* is in the right-click menus too.
- **Crafting profit:** a group made with *New group with this item* treats that
  item as the crafted one and items added later as ingredients (set amounts via
  right-click). Vendor ingredients (vials…) get a fixed price. The chart shows sell
  price vs. craft cost, shaded green/red, and the profit after the AH cut
  (5% at the Horde/Alliance AH, 15% at the goblin AH).
- **Live refresh:** with the AH open, clicking an item or group searches the AH
  for exactly those items. **Refresh all** does every favorite and group item.
- **Buy** (bottom right, or double-click an item): stackables — enter a quantity,
  *Buy* gets the exact price, *Confirm* buys. Gear — pick a listing, *Buy*.
- **Log tab:**
  - purchases made with the Buy window are logged automatically, with a
    **break-even** sell price (what you must sell each for to not lose money after the cut);
  - **AH now** shows the lowest AH price for what's in the general log (green above your break-even,
    red below), kept up to date while the AH is open. Shift + mouse wheel scrolls the table sideways;
  - sales are logged from "Auction successful" mails when you open your mailbox
    (sale price, AH cut, received) — delete the ones you don't want
    (deleted by mistake? *Deleted entries* at the bottom of the list restores them for 30 days);
  - **trades**: group log entries by hand (you're asked how many when an entry
    has more than one), add vendor items, and see spent / received / profit.
    Entries in a trade leave the general log and show up only in their trade.

## Slash commands
`/ahtc` toggle window · `/ahtc <item link or name>` · `/ahtc fav <link|name>` ·
`/ahtc refresh` · `/ahtc import` · `/ahtc status` · `/ahtc minimap` · `/ahtc debug` ·
`/ahtc detail <days>` · `/ahtc keep <days>` · `/ahtc keepother <days>` ·
`/ahtc favonly on|off` · `/ahtc wipe confirm` · `/ahtc help`

## Storage
Account wide: `WTF/Account/<account>/SavedVariables/AHTradeCharts.lua`, written by
the game on logout or `/reload` (the addon compacts it right before).

- **Favorites and group items:** every point for 14 days, then one per day, kept a year.
- **All other items:** one point per day, kept 30 days.

With a daily full scan the file levels off around 25–30 MB.

## XML export (optional)
Addons can't write files themselves; this script turns the saved data into XML:

    python3 tools/export_xml.py "<path to World of Warcraft>/_forever_" -o ah-xml

It creates `<Ruleset>/<Horde|Alliance|Neutral>/scan-*.xml` (one per scan) and
`history.xml`, plus `groups.xml` and `log.xml` (purchases, sales, trades with profit).

## Building a release zip
    ./package.sh

## Tests
    ./tests/run_all.sh   # runs the addon code outside the game with a small WoW API stub

## License
MIT — see [LICENSE](LICENSE). Bundled libraries in `AHTradeCharts/Libs`
(LibStub, CallbackHandler-1.0, LibDataBroker-1.1, LibDBIcon-1.0) keep their own licenses.
Auctionator is a separate addon and is not included.
