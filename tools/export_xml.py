#!/usr/bin/env python3
"""Export AH Trade Charts SavedVariables to XML files.

WoW addons cannot write arbitrary files; the game only saves an addon's data
(as Lua) to WTF/.../SavedVariables when you log out or /reload. This script
turns that file into XML:

    <out>/<Realm>/<Alliance|Horde|Neutral>/scan-YYYYMMDD-HHMMSS.xml   one per scan
    <out>/<Realm>/<Alliance|Horde|Neutral>/history.xml                all, by item
    <out>/groups.xml   your groups (crafted item, ingredients, amounts, vendor prices)
    <out>/log.xml      trade log: purchases, sales and trades with spent/received/profit
(On WoW Forever <Realm> is the ruleset, e.g. "PvE".)

Usage:
    python3 export_xml.py "/path/to/World of Warcraft/_forever_" [-o out_dir]
    python3 export_xml.py path/to/AHTradeCharts.lua [-o out_dir]
"""
import argparse
import re
import sys
from datetime import datetime
from pathlib import Path
from xml.etree import ElementTree as ET

SV_NAME = "AHTradeCharts.lua"
VAR_NAME = "AHTradeChartsDB"


# --------------------------------------------------------------------------
# Minimal parser for the Lua subset WoW writes into SavedVariables
# --------------------------------------------------------------------------
TOKEN_RE = re.compile(
    r"""
    (?P<ws>\s+|--[^\n]*)
  | (?P<str>"(?:\\.|[^"\\])*")
  | (?P<num>-?(?:0x[0-9a-fA-F]+|\d+\.?\d*(?:[eE][-+]?\d+)?|\.\d+(?:[eE][-+]?\d+)?))
  | (?P<name>[A-Za-z_][A-Za-z0-9_]*)
  | (?P<op>[{}\[\]=,;])
    """,
    re.VERBOSE,
)

ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", '"': '"', "'": "'", "\n": "\n"}


def unescape(s):
    out, i = [], 0
    while i < len(s):
        ch = s[i]
        if ch == "\\" and i + 1 < len(s):
            nxt = s[i + 1]
            if nxt.isdigit():
                m = re.match(r"\d{1,3}", s[i + 1:])
                out.append(chr(int(m.group())))
                i += 1 + len(m.group())
                continue
            out.append(ESCAPES.get(nxt, nxt))
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def tokenize(text):
    pos = 0
    while pos < len(text):
        m = TOKEN_RE.match(text, pos)
        if not m:
            raise ValueError(f"unexpected character at {pos}: {text[pos:pos + 20]!r}")
        pos = m.end()
        kind = m.lastgroup
        if kind != "ws":
            yield kind, m.group()


class Parser:
    def __init__(self, text):
        self.tokens = list(tokenize(text))
        self.i = 0

    def peek(self):
        return self.tokens[self.i] if self.i < len(self.tokens) else (None, None)

    def take(self, value=None):
        tok = self.peek()
        if value is not None and tok[1] != value:
            raise ValueError(f"expected {value!r}, got {tok[1]!r}")
        self.i += 1
        return tok

    def value(self):
        kind, val = self.take()
        if kind == "str":
            return unescape(val[1:-1])
        if kind == "num":
            n = float(int(val, 16)) if val.lower().startswith(("0x", "-0x")) else float(val)
            return int(n) if n.is_integer() else n
        if kind == "name":
            return {"true": True, "false": False, "nil": None}[val]
        if val == "{":
            return self.table()
        raise ValueError(f"unexpected token {val!r}")

    def table(self):
        result, n = {}, 1
        while self.peek()[1] != "}":
            kind, val = self.peek()
            if val == "[":
                self.take("[")
                key = self.value()
                self.take("]")
                self.take("=")
                result[key] = self.value()
            elif kind == "name" and self.tokens[self.i + 1][1] == "=":
                self.take()
                self.take("=")
                result[val] = self.value()
            else:
                result[n] = self.value()
                n += 1
            if self.peek()[1] in (",", ";"):
                self.take()
        self.take("}")
        return result

    def assignments(self):
        out = {}
        while self.peek()[0] is not None:
            _, name = self.take()
            self.take("=")
            out[name] = self.value()
        return out


def as_list(tbl):
    if not isinstance(tbl, dict):
        return []
    return [tbl[k] for k in sorted(k for k in tbl if isinstance(k, int))]


# --------------------------------------------------------------------------
# Export
# --------------------------------------------------------------------------
def decode_point(s):
    t, mn, md, q, n = (int(x) for x in s.split(","))
    return {"time": t, "min": mn, "median": md, "quantity": q, "auctions": n}


def iso(t):
    return datetime.fromtimestamp(t).isoformat(timespec="seconds")


def write_xml(root, path):
    ET.indent(root)
    path.parent.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(root).write(path, encoding="utf-8", xml_declaration=True)


def safe(name):
    return re.sub(r'[<>:"/\\|?*]', "_", name).strip() or "_"


def export_house(key, house, favorites, out_dir):
    realm = house.get("realm") or key
    side = house.get("house") or "?"
    house_dir = out_dir / safe(realm) / safe(side)
    items = house.get("items") or {}
    attrs = {"realm": realm, "auctionHouse": side}

    history = ET.Element("PriceHistory", attrs)
    by_time = {}
    for name in sorted(k for k in items if isinstance(k, str)):
        entry = items[name]
        item_el = ET.SubElement(history, "Item", {
            "name": name, "itemId": str(entry.get("id", "")),
            "favorite": str(name in favorites).lower()})
        for s in as_list(entry.get("p")):
            p = decode_point(s)
            ET.SubElement(item_el, "Point", {"time": iso(p["time"]),
                          **{k: str(v) for k, v in p.items() if k != "time"}})
            by_time.setdefault(p["time"], []).append((name, entry.get("id", ""), p))
    write_xml(history, house_dir / "history.xml")

    # One file per scan (all points recorded at the same timestamp)
    for t, rows in sorted(by_time.items()):
        scan = ET.Element("Scan", {**attrs, "time": iso(t), "items": str(len(rows))})
        for name, item_id, p in rows:
            ET.SubElement(scan, "Item", {
                "name": name, "itemId": str(item_id), "min": str(p["min"]),
                "median": str(p["median"]), "quantity": str(p["quantity"]),
                "auctions": str(p["auctions"])})
        write_xml(scan, house_dir / f"scan-{datetime.fromtimestamp(t):%Y%m%d-%H%M%S}.xml")
    print(f"{key}: {len(items)} items, {len(by_time)} scan files -> {house_dir}")


def money_attrs(**kw):
    return {k: str(int(round(v))) for k, v in kw.items() if v is not None}


def export_groups(data, out_dir):
    groups = as_list(data.get("groups"))
    if not groups:
        return
    root = ET.Element("Groups")
    for g in groups:
        g_el = ET.SubElement(root, "Group", {"name": str(g.get("name", "")),
                                             "craftedItem": str(g.get("product") or ""),
                                             "itemsPerCraft": str(g.get("yield", 1))})
        qty = g.get("qty") or {}
        fixed = g.get("fixed") or {}
        for name in as_list(g.get("items")):
            attrs = {"name": name}
            if name == g.get("product"):
                attrs["role"] = "crafted"
            else:
                attrs["role"] = "ingredient"
                attrs["amount"] = str(qty.get(name, 1))
            if name in fixed:
                attrs["vendorPrice"] = str(fixed[name].get("price", 0))
            ET.SubElement(g_el, "Item", attrs)
    write_xml(root, out_dir / "groups.xml")
    print(f"groups: {len(groups)} -> {out_dir / 'groups.xml'}")


def export_log(data, out_dir):
    ledger = data.get("ledger") or {}
    entries = [e for e in as_list(ledger.get("entries")) if not e.get("deleted")]
    trades = as_list(ledger.get("trades"))
    if not entries and not trades:
        return
    by_id = {e.get("id"): e for e in as_list(ledger.get("entries"))}
    root = ET.Element("TradeLog")
    entries_el = ET.SubElement(root, "Entries")
    for e in sorted(entries, key=lambda e: e.get("t", 0)):
        attrs = {"id": str(e.get("id")), "time": iso(e.get("t", 0)),
                 "type": "buy" if e.get("kind") == "buy" else "sale",
                 "item": str(e.get("name", "")), "quantity": str(e.get("qty", 0)),
                 "character": str(e.get("char", ""))}
        attrs.update(money_attrs(each=e.get("unit"), total=e.get("total")))
        if e.get("kind") == "sell":
            attrs.update(money_attrs(salePrice=e.get("gross"), ahCut=e.get("cut")))
        ET.SubElement(entries_el, "Entry", attrs)
    trades_el = ET.SubElement(root, "Trades")
    for tr in trades:
        spent = received = 0.0
        tr_el = ET.SubElement(trades_el, "Trade", {"name": str(tr.get("name", "")),
                                                   "created": iso(tr.get("created", 0))})
        for p in as_list(tr.get("parts")):
            e = by_id.get(p.get("entry"))
            if not e or e.get("deleted"):
                continue
            amount = e.get("unit", 0) * p.get("qty", 0)
            if e.get("kind") == "buy":
                spent += amount
            else:
                received += amount
            ET.SubElement(tr_el, "Part", {"entry": str(e.get("id")), "item": str(e.get("name", "")),
                                          "quantity": str(p.get("qty", 0)),
                                          "type": "buy" if e.get("kind") == "buy" else "sale",
                                          **money_attrs(amount=amount)})
        for v in as_list(tr.get("vendor")):
            amount = v.get("qty", 0) * v.get("unit", 0)
            spent += amount
            ET.SubElement(tr_el, "Vendor", {"item": str(v.get("name", "")), "quantity": str(v.get("qty", 0)),
                                            **money_attrs(each=v.get("unit"), amount=amount)})
        tr_el.attrib.update(money_attrs(spent=spent, received=received, profit=received - spent))
    write_xml(root, out_dir / "log.xml")
    print(f"log: {len(entries)} entries, {len(trades)} trades -> {out_dir / 'log.xml'}")


def export_file(sv_path, out_dir):
    data = Parser(sv_path.read_text(encoding="utf-8", errors="replace")).assignments().get(VAR_NAME)
    if not data:
        print(f"skip {sv_path}: no {VAR_NAME}")
        return
    favorites = {k for k, v in (data.get("favorites") or {}).items() if v}
    houses = data.get("houses") or {}
    if not houses:
        print("nothing recorded yet")
    for key, house in sorted(houses.items()):
        export_house(key, house, favorites, out_dir)
    export_groups(data, out_dir)
    export_log(data, out_dir)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("source", type=Path, help="WoW game folder (e.g. .../_forever_) or a SavedVariables file")
    ap.add_argument("-o", "--out", type=Path, default=Path("ah-trade-charts-xml"))
    args = ap.parse_args()

    if args.source.is_file():
        files = [args.source]
    else:
        files = sorted(args.source.glob(f"WTF/Account/*/SavedVariables/{SV_NAME}"))
    if not files:
        sys.exit(f"no {SV_NAME} found under {args.source} (log out or /reload in game first)")
    for f in files:
        export_file(f, args.out)


if __name__ == "__main__":
    main()
