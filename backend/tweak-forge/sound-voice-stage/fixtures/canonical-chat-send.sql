CREATE OR REPLACE FUNCTION public.mirsa_chat_send(p_row jsonb, p_hash text, p_new boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare t mirsa_chat_threads;m mirsa_chat_messages;u uuid:=(p_row->>'user_id')::uuid;d uuid:=(p_row->>'device')::uuid;
 admin boolean;n integer;
begin
 perform pg_advisory_xact_lock(hashtextextended(u::text,712904));
 perform pg_advisory_xact_lock(hashtextextended(mirsa_device_quota_key(d::text),712905));
 perform pg_advisory_xact_lock(hashtextextended(p_row->>'thread_id',712906));
 if not exists(select 1 from mirsa_forge_fix_devices where user_id=u and device=d::text) then return jsonb_build_object('error','not_found');end if;
 if not exists(select 1 from mirsa_forge_devices where user_id=u and device=d::text) and not exists(select 1 from mirsa_forge_admins where user_id=u and device=d::text) then return jsonb_build_object('error','not_found');end if;
 select * into m from mirsa_chat_messages where id=(p_row->>'id')::uuid;
 if found then
  if m.user_id=u and m.device=d and m.request_hash=p_hash then
   select * into t from mirsa_chat_threads where id=m.thread_id;
   if m.result ? 'rejection' then return jsonb_build_object('error',m.result->>'rejection','thread',to_jsonb(t),'message',to_jsonb(m),'replayed',true);end if;
   return jsonb_build_object('thread',to_jsonb(t),'message',to_jsonb(m),'replayed',true);
  end if;
  return jsonb_build_object('error','id_conflict');
 end if;
 admin:=exists(select 1 from mirsa_forge_admins where user_id=u and device=d::text);
 select * into t from mirsa_chat_threads where id=(p_row->>'thread_id')::uuid;
 -- Missing client-local thread IDs are first requests, regardless of the advisory flag.
 -- Existing threads must retain exact user AND device ownership; never adopt another thread.
 if t.deleted_at is not null then return jsonb_build_object('error','not_found');end if;
 if t.id is not null and (t.user_id<>u or t.device<>d) then return jsonb_build_object('error','not_found');end if;
 p_new := t.id is null;
 if p_new then
  if t.id is not null then return jsonb_build_object('error','thread_conflict');end if;
  if not admin then
   select count(*) into n from mirsa_chat_threads where (user_id=u or mirsa_device_quota_key(device::text)=mirsa_device_quota_key(d::text)) and status in ('queued','working');
   if n>=20 then return public.mirsa_chat_reject(p_row,p_hash,'active_limit');end if;
  end if;
  insert into mirsa_chat_threads(id,user_id,device,title)
   values((p_row->>'thread_id')::uuid,u,d,left(p_row->>'text',100)) returning * into t;
 else
  if t.id is null or t.user_id<>u or t.device<>d then return jsonb_build_object('error','not_found');end if;
 end if;
 select count(*) into n from mirsa_chat_messages where thread_id=t.id;
 if n>=500 then return jsonb_build_object('error','history_limit');end if;
 insert into mirsa_chat_messages(id,thread_id,user_id,device,role,text,screenshot_key,screenshot_sha256,request_hash)
 values((p_row->>'id')::uuid,t.id,u,d,'user',p_row->>'text',p_row->>'screenshot_key',p_row->>'screenshot_sha256',p_hash) returning * into m;
 if p_new then
  insert into mirsa_forge_precise(id,user_id,device,tweak_id,bundle_id,name,prompt,version,context,request_hash,screenshot_key,screenshot_sha256,channel,chat_id)
  values(t.id,u,d,t.id,'com.mirsa.request','ChatRequest',p_row->>'text',1,'{}',p_hash,p_row->>'screenshot_key',p_row->>'screenshot_sha256','chat',t.id);
 end if;
 update mirsa_chat_threads set updated_at=now(),status='queued' where id=t.id returning * into t;
 return jsonb_build_object('thread',to_jsonb(t),'message',to_jsonb(m),'replayed',false);
end $function$
