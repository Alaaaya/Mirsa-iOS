-- Branch only. Apply manually with release approval. Safe consented UI labels are stored privately; raw tokens never stored.
create table if not exists public.mirsa_runtime_caps (
 token_hash text primary key check(token_hash ~ '^[0-9a-f]{64}$'),
 user_id uuid not null references auth.users(id) on delete cascade,
 bundle_id text not null, revision text not null check(revision ~ '^[0-9a-f]{64}$'),
 expires_at timestamptz not null, revoked boolean not null default false,
 requests integer not null default 0, chars integer not null default 0
);
create table if not exists public.mirsa_runtime_usage (
 user_id uuid not null references auth.users(id) on delete cascade,
 day date not null, requests integer not null default 0, chars integer not null default 0,
 issues integer not null default 0, minute timestamptz not null, minute_requests integer not null default 0,
 primary key(user_id,day)
);
alter table public.mirsa_runtime_caps enable row level security;
alter table public.mirsa_runtime_usage enable row level security;
revoke all on public.mirsa_runtime_caps,public.mirsa_runtime_usage from public,anon,authenticated;
grant select,insert,update,delete on public.mirsa_runtime_caps,public.mirsa_runtime_usage to service_role;

create or replace function public.mirsa_runtime_reserve(p_user uuid,p_hash text,p_bundle text,p_revision text,p_action text,p_chars integer)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
 c public.mirsa_runtime_caps%rowtype;
 u public.mirsa_runtime_usage%rowtype;
 owner_id uuid;
 now_at timestamptz := clock_timestamp();
 day_at date := (now_at at time zone 'UTC')::date;
 minute_at timestamptz := date_trunc('minute',now_at);
begin
 if p_action is null or p_action not in ('issue','dictionary','missing','refresh') or p_chars is null or p_chars < 0 or
    p_chars > (case when p_action='missing' then 2048 else 16384 end) then return false; end if;
 if p_action in ('missing','refresh') or (p_action='dictionary' and p_hash is not null) then
   select * into c from public.mirsa_runtime_caps where token_hash=p_hash;
   if not found then return false; end if;
   owner_id := c.user_id;
 else
   if p_user is null or p_hash is not null then return false; end if;
   owner_id := p_user;
 end if;
 -- All requests for a user, including different capabilities/revisions, serialize.
 perform pg_advisory_xact_lock(hashtextextended(owner_id::text,812589));
 now_at := clock_timestamp();
 day_at := (now_at at time zone 'UTC')::date;
 minute_at := date_trunc('minute',now_at);
 -- Durable quotas are abuse bounds, not queue caps: they must admit a whole
 -- signing (a 50k-text app is ~400 dictionary groups, ~400 requests and
 -- ~2M chars) plus normal phone traffic. The old bounds (100 requests/day,
 -- 10/minute) killed a real signing mid-way: NusaNX sent 60 groups and 58
 -- died on rate_limited after the daily quota was exhausted. The provider
 -- slot (5 calls/minute globally) still throttles the expensive Gemini
 -- calls; these quotas only bound cheap queue/reserve traffic.
 if p_action in ('missing','refresh') or (p_action='dictionary' and p_hash is not null) then
   select * into c from public.mirsa_runtime_caps where token_hash=p_hash for update;
   if not found or c.revoked or c.expires_at<=now_at or c.bundle_id<>p_bundle or c.revision<>p_revision or
      c.requests>=10000 or c.chars+p_chars>4000000 then return false; end if;
 end if;
 insert into public.mirsa_runtime_usage(user_id,day,minute) values(owner_id,day_at,minute_at) on conflict do nothing;
 select * into u from public.mirsa_runtime_usage where user_id=owner_id and day=day_at for update;
 if u.requests>=5000 or u.chars+p_chars>4000000 or
    (u.minute=minute_at and u.minute_requests>=300) or
    (p_action='issue' and u.issues>=12) then return false; end if;
 update public.mirsa_runtime_usage set requests=requests+1,chars=chars+p_chars,
   issues=issues+case when p_action='issue' then 1 else 0 end,
   minute=minute_at,minute_requests=case when minute=minute_at then minute_requests+1 else 1 end
   where user_id=owner_id and day=day_at;
 if p_action in ('missing','refresh') or (p_action='dictionary' and p_hash is not null) then
   update public.mirsa_runtime_caps set requests=requests+1,chars=chars+p_chars where token_hash=p_hash;
 end if;
 return true;
end $$;
revoke all on function public.mirsa_runtime_reserve(uuid,text,text,text,text,integer) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_reserve(uuid,text,text,text,text,integer) to service_role;
-- Optional operator retention: delete expired caps and usage older than 7 days.

-- Branch-only safe-label queue and reviewed OTA dictionary. No client table grants.
create table if not exists public.mirsa_runtime_labels (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 bundle_id text not null, revision text not null,
 source text not null check(length(source)>=1),
 translation text check(length(translation)>=1),
 created_at timestamptz not null default now(), resolved_at timestamptz,
 notified_at timestamptz,
 unique(user_id,bundle_id,revision,source)
);
alter table public.mirsa_runtime_labels enable row level security;
revoke all on public.mirsa_runtime_labels from public,anon,authenticated;
grant select,insert,update,delete on public.mirsa_runtime_labels to service_role;

-- Hash-only anomaly evidence. IPs are keyed-HMACed before entering the database.
create table if not exists public.mirsa_runtime_ip_audit (
 token_hash text not null references public.mirsa_runtime_caps(token_hash) on delete cascade,
 ip_hash text not null check(ip_hash ~ '^[0-9a-f]{64}$'),
 seen_at timestamptz not null default now(), primary key(token_hash,ip_hash)
);
alter table public.mirsa_runtime_ip_audit enable row level security;
revoke all on public.mirsa_runtime_ip_audit from public,anon,authenticated;
grant all on public.mirsa_runtime_ip_audit to service_role;
create or replace function public.mirsa_runtime_anomaly(p_hash text,p_ip text,p_window integer,p_throttle integer,p_revoke integer)
returns text language plpgsql security definer set search_path='' as $$
declare n integer; c public.mirsa_runtime_caps%rowtype;
begin
 if p_window not between 60 and 3600 or p_throttle not between 2 and 32 or p_revoke not between p_throttle+2 and 64 or p_ip !~ '^[0-9a-f]{64}$' then return 'denied'; end if;
 select * into c from public.mirsa_runtime_caps where token_hash=p_hash for update;
 if not found or c.revoked or c.expires_at<=clock_timestamp() then return 'denied'; end if;
 delete from public.mirsa_runtime_ip_audit where token_hash=p_hash and seen_at<clock_timestamp()-interval '24 hours';
 if (select count(*) from public.mirsa_runtime_ip_audit where token_hash=p_hash)<64 then
 insert into public.mirsa_runtime_ip_audit(token_hash,ip_hash) values(p_hash,p_ip)
 on conflict(token_hash,ip_hash) do update set seen_at=excluded.seen_at;
 end if;
 select count(*) into n from public.mirsa_runtime_ip_audit where token_hash=p_hash and seen_at>clock_timestamp()-make_interval(secs=>p_window);
 if n>=p_revoke then update public.mirsa_runtime_caps set revoked=true where token_hash=p_hash; return 'revoked'; end if;
 if n>=p_throttle then return 'throttled'; end if;
 return 'ok';
end $$;
revoke all on function public.mirsa_runtime_anomaly(text,text,integer,integer,integer) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_anomaly(text,text,integer,integer,integer) to service_role;

-- Canonical dictionaries and an immutable distinct-output review outbox.
-- Gemini candidates remain reviewable even after a Kat correction wins canonically.
alter table public.mirsa_runtime_labels add column if not exists version bigint not null default 1;
alter table public.mirsa_runtime_labels add column if not exists provenance text check(provenance in ('gemini','kat','muse'));
-- The labels source check used to cap sources at 256 chars / 1024 bytes.
-- Re-applying this file never changes an existing constraint, so an
-- explicit migration is required on a live DB: drop the old constraint
-- and re-add it with the length floor only. No length or byte cap remains
-- on sources (server safeText still bounds items at 1024 chars).
alter table public.mirsa_runtime_labels drop constraint if exists mirsa_runtime_labels_source_check;
alter table public.mirsa_runtime_labels add constraint mirsa_runtime_labels_source_check check(length(source)>=1);
-- The original provenance check allowed only gemini/kat, so review_muse
-- failed every write with a check violation. Recreate it with 'muse'
-- included (no-op on a fresh DB, fixes an existing one in place).
alter table public.mirsa_runtime_labels drop constraint if exists mirsa_runtime_labels_provenance_check;
alter table public.mirsa_runtime_labels add constraint mirsa_runtime_labels_provenance_check check(provenance in ('gemini','kat','muse'));
-- The translation/candidate checks used to cap translations at 1024 chars /
-- 4096 bytes. A long source with a long translation then failed the whole
-- store/review call, so the text could never be translated or corrected.
-- No length cap remains on translations either (only non-empty): a long text
-- is translated or stays original, never rejected. Same re-apply caveat as
-- the source check: an existing constraint needs this explicit migration.
alter table public.mirsa_runtime_labels drop constraint if exists mirsa_runtime_labels_translation_check;
alter table public.mirsa_runtime_labels add constraint mirsa_runtime_labels_translation_check check(length(translation)>=1);
-- The queue's sticky-translation lookup filters by (bundle_id, source):
-- without this index every new label costs a sequential scan of the whole
-- labels table, so queueing 50k texts is O(n^2) (a 50k signing burned 8+
-- minutes at 97% CPU on the test DB before this index). The dedup lookup
-- is already covered by the unique(user_id,bundle_id,revision,source)
-- constraint on the table.
create index if not exists mirsa_runtime_label_sticky on public.mirsa_runtime_labels(bundle_id, source, provenance);
create table if not exists public.mirsa_runtime_reviews (
 id uuid primary key default gen_random_uuid(),
 label_id uuid not null references public.mirsa_runtime_labels(id) on delete cascade,
 kind text not null check(kind in ('missing','review')),
 candidate text check(length(candidate)>=1),
 version bigint not null default 1 check(version>0),
 status text not null default 'pending' check(status in ('pending','approved','superseded')),
 created_at timestamptz not null default clock_timestamp(),
 notified_at timestamptz, reviewed_at timestamptz,
 check((kind='missing' and candidate is null) or (kind='review' and candidate is not null))
);
create unique index if not exists mirsa_runtime_distinct_review on public.mirsa_runtime_reviews(label_id,candidate) where kind='review';
create unique index if not exists mirsa_runtime_distinct_missing on public.mirsa_runtime_reviews(label_id) where kind='missing';
create index if not exists mirsa_runtime_review_outbox on public.mirsa_runtime_reviews(created_at,id) where status='pending' and notified_at is null;
alter table public.mirsa_runtime_reviews enable row level security;
revoke all on public.mirsa_runtime_reviews from public,anon,authenticated;
grant select,insert,update,delete on public.mirsa_runtime_reviews to service_role;
-- Same re-apply caveat as the labels translation check: an existing
-- candidate constraint needs this explicit migration (fresh DBs get the new
-- check from the CREATE TABLE above).
alter table public.mirsa_runtime_reviews drop constraint if exists mirsa_runtime_reviews_candidate_check;
alter table public.mirsa_runtime_reviews add constraint mirsa_runtime_reviews_candidate_check check(length(candidate)>=1);

-- Existing dictionaries are conservative Kat-priority until explicitly reviewed, never silently overwritten.
update public.mirsa_runtime_labels set provenance='kat' where translation is not null and provenance is null;
insert into public.mirsa_runtime_reviews(label_id,kind,candidate)
select l.id,'review',l.translation from public.mirsa_runtime_labels l where l.translation is not null and not exists(select 1 from public.mirsa_runtime_reviews r where r.label_id=l.id) on conflict do nothing;
insert into public.mirsa_runtime_reviews(label_id,kind)
select l.id,'missing' from public.mirsa_runtime_labels l where l.translation is null on conflict do nothing;

-- Internal helpers are service-only as well. All mutations use the same account lock.
-- A fragment has no translatable words: symbols, bare codes and format-only
-- strings. It is kept as-is automatically and never reaches the review
-- queue. Real short words (OK, Done, Off) have >= 2 letters and are queued.
-- A formatted value with a unit word ("%d s", "%d hr") is real text, and
-- CJK text is real text, never a fragment.
create or replace function public.mirsa_runtime_is_fragment(p_source text)
returns boolean language plpgsql immutable set search_path='' as $$
declare letters text;
begin
 if p_source ~ '[\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]' then return false; end if;
 if p_source ~ '%\S+\s+[A-Za-z]' then return false; end if;
 letters := regexp_replace(
  regexp_replace(p_source, '%(\d+\$)?[#0\- +]*(\d+|\*)?(\.(\d+|\*))?[hlL]?[a-zA-Z@]', '', 'g'),
  '[^A-Za-zÀ-ÖØ-öø-ÿĀ-ɏЀ-ӿ]+', '', 'g');
 return length(letters) <= 1;
end $$;

-- Linked-device copies (patch #10) run as "<base>.mirsa" but are the same
-- app as "<base>": the translation store is keyed by the base bundle ID so
-- reviewed translations (the sticky store) are shared between the official
-- copy and the .mirsa copy. Immutable, so the planner can use it as a
-- constant in indexed label lookups. Capability/activation/rate-limit
-- checks keep the exact bundle ID and never call this helper.
create or replace function public.mirsa_runtime_store_bundle(p_bundle text)
returns text language sql immutable set search_path='' as $$
 select case
  when p_bundle like '%.mirsa' and position('.' in left(p_bundle, length(p_bundle) - 6)) > 0
  then left(p_bundle, length(p_bundle) - 6)
  else p_bundle end;
$$;
revoke all on function public.mirsa_runtime_store_bundle(text) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_store_bundle(text) to service_role;

create or replace function public.mirsa_runtime_queue(p_hash text,p_bundle text,p_revision text,p_items jsonb)
returns integer language plpgsql security definer set search_path='' as $$
declare c public.mirsa_runtime_caps%rowtype; item jsonb; added integer:=0; lid uuid; v_tr text; v_prov text;
 -- Linked-device copies (patch #10) run as "<base>.mirsa" but are the same
 -- app: the translation store is keyed by the base bundle ID, so reviewed
 -- translations (the sticky store) are shared between the official copy
 -- and the .mirsa copy. Capability/activation/rate-limit checks keep the
 -- exact bundle ID; only the labels-store queries below use the store
 -- bundle. Revision scoping prevents any cross-app contamination, and a
 -- real bundle ID that merely ends in ".mirsa" aliases to its own base
 -- only when the remainder still contains a dot.
 sb text := public.mirsa_runtime_store_bundle(p_bundle);
begin
 select * into c from public.mirsa_runtime_caps where token_hash=p_hash;
 if not found then return 0;end if;
 perform pg_advisory_xact_lock(hashtextextended(c.user_id::text,812589));
 select * into c from public.mirsa_runtime_caps where token_hash=p_hash for update;
 if not found or c.revoked or c.expires_at<=clock_timestamp() or c.bundle_id<>p_bundle or c.revision<>p_revision then return 0;end if;
 if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items)>128 then raise exception 'invalid_queue';end if;
 -- No count or byte cap on the queue: any number of labels is accepted, in
 -- 128-item batches. Per-item validation is type + non-empty only; the
 -- 256-char / 1024-byte source caps are gone (server safeText still bounds
 -- items at 1024 chars before they reach this function).
 for item in select value from jsonb_array_elements(p_items) loop
  if jsonb_typeof(item->'text') is distinct from 'string' or length(item->>'text')<1 then raise exception 'invalid_label';end if;
  select id into lid from public.mirsa_runtime_labels where user_id=c.user_id and bundle_id=sb and revision=p_revision and source=item->>'text';
  if lid is null then
   -- A reviewed translation (kat/muse) for the same app and source is sticky
   -- across revisions and accounts: it carries over instead of re-queuing.
   -- Only genuinely new texts reach the review queue.
   select translation,provenance into v_tr,v_prov from public.mirsa_runtime_labels
    where bundle_id=sb and source=item->>'text' and provenance in ('kat','muse') and translation is not null
    order by (user_id=c.user_id) desc, version desc, id desc limit 1;
   if v_tr is not null then
    insert into public.mirsa_runtime_labels(user_id,bundle_id,revision,source,translation,provenance) values(c.user_id,sb,p_revision,item->>'text',v_tr,v_prov) returning id into lid;
   elsif public.mirsa_runtime_is_fragment(item->>'text') then
    -- A fragment is kept as-is automatically and never reaches the queue.
    insert into public.mirsa_runtime_labels(user_id,bundle_id,revision,source,translation,provenance) values(c.user_id,sb,p_revision,item->>'text',item->>'text','muse') returning id into lid;
   else
    insert into public.mirsa_runtime_labels(user_id,bundle_id,revision,source) values(c.user_id,sb,p_revision,item->>'text') returning id into lid;
   end if;
   added:=added+1;
  end if;
  if exists(select 1 from public.mirsa_runtime_labels where id=lid and translation is null) then
   insert into public.mirsa_runtime_reviews(label_id,kind) values(lid,'missing') on conflict do nothing;
  end if;
 end loop;
 return added;
end $$;
revoke all on function public.mirsa_runtime_queue(text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_queue(text,text,text,jsonb) to service_role;

create or replace function public.mirsa_runtime_store(p_hash text,p_bundle text,p_revision text,p_entries jsonb)
returns integer language plpgsql security definer set search_path='' as $$
declare c public.mirsa_runtime_caps%rowtype; item jsonb; n integer:=0; l public.mirsa_runtime_labels%rowtype;
 -- Store bundle (patch #10): labels live under the base bundle ID, so a
 -- .mirsa copy shares the official copy's dictionary. The capability
 -- check above keeps the exact bundle ID, and the inner queue call keeps
 -- p_bundle (it normalizes internally).
 sb text := public.mirsa_runtime_store_bundle(p_bundle);
begin
 select * into c from public.mirsa_runtime_caps where token_hash=p_hash;
 if not found then return 0;end if;
 perform pg_advisory_xact_lock(hashtextextended(c.user_id::text,812589));
 select * into c from public.mirsa_runtime_caps where token_hash=p_hash for update;
 if not found or c.revoked or c.expires_at<=clock_timestamp() or c.bundle_id<>p_bundle or c.revision<>p_revision then return 0;end if;
 if jsonb_typeof(p_entries) is distinct from 'array' or jsonb_array_length(p_entries)>128 then raise exception 'invalid_entries';end if;
 for item in select value from jsonb_array_elements(p_entries) loop
  if jsonb_typeof(item->'source') is distinct from 'string' or jsonb_typeof(item->'translation') is distinct from 'string' or length(item->>'source')<1 or length(item->>'translation')<1 then raise exception 'invalid_candidate';end if;
  perform public.mirsa_runtime_queue(p_hash,p_bundle,p_revision,jsonb_build_array(jsonb_build_object('text',item->>'source')));
  select * into l from public.mirsa_runtime_labels where user_id=c.user_id and bundle_id=sb and revision=p_revision and source=item->>'source' for update;
  -- A reviewed translation (kat/muse) is final for this app and source:
  -- the provider output is dropped and no new review row is opened.
  -- A review remains pending until Kat, including when instant Gemini has filled the UI.
  if l.provenance is distinct from 'kat' and l.provenance is distinct from 'muse' then
   insert into public.mirsa_runtime_reviews(label_id,kind,candidate) values(l.id,'review',item->>'translation') on conflict do nothing;
   if l.translation is distinct from item->>'translation' then
    update public.mirsa_runtime_labels set translation=item->>'translation',provenance='gemini',version=version+1 where id=l.id;
   end if;
  end if;
  n:=n+1;
 end loop;
 return n;
end $$;
revoke all on function public.mirsa_runtime_store(text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_store(text,text,text,jsonb) to service_role;

create or replace function public.mirsa_runtime_refresh(p_hash text,p_bundle text,p_revision text)
returns jsonb language sql security definer set search_path='' as $$
 -- Keep-as-is non-Arabic queue dispositions (binary/format fragments)
 -- remain stored for deduplication but are not translation dictionary entries.
 -- Apply the same predicate to rows, cursors, has_more and total below.
 -- Arabic identity text is already valid Arabic and remains exportable.
 -- The capability (c.bundle_id=p_bundle) keeps the exact bundle ID; the
 -- labels (l.bundle_id=store bundle) live under the base bundle ID, so a
 -- .mirsa copy reads the official copy's dictionary (patch #10).
 select coalesce(jsonb_agg(jsonb_build_object('source',l.source,'translation',l.translation,'version',l.version,'provenance',coalesce(l.provenance,'kat')) order by l.id),'[]'::jsonb)
 from public.mirsa_runtime_labels l join public.mirsa_runtime_caps c on c.user_id=l.user_id and c.revision=l.revision
 where c.token_hash=p_hash and not c.revoked and c.expires_at>clock_timestamp() and c.bundle_id=p_bundle and c.revision=p_revision and l.bundle_id=public.mirsa_runtime_store_bundle(p_bundle) and l.translation is not null and (l.translation<>l.source or l.translation ~ '[؀-ۿ]');
$$;
revoke all on function public.mirsa_runtime_refresh(text,text,text) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_refresh(text,text,text) to service_role;

-- Paginated refresh: one page of the canonical dictionary plus a cursor for
-- the next page. No total cap: a 50k-entry dictionary arrives in full by
-- paging (default 5000 entries/page, clamped to 10000). Cursor is the id of
-- the last entry of the previous page (null for the first page); next is null
-- on the last page. total is the full translated-label count for progress.
-- The unpaginated mirsa_runtime_refresh above stays for old clients and
-- tests; the handler's refresh action uses this function.
create or replace function public.mirsa_runtime_refresh_page(p_hash text,p_bundle text,p_revision text,p_after uuid,p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 lim integer := least(greatest(coalesce(p_limit,5000),1),10000);
 page jsonb;
 last_id uuid;
 has_more boolean;
 total_n bigint;
 -- Store bundle (patch #10): labels live under the base bundle ID; the
 -- capability checks below keep the exact bundle ID.
 sb text := public.mirsa_runtime_store_bundle(p_bundle);
begin
 -- One page: at most lim entries AND at most ~6MiB of source+translation
 -- bytes (leaving headroom under the 8MiB per-response transport cap).
 -- The byte bound is what keeps a page of very long entries deliverable;
 -- the row-number condition guarantees at least one row per page, so
 -- paging always makes progress even for a single huge entry.
 with page_window as (
  select l2.id,l2.source,l2.translation,l2.version,coalesce(l2.provenance,'kat') as provenance
  from public.mirsa_runtime_labels l2 join public.mirsa_runtime_caps c on c.user_id=l2.user_id and c.revision=l2.revision
  where c.token_hash=p_hash and not c.revoked and c.expires_at>clock_timestamp() and c.bundle_id=p_bundle and c.revision=p_revision and l2.bundle_id=sb and l2.translation is not null and (l2.translation<>l2.source or l2.translation ~ '[؀-ۿ]')
  and (p_after is null or l2.id>p_after)
  order by l2.id limit lim
 ),
 sized as (
  select w.*, row_number() over (order by w.id) as rn,
         sum(octet_length(w.source)+octet_length(coalesce(w.translation,''))) over (order by w.id rows between unbounded preceding and current row) as running
  from page_window w
 )
 select coalesce(jsonb_agg(jsonb_build_object('source',s.source,'translation',s.translation,'version',s.version,'provenance',s.provenance) order by s.id),'[]'::jsonb)
 into page
 from sized s where s.rn=1 or s.running<=6*1024*1024;
 -- The page entries carry no id; re-read the last id from the labels table
 -- (same order, same window).
 -- The page is the first N rows in ascending id order (a prefix, after
 -- the byte bound), so its last row is the Nth smallest id overall.
 select id into last_id
 from public.mirsa_runtime_labels l join public.mirsa_runtime_caps c on c.user_id=l.user_id and c.revision=l.revision
 where c.token_hash=p_hash and not c.revoked and c.expires_at>clock_timestamp() and c.bundle_id=p_bundle and c.revision=p_revision and l.bundle_id=sb and l.translation is not null and (l.translation<>l.source or l.translation ~ '[؀-ۿ]')
 and (p_after is null or l.id>p_after)
 order by l.id asc limit 1 offset greatest(jsonb_array_length(page)-1,0);
 if last_id is null then
  has_more := false;
 else
  select exists(select 1 from public.mirsa_runtime_labels l join public.mirsa_runtime_caps c on c.user_id=l.user_id and c.revision=l.revision
   where c.token_hash=p_hash and not c.revoked and c.expires_at>clock_timestamp() and c.bundle_id=p_bundle and c.revision=p_revision and l.bundle_id=sb and l.translation is not null and (l.translation<>l.source or l.translation ~ '[؀-ۿ]')
   and l.id>last_id) into has_more;
 end if;
 select count(*) into total_n
 from public.mirsa_runtime_labels l join public.mirsa_runtime_caps c on c.user_id=l.user_id and c.revision=l.revision
 where c.token_hash=p_hash and not c.revoked and c.expires_at>clock_timestamp() and c.bundle_id=p_bundle and c.revision=p_revision and l.bundle_id=sb and l.translation is not null and (l.translation<>l.source or l.translation ~ '[؀-ۿ]');
 return jsonb_build_object('entries',page,'next',case when has_more then last_id::text else null end,'total',total_n);
end $$;
revoke all on function public.mirsa_runtime_refresh_page(text,text,text,uuid,integer) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_refresh_page(text,text,text,uuid,integer) to service_role;

-- Targeted lookup for the dictionary flow: entries for exactly the requested
-- sources. The handler used to fetch the whole dictionary on every dictionary
-- call and filter in memory; with 50k labels that is a full-table read per
-- group. This keeps dictionary/store traffic O(batch).
create or replace function public.mirsa_runtime_lookup(p_hash text,p_bundle text,p_revision text,p_sources jsonb)
returns jsonb language sql security definer set search_path='' as $$
 -- Same split as refresh (patch #10): capability on the exact bundle ID,
 -- labels on the store bundle.
 select coalesce(jsonb_agg(jsonb_build_object('source',l.source,'translation',l.translation,'version',l.version,'provenance',coalesce(l.provenance,'kat')) order by l.id),'[]'::jsonb)
 from public.mirsa_runtime_labels l join public.mirsa_runtime_caps c on c.user_id=l.user_id and c.revision=l.revision
 where c.token_hash=p_hash and not c.revoked and c.expires_at>clock_timestamp() and c.bundle_id=p_bundle and c.revision=p_revision and l.bundle_id=public.mirsa_runtime_store_bundle(p_bundle) and l.translation is not null
 and l.source in(select value from jsonb_array_elements_text(coalesce(p_sources,'[]'::jsonb)));
$$;
revoke all on function public.mirsa_runtime_lookup(text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_lookup(text,text,text,jsonb) to service_role;

-- A Kat edit is an explicit compare-and-swap, never a last-write-wins overwrite.
create or replace function public.mirsa_runtime_review(p_id uuid,p_expected bigint,p_translation text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare l public.mirsa_runtime_labels%rowtype; r public.mirsa_runtime_reviews%rowtype;
begin
 select x.* into l from public.mirsa_runtime_labels x join public.mirsa_runtime_reviews y on y.label_id=x.id where y.id=p_id;
 if not found then raise exception 'unknown_review';end if;
 perform pg_advisory_xact_lock(hashtextextended(l.user_id::text,812589));
 select * into r from public.mirsa_runtime_reviews where id=p_id for update;
 select * into l from public.mirsa_runtime_labels where id=r.label_id for update;
 if r.status<>'pending' or l.version<>p_expected or p_translation is null or length(p_translation)<1 then raise exception using errcode='40001',message='review_conflict_or_invalid';end if;
 update public.mirsa_runtime_labels set translation=p_translation,provenance='kat',version=version+1,resolved_at=clock_timestamp() where id=l.id returning * into l;
 update public.mirsa_runtime_reviews set status=case when id=p_id then 'approved' else 'superseded' end,reviewed_at=clock_timestamp() where label_id=l.id and status='pending';
 return jsonb_build_object('id',r.id,'resolved',true,'version',l.version,'provenance','kat');
end $$;
revoke all on function public.mirsa_runtime_review(uuid,bigint,text) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_review(uuid,bigint,text) to service_role;

-- A Muse review is the same explicit compare-and-swap as a Kat review,
-- but the correction is recorded with provenance 'muse' so it wins over
-- the Gemini provider output (the client accepts 'kat' and 'muse' as
-- canonical). Deployed by Supabase migration, not by this branch.
create or replace function public.mirsa_runtime_review_muse(p_id uuid,p_expected bigint,p_translation text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare l public.mirsa_runtime_labels%rowtype; r public.mirsa_runtime_reviews%rowtype;
begin
 select x.* into l from public.mirsa_runtime_labels x join public.mirsa_runtime_reviews y on y.label_id=x.id where y.id=p_id;
 if not found then raise exception 'unknown_review';end if;
 perform pg_advisory_xact_lock(hashtextextended(l.user_id::text,812589));
 select * into r from public.mirsa_runtime_reviews where id=p_id for update;
 select * into l from public.mirsa_runtime_labels where id=r.label_id for update;
 if r.status<>'pending' or l.version<>p_expected or p_translation is null or length(p_translation)<1 then raise exception using errcode='40001',message='review_conflict_or_invalid';end if;
 update public.mirsa_runtime_labels set translation=p_translation,provenance='muse',version=version+1,resolved_at=clock_timestamp() where id=l.id returning * into l;
 update public.mirsa_runtime_reviews set status=case when id=p_id then 'approved' else 'superseded' end,reviewed_at=clock_timestamp() where label_id=l.id and status='pending';
 return jsonb_build_object('id',r.id,'resolved',true,'version',l.version,'provenance','muse');
end $$;
revoke all on function public.mirsa_runtime_review_muse(uuid,bigint,text) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_review_muse(uuid,bigint,text) to service_role;

-- Immutable metadata batches make a crash after relay acceptance replay the exact same event.
create table if not exists public.mirsa_runtime_batches (
 id uuid primary key default gen_random_uuid(),
 kind text not null check(kind in ('missing','review')),
 entries jsonb not null check(jsonb_typeof(entries)='array' and jsonb_array_length(entries) between 1 and 32),
 created_at timestamptz not null default clock_timestamp(), notified_at timestamptz
);
alter table public.mirsa_runtime_batches enable row level security;
revoke all on public.mirsa_runtime_batches from public,anon,authenticated;
grant select,insert,update,delete on public.mirsa_runtime_batches to service_role;

-- Shared provider budget, single credential/model. DB row lock serializes all workers.
create table if not exists public.mirsa_runtime_provider_budget(
 singleton boolean primary key default true check(singleton),
 next_at timestamptz not null default '-infinity', failures integer not null default 0 check(failures between 0 and 4)
);
insert into public.mirsa_runtime_provider_budget(singleton) values(true) on conflict do nothing;
alter table public.mirsa_runtime_provider_budget enable row level security;
revoke all on public.mirsa_runtime_provider_budget from public,anon,authenticated;
grant select,update on public.mirsa_runtime_provider_budget to service_role;
create or replace function public.mirsa_runtime_provider_slot()
returns boolean language plpgsql security definer set search_path='' as $$
begin
 -- At most five calls in any rolling minute, including retries and all accounts.
 update public.mirsa_runtime_provider_budget set next_at=clock_timestamp()+interval '13 seconds'
 where singleton and next_at<=clock_timestamp();
 return found;
end $$;
create or replace function public.mirsa_runtime_provider_backoff()
returns boolean language plpgsql security definer set search_path='' as $$
begin
 -- Retry is deferred to a future batch, never sleeps/blocks rendering or floods another worker.
 update public.mirsa_runtime_provider_budget set failures=least(4,failures+1),
 next_at=greatest(next_at,clock_timestamp()+make_interval(secs=>least(240,15*power(2,failures+1)::integer))) where singleton;
 return found;
end $$;
-- The receipt is read back from committed LABEL rows, not review rows: an
-- auto-kept label (fragment, sticky reviewed translation) has a committed
-- label but no review row, and the old inner join dropped it from the
-- receipt, so the server failed the whole group with queue_unavailable
-- (NusaNX: 28 fragment labels broke both first groups). reviewId/kind are
-- null for such labels; the client accepts a null review pair.
create or replace function public.mirsa_runtime_receipt(p_hash text,p_bundle text,p_revision text,p_items jsonb)
returns jsonb language sql security definer set search_path='' as $$
 -- Same split as refresh (patch #10): capability on the exact bundle ID,
 -- labels on the store bundle.
 select coalesce(jsonb_agg(jsonb_build_object('source',l.source,'labelId',l.id,'reviewId',r.id,'kind',r.kind,'version',l.version) order by l.id),'[]'::jsonb)
 from public.mirsa_runtime_labels l join public.mirsa_runtime_caps c
 on c.user_id=l.user_id and c.revision=l.revision
 left join lateral(select id,kind from public.mirsa_runtime_reviews where label_id=l.id order by created_at,id limit 1) r on true
 where c.token_hash=p_hash and not c.revoked and c.expires_at>clock_timestamp() and c.bundle_id=p_bundle and c.revision=p_revision
 and l.bundle_id=public.mirsa_runtime_store_bundle(p_bundle)
 and l.source in(select value->>'text' from jsonb_array_elements(p_items));
$$;
revoke all on function public.mirsa_runtime_provider_slot(),public.mirsa_runtime_provider_backoff(),public.mirsa_runtime_receipt(text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.mirsa_runtime_provider_slot(),public.mirsa_runtime_provider_backoff(),public.mirsa_runtime_receipt(text,text,text,jsonb) to service_role;
