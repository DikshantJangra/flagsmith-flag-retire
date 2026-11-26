import { flags } from './flagsmith.js';

export function recommendationModel() {
  return flags().hasFeature('recommendations_v2') ? 'two-tower' : 'popularity';
}
