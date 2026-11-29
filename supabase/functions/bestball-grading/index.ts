import { gradeWeek, type Scope } from './grade.ts';

const base = Deno.env.get('SUPABASE_URL')!;
const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const headers = { apikey:key, Authorization:`Bearer ${key}`, 'Content-Type':'application/json' };

async function rpc(name: string, body: unknown): Promise<any> {
  const response = await fetch(`${base}/rest/v1/rpc/${name}`, {
    method:'POST', headers, body:JSON.stringify(body), signal:AbortSignal.timeout(10000),
  });
  if (!response.ok) throw Error(`${name} failed (${response.status})`);
  const text = await response.text();
  return text ? JSON.parse(text) : null;
}

Deno.serve(async request => {
  if (request.method !== 'POST') return new Response('POST required',{status:405});
  const token = request.headers.get('x-bestball-job-token');
  if (!token || token.length !== 72) return new Response('Unauthorized',{status:401});
  try {
    if (!await rpc('authorize_bestball_grader',{p_token:token})) return new Response('Unauthorized',{status:401});
    const { league_id } = await request.json();
    if (typeof league_id !== 'string' || !/^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(league_id)) {
      return new Response('Invalid league',{status:400});
    }
    const scope: (Scope & { lease: string }) | null = await rpc('claim_bestball_grade',{p_league_id:league_id});
    if (!scope) return Response.json({ grade:'idle' });
    const target = { p_league_id:league_id,p_lease:scope.lease };
    try {
      const deadline = AbortSignal.timeout(118000);
      const load = async (url: string) => {
        const response = await fetch(url,{
          headers:{ 'User-Agent':'DuelFantasy final grading','Accept':'application/json' },
          signal:AbortSignal.any([deadline,AbortSignal.timeout(9000)]),
        });
        if (!response.ok) throw Error(`Stats feed unavailable (${response.status})`);
        return response.json();
      };
      const fixtures = scope.league.sport === 'EPL' ? await load('https://fantasy.premierleague.com/api/fixtures/') : undefined;
      const grade = await gradeWeek(scope,load,new Date(),fixtures);
      if (grade && await rpc('publish_bestball_grade',{
        ...target,p_week:scope.week,p_ends_at:grade.week_ends_at,p_members:grade.members,p_daily:grade.daily,
      })) return Response.json({ grade:'saved',week:scope.week,games:grade.event_ids.length });
      await rpc('finish_bestball_grade',target);
      return Response.json({ grade:'waiting',week:scope.week });
    } catch (error) {
      const reason = error instanceof Error ? error.message : 'Unable to grade the week';
      await rpc('finish_bestball_grade',{ ...target,p_error:reason });
      console.warn('Best Ball grading deferred',league_id,scope.week,reason);
      return Response.json({ grade:'retry',week:scope.week });
    }
  } catch {
    return new Response('Grading job unavailable',{status:503});
  }
});
