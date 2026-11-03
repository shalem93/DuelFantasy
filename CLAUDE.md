# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

DuelFantasy is a SwiftUI iOS fantasy-sports app (DFS, Best Ball, Pick'em, and several "Tiers"/bracket game modes) backed by Supabase. The Xcode target/scheme is `DuelFantasy`, but the codebase retains an older internal name "GameOn": the entry point is `GameOnApp.swift`, test folders are `GameOnTests`/`GameOnUITests`, and the (unused) CoreData model is `GameOn.xcdatamodeld`.

## Build & Test

```bash
# Build
xcodebuild -project DuelFantasy.xcodeproj -scheme DuelFantasy \
  -destination 'platform=iOS Simulator,name=iPhone 15 Pro' build

# Tests (both targets are empty template stubs — there are no real tests)
xcodebuild -project DuelFantasy.xcodeproj -scheme DuelFantasy \
  -destination 'platform=iOS Simulator,name=iPhone 15 Pro' test
```

Deployment target is iOS 26.2. No linter, no SPM/CocoaPods dependencies — networking is raw URLSession (no Supabase SDK).

```bash
# Deploy the one Supabase edge function (tennis odds from Pinnacle → tennis_odds table)
supabase functions deploy refresh-tennis-odds --no-verify-jwt
```

## Architecture

### Per-game-mode file pattern

Every game mode follows the same three-part layout. New modes should follow it too:

- **`<Mode>Data.swift` (repo root)** — Codable models, scoring/stat calculation, data-provider logic against external APIs, and bot logic (e.g. `BestBallBotDrafter`). DFS sports each get their own file (`NFLDFSData.swift`, `GolfDFSData.swift`, `UFCDFSData.swift`, …) implementing the provider protocols (`DFSSlateProvider`, `DFSLiveScoringProvider`) defined in `DFSData.swift`.
- **`DuelFantasy/<Mode>ViewModel.swift`** — observable state, fetch/persist via `SupabaseService.shared`, settlement tracking.
- **`DuelFantasy/<Mode>*View.swift`** — SwiftUI views (lobby, live, group detail, etc.).

### Navigation & view-model wiring

`GameOnApp.swift` → `ContentView.swift`, which hosts a 5-tab TabView (Pick'em, DFS, Fantasy hub, Chat, Profile) and instantiates **all** view models: ten `DFSViewModel` instances (one per sport — NFL, NHL, MLB, PGA, UFC, EPL, UCL, World Cup, CFB, NBA) plus one VM per fantasy mode. `FantasyHubView` is the launcher for Best Ball / Playoff Tiers / Tennis Bracket / Golf Tiers / Soccer Tiers and preloads their tournaments.

### Backend (Supabase)

- `SupabaseService.swift` is a very large (~235KB) singleton (`SupabaseService.shared`) doing all REST calls by hand. Supabase URL and anon key are hardcoded in `SupabaseConfig` at the top of the file.
- Auth: `AuthViewModel.swift` persists the session in UserDefaults and installs a `tokenRefreshProvider` closure on `SupabaseService`; 401s trigger a serialized token refresh + retry. Session refresh also runs when the app returns to foreground.
- Schema lives in `supabase_schema.sql` (profiles, `dfs_*`, `pickem_picks`, `bestball_*`, `{tennis_bracket,golf_tiers,playoff_tiers,soccer_tiers}_*`, `friendships`), all with RLS. Keep this file in sync when changing tables.

### Scoring & settlement (client-driven)

There is no server-side scoring job: clients fetch live stats from external APIs, compute fantasy points locally, and write scores/ranks back to Supabase via the ViewModels (`update<Mode>EntryScores`-style methods). Settlement state is tracked per mode (e.g. `DFSViewModel.settledTournaments`); Pick'em RR adjustments go through a Postgres RPC to avoid double-counting across devices.

### External data sources

- **ESPN public APIs** (`site.api.espn.com`, `sports.core.api.espn.com`) — rosters, scoreboards, live stats for most sports.
- **The Odds API** — key hardcoded in `AppSecrets` (`SportsData.swift`), overridable via `@AppStorage("odds_api_key")`.
- **Pinnacle guest API** — tennis moneylines, via the `refresh-tennis-odds` edge function only.
- **RotoGrinders** — DFS salary canonicalization (`RotoGrindersSalaryProvider` in `DFSData.swift`).

### Analytics (Mixpanel)

`DuelFantasy/AppAnalytics.swift` wraps the Mixpanel SDK (mixpanel-swift 7, SPM). Release builds only: DEBUG never initializes Mixpanel and `NSLog`s `[Analytics] <event> <props>` instead, so simulator runs can be checked without sending data. Users are identified by Supabase user id (never email) in `AuthViewModel` (launch with a saved session, sign-in, sign-up, OTP verify) and `reset()` on sign-out/delete; `$name` comes from `profile_name` in ContentView. New events go in `AppAnalytics.Event` (snake_case `object_verb`, past tense, never built at runtime), with lowercase string values and absent properties omitted. Current events: `app_opened`, `sign_up_completed`, `login_completed`, `logout_completed`, `account_deleted`, `tab_viewed`, `dfs_lineup_submitted` (the key action), `pickem_pick_made`, `best_ball_league_created`/`_joined`/`_viewed`, `best_ball_team_viewed`, `chat_message_sent`. No consent prompt (US users; disclosed in the App Store privacy label).

### Local persistence

App data lives in Supabase; device-local state (RR score, DFS history blob, past-results caches) lives in `@AppStorage`/UserDefaults. CoreData (`Persistence.swift`, `GameOn.xcdatamodeld`) is untouched Xcode template code — don't build on it.

## Non-obvious behaviors

- **Season-long Best Ball UI**: NFL and NBA tournaments share `BestBallTournamentView.swift` and `BestBallSeasonCards.swift`: entries lead the lobby, the rules expand inline, every leaderboard entry opens its roster, and portraits use the existing identity-checked `PlayerPortrait` cache. Entry detail follows the current standing by ID and keeps live polling active. Player season totals sum the raw weekly player feed; the weekly chart and entry total use the optimal lineup's recorded scores, so they must not be added together. `BestBallLeagueCard` presents league previews without changing seeding, scores, RR or playoff rules. Regression: `BBTSeasonPresentationTests`, `BBTOwnershipTests`, `BestBallTournamentBotTests`.

- **Best Ball playoffs**: `playoff_version=1` leagues reserve the final two weeks (4/6 teams: two-week final, #3 vs #4 bronze; 8–12: semifinals then final/bronze) or final three (14+: six qualifiers, top-two byes). `BestBallPlayoffTiming` reveals the Playoffs tab 14 calendar days before the first round and closes new signups 28 days before it, using the actual bracket size and season duration. Preserve earlier sport entry windows; Browse, creation and invite-code joins share the cutoff. Existing completed brackets remain accessible. Regression: `BestBallSeasonTimingTests`. `BestBallPlayoffs` separates regular standings from bracket scores. `bestball_playoffs` freezes seeds and completed round winners; only finalized weekly rows can advance. `refresh_bestball_playoffs` locks the league, charges each human entry once, grants regular #1 25% of the full RR pool and playoff #1–3 50/30/20 of the remaining 75%, with largest-remainder whole-RR rounding. Never restore client season-rank payouts for these leagues: database guards block premature completion, wrong awards and final-rank overwrites. Completed legacy leagues retain version 0 and their original awards. Regression: `BestBallPlayoffTests`, `supabase/tests/bestball_playoffs.sql`; read-only deployed check: `supabase/verification/bestball_playoffs.sql`.
- **Best Ball draft clock**: New/updated rooms use the server-owned 30-second clock from `supabase/migrations/20261028060000_bestball_draft_clock.sql`. The host saves a complete player board before opening the room; members retrieve that board and their own queue through `get_bestball_draft_board`. The `bestball-draft-clock` pg_cron job runs every second, takes row locks, honors snake order and positional eligibility, prefers healthy players, and completes drafts without connected clients. Leaving/backgrounding enables Auto-pick; returning users can turn it off without restarting their pick clock. Do not restore screen-owned timers or separate client pick-counter updates for automated rooms. `BestBallBotDrafter.pickForBot()` remains the legacy fallback. Local database behavior regression: `supabase/tests/bestball_draft_clock.sql` (transaction rolls back); Swift regressions: `BestBallDraftTests`. Read-only deployed-worker check: `supabase test db --linked supabase/verification/bestball_draft_clock.sql`. Other modes have bot fields snapshotted into results tables.
- **Force update**: `ForceUpdate.swift` compares the bundle version against the App Store via the iTunes lookup API (throttled hourly) and shows a non-dismissable blocking screen when outdated. Bump the marketing version carefully — shipping a version check bug can lock users out.
- **Pick'em team totals**: `PickemTeamTotalBoard` keeps full-game (`ttot`) and first-half (`h1ttot`) team totals separate. ESPN can publish an entire unpriced alternate ladder with every target repeated twice; never select its smallest or most-repeated target as the primary line. Hide ambiguous ladders and use a uniquely balanced priced pair or a single unambiguous target. Periods remain in the pick ID, compact label and history title. First-half team picks grade only that team's first two quarters (one half for college basketball); missing period scores stay pending. Legacy `ttot` picks retain full-game meaning. Regression: `PickemTeamTotalTests` and the captured Eagles–Commanders board.
- **Chat reaction details**: Tapping a reaction badge opens `ChatReactionDetailsSheet` filtered to that emoji; long-pressing a message keeps the emoji picker and adds "View reactions". Badge context menus retain the add/remove shortcut. `ChatReactionSummary` deduplicates by message/user/emoji, and `ChatReactionProfiles` resolves all reactors, including people who haven't posted. The room's existing polling updates the open sheet. Regression coverage: `ChatReactionDetailsTests`.
- **Profile layout**: `ContentView` splits Profile into Overview, History and Rankings with a persistent top selector. History has game-mode filters and links to the full Analytics history for all three modes. `ProfileDashboardViews.swift` shares result rows, RR labels and avatar-based standings with Analytics and Fantasy league results; keep stored scores, ranks and filtered leaderboard aggregation authoritative. Account-scoped photo selection/upload still goes through `AuthViewModel.profileAvatars`.
- **Profile DFS navigation**: Profile history pushes `DFSPastStandingsView` with the matching sport VM. Other players' profiles and Analytics use `DFSEntryResultView`, which shares that full standings layout through `DFSArchivedStandingsStore`. Its archive loader is read-only: keep the tapped result ID/owner/lineup in focus, retain the signed-in viewer for friends and "You" labels, and never call settlement or apply someone else's RR to the viewer. Regression coverage: `DFSArchivedStandingsTests`.
- **Profile photos**: `AuthViewModel.profileAvatars` owns `ProfileAvatarStore`, activated synchronously whenever the auth user changes. Avatar cache entries are keyed by user ID; the legacy device-wide `profile_avatar_url` is discarded because its owner is unknown. A successful profile read with a null/empty avatar clears that user's cached image. Upload selections and reads carry session identities so delayed work cannot cross accounts, including A → B → A. Regression coverage: `ProfileAvatarTests`.
- **DFS active-card graphs**: `DFSContestRankPosition` spaces the marker by rank, with last place left and first place right; never space it by fantasy points. A saved rank can render before the full score field arrives. Show a target score only from a complete, coherent field comparison, and keep graph wording neutral ("Field position", "Top 423", "Target"). `selectTournament` must cache the outgoing leaderboard before clearing it, and pre-cache must include every submitted lineup for the current user. Regression coverage: `DFSActiveContestTests`.
- **DFS game scores**: `DFSGameSummary` supplies the single-game active card/header scoreboard and player game lines in both single-game and main-slate lineups. Resolve by event ID (including restored instance IDs), never the first game on the slate. Lineup scores use the player's team first; card scores label both teams in away/home order. Preserve clocks when only player stats are available, show start times before games, and never invent a score from synthetic Final/0–0 markers. Golf, racing and UFC retain their sport-specific status displays. Regression: `DFSGameSummaryTests`.
- **DFS time remaining**: Active contest cards and live leaderboard rows show DK's PMR (player minutes remaining: NBA 48, WNBA/NCAAM 40, NFL/CFB/NHL 60, soccer 90) or PIR for MLB, via `DFSTimeRemaining`. The live hero shows a remaining-time bar using the exact submitted lineup and a full-regulation baseline per player, without MVP weighting; unknown clocks hide the bar. Unstarted games count in full, finals count zero, overtime counts only its clock, and a lineup with an unplaceable player falls back to the live/to start/final count. Golf, UFC and NASCAR keep their count labels. NCAAM live info carries `sportType "ncaam"` so the status reads in halves. Regression: `DFSTimeRemainingTests`.
- **DFS slate dates**: Today → Browse slate dates opens an independent date-scoped VM for the previous 7 / next 14 days (4 AM ET rollover). `DFSSlateDateScope` is task-local for provider discovery/pricing only: exact scoreboard dates, matching DK slate lock dates, no date-less salary fallbacks, and no reads/writes to the nearest-slate cache. Preserve each sport’s default live-day selection and polling. Recent dates use read-only `DFSDatedGame` schedules and existing result archive links, never rebuilt bot fields or historical salary writes. Regression: `DFSSlateDateTests`.
- **CFB single-game prices**: Use the game's fantasy-day DK showdown board, including when entered in advance. Published UTIL prices take precedence; `CFBShowdownPricing` supplies a $1,000-floor estimate only for games without a published showdown. Keep DK-priced depth/kicker additions in that game's showdown pool, outside classic. `canonicalNeedsShowdownRefresh` recognizes obsolete $4K bench snapshots in already-entered contests; fallback repairs lower the affected bench prices and preserve other frozen prices. CFB refreshes are pre-lock only, including historical settlement calls. Regression: `CFBShowdownPricingTests` uses the captured 71-player ARIZ–TTU board, including $1K UTIL/$1.5K captain prices.
- **DFS history friends**: `DFSHistoryFriendsSection` pins challenged friends' final placements, scores and all lineups above the paginated leaderboard. `DFSHistoryFriendsStore` reads submitted entries plus archived result owners; invitations work in both directions. Legacy results missing their owner require the submitted lineup and saved owner name to match. Preserve `DFSFieldEntry.realUserID` and `isRealUser` when persisting the live leaderboard; `isCurrentUser` alone does not distinguish other humans from bots. Regression coverage: `DFSHistoryFriendsTests`.
- **History sync**: on launch, `ContentView` runs `syncAllSportsHistoryFromServer` across all ten DFS view models concurrently and merges into a single `@AppStorage("dfs_history_data")` blob; profile stats (RR/wins/losses) are merged server↔local rather than overwritten.
- **Per-sport DFS VM fan-out (easy to break)**: there is one `DFSViewModel` per sport and they must each be wired into EVERY per-VM list in `ContentView` — the settlement group, the `loadSlateIfNeeded`/`refreshLive` polling loop (`.task(id: "dfs-settlement-timer")`), the `.onChange(of: scenePhase)` foreground refresh, the history-sync `allVMs`, and the `profileName` fan-out. Omitting a VM from the polling loop or foreground refresh means that sport never re-probes confirmed lineups or re-runs bot late-swap while the app is open, so its confirmed starters and bots only update on a cold launch (force-quit) — and settlement/RR silently drifts. WC, ncaam, and wnba were each missed this way at least once.
- **DFS staggered-slate bots (late swap)**: for multi-game soccer/MLB slates, bots are generated when the FIRST game locks (later games' XIs aren't out yet), then `applyLateSwapBotOptimization()` (called inside `refreshLive`) upgrades each bot's not-yet-started, non-confirmed slots to confirmed starters as each later game's XI drops — so a healthy field ends up spread across all games, not just the first. This only works if the sport's VM is in the polling loop above; a confirmed starter that drops while the app is backgrounded is picked up on the next `refreshLive` (foreground or 60s poll). Single-game bots must only roster confirmed starters — never let unconfirmed players into the SG bot pool/weighting.
