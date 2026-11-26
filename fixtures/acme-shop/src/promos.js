import { flags } from './flagsmith.js';

// One flag per seasonal campaign: promo_winter, promo_summer, ...
export function promoActive(season) {
  return flags().hasFeature(`promo_${season}`);
}
