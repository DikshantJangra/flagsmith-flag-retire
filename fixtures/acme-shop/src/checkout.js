import { flags } from './flagsmith.js';

export function checkoutSteps(cart) {
  if (flags().hasFeature('new_checkout')) {
    // One-page checkout: address, payment and review on a single screen.
    return ['cart', 'one-page-checkout', 'confirmation'];
  }
  return ['cart', 'address', 'payment', 'review', 'confirmation'];
}

export function checkoutLabel() {
  return flags().hasFeature('new_checkout') ? 'Checkout' : 'Proceed to checkout';
}
