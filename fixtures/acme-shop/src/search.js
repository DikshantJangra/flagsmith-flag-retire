import { flags } from './flagsmith.js';

export function searchEndpoint(query) {
  const q = encodeURIComponent(query);
  if (flags().hasFeature('legacy_search')) {
    return `/api/v1/search?q=${q}`;
  } else {
    return `/api/v2/search?q=${q}&fuzzy=1`;
  }
}
