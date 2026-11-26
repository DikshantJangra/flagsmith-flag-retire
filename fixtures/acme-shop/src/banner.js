import { flags } from './flagsmith.js';
import { FLAGS } from './flags.js';

export function banner() {
  return flags().hasFeature(FLAGS.BETA_BANNER) ? 'Try our beta!' : null;
}
