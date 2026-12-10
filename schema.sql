-- COPYCAT! v5: live knockout rounds with typed answers.
-- Supabase > SQL Editor > paste ALL of this > Run. (Running it again resets everything.)
-- A new game starts every 2 minutes for everyone: 20s lobby, then 5 questions (12s to type, 6s reveal).
-- Type the same answer as anyone else (or an obvious answer a house cat already took) and you both go BOOM.

drop table if exists public.bot_answers, public.answers, public.entrants, public.questions, public.cat_secrets, public.cats,
  public.player_keys, public.players, public.tools cascade;
drop function if exists public.play(uuid,text,text,int,text);
drop function if exists public.pounce(uuid,uuid,text);
drop function if exists public.leaderboard(int);
drop function if exists public.top(int);
drop function if exists public.server_now();
drop function if exists public.enter(uuid,text,int);
drop function if exists public.answer(uuid,bigint,int,text);
drop function if exists public.game_state(bigint);
drop function if exists public.hall();
drop function if exists public.norm(text);

create table public.players (id uuid primary key default gen_random_uuid(), name text not null, skin int not null default 0, created_at timestamptz default now());
create table public.player_keys (key_hash text primary key, player_id uuid not null references public.players(id) on delete cascade);
create table public.questions (set_id int, q int, text text not null, obvious text[] not null default '{}', primary key (set_id, q));
create table public.entrants (match bigint, player_id uuid references public.players(id) on delete cascade, name text not null, skin int not null default 0,
  joined_at timestamptz default clock_timestamp(), primary key (match, player_id));
create table public.answers (match bigint, q int, player_id uuid references public.players(id) on delete cascade, raw text not null, norm text not null,
  at timestamptz default clock_timestamp(), primary key (match, q, player_id));

alter table public.players enable row level security;
alter table public.player_keys enable row level security;
alter table public.questions enable row level security;
alter table public.entrants enable row level security;
alter table public.answers enable row level security;   -- locked: answers only come out through game_state() after time is up
create policy "read questions" on public.questions for select to anon, authenticated using (true);
create policy "read entrants" on public.entrants for select to anon, authenticated using (true);
revoke all on public.players, public.player_keys, public.questions, public.entrants, public.answers from anon, authenticated;
grant select on public.questions, public.entrants to anon, authenticated;

-- "The Figma!" -> "figma", "Cats" -> "cat"
create or replace function public.norm(t text) returns text language sql immutable as $$
  select case when length(x) > 3 and right(x,1) = 's' and right(x,2) <> 'ss' then left(x, length(x)-1) else x end
  from (select regexp_replace(regexp_replace(lower(trim(coalesce(t,''))), '^(the|a|an) ', ''), '[^[:alnum:]]+', '', 'g') x) y $$;

create or replace function public.server_now() returns double precision language sql stable as $$
  select extract(epoch from clock_timestamp())::double precision $$;

-- Join the current game (or the next one if this one already started).
create or replace function public.enter(p_key uuid, p_name text, p_skin int)
returns json language plpgsql security definer set search_path = '' as $$
declare h text; pid uuid; n text := trim(regexp_replace(left(coalesce(p_name,''),16), '[[:cntrl:]<>]', '', 'g'));
  sk int := greatest(0, least(7, coalesce(p_skin,0))); now_s double precision := extract(epoch from clock_timestamp()); m bigint;
begin
  if p_key is null then raise exception 'Missing key'; end if;
  if n = '' then raise exception 'Your cat needs a name'; end if;
  h := encode(sha256(convert_to(p_key::text,'UTF8')),'hex');
  perform pg_advisory_xact_lock(hashtext(h));
  select player_id into pid from public.player_keys where key_hash = h;
  if pid is null then
    insert into public.players(name,skin) values (n,sk) returning id into pid;
    insert into public.player_keys values (h,pid);
  else update public.players set name=n, skin=sk where id=pid; end if;
  m := floor(now_s/120)::bigint;
  if now_s - m*120 >= 20 then m := m + 1; end if;      -- lobby closed: you're in the next game
  insert into public.entrants(match,player_id,name,skin) values (m,pid,n,sk)
    on conflict (match,player_id) do update set name=excluded.name, skin=excluded.skin;
  return json_build_object('match', m, 'player_id', pid, 'now', extract(epoch from clock_timestamp()));
end $$;

-- Alive after question q = answered q with an answer nobody else (and no house cat) gave.
create or replace function public.answer(p_key uuid, p_match bigint, p_q int, p_text text)
returns json language plpgsql security definer set search_path = '' as $$
declare pid uuid; now_s double precision := extract(epoch from clock_timestamp()); st double precision; nm text;
begin
  select player_id into pid from public.player_keys where key_hash = encode(sha256(convert_to(p_key::text,'UTF8')),'hex');
  if pid is null then raise exception 'Join first'; end if;
  if p_q < 0 or p_q > 4 then raise exception 'No such question'; end if;
  st := p_match*120 + 20 + p_q*18;
  if now_s < st then raise exception 'Not yet!'; end if;
  if now_s > st + 12.5 then raise exception 'Too late! Time is up'; end if;
  if not exists (select 1 from public.entrants where match=p_match and player_id=pid) then raise exception 'You are not in this game'; end if;
  if p_q > 0 and not exists (
      select 1 from public.answers a join public.questions qq on qq.set_id = (p_match % 2)::int and qq.q = a.q
      where a.match=p_match and a.q=p_q-1 and a.player_id=pid and not (a.norm = any(qq.obvious))
        and (select count(*) from public.answers b where b.match=a.match and b.q=a.q and b.norm=a.norm) = 1)
    then raise exception 'Your cat already exploded this game'; end if;
  nm := public.norm(p_text);
  if nm = '' then raise exception 'Type a real answer!'; end if;
  insert into public.answers(match,q,player_id,raw,norm) values (p_match,p_q,pid,left(trim(regexp_replace(p_text,'[[:cntrl:]<>]','','g')),30),nm)
    on conflict (match,q,player_id) do update set raw=excluded.raw, norm=excluded.norm, at=clock_timestamp();
  return json_build_object('ok', true);
end $$;

-- Everything a screen needs. Answers are only shown once that question's time is up.
create or replace function public.game_state(p_match bigint)
returns json language sql stable security definer set search_path = '' as $$
  with t as (select extract(epoch from clock_timestamp()) now_s),
  qs as (select q.q, q.text, q.obvious, p_match*120 + 20 + q.q*18 st from public.questions q where q.set_id = (p_match % 2)::int),
  rev as (select a.q, a.player_id, e.name, e.skin, a.raw, a.norm,
            (a.norm = any(qs.obvious)) house,
            count(*) over (partition by a.q, a.norm) same
          from public.answers a join qs on qs.q = a.q join public.entrants e on e.match=a.match and e.player_id=a.player_id, t
          where a.match = p_match and t.now_s >= qs.st + 12.5)
  select json_build_object(
    'now', (select now_s from t), 'match', p_match,
    'questions', (select json_agg(json_build_object('q',q,'text',text,'start',st) order by q) from qs),
    'entrants', (select coalesce(json_agg(json_build_object('player_id',player_id,'name',name,'skin',skin) order by joined_at),'[]') from public.entrants where match=p_match),
    'answered', (select coalesce(json_object_agg(q, c),'{}') from (select a.q, count(*) c from public.answers a where a.match=p_match group by a.q) z),
    'reveals', (select coalesce(json_agg(json_build_object('q',q,'player_id',player_id,'name',name,'skin',skin,'answer',raw,'norm',norm,'house',house,'same',same) order by q, norm),'[]') from rev)
  ) $$;

-- Recent winners: whoever lasted longest in each finished game.
create or replace function public.hall()
returns table(match bigint, name text, skin int, rounds int) language sql stable security definer set search_path = '' as $$
  with ok as (
    select a.match, a.q, a.player_id from public.answers a
    join public.questions qq on qq.set_id = (a.match % 2)::int and qq.q = a.q
    where a.match < floor(extract(epoch from clock_timestamp())/120) - 0
      and not (a.norm = any(qq.obvious))
      and (select count(*) from public.answers b where b.match=a.match and b.q=a.q and b.norm=a.norm) = 1),
  best as (select ok.match, max(ok.q) mq from ok group by ok.match)
  select ok.match, e.name, e.skin, (ok.q + 1)::int from ok join best on best.match=ok.match and best.mq=ok.q
    join public.entrants e on e.match=ok.match and e.player_id=ok.player_id
  order by ok.match desc, e.name limit 8 $$;

revoke all on function public.enter(uuid,text,int), public.answer(uuid,bigint,int,text), public.game_state(bigint), public.hall() from public;
grant execute on function public.server_now(), public.enter(uuid,text,int), public.answer(uuid,bigint,int,text), public.game_state(bigint), public.hall(), public.norm(text) to anon, authenticated;

-- Questions get narrower every round, so it gets harder and harder to be original.
-- "obvious" = answers the house cats already took (normalised: lowercase, no spaces/punctuation, no plural s).
insert into public.questions(set_id,q,text,obvious) values
(0,0,'Name any app or tech tool', '{chatgpt,google,whatsapp,instagram,github,figma}'),
(0,1,'Name a programming language', '{python,javascript,java}'),
(0,2,'Name a Singapore hawker food', '{chickenrice,laksa}'),
(0,3,'Name a colour', '{red,blue}'),
(0,4,'Pick a number from 1 to 10', '{7}'),
(1,0,'Name an animal', '{cat,dog,lion}'),
(1,1,'Name a fruit', '{apple,banana}'),
(1,2,'Name a country', '{singapore,japan}'),
(1,3,'Name a day of the week', '{friday}'),
(1,4,'Pick a number from 1 to 5', '{3}');

do $$ begin alter publication supabase_realtime add table public.entrants; exception when duplicate_object then null; end $$;

-- ===== bots (same as bots.sql) =====
-- COPYCAT! bot players. Safe to run on top of schema.sql: it does NOT wipe anything.
-- 4 bot cats join every game, wander into the lobby over time, and type answers (some obvious, some original).
alter table public.players add column if not exists bot boolean not null default false;

insert into public.players(id,name,skin,bot) values
('b0000000-0000-0000-0000-000000000001','Mochi',0,true),('b0000000-0000-0000-0000-000000000002','Kai',1,true),
('b0000000-0000-0000-0000-000000000003','Boba',2,true),('b0000000-0000-0000-0000-000000000004','Luna',3,true),
('b0000000-0000-0000-0000-000000000005','Tofu',4,true),('b0000000-0000-0000-0000-000000000006','Ziggy',5,true),
('b0000000-0000-0000-0000-000000000007','Pixel',6,true),('b0000000-0000-0000-0000-000000000008','Nori',7,true),
('b0000000-0000-0000-0000-000000000009','Mango',0,true),('b0000000-0000-0000-0000-00000000000a','Biscuit',2,true),
('b0000000-0000-0000-0000-00000000000b','Pepper',5,true),('b0000000-0000-0000-0000-00000000000c','Sushi',6,true)
on conflict (id) do nothing;

create table if not exists public.bot_answers (set_id int, q int, answers text[] not null, primary key (set_id,q));
alter table public.bot_answers enable row level security;
revoke all on public.bot_answers from anon, authenticated;
insert into public.bot_answers values
(0,0,'{ChatGPT,Notion,Slack,Discord,Canva,Excel,Telegram,Spotify,Figma,Zoom,Duolingo,Grab}'),
(0,1,'{Python,JavaScript,Rust,Go,Java,C++,Ruby,Kotlin,Swift,PHP,Haskell,Lua}'),
(0,2,'{Chicken rice,Laksa,Nasi lemak,Char kway teow,Satay,Prata,Bak kut teh,Carrot cake,Hokkien mee,Popiah}'),
(0,3,'{Red,Blue,Green,Purple,Yellow,Orange,Pink,Teal,Black,Gold}'),
(0,4,'{7,3,8,4,1,9,5,2,6,10}'),
(1,0,'{Cat,Dog,Lion,Otter,Penguin,Capybara,Panda,Sloth,Giraffe,Octopus,Axolotl,Fox}'),
(1,1,'{Apple,Banana,Mango,Durian,Kiwi,Grape,Lychee,Dragonfruit,Pear,Papaya}'),
(1,2,'{Singapore,Japan,Korea,France,Iceland,Peru,Brazil,Kenya,Italy,Canada}'),
(1,3,'{Friday,Saturday,Monday,Sunday,Wednesday,Tuesday,Thursday}'),
(1,4,'{3,1,5,2,4}')
on conflict (set_id,q) do update set answers = excluded.answers;

-- game_state now also brings the bots to life for any game someone is watching.
create or replace function public.game_state(p_match bigint)
returns json language plpgsql volatile security definer set search_path = '' as $$
declare now_s double precision := extract(epoch from clock_timestamp()); cur bigint := floor(now_s/120)::bigint;
  qr record; br record; pool text[]; pick text; res json;
begin
  if p_match between cur - 1 and cur + 1 then
    -- 4 bots per game, each strolling into the lobby at its own moment
    insert into public.entrants(match,player_id,name,skin,joined_at)
    select p_match, p.id, p.name, p.skin, to_timestamp(p_match*120 - 50 + (('x'||substr(md5(p_match::text||p.id::text),1,6))::bit(24)::int % 65))
    from public.players p where p.bot order by md5(p_match::text||p.id::text) limit 4
    on conflict do nothing;
    -- bots answer each question as it opens, if they are still alive
    for qr in select qq.q, p_match*120 + 20 + qq.q*18 st, ba.answers from public.questions qq
             join public.bot_answers ba on ba.set_id = qq.set_id and ba.q = qq.q
             where qq.set_id = (p_match % 2)::int and now_s >= p_match*120 + 20 + qq.q*18 + 1 order by qq.q loop
      for br in select e.player_id from public.entrants e join public.players p on p.id = e.player_id and p.bot where e.match = p_match loop
        if qr.q > 0 and not exists (
            select 1 from public.answers a join public.questions qq on qq.set_id = (p_match % 2)::int and qq.q = a.q
            where a.match=p_match and a.q=qr.q-1 and a.player_id=br.player_id and not (a.norm = any(qq.obvious))
              and (select count(*) from public.answers c where c.match=a.match and c.q=a.q and c.norm=a.norm) = 1) then continue; end if;
        pool := qr.answers;
        pick := pool[1 + (('x'||substr(md5(p_match::text||br.player_id::text||qr.q::text),1,6))::bit(24)::int % array_length(pool,1))];
        insert into public.answers(match,q,player_id,raw,norm,at) values (p_match,qr.q,br.player_id,pick,public.norm(pick),clock_timestamp())
          on conflict do nothing;
      end loop;
    end loop;
  end if;

  with qs as (select qq.q, qq.text, qq.obvious, p_match*120 + 20 + qq.q*18 st from public.questions qq where qq.set_id = (p_match % 2)::int),
  ents as (select e.*, p.bot from public.entrants e join public.players p on p.id=e.player_id where e.match=p_match and e.joined_at <= clock_timestamp()),
  rev as (select a.q, a.player_id, e.name, e.skin, e.bot, a.raw, a.norm, (a.norm = any(qs.obvious)) house,
            count(*) over (partition by a.q, a.norm) same
          from public.answers a join qs on qs.q = a.q join ents e on e.player_id=a.player_id
          where a.match = p_match and now_s >= qs.st + 12.5)
  select json_build_object(
    'now', extract(epoch from clock_timestamp()), 'match', p_match,
    'questions', (select json_agg(json_build_object('q',q,'text',text,'start',st) order by q) from qs),
    'entrants', (select coalesce(json_agg(json_build_object('player_id',player_id,'name',name,'skin',skin,'bot',bot) order by joined_at),'[]') from ents),
    'answered', (select coalesce(json_object_agg(z.q, z.c),'{}') from (select a.q, count(*) c from public.answers a where a.match=p_match group by a.q) z),
    'reveals', (select coalesce(json_agg(json_build_object('q',q,'player_id',player_id,'name',name,'skin',skin,'bot',bot,'answer',raw,'norm',norm,'house',house,'same',same) order by q, norm),'[]') from rev)
  ) into res;
  return res;
end $$;
grant execute on function public.game_state(bigint) to anon, authenticated;

-- Hall of fame: real players only.
create or replace function public.hall()
returns table(match bigint, name text, skin int, rounds int) language sql stable security definer set search_path = '' as $$
  with ok as (
    select a.match, a.q, a.player_id from public.answers a
    join public.questions qq on qq.set_id = (a.match % 2)::int and qq.q = a.q
    where a.match < floor(extract(epoch from clock_timestamp())/120)
      and not (a.norm = any(qq.obvious))
      and (select count(*) from public.answers b where b.match=a.match and b.q=a.q and b.norm=a.norm) = 1),
  best as (select ok.match, max(ok.q) mq from ok group by ok.match)
  select ok.match, e.name, e.skin, (ok.q + 1)::int from ok join best on best.match=ok.match and best.mq=ok.q
    join public.entrants e on e.match=ok.match and e.player_id=ok.player_id
    join public.players p on p.id = ok.player_id and not p.bot
  order by ok.match desc, e.name limit 8 $$;
