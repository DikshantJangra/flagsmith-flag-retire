"""Server-side pricing page rendering (Python service)."""


def checkout_button(flagsmith):
    """Label for the buy button on product pages."""
    return flagsmith.get_feature_value("checkout_button_text") or "Add to basket"


def pricing_layout(flagsmith):
    if flagsmith.is_feature_enabled("new_checkout"):
        return "compact"
    return "classic"
