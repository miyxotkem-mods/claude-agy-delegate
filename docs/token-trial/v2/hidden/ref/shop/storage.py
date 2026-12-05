import json
from dataclasses import asdict
from shop.models import Product
from shop.inventory import Inventory
from shop import promotions as P

TYPES = {"BuyXGetY": P.BuyXGetY, "CategoryPercent": P.CategoryPercent, "Threshold": P.Threshold}


class StorageError(Exception):
    pass


def save(path, inventory, promos):
    d = {"version": 1, "products": [asdict(p) for p in inventory.products.values()], "stock": inventory.stock,
         "promotions": [dict(type=type(x).__name__, **asdict(x)) for x in promos]}
    with open(path, "w", encoding="utf-8") as f:
        json.dump(d, f)


def promo_from(d):
    d = dict(d)
    cls = TYPES.get(d.pop("type", None))
    if cls is None:
        raise StorageError("unknown promotion type")
    try:
        return cls(**d)
    except TypeError as e:
        raise StorageError(str(e))


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            d = json.load(f)
    except (OSError, ValueError) as e:
        raise StorageError(str(e))
    if not isinstance(d, dict) or d.get("version") != 1:
        raise StorageError("bad version")
    prods = [Product(**p) for p in d["products"]]
    return Inventory(prods, d["stock"]), [promo_from(x) for x in d["promotions"]]
