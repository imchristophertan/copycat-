-- COPYCAT! instant games: nobody waits more than 10 seconds. Safe to run on top of schema.sql, wipes nothing.
-- Supabase > SQL Editor > paste ALL of this > Run. Deploy the matching game.js at the same time.
--
-- Games no longer run on a fixed 2-minute clock. A match id is now the epoch second its first question opens.
-- Press PLAY: if a lobby is open (starting in >= 1.5s) you join it, otherwise a new game starts in 10s.
-- Several games can run at once. Timing per game is unchanged: 5 questions x 18s (12.5s to type, 5.5s reveal).

-- Join the open lobby, or start a new game 10 seconds from now.
create or replace function public.enter(p_key uuid, p_name text, p_skin int)
returns json language plpgsql security definer set search_path = '' as $$
declare h text; pid uuid; n text := trim(regexp_replace(left(coalesce(p_name,''),16), '[[:cntrl:]<>]', '', 'g'));
  sk int := greatest(0, least(7, coalesce(p_skin,0))); now_s double precision; m bigint;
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
  perform pg_advisory_xact_lock(hashtext('copycat-lobby'));   -- one lobby at a time, no matter how many press PLAY together
  now_s := extract(epoch from clock_timestamp());
  select max(e.match) into m from public.entrants e where e.match >= now_s + 1.5 and e.match <= now_s + 10;
  if m is null then m := floor(now_s)::bigint + 10; end if;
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
  st := p_match + p_q*18;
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

-- Everything a screen needs, and it brings the bots to life for games real cats are in.
create or replace function public.game_state(p_match bigint)
returns json language plpgsql volatile security definer set search_path = '' as $$
declare now_s double precision := extract(epoch from clock_timestamp());
  qr record; br record; pool text[]; pick text; res json;
begin
  if p_match between now_s - 120 and now_s + 11 and exists (
      select 1 from public.entrants e join public.players p on p.id = e.player_id and not p.bot where e.match = p_match) then
    -- 4 bots per game, strolling into the 10s lobby one after another
    insert into public.entrants(match,player_id,name,skin,joined_at)
    select p_match, x.id, x.name, x.skin, to_timestamp(p_match - 9 + (x.rn - 1)*2 + (('x'||substr(md5(p_match::text||x.id::text),1,6))::bit(24)::int % 2))
    from (select p.id, p.name, p.skin, row_number() over (order by md5(p_match::text||p.id::text)) rn from public.players p where p.bot) x where x.rn <= 4
    on conflict do nothing;
    -- bots answer each question as it opens, if they are still alive
    for qr in select qq.q, p_match + qq.q*18 st, ba.answers from public.questions qq
             join public.bot_answers ba on ba.set_id = qq.set_id and ba.q = qq.q
             where qq.set_id = (p_match % 2)::int and now_s >= p_match + qq.q*18 + 1 order by qq.q loop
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

  with qs as (select qq.q, qq.text, qq.obvious, p_match + qq.q*18 st from public.questions qq where qq.set_id = (p_match % 2)::int),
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

-- The home screen: the lobby that is open right now, or {match: null} if none.
create or replace function public.lobby_state()
returns json language plpgsql volatile security definer set search_path = '' as $$
declare now_s double precision := extract(epoch from clock_timestamp()); m bigint;
begin
  select max(e.match) into m from public.entrants e where e.match > now_s and e.match <= now_s + 11;
  if m is null then return json_build_object('now', extract(epoch from clock_timestamp()), 'match', null); end if;
  return public.game_state(m);
end $$;

-- Hall of fame: real players only, finished games only.
create or replace function public.hall()
returns table(match bigint, name text, skin int, rounds int) language sql stable security definer set search_path = '' as $$
  with ok as (
    select a.match, a.q, a.player_id from public.answers a
    join public.questions qq on qq.set_id = (a.match % 2)::int and qq.q = a.q
    where a.match + 90 <= extract(epoch from clock_timestamp())
      and not (a.norm = any(qq.obvious))
      and (select count(*) from public.answers b where b.match=a.match and b.q=a.q and b.norm=a.norm) = 1),
  best as (select ok.match, max(ok.q) mq from ok group by ok.match)
  select ok.match, e.name, e.skin, (ok.q + 1)::int from ok join best on best.match=ok.match and best.mq=ok.q
    join public.entrants e on e.match=ok.match and e.player_id=ok.player_id
    join public.players p on p.id = ok.player_id and not p.bot
  order by ok.match desc, e.name limit 8 $$;

revoke all on function public.lobby_state() from public;
grant execute on function public.enter(uuid,text,int), public.answer(uuid,bigint,int,text), public.game_state(bigint),
  public.lobby_state(), public.hall() to anon, authenticated;
