# COPYCAT!

A live multiplayer party game built at Supabase Builder Day Singapore. Players get 5 questions and type an answer to each. If your answer matches anyone else's, or one of the "obvious" answers the house cats already took, you go BOOM. The last cat standing wins.

Plain static HTML/CSS/JS with no build step, no package.json and no tests. All game logic and authority live in Postgres functions on Supabase.

## Files

| File | What it is |
|---|---|
| `index.html` | Home screen (join form, lobby, hall of fame, feed) and the full-screen `#arena` game dialog. Loads `supabase.js` → `config.js` → `game.js`, in that order. |
| `game.js` | All client logic, in one IIFE. Sections: art, sound (WebAudio tones), state, home, server state, arena, feed + hall of fame, fx, loop. |
| `style.css` | All styles. Tokens are on `:root` (`--sun`, `--ink`, `--teal`, `--coral`, …). Contains leftover rules from older game versions (`.room`, `.pounce`, `.result`, …) that the current markup no longer uses. |
| `config.js` | Supabase URL and **publishable** key, exposed as `window.COPYCAT`. Never put the secret/service key here. |
| `supabase.js` | Vendored, minified supabase-js UMD bundle (it sets `window.supabase`). Don't edit it. |
| `schema.sql` | Full base schema. **Destructive**: running it drops and recreates every table. Also includes a copy of `bots.sql` at the end. |
| `bots.sql` | Bot players plus the `bot_answers` table and a bot-driving `game_state`. Non-destructive. |
| `instant.sql` | **Current game model** (untracked in git but applied live). Replaces `enter`, `answer`, `game_state` and `hall`, and adds `lobby_state`. Non-destructive. |
| `newbots.sql` | Untracked variant of `bots.sql` with a different lobby stagger for bots, written for the old 2-minute clock. Superseded by `instant.sql`. |
| `img/` | `cat0-7.webp` (player skins), `mimi*.webp` (mascot states), `boom.webp`, `bg-*.jpg` (CSS backgrounds), `costume*.webp` (only 5 and 6 are used, in the home demo). |

`README.md` is out of date: it describes an older design (`cats`, `cat_secrets`, `play()`, `pounce()`) that no longer exists.

## SQL apply order

The live DB state is `schema.sql` (which includes bots) followed by `instant.sql`. `instant.sql` overrides functions from `schema.sql` and `bots.sql`. Never re-run `schema.sql` (see Workflow). If you re-run `bots.sql`, you must run `instant.sql` again afterwards. SQL is pasted by hand into the Supabase SQL Editor or applied as a migration. There is no migrations folder.

## Game model (instant.sql)

- **Match id = the epoch second at which question 0 opens.** Several matches can run at once.
- `enter()` takes a global advisory lock and joins the open lobby (a match starting 1.5–10s from now). If there isn't one, it creates a match at `floor(now)+10`.
- Timing is mirrored in both SQL and `game.js` (`LOBBY=10, QLEN=18, ANS=12.5, NQ=5`). Question `q` opens at `match + q*18`, accepts answers for 12.5s and then reveals for 5.5s. **If you change timing, change both sides.**
- Question set = `match % 2` (`questions.set_id` 0 or 1). Each question has an `obvious text[]` of answers the house cats already took.
- `norm(text)` lowercases the answer and strips leading the/a/an, non-alphanumerics and a trailing plural `s`. "The Figma!" and "figma" collide. `obvious` values must be stored already normalised.
- A player is alive after question q if they answered q, the answer isn't in `obvious`, and nobody else in the match gave the same `norm`. `answer()` rejects players who were knocked out at q-1.

## Security model

- Clients use only the anon/publishable key. Identity is a random UUID `cc_key` kept in localStorage. The server stores only `sha256(key)` in `player_keys`.
- All tables use RLS. Only `questions` and `entrants` are directly readable. `answers`, `players`, `player_keys` and `bot_answers` are locked and reachable only through `security definer` functions with `search_path = ''` (so always schema-qualify as `public.x`).
- `game_state()` reveals the answers to a question only after that question's 12.5s window has closed. Keep that guarantee.
- RPCs the client calls: `server_now`, `enter`, `answer`, `game_state`, `lobby_state`, `hall`. A new RPC needs explicit `grant execute ... to anon, authenticated`.

## Bots

12 bot players (`players.bot = true`, ids `b0000000-...`). `game_state()` is `volatile` and has side effects: while a match has at least one real player and is near "now", it inserts 4 deterministic bots (chosen by md5 of match+id, with staggered `joined_at`) and makes the surviving bots answer from `bot_answers` as each question opens. Entrants whose `joined_at` is in the future are hidden. The client skips "joined" toasts for ids that start with `b0000000`, and the hall of fame excludes bots.

## Client loop (game.js)

- `offset` keeps the client clock in sync with the server's `now`. Always use `now()`, never raw `Date.now()`, for game timing.
- Every 200ms, `tickHome()` and `tickArena()` run. `phase()` gives lobby/ask/reveal/end, and `analyse()` recomputes who is alive from `reveals`. The arena re-renders only when the `view` string changes.
- Polling: `fetchState` every 1.5s (calls `game_state` while in the arena, `lobby_state` otherwise), `hall` every 12s. A Realtime `postgres_changes` INSERT on `entrants` triggers an immediate fetch. `entrants` must stay in the `supabase_realtime` publication.
- Content from users is rendered with `textContent` via the `el()` helper. Don't introduce `innerHTML` with user data.

## Workflow

After every change:

1. **SQL first, if the change needs it.** Apply the SQL to the live Supabase project (as a migration or through the SQL Editor) before pushing any client code that depends on it.
2. **Check it works on localhost.** Serve the folder (`python3 -m http.server`), open it in a browser and play through the affected flow.
3. **Commit and push to `main` on GitHub.** Vercel deploys it automatically.

**Never run `schema.sql`.** It drops and recreates every table, which wipes the live database. Make schema changes with new, non-destructive SQL instead (`create or replace`, `add column if not exists`, …).

## Running and deploying

- Local: serve the folder statically (e.g. `python3 -m http.server`). It talks to the live Supabase project, so there's no local DB.
- Deploy: pushing `main` to GitHub auto-deploys to Vercel. **SQL and the matching `game.js` must ship together**, because the client depends on the exact RPC signatures and return shapes.
