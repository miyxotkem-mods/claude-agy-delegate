from datetime import datetime, timedelta
MON = {m: i + 1 for i, m in enumerate("jan feb mar apr may jun jul aug sep oct nov dec".split())}
DOW = {d: i for i, d in enumerate("sun mon tue wed thu fri sat".split())}
def _num(s, lo, hi, names):
    s = s.lower()
    if s in names: return names[s]
    if not (s.isascii() and s.isdigit()) or not lo <= int(s) <= hi: raise ValueError(s)
    return int(s)
def _field(f, lo, hi, names={}):
    out = set()
    for item in f.split(","):
        body, sl, st = item.partition("/")
        if sl and not (st.isascii() and st.isdigit() and int(st) >= 1): raise ValueError(item)
        if body == "*": a, b = lo, hi
        elif "-" in body:
            x, _, y = body.partition("-"); a, b = _num(x, lo, hi, names), _num(y, lo, hi, names)
        else: a = _num(body, lo, hi, names); b = hi if sl else a
        if a > b: raise ValueError(item)
        out.update(range(a, b + 1, int(st) if sl else 1))
    return out
def next_run(expr, after):
    p = expr.split()
    if len(p) != 5: raise ValueError(expr)
    mi, ho, dom, mo = _field(p[0], 0, 59), _field(p[1], 0, 23), _field(p[2], 1, 31), _field(p[3], 1, 12, MON)
    dow = {d % 7 for d in _field(p[4], 0, 7, DOW)}
    either = not p[2].startswith("*") and not p[4].startswith("*")
    t = after.replace(second=0, microsecond=0) + timedelta(minutes=1)
    day, first = t.replace(hour=0, minute=0), (t.hour, t.minute)
    for _ in range(366 * 9):
        a, b = day.day in dom, (day.weekday() + 1) % 7 in dow
        if day.month in mo and ((a or b) if either else (a and b)):
            for h in sorted(ho):
                for m in sorted(mi):
                    if (h, m) >= first: return day.replace(hour=h, minute=m)
        day += timedelta(days=1); first = (0, 0)
    raise ValueError("never matches")
