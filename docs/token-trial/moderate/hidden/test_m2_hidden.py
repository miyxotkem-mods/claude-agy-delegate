import random, unittest
from shop.refunds import RefundBook, allocate
from tests import ref_refunds as ref

class T(unittest.TestCase):
    def test_allocate(self):
        self.assertEqual(allocate(100, [1, 1, 1]), [34, 33, 33]); self.assertEqual(allocate(0, [0, 0]), [0, 0]); self.assertEqual(allocate(0, []), [])
        r = random.Random(1)
        for _ in range(500):
            w = [r.choice([0, 1, 5, r.randint(1, 10**r.randint(1, 20))]) for _ in range(r.randint(1, 7))] + [1]; t = r.randint(0, 10**r.randint(1, 20))
            self.assertEqual(allocate(t, w), ref.allocate(t, w))
    def test_allocate_bad(self):
        for a in ((-1, [1]), (1, [1, -1]), (1, [0, 0]), (1, [])):
            with self.assertRaises(ValueError): allocate(*a)
        with self.assertRaises(ValueError): allocate(0, [-1])
    def test_bad_book(self):
        for a in (([("a", 1, 5)], 6), ([("a", 1, 5)], -1), ([("a", 0, 5)], 0), ([("a", 1, -5)], 0)):
            with self.assertRaises(ValueError): RefundBook(*a)
    def test_free_order(self):
        b = RefundBook([("a", 2, 0)], 0); self.assertEqual(b.refund("a", 2), 0); self.assertEqual(b.refundable, 0)
        b = RefundBook([("a", 2, 50)], 100); self.assertEqual(b.refund("a", 1), 0)
    def test_half_up(self):
        b = RefundBook([("a", 2, 1)], 1); self.assertEqual([b.refund("a", 1), b.refund("a", 1)], [1, 0])
    def test_last_line_first(self):
        b = RefundBook([("a", 1, 100), ("b", 1, 7), ("a", 1, 30)], 0); self.assertEqual([b.refund("a", 1), b.refund("a", 1)], [30, 100])
    def test_errors_change_nothing(self):
        b = RefundBook([("a", 2, 100), ("b", 1, 10)], 3)
        for f, e in ((lambda: b.refund("x", 1), KeyError), (lambda: b.refund("a", 3), ValueError), (lambda: b.refund("a", 0), ValueError), (lambda: b.refund("a", -1), ValueError),
                     (lambda: b.refund_many({"a": 1, "x": 1}), KeyError), (lambda: b.refund_many({"a": 1, "b": 2}), ValueError), (lambda: b.refund_many({"b": 1, "a": 0}), ValueError)):
            with self.assertRaises(e): f()
            self.assertEqual((b.refunded, b.refundable), (0, 207))
    def test_random(self):
        r = random.Random(3)
        for _ in range(300):
            big = 10**r.choice([2, 4, 18]); L = [(r.choice("abc"), r.randint(1, 9), r.randint(0, big)) for _ in range(r.randint(1, 6))]
            d = r.randint(0, sum(q * p for _, q, p in L)); x, y = RefundBook(list(L), d), ref.RefundBook(L, d)
            for _ in range(12):
                it = {s: r.randint(1, 4) for s in r.sample("abc", r.randint(1, 3))}
                def go(b):
                    try: return b.refund_many(dict(it)) if len(it) > 1 else b.refund(*next(iter(it.items())))
                    except (KeyError, ValueError) as e: return type(e).__name__ if len(it) == 1 else "error"
                self.assertEqual(go(x), go(y)); self.assertEqual((x.refunded, x.refundable), (y.refunded, y.refundable))
