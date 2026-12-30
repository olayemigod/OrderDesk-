// Exact hosted identities; never select an environment from request input.
export function hostedEnvironment(supabaseUrl) {
  if (typeof supabaseUrl !== 'string') return null;
  const url = supabaseUrl.endsWith('/') ? supabaseUrl.slice(0, -1) : supabaseUrl;
  if (url === 'https://eujxswjspolugrzlsjnn.supabase.co') return 'production';
  if (url === 'https://iukgsukdoowvnhlfmpml.supabase.co') return 'test';
  return null;
}
export function merchantWebOriginForBackend(supabaseUrl) {
  const environment = hostedEnvironment(supabaseUrl);
  return environment === 'production' ? 'https://app.sellertray.com'
    : environment === 'test' ? 'https://test.sellertray.com' : null;
}
export function hostedEmailDeliveryAllowed(supabaseUrl) {
  return hostedEnvironment(supabaseUrl) === 'production';
}
