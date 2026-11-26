import { flags } from './flagsmith.js';

// Operational kill switch: lets on-call stop card payments without a deploy.
export function paymentsOpen() {
  return flags().hasFeature('payments_kill_switch') === false;
}
