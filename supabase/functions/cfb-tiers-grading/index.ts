import { eventIDs, gradeCFBPlayoffs } from './grade.ts';

const base = Deno.env.get('SUPABASE_URL')!;
const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const headers = { apikey: key, Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' };

async function rpc(name: string, body: Record<string, unknown>) {
  const response = await fetch(base + '/rest/v1/rpc/' + name, {
    method: 'POST', headers, body: JSON.stringify(body), signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) throw Error(name + ' failed (' + response.status + ')');
  return response.json();
}

Deno.serve(async request => {
  if (request.method !== 'POST') return new Response('POST required', { status: 405 });
  const token = request.headers.get('x-bestball-job-token');
  if (!token || token.length !== 72) return new Response('Unauthorized', { status: 401 });
  try {
    if (!await rpc('authorize_bestball_grader', { p_token: token })) return new Response('Unauthorized', { status: 401 });
    if (Date.now() < Date.parse('2027-01-26T00:30:00Z')) return Response.json({ grade: 'idle' });
    const load = async (url: string) => {
      const response = await fetch(url, {
        headers: { 'User-Agent': 'DuelFantasy final grading', Accept: 'application/json' },
        signal: AbortSignal.timeout(8500),
      });
      if (!response.ok) throw Error('Box score unavailable (' + response.status + ')');
      return response.json();
    };
    const points = await gradeCFBPlayoffs(load);
    const settled = await rpc('finalize_cfb_playoff_tiers', { p_events: eventIDs, p_points: points });
    return Response.json({ grade: settled ? 'saved' : 'idle', games: eventIDs.length });
  } catch (error) {
    console.warn('CFP tiers grading deferred', error instanceof Error ? error.message : 'Unknown error');
    return Response.json({ grade: 'retry' }, { status: 503 });
  }
});
