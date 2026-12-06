-- STAGING ONLY.
CREATE OR REPLACE FUNCTION public.mirsa_reply_silent_hold(p_message uuid, p_user uuid, p_device uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare m mirsa_chat_messages; evidence jsonb;
begin
 if p_reason not in ('image_review','uncertainty') then return jsonb_build_object('error','bad_reason');end if;
 select * into m from mirsa_chat_messages where id=p_message and user_id=p_user and device=p_device and role='user';
 if not found then return jsonb_build_object('error','not_found');end if;
 perform pg_advisory_xact_lock(hashtextextended(m.thread_id::text,712906));
 if not exists(select 1 from mirsa_chat_threads where id=m.thread_id and user_id=p_user and device=p_device and deleted_at is null) then return jsonb_build_object('error','not_found');end if;
 -- Independent direct evidence read also works when the composite context RPC fails.
 select jsonb_build_object(
 'messages',coalesce((select jsonb_agg(to_jsonb(x) order by created_at,id) from mirsa_chat_messages x where thread_id=m.thread_id and user_id=p_user and device=p_device),'[]'::jsonb),
 'requests',coalesce((select jsonb_agg(to_jsonb(x)) from mirsa_forge_precise x where chat_id=m.thread_id and user_id=p_user and device=p_device),'[]'::jsonb),
 'lifecycle',coalesce((select jsonb_agg(to_jsonb(x)) from mirsa_request_lifecycle x where thread_id=m.thread_id and user_id=p_user and device=p_device),'[]'::jsonb),
 'originals',coalesce((select jsonb_agg(to_jsonb(x)) from mirsa_create_originals x where thread_id=m.thread_id and user_id=p_user and device=p_device),'[]'::jsonb),
 'imageEvidence',coalesce((select jsonb_agg(jsonb_build_object('messageID',id,'key',screenshot_key,'sha256',screenshot_sha256)) from mirsa_chat_messages where thread_id=m.thread_id and user_id=p_user and device=p_device and screenshot_key is not null),'[]'::jsonb)
 ) into evidence;
 insert into mirsa_refusal_reviews(id,thread_id,user_id,device,reason) values(m.id,m.thread_id,p_user,p_device,p_reason) on conflict(id) do nothing;
 insert into mirsa_reply_gate_escalations(message_id,thread_id,user_id,device,reason,context)
 values(m.id,m.thread_id,p_user,p_device,p_reason,evidence)
 on conflict(message_id) do update set context=excluded.context;
 -- Awaiting a scoped operator reply is pending, never answered from routing alone.
 -- Preserve genuine active builds. No forge job or auto-enable is created.
 update mirsa_chat_threads set status='queued',updated_at=clock_timestamp()
 where id=m.thread_id and user_id=p_user and device=p_device
 and status='answered' and not exists(
 select 1 from mirsa_forge_precise where chat_id=m.thread_id and status in ('queued','building'));
 return jsonb_build_object('id',m.id,'threadID',m.thread_id,'status','refusal-review','silent',true);
end $function$
