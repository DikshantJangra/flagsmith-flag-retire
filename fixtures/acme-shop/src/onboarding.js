import { flags } from './flagsmith.js';

export function onboardingVersion() {
  return flags().hasFeature('onboarding_v3') ? 3 : 2;
}
