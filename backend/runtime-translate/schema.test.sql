-- Run only in disposable local Postgres with schema.sql installed and fixture auth user.
begin;
insert into auth.users(id) values ('11111111-1111-4111-8111-111111111111');
insert into public.mirsa_runtime_caps(token_hash,user_id,bundle_id,revision,expires_at) values
 (repeat('a',64),'11111111-1111-4111-8111-111111111111','com.example.app',repeat('b',64),now()+interval '1 day');
do $$
declare ok boolean; i integer;
begin
 if has_function_privilege('authenticated','public.mirsa_runtime_reserve(uuid,text,text,text,text,integer)','execute') then raise exception 'RPC exposed'; end if;
 if has_table_privilege('authenticated','public.mirsa_runtime_caps','select') then raise exception 'caps exposed'; end if;
 ok := public.mirsa_runtime_reserve(null,repeat('a',64),'com.other.app',repeat('b',64),'missing',1);
 if ok then raise exception 'cross app'; end if;
 ok := public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('c',64),'missing',1);
 if ok then raise exception 'cross revision'; end if;
 update public.mirsa_runtime_caps set expires_at=now()-interval '1 minute';
 if public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'expired'; end if;
 update public.mirsa_runtime_caps set expires_at=now()+interval '1 day',revoked=true;
 if public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'revoked'; end if;
 update public.mirsa_runtime_caps set revoked=false;
 for i in 1..300 loop
 if not public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'early quota'; end if;
 end loop;
 if public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'minute limit'; end if;
 update public.mirsa_runtime_usage set minute=now()-interval '2 minutes';
 update public.mirsa_runtime_caps set chars=4000000;
 if public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'cap chars'; end if;
 update public.mirsa_runtime_caps set chars=0,requests=10000;
 if public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'cap requests'; end if;
 update public.mirsa_runtime_caps set requests=0;
 update public.mirsa_runtime_usage set requests=5000;
 if public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'user requests'; end if;
 update public.mirsa_runtime_usage set requests=0,chars=4000000;
 if public.mirsa_runtime_reserve(null,repeat('a',64),'com.example.app',repeat('b',64),'missing',1) then raise exception 'user chars'; end if;
 update public.mirsa_runtime_usage set chars=0,issues=12;
 if public.mirsa_runtime_reserve('11111111-1111-4111-8111-111111111111',null,'com.example.app',repeat('b',64),'issue',0) then raise exception 'issue limit'; end if;
end $$;
do $$
declare rid uuid; v bigint; tr text; pv text; n integer;
begin
 -- Fragments are kept automatically; real short words are not.
 if not public.mirsa_runtime_is_fragment('!A') then raise exception 'fragment !A'; end if;
 if not public.mirsa_runtime_is_fragment('%.4f, %.4f · %.0fm') then raise exception 'fragment format'; end if;
 if not public.mirsa_runtime_is_fragment('·') then raise exception 'fragment dot'; end if;
 if not public.mirsa_runtime_is_fragment('N') then raise exception 'fragment N'; end if;
 if public.mirsa_runtime_is_fragment('OK') then raise exception 'OK is a word'; end if;
 if public.mirsa_runtime_is_fragment('Off') then raise exception 'Off is a word'; end if;
 if public.mirsa_runtime_is_fragment('%d s') then raise exception 'unit is a word'; end if;
 if public.mirsa_runtime_is_fragment('New name') then raise exception 'words are not fragments'; end if;
 if public.mirsa_runtime_is_fragment('设置') then raise exception 'CJK is text'; end if;
 -- A second revision for the same fixture user.
 insert into public.mirsa_runtime_caps(token_hash,user_id,bundle_id,revision,expires_at) values
  (repeat('d',64),'11111111-1111-4111-8111-111111111111','com.example.app',repeat('c',64),now()+interval '1 day');
 -- Queue a real string, review it, then re-queue it under the new revision:
 -- the reviewed translation carries over and no review row is opened.
 perform public.mirsa_runtime_queue(repeat('a',64),'com.example.app',repeat('b',64),'[{"text":"Hello world"}]'::jsonb);
 select r.id, l.version into rid, v from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where l.source='Hello world' and r.kind='missing' and r.status='pending';
 if rid is null then raise exception 'missing review not created'; end if;
 perform public.mirsa_runtime_review_muse(rid, v, 'مرحبا بالعالم');
 perform public.mirsa_runtime_queue(repeat('d',64),'com.example.app',repeat('c',64),'[{"text":"Hello world"}]'::jsonb);
 select translation, provenance into tr, pv from public.mirsa_runtime_labels where bundle_id='com.example.app' and revision=repeat('c',64) and source='Hello world';
 if tr is distinct from 'مرحبا بالعالم' or pv is distinct from 'muse' then raise exception 'reviewed translation did not carry over'; end if;
 select count(*) into n from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where l.bundle_id='com.example.app' and l.revision=repeat('c',64) and l.source='Hello world' and r.status='pending';
 if n <> 0 then raise exception 'carried-over text re-queued'; end if;
 -- A fragment under the new revision is kept as-is, with no review row.
 perform public.mirsa_runtime_queue(repeat('d',64),'com.example.app',repeat('c',64),'[{"text":"!A"}]'::jsonb);
 select translation, provenance into tr, pv from public.mirsa_runtime_labels where bundle_id='com.example.app' and revision=repeat('c',64) and source='!A';
 if tr is distinct from '!A' or pv is distinct from 'muse' then raise exception 'fragment not auto-kept'; end if;
 select count(*) into n from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where l.bundle_id='com.example.app' and l.revision=repeat('c',64) and l.source='!A' and r.status='pending';
 if n <> 0 then raise exception 'fragment reached the queue'; end if;
 -- A provider store must never overwrite a reviewed translation.
 perform public.mirsa_runtime_store(repeat('d',64),'com.example.app',repeat('c',64),'[{"source":"Hello world","translation":"أهلا بالعالم"}]'::jsonb);
 select translation, provenance into tr, pv from public.mirsa_runtime_labels where bundle_id='com.example.app' and revision=repeat('c',64) and source='Hello world';
 if tr is distinct from 'مرحبا بالعالم' or pv is distinct from 'muse' then raise exception 'store overwrote a reviewed translation'; end if;
 select count(*) into n from public.mirsa_runtime_reviews r join public.mirsa_runtime_labels l on l.id=r.label_id where l.bundle_id='com.example.app' and l.revision=repeat('c',64) and l.source='Hello world' and r.status='pending';
 if n <> 0 then raise exception 'store reopened review for a reviewed text'; end if;
end $$;
rollback;
