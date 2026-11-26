// Minimal stand-in for the Flagsmith JS SDK: hasFeature/getValue over a fixed map.
export function stub(state) {
  return {
    hasFeature: (k) => Boolean(state[k] && state[k].enabled),
    getValue: (k) => (state[k] ? state[k].value : null),
  };
}

// What production serves today (mirrors Flagsmith).
export const PROD = {
  new_checkout: { enabled: true },
  legacy_search: { enabled: false },
  dark_mode: { enabled: true },
  beta_banner: { enabled: true },
  payments_kill_switch: { enabled: false },
  recommendations_v2: { enabled: false },
  promo_winter: { enabled: true },
  onboarding_v3: { enabled: true },
};
