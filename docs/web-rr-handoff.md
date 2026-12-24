# Use the iOS RR calculation on DuelFantasy web

Use one shared authenticated Supabase query for the signed-in user's navigation balance, Account page and DFS totals. Use the same value for the signed-in user's overall total wherever else it appears. Keep separate date and sport filters for narrower stats.

```ts
// Pass the signed-in user's ID from the auth provider.
// Use the app's existing Supabase client and TanStack Query imports.
export function useAccountRR(userId?: string) {
  return useQuery({
    queryKey: ['my-rr-breakdown', userId],
    enabled: Boolean(userId),
    staleTime: 30_000,
    refetchOnWindowFocus: true,
    queryFn: async ({ signal }) => {
      const { data, error } = await supabase.rpc('my_rr_breakdown', {
        p_sync_profile: true,
        p_include_history: false,
      }).abortSignal(signal)
      if (error) throw error
      const rr = data as {
        user_id: string, total: number, pickem: number,
        dfs: number, fantasy: number, dfs_count: number
      } | null
      if (!rr || rr.user_id?.toLowerCase() !== userId?.toLowerCase() ||
          ![rr.total, rr.pickem, rr.dfs, rr.fantasy, rr.dfs_count].every(Number.isSafeInteger) ||
          rr.dfs_count < 0 || rr.total !== 3000 + rr.pickem + rr.dfs + rr.fantasy) {
        throw new Error('Invalid account RR response')
      }
      return rr
    },
  })
}
```

Refresh generated Supabase types for the new function if needed. It returns one JSON object. The session determines the owner. No user ID, service key or balance is sent as an argument. The sync flag lets the database update the caller's public profile total when needed.

- Show `total` in navigation and Account. Use `pickem`, `dfs`, and `fantasy` directly for the breakdown. Remove the old subtraction from `profiles.rr_score` and the profile score in the query key. Continue using profiles for the username and record.
- Show `dfs` and `dfs_count` for lifetime DFS RR and graded lineup count. Remove the sum of the latest 1,000 rows. For a history view, set `p_include_history` to true in a separate query and use `history` for the latest 5,000 graded entries. Each row has `id, tid, slot, title, entries, played, rank, points, rr`. Use `id` to fetch details and multiply `played` by 1,000 to convert epoch seconds to JavaScript milliseconds. Totals cover the full history.
- Keep the last verified response on refresh or error. Before the first response show a dash. Preserve real zeros. For instant reloads, persist only verified summaries keyed by user ID and revalidate on launch. Cancel and clear user queries and persisted data at sign-out. Never carry over previous-user placeholders.
- Invalidate the shared query after a successful grading, regrade or ledger write. Refresh on foreground and manual refresh. Refresh any cached leaderboard after the mirror changes. Let the RPC own updates to `rr_score`.

## Acceptance checks

Compare Account, DFS and navigation to the same RPC response after signing in, switching tabs, refreshing, waiting a minute and reconnecting after a failed request. Try switching accounts while the first request is in flight. Include NCAAM, two NFL lineups with different payouts, a group copy, an unsettled contest and a downward regrade. A lineup counts once, shared grading counts for its owner, and the account can legitimately drop to zero DFS RR.
