import { test } from 'node:test';
import assert from 'node:assert/strict';
import { useClient } from '../src/flagsmith.js';
import { stub, PROD } from './stub.js';
import { checkoutSteps, checkoutLabel } from '../src/checkout.js';
import { searchEndpoint } from '../src/search.js';
import { theme } from '../src/theme.js';
import { paymentsOpen } from '../src/payments.js';
import { promoActive } from '../src/promos.js';

useClient(stub(PROD));

test('checkout uses the one-page flow', () => {
  assert.deepEqual(checkoutSteps([]), ['cart', 'one-page-checkout', 'confirmation']);
  assert.equal(checkoutLabel(), 'Checkout');
});

test('search hits the v2 endpoint', () => {
  assert.equal(searchEndpoint('red shoes'), '/api/v2/search?q=red%20shoes&fuzzy=1');
});

test('dark theme is served', () => {
  assert.equal(theme(), 'dark');
});

test('payments are open', () => {
  assert.equal(paymentsOpen(), true);
});

test('winter promo is active', () => {
  assert.equal(promoActive('winter'), true);
});
