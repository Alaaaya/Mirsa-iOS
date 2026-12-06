CREATE OR REPLACE FUNCTION public.mirsa_reply_silent_send(p_row jsonb, p_hash text, p_new boolean, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare r jsonb;h jsonb;
begin
 r:=mirsa_chat_send(p_row-'auto_reply'-'auto_build',p_hash,p_new);
 if r ? 'error' then return r;end if;
 h:=mirsa_reply_silent_hold((p_row->>'id')::uuid,(p_row->>'user_id')::uuid,(p_row->>'device')::uuid,p_reason);
 if h ? 'error' then raise exception 'silent_review_scope';end if;
 return r||jsonb_build_object('silent',true,'reviewID',h->>'id');
end $function$
