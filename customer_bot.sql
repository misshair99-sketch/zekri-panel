-- ZEKRI v1.8: kendi müşteri botumuz (WhatsApp, Instagram, Telegram)
-- Bu fonksiyonlar yalnızca bizim Edge Function'ımızdan (service_role) çağrılır, anon erişemez.
-- Eski bot_request_booking ve zekri_handoff (Chatloom) olduğu gibi kalır.

-- 1) Salon ayarı: bot randevusu kesin mi, yoksa salon onayı mı?
alter table zekri.businesses
  add column if not exists bot_booking_mode text not null default 'request';
do $$ begin
  alter table zekri.businesses add constraint businesses_bot_booking_mode_chk
    check (bot_booking_mode in ('request','confirm'));
exception when duplicate_object then null; end $$;

-- 2) Hangi kanal hesabı hangi salona ait (çok salon için)
--    channel: whatsapp = phone_number_id, instagram = hesap id, telegram = bot id
create table if not exists zekri.bot_channels (
  business_id uuid not null references zekri.businesses on delete cascade,
  channel text not null check (channel in ('whatsapp','instagram','telegram')),
  account_id text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  primary key (channel, account_id)
);
alter table zekri.bot_channels enable row level security;
drop policy if exists bot_channels_read on zekri.bot_channels;
create policy bot_channels_read on zekri.bot_channels for select to authenticated
  using (zekri.is_manager(business_id));
grant select on zekri.bot_channels to authenticated;
grant all on zekri.bot_channels to service_role;

-- Yardımcı: telefonun son 10 hanesi (05xx ve +905xx aynı sayılır)
create or replace function zekri.cbot_phone(p text) returns text
language sql immutable as $$
  select nullif(right(regexp_replace(coalesce(p, ''), '\D', '', 'g'), 10), '')
$$;

-- Yardımcı: hizmeti adından bul
create or replace function zekri.cbot_service(p_biz uuid, p_service text) returns zekri.services
language sql stable security definer set search_path = zekri as $$
  select s.* from zekri.services s
   where s.business_id = p_biz and s.active and coalesce(p_service, '') <> ''
     and (s.name ilike '%' || p_service || '%' or p_service ilike '%' || s.name || '%'
          or split_part(lower(s.name), ' ', array_length(string_to_array(s.name, ' '), 1)) like left(lower(p_service), 5) || '%')
   order by length(s.name) limit 1
$$;

-- Yardımcı: bu personel bu saatte bu hizmeti yapabilir mi? (gün, saat, izin, beceri, çakışma)
create or replace function zekri.cbot_staff_free(p_staff uuid, p_service uuid, lt timestamp, dur int, tz text)
returns boolean
language sql stable security definer set search_path = zekri as $$
  select exists (
    select 1 from zekri.staff st
     where st.id = p_staff and st.active
       and (cardinality(st.skills) = 0 or p_service = any(st.skills))
       and extract(isodow from lt)::int = any(st.work_days)
       and lt::time >= st.work_start
       and (lt + make_interval(mins => dur))::date = lt::date
       and (lt + make_interval(mins => dur))::time <= st.work_end
       and not exists (select 1 from zekri.staff_leave l
                        where l.staff_id = st.id and lt::date between l.start_date and l.end_date)
       and not exists (select 1 from zekri.appointments a
                        where a.staff_id = st.id
                          and a.status in ('requested','confirmed','awaiting_reply')
                          and tstzrange(a.starts_at, a.ends_at)
                              && tstzrange(lt at time zone tz, (lt + make_interval(mins => dur)) at time zone tz)))
$$;

-- A) Boş saatler: bir hizmet ve bir gün için (isteğe bağlı personel adı)
create or replace function zekri.cbot_free_slots(p_biz uuid, p_service text, p_date date, p_staff text default null)
returns json
language plpgsql stable security definer set search_path = zekri as $$
declare
  b zekri.businesses; s zekri.services; lt timestamp; t_end timestamp; names text[]; st record;
  slots json[] := '{}'; now_l timestamp; w0 time; w1 time;
begin
  select * into b from zekri.businesses where id = p_biz;
  if b.id is null then return json_build_object('ok', false, 'message', 'unknown salon'); end if;
  s := zekri.cbot_service(p_biz, p_service);
  if s.id is null then
    return json_build_object('ok', false, 'message', 'Service not found.',
      'services', (select json_agg(name order by name) from zekri.services where business_id = p_biz and active));
  end if;
  now_l := now() at time zone b.timezone;
  select min(work_start), max(work_end) into w0, w1 from zekri.staff where business_id = p_biz and active;
  if w0 is null then return json_build_object('ok', false, 'message', 'No staff.'); end if;
  lt := p_date + w0; t_end := p_date + w1;
  while lt + make_interval(mins => s.duration_min) <= t_end and coalesce(array_length(slots, 1), 0) < 12 loop
    if lt > now_l + interval '30 minutes' then
      names := '{}';
      for st in select id, name from zekri.staff
                 where business_id = p_biz and active
                   and (p_staff is null or p_staff = '' or name ilike '%' || p_staff || '%') loop
        if zekri.cbot_staff_free(st.id, s.id, lt, s.duration_min, b.timezone) then
          names := names || st.name;
        end if;
      end loop;
      if cardinality(names) > 0 then
        slots := slots || json_build_object('time', to_char(lt, 'HH24:MI'), 'staff', names);
      end if;
    end if;
    lt := lt + interval '30 minutes';
  end loop;
  return json_build_object('ok', true, 'service', s.name, 'duration_min', s.duration_min,
    'price', round(s.price_minor / 100.0, 2), 'price_is_from', s.price_is_from,
    'date', to_char(p_date, 'YYYY-MM-DD'), 'slots', to_json(slots),
    'message', case when cardinality(slots) = 0 then 'No free time on this day. Suggest another day.' end);
end $$;

-- B) Randevu yaz: kurallara uyar, personel seçilebilir, salon ayarına göre kesin ya da talep
create or replace function zekri.cbot_book(
  p_biz uuid, p_name text, p_phone text, p_service text, p_date text, p_time text,
  p_staff text default null, p_channel text default 'whatsapp', p_channel_id text default null, p_note text default null)
returns json
language plpgsql security definer set search_path = zekri as $$
declare
  b zekri.businesses; s zekri.services; c_id uuid; st record; lt timestamp; t0 timestamptz;
  ch text; stat text; n int := 0; ph text := zekri.cbot_phone(p_phone);
begin
  select * into b from zekri.businesses where id = p_biz;
  if b.id is null then return json_build_object('ok', false, 'message', 'unknown salon'); end if;
  if ph is null or length(ph) < 10 then return json_build_object('ok', false, 'message', 'Ask the customer for a valid phone number.'); end if;
  ch := case lower(coalesce(p_channel, '')) when 'instagram' then 'instagram' when 'telegram' then 'telegram' else 'whatsapp' end;
  begin
    lt := (p_date || ' ' || p_time)::timestamp;
  exception when others then
    return json_build_object('ok', false, 'message', 'Invalid date or time. Use YYYY-MM-DD and HH:MM.');
  end;
  t0 := lt at time zone b.timezone;
  if t0 < now() then return json_build_object('ok', false, 'message', 'This time is in the past.'); end if;
  s := zekri.cbot_service(p_biz, p_service);
  if s.id is null then
    return json_build_object('ok', false, 'message', 'Service not found.',
      'services', (select json_agg(name order by name) from zekri.services where business_id = p_biz and active));
  end if;
  stat := case b.bot_booking_mode when 'confirm' then 'confirmed' else 'requested' end;

  for st in select id, name from zekri.staff
             where business_id = p_biz and active
               and (p_staff is null or p_staff = '' or name ilike '%' || p_staff || '%')
             order by random() loop
    if not zekri.cbot_staff_free(st.id, s.id, lt, s.duration_min, b.timezone) then continue; end if;
    n := n + 1;
    if c_id is null then
      select id into c_id from zekri.customers
       where business_id = p_biz and zekri.cbot_phone(phone) = ph limit 1;
      if c_id is null then
        insert into zekri.customers (business_id, name, phone, whatsapp, telegram_id, instagram_id)
        values (p_biz, coalesce(nullif(p_name, ''), '-'), p_phone,
                case when ch = 'whatsapp' then p_phone end,
                case when ch = 'telegram' then p_channel_id end,
                case when ch = 'instagram' then p_channel_id end)
        returning id into c_id;
      else
        update zekri.customers set
          telegram_id  = coalesce(telegram_id,  case when ch = 'telegram'  then p_channel_id end),
          instagram_id = coalesce(instagram_id, case when ch = 'instagram' then p_channel_id end),
          whatsapp     = coalesce(whatsapp,     case when ch = 'whatsapp'  then p_phone end)
         where id = c_id;
      end if;
    end if;
    begin
      insert into zekri.appointments (business_id, customer_id, staff_id, service_id, starts_at, ends_at, status, channel, note)
      values (p_biz, c_id, st.id, s.id, t0, t0 + make_interval(mins => s.duration_min), stat, ch, p_note);
      return json_build_object('ok', true, 'status', stat,
        'message', case stat when 'confirmed' then 'Appointment confirmed.' else 'Request saved. The salon will confirm it.' end,
        'service', s.name, 'staff', st.name, 'start', to_char(lt, 'YYYY-MM-DD HH24:MI'));
    exception when exclusion_violation then
      -- aynı anda başkası aldı; sıradaki personel
    end;
  end loop;
  if n = 0 then
    return json_build_object('ok', false, 'message',
      case when coalesce(p_staff, '') <> '' then 'This staff member is not free then. Offer free times with cbot_free_slots.'
           else 'No free staff at this time. Offer free times with cbot_free_slots.' end);
  end if;
  return json_build_object('ok', false, 'message', 'That time was just taken. Offer another time.');
end $$;

-- C) Müşteri bilgisi: cüzdan, puan, paket, hediye/kampanya, yaklaşan randevular
--    p_verified: telefon doğrulandı mı? (WhatsApp gönderen numara / Telegram "numara paylaş")
--    Doğrulanmadıysa bilgi verilmez, salona devir kaydı açılır.
create or replace function zekri.cbot_customer_info(
  p_biz uuid, p_phone text, p_verified boolean, p_name text default null, p_channel text default null)
returns json
language plpgsql security definer set search_path = zekri as $$
declare
  b zekri.businesses; c zekri.customers; ph text := zekri.cbot_phone(p_phone);
begin
  select * into b from zekri.businesses where id = p_biz;
  if b.id is null then return json_build_object('ok', false, 'message', 'unknown salon'); end if;
  if not coalesce(p_verified, false) then
    insert into zekri.handoffs (business_id, customer_name, phone, channel, kind, summary)
    values (p_biz, p_name, p_phone, p_channel, 'question', 'Müşteri cüzdan/puan bilgisini sordu (telefon doğrulanmadı).');
    return json_build_object('ok', false, 'message',
      'Phone not verified. Do not share balances. Tell the customer the salon team will answer them soon.');
  end if;
  select * into c from zekri.customers where business_id = p_biz and zekri.cbot_phone(phone) = ph limit 1;
  if c.id is null then return json_build_object('ok', false, 'message', 'No customer with this phone.'); end if;
  return json_build_object('ok', true, 'name', c.name,
    'wallet', round(coalesce((select sum(amount_minor) from zekri.wallet_tx where customer_id = c.id), 0) / 100.0, 2),
    'points', coalesce((select sum(points) from zekri.points_tx where customer_id = c.id), 0),
    'points_goal', b.pts_goal,
    'packages', (select json_agg(json_build_object('name', p.name, 'sessions_left', cp.sessions_left))
                   from zekri.customer_packages cp join zekri.packages p on p.id = cp.package_id
                  where cp.customer_id = c.id and cp.sessions_left > 0),
    'gifts', (select json_agg(json_build_object('kind', r.kind, 'value', r.value, 'item', r.item,
                     'campaign', cm.title, 'expires_on', r.expires_on))
                from zekri.rewards r left join zekri.campaigns cm on cm.id = r.campaign_id
               where r.customer_id = c.id and not r.used
                 and (r.expires_on is null or r.expires_on >= (now() at time zone b.timezone)::date)),
    'upcoming', (select json_agg(json_build_object('start', to_char(a.starts_at at time zone b.timezone, 'YYYY-MM-DD HH24:MI'),
                        'service', sv.name, 'staff', st.name, 'status', a.status) order by a.starts_at)
                   from zekri.appointments a join zekri.services sv on sv.id = a.service_id
                   join zekri.staff st on st.id = a.staff_id
                  where a.customer_id = c.id and a.starts_at > now()
                    and a.status in ('requested','confirmed','awaiting_reply')));
end $$;

-- Erişim: yalnızca service_role (Edge Function)
do $$ declare f text; begin
  foreach f in array array[
    'zekri.cbot_service(uuid,text)',
    'zekri.cbot_staff_free(uuid,uuid,timestamp,int,text)',
    'zekri.cbot_free_slots(uuid,text,date,text)',
    'zekri.cbot_book(uuid,text,text,text,text,text,text,text,text,text)',
    'zekri.cbot_customer_info(uuid,text,boolean,text,text)'] loop
    execute format('revoke execute on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
notify pgrst, 'reload schema';
