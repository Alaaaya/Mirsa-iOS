begin;
-- Linked-device copies (patch #10): the .mirsa copy shares the official
-- copy's translation store (keyed by the base bundle ID) while capability
-- checks stay exact per copy.
insert into auth.users values ('44444444-4444-4444-8444-444444444444');
insert into public.mirsa_runtime_caps(token_hash,user_id,bundle_id,revision,expires_at)
values(repeat('e',64),'44444444-4444-4444-8444-444444444444','net.whatsapp.WhatsApp',repeat('c',64),now()+interval '1 day'),
      (repeat('d',64),'44444444-4444-4444-8444-444444444444','net.whatsapp.WhatsApp.mirsa',repeat('c',64),now()+interval '1 day'),
      (repeat('a',64),'44444444-4444-4444-8444-444444444444','net.whatsapp.WhatsApp',repeat('b',64),now()+interval '1 day'),
      (repeat('9',64),'44444444-4444-4444-8444-444444444444','net.whatsapp.WhatsApp.mirsa',repeat('b',64),now()+interval '1 day');
do $$
declare v jsonb; n integer; rid uuid;
begin
 -- The store-bundle helper strips ".mirsa" only when the remainder still has a dot.
 if public.mirsa_runtime_store_bundle('net.whatsapp.WhatsApp.mirsa')<>'net.whatsapp.WhatsApp' then raise exception 'suffix not stripped'; end if;
 if public.mirsa_runtime_store_bundle('net.whatsapp.WhatsApp')<>'net.whatsapp.WhatsApp' then raise exception 'base changed'; end if;
 if public.mirsa_runtime_store_bundle('com.alaa.mirsa')<>'com.alaa' then raise exception 'mirsa own bundle not stripped'; end if;
 if public.mirsa_runtime_store_bundle('x.mirsa')<>'x.mirsa' then raise exception 'dotless remainder stripped'; end if;
 -- A Gemini translation stored by the official copy is visible to the .mirsa copy.
 if public.mirsa_runtime_store(repeat('e',64),'net.whatsapp.WhatsApp',repeat('c',64),'[{"source":"Settings","translation":"الإعدادات"}]')<>1 then raise exception 'base store failed'; end if;
 if not jsonb_path_exists(public.mirsa_runtime_refresh(repeat('d',64),'net.whatsapp.WhatsApp.mirsa',repeat('c',64)),'$[*] ? (@.source == "Settings" && @.translation == "الإعدادات")') then raise exception 'linked copy cannot read base dictionary'; end if;
 -- A text queued by the .mirsa copy lands under the base bundle ID, never under .mirsa.
 n:=public.mirsa_runtime_queue(repeat('d',64),'net.whatsapp.WhatsApp.mirsa',repeat('c',64),'[{"text":"Chats"}]');
 if n<>1 then raise exception 'linked queue failed'; end if;
 if exists(select 1 from public.mirsa_runtime_labels where bundle_id='net.whatsapp.WhatsApp.mirsa') then raise exception 'label stored under linked bundle'; end if;
 if not exists(select 1 from public.mirsa_runtime_labels where bundle_id='net.whatsapp.WhatsApp' and revision=repeat('c',64) and source='Chats' and translation is null) then raise exception 'linked queue not under base bundle'; end if;
 -- A Gemini translation stored by the .mirsa copy is visible to the official copy,
 -- via lookup and the paginated refresh too.
 if public.mirsa_runtime_store(repeat('d',64),'net.whatsapp.WhatsApp.mirsa',repeat('c',64),'[{"source":"Chats","translation":"المحادثات"}]')<>1 then raise exception 'linked store failed'; end if;
 if not jsonb_path_exists(public.mirsa_runtime_lookup(repeat('e',64),'net.whatsapp.WhatsApp',repeat('c',64),'["Chats"]'),'$[*] ? (@.source == "Chats" && @.translation == "المحادثات")') then raise exception 'base copy cannot lookup linked store'; end if;
 v:=public.mirsa_runtime_refresh_page(repeat('d',64),'net.whatsapp.WhatsApp.mirsa',repeat('c',64),null,5000);
 if (v->>'total')::bigint<>2 then raise exception 'refresh_page total wrong'; end if;
 if not jsonb_path_exists(v->'entries','$[*] ? (@.source == "Chats" && @.translation == "المحادثات")') then raise exception 'refresh_page missing linked entry'; end if;
 v:=public.mirsa_runtime_receipt(repeat('d',64),'net.whatsapp.WhatsApp.mirsa',repeat('c',64),'[{"text":"Chats"}]');
 if not jsonb_path_exists(v,'$[*] ? (@.source == "Chats" && @.labelId != null)') then raise exception 'receipt missing linked entry'; end if;
 -- A Kat-reviewed translation is sticky across the alias: queueing the same
 -- text from the .mirsa copy under a new revision carries the Kat
 -- translation over immediately, with no new review row.
 select r.id into rid from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where l.source='Settings' and r.kind='review';
 perform public.mirsa_runtime_review(rid,2,'الإعدادات المعتمدة');
 n:=public.mirsa_runtime_queue(repeat('9',64),'net.whatsapp.WhatsApp.mirsa',repeat('b',64),'[{"text":"Settings"}]');
 if n<>1 then raise exception 'sticky linked queue failed'; end if;
 if not exists(select 1 from public.mirsa_runtime_labels where bundle_id='net.whatsapp.WhatsApp' and revision=repeat('b',64) and source='Settings' and translation='الإعدادات المعتمدة' and provenance='kat') then raise exception 'Kat translation not sticky across alias'; end if;
 if not jsonb_path_exists(public.mirsa_runtime_refresh(repeat('9',64),'net.whatsapp.WhatsApp.mirsa',repeat('b',64)),'$[*] ? (@.source == "Settings" && @.translation == "الإعدادات المعتمدة" && @.provenance == "kat")') then raise exception 'sticky Kat translation not visible to linked copy'; end if;
 -- Capability isolation stays exact: the .mirsa token cannot act as the
 -- base bundle, and reserve keeps separate rate buckets per copy.
 if public.mirsa_runtime_queue(repeat('d',64),'net.whatsapp.WhatsApp',repeat('c',64),'[{"text":"Other"}]')<>0 then raise exception 'linked token acted as base'; end if;
 if public.mirsa_runtime_reserve(null,repeat('d',64),'net.whatsapp.WhatsApp',repeat('c',64),'dictionary',1) then raise exception 'reserve accepted wrong bundle'; end if;
 if not public.mirsa_runtime_reserve(null,repeat('d',64),'net.whatsapp.WhatsApp.mirsa',repeat('c',64),'dictionary',1) then raise exception 'reserve rejected exact bundle'; end if;
end $$;
rollback;
