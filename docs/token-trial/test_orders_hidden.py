import unittest
from datetime import datetime
from shop.models import Product, Cart
from shop.inventory import Inventory, OutOfStock
from shop.orders import DiscountCode, InvalidCode, place_order, cancel_order

P = [Product("F", "bread", 300, "food"), Product("B", "novel", 1000, "books"), Product("G", "lamp", 2000, "general")]
NOW = datetime(2026, 6, 1)


def inv():
    return Inventory(P, {"F": 20, "B": 5, "G": 2})


def cart(*pairs):
    c = Cart()
    for sku, q in pairs:
        c.add(sku, q)
    return c


class Hidden(unittest.TestCase):
    def test_no_code(self):
        i = inv(); o = place_order(cart(("F", 2), ("G", 1)), i, {}, None, NOW)
        self.assertEqual(o.subtotal_cents, 2600); self.assertEqual(o.discount_cents, 0)
        self.assertEqual(o.tax_cents, 30 + 200); self.assertEqual(o.total_cents, 2830)
        self.assertEqual(o.status, "placed"); self.assertEqual(i.available("F"), 18)

    def test_bulk_applies(self):
        o = place_order(cart(("F", 10)), inv(), {}, None, NOW)
        self.assertEqual(o.subtotal_cents, 2850)

    def test_percent_split_tax(self):
        d = {"TEN": DiscountCode("TEN", "percent", 10)}
        o = place_order(cart(("F", 2), ("G", 1)), inv(), d, "TEN", NOW)
        self.assertEqual(o.discount_cents, 260)
        # F share = 260*600//2600 = 60 -> taxed 540*5% = 27; G gets 200 -> 1800*10% = 180
        self.assertEqual(o.tax_cents, 207); self.assertEqual(o.total_cents, 2600 - 260 + 207)

    def test_fixed_capped(self):
        d = {"BIG": DiscountCode("BIG", "fixed", 5000)}
        o = place_order(cart(("B", 1)), inv(), d, "BIG", NOW)
        self.assertEqual(o.discount_cents, 1000); self.assertEqual(o.total_cents, 0)

    def test_invalid_codes(self):
        d = {"OLD": DiscountCode("OLD", "percent", 10, expires=datetime(2026, 1, 1)),
             "MIN": DiscountCode("MIN", "fixed", 100, min_subtotal_cents=10000)}
        for code in ("OLD", "MIN", "NOPE"):
            i = inv()
            with self.assertRaises(InvalidCode):
                place_order(cart(("F", 1)), i, d, code, NOW)
            self.assertEqual(i.available("F"), 20)

    def test_all_or_nothing(self):
        i = inv()
        with self.assertRaises(OutOfStock):
            place_order(cart(("F", 3), ("G", 5)), i, {}, None, NOW)
        self.assertEqual(i.available("F"), 20); self.assertEqual(i.available("G"), 2)

    def test_unknown_sku(self):
        with self.assertRaises(KeyError):
            place_order(cart(("ZZ", 1)), inv(), {}, None, NOW)

    def test_cancel(self):
        i = inv(); o = place_order(cart(("B", 2)), i, {}, None, NOW)
        cancel_order(o, i); self.assertEqual(o.status, "cancelled"); self.assertEqual(i.available("B"), 5)
        with self.assertRaises(ValueError):
            cancel_order(o, i)
