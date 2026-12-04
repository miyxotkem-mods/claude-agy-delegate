import unittest
from shop.models import Product
from shop.inventory import Inventory, OutOfStock


class InventoryTest(unittest.TestCase):
    def test_take_and_put_back(self):
        inv = Inventory([Product("A1", "apple", 100, "food")], {"A1": 5})
        inv.take("A1", 3)
        self.assertEqual(inv.available("A1"), 2)
        inv.put_back("A1", 3)
        self.assertEqual(inv.available("A1"), 5)
        with self.assertRaises(OutOfStock):
            inv.take("A1", 6)
