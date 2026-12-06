-- Approved existing-backend deployment snapshot. Do not reapply to a populated deployment. Additive service-only lifecycle, using the existing silent-review queue.
begin;
create table public.mirsa_sound_voice_jobs (
 id uuid primary key, user_id uuid not null references auth.users(id) on delete cascade,
 device uuid not null, thread_id uuid not null unique references public.mirsa_chat_threads(id) on delete cascade,
 request_id uuid not null unique references public.mirsa_chat_messages(id) on delete cascade,
 input_sha text not null check(input_sha ~ '^[a-f0-9]{64}$'), text text not null check(length(text) between 1 and 500 and octet_length(text)<=2000),
 target_ms integer not null check(target_ms between 1 and 60000),
 format text not null check(format in ('aac','m4a','caf','wav','aif','aiff','mp3')),
 status text not null default 'queued' check(status in ('queued','generating','ready','failed','cancelled','expired')),
 lease uuid, lease_until timestamptz, audio_id uuid, audio_purged_at timestamptz,
 created_at timestamptz not null default clock_timestamp(),
 expires_at timestamptz not null default clock_timestamp()+interval '600 seconds'
);
create index mirsa_sound_voice_owner_time on public.mirsa_sound_voice_jobs(user_id,created_at);
alter table public.mirsa_sound_voice_jobs enable row level security;
revoke all on public.mirsa_sound_voice_jobs from public,anon,authenticated;
grant all on public.mirsa_sound_voice_jobs to service_role;

create function public.mirsa_sound_voice_reserve(p_user uuid,p_device uuid,p_id uuid,p_text text,p_target integer,p_format text)
returns jsonb language plpgsql security definer set search_path=public,extensions,pg_temp as $$
declare j mirsa_sound_voice_jobs; h text; r jsonb; rowdata jsonb; tid uuid:=gen_random_uuid();
begin
 if nullif(btrim(p_text),'') is null or length(p_text)>500 or octet_length(p_text)>2000 or p_target not between 1 and 60000 or p_format not in ('aac','m4a','caf','wav','aif','aiff','mp3') then return '{"error":"bad_request"}';end if;
 -- Same user lock as canonical chat before ID lock, so nested chat locks cannot invert.
 perform pg_advisory_xact_lock(hashtextextended(p_user::text,712904));
 perform pg_advisory_xact_lock(hashtextextended(p_id::text,892601));
 h:=encode(digest(convert_to(jsonb_build_array(p_text,p_target,p_format)::text,'UTF8'),'sha256'),'hex');
 select * into j from mirsa_sound_voice_jobs where id=p_id;
 if found then
  if j.user_id<>p_user or j.device<>p_device or j.input_sha<>h then return '{"error":"conflict"}';end if;
  if j.expires_at<=clock_timestamp() and j.status in ('queued','generating') then
   update mirsa_sound_voice_jobs set status='expired',lease=null,lease_until=null where id=j.id returning * into j;
  end if;
  return jsonb_build_object('row',to_jsonb(j),'replayed',true);
 end if;
 if (select count(*) from mirsa_sound_voice_jobs where user_id=p_user and created_at>clock_timestamp()-interval '1 hour')>=10
 or (select count(*) from mirsa_sound_voice_jobs where user_id=p_user and status in ('queued','generating') and expires_at>clock_timestamp())>=2 then return '{"error":"rate_limit"}';end if;
 rowdata:=jsonb_build_object('id',p_id,'thread_id',tid,'user_id',p_user,'device',p_device,'role','user','text',p_text);
 r:=mirsa_reply_silent_send(rowdata,encode(digest(convert_to(rowdata::text,'UTF8'),'sha256'),'hex'),true,'uncertainty');
 if r ? 'error' then raise exception 'sound_queue_unavailable';end if;
 insert into mirsa_sound_voice_jobs(id,user_id,device,thread_id,request_id,input_sha,text,target_ms,format)
 values(p_id,p_user,p_device,tid,p_id,h,p_text,p_target,p_format) returning * into j;
 return jsonb_build_object('row',to_jsonb(j),'replayed',false);
end $$;

create function public.mirsa_sound_voice_owned(p_user uuid,p_device uuid,p_id uuid,p_cancel boolean default false)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare j mirsa_sound_voice_jobs;
begin
 select * into j from mirsa_sound_voice_jobs where id=p_id and user_id=p_user and device=p_device for update;
 if not found or not exists(select 1 from mirsa_chat_threads where id=j.thread_id and user_id=p_user and device=p_device and deleted_at is null) then return null;end if;
 if j.expires_at<=clock_timestamp() then
  update mirsa_sound_voice_jobs set status='expired',lease=null,lease_until=null where id=j.id returning * into j;
 elsif p_cancel then
  update mirsa_sound_voice_jobs set status='cancelled',lease=null,lease_until=null where id=j.id returning * into j;
 end if;
 return to_jsonb(j);
end $$;

-- Operator actions are additionally protected by BOTH existing operator credentials at router.
create function public.mirsa_sound_voice_claim(p_thread uuid,p_id uuid,p_lease uuid)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare j mirsa_sound_voice_jobs;
begin
 select * into j from mirsa_sound_voice_jobs where id=p_id and thread_id=p_thread for update;
 if not found or j.expires_at<=clock_timestamp() or j.status not in ('queued','generating') or not exists(select 1 from mirsa_chat_threads where id=p_thread and deleted_at is null) then return '{"error":"not_pending"}';end if;
 if j.status='generating' and j.lease_until>clock_timestamp() and j.lease<>p_lease then return '{"error":"leased"}';end if;
 update mirsa_sound_voice_jobs set status='generating',lease=p_lease,lease_until=least(expires_at,clock_timestamp()+interval '180 seconds') where id=p_id returning * into j;
 return to_jsonb(j);
end $$;

-- Reserve canonical private speech metadata, then finish ONLY after storage byte/hash readback.
-- Taking the job lock first fences cancellation throughout canonical voice commit.
create function public.mirsa_sound_voice_commit(p_id uuid,p_lease uuid,p_data jsonb,p_hash text,p_finish boolean)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare j mirsa_sound_voice_jobs; r jsonb;
begin
 select * into j from mirsa_sound_voice_jobs where id=p_id for update;
 if not found or j.expires_at<=clock_timestamp() then return '{"error":"not_pending"}';end if;
 if j.status='ready' then
  if j.lease is distinct from p_lease or j.audio_id::text is distinct from p_data->>'id' or not exists(select 1 from mirsa_bot_voice_replies where id=j.audio_id and payload_sha256=p_hash and status='ready') then return '{"error":"conflict"}';end if;
  return jsonb_build_object('ready',true,'id',j.id);
 end if;
 if j.status<>'generating' or j.lease is distinct from p_lease or j.lease_until<=clock_timestamp() then return '{"error":"not_pending"}';end if;
 if p_data->>'threadID' is distinct from j.thread_id::text or p_data->>'requestMessageID' is distinct from j.request_id::text
 or p_data->>'reviewedText' is distinct from j.text or (p_data->>'durationMS')::integer not between 1 and j.target_ms then return '{"error":"scope"}';end if;
 r:=mirsa_bot_voice_commit(p_data,p_hash,p_data->>'stateToken',p_finish);
 if r ? 'error' then return r;end if;
 if p_finish then
  if r->'item'->>'status' is distinct from 'ready' then raise exception 'sound_not_ready';end if;
  update mirsa_sound_voice_jobs set status='ready',audio_id=(r->'item'->>'id')::uuid where id=p_id;
 end if;
 return r;
end $$;

create function public.mirsa_sound_voice_fail(p_thread uuid,p_id uuid,p_lease uuid)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
begin
 update mirsa_sound_voice_jobs set status='failed',lease_until=null where id=p_id and thread_id=p_thread and status='generating' and lease=p_lease and lease_until>clock_timestamp();
 return found;
end $$;

create function public.mirsa_sound_voice_cleanup_candidates()
returns table(id uuid,user_id uuid,device uuid,object_key text)
language sql security definer set search_path=public,pg_temp as $$
 select j.id,j.user_id,j.device,a.object_key from mirsa_sound_voice_jobs j
 join mirsa_bot_voice_replies a on a.request_id=j.request_id and a.thread_id=j.thread_id and a.user_id=j.user_id and a.device=j.device
 where j.audio_purged_at is null and a.expires_at<=clock_timestamp()
 and a.object_key=j.user_id||'/'||j.device||'/bot-'||a.id
 order by a.expires_at limit 100
$$;
revoke all on function public.mirsa_sound_voice_cleanup_candidates() from public,anon,authenticated;
grant execute on function public.mirsa_sound_voice_cleanup_candidates() to service_role;

revoke all on function public.mirsa_sound_voice_reserve(uuid,uuid,uuid,text,integer,text),
 public.mirsa_sound_voice_owned(uuid,uuid,uuid,boolean),public.mirsa_sound_voice_claim(uuid,uuid,uuid),
 public.mirsa_sound_voice_commit(uuid,uuid,jsonb,text,boolean),public.mirsa_sound_voice_fail(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.mirsa_sound_voice_reserve(uuid,uuid,uuid,text,integer,text),
 public.mirsa_sound_voice_owned(uuid,uuid,uuid,boolean),public.mirsa_sound_voice_claim(uuid,uuid,uuid),
 public.mirsa_sound_voice_commit(uuid,uuid,jsonb,text,boolean),public.mirsa_sound_voice_fail(uuid,uuid,uuid) to service_role;

create or replace function public.mirsa_sound_voice_pending(p_lease uuid,p_limit integer default 2)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare j mirsa_sound_voice_jobs; result jsonb:='[]'::jsonb; n integer:=0;
begin
 if p_lease is null or p_limit not between 1 and 2 then raise exception 'bad_request';end if;
 update mirsa_sound_voice_jobs set status='expired',lease_until=null where status in ('queued','generating') and expires_at<=clock_timestamp();
 -- Only typed replacement jobs. Never read arbitrary chat or incoming voice.
 for j in select s.* from mirsa_sound_voice_jobs s join mirsa_chat_threads t on t.id=s.thread_id and t.user_id=s.user_id and t.device=s.device
 where t.deleted_at is null and s.status in ('queued','generating') and s.expires_at>clock_timestamp()
 and (s.status='queued' or s.lease=p_lease or s.lease_until<=clock_timestamp())
 order by s.created_at for update of s skip locked limit p_limit
 loop
  update mirsa_sound_voice_jobs set status='generating',lease=p_lease,lease_until=least(expires_at,clock_timestamp()+interval '180 seconds') where id=j.id returning * into j;
  result:=result||jsonb_build_array(to_jsonb(j));
 end loop;
 return result;
end $$;

revoke all on function public.mirsa_sound_voice_pending(uuid,integer) from public,anon,authenticated;
grant execute on function public.mirsa_sound_voice_pending(uuid,integer) to service_role;
-- Actual Kat platform speech is distinct from historical provider-specific speech.
alter table public.mirsa_bot_voice_replies drop constraint mirsa_bot_voice_replies_provider_check;
alter table public.mirsa_bot_voice_replies add constraint mirsa_bot_voice_replies_provider_check check(provider in ('gemini','edge','kat'));

commit;
