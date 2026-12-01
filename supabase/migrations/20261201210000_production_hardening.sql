-- Production hardening migration.
-- Additive and idempotent; preserves repeated bets and existing identifiers.

alter table public.games
  add column if not exists odds_source text,
  add column if not exists odds_fetched_at timestamptz;

alter table public.bets
  add column if not exists created_at timestamptz not null default now(),
  add column if not exists settled_at timestamptz;

create or replace function public.set_bet_settled_at()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.status = 'pending' and new.status <> 'pending' and new.settled_at is null then
    new.settled_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists bets_set_settled_at on public.bets;
create trigger bets_set_settled_at
before update of status on public.bets
for each row execute function public.set_bet_settled_at();

update public.bets b
set settled_at = coalesce(g.finished_at, now())
from public.games g
where b.game_id = g.id
  and b.status <> 'pending'
  and b.settled_at is null;

update public.bets
set settled_at = now()
where status <> 'pending'
  and settled_at is null;

-- Restrict profile rows to the authenticated owner. Leaderboards use guarded RPCs.
drop policy if exists profiles_read on public.profiles;
drop policy if exists profiles_read_own on public.profiles;
create policy profiles_read_own
  on public.profiles for select to authenticated
  using (id = (select auth.uid()));
revoke select on table public.profiles from public, anon;
grant select on table public.profiles to authenticated;

-- Append-only balance ledger. A trigger records every balance mutation in the
-- same PostgreSQL transaction as the balance update, including legacy RPC paths.
create table if not exists public.transactions (
  id bigserial primary key,
  user_id uuid not null,
  transaction_type text not null default 'balance_change',
  amount numeric(14,2) not null,
  balance_before numeric(14,2) not null,
  balance_after numeric(14,2) not null,
  reference_id text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists transactions_user_created_idx
  on public.transactions(user_id, created_at desc);
create index if not exists transactions_reference_idx
  on public.transactions(reference_id)
  where reference_id is not null;

alter table public.transactions enable row level security;
drop policy if exists transactions_read_own on public.transactions;
create policy transactions_read_own
  on public.transactions for select to authenticated
  using (user_id = (select auth.uid()));
revoke all on table public.transactions from public, anon;
grant select on table public.transactions to authenticated;
revoke all on sequence public.transactions_id_seq from public, anon, authenticated;

create or replace function public.record_profile_balance_transaction()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_before numeric(14,2);
  v_after numeric(14,2);
  v_type text;
  v_reference text;
begin
  if tg_op = 'INSERT' then
    v_before := 0;
    v_after := coalesce(new.balance, 0);
  else
    if new.balance is not distinct from old.balance then
      return new;
    end if;
    v_before := coalesce(old.balance, 0);
    v_after := coalesce(new.balance, 0);
  end if;

  v_type := coalesce(nullif(current_setting('app.transaction_type', true), ''), 'balance_change');
  v_reference := nullif(current_setting('app.transaction_reference_id', true), '');

  insert into public.transactions(
    user_id, transaction_type, amount, balance_before, balance_after,
    reference_id, metadata
  ) values (
    new.id, v_type, v_after - v_before, v_before, v_after,
    v_reference,
    jsonb_build_object(
      'source', 'profiles_balance_trigger',
      'operation', tg_op,
      'transaction_id', txid_current()
    )
  );
  return new;
end;
$$;

drop trigger if exists profiles_balance_ledger on public.profiles;
create trigger profiles_balance_ledger
after insert or update of balance on public.profiles
for each row execute function public.record_profile_balance_transaction();

-- Tag bet-related balance movements without rewriting every legacy RPC.
create or replace function public.annotate_bet_balance_transaction()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
  v_bet_id bigint;
  v_type text;
  v_sign text;
  v_allowed_types text[];
begin
  if tg_table_name = 'bets' then
    if tg_op = 'INSERT' then
      v_user_id := new.user_id;
      v_bet_id := new.id;
      v_type := case when new.market_id is not null then 'market_bet_stake' else 'bet_stake' end;
      v_sign := 'negative';
      v_allowed_types := array['balance_change'];
    elsif tg_op = 'UPDATE' then
      v_user_id := new.user_id;
      v_bet_id := new.id;
      if new.bet_amount is distinct from old.bet_amount then
        v_type := 'bet_edit_adjustment';
        v_sign := 'any';
      elsif new.status is distinct from old.status and new.status = 'won' then
        v_type := 'bet_win_credit';
        v_sign := 'positive';
      elsif new.status is distinct from old.status and new.status in ('void','cancelled') then
        v_type := 'bet_refund';
        v_sign := 'positive';
      else
        perform set_config('app.transaction_type','balance_change',true);
        perform set_config('app.transaction_reference_id','',true);
        return new;
      end if;
      v_allowed_types := array['balance_change'];
    else
      return old;
    end if;
  else
    select b.user_id into v_user_id
    from public.bets b
    where b.id = new.bet_id;
    v_bet_id := new.bet_id;
    v_type := 'parlay_stake';
    v_sign := 'negative';
    v_allowed_types := array['balance_change','bet_stake','market_bet_stake'];
  end if;

  perform set_config('app.transaction_type',v_type,true);
  perform set_config('app.transaction_reference_id',coalesce(v_bet_id::text,''),true);

  if v_user_id is not null then
    with candidate as (
      select t.id
      from public.transactions t
      where t.user_id = v_user_id
        and t.metadata->>'transaction_id' = txid_current()::text
        and t.transaction_type = any(v_allowed_types)
        and (v_sign <> 'negative' or t.amount < 0)
        and (v_sign <> 'positive' or t.amount > 0)
      order by t.id desc
      limit 1
    )
    update public.transactions t
    set transaction_type = v_type, reference_id = v_bet_id::text
    from candidate c
    where t.id = c.id;
  end if;
  return new;
end;
$$;

drop trigger if exists bets_balance_context on public.bets;
create trigger bets_balance_context
after insert or update of status,bet_amount on public.bets
for each row execute function public.annotate_bet_balance_transaction();

drop trigger if exists bet_items_balance_context on public.bet_items;
create trigger bet_items_balance_context
after insert on public.bet_items
for each row execute function public.annotate_bet_balance_transaction();

-- Tag tournament entry fees, refunds and prize credits in the same ledger.
create or replace function public.annotate_tournament_balance_transaction()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
  v_tournament_id uuid;
  v_type text;
  v_sign text;
begin
  if tg_op='INSERT' then
    v_user_id:=new.user_id;
    v_tournament_id:=new.tournament_id;
    v_type:='tournament_entry';
    v_sign:='negative';
    if coalesce(new.entry_fee_paid,0)<=0 then
      perform set_config('app.transaction_type','balance_change',true);
      perform set_config('app.transaction_reference_id','',true);
      return new;
    end if;
  elsif tg_op='DELETE' then
    v_user_id:=old.user_id;
    v_tournament_id:=old.tournament_id;
    v_type:='tournament_refund';
    v_sign:='positive';
  else
    v_user_id:=new.user_id;
    v_tournament_id:=new.tournament_id;
    if new.prize_paid is distinct from old.prize_paid and new.prize_paid>old.prize_paid then
      v_type:='tournament_payout';
      v_sign:='positive';
    elsif new.entry_fee_paid is distinct from old.entry_fee_paid and new.entry_fee_paid<old.entry_fee_paid then
      v_type:='tournament_refund';
      v_sign:='positive';
    else
      perform set_config('app.transaction_type','balance_change',true);
      perform set_config('app.transaction_reference_id','',true);
      return new;
    end if;
  end if;

  perform set_config('app.transaction_type',v_type,true);
  perform set_config('app.transaction_reference_id',coalesce(v_tournament_id::text,''),true);
  with candidate as (
    select t.id
    from public.transactions t
    where t.user_id=v_user_id
      and t.metadata->>'transaction_id'=txid_current()::text
      and t.transaction_type='balance_change'
      and ((v_sign='negative' and t.amount<0) or (v_sign='positive' and t.amount>0))
    order by t.id desc
    limit 1
  )
  update public.transactions t
  set transaction_type=v_type,reference_id=v_tournament_id::text
  from candidate c
  where t.id=c.id;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists tournament_participants_balance_context on public.tournament_participants;
create trigger tournament_participants_balance_context
after insert or update or delete on public.tournament_participants
for each row execute function public.annotate_tournament_balance_transaction();

revoke all on function public.record_profile_balance_transaction() from public, anon, authenticated;
revoke all on function public.annotate_bet_balance_transaction() from public, anon, authenticated;
revoke all on function public.annotate_tournament_balance_transaction() from public, anon, authenticated;
revoke all on function public.winner_team_match_key(text) from public, anon;
grant execute on function public.winner_team_match_key(text) to authenticated;
revoke all on function public.set_bet_settled_at() from public, anon, authenticated;

-- Canonical team matching shared by 1X2 and Winner's additional markets.
create or replace function public.winner_team_match_key(p_name text)
returns text
language sql
immutable
parallel safe
set search_path = public
as $$
  with normalized as (
    select regexp_replace(
      translate(lower(coalesce(p_name,'')),
        'áàäâãåæçéèëêíìïîñóòöôõøúùüûýÿß',
        'aaaaaaaceeeeiiiinoooooouuuuyys'),
      '[^a-z0-9א-ת]', '', 'g'
    ) as k
  )
  select case
    when k in ('לאסק','לאסקלינץ','lask','lasklinz') then 'lask'
    when k in ('בודוגלימט','בודו','גלימט','bodoglimt','fkbodoglimt','bodo','glimt') then 'bodoglimt'
    when k in ('פסוואיינדהובן','פסו','psv','psveindhoven','איינדהובן') then 'psv'
    when k in ('ריאלמדריד','ריאל','realmadrid','real') then 'realmadrid'
    when k in ('רבלייפציג','לייפציג','rbleipzig','rasenballsportleipzig') then 'rbleipzig'
    when k in ('לאנס','lens') then 'lens'
    when k in ('סלובןברטיסלבה','סלובן','slovanbratislava','slovan') then 'slovanbratislava'
    when k in ('בטיס','ריאלבטיס','realbetis','betis') then 'betis'
    when k in ('סבאחבאקו','סבאח','sabafc','sabahfc','sabahbaku') then 'sabahfc'
    when k in ('שחטארדונצק','שחטארדונייצק','שחטאר','shakhtardonetsk','shakhtar') then 'shakhtardonetsk'
    when k in ('פנרבחצה','fenerbahce') then 'fenerbahce'
    when k in ('ליל','lille') then 'lille'
    when k in ('באיירןמינכן','באיירן','ביירןמינכן','bayernmunich','bayern') then 'bayernmunich'
    when k in ('פריזסןזמן','פריזסןזרמן','פאריססןזרמן','פריז','פאריס','psg','parissaintgermain') then 'psg'
    when k in ('רומא','asroma','roma') then 'asroma'
    when k in ('מכביפתחתקווה','מכביפתחתקוה','maccabipetachtikva') then 'maccabipetachtikva'
    when k in ('הפועלתלאביב','hapoeltelaviv') then 'hapoeltelaviv'
    when k in ('לבאנטה','levante') then 'levante'
    when k in ('ראסינגסנטנדר','ראסינגדהסנטנדר','racingsantander','racingdesantander') then 'racingsantander'
    when k in ('לידס','לידסיונייטד','leeds','leedsunited') then 'leedsunited'
    when k in ('קובנטרי','coventry') then 'coventry'
    when k in ('ראיווייקאנו','ראיוויקאנו','rayovallecano','rayo') then 'rayovallecano'
    when k in ('הפועלרמתגן','hapramatgan') then 'hapoelramatgan'
    when k in ('עירוניקרייתשמונה','עירוניקריתשמונה','kiryatshmona') then 'kiryatshmona'
    when k in ('מכבתלאביב','מכביתלאביב','maccabitelaviv') then 'maccabitelaviv'
    when k in ('הפועלפתחתקווה','הפועלפתחתקוה','hapoelpetachtikva') then 'hapoelpetachtikva'
    when k in ('hbeersheva','hapoelbeersheva','hapoelbeershevafc','hapoelbeersheva','הפועלבארשבע','בארשבע') then 'hapoelbeersheva'
    when k in ('sakhnin','bneisakhnin','ihudbneisakhnin','ihoudbneisakhnin','בנסכנין','בניסכנין') then 'bneisakhnin'
    when k in ('netanya','maccabinetanya','maccabinetanyafc','מכבינתניה','נתניה') then 'maccabinetanya'
    when k in ('hull','hullcity','האל','האלסיטי') then 'hullcity'
    when k in ('aek','aekathens','אאקאתונה','אאקאתינא') then 'aekathens'
    when k in ('clubbrugge','clubbruggekv','קלאברוז','קלאברוזקב') then 'clubbrugge'
    when k in ('depacoruna','deportivolacoruna','deportivodelacoruna','depor','דפורטיבולהקורוניה') then 'deportivolacoruna'
    when k in ('feyenoord','פיינורד') then 'feyenoord'
    when k in ('galatasaray','גלאטסראיי','גלאטסראי') then 'galatasaray'
    when k in ('napoli','נאפולי') then 'napoli'
    when k in ('sabahbaku','sabahfc','סבאחבאקו') then 'sabahfc'
    when k in ('slaviaprague','slaviapraha','סלביהפראג') then 'slaviaprague'
    when k in ('sportingcp','sportinglisbon','ספורטינגליסבון') then 'sportingcp'
    when k in ('viking','vikingfk','ויקינג') then 'viking'
    else k
  end
  from normalized
$$;

-- Import 1X2 only when exactly one upcoming fixture matches both teams and kickoff.
create or replace function public.import_winner_odds(p_matches jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  item jsonb;
  v_home text;
  v_away text;
  v_home_key text;
  v_away_key text;
  v_kickoff timestamptz;
  v_home_odds numeric;
  v_draw_odds numeric;
  v_away_odds numeric;
  v_game_id bigint;
  v_candidates integer;
  v_updated integer := 0;
  v_rows integer := 0;
  v_received integer := 0;
  v_valid integer := 0;
  v_matched integer := 0;
  v_unmatched integer := 0;
  v_unmatched_samples jsonb := '[]'::jsonb;
begin
  if not public.admin_is_admin() then raise exception 'אין הרשאת מנהל'; end if;
  if p_matches is null or jsonb_typeof(p_matches) is distinct from 'array' then
    raise exception 'matches must be an array';
  end if;
  v_received := jsonb_array_length(p_matches);
  if v_received > 500 then raise exception 'too many matches in one import'; end if;

  for item in select value from jsonb_array_elements(p_matches) loop
    v_rows := 0;
    v_candidates := 0;
    v_game_id := null;
    begin
      if jsonb_typeof(item) is distinct from 'object' then
        v_unmatched := v_unmatched + 1;
        continue;
      end if;
      v_home := nullif(trim(item->>'home_team'), '');
      v_away := nullif(trim(item->>'away_team'), '');
      v_home_key := public.winner_team_match_key(v_home);
      v_away_key := public.winner_team_match_key(v_away);
      v_kickoff := nullif(item->>'kickoff', '')::timestamptz;
      v_home_odds := nullif(item->>'home_odds', '')::numeric;
      v_draw_odds := nullif(item->>'draw_odds', '')::numeric;
      v_away_odds := nullif(item->>'away_odds', '')::numeric;
    exception when others then
      v_unmatched := v_unmatched + 1;
      if jsonb_array_length(v_unmatched_samples) < 500 then
        v_unmatched_samples := v_unmatched_samples || jsonb_build_array(jsonb_build_object(
          'winner_event_id', item->>'winner_event_id', 'winner_market_id', item->>'winner_market_id',
          'home_team', item->>'home_team', 'away_team', item->>'away_team', 'kickoff', item->>'kickoff'
        ));
      end if;
      continue;
    end;

    if coalesce(v_home_key,'') = '' or coalesce(v_away_key,'') = ''
      or v_home_key = v_away_key or v_kickoff is null
      or v_home_odds is null or v_draw_odds is null or v_away_odds is null
      or v_home_odds not between 1.01 and 99.99
      or v_draw_odds not between 1.01 and 99.99
      or v_away_odds not between 1.01 and 99.99 then
      v_unmatched := v_unmatched + 1;
      if jsonb_array_length(v_unmatched_samples) < 500 then
        v_unmatched_samples := v_unmatched_samples || jsonb_build_array(jsonb_build_object(
          'winner_event_id', item->>'winner_event_id', 'winner_market_id', item->>'winner_market_id',
          'home_team', item->>'home_team', 'away_team', item->>'away_team', 'kickoff', item->>'kickoff'
        ));
      end if;
      continue;
    end if;
    v_valid := v_valid + 1;

    select count(*), min(g.id)
      into v_candidates, v_game_id
    from public.games g
    where (
      public.winner_team_match_key(g.home_team) = v_home_key
      or public.winner_team_match_key(g.sportstats_api_home_name) = v_home_key
      or public.winner_team_match_key(g.api_home_team_name) = v_home_key
    )
    and (
      public.winner_team_match_key(g.away_team) = v_away_key
      or public.winner_team_match_key(g.sportstats_api_away_name) = v_away_key
      or public.winner_team_match_key(g.api_away_team_name) = v_away_key
    )
    and abs(extract(epoch from (g.match_time - v_kickoff))) <= 10800
    and g.status = 'upcoming'
    and g.match_time > now() + interval '5 minutes'
    and coalesce(g.result_confirmed, false) = false;

    if v_candidates = 1 then
      update public.games
      set home_odds = v_home_odds,
          draw_odds = v_draw_odds,
          away_odds = v_away_odds,
          odds_locked = true,
          odds_source = 'winner',
          odds_fetched_at = now()
      where id = v_game_id;
      get diagnostics v_rows = row_count;
      if v_rows = 1 then
        v_matched := v_matched + 1;
        v_updated := v_updated + 1;
      else
        v_unmatched := v_unmatched + 1;
      end if;
    else
      v_unmatched := v_unmatched + 1;
    end if;
    if (v_candidates <> 1 or v_rows <> 1)
      and jsonb_array_length(v_unmatched_samples) < 500 then
      v_unmatched_samples := v_unmatched_samples || jsonb_build_array(jsonb_build_object(
        'winner_event_id', item->>'winner_event_id', 'winner_market_id', item->>'winner_market_id',
        'home_team', item->>'home_team', 'away_team', item->>'away_team', 'kickoff', item->>'kickoff',
        'home_odds', v_home_odds, 'draw_odds', v_draw_odds, 'away_odds', v_away_odds,
        'home_key', v_home_key, 'away_key', v_away_key, 'candidate_count', v_candidates
      ));
    end if;
  end loop;

  insert into public.winner_odds_import_runs(
    received, processed, matched, updated, unmatched, unmatched_samples, payload
  ) values (
    v_received, v_valid, v_matched, v_updated, v_unmatched, v_unmatched_samples, p_matches
  );
  update public.winner_odds_import_runs
  set payload = null
  where payload is not null
    and id not in (
      select id from public.winner_odds_import_runs
      order by created_at desc, id desc
      limit 24
    );

  return jsonb_build_object(
    'received', v_received, 'processed', v_valid, 'matched', v_matched,
    'updated', v_updated, 'unmatched', v_unmatched,
    'unmatched_samples', v_unmatched_samples
  );
end;
$$;

-- Additional markets use the same canonical team matcher and reject ambiguous fixtures.
create or replace function public.import_winner_markets(p_markets jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  item jsonb;
  v_desc text;
  v_parts text[];
  v_home text;
  v_away text;
  v_home_key text;
  v_away_key text;
  v_date date;
  v_date_text text;
  v_hhmm text;
  v_kickoff timestamptz;
  v_game_id bigint;
  v_candidates integer;
  v_market_key text;
  v_market_label text;
  v_source_id text;
  v_home_desc text;
  v_line numeric;
  v_outcomes jsonb;
  v_received integer := 0;
  v_matched integer := 0;
  v_processed integer := 0;
  v_saved integer := 0;
begin
  if not public.admin_is_admin() then raise exception 'אין הרשאת מנהל'; end if;
  if p_markets is null or jsonb_typeof(p_markets) is distinct from 'array' then
    raise exception 'markets must be an array';
  end if;
  v_received := jsonb_array_length(p_markets);
  if v_received > 500 then raise exception 'too many markets in one import'; end if;

  for item in select value from jsonb_array_elements(p_markets) loop
    begin
      if jsonb_typeof(item) is distinct from 'object'
        or jsonb_typeof(item->'outcomes') is distinct from 'array' then
        continue;
      end if;
      if coalesce(item->>'mop','') !~ '^[0-9]+$'
        or item->>'mop' not in ('30002','50002','400002') then
        continue;
      end if;

      v_market_key := case
        when item->>'mop' = '30002'
          and coalesce(item->>'mp','') ilike '%הימור יתרון%'
          and coalesce(item->>'mp','') not ilike '%מחצית ראשונה%' then 'handicap_ft'
        when item->>'mop' = '50002'
          and coalesce(item->>'mp','') ilike '%מעל/מתחת שערים%'
          and coalesce(item->>'mp','') not ilike '%מחצית ראשונה%' then 'total_goals_2_5'
        when item->>'mop' = '400002' then 'btts'
        else null
      end;
      if v_market_key is null then continue; end if;

      v_desc := nullif(trim(item->>'desc'), '');
      v_source_id := nullif(item->>'mId', '');
      v_date_text := coalesce(item->>'e_date', '');
      if nullif(trim(item->>'m_hour'),'') is null then continue; end if;
      v_hhmm := lpad(trim(item->>'m_hour'), 4, '0');
      if v_desc is null or v_source_id is null
        or v_date_text !~ '^[0-9]{6}$'
        or v_hhmm !~ '^[0-2][0-9][0-5][0-9]$'
        or substr(v_hhmm,1,2)::integer > 23 then
        continue;
      end if;

      v_parts := regexp_split_to_array(v_desc, '\s+[-–—]\s+');
      if coalesce(array_length(v_parts,1),0) <> 2 then continue; end if;
      v_home := nullif(trim(v_parts[1]), '');
      v_away := nullif(trim(v_parts[2]), '');
      if v_home is null or v_away is null then continue; end if;
      v_home_key := public.winner_team_match_key(v_home);
      v_away_key := public.winner_team_match_key(v_away);
      if coalesce(v_home_key,'') = '' or coalesce(v_away_key,'') = '' or v_home_key = v_away_key then
        continue;
      end if;

      v_date := to_date(v_date_text, 'YYMMDD');
      if to_char(v_date, 'YYMMDD') <> v_date_text then continue; end if;
      v_kickoff := (v_date + make_time(substr(v_hhmm,1,2)::integer, substr(v_hhmm,3,2)::integer, 0))
        at time zone 'Asia/Jerusalem';
    exception when others then
      continue;
    end;

    select count(*), min(g.id)
      into v_candidates, v_game_id
    from public.games g
    where (
      public.winner_team_match_key(g.home_team) = v_home_key
      or public.winner_team_match_key(g.sportstats_api_home_name) = v_home_key
      or public.winner_team_match_key(g.api_home_team_name) = v_home_key
    )
    and (
      public.winner_team_match_key(g.away_team) = v_away_key
      or public.winner_team_match_key(g.sportstats_api_away_name) = v_away_key
      or public.winner_team_match_key(g.api_away_team_name) = v_away_key
    )
    and abs(extract(epoch from (g.match_time - v_kickoff))) <= 1800
    and g.status = 'upcoming'
    and coalesce(g.result_confirmed,false) = false;

    if v_candidates <> 1 then continue; end if;
    v_matched := v_matched + 1;

    v_market_label := case v_market_key
      when 'handicap_ft' then 'הפרש שערים'
      when 'total_goals_2_5' then 'מעל/מתחת שערים'
      else 'שתי הקבוצות יבקיעו'
    end;
    v_home_desc := null;
    v_line := null;

    if v_market_key = 'handicap_ft' then
      select o.value->>'desc' into v_home_desc
      from jsonb_array_elements(item->'outcomes') as o(value)
      where position(v_home_key in public.winner_team_match_key(o.value->>'desc')) > 0
         or lower(coalesce(o.value->>'desc','')) like '%' || lower(v_home) || '%'
      limit 1;
      if v_home_desc is null then continue; end if;
      v_line := nullif(substring(replace(v_home_desc,'−','-') from '([+-]?[0-9]+([.][0-9]+)?)'),'')::numeric;
      if v_line is null then continue; end if;
    elsif v_market_key = 'total_goals_2_5' then
      select nullif(substring(replace(o.value->>'desc','−','-') from '([0-9]+([.][0-9]+)?)'),'')::numeric
        into v_line
      from jsonb_array_elements(item->'outcomes') as o(value)
      where coalesce(o.value->>'desc','') ilike '%מעל%'
         or coalesce(o.value->>'desc','') ilike '%מתחת%'
      limit 1;
      if v_line is null then continue; end if;
    end if;

    select jsonb_agg(jsonb_build_object(
      'selection', mapped.selection, 'label', mapped.label, 'price', mapped.price
    ) order by mapped.ordinality)
    into v_outcomes
    from (
      select o.ordinality, o.value->>'desc' as label,
        (o.value->>'price')::numeric as price,
        case
          when v_market_key = 'handicap_ft'
            and (position(v_home_key in public.winner_team_match_key(o.value->>'desc')) > 0
              or lower(coalesce(o.value->>'desc','')) like '%' || lower(v_home) || '%') then 'home'
          when v_market_key = 'handicap_ft'
            and (position(v_away_key in public.winner_team_match_key(o.value->>'desc')) > 0
              or lower(coalesce(o.value->>'desc','')) like '%' || lower(v_away) || '%') then 'away'
          when v_market_key = 'handicap_ft'
            and (upper(coalesce(o.value->>'desc','')) like '%X%' or coalesce(o.value->>'desc','') like '%תיקו%') then 'draw'
          when v_market_key = 'total_goals_2_5' and coalesce(o.value->>'desc','') like '%מעל%' then 'over'
          when v_market_key = 'total_goals_2_5' and coalesce(o.value->>'desc','') like '%מתחת%' then 'under'
          when v_market_key = 'btts' and coalesce(o.value->>'desc','') like '%כן%' then 'yes'
          when v_market_key = 'btts' and coalesce(o.value->>'desc','') like '%לא%' then 'no'
          else null
        end as selection
      from jsonb_array_elements(item->'outcomes') with ordinality o(value, ordinality)
      where jsonb_typeof(o.value) = 'object'
        and coalesce(o.value->>'price','') ~ '^[0-9]+([.][0-9]+)?$'
    ) mapped
    where mapped.selection is not null and mapped.price between 1.01 and 999.99;

    if v_outcomes is null
      or (v_market_key = 'handicap_ft' and jsonb_array_length(v_outcomes) < 3)
      or (v_market_key <> 'handicap_ft' and jsonb_array_length(v_outcomes) < 2) then
      continue;
    end if;
    v_processed := v_processed + 1;
    insert into public.market_display_settings(market_key,label,enabled)
    values(v_market_key,v_market_label,true)
    on conflict(market_key) do update set label=excluded.label;

    insert into public.winner_markets(
      game_id,source_market_id,source_event_id,market_key,market_label,line,outcomes,active,updated_at
    ) values (
      v_game_id,v_source_id,nullif(item->>'eId',''),v_market_key,v_market_label,v_line,v_outcomes,true,now()
    )
    on conflict(game_id,source_market_id) do update set
      source_event_id=excluded.source_event_id,
      market_key=excluded.market_key,
      market_label=excluded.market_label,
      line=excluded.line,
      outcomes=excluded.outcomes,
      active=true,
      settled_at=null,
      updated_at=now();
    v_saved := v_saved + 1;
  end loop;

  return jsonb_build_object(
    'received',v_received,'matched',v_matched,'processed',v_processed,'saved',v_saved
  );
end;
$$;

-- Refresh display names and kickoff only for existing, unconfirmed upcoming fixtures.
create or replace function public.upsert_sportstats_fixture(
  p_match_code text,
  p_league_code text,
  p_league_name text,
  p_home_team_code text,
  p_away_team_code text,
  p_api_home_name text,
  p_api_away_name text,
  p_home_team text,
  p_away_team text,
  p_home_flag text,
  p_away_flag text,
  p_match_time timestamptz,
  p_round_name text
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_game public.games%rowtype;
  v_created boolean := false;
  v_matches integer;
  v_matched boolean := false;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_match_code, 0));

  if coalesce(trim(p_match_code),'') = ''
     or coalesce(trim(p_league_code),'') = ''
     or coalesce(trim(p_home_team_code),'') = ''
     or coalesce(trim(p_away_team_code),'') = ''
     or coalesce(trim(p_api_home_name),'') = ''
     or coalesce(trim(p_api_away_name),'') = ''
     or coalesce(trim(p_home_team),'') = ''
     or coalesce(trim(p_away_team),'') = ''
     or p_match_time is null then
    raise exception 'Incomplete SportStatsAPI fixture';
  end if;

  select * into v_game
  from public.games
  where sportstats_match_code = p_match_code
  for update;

  if not found then
    select count(*) into v_matches
    from public.games g
    where lower(trim(g.home_team)) = lower(trim(p_home_team))
      and lower(trim(g.away_team)) = lower(trim(p_away_team))
      and abs(extract(epoch from (g.match_time - p_match_time))) <= 1200
      and g.status = 'upcoming'
      and coalesce(g.result_confirmed,false) = false
      and g.sportstats_match_code is null;

    if v_matches = 1 then
      select * into v_game
      from public.games g
      where lower(trim(g.home_team)) = lower(trim(p_home_team))
        and lower(trim(g.away_team)) = lower(trim(p_away_team))
        and abs(extract(epoch from (g.match_time - p_match_time))) <= 1200
        and g.status = 'upcoming'
        and coalesce(g.result_confirmed,false) = false
        and g.sportstats_match_code is null
      limit 1
      for update;
      v_matched := found;
    end if;

    if v_matched then
      update public.games
      set sportstats_match_code = p_match_code,
          sportstats_league_code = p_league_code,
          sportstats_league_name = p_league_name,
          sportstats_home_team_code = p_home_team_code,
          sportstats_away_team_code = p_away_team_code,
          sportstats_api_home_name = p_api_home_name,
          sportstats_api_away_name = p_api_away_name,
          home_team = p_home_team,
          away_team = p_away_team,
          match_time = p_match_time,
          round_name = p_round_name,
          home_flag = coalesce(p_home_flag,home_flag),
          away_flag = coalesce(p_away_flag,away_flag)
      where id = v_game.id
      returning * into v_game;
    else
      insert into public.games (
        sportstats_match_code, sportstats_league_code, sportstats_league_name,
        sportstats_home_team_code, sportstats_away_team_code,
        sportstats_api_home_name, sportstats_api_away_name,
        home_team, away_team, home_flag, away_flag, match_time,
        round_name, status, result_confirmed
      ) values (
        p_match_code, p_league_code, p_league_name,
        p_home_team_code, p_away_team_code,
        p_api_home_name, p_api_away_name,
        p_home_team, p_away_team, p_home_flag, p_away_flag, p_match_time,
        p_round_name, 'upcoming', false
      )
      returning * into v_game;
      v_created := true;
    end if;
  else
    update public.games
    set sportstats_league_code = p_league_code,
        sportstats_league_name = p_league_name,
        sportstats_home_team_code = p_home_team_code,
        sportstats_away_team_code = p_away_team_code,
        sportstats_api_home_name = p_api_home_name,
        sportstats_api_away_name = p_api_away_name,
        home_team = case when v_game.status = 'upcoming' and coalesce(v_game.result_confirmed,false) = false then p_home_team else home_team end,
        away_team = case when v_game.status = 'upcoming' and coalesce(v_game.result_confirmed,false) = false then p_away_team else away_team end,
        match_time = case when v_game.status = 'upcoming' and coalesce(v_game.result_confirmed,false) = false then p_match_time else match_time end,
        round_name = p_round_name,
        home_flag = coalesce(p_home_flag,home_flag),
        away_flag = coalesce(p_away_flag,away_flag)
    where id = v_game.id
    returning * into v_game;
  end if;

  return jsonb_build_object(
    'game_id',v_game.id,'sportstats_match_code',p_match_code,
    'created',v_created,'status',v_game.status
  );
end;
$$;

revoke all on function public.upsert_sportstats_fixture(text,text,text,text,text,text,text,text,text,text,text,timestamptz,text)
  from public, anon, authenticated;
grant execute on function public.upsert_sportstats_fixture(text,text,text,text,text,text,text,text,text,text,text,timestamptz,text)
  to service_role;

-- A cancelled/abandoned fixture voids all pending 1X2 singles and 1X2 parlay legs.
create or replace function public.settle_cancelled_1x2_bets()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_bet record;
  v_item record;
  v_slip public.bets%rowtype;
  v_total integer;
  v_voids integer;
  v_product numeric;
  v_payout numeric(14,2);
begin
  if new.status <> 'cancelled'
    or not coalesce(new.result_confirmed,false)
    or (old.status = 'cancelled' and coalesce(old.result_confirmed,false)) then
    return new;
  end if;

  for v_bet in
    select b.id,b.user_id,b.bet_amount
    from public.bets b
    where b.game_id = new.id
      and b.status = 'pending'
      and b.market_id is null
      and not exists (select 1 from public.bet_items i where i.bet_id=b.id)
    order by b.id
    for update
  loop
    update public.bets set status='void',settled_at=coalesce(settled_at,now()) where id=v_bet.id;
    update public.profiles set balance=balance+v_bet.bet_amount where id=v_bet.user_id;
  end loop;

  for v_item in
    select i.id,i.bet_id
    from public.bet_items i
    join public.bets b on b.id=i.bet_id
    where i.game_id=new.id
      and i.market_id is null
      and i.status='pending'
      and b.status='pending'
    order by i.id
    for update of i
  loop
    update public.bet_items set status='void' where id=v_item.id;
    select * into v_slip from public.bets where id=v_item.bet_id for update;
    if not found or v_slip.status <> 'pending' then continue; end if;

    if exists(select 1 from public.bet_items where bet_id=v_slip.id and status='lost') then
      update public.bets set status='lost',settled_at=coalesce(settled_at,now()) where id=v_slip.id;
    elsif exists(select 1 from public.bet_items where bet_id=v_slip.id and status='pending') then
      v_product:=1;
      select coalesce(exp(sum(ln(greatest(i.odds,0.0001)))),1)
        into v_product
      from public.bet_items i
      where i.bet_id=v_slip.id and i.status<>'void';
      update public.bets
      set odds=round(v_product,4),
          potential_payout=round(v_slip.bet_amount*v_product,2)
      where id=v_slip.id;
    else
      select count(*),count(*) filter(where status='void')
        into v_total,v_voids
      from public.bet_items where bet_id=v_slip.id;
      v_product:=1;
      select coalesce(exp(sum(ln(greatest(i.odds,0.0001)))),1)
        into v_product
      from public.bet_items i
      where i.bet_id=v_slip.id and i.status<>'void';
      if v_voids=v_total then
        update public.bets
        set status='void',odds=1,potential_payout=v_slip.bet_amount,
            settled_at=coalesce(settled_at,now())
        where id=v_slip.id;
        update public.profiles set balance=balance+v_slip.bet_amount where id=v_slip.user_id;
      else
        v_payout:=round(v_slip.bet_amount*v_product,2);
        update public.bets
        set status='won',odds=round(v_product,4),potential_payout=v_payout,
            settled_at=coalesce(settled_at,now())
        where id=v_slip.id;
        update public.profiles set balance=balance+v_payout where id=v_slip.user_id;
      end if;
    end if;
  end loop;

  return new;
end;
$$;

drop trigger if exists settle_cancelled_1x2_bets_trigger on public.games;
create trigger settle_cancelled_1x2_bets_trigger
after update of status on public.games
for each row execute function public.settle_cancelled_1x2_bets();

create or replace function public.close_winner_markets_after_game()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.status in ('finished','cancelled')
    and coalesce(new.result_confirmed,false)
    and (old.status is distinct from new.status or old.result_confirmed is distinct from new.result_confirmed) then
    update public.winner_markets
    set active=false, settled_at=coalesce(settled_at,now()), updated_at=now()
    where game_id=new.id and (active=true or settled_at is null);
  end if;
  return new;
end;
$$;

drop trigger if exists close_winner_markets_after_game_trigger on public.games;
drop trigger if exists zz_close_winner_markets_after_game_trigger on public.games;
create trigger zz_close_winner_markets_after_game_trigger
after update of status, result_confirmed on public.games
for each row execute function public.close_winner_markets_after_game();

update public.winner_markets wm
set active=false, settled_at=coalesce(wm.settled_at,now()), updated_at=now()
from public.games g
where wm.game_id=g.id
  and wm.active=true
  and g.status in ('finished','cancelled')
  and coalesce(g.result_confirmed,false)=true;

-- Provider status handlers are service-role only. Cancellation is idempotent.
create or replace function public.sync_sportstats_cancelled(p_match_code text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_game public.games%rowtype;
begin
  if coalesce(trim(p_match_code),'')='' then raise exception 'Invalid SportStatsAPI match code'; end if;
  select * into v_game from public.games
  where sportstats_match_code=p_match_code
  for update;
  if not found then return jsonb_build_object('matched',false,'match_code',p_match_code); end if;
  if v_game.status='cancelled' and coalesce(v_game.result_confirmed,false) then
    return jsonb_build_object('matched',true,'already_cancelled',true,'game_id',v_game.id);
  end if;
  if v_game.status='finished' and coalesce(v_game.result_confirmed,false) then
    return jsonb_build_object('matched',true,'ignored',true,'reason','already_finished','game_id',v_game.id);
  end if;
  update public.games
  set status='cancelled',result_confirmed=true,finished_at=coalesce(finished_at,now())
  where id=v_game.id
  returning * into v_game;
  return jsonb_build_object('matched',true,'game_id',v_game.id,'status',v_game.status);
end;
$$;

create or replace function public.sync_sportstats_reschedule(p_match_code text,p_match_time timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_game public.games%rowtype;
begin
  if coalesce(trim(p_match_code),'')='' or p_match_time is null then
    raise exception 'Invalid SportStatsAPI reschedule payload';
  end if;
  select * into v_game from public.games
  where sportstats_match_code=p_match_code
  for update;
  if not found then return jsonb_build_object('matched',false,'match_code',p_match_code); end if;
  if v_game.status not in ('upcoming','live') or coalesce(v_game.result_confirmed,false) then
    return jsonb_build_object('matched',true,'ignored',true,'game_id',v_game.id);
  end if;
  update public.games
  set match_time=p_match_time,status='upcoming',live_minute=null,live_status_text=null
  where id=v_game.id
  returning * into v_game;
  return jsonb_build_object('matched',true,'game_id',v_game.id,'status',v_game.status,'match_time',v_game.match_time);
end;
$$;

revoke all on function public.sync_sportstats_cancelled(text) from public,anon,authenticated;
grant execute on function public.sync_sportstats_cancelled(text) to service_role;
revoke all on function public.sync_sportstats_reschedule(text,timestamptz) from public,anon,authenticated;
grant execute on function public.sync_sportstats_reschedule(text,timestamptz) to service_role;

revoke all on function public.settle_cancelled_1x2_bets() from public,anon,authenticated;
revoke all on function public.close_winner_markets_after_game() from public,anon,authenticated;

-- Repair known live records by immutable SportStatsAPI team code.
update public.games
set home_team = case sportstats_home_team_code
  when 'tak' then 'א.א.ק. אתונה'
  when 'tow' then 'רומא'
  when 't33' then 'באיירן מינכן'
  when 'tbc7' then 'קלאב ברוז׳'
  when 't23r' then 'דפורטיבו לה קורוניה'
  when 't15g' then 'פיינורד'
  when 't2hk' then 'גלאטסראיי'
  when 'tki' then 'הפועל באר שבע'
  when 'to3' then 'נאפולי'
  when 'tl4' then 'מכבי נתניה'
  when 'tp' then 'פריז סן ז׳רמן'
  when 't7g' then 'ר.ב. לייפציג'
  when 't5gx' then 'סבאח באקו'
  when 'tc15' then 'סלביה פראג'
  when 't1l1' then 'ספורטינג ליסבון'
  when 't1cp' then 'ויקינג'
  when 'tkc' then 'בני סכנין'
  else home_team end,
  home_flag = coalesce(nullif(home_flag,''), case sportstats_home_team_code
    when 'tak' then 'https://a.espncdn.com/i/teamlogos/soccer/500/887.png'
    when 'tow' then 'https://a.espncdn.com/i/teamlogos/soccer/500/104.png'
    when 't33' then 'https://a.espncdn.com/i/teamlogos/soccer/500/132.png'
    when 'tbc7' then 'https://a.espncdn.com/i/teamlogos/soccer/500/570.png'
    when 't23r' then 'https://scdn.ovixia.app/images/scn1tr4b/production/cd0e5ce07f9273bd8276e3bb269addaff65037c9-1080x1080.svg'
    when 't15g' then 'https://a.espncdn.com/i/teamlogos/soccer/500/142.png'
    when 't2hk' then 'https://a.espncdn.com/i/teamlogos/soccer/500/432.png'
    when 'tki' then 'https://assets.footylogos.com/logos/hapoel-beer-sheva/hapoel-beer-sheva-logo-footylogos.svg'
    when 'to3' then 'https://a.espncdn.com/i/teamlogos/soccer/500/114.png'
    when 'tl4' then 'https://assets.footylogos.com/logos/maccabi-netanya/maccabi-netanya-logo-footylogos.svg'
    when 'tp' then 'https://a.espncdn.com/i/teamlogos/soccer/500/160.png'
    when 't7g' then 'https://a.espncdn.com/i/teamlogos/soccer/500/11420.png'
    when 't5gx' then 'https://a.espncdn.com/i/teamlogos/soccer/500/21922.png'
    when 'tc15' then 'https://a.espncdn.com/i/teamlogos/soccer/500/494.png'
    when 't1l1' then 'https://a.espncdn.com/i/teamlogos/soccer/500/2250.png'
    when 't1cp' then 'https://a.espncdn.com/i/teamlogos/soccer/500/510.png'
    when 'tkc' then 'https://assets.footylogos.com/logos/ihud-bnei-sakhnin/ihud-bnei-sakhnin-logo-footylogos.svg'
    else null end)
where sportstats_home_team_code in ('tak','tow','t33','tbc7','t23r','t15g','t2hk','tki','to3','tl4','tp','t7g','t5gx','tc15','t1l1','t1cp','tkc');

update public.games
set away_team = case sportstats_away_team_code
  when 'tak' then 'א.א.ק. אתונה'
  when 'tow' then 'רומא'
  when 't33' then 'באיירן מינכן'
  when 'tbc7' then 'קלאב ברוז׳'
  when 't23r' then 'דפורטיבו לה קורוניה'
  when 't15g' then 'פיינורד'
  when 't2hk' then 'גלאטסראיי'
  when 'tki' then 'הפועל באר שבע'
  when 'to3' then 'נאפולי'
  when 'tl4' then 'מכבי נתניה'
  when 'tp' then 'פריז סן ז׳רמן'
  when 't7g' then 'ר.ב. לייפציג'
  when 't5gx' then 'סבאח באקו'
  when 'tc15' then 'סלביה פראג'
  when 't1l1' then 'ספורטינג ליסבון'
  when 't1cp' then 'ויקינג'
  when 'tkc' then 'בני סכנין'
  else away_team end,
  away_flag = coalesce(nullif(away_flag,''), case sportstats_away_team_code
    when 'tak' then 'https://a.espncdn.com/i/teamlogos/soccer/500/887.png'
    when 'tow' then 'https://a.espncdn.com/i/teamlogos/soccer/500/104.png'
    when 't33' then 'https://a.espncdn.com/i/teamlogos/soccer/500/132.png'
    when 'tbc7' then 'https://a.espncdn.com/i/teamlogos/soccer/500/570.png'
    when 't23r' then 'https://scdn.ovixia.app/images/scn1tr4b/production/cd0e5ce07f9273bd8276e3bb269addaff65037c9-1080x1080.svg'
    when 't15g' then 'https://a.espncdn.com/i/teamlogos/soccer/500/142.png'
    when 't2hk' then 'https://a.espncdn.com/i/teamlogos/soccer/500/432.png'
    when 'tki' then 'https://assets.footylogos.com/logos/hapoel-beer-sheva/hapoel-beer-sheva-logo-footylogos.svg'
    when 'to3' then 'https://a.espncdn.com/i/teamlogos/soccer/500/114.png'
    when 'tl4' then 'https://assets.footylogos.com/logos/maccabi-netanya/maccabi-netanya-logo-footylogos.svg'
    when 'tp' then 'https://a.espncdn.com/i/teamlogos/soccer/500/160.png'
    when 't7g' then 'https://a.espncdn.com/i/teamlogos/soccer/500/11420.png'
    when 't5gx' then 'https://a.espncdn.com/i/teamlogos/soccer/500/21922.png'
    when 'tc15' then 'https://a.espncdn.com/i/teamlogos/soccer/500/494.png'
    when 't1l1' then 'https://a.espncdn.com/i/teamlogos/soccer/500/2250.png'
    when 't1cp' then 'https://a.espncdn.com/i/teamlogos/soccer/500/510.png'
    when 'tkc' then 'https://assets.footylogos.com/logos/ihud-bnei-sakhnin/ihud-bnei-sakhnin-logo-footylogos.svg'
    else null end)
where sportstats_away_team_code in ('tak','tow','t33','tbc7','t23r','t15g','t2hk','tki','to3','tl4','tp','t7g','t5gx','tc15','t1l1','t1cp','tkc');

notify pgrst, 'reload schema';
