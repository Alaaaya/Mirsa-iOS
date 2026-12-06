create table public.mirsa_bot_voice_replies(
 id uuid primary key,
 thread_id uuid not null references public.mirsa_chat_threads(id) on delete cascade,
 user_id uuid not null,device uuid not null,
 request_id uuid not null references public.mirsa_chat_messages(id) on delete cascade,
 message_id uuid unique references public.mirsa_chat_messages(id) on delete cascade,
 request_hash text not null,request_created_at timestamptz not null,
 reviewed_text text not null check(length(reviewed_text) between 1 and 4000),
 request_evidence text not null check(octet_length(request_evidence) between 1 and 2000),
 context_sha256 text not null check(context_sha256 ~ '^[a-f0-9]{64}$'),
 payload_sha256 text not null check(payload_sha256 ~ '^[a-f0-9]{64}$'),
 sha256 text not null check(sha256 ~ '^[a-f0-9]{64}$'),
 size integer not null check(size between 32 and 5242880),duration_ms integer not null check(duration_ms between 1 and 300000),
 mime text not null default 'audio/mp4' check(mime='audio/mp4'),name text not null default 'voice-reply.m4a',
 voice text not null check(voice in ('Charon','Leda')),provider text not null check(provider in ('gemini','edge')),
 object_key text not null unique,status text not null default 'pending' check(status in ('pending','ready','deleted')),
 committed_at timestamptz,created_at timestamptz not null default clock_timestamp(),expires_at timestamptz not null default clock_timestamp()+interval '7 days'
);
create unique index mirsa_bot_voice_request_once on public.mirsa_bot_voice_replies(request_id) where status<>'deleted';
alter table public.mirsa_bot_voice_replies enable row level security;
revoke all on public.mirsa_bot_voice_replies from public,anon,authenticated;
grant all on public.mirsa_bot_voice_replies to service_role;
create function public.mirsa_bot_voice_commit(p_data jsonb,p_payload_sha text,p_expected text,p_finish boolean)
returns jsonb language plpgsql security definer set search_path=public,extensions,pg_temp as $$
declare a mirsa_bot_voice_replies;m mirsa_chat_messages;t mirsa_chat_threads;c jsonb;v jsonb;
 tid uuid:=(p_data->>'threadID')::uuid;aid uuid:=(p_data->>'id')::uuid;rid uuid:=(p_data->>'requestMessageID')::uuid;
begin
 perform pg_advisory_xact_lock(hashtextextended(tid::text,712906));
 select * into t from mirsa_chat_threads where id=tid and deleted_at is null;
 if not found then return jsonb_build_object('error','not_found');end if;
 select * into m from mirsa_chat_messages where id=rid and thread_id=tid and user_id=t.user_id and device=t.device and role='user';
 if not found then return jsonb_build_object('error','request_scope');end if;
 select * into a from mirsa_bot_voice_replies where id=aid;
 if found then
  if a.thread_id<>tid or a.user_id<>t.user_id or a.device<>t.device or a.request_id<>rid or a.payload_sha256<>p_payload_sha or a.request_hash<>m.request_hash or a.request_created_at<>m.created_at then return jsonb_build_object('error','audio_reply_conflict');end if;
  if a.status='deleted' or a.expires_at<=clock_timestamp() then return jsonb_build_object('error','audio_expired');end if;
  if a.status='ready' then
   if not exists(select 1 from mirsa_chat_messages where id=a.message_id and role='kat' and auto_parent=rid and result->'voice'->>'sha256'=a.sha256) then return jsonb_build_object('error','audio_reply_binding');end if;
   return jsonb_build_object('item',to_jsonb(a),'message',(select to_jsonb(z) from mirsa_chat_messages z where id=a.message_id),'replayed',true);
  end if;
 end if;
 if p_data->'requestedByUser' is distinct from 'true'::jsonb or nullif(btrim(p_data->>'requestEvidence'),'') is null
 or octet_length(p_data->>'requestEvidence')>2000 or length(p_data->>'reviewedText') not between 1 and 4000
 or p_payload_sha !~ '^[a-f0-9]{64}$' or p_data->>'sha256' !~ '^[a-f0-9]{64}$'
 or p_data->>'contextSHA256' !~ '^[a-f0-9]{64}$' then return jsonb_build_object('error','review_required');end if;
 if not mirsa_chat_ai_enabled() then return jsonb_build_object('error','ai_paused');end if;
 if mirsa_voice_pending_review(tid,t.user_id,t.device) is distinct from false then return jsonb_build_object('error','audio_review_required');end if;
 if exists(select 1 from mirsa_chat_messages where thread_id=tid and role='user' and (created_at,id)>(m.created_at,m.id)) then return jsonb_build_object('error','superseded');end if;
 if exists(select 1 from mirsa_chat_messages where thread_id=tid and role='kat' and (auto_parent=rid or created_at>=m.created_at))
 or exists(select 1 from mirsa23_reactions where message_id=rid and actor='kat') then return jsonb_build_object('error','already_replied');end if;
 c:=mirsa_refusal_context(tid,t.user_id,t.device);
 if c->>'stateToken' is distinct from p_expected then return jsonb_build_object('error','context_changed');end if;
 if a.id is null then
  if p_finish then return jsonb_build_object('error','reservation_required');end if;
  if exists(select 1 from mirsa_bot_voice_replies where request_id=rid and status<>'deleted') then return jsonb_build_object('error','audio_reply_conflict');end if;
  insert into mirsa_bot_voice_replies(id,thread_id,user_id,device,request_id,request_hash,request_created_at,reviewed_text,request_evidence,context_sha256,payload_sha256,sha256,size,duration_ms,voice,provider,object_key)
  values(aid,tid,t.user_id,t.device,rid,m.request_hash,m.created_at,p_data->>'reviewedText',p_data->>'requestEvidence',p_data->>'contextSHA256',p_payload_sha,p_data->>'sha256',(p_data->>'size')::integer,(p_data->>'durationMS')::integer,p_data->>'voice',p_data->>'provider',t.user_id||'/'||t.device||'/bot-'||aid) returning * into a;
 end if;
 if p_finish then
  v:=jsonb_build_object('id',a.id,'kind','audio','name',a.name,'mime',a.mime,'size',a.size,'sha256',a.sha256,'durationMS',a.duration_ms,'expiresAt',a.expires_at);
  insert into mirsa_chat_messages(id,thread_id,user_id,device,role,text,request_hash,auto_parent,result)
  values(a.id,tid,t.user_id,t.device,'kat','',a.payload_sha256,rid,jsonb_build_object('voice',v,'reviewedAudio',jsonb_build_object('requestMessageID',rid,'textSHA256',encode(digest(convert_to(a.reviewed_text,'UTF8'),'sha256'),'hex')))) returning * into m;
  update mirsa_bot_voice_replies set status='ready',message_id=m.id,committed_at=clock_timestamp() where id=a.id returning * into a;
  update mirsa_chat_threads set status='answered',updated_at=greatest(clock_timestamp(),updated_at+interval '1 microsecond') where id=tid;
  return jsonb_build_object('item',to_jsonb(a),'message',to_jsonb(m),'replayed',false);
 end if;
 return jsonb_build_object('item',to_jsonb(a),'replayed',false);
end $$;
revoke all on function public.mirsa_bot_voice_commit(jsonb,text,text,boolean) from public,anon,authenticated;
grant execute on function public.mirsa_bot_voice_commit(jsonb,text,text,boolean) to service_role;

-- Trusted guard projection. Expiry limits playback ONLY, never historical answer.
create function public.mirsa_bot_voice_answer_projection(p_thread uuid,p_user uuid,p_device uuid)
returns jsonb language sql stable security definer set search_path=public,pg_temp as $$
 select jsonb_build_object('answers',coalesce(jsonb_agg(jsonb_build_object(
 'threadID',a.thread_id,'userID',a.user_id,'deviceID',a.device,
 'requestMessageID',a.request_id,'messageID',a.message_id,'attachmentID',a.id,
 'status',a.status,'committed',true,'committedAt',a.committed_at,
 'kind','audio','mime',a.mime,'name',a.name,'size',a.size,'sha256',a.sha256,'durationMS',a.duration_ms,
 'expiresAt',a.expires_at,'attachmentAvailable',a.expires_at>now(),
 'requestCreatedAt',a.request_created_at,'requestHash',a.request_hash
 ) order by a.committed_at,a.id),'[]'::jsonb))
 from mirsa_bot_voice_replies a
 join mirsa_chat_threads t on t.id=a.thread_id and t.user_id=a.user_id and t.device=a.device and t.deleted_at is null
 join mirsa_chat_messages r on r.id=a.request_id and r.thread_id=a.thread_id and r.user_id=a.user_id and r.device=a.device and r.role='user' and r.request_hash=a.request_hash and r.created_at=a.request_created_at
 join mirsa_chat_messages m on m.id=a.message_id and m.id=a.id and m.thread_id=a.thread_id and m.user_id=a.user_id and m.device=a.device and m.role='kat' and m.auto_parent=a.request_id and m.request_hash=a.payload_sha256
 where a.thread_id=p_thread and a.user_id=p_user and a.device=p_device and a.status='ready' and a.committed_at is not null
 and m.text='' and m.result->'voice'=jsonb_build_object('id',a.id,'kind','audio','name',a.name,'mime',a.mime,'size',a.size,'sha256',a.sha256,'durationMS',a.duration_ms,'expiresAt',a.expires_at)
 and m.result->'reviewedAudio'->>'requestMessageID'=a.request_id::text;
$$;
revoke all on function public.mirsa_bot_voice_answer_projection(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.mirsa_bot_voice_answer_projection(uuid,uuid,uuid) to service_role;
