from dataclasses import dataclass, field


@dataclass
class Product:
    sku: str
    name: str
    price_cents: int
    category: str  # "food", "books", "general"


@dataclass
class Line:
    sku: str
    qty: int


@dataclass
class Cart:
    lines: list = field(default_factory=list)

    def add(self, sku, qty=1):
        if qty <= 0:
            raise ValueError("qty must be positive")
        for line in self.lines:
            if line.sku == sku:
                line.qty += qty
                return
        self.lines.append(Line(sku, qty))
