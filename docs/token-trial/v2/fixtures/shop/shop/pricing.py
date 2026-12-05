TAX_RATES = {"food": 0.05, "books": 0.0, "general": 0.10}
BULK_QTY = 10          # 10 or more of one sku
BULK_DISCOUNT = 0.05   # 5% off that line


def line_subtotal(product, qty):
    total = product.price_cents * qty
    if qty >= BULK_QTY:
        total = round(total * (1 - BULK_DISCOUNT))
    return total


def line_tax(product, amount_cents):
    return round(amount_cents * TAX_RATES[product.category])
