def allocate(total, weights):
    if total < 0 or any(w < 0 for w in weights): raise ValueError
    s = sum(weights)
    if total == 0: return [0] * len(weights)
    if s == 0: raise ValueError
    out = [total * w // s for w in weights]
    for i in sorted(range(len(weights)), key=lambda i: (-(total * weights[i] % s), i))[:total - sum(out)]: out[i] += 1
    return out
class RefundBook:
    def __init__(self, lines, discount):
        lines = list(lines)
        if discount < 0 or any(q <= 0 or p < 0 for _, q, p in lines): raise ValueError
        sub = [q * p for _, q, p in lines]
        if discount > sum(sub): raise ValueError
        self.l = [[s, q, n - d, 0] for (s, q, _), n, d in zip(lines, sub, allocate(discount, sub))]
    @staticmethod
    def _paid(l): return (2 * l[2] * l[3] + l[1]) // (2 * l[1])
    def refund(self, sku, qty): return self.refund_many({sku: qty})
    def refund_many(self, items):
        for s, n in items.items():
            m = [l for l in self.l if l[0] == s]
            if not m: raise KeyError(s)
            if n <= 0 or n > sum(l[1] - l[3] for l in m): raise ValueError(s)
        before = self.refunded
        for s, n in items.items():
            for l in reversed(self.l):
                if l[0] == s: k = min(n, l[1] - l[3]); l[3] += k; n -= k
        return self.refunded - before
    @property
    def refunded(self): return sum(map(self._paid, self.l))
    @property
    def refundable(self): return sum(l[2] for l in self.l) - self.refunded
