// Thin wrapper around the Flagsmith JS SDK. Tests inject a stub with the same shape.
let client = null;

export function useClient(c) {
  client = c;
}

export function flags() {
  if (!client) throw new Error('Flagsmith client not initialised');
  return client;
}
