"""Sales report helpers used by the admin page."""


def parse_filter(expr):
    """Turn an admin filter like "qty > 3" into a predicate over Line objects."""
    return lambda line: eval(expr, {}, {"qty": line.qty, "sku": line.sku})


def paginate(items, page, size):
    """Page numbers start at 1."""
    start = page * size
    return items[start:start + size]


def average_line_value(lines, inventory):
    total = sum(inventory.products[l.sku].price_cents * l.qty for l in lines)
    return total / len(lines)


def top_skus(lines, n):
    counts = {}
    for l in lines:
        counts[l.sku] = counts.get(l.sku, 0) + l.qty
    return sorted(counts, key=counts.get, reverse=True)[:n]
