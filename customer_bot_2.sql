-- ZEKRI v1.8 (2. bölüm): müşteri botu için sohbet hafızası, kanal anahtarı, salon bilgisi
-- customer_bot.sql'den SONRA çalıştırılır. Yalnızca Edge Function 'customer-bot' (service_role) kullanır.

-- Kanal anahtarı (ör. Telegram bot token) veritabanında; panel bu sütunu göremez
alter table zekri.bot_channels add column if not exists token text;
revoke select on zekri.bot_channels from authenticated;
grant select (business_id, channel, account_id, active, created_at) on zekri.bot_channels to authenticated;

-- Salonun bot bilgisi: adres, çalışma saatleri, sık sorulan sorular, kurallar (serbest metin)
alter table zekri.businesses add column if not exists bot_info text;

-- Her müşteri sohbeti: kim, telefon, doğrulandı mı
create table if not exists zekri.cbot_chats (
  channel text not null,
  account_id text not null,
  chat_id text not null,
  business_id uuid not null references zekri.businesses on delete cascade,
  name text,
  phone text,
  verified boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (channel, account_id, chat_id)
);
create table if not exists zekri.cbot_log (
  id bigserial primary key,
  business_id uuid not null references zekri.businesses on delete cascade,
  channel text not null,
  account_id text not null,
  chat_id text not null,
  role text not null check (role in ('user','model')),
  body text not null,
  created_at timestamptz not null default now()
);
create index if not exists cbot_log_chat on zekri.cbot_log (channel, account_id, chat_id, id desc);
do $$ declare t text; begin
  foreach t in array array['cbot_chats','cbot_log'] loop
    execute format('alter table zekri.%I enable row level security', t);
    execute format('drop policy if exists %I on zekri.%I', t||'_read', t);
    execute format('create policy %I on zekri.%I for select to authenticated using (zekri.is_manager(business_id))', t||'_read', t);
    execute format('grant select on zekri.%I to authenticated', t);
    execute format('grant all on zekri.%I to service_role', t);
  end loop;
end $$;
grant usage on sequence zekri.cbot_log_id_seq to service_role;

-- Kanal hesabından salonu ve bilgisini bul
create or replace function zekri.cbot_channel(p_channel text, p_account text) returns json
language sql stable security definer set search_path = zekri as $$
  select json_build_object('business_id', b.id, 'token', k.token, 'name', b.name, 'timezone', b.timezone,
    'language', b.language, 'mode', b.bot_booking_mode, 'info', b.bot_info,
    'services', (select json_agg(json_build_object('name', s.name, 'minutes', s.duration_min,
                   'price', round(s.price_minor / 100.0, 2), 'from', s.price_is_from) order by s.name)
                   from zekri.services s where s.business_id = b.id and s.active),
    'staff', (select json_agg(st.name order by st.name) from zekri.staff st where st.business_id = b.id and st.active))
  from zekri.bot_channels k join zekri.businesses b on b.id = k.business_id
  where k.channel = p_channel and k.account_id = p_account and k.active
$$;

-- Sohbet durumu + son 24 saatin son 12 mesajı
create or replace function zekri.cbot_chat_get(p_channel text, p_account text, p_chat text) returns json
language sql stable security definer set search_path = zekri as $$
  select json_build_object(
    'chat', (select row_to_json(c) from zekri.cbot_chats c
              where c.channel = p_channel and c.account_id = p_account and c.chat_id = p_chat),
    'history', coalesce((select json_agg(json_build_object('role', role, 'body', body) order by id)
                 from (select id, role, body from zekri.cbot_log
                        where channel = p_channel and account_id = p_account and chat_id = p_chat
                          and created_at > now() - interval '24 hours'
                        order by id desc limit 12) x), '[]'::json))
$$;

-- Sohbeti kaydet / güncelle (boş alanlar eskiyi korur; doğrulama geri alınmaz)
create or replace function zekri.cbot_chat_set(p_channel text, p_account text, p_chat text, p_biz uuid,
  p_name text default null, p_phone text default null, p_verified boolean default null) returns void
language sql security definer set search_path = zekri as $$
  insert into zekri.cbot_chats (channel, account_id, chat_id, business_id, name, phone, verified)
  values (p_channel, p_account, p_chat, p_biz, p_name, p_phone, coalesce(p_verified, false))
  on conflict (channel, account_id, chat_id) do update set
    name = coalesce(excluded.name, cbot_chats.name),
    phone = case when p_verified then excluded.phone
                 when cbot_chats.verified then cbot_chats.phone
                 else coalesce(excluded.phone, cbot_chats.phone) end,
    verified = cbot_chats.verified or coalesce(p_verified, false),
    updated_at = now()
$$;

create or replace function zekri.cbot_log_add(p_channel text, p_account text, p_chat text, p_biz uuid,
  p_role text, p_body text) returns void
language sql security definer set search_path = zekri as $$
  insert into zekri.cbot_log (business_id, channel, account_id, chat_id, role, body)
  values (p_biz, p_channel, p_account, p_chat, p_role, left(coalesce(p_body, ''), 4000))
$$;

-- Salona devret (şikayet, sağlık, indirim, bilinmeyen soru)
create or replace function zekri.cbot_handoff(p_biz uuid, p_name text, p_phone text, p_channel text,
  p_kind text, p_summary text) returns json
language plpgsql security definer set search_path = zekri as $$
declare k text := lower(coalesce(p_kind, 'other'));
begin
  if k not in ('question','complaint','health','discount') then k := 'other'; end if;
  insert into zekri.handoffs (business_id, customer_name, phone, channel, kind, summary)
  values (p_biz, p_name, p_phone, p_channel, k, left(coalesce(nullif(p_summary, ''), '-'), 1000));
  return json_build_object('ok', true, 'message', 'Saved. Tell the customer a salon team member will contact them soon.');
end $$;

do $$ declare f text; begin
  foreach f in array array[
    'zekri.cbot_channel(text,text)',
    'zekri.cbot_chat_get(text,text,text)',
    'zekri.cbot_chat_set(text,text,text,uuid,text,text,boolean)',
    'zekri.cbot_log_add(text,text,text,uuid,text,text)',
    'zekri.cbot_handoff(uuid,text,text,text,text,text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
notify pgrst, 'reload schema';
