class OutOfStock(Exception):
    pass


class Inventory:
    def __init__(self, products, stock):
        self.products = {p.sku: p for p in products}
        self.stock = dict(stock)

    def available(self, sku):
        return self.stock.get(sku, 0)

    def take(self, sku, qty):
        if self.available(sku) < qty:
            raise OutOfStock(sku)
        self.stock[sku] -= qty

    def put_back(self, sku, qty):
        self.stock[sku] = self.stock.get(sku, 0) + qty
