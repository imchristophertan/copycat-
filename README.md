# COPYCAT!
Pick a tech tool nobody else here will pick. If someone matches you, you both go BOOM.

A live party game built at Supabase Builder Day Singapore. Plain HTML/CSS/JS + Supabase.

- `schema.sql`: tools list, public `cats`, locked `cat_secrets` (RLS, no policies), and the
  security-definer functions `play()` and `pounce()` that decide every match one at a time.
- Supabase Realtime on `cats` pushes every join and explosion to every screen; a 10s refresh is the safety net.
- Six labelled house cats (bots) guard ChatGPT, GitHub, Figma, Cursor, Claude and Supabase.
