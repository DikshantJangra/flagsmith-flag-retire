import unittest

from app.pricing import checkout_button, pricing_layout


class Stub:
    """Stand-in for the Flagsmith Python SDK serving production state."""

    state = {"new_checkout": (True, None), "checkout_button_text": (True, "Buy now")}

    def is_feature_enabled(self, key):
        return self.state.get(key, (False, None))[0]

    def get_feature_value(self, key):
        return self.state.get(key, (False, None))[1]


class PricingTest(unittest.TestCase):
    def test_button_label(self):
        self.assertEqual(checkout_button(Stub()), "Buy now")

    def test_layout(self):
        self.assertEqual(pricing_layout(Stub()), "compact")


if __name__ == "__main__":
    unittest.main()
