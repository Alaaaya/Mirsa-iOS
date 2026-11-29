-- Synthetic fixture in disposable test-postgres DB only. Never run in live relay DB.
-- A full 50k-text signing at the SQL layer: queue 50k texts in 128-item
-- groups (exactly as the signer sends them), seed canonical translations,
-- then page the refresh to the end and prove every text came back exactly
-- once, every page under the 8MiB transport cap, and the byte bound splits
-- long-translation pages instead of failing them.
begin;
insert into auth.users values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd');
insert into public.mirsa_runtime_caps(token_hash,user_id,bundle_id,revision,expires_at)
values(repeat('d',64),'dddddddd-dddd-4ddd-8ddd-dddddddddddd','com.example.signing50k',repeat('d',64),now()+interval '1 day');
do $$
declare batch jsonb; i integer; n integer;
begin
 for i in 0..390 loop
  select jsonb_agg(jsonb_build_object('text','Menu item '||lpad(x::text,5,'0')||' with more public interface context before confirming selection')) into batch from generate_series(i*128,least(i*128+127,49999)) x;
  n:=public.mirsa_runtime_queue(repeat('d',64),'com.example.signing50k',repeat('d',64),batch);
  if n<>jsonb_array_length(batch) then raise exception 'queue fixture lost rows in batch %', i;end if;
 end loop;
 if (select count(*) from public.mirsa_runtime_labels where user_id='dddddddd-dddd-4ddd-8ddd-dddddddddddd')<>50000 then raise exception '50k queue incomplete';end if;
 if (select count(*) from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where l.user_id='dddddddd-dddd-4ddd-8ddd-dddddddddddd')<>50000 then raise exception '50k outbox incomplete';end if;
 -- Canonical translations for all 50k, as the provider/store would leave them.
 update public.mirsa_runtime_labels set translation='خيار من قائمة التطبيق لعرض تفاصيل العنصر المحدد',provenance='kat',version=2 where user_id='dddddddd-dddd-4ddd-8ddd-dddddddddddd';
 -- The first 2000 labels get very long translations (3000 chars each): the
 -- byte bound must split the first pages instead of returning a >8MiB page.
 update public.mirsa_runtime_labels set translation=repeat('ش',3000)
 where id in (select id from public.mirsa_runtime_labels where user_id='dddddddd-dddd-4ddd-8ddd-dddddddddddd' order by id limit 2000);
 raise notice '50k queued and translated, first 2000 with 3000-char translations';
end $$;
do $$
declare page jsonb; cursor uuid := null; pages integer := 0; total integer := 0; first_count integer := 0;
begin
 create temp table seen50k(source text primary key);
 loop
  page := public.mirsa_runtime_refresh_page(repeat('d',64),'com.example.signing50k',repeat('d',64),cursor,5000);
  pages := pages + 1;
  if pages = 1 then first_count := jsonb_array_length(page->'entries'); end if;
  if jsonb_array_length(page->'entries') = 0 then raise exception 'empty page %', pages; end if;
  if octet_length(page::text) >= 8388608 then raise exception 'page % exceeds 8MiB', pages; end if;
  if (page->>'total')::bigint <> 50000 then raise exception 'total is not 50000'; end if;
  insert into seen50k(source) select x->>'source' from jsonb_array_elements(page->'entries') x
   on conflict (source) do nothing;
  total := total + jsonb_array_length(page->'entries');
  exit when page->>'next' is null;
  cursor := (page->>'next')::uuid;
  if pages > 100 then raise exception 'paging loop did not terminate'; end if;
 end loop;
 if total <> 50000 then raise exception 'paged refresh returned % rows, expected 50000', total; end if;
 if (select count(*) from seen50k) <> 50000 then raise exception 'duplicate or missing sources in paged refresh'; end if;
 -- The byte bound split the first page (2000 long translations): it must
 -- hold far fewer than 5000 rows, yet paging still completed all 50k.
 if first_count >= 5000 or first_count < 100 then raise exception 'first page count %: byte bound did not split long pages', first_count; end if;
 raise notice '50k paged refresh PASS: % pages, % rows, all distinct, first page % rows (byte bound)', pages, total, first_count;
end $$;
do $$
declare v jsonb;
begin
 -- Targeted lookup returns exactly the requested sources, nothing else.
 v:=public.mirsa_runtime_lookup(repeat('d',64),'com.example.signing50k',repeat('d',64),
   '["Menu item 00000 with more public interface context before confirming selection","Menu item 49999 with more public interface context before confirming selection","No such label"]'::jsonb);
 if jsonb_array_length(v)<>2 then raise exception 'lookup spot check failed';end if;
 if exists(select 1 from jsonb_array_elements(v) x where x->>'translation' is null) then raise exception 'lookup returned an untranslated label';end if;
 -- The old unpaginated refresh still returns all 50k (no total cap there
 -- either now); it is only the transport that pages.
 v:=public.mirsa_runtime_refresh(repeat('d',64),'com.example.signing50k',repeat('d',64));
 if jsonb_array_length(v)<>50000 then raise exception 'unpaginated refresh returned % rows', jsonb_array_length(v);end if;
 raise notice '50k lookup + unpaginated refresh PASS';
end $$;
rollback;
