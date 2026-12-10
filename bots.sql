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
