from dataclasses import dataclass, field


@dataclass
class BoxType:
    name: str
    capacity_g: int
    cost_cents: int


@dataclass
class Plan:
    cost_cents: int
    boxes: list = field(default_factory=list)


def pack(weights, box_types):
    n = len(weights)
    if n == 0:
        return Plan(0, [])
    for w in weights:
        if all(w > b.capacity_g for b in box_types):
            raise ValueError("item too heavy")
    full = (1 << n) - 1
    wsum = [0] * (1 << n)
    for m in range(1, 1 << n):
        low = m & -m
        wsum[m] = wsum[m ^ low] + weights[low.bit_length() - 1]
    cheap = [None] * (1 << n)  # cheapest single box for subset
    for m in range(1, 1 << n):
        best = None
        for b in box_types:
            if wsum[m] <= b.capacity_g and (best is None or b.cost_cents < best.cost_cents):
                best = b
        cheap[m] = best
    INF = (float("inf"), 0)
    dp = [INF] * (1 << n); choice = [0] * (1 << n); dp[0] = (0, 0)
    for m in range(1, 1 << n):
        low = m & -m; rest = m ^ low; sub = rest; best = INF; bc = 0
        while True:
            s = sub | low
            if cheap[s] is not None:
                c = dp[m ^ s]; cand = (c[0] + cheap[s].cost_cents, c[1] + 1)
                if cand < best:
                    best, bc = cand, s
            if sub == 0:
                break
            sub = (sub - 1) & rest
        dp[m] = best; choice[m] = bc
    boxes, m = [], full
    while m:
        s = choice[m]
        boxes.append((cheap[s].name, [i for i in range(n) if s >> i & 1])); m ^= s
    return Plan(dp[full][0], boxes)
