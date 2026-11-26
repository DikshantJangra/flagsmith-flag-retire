import { flags } from './flagsmith.js';
import { FLAGS } from './flags.js';

export function theme() {
  const dark = flags().hasFeature(FLAGS.DARK_MODE);
  return dark ? 'dark' : 'light';
}
