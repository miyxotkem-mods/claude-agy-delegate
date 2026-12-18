import random, time, unittest
from datetime import datetime as D
from shop.schedule import next_run
from tests import ref_schedule as ref

class T(unittest.TestCase):
    def eq(self, e, a): self.assertEqual(next_run(e, a), ref.next_run(e, a), (e, a))
    def test_basic(self):
        for e in ("* * * * *", "*/15 * * * *", "0 9 * * mon-fri", "30 23 31 12 *", "5/20 3,4 * * *"):
            for a in (D(2026, 12, 31, 23, 59, 59, 5), D(2026, 2, 28, 23, 30), D(2024, 2, 28, 9, 0)): self.eq(e, a)
    def test_strictly_after(self): self.assertEqual(next_run("0 9 * * *", D(2026, 1, 1, 9, 0)), D(2026, 1, 2, 9, 0))
    def test_seconds(self): self.assertEqual(next_run("0 9 * * *", D(2026, 1, 1, 8, 59, 30)), D(2026, 1, 1, 9, 0))
    def test_either_day(self):
        for e in ("0 0 13 * fri", "0 0 1,15 * 7", "0 0 1-7 * MON"):
            for m in range(1, 13): self.eq(e, D(2026, m, 3))
    def test_star_step_day_is_unrestricted(self):
        for e in ("0 0 */2 * mon", "0 0 13 * */2"):
            for m in range(1, 13): self.eq(e, D(2026, m, 3))
    def test_sunday_seven(self):
        for e in ("0 0 * * 7", "0 0 * * 5-7", "0 0 * * 5/1", "0 0 * * 6/1", "0 0 * * sun"):
            for d in range(1, 9): self.eq(e, D(2026, 3, d, 1))
    def test_names(self): self.eq("0 0 1 JAN,jul-Sep *", D(2026, 2, 1)); self.eq("0 0 1 feb/3 *", D(2026, 6, 1))
    def test_leap(self):
        t = time.perf_counter(); self.assertEqual(next_run("0 0 29 2 *", D(2096, 3, 1)), D(2104, 2, 29)); self.assertLess(time.perf_counter() - t, .5)
    def test_never(self):
        for e in ("0 0 31 2 *", "0 0 30 feb *", "0 0 31 4,6,9,11 *"):
            with self.assertRaises(ValueError): next_run(e, D(2026, 1, 1))
    def test_bad(self):
        for e in ("", "* * * *", "* * * * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "* * * 13 *", "* * * * 8", "5-1 * * * *", "*/0 * * * *",
                  "1,,2 * * * *", "1, * * * *", "* * * foo *", "* * * * fri-sun", "1- * * * *", "-1 * * * *", "*/ * * * *", "mon * * * *", "* * * mon *", "1/2/3 * * * *", "1-2-3 * * * *", "*-5 * * * *", "+1 * * * *"):
            with self.assertRaises(ValueError, msg=e): next_run(e, D(2026, 1, 1))
    def test_random(self):
        r = random.Random(7)
        def f(lo, hi):
            a = r.randint(lo, hi); b = r.randint(a, hi)
            return r.choice(["*", f"*/{r.randint(1, 9)}", str(a), f"{a}-{b}", f"{a}/{r.randint(1, 9)}", f"{a}-{b}/{r.randint(1, 5)},{lo}"])
        for _ in range(400):
            e = " ".join(f(*x) for x in ((0, 59), (0, 23), (1, 28), (1, 12), (0, 7)))
            self.eq(e, D(r.randint(2020, 2030), r.randint(1, 12), r.randint(1, 28), r.randint(0, 23), r.randint(0, 59)))
