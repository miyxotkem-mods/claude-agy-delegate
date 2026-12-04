import random, time, unittest
from shop.shipping import BoxType, Plan, pack


def oracle(w, bt):
    n = len(w); best = {0: (0, 0)}
    import functools
    @functools.lru_cache(None)
    def f(m):
        if m == 0:
            return (0, 0)
        low = m & -m; rest = m ^ low; sub = rest; r = (float("inf"), 0)
        while True:
            s = sub | low; ws = sum(w[i] for i in range(n) if s >> i & 1)
            cs = [b.cost_cents for b in bt if ws <= b.capacity_g]
            if cs:
                c = f(m ^ s); r = min(r, (c[0] + min(cs), c[1] + 1))
            if sub == 0:
                break
            sub = (sub - 1) & rest
        return r
    return f((1 << n) - 1)


class Hidden(unittest.TestCase):
    def check(self, w, bt):
        t = time.time(); p = pack(w, bt); dt = time.time() - t
        self.assertLess(dt, 3.0)
        cap = {b.name: b for b in bt}
        seen = sorted(i for _, items in p.boxes for i in items)
        self.assertEqual(seen, list(range(len(w))))
        cost = 0
        for name, items in p.boxes:
            self.assertLessEqual(sum(w[i] for i in items), cap[name].capacity_g); cost += cap[name].cost_cents
        self.assertEqual(cost, p.cost_cents)
        self.assertEqual((p.cost_cents, len(p.boxes)), oracle(w, bt))

    def test_empty_and_heavy(self):
        self.assertEqual(pack([], [BoxType("S", 10, 1)]).cost_cents, 0)
        with self.assertRaises(ValueError):
            pack([11], [BoxType("S", 10, 1)])

    def test_tie_fewest_boxes(self):
        # two S boxes cost 10, one L costs 10 too -> 1 box
        p = pack([5, 5], [BoxType("S", 5, 5), BoxType("L", 10, 10)])
        self.assertEqual((p.cost_cents, len(p.boxes)), (10, 1))

    def test_greedy_trap(self):
        self.check([6, 5, 5, 4, 4, 3, 3], [BoxType("A", 10, 7), BoxType("B", 15, 9)])

    def test_random(self):
        rnd = random.Random(7)
        for _ in range(25):
            n = rnd.randint(1, 9)
            bt = [BoxType(f"b{i}", rnd.randint(5, 30), rnd.randint(1, 20)) for i in range(rnd.randint(1, 4))]
            mx = max(b.capacity_g for b in bt)
            self.check([rnd.randint(1, mx) for _ in range(n)], bt)

    def test_twelve_items_speed(self):
        rnd = random.Random(3)
        for _ in range(3):
            bt = [BoxType("s", 10, 4), BoxType("m", 20, 7), BoxType("l", 35, 11), BoxType("x", 50, 15)]
            self.check([rnd.randint(1, 25) for _ in range(12)], bt)
