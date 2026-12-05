from dataclasses import dataclass, field
from shop import pricing


@dataclass
class BuyXGetY:
    sku: str
    buy: int
    free: int


@dataclass
class CategoryPercent:
    category: str
    percent: float


@dataclass
class Threshold:
    min_subtotal_cents: int
    off_cents: int


@dataclass
class QuoteLine:
    sku: str
    qty: int
    subtotal_cents: int
    discount_cents: int


@dataclass
class Quote:
    lines: list = field(default_factory=list)
    subtotal_cents: int = 0
    discount_cents: int = 0
    tax_cents: int = 0
    total_cents: int = 0


def quote(cart, products, promos):
    qls, nets, prods = [], [], []
    for line in cart.lines:
        p = products[line.sku]
        base = pricing.line_subtotal(p, line.qty)
        d1 = max([min(base, (line.qty // (b.buy + b.free)) * b.free * p.price_cents)
                  for b in promos if isinstance(b, BuyXGetY) and b.sku == p.sku] or [0])
        pct = max([c.percent for c in promos if isinstance(c, CategoryPercent) and c.category == p.category] or [None],
                  key=lambda x: -1 if x is None else x)
        d2 = round((base - d1) * pct / 100) if pct is not None else 0
        qls.append(QuoteLine(p.sku, line.qty, base, d1 + d2)); nets.append(base - d1 - d2); prods.append(p)
    sub = sum(q.subtotal_cents for q in qls)
    net = sum(nets)
    t = max([th.off_cents for th in promos if isinstance(th, Threshold) and th.min_subtotal_cents <= net] or [0])
    t = min(t, net) if net > 0 else 0
    tax, given = 0, 0
    for i, (p, n) in enumerate(zip(prods, nets)):
        share = t - given if i == len(nets) - 1 else t * n // net
        given += share
        tax += pricing.line_tax(p, n - share)
    disc = sum(q.discount_cents for q in qls) + t
    return Quote(qls, sub, disc, tax, sub - disc + tax)
