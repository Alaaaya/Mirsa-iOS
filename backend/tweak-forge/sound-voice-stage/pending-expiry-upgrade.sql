begin;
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

commit;