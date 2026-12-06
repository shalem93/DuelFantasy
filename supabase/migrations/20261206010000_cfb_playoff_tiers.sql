-- 2026 Selection Day CFP board: six tiers, frozen before the first kickoff.
create schema if not exists cfb_tiers_private;
revoke all on schema cfb_tiers_private from public,anon,authenticated;

alter table public.playoff_tiers_tournaments add column if not exists final_player_points jsonb;

create table if not exists cfb_tiers_private.player_board (
  player_id text primary key,
  tier integer not null check (tier between 1 and 6),
  name text not null,
  team text not null,
  projection numeric not null check (projection > 0)
);
insert into cfb_tiers_private.player_board(player_id,tier,name,team,projection) values
 ('cfb-5105849',1,'Devon Dampier','UTAH',86.70),
 ('cfb-4869422',1,'Braden Pegan','UTAH',55.52),
 ('cfb-4773919',1,'Thomas Castellanos','TTU',47.80),
 ('cfb-5121169',1,'Darian Mensah','MIA',44.50),
 ('cfb-4920227',1,'Gio Lopez','WAKE',44.47),
 ('cfb-5079369',1,'CJ Carr','ND',44.23),
 ('cfb-5141367',1,'Bear Bachmeier','BYU',44.17),
 ('cfb-4870906',1,'Arch Manning','TEX',43.96),
 ('cfb-5146735',2,'Charlie Becker','IU',42.79),
 ('cfb-4804878',2,'Cooper Barkate','MIA',39.90),
 ('cfb-5150424',2,'Jordan Faison','ND',39.89),
 ('cfb-5189515',2,'Nolan James Jr.','ND',39.85),
 ('cfb-5153074',2,'Carlos Hernandez','WAKE',38.89),
 ('cfb-5290573',2,'Rasean Jones','BOIS',33.06),
 ('cfb-5279329',2,'Legend Glasker','BYU',32.35),
 ('cfb-5089314',2,'Hank Brown','IOWA',30.19),
 ('cfb-5146712',2,'Dylan Riley','BOIS',30.13),
 ('cfb-4870736',2,'Mark Fletcher Jr.','MIA',29.98),
 ('cfb-5079475',2,'Micah Gilbert','ND',29.15),
 ('cfb-5263766',2,'Craig Dandridge','UGA',28.75),
 ('cfb-5084047',3,'Nate Frazier','UGA',28.62),
 ('cfb-4685268',3,'Raleek Brown','TEX',28.53),
 ('cfb-4921108',3,'DeSean Bishop','TENN',27.93),
 ('cfb-5203476',3,'Daniel Bray','UTAH',27.01),
 ('cfb-5382529',3,'Deuce Lawrence','WAKE',25.94),
 ('cfb-5079613',3,'Emmett Mosley V','TEX',25.92),
 ('cfb-4923295',3,'Kenny Johnson','TTU',24.62),
 ('cfb-5160496',3,'Javian Mallory','MIA',24.24),
 ('cfb-4870842',3,'Vandrevius Jacobs','MIA',23.29),
 ('cfb-5155048',3,'L.J. Phillips Jr.','IOWA',22.85),
 ('cfb-5239156',3,'Jack Foley','WAKE',22.83),
 ('cfb-5132629',3,'Braylon Staley','TENN',22.70),
 ('cfb-4870513',3,'Maddux Madsen','BOIS',22.65),
 ('cfb-5221043',3,'Walker Lyons','BYU',21.82),
 ('cfb-5141634',3,'Steele Pizzella','WAKE',21.57),
 ('cfb-4918126',4,'LJ Martin','BYU',20.94),
 ('cfb-5300856',4,'Tony Diaz','IOWA',20.16),
 ('cfb-5079691',4,'Malcolm Simmons','TTU',20.00),
 ('cfb-5079561',4,'Dwight Phillips Jr.','UGA',19.80),
 ('cfb-5079600',4,'Nick Marsh','IU',18.26),
 ('cfb-4685704',4,'Larry Simmons','UTAH',17.64),
 ('cfb-5158973',4,'Faizon Brandon','TENN',17.54),
 ('cfb-5294293',4,'Javin Gordon','TENN',17.54),
 ('cfb-5147379',4,'Sire Gaines','BOIS',16.86),
 ('cfb-5161011',4,'Jermaine Bishop Jr.','TEX',16.61),
 ('cfb-4870876',4,'Kyler Kasper','BYU',16.39),
 ('cfb-4685401',4,'Josh Hoover','IU',16.29),
 ('cfb-4867887',4,'Terrance Carter Jr.','TTU',16.26),
 ('cfb-5099305',4,'Antonio Meeks','WAKE',16.21),
 ('cfb-5132253',4,'Isiah Canion','UGA',16.16),
 ('cfb-5141391',4,'DaSaahn Brame','TENN',15.92),
 ('cfb-5091725',4,'Lee Beebe Jr.','IU',15.71),
 ('cfb-5173431',4,'Wayshawn Parker','UTAH',14.07),
 ('cfb-5141571',4,'George MacIntyre','TENN',13.38),
 ('cfb-5079492',4,'Micah Hudson','TTU',12.83),
 ('cfb-5218582',5,'Jaden Reddell','UGA',12.42),
 ('cfb-5203606',5,'Derrek Cooper','TEX',12.20),
 ('cfb-5141371',5,'Ethan Barbour','UGA',11.65),
 ('cfb-5121666',5,'Kam Shanks','WAKE',11.47),
 ('cfb-5195481',5,'Radarious Jackson','TENN',11.41),
 ('cfb-5216505',5,'Jamar Searcy','WAKE',11.03),
 ('cfb-5164349',5,'Jerome Bettis Jr.','ND',10.91),
 ('cfb-5141729',5,'Michael Terry III','TEX',10.71),
 ('cfb-5295539',5,'Braeden Jackson','IOWA',9.89),
 ('cfb-5446770',5,'Nick Peal','UGA',9.54),
 ('cfb-4900351',5,'Noah Bennee','UTAH',9.32),
 ('cfb-5138293',5,'Reece Vander Zee','IOWA',9.24),
 ('cfb-4870768',5,'Jaden Greathouse','ND',9.14),
 ('cfb-4870874',5,'Lawson Luckie','UGA',9.09),
 ('cfb-5193580',5,'Cameron Dickey','TTU',9.09),
 ('cfb-5079376',5,'Cam Coleman','TEX',8.96),
 ('cfb-5078453',5,'London Humphreys','UGA',8.69),
 ('cfb-4685464',5,'Tyler Morris','IU',7.90),
 ('cfb-4685516',5,'Shazz Preston','IU',7.84),
 ('cfb-5079591',5,'Jordan Lyle','MIA',7.68),
 ('cfb-5142140',5,'Khobie Martin','IU',7.39),
 ('cfb-5146724',5,'Turbo Richard','IU',7.14),
 ('cfb-5142604',5,'Brock Schott','IU',6.54),
 ('cfb-5079444',5,'Mylan Graham','ND',5.74),
 ('cfb-5160955',5,'Jojo Phillips','BYU',5.67),
 ('cfb-5294263',6,'Byrd Ficklin','UTAH',5.62),
 ('cfb-5218514',6,'Jack Larsen','ND',5.29),
 ('cfb-4870733',6,'Cooper Flanagan','ND',5.21),
 ('cfb-5092200',6,'Preston Rex','BYU',5.21),
 ('cfb-5132652',6,'Ricky Johnson','UTAH',4.96),
 ('cfb-5086448',6,'Kamrean Johnson','WAKE',4.77),
 ('cfb-5211200',6,'Dominick Barry','WAKE',4.74),
 ('cfb-5148821',6,'Hunter Andrews','UTAH',4.54),
 ('cfb-5079335',6,'Chauncey Bowens','UGA',4.23),
 ('cfb-5079679',6,'Ryan Puglisi','UGA',4.10),
 ('cfb-4916941',6,'Coy Eakin','TTU',3.86),
 ('cfb-5164331',6,'Girard Pringle Jr.','MIA',3.72),
 ('cfb-4695195',6,'Jett Carpenter','TTU',3.71),
 ('cfb-5245125',6,'Israel Briggs','MIA',3.57),
 ('cfb-4714341',6,'Ben Ford','BOIS',3.56),
 ('cfb-5210543',6,'Ian Premer','ND',3.44),
 ('cfb-4816104',6,'Michael Masunas','TEX',2.61),
 ('cfb-5212652',6,'Ryan Mosley','UGA',2.52),
 ('cfb-5302868',6,'Romeo Carter','BOIS',2.10),
 ('cfb-5276970',6,'Trevor Gibbs','IU',1.99),
 ('cfb-5245466',6,'Bubba Frazier','ND',1.80),
 ('cfb-5276674',6,'Gavin Mueller','MIA',1.71),
 ('cfb-5382290',6,'Keawe Browne','BOIS',1.71),
 ('cfb-5142597',6,'Thomas Meyer','IOWA',1.63),
 ('cfb-5119233',6,'Dayton Howard','IOWA',1.54),
 ('cfb-5218507',6,'Matt Jeffery','ND',1.35),
 ('cfb-4873456',6,'Addison Ostrenga','IOWA',1.27),
 ('cfb-5157187',6,'Cam Bates','BOIS',1.20),
 ('cfb-5290564',6,'Ashton Rowden','TTU',1.16),
 ('cfb-5159115',6,'Noah Grubbs','ND',0.91)
on conflict (player_id) do nothing;

insert into public.playoff_tiers_tournaments(id,title,season,status,lock_time,entry_count,playoff_round)
values ('cfb-playoffs-2026','CFB Playoff Tiers','2026','open','2026-12-19 01:00:00+00',1000,'full')
on conflict (id) do nothing;

-- Freeze the full field in one write. Weighted sampling is deterministic and
-- caps each bot at two players from one team.
with recursive seeded as (
  select n, 0 tier, '[]'::jsonb picks, array[]::text[] teams
    from generate_series(1,999) n
  union all
  select s.n, s.tier+1,
    s.picks || jsonb_build_array(jsonb_build_object(
      'tier', p.tier, 'player_id',p.player_id,'player_name',p.name,'player_team',p.team)),
    s.teams || p.team
  from seeded s
  cross join lateral (
    select b.* from cfb_tiers_private.player_board b
      where b.tier=s.tier+1 and cardinality(array_positions(s.teams,b.team))<2
      order by -ln(((hashtextextended(b.player_id || ':' || s.n::text,2026) & 2147483647)+1)/2147483649.0)
        / power(b.projection,1.5), b.player_id
      limit 1
  ) p
)
insert into public.playoff_tiers_entries(id,tournament_id,entry_name,picks,is_bot)
select (md5('cfb-playoffs-2026:bot:' || n::text))::uuid,
  'cfb-playoffs-2026', 'CFP Bot #' || n, picks, true
from seeded where tier=6
on conflict (id) do nothing;

create or replace function cfb_tiers_private.protect_entry() returns trigger
language plpgsql security definer set search_path='' as $$
declare uid uuid := auth.uid();
begin
  if auth.role() not in ('authenticated','anon') or auth.role() is null then
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  if not ((tg_op<>'INSERT' and old.tournament_id='cfb-playoffs-2026')
    or (tg_op<>'DELETE' and new.tournament_id='cfb-playoffs-2026')) then
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  if clock_timestamp()>='2026-12-19 01:00:00+00' then
    raise exception 'CFB Playoff Tiers entries are locked';
  end if;
  if tg_op<>'INSERT' and (old.is_bot or uid is null or old.user_id is distinct from uid) then
    raise exception 'Only the entrant can change this lineup';
  end if;
  if tg_op='DELETE' then return old; end if;
  if new.tournament_id<>'cfb-playoffs-2026' or new.is_bot or uid is null or new.user_id is distinct from uid
    or new.rank<>0 or new.total_points<>0 or
    (tg_op='UPDATE' and (old.id<>new.id or old.tournament_id<>new.tournament_id)) then
    raise exception 'Invalid CFB Playoff Tiers entry';
  end if;
  if coalesce(jsonb_typeof(new.picks),'')<>'array' or jsonb_array_length(new.picks)<>6 then
    raise exception 'Pick one player from each of the six tiers';
  end if;
  if (select count(distinct b.tier) from jsonb_to_recordset(new.picks) p(tier int,player_id text,player_name text,player_team text)
    join cfb_tiers_private.player_board b on b.player_id=p.player_id and b.tier=p.tier
      and b.name=p.player_name and b.team=p.player_team)<>6 then
    raise exception 'Pick one player from each of the six tiers';
  end if;
  return new;
end $$;
drop trigger if exists protect_cfb_tiers_entry on public.playoff_tiers_entries;
create trigger protect_cfb_tiers_entry before insert or update or delete on public.playoff_tiers_entries
for each row execute function cfb_tiers_private.protect_entry();

-- The tournament and its Fantasy history payouts are server-owned.
create or replace function cfb_tiers_private.protect_results() returns trigger
language plpgsql set search_path='' as $$
begin
  if auth.role() in ('authenticated','anon') and
     ((tg_op<>'INSERT' and coalesce(to_jsonb(old)->>'tournament_id',to_jsonb(old)->>'id')='cfb-playoffs-2026') or
      (tg_op<>'DELETE' and coalesce(to_jsonb(new)->>'tournament_id',to_jsonb(new)->>'id')='cfb-playoffs-2026')) then
    raise exception 'CFB Playoff Tiers results are managed by the grader';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
drop trigger if exists protect_cfb_tiers_results on public.dfs_tournament_results;
create trigger protect_cfb_tiers_results before insert or update or delete on public.dfs_tournament_results
for each row execute function cfb_tiers_private.protect_results();

create or replace function cfb_tiers_private.protect_tournament() returns trigger
language plpgsql set search_path='' as $$
begin
  if auth.role() in ('authenticated','anon') and
     ((tg_op<>'INSERT' and old.id='cfb-playoffs-2026') or (tg_op<>'DELETE' and new.id='cfb-playoffs-2026')) then
    if tg_op='UPDATE' and new.status in ('locked','live')
       and new.is_settled=false and clock_timestamp()>=old.lock_time
       and (old.status='open' or old.status='locked' or new.status=old.status)
       and (to_jsonb(new)-'status')=(to_jsonb(old)-'status') then return new;
    end if;
    raise exception 'CFB Playoff Tiers tournament is managed by the grader';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
drop trigger if exists protect_cfb_tiers_tournament on public.playoff_tiers_tournaments;
create trigger protect_cfb_tiers_tournament before insert or update or delete on public.playoff_tiers_tournaments
for each row execute function cfb_tiers_private.protect_tournament();

-- A single idempotent transaction publishes all ranks and every human payout.
create or replace function public.finalize_cfb_playoff_tiers(p_events text[], p_points jsonb) returns boolean
language plpgsql security definer set search_path='' as $$
declare t public.playoff_tiers_tournaments; entry_total int; payouts int[]; official_points jsonb;
begin
  if clock_timestamp()<'2027-01-26 00:30:00+00' then return false; end if;
  if p_events is distinct from array['401874295','401874296','401874297','401874298','401874299','401874320',
      '401874342','401874321','401874300','401874301','401874322']::text[]
     or jsonb_typeof(p_points) is distinct from 'object' then return false; end if;
  select * into t from public.playoff_tiers_tournaments where id='cfb-playoffs-2026' for update;
  if not found or t.is_settled then return false; end if;
  select count(*) into entry_total from public.playoff_tiers_entries where tournament_id=t.id;
  if entry_total not between 999 and 10000 or
     (select count(*) from public.playoff_tiers_entries where tournament_id=t.id and is_bot)<>999 then
    raise exception 'Incomplete CFP entry field';
  end if;
  if not exists (select 1 from jsonb_each(p_points) p join cfb_tiers_private.player_board b on b.player_id=p.key
      where jsonb_typeof(p.value)='number' and p.value<>'0'::jsonb) then
    raise exception 'Missing CFP player scores';
  end if;
  select jsonb_object_agg(b.player_id,coalesce(p_points->b.player_id,'0'::jsonb)) into official_points
    from cfb_tiers_private.player_board b;
  with standings as (
    select e.id, coalesce(sum((official_points->>(p->>'player_id'))::numeric),0) points
      from public.playoff_tiers_entries e cross join lateral jsonb_array_elements(e.picks) p
      where e.tournament_id=t.id group by e.id
  ), ranks as (
    select id,points,row_number() over(order by points desc,id)::int place from standings
  )
  update public.playoff_tiers_entries e set total_points=r.points,rank=r.place from ranks r where e.id=r.id;
  if exists(select 1 from public.playoff_tiers_entries where tournament_id=t.id and rank=0) then
    raise exception 'Missing CFP standings';
  end if;
  payouts:=dfs_settlement_private.payout_table(entry_total);
  insert into public.dfs_tournaments(id,title,league,lock_time,is_settled,total_entries)
    values(t.id,t.title,'cfb-playoff-tiers',t.lock_time,true,entry_total)
    on conflict(id) do update set is_settled=true,total_entries=excluded.total_entries;
  insert into public.dfs_tournament_results(tournament_id,user_id,entry_name,lineup_player_ids,lineup_player_names,
    total_points,player_points,rank,rr_delta,is_current_user,is_bot)
  select t.id,e.user_id,e.entry_name || ' · #' || e.rank,
    array(select p->>'player_id' from jsonb_array_elements(e.picks) p order by (p->>'tier')::int),
    array(select p->>'player_name' from jsonb_array_elements(e.picks) p order by (p->>'tier')::int),
    e.total_points,(select jsonb_object_agg(p->>'player_id',official_points->(p->>'player_id')) from jsonb_array_elements(e.picks) p),
    e.rank,payouts[e.rank],true,false
  from public.playoff_tiers_entries e where e.tournament_id=t.id and not e.is_bot and e.user_id is not null
  on conflict(tournament_id,entry_name) do update set
    total_points=excluded.total_points,player_points=excluded.player_points,rank=excluded.rank,rr_delta=excluded.rr_delta;
  update public.playoff_tiers_tournaments set status='settled',is_settled=true,entry_count=entry_total,final_player_points=official_points
    where id=t.id;
  return true;
end $$;
revoke all on function public.finalize_cfb_playoff_tiers(text[],jsonb) from public,anon,authenticated;
grant execute on function public.finalize_cfb_playoff_tiers(text[],jsonb) to service_role;

create or replace function cfb_tiers_private.queue_grading() returns void
language plpgsql security definer set search_path='' as $$
declare token text; gateway text;
begin
  if clock_timestamp()<'2027-01-26 03:00:00+00' or
     not exists(select 1 from public.playoff_tiers_tournaments where id='cfb-playoffs-2026' and not is_settled) then return; end if;
  select decrypted_secret into token from vault.decrypted_secrets where name='bestball_grader_token';
  select decrypted_secret into gateway from vault.decrypted_secrets where name='bestball_grader_gateway_jwt';
  if token is null or gateway is null then return; end if;
  perform net.http_post(
      url:='https://myhyzjfsyfvwmzknjdof.supabase.co/functions/v1/cfb-tiers-grading',
      headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||gateway,'x-bestball-job-token',token),
      body:='{}'::jsonb,timeout_milliseconds:=65000);
end $$;
revoke all on all functions in schema cfb_tiers_private from public,anon,authenticated;
select cron.schedule('cfb-tiers-grading','*/5 * * * *','select cfb_tiers_private.queue_grading()');
select pg_notify('pgrst','reload schema');
