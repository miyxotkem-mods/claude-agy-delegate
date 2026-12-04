import unittest
from shop.models import Product
from shop.pricing import line_subtotal, line_tax

APPLE = Product("A1", "apple", 100, "food")


class PricingTest(unittest.TestCase):
    def test_plain_subtotal(self):
        self.assertEqual(line_subtotal(APPLE, 3), 300)

    def test_bulk_discount(self):
        self.assertEqual(line_subtotal(APPLE, 10), 950)

    def test_tax(self):
        self.assertEqual(line_tax(APPLE, 1000), 50)
