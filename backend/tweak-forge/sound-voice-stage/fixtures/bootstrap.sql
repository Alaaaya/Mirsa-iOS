-- Isolated dependency fixture, NOT a production migration.
create extension pgcrypto;
create schema extensions;
create role anon;create role authenticated;create role service_role;
create schema auth;create table auth.users(id uuid primary key);
create table mirsa_chat_threads(id uuid primary key,user_id uuid,device uuid,title text,status text default 'queued',created_at timestamptz default clock_timestamp(),updated_at timestamptz default clock_timestamp(),deleted_at timestamptz);
create table mirsa_chat_messages(id uuid primary key,thread_id uuid references mirsa_chat_threads(id),user_id uuid,device uuid,role text,text text,screenshot_key text,screenshot_sha256 text,request_hash text,result jsonb,created_at timestamptz default clock_timestamp(),auto_parent uuid);
create table mirsa_forge_fix_devices(user_id uuid,device text);
create table mirsa_forge_devices(user_id uuid,device text);
create table mirsa_forge_admins(user_id uuid,device text);
create table mirsa_forge_precise(id uuid,user_id uuid,device uuid,tweak_id uuid,bundle_id text,name text,prompt text,version integer,context jsonb,request_hash text,screenshot_key text,screenshot_sha256 text,channel text,chat_id uuid,status text default 'queued');
create table mirsa_refusal_reviews(id uuid primary key,thread_id uuid,user_id uuid,device uuid,reason text);
create table mirsa_reply_gate_escalations(message_id uuid primary key,thread_id uuid,user_id uuid,device uuid,reason text,context jsonb);
create table mirsa_request_lifecycle(thread_id uuid,user_id uuid,device uuid);
create table mirsa_create_originals(thread_id uuid,user_id uuid,device uuid);
create table mirsa23_reactions(message_id uuid,actor text);
-- Peripheral services below are explicit fixture substitutes. Queue/voice/reservation SQL is REAL.
create function mirsa_device_quota_key(text) returns text language sql immutable as 'select $1';
create function mirsa_chat_reject(jsonb,text,text) returns jsonb language sql as 'select jsonb_build_object(''error'',$3)';
create function mirsa_chat_ai_enabled() returns boolean language sql as 'select true';
create function mirsa_voice_pending_review(uuid,uuid,uuid) returns boolean language sql as 'select false';
create function mirsa_refusal_context(uuid,uuid,uuid) returns jsonb language sql as 'select ''{"stateToken":"fixture-state"}''::jsonb';
