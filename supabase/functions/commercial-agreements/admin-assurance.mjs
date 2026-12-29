// The caller MUST first validate the access token with Auth.getUser.
// The payload is inspected only for assurance, not for token authentication.
export function allowsCommercialActionAtAssurance(action, verifiedAccessToken) {
  if (typeof action !== 'string') return false;
  if (!action.startsWith('admin_')) return true;
  try {
    const payload = verifiedAccessToken.split('.')[1];
    if (!payload) return false;
    const normalized = payload.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(payload.length / 4) * 4, '=');
    return JSON.parse(atob(normalized))?.aal === 'aal2';
  } catch { return false; }
}
