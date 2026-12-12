-- Disposable database only. Keep-as-is queue dispositions are not Arabic translations.
begin;
insert into auth.users values ('ffffffff-ffff-4fff-8fff-ffffffffffff');
insert into public.mirsa_runtime_caps(token_hash,user_id,bundle_id,revision,expires_at)
values(repeat('f',64),'ffffffff-ffff-4fff-8fff-ffffffffffff','com.example.canonicalfragments',repeat('f',64),now()+interval '1 day');
-- Deliberately ordered IDs exercise cursor/count/has_more with excluded rows
-- before, between, and after exported translations.
insert into public.mirsa_runtime_labels(id,user_id,bundle_id,revision,source,translation,provenance)
select ('00000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 'ffffffff-ffff-4fff-8fff-ffffffffffff','com.example.canonicalfragments',repeat('f',64),source,translation,provenance
from (values
 (1,'RIFF','RIFF','muse'),(2,'Settings','الإعدادات','kat'),
 (3,'v16@?0@"NSError"8','v16@?0@"NSError"8','muse'),
 (4,'Runtime menu','قائمة التطبيق','muse'),(5,'plist','plist','muse'),
 (6,'العربية','العربية','muse'),(7,'appex','appex','muse')
) as fixture(n,source,translation,provenance);
do $$
declare page jsonb; cursor uuid := null; pages integer := 0; collected jsonb := '[]'; legacy jsonb;
begin
 legacy:=public.mirsa_runtime_refresh(repeat('f',64),'com.example.canonicalfragments',repeat('f',64));
 if jsonb_array_length(legacy)<>3 then raise exception 'legacy exported keep-as-is non-Arabic fragments';end if;
 loop
  page:=public.mirsa_runtime_refresh_page(repeat('f',64),'com.example.canonicalfragments',repeat('f',64),cursor,1);
  pages:=pages+1;
  if (page->>'total')::int<>3 then raise exception 'filtered total wrong';end if;
  if jsonb_array_length(page->'entries')<>1 then raise exception 'empty or oversized filtered page';end if;
  collected:=collected||(page->'entries');
  exit when page->>'next' is null;
  if pages>3 or (page->>'next')::uuid is not distinct from cursor then raise exception 'bad filtered cursor';end if;
  cursor:=(page->>'next')::uuid;
 end loop;
 if pages<>3 or collected<>legacy then raise exception 'filtered paging lost/duplicated translations';end if;
 if not jsonb_path_exists(collected,'$[*] ? (@.source == "Settings" && @.provenance == "kat")')
 or not jsonb_path_exists(collected,'$[*] ? (@.source == "Runtime menu" && @.provenance == "muse")')
 or not jsonb_path_exists(collected,'$[*] ? (@.source == "العربية")') then raise exception 'reviewed or Arabic identity entry lost';end if;
 -- Queue/lookup state must remain intact: exclusion is export-only.
 if (select count(*) from public.mirsa_runtime_labels where user_id='ffffffff-ffff-4fff-8fff-ffffffffffff')<>7 then raise exception 'stored disposition deleted';end if;
 if jsonb_array_length(public.mirsa_runtime_lookup(repeat('f',64),'com.example.canonicalfragments',repeat('f',64),'["RIFF"]'))<>1 then raise exception 'lookup lost keep disposition';end if;
 update public.mirsa_runtime_labels set translation=source where user_id='ffffffff-ffff-4fff-8fff-ffffffffffff' and source in ('Settings','Runtime menu');
 delete from public.mirsa_runtime_labels where user_id='ffffffff-ffff-4fff-8fff-ffffffffffff' and source='العربية';
 page:=public.mirsa_runtime_refresh_page(repeat('f',64),'com.example.canonicalfragments',repeat('f',64),null,1);
 if page->'entries'<>'[]'::jsonb or page->>'next' is not null or (page->>'total')::int<>0 then raise exception 'all-fragment scope did not terminate empty';end if;
 raise notice 'canonical fragment export PASS: strict Arabic entries, both reviewed provenances, exact cursors/totals, retained dispositions';
end $$;
rollback;
