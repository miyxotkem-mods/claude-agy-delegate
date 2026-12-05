import argparse, json, sys
from dataclasses import asdict
from shop import storage
from shop.models import Cart
from shop.promotions import quote


def main(argv):
    ap = argparse.ArgumentParser(prog="shop")
    sp = ap.add_subparsers(dest="cmd", required=True)
    q = sp.add_parser("quote"); q.add_argument("--db", required=True); q.add_argument("--cart", nargs="+", required=True)
    s = sp.add_parser("stock"); s.add_argument("--db", required=True); s.add_argument("sku"); s.add_argument("delta", type=int)
    p = sp.add_parser("promo-add"); p.add_argument("--db", required=True); p.add_argument("--json", required=True)
    a = ap.parse_args(argv)
    try:
        inv, promos = storage.load(a.db)
        if a.cmd == "quote":
            c = Cart()
            for item in a.cart:
                sku, qty = item.split("=")
                c.add(sku, int(qty))
            try:
                r = quote(c, inv.products, promos)
            except KeyError as e:
                print(f"unknown sku {e}", file=sys.stderr); return 1
            d = asdict(r); out = {k: d[k] for k in ("subtotal_cents", "discount_cents", "tax_cents", "total_cents")}
            out["lines"] = d["lines"]; print(json.dumps(out)); return 0
        if a.cmd == "stock":
            if a.sku not in inv.products or inv.available(a.sku) + a.delta < 0:
                print("bad stock change", file=sys.stderr); return 1
            inv.stock[a.sku] = inv.available(a.sku) + a.delta
        else:
            try:
                promos.append(storage.promo_from(json.loads(a.json)))
            except ValueError as e:
                print(e, file=sys.stderr); return 1
        storage.save(a.db, inv, promos); return 0
    except storage.StorageError as e:
        print(e, file=sys.stderr); return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
