import io, json, os, subprocess, sys, tempfile, unittest
from contextlib import redirect_stdout, redirect_stderr
from shop.models import Product, Cart
from shop.inventory import Inventory
from shop.promotions import BuyXGetY, CategoryPercent, Threshold, quote
from shop import storage
from shop.storage import StorageError
from shop.cli import main

P = {"F": Product("F", "bread", 300, "food"), "B": Product("B", "novel", 1000, "books"),
     "G": Product("G", "lamp", 2000, "general")}


def cart(*pairs):
    c = Cart()
    for s, q in pairs:
        c.add(s, q)
    return c


class Promo(unittest.TestCase):
    def test_none(self):
        q = quote(cart(("F", 2), ("G", 1)), P, [])
        self.assertEqual((q.subtotal_cents, q.discount_cents, q.tax_cents, q.total_cents), (2600, 0, 230, 2830))

    def test_bxgy_and_bulk(self):
        q = quote(cart(("F", 10)), P, [BuyXGetY("F", 2, 1)])
        # base 2850 (bulk), d1 = 10//3*1*300 = 900
        self.assertEqual(q.lines[0].discount_cents, 900); self.assertEqual(q.tax_cents, round(1950 * 0.05))

    def test_best_bxgy_and_largest_percent(self):
        q = quote(cart(("G", 4)), P, [BuyXGetY("G", 3, 1), BuyXGetY("G", 1, 1), CategoryPercent("general", 10),
                                      CategoryPercent("general", 25)])
        # d1 = max(1*2000, 2*2000)=4000; d2 = round(4000*25/100)=1000
        self.assertEqual(q.lines[0].discount_cents, 5000)
        self.assertEqual(q.total_cents, 8000 - 5000 + 300)

    def test_threshold_split(self):
        q = quote(cart(("F", 2), ("G", 1)), P, [Threshold(1000, 260), Threshold(5000, 999)])
        self.assertEqual(q.discount_cents, 260); self.assertEqual(q.tax_cents, 207)
        self.assertEqual(q.total_cents, 2600 - 260 + 207)

    def test_threshold_uses_net_and_cap(self):
        q = quote(cart(("B", 1)), P, [CategoryPercent("books", 50), Threshold(600, 100), Threshold(400, 9999)])
        # net 500: only Threshold(400) applies, capped to 500
        self.assertEqual(q.discount_cents, 1000); self.assertEqual(q.total_cents, 0)

    def test_unknown(self):
        with self.assertRaises(KeyError):
            quote(cart(("Z", 1)), P, [])


class Store(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(); self.db = os.path.join(self.d, "db.json")
        self.promos = [BuyXGetY("F", 2, 1), CategoryPercent("books", 10), Threshold(1000, 100)]
        storage.save(self.db, Inventory(list(P.values()), {"F": 5, "B": 1, "G": 0}), self.promos)

    def test_roundtrip(self):
        inv, pr = storage.load(self.db)
        self.assertEqual(pr, self.promos); self.assertEqual(inv.available("F"), 5)
        self.assertEqual(inv.products["G"], P["G"])
        d = json.load(open(self.db)); self.assertEqual(d["version"], 1)
        self.assertEqual({x["type"] for x in d["promotions"]}, {"BuyXGetY", "CategoryPercent", "Threshold"})

    def test_errors(self):
        with self.assertRaises(StorageError):
            storage.load(os.path.join(self.d, "missing.json"))
        open(self.db, "w").write("{nope")
        with self.assertRaises(StorageError):
            storage.load(self.db)
        json.dump({"version": 2, "products": [], "stock": {}, "promotions": []}, open(self.db, "w"))
        with self.assertRaises(StorageError):
            storage.load(self.db)
        json.dump({"version": 1, "products": [], "stock": {}, "promotions": [{"type": "Magic"}]}, open(self.db, "w"))
        with self.assertRaises(StorageError):
            storage.load(self.db)

    def run_cli(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            rc = main(list(args))
        return rc, out.getvalue(), err.getvalue()

    def test_cli_quote(self):
        rc, out, _ = self.run_cli("quote", "--db", self.db, "--cart", "F=3", "B=1")
        self.assertEqual(rc, 0); d = json.loads(out)
        self.assertEqual(d["subtotal_cents"], 1900); self.assertEqual(d["lines"][0]["discount_cents"], 300)
        self.assertEqual(d["discount_cents"], 300 + 100 + 100)
        rc, _, err = self.run_cli("quote", "--db", self.db, "--cart", "ZZ=1")
        self.assertEqual(rc, 1); self.assertTrue(err)

    def test_cli_stock(self):
        self.assertEqual(self.run_cli("stock", "--db", self.db, "F", "-2")[0], 0)
        self.assertEqual(storage.load(self.db)[0].available("F"), 3)
        before = open(self.db).read()
        self.assertEqual(self.run_cli("stock", "--db", self.db, "F", "-4")[0], 1)
        self.assertEqual(self.run_cli("stock", "--db", self.db, "ZZ", "1")[0], 1)
        self.assertEqual(open(self.db).read(), before)

    def test_cli_promo_add(self):
        rc = self.run_cli("promo-add", "--db", self.db, "--json", '{"type": "Threshold", "min_subtotal_cents": 1, "off_cents": 5}')[0]
        self.assertEqual(rc, 0); self.assertEqual(storage.load(self.db)[1][-1], Threshold(1, 5))
        self.assertEqual(self.run_cli("promo-add", "--db", self.db, "--json", '{"type": "Nope"}')[0], 1)

    def test_module_entry(self):
        p = subprocess.run([sys.executable, "-m", "shop.cli", "stock", "--db", self.db, "F", "-99"], capture_output=True)
        self.assertEqual(p.returncode, 1)
