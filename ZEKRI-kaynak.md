# ZEKRI — kaynak kodu (yalnızca okumak için)

Bu dosya yeni sohbetlerin ZEKRI'nin veritabanını ve botlarını tanıması içindir. Hepsi Supabase'de zaten çalıştırıldı: TEKRAR ÇALIŞTIRMAYIN. Gizli anahtarlar <GİZLİ> ile değiştirildi.

- Panel: index.html (bu depoda, tek dosya; GitHub Pages). Supabase projesi: zchmizereowcdmpmwjgv, şema: zekri. Para kuruş, saat UTC.
- Personel botu: Supabase Edge Function 'Staff-bot' (Telegram + OpenAI). Kodu aşağıda.
- Müşteri botu şu an Chatloom'da; zekri_bot RPC'sini çağırıyor (bot_gateway.sql).

## schema_hairos.sql

```sql
-- ZEKRI HairOS v1 · ayrı şema: eski tablolara dokunmaz
create schema if not exists hairos;
set search_path to hairos, public, extensions;
create extension if not exists btree_gist;

create table businesses (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  industry text not null default 'salon',
  city text,
  language text not null default 'tr',
  timezone text not null default 'Europe/Istanbul',
  trial_ends_at timestamptz,
  created_at timestamptz not null default now()
);

create table members (
  business_id uuid not null references businesses on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  role text not null check (role in ('owner','reception','staff')),
  primary key (business_id, user_id)
);

create table staff (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  user_id uuid references auth.users on delete set null,
  name text not null,
  role text not null default 'staff',
  phone text,
  commission_pct numeric(5,2) not null default 0 check (commission_pct between 0 and 100),
  active boolean not null default true
);

create table services (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  name text not null,
  duration_min int not null check (duration_min > 0),
  price_minor bigint not null check (price_minor >= 0),
  price_is_from boolean not null default false,
  active boolean not null default true,
  valid_from date not null default current_date
);

create table customers (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  name text not null,
  phone text,
  telegram_id text,
  instagram_id text,
  whatsapp text,
  language text,
  marketing_consent boolean not null default false,
  created_at timestamptz not null default now()
);

create table customer_notes (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  customer_id uuid not null references customers on delete cascade,
  staff_id uuid references staff on delete set null,
  kind text not null default 'note' check (kind in ('note','formula','allergy','preference')),
  body text not null,
  verified boolean not null default false,
  source text not null default 'panel',
  created_at timestamptz not null default now()
);

create table appointments (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  customer_id uuid not null references customers,
  staff_id uuid not null references staff,
  service_id uuid not null references services,
  starts_at timestamptz not null,
  ends_at timestamptz not null check (ends_at > starts_at),
  status text not null default 'requested'
    check (status in ('requested','confirmed','awaiting_reply','completed','cancelled','no_show')),
  channel text not null default 'panel'
    check (channel in ('whatsapp','instagram','telegram','in_person','panel')),
  note text,
  created_at timestamptz not null default now(),
  -- aynı personele çakışan aktif randevu yazılamaz
  exclude using gist (staff_id with =, tstzrange(starts_at, ends_at) with &&)
    where (status in ('requested','confirmed','awaiting_reply'))
);

create table service_records (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  appointment_id uuid references appointments,
  customer_id uuid not null references customers,
  staff_id uuid not null references staff,
  service_id uuid not null references services,
  price_minor bigint not null check (price_minor >= 0),
  completed_at timestamptz not null default now()
);

create table payments (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  customer_id uuid references customers,
  service_record_id uuid references service_records,
  kind text not null default 'payment' check (kind in ('payment','refund','correction')),
  method text not null check (method in ('cash','card','transfer','deposit','wallet')),
  amount_minor bigint not null,
  note text,
  recorded_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

create table messages (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  customer_id uuid references customers on delete set null,
  channel text not null check (channel in ('whatsapp','instagram','telegram')),
  direction text not null check (direction in ('in','out')),
  sender text not null check (sender in ('customer','bot','human')),
  body text,
  created_at timestamptz not null default now()
);

create table feedback (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references businesses on delete cascade,
  service_record_id uuid references service_records,
  customer_id uuid references customers,
  score int check (score between 1 and 5),
  comment text,
  created_at timestamptz not null default now()
);

create table audit_log (
  id bigint generated always as identity primary key,
  business_id uuid,
  actor uuid default auth.uid(),
  table_name text not null,
  row_id uuid,
  action text not null,
  before jsonb,
  after jsonb,
  at timestamptz not null default now()
);

create table industry_templates (
  id uuid primary key default gen_random_uuid(),
  industry text not null,
  title text not null,
  content jsonb not null default '{}'
);

create index on staff (business_id);
create index on services (business_id);
create index on customers (business_id);
create index on customers (business_id, phone);
create index on customer_notes (customer_id);
create index on appointments (business_id, starts_at);
create index on service_records (business_id, completed_at);
create index on payments (business_id, created_at);
create index on messages (business_id, customer_id, created_at);

-- Erişim: kullanıcı yalnızca üyesi olduğu işletmenin verisini görür
create or replace function is_member(b uuid) returns boolean
language sql stable security definer set search_path = hairos as $$
  select exists (select 1 from members where business_id = b and user_id = auth.uid())
$$;

alter table businesses enable row level security;
create policy biz_read on businesses for select to authenticated using (is_member(id));
create policy biz_update on businesses for update to authenticated using (is_member(id));

alter table members enable row level security;
create policy mem_read on members for select to authenticated using (is_member(business_id));

do $$
declare t text;
begin
  foreach t in array array['staff','services','customers','customer_notes','appointments','service_records','messages','feedback'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy %I on %I for all to authenticated using (is_member(business_id)) with check (is_member(business_id))', t||'_member', t);
  end loop;
end $$;

-- Ödemeler silinmez ve değiştirilmez; düzeltme yeni bir kayıtla yapılır
alter table payments enable row level security;
create policy pay_read on payments for select to authenticated using (is_member(business_id));
create policy pay_insert on payments for insert to authenticated with check (is_member(business_id));

alter table audit_log enable row level security;
create policy audit_read on audit_log for select to authenticated using (is_member(business_id));

alter table industry_templates enable row level security;
create policy tpl_read on industry_templates for select to authenticated using (true);

-- Değişiklik geçmişi
create or replace function log_change() returns trigger
language plpgsql security definer set search_path = hairos as $$
begin
  insert into audit_log (business_id, table_name, row_id, action, before, after)
  values (coalesce(new.business_id, old.business_id), tg_table_name, coalesce(new.id, old.id), tg_op,
          case when tg_op <> 'INSERT' then to_jsonb(old) end,
          case when tg_op <> 'DELETE' then to_jsonb(new) end);
  return coalesce(new, old);
end $$;

create trigger audit_services after insert or update or delete on services for each row execute function log_change();
create trigger audit_staff after insert or update or delete on staff for each row execute function log_change();
create trigger audit_appointments after insert or update or delete on appointments for each row execute function log_change();
create trigger audit_payments after insert on payments for each row execute function log_change();

grant usage on schema hairos to authenticated, service_role;
grant all on all tables in schema hairos to authenticated, service_role;
grant all on all sequences in schema hairos to authenticated, service_role;
grant execute on all functions in schema hairos to authenticated, service_role;
alter default privileges in schema hairos grant all on tables to authenticated, service_role;
```

## prep.sql

```sql
alter schema hairos rename to zekri;
alter function zekri.is_member(uuid) set search_path = zekri;
alter function zekri.log_change() set search_path = zekri;
create role anon;
create schema if not exists extensions; create extension if not exists pgcrypto schema extensions;
set search_path to zekri;
insert into businesses(id,name) values ('10000000-0000-0000-0000-0000000000aa','Beautysalon');
insert into services(business_id,name,duration_min,price_minor) values ('10000000-0000-0000-0000-0000000000aa','Kadın saç kesimi',45,50000),('10000000-0000-0000-0000-0000000000aa','Röfle',150,350000);
insert into staff(business_id,name) values ('10000000-0000-0000-0000-0000000000aa','Ayşe'),('10000000-0000-0000-0000-0000000000aa','Mehmet');
```

## health.sql

```sql
alter table zekri.customers
  add column if not exists health_consent boolean not null default false,
  add column if not exists health_consent_at timestamptz;
```

## features.sql

```sql
-- ZEKRI v1.1: çalışma saatleri, izin, bekleme listesi, kasa kapanışı, şikayet, indirim
alter table zekri.staff
  add column if not exists work_days int[] not null default '{1,2,3,4,5,6}',
  add column if not exists work_start time not null default '09:00',
  add column if not exists work_end time not null default '19:00',
  add column if not exists skills uuid[] not null default '{}';

alter table zekri.service_records
  add column if not exists list_price_minor bigint,
  add column if not exists discount_minor bigint not null default 0;

create table if not exists zekri.staff_leave (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  staff_id uuid not null references zekri.staff on delete cascade,
  start_date date not null,
  end_date date not null check (end_date >= start_date),
  note text
);
create table if not exists zekri.waitlist (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  customer_id uuid not null references zekri.customers on delete cascade,
  service_id uuid references zekri.services,
  staff_id uuid references zekri.staff,
  day date not null,
  pref text,
  status text not null default 'waiting' check (status in ('waiting','booked','dropped')),
  created_at timestamptz not null default now()
);
create table if not exists zekri.cash_closes (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  day date not null,
  expected_minor bigint not null,
  counted_minor bigint not null,
  note text,
  closed_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (business_id, day)
);
create table if not exists zekri.complaints (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  customer_id uuid references zekri.customers on delete set null,
  staff_id uuid references zekri.staff on delete set null,
  topic text not null,
  severity text not null default 'medium' check (severity in ('low','medium','high','critical')),
  owner text,
  status text not null default 'open' check (status in ('open','resolved')),
  resolution text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);

do $$ declare t text; begin
  foreach t in array array['staff_leave','waitlist','cash_closes','complaints'] loop
    execute format('alter table zekri.%I enable row level security', t);
    execute format('drop policy if exists %I on zekri.%I', t||'_member', t);
    execute format('create policy %I on zekri.%I for all to authenticated using (zekri.is_member(business_id)) with check (zekri.is_member(business_id))', t||'_member', t);
    execute format('grant all on zekri.%I to authenticated, service_role', t);
  end loop;
end $$;
drop trigger if exists audit_cash on zekri.cash_closes;
create trigger audit_cash after insert or update or delete on zekri.cash_closes for each row execute function zekri.log_change();
drop trigger if exists audit_complaints on zekri.complaints;
create trigger audit_complaints after insert or update or delete on zekri.complaints for each row execute function zekri.log_change();

-- Bot: yalnızca o gün ve saatte çalışan, izinde olmayan ve bu hizmeti yapan personele talep yazar
create or replace function zekri.bot_request_booking(
  token text, customer_name text, phone text, service text,
  date text, "time" text, channel text default 'instagram', note text default null)
returns json
language plpgsql security definer set search_path = zekri, extensions as $$
declare
  b zekri.businesses; c_id uuid; s zekri.services; st record; t0 timestamptz; lt timestamp; ch text; n int := 0;
begin
  select bz.* into b from zekri.bot_tokens k join zekri.businesses bz on bz.id = k.business_id
   where k.token_hash = encode(digest(token, 'sha256'), 'hex');
  if b.id is null then return json_build_object('ok', false, 'message', 'unauthorized'); end if;
  ch := case lower(coalesce(channel,'')) when 'whatsapp' then 'whatsapp' when 'telegram' then 'telegram' else 'instagram' end;
  begin
    lt := (date || ' ' || "time")::timestamp;
    t0 := lt at time zone b.timezone;
  exception when others then
    return json_build_object('ok', false, 'message', 'Invalid date or time. Use YYYY-MM-DD and HH:MM.');
  end;
  if t0 < now() then return json_build_object('ok', false, 'message', 'This time is in the past.'); end if;

  select * into s from zekri.services
   where business_id = b.id and active
     and (name ilike '%' || service || '%' or service ilike '%' || name || '%'
          or split_part(lower(name), ' ', array_length(string_to_array(name, ' '), 1)) like left(lower(service), 5) || '%')
   order by length(name) limit 1;
  if s.id is null then
    return json_build_object('ok', false, 'message', 'Service not found.',
      'services', (select json_agg(name order by name) from zekri.services where business_id = b.id and active));
  end if;

  for st in select id, name from zekri.staff
      where business_id = b.id and active
        and (cardinality(skills) = 0 or s.id = any(skills))
        and extract(isodow from lt)::int = any(work_days)
        and lt::time >= work_start and (lt + make_interval(mins => s.duration_min))::time <= work_end
        and not exists (select 1 from zekri.staff_leave l where l.staff_id = staff.id and lt::date between l.start_date and l.end_date)
      order by random() loop
    n := n + 1;
    if c_id is null then
      select id into c_id from zekri.customers
       where business_id = b.id and customers.phone is not null
         and regexp_replace(customers.phone, '\D', '', 'g') = regexp_replace(bot_request_booking.phone, '\D', '', 'g')
       limit 1;
      if c_id is null then
        insert into zekri.customers (business_id, name, phone, whatsapp)
        values (b.id, customer_name, phone, case when ch = 'whatsapp' then phone end)
        returning id into c_id;
      end if;
    end if;
    begin
      insert into zekri.appointments (business_id, customer_id, staff_id, service_id, starts_at, ends_at, status, channel, note)
      values (b.id, c_id, st.id, s.id, t0, t0 + make_interval(mins => s.duration_min), 'requested', ch, note);
      return json_build_object('ok', true, 'status', 'requested',
        'message', 'Request saved. The salon will confirm it.',
        'service', s.name, 'staff', st.name, 'start', to_char(lt, 'YYYY-MM-DD HH24:MI'));
    exception when exclusion_violation then
    end;
  end loop;
  if n = 0 then
    return json_build_object('ok', false, 'message', 'The salon is closed at this time or no staff does this service then. Please suggest another day or time.');
  end if;
  return json_build_object('ok', false, 'message', 'No free staff at this time. Please suggest another time.');
end $$;
revoke execute on function zekri.bot_request_booking(text,text,text,text,text,text,text,text) from public;
grant execute on function zekri.bot_request_booking(text,text,text,text,text,text,text,text) to anon;
notify pgrst, 'reload schema';
```

## roles.sql

```sql
-- ZEKRI v1.2: personel girişi (rol bazlı erişim) + bottan insana devir
alter table zekri.customers add column if not exists created_by uuid default auth.uid();

create or replace function zekri.my_role(b uuid) returns text
language sql stable security definer set search_path = zekri as $$
  select role from zekri.members where business_id = b and user_id = auth.uid() $$;
create or replace function zekri.is_manager(b uuid) returns boolean
language sql stable security definer set search_path = zekri as $$
  select coalesce(zekri.my_role(b) in ('owner','reception'), false) $$;
create or replace function zekri.my_staff(b uuid) returns uuid
language sql stable security definer set search_path = zekri as $$
  select id from zekri.staff where business_id = b and user_id = auth.uid() limit 1 $$;
create or replace function zekri.sees_customer(b uuid, c uuid) returns boolean
language sql stable security definer set search_path = zekri as $$
  select zekri.is_manager(b)
      or exists (select 1 from zekri.customers x where x.id = c and x.created_by = auth.uid())
      or exists (select 1 from zekri.appointments a where a.customer_id = c and a.staff_id = zekri.my_staff(b)) $$;

do $$ declare t text; begin
  foreach t in array array['staff','services','customers','customer_notes','appointments','service_records','messages','feedback'] loop
    execute format('drop policy if exists %I on zekri.%I', t||'_member', t);
  end loop;
  foreach t in array array['staff_leave','waitlist','cash_closes','complaints'] loop
    execute format('drop policy if exists %I on zekri.%I', t||'_member', t);
  end loop;
end $$;
drop policy if exists staff_read on zekri.staff;
drop policy if exists staff_write on zekri.staff;
drop policy if exists services_read on zekri.services;
drop policy if exists services_write on zekri.services;
drop policy if exists leave_read on zekri.staff_leave;
drop policy if exists leave_write on zekri.staff_leave;
drop policy if exists cust_read on zekri.customers;
drop policy if exists cust_insert on zekri.customers;
drop policy if exists cust_update on zekri.customers;
drop policy if exists cust_delete on zekri.customers;
drop policy if exists notes_all on zekri.customer_notes;
drop policy if exists appt_all on zekri.appointments;
drop policy if exists rec_all on zekri.service_records;
drop policy if exists fb_read on zekri.feedback;
drop policy if exists fb_write on zekri.feedback;
drop policy if exists msg_all on zekri.messages;
drop policy if exists wl_all on zekri.waitlist;
drop policy if exists close_all on zekri.cash_closes;
drop policy if exists cmp_all on zekri.complaints;
drop policy if exists pay_read on zekri.payments;
drop policy if exists pay_insert on zekri.payments;
drop policy if exists audit_read on zekri.audit_log;

-- herkes okur, yönetici yazar
create policy staff_read on zekri.staff for select to authenticated using (zekri.is_member(business_id));
create policy staff_write on zekri.staff for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
create policy services_read on zekri.services for select to authenticated using (zekri.is_member(business_id));
create policy services_write on zekri.services for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
create policy leave_read on zekri.staff_leave for select to authenticated using (zekri.is_member(business_id));
create policy leave_write on zekri.staff_leave for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
-- müşteri: yönetici hepsini, personel kendi müşterilerini görür
create policy cust_read on zekri.customers for select to authenticated using (zekri.is_member(business_id) and (created_by = auth.uid() or zekri.sees_customer(business_id, id)));
create policy cust_insert on zekri.customers for insert to authenticated with check (zekri.is_member(business_id));
create policy cust_update on zekri.customers for update to authenticated using (zekri.is_member(business_id) and (created_by = auth.uid() or zekri.sees_customer(business_id, id)));
create policy cust_delete on zekri.customers for delete to authenticated using (zekri.is_manager(business_id));
create policy notes_all on zekri.customer_notes for all to authenticated
  using (zekri.is_member(business_id) and zekri.sees_customer(business_id, customer_id))
  with check (zekri.is_member(business_id) and zekri.sees_customer(business_id, customer_id));
-- randevu ve yapılan hizmet: personel yalnızca kendisininkini
create policy appt_all on zekri.appointments for all to authenticated
  using (zekri.is_manager(business_id) or staff_id = zekri.my_staff(business_id))
  with check (zekri.is_manager(business_id) or staff_id = zekri.my_staff(business_id));
create policy rec_all on zekri.service_records for all to authenticated
  using (zekri.is_manager(business_id) or staff_id = zekri.my_staff(business_id))
  with check (zekri.is_manager(business_id) or staff_id = zekri.my_staff(business_id));
create policy fb_read on zekri.feedback for select to authenticated
  using (zekri.is_manager(business_id) or exists (select 1 from zekri.service_records r where r.id = service_record_id and r.staff_id = zekri.my_staff(business_id)));
create policy fb_write on zekri.feedback for insert to authenticated with check (zekri.is_manager(business_id));
-- yalnızca yönetici
create policy pay_read on zekri.payments for select to authenticated using (zekri.is_manager(business_id));
create policy pay_insert on zekri.payments for insert to authenticated with check (zekri.is_manager(business_id));
create policy msg_all on zekri.messages for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
create policy wl_all on zekri.waitlist for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
create policy close_all on zekri.cash_closes for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
create policy cmp_all on zekri.complaints for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
create policy audit_read on zekri.audit_log for select to authenticated using (zekri.is_manager(business_id));

-- Sahip, personelin e-postasını personel kaydına bağlar
create or replace function zekri.link_staff(p_staff uuid, p_email text) returns text
language plpgsql security definer set search_path = zekri, auth as $$
declare b uuid; u uuid;
begin
  select business_id into b from zekri.staff where id = p_staff;
  if b is null or zekri.my_role(b) is distinct from 'owner' then return 'not_allowed'; end if;
  select id into u from auth.users where lower(email) = lower(trim(p_email));
  if u is null then return 'no_account'; end if;
  update zekri.staff set user_id = u where id = p_staff;
  insert into zekri.members (business_id, user_id, role) values (b, u, 'staff')
    on conflict (business_id, user_id) do nothing;
  return 'ok';
end $$;
create or replace function zekri.unlink_staff(p_staff uuid) returns text
language plpgsql security definer set search_path = zekri as $$
declare b uuid; u uuid;
begin
  select business_id, user_id into b, u from zekri.staff where id = p_staff;
  if b is null or zekri.my_role(b) is distinct from 'owner' then return 'not_allowed'; end if;
  delete from zekri.members where business_id = b and user_id = u and role = 'staff';
  update zekri.staff set user_id = null where id = p_staff;
  return 'ok';
end $$;
revoke execute on function zekri.link_staff(uuid, text), zekri.unlink_staff(uuid) from public, anon;
grant execute on function zekri.link_staff(uuid, text), zekri.unlink_staff(uuid) to authenticated;

-- Bot insana devreder: panelde görünür
create table if not exists zekri.handoffs (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  customer_name text,
  phone text,
  channel text,
  kind text not null default 'other' check (kind in ('question','complaint','health','discount','other')),
  summary text not null,
  status text not null default 'open' check (status in ('open','done')),
  created_at timestamptz not null default now()
);
alter table zekri.handoffs enable row level security;
drop policy if exists ho_all on zekri.handoffs;
create policy ho_all on zekri.handoffs for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
grant all on zekri.handoffs to authenticated, service_role;

create or replace function zekri.zekri_handoff(jsonb) returns json
language plpgsql security definer set search_path = zekri, extensions as $$
declare
  a jsonb := $1; b uuid; k text;
  h json := nullif(current_setting('request.headers', true), '')::json;
begin
  if a ? 'arguments' then a := a->'arguments'; elsif a ? 'parameters' then a := a->'parameters'; elsif a ? 'input' then a := a->'input'; end if;
  if jsonb_typeof(a) = 'string' then a := (a #>> '{}')::jsonb; end if;
  select business_id into b from zekri.bot_tokens
   where token_hash = encode(digest(coalesce(h->>'x-bot-token', a->>'token', ''), 'sha256'), 'hex');
  if b is null then return json_build_object('ok', false, 'message', 'unauthorized'); end if;
  k := lower(coalesce(a->>'kind', 'other'));
  if k not in ('question','complaint','health','discount') then k := 'other'; end if;
  insert into zekri.handoffs (business_id, customer_name, phone, channel, kind, summary)
  values (b, a->>'customer_name', a->>'phone', a->>'channel', k, left(coalesce(nullif(a->>'summary',''), '-'), 1000));
  return json_build_object('ok', true, 'message', 'Saved. Tell the customer that a salon team member will contact them soon.');
end $$;
revoke execute on function zekri.zekri_handoff(jsonb) from public;
grant execute on function zekri.zekri_handoff(jsonb) to anon;
notify pgrst, 'reload schema';
```

## bot_gateway.sql

```sql
create table if not exists zekri.bot_tokens (
  business_id uuid not null references zekri.businesses on delete cascade,
  token_hash text primary key,
  label text,
  created_at timestamptz not null default now()
);
alter table zekri.bot_tokens enable row level security;

insert into zekri.bot_tokens (business_id, token_hash, label)
select id, encode(extensions.digest('<GİZLİ>', 'sha256'), 'hex'), 'chatloom'
from zekri.businesses where name = 'Beautysalon';

create or replace function zekri.bot_request_booking(
  token text, customer_name text, phone text, service text,
  date text, "time" text, channel text default 'instagram', note text default null)
returns json
language plpgsql security definer set search_path = zekri, extensions as $$
declare
  b zekri.businesses; c_id uuid; s zekri.services; st record; t0 timestamptz; ch text;
begin
  select bz.* into b from zekri.bot_tokens k join zekri.businesses bz on bz.id = k.business_id
   where k.token_hash = encode(digest(token, 'sha256'), 'hex');
  if b.id is null then return json_build_object('ok', false, 'message', 'unauthorized'); end if;

  ch := case lower(coalesce(channel,'')) when 'whatsapp' then 'whatsapp' when 'telegram' then 'telegram' else 'instagram' end;

  begin
    t0 := (date || ' ' || "time")::timestamp at time zone b.timezone;
  exception when others then
    return json_build_object('ok', false, 'message', 'Invalid date or time. Use YYYY-MM-DD and HH:MM.');
  end;
  if t0 < now() then return json_build_object('ok', false, 'message', 'This time is in the past.'); end if;

  select * into s from zekri.services
   where business_id = b.id and active
     and (name ilike '%' || service || '%' or service ilike '%' || name || '%'
          or split_part(lower(name), ' ', array_length(string_to_array(name, ' '), 1)) like left(lower(service), 5) || '%')
   order by length(name) limit 1;
  if s.id is null then
    return json_build_object('ok', false, 'message', 'Service not found.',
      'services', (select json_agg(name order by name) from zekri.services where business_id = b.id and active));
  end if;

  select id into c_id from zekri.customers
   where business_id = b.id and customers.phone is not null
     and regexp_replace(customers.phone, '\D', '', 'g') = regexp_replace(bot_request_booking.phone, '\D', '', 'g')
   limit 1;
  if c_id is null then
    insert into zekri.customers (business_id, name, phone, instagram_id, telegram_id, whatsapp)
    values (b.id, customer_name, phone, null, null, case when ch = 'whatsapp' then phone end)
    returning id into c_id;
  end if;

  for st in select id, name from zekri.staff where business_id = b.id and active order by random() loop
    begin
      insert into zekri.appointments (business_id, customer_id, staff_id, service_id, starts_at, ends_at, status, channel, note)
      values (b.id, c_id, st.id, s.id, t0, t0 + make_interval(mins => s.duration_min), 'requested', ch, note);
      return json_build_object('ok', true, 'status', 'requested',
        'message', 'Request saved. The salon will confirm it.',
        'service', s.name, 'staff', st.name,
        'start', to_char(t0 at time zone b.timezone, 'YYYY-MM-DD HH24:MI'));
    exception when exclusion_violation then
      -- this staff member is busy; try the next one
    end;
  end loop;
  return json_build_object('ok', false, 'message', 'No free staff at this time. Please suggest another time.');
end $$;

revoke execute on function zekri.bot_request_booking(text,text,text,text,text,text,text,text) from public;
grant usage on schema zekri to anon;
grant execute on function zekri.bot_request_booking(text,text,text,text,text,text,text,text) to anon;
```

## staffbot2.sql

```sql
-- ZEKRI v1.3: personel botu (Telegram + Gemini, Supabase Edge Function üzerinden)
alter table zekri.staff add column if not exists pin_hash text;

insert into zekri.bot_tokens (business_id, token_hash, label)
select id, encode(extensions.digest('<GİZLİ>', 'sha256'), 'hex'), 'staff'
from zekri.businesses where name = 'Beautysalon'
on conflict (token_hash) do nothing;

create or replace function zekri.set_staff_pin(p_staff uuid, p_pin text) returns text
language plpgsql security definer set search_path = zekri, extensions as $$
declare b uuid; h text;
begin
  select business_id into b from zekri.staff where id = p_staff;
  if b is null or zekri.my_role(b) is distinct from 'owner' then return 'not_allowed'; end if;
  if p_pin is null or p_pin = '' then update zekri.staff set pin_hash = null where id = p_staff; return 'ok'; end if;
  if p_pin !~ '^[0-9]{4,6}$' then return 'bad_pin'; end if;
  h := encode(digest(b::text || p_pin, 'sha256'), 'hex');
  if exists (select 1 from zekri.staff where business_id = b and pin_hash = h and id <> p_staff) then return 'pin_taken'; end if;
  update zekri.staff set pin_hash = h where id = p_staff;
  return 'ok';
end $$;
revoke execute on function zekri.set_staff_pin(uuid, text) from public, anon;
grant execute on function zekri.set_staff_pin(uuid, text) to authenticated;

create or replace function zekri.staff_core(p_staff uuid, p_args jsonb) returns json
language plpgsql security definer set search_path = zekri, extensions as $$
declare
  a jsonb := p_args; bz zekri.businesses; st zekri.staff; act text; d date; nm text;
  ap zekri.appointments; n int; t0 timestamptz; lt timestamp; sv zekri.services; cid uuid; lst json;
  actv constant text[] := array['requested','confirmed','awaiting_reply'];
begin
  select * into st from zekri.staff where id = p_staff and active;
  if st.id is null then return json_build_object('ok', false, 'message', 'Staff not found.'); end if;
  select * into bz from zekri.businesses where id = st.business_id;
  act := lower(coalesce(a->>'action', 'list'));
  begin
    d := coalesce(nullif(a->>'date', ''), to_char(now() at time zone bz.timezone, 'YYYY-MM-DD'))::date;
  exception when others then return json_build_object('ok', false, 'message', 'Invalid date. Use YYYY-MM-DD.'); end;
  nm := nullif(trim(coalesce(a->>'customer_name', '')), '');

  if act = 'list' then
    select json_agg(json_build_object('time', to_char(x.starts_at at time zone bz.timezone, 'HH24:MI'), 'customer', c.name,
             'service', s.name, 'status', x.status) order by x.starts_at) into lst
      from zekri.appointments x join zekri.customers c on c.id = x.customer_id join zekri.services s on s.id = x.service_id
     where x.staff_id = st.id and (x.starts_at at time zone bz.timezone)::date = d and x.status <> 'cancelled';
    return json_build_object('ok', true, 'staff', st.name, 'date', d, 'appointments', coalesce(lst, '[]'::json));
  end if;

  if act = 'note' then
    if nm is null or coalesce(a->>'text', '') = '' then return json_build_object('ok', false, 'message', 'Need customer_name and text.'); end if;
    select c.id into cid from zekri.customers c where c.business_id = bz.id and c.name ilike '%' || nm || '%'
       and exists (select 1 from zekri.appointments x where x.customer_id = c.id and x.staff_id = st.id) limit 2;
    get diagnostics n = row_count;
    if cid is null then return json_build_object('ok', false, 'message', 'No customer of yours with this name.'); end if;
    insert into zekri.customer_notes (business_id, customer_id, staff_id, kind, body, verified, source)
    values (bz.id, cid, st.id, case when lower(a->>'kind') = 'formula' then 'formula' else 'note' end, a->>'text', true, 'staff_bot');
    return json_build_object('ok', true, 'message', 'Note saved.');
  end if;

  if act = 'book' then
    begin
      lt := (d::text || ' ' || (a->>'time'))::timestamp; t0 := lt at time zone bz.timezone;
    exception when others then return json_build_object('ok', false, 'message', 'Need time as HH:MM.'); end;
    select * into sv from zekri.services where business_id = bz.id and active
       and (name ilike '%' || coalesce(a->>'service', '#') || '%' or coalesce(a->>'service', '#') ilike '%' || name || '%'
            or split_part(lower(name), ' ', array_length(string_to_array(name, ' '), 1)) like left(lower(coalesce(a->>'service', '#')), 5) || '%')
     order by length(name) limit 1;
    if sv.id is null then return json_build_object('ok', false, 'message', 'Service not found.',
      'services', (select json_agg(name order by name) from zekri.services where business_id = bz.id and active)); end if;
    if nm is null then return json_build_object('ok', false, 'message', 'Need customer_name.'); end if;
    if coalesce(a->>'phone', '') <> '' then
      select id into cid from zekri.customers where business_id = bz.id and phone is not null
         and regexp_replace(phone, '\D', '', 'g') = regexp_replace(a->>'phone', '\D', '', 'g') limit 1;
    end if;
    if cid is null then select id into cid from zekri.customers where business_id = bz.id and lower(name) = lower(nm) limit 1; end if;
    if cid is null then
      insert into zekri.customers (business_id, name, phone) values (bz.id, nm, nullif(a->>'phone', '')) returning id into cid;
    end if;
    begin
      insert into zekri.appointments (business_id, customer_id, staff_id, service_id, starts_at, ends_at, status, channel)
      values (bz.id, cid, st.id, sv.id, t0, t0 + make_interval(mins => sv.duration_min), 'confirmed', 'in_person');
    exception when exclusion_violation then
      return json_build_object('ok', false, 'message', 'You already have an appointment at this time.');
    end;
    return json_build_object('ok', true, 'message', 'Appointment booked.', 'service', sv.name, 'start', to_char(lt, 'YYYY-MM-DD HH24:MI'));
  end if;

  if act not in ('confirm','cancel','no_show','complete','move') then
    return json_build_object('ok', false, 'message', 'Unknown action. Use list, confirm, cancel, no_show, complete, move, note or book.');
  end if;
  if nm is null then return json_build_object('ok', false, 'message', 'Need customer_name.'); end if;

  select count(*) into n from zekri.appointments x join zekri.customers c on c.id = x.customer_id
   where x.staff_id = st.id and x.status = any(actv) and (x.starts_at at time zone bz.timezone)::date = d and c.name ilike '%' || nm || '%';
  if n > 1 then
    select json_agg(json_build_object('time', to_char(x.starts_at at time zone bz.timezone, 'HH24:MI'), 'customer', c.name) order by x.starts_at) into lst
      from zekri.appointments x join zekri.customers c on c.id = x.customer_id
     where x.staff_id = st.id and x.status = any(actv) and (x.starts_at at time zone bz.timezone)::date = d and c.name ilike '%' || nm || '%';
    return json_build_object('ok', false, 'message', 'More than one match. Ask which one (by time) and send time.', 'matches', lst);
  end if;
  select x.* into ap from zekri.appointments x join zekri.customers c on c.id = x.customer_id
   where x.staff_id = st.id and x.status = any(actv) and c.name ilike '%' || nm || '%'
     and (case when a ? 'date' then (x.starts_at at time zone bz.timezone)::date = d else x.starts_at >= date_trunc('day', now()) - interval '1 day' end)
   order by abs(extract(epoch from x.starts_at - now())) limit 1;
  if ap.id is null then return json_build_object('ok', false, 'message', 'No open appointment of yours for this customer.'); end if;

  if act = 'confirm' then update zekri.appointments set status = 'confirmed' where id = ap.id;
  elsif act = 'cancel' then update zekri.appointments set status = 'cancelled' where id = ap.id;
  elsif act = 'no_show' then update zekri.appointments set status = 'no_show' where id = ap.id;
  elsif act = 'complete' then
    update zekri.appointments set status = 'completed' where id = ap.id;
    if not exists (select 1 from zekri.service_records where appointment_id = ap.id) then
      insert into zekri.service_records (business_id, appointment_id, customer_id, staff_id, service_id, price_minor, list_price_minor)
      select bz.id, ap.id, ap.customer_id, ap.staff_id, ap.service_id,
             coalesce(round((a->>'price')::numeric * 100)::bigint, s.price_minor), s.price_minor
        from zekri.services s where s.id = ap.service_id;
    end if;
  elsif act = 'move' then
    begin
      lt := (coalesce(nullif(a->>'new_date', ''), to_char(ap.starts_at at time zone bz.timezone, 'YYYY-MM-DD')) || ' ' || (a->>'new_time'))::timestamp;
      t0 := lt at time zone bz.timezone;
    exception when others then return json_build_object('ok', false, 'message', 'Need new_time as HH:MM (and optional new_date YYYY-MM-DD).'); end;
    begin
      update zekri.appointments set starts_at = t0, ends_at = t0 + (ap.ends_at - ap.starts_at) where id = ap.id;
    exception when exclusion_violation then
      return json_build_object('ok', false, 'message', 'You already have an appointment at that time.');
    end;
  end if;
  return json_build_object('ok', true, 'message', 'Done.', 'action', act,
    'customer', (select name from zekri.customers where id = ap.customer_id),
    'was', to_char(ap.starts_at at time zone bz.timezone, 'YYYY-MM-DD HH24:MI'));
end $$;
revoke execute on function zekri.staff_core(uuid, jsonb) from public, anon, authenticated;

drop function if exists zekri.zekri_staff(jsonb);

-- Telegram personel botu: sohbet ↔ personel eşleşmesi, PIN deneme sınırı, kısa sohbet geçmişi
create table if not exists zekri.staff_chats (
  chat_id bigint primary key,
  staff_id uuid not null references zekri.staff on delete cascade,
  linked_at timestamptz not null default now()
);
create table if not exists zekri.staff_pin_fails (
  chat_id bigint primary key,
  n int not null default 0,
  last_at timestamptz not null default now()
);
create table if not exists zekri.staff_chat_log (
  id bigint generated always as identity primary key,
  chat_id bigint not null,
  role text not null check (role in ('user','model')),
  body text not null,
  created_at timestamptz not null default now()
);
create index if not exists staff_chat_log_chat on zekri.staff_chat_log (chat_id, created_at);
alter table zekri.staff_chats enable row level security;
alter table zekri.staff_pin_fails enable row level security;
alter table zekri.staff_chat_log enable row level security;

create or replace function zekri.tg_whoami(p_chat bigint) returns json
language sql security definer set search_path = zekri as $$
  select json_build_object('staff_id', s.id, 'name', s.name, 'business', b.name, 'timezone', b.timezone)
    from zekri.staff_chats c join zekri.staff s on s.id = c.staff_id and s.active join zekri.businesses b on b.id = s.business_id
   where c.chat_id = p_chat $$;

create or replace function zekri.tg_link(p_chat bigint, p_token text, p_pin text) returns json
language plpgsql security definer set search_path = zekri, extensions as $$
declare b uuid; sid uuid; f zekri.staff_pin_fails;
begin
  select * into f from zekri.staff_pin_fails where chat_id = p_chat;
  if f.n >= 5 and f.last_at > now() - interval '1 hour' then
    return json_build_object('ok', false, 'message', 'locked');
  end if;
  select business_id into b from zekri.bot_tokens where label = 'staff' and token_hash = encode(digest(coalesce(p_token,''), 'sha256'), 'hex');
  if b is not null then
    select id into sid from zekri.staff where business_id = b and active and pin_hash = encode(digest(b::text || trim(coalesce(p_pin,'')), 'sha256'), 'hex');
  end if;
  if sid is null then
    insert into zekri.staff_pin_fails (chat_id, n, last_at) values (p_chat, 1, now())
      on conflict (chat_id) do update set n = case when staff_pin_fails.last_at < now() - interval '1 hour' then 1 else staff_pin_fails.n + 1 end, last_at = now();
    return json_build_object('ok', false, 'message', 'wrong_pin');
  end if;
  delete from zekri.staff_pin_fails where chat_id = p_chat;
  insert into zekri.staff_chats (chat_id, staff_id) values (p_chat, sid)
    on conflict (chat_id) do update set staff_id = excluded.staff_id, linked_at = now();
  return json_build_object('ok', true, 'name', (select name from zekri.staff where id = sid));
end $$;

create or replace function zekri.tg_unlink(p_chat bigint) returns void
language sql security definer set search_path = zekri as $$
  delete from zekri.staff_chats where chat_id = p_chat; delete from zekri.staff_chat_log where chat_id = p_chat $$;

create or replace function zekri.tg_cmd(p_chat bigint, p_args jsonb) returns json
language plpgsql security definer set search_path = zekri as $$
declare sid uuid;
begin
  select staff_id into sid from zekri.staff_chats where chat_id = p_chat;
  if sid is null then return json_build_object('ok', false, 'message', 'not_linked'); end if;
  return zekri.staff_core(sid, p_args);
end $$;

create or replace function zekri.tg_log(p_chat bigint, p_role text, p_body text) returns json
language plpgsql security definer set search_path = zekri as $$
begin
  if p_role is not null then
    insert into zekri.staff_chat_log (chat_id, role, body) values (p_chat, p_role, left(p_body, 2000));
    delete from zekri.staff_chat_log where created_at < now() - interval '2 days';
  end if;
  return coalesce((select json_agg(json_build_object('role', role, 'body', body) order by id)
    from (select * from zekri.staff_chat_log where chat_id = p_chat and created_at > now() - interval '30 minutes' order by id desc limit 10) x), '[]'::json);
end $$;

revoke execute on function zekri.tg_whoami(bigint), zekri.tg_link(bigint, text, text), zekri.tg_unlink(bigint),
  zekri.tg_cmd(bigint, jsonb), zekri.tg_log(bigint, text, text) from public, anon, authenticated;
grant execute on function zekri.tg_whoami(bigint), zekri.tg_link(bigint, text, text), zekri.tg_unlink(bigint),
  zekri.tg_cmd(bigint, jsonb), zekri.tg_log(bigint, text, text), zekri.staff_core(uuid, jsonb) to service_role;
grant usage on schema zekri to service_role;
notify pgrst, 'reload schema';
```

## staffbot_run.sql

```sql
create or replace function zekri.staff_core(p_staff uuid, p_args jsonb) returns json
language plpgsql security definer set search_path = zekri, extensions as $$
declare
  a jsonb := p_args; bz zekri.businesses; st zekri.staff; act text; d date; nm text;
  ap zekri.appointments; n int; t0 timestamptz; lt timestamp; sv zekri.services; cid uuid; lst json;
  actv constant text[] := array['requested','confirmed','awaiting_reply'];
begin
  select * into st from zekri.staff where id = p_staff and active;
  if st.id is null then return json_build_object('ok', false, 'message', 'Staff not found.'); end if;
  select * into bz from zekri.businesses where id = st.business_id;
  act := lower(coalesce(a->>'action', 'list'));
  begin
    d := coalesce(nullif(a->>'date', ''), to_char(now() at time zone bz.timezone, 'YYYY-MM-DD'))::date;
  exception when others then return json_build_object('ok', false, 'message', 'Invalid date. Use YYYY-MM-DD.'); end;
  nm := nullif(trim(coalesce(a->>'customer_name', '')), '');

  if act = 'list' then
    select json_agg(json_build_object('time', to_char(x.starts_at at time zone bz.timezone, 'HH24:MI'), 'customer', c.name,
             'service', s.name, 'status', x.status) order by x.starts_at) into lst
      from zekri.appointments x join zekri.customers c on c.id = x.customer_id join zekri.services s on s.id = x.service_id
     where x.staff_id = st.id and (x.starts_at at time zone bz.timezone)::date = d and x.status <> 'cancelled';
    return json_build_object('ok', true, 'staff', st.name, 'date', d, 'appointments', coalesce(lst, '[]'::json));
  end if;

  if act = 'note' then
    if nm is null or coalesce(a->>'text', '') = '' then return json_build_object('ok', false, 'message', 'Need customer_name and text.'); end if;
    select c.id into cid from zekri.customers c where c.business_id = bz.id and c.name ilike '%' || nm || '%'
       and exists (select 1 from zekri.appointments x where x.customer_id = c.id and x.staff_id = st.id) limit 2;
    get diagnostics n = row_count;
    if cid is null then return json_build_object('ok', false, 'message', 'No customer of yours with this name.'); end if;
    insert into zekri.customer_notes (business_id, customer_id, staff_id, kind, body, verified, source)
    values (bz.id, cid, st.id, case when lower(a->>'kind') = 'formula' then 'formula' else 'note' end, a->>'text', true, 'staff_bot');
    return json_build_object('ok', true, 'message', 'Note saved.');
  end if;

  if act = 'book' then
    begin
      lt := (d::text || ' ' || (a->>'time'))::timestamp; t0 := lt at time zone bz.timezone;
    exception when others then return json_build_object('ok', false, 'message', 'Need time as HH:MM.'); end;
    select * into sv from zekri.services where business_id = bz.id and active
       and (name ilike '%' || coalesce(a->>'service', '#') || '%' or coalesce(a->>'service', '#') ilike '%' || name || '%'
            or split_part(lower(name), ' ', array_length(string_to_array(name, ' '), 1)) like left(lower(coalesce(a->>'service', '#')), 5) || '%')
     order by length(name) limit 1;
    if sv.id is null then return json_build_object('ok', false, 'message', 'Service not found.',
      'services', (select json_agg(name order by name) from zekri.services where business_id = bz.id and active)); end if;
    if nm is null then return json_build_object('ok', false, 'message', 'Need customer_name.'); end if;
    if coalesce(a->>'phone', '') <> '' then
      select id into cid from zekri.customers where business_id = bz.id and phone is not null
         and regexp_replace(phone, '\D', '', 'g') = regexp_replace(a->>'phone', '\D', '', 'g') limit 1;
    end if;
    if cid is null then select id into cid from zekri.customers where business_id = bz.id and lower(name) = lower(nm) limit 1; end if;
    if cid is null then
      insert into zekri.customers (business_id, name, phone) values (bz.id, nm, nullif(a->>'phone', '')) returning id into cid;
    end if;
    begin
      insert into zekri.appointments (business_id, customer_id, staff_id, service_id, starts_at, ends_at, status, channel)
      values (bz.id, cid, st.id, sv.id, t0, t0 + make_interval(mins => sv.duration_min), 'confirmed', 'in_person');
    exception when exclusion_violation then
      return json_build_object('ok', false, 'message', 'You already have an appointment at this time.');
    end;
    return json_build_object('ok', true, 'message', 'Appointment booked.', 'service', sv.name, 'start', to_char(lt, 'YYYY-MM-DD HH24:MI'));
  end if;

  if act not in ('confirm','cancel','no_show','complete','move') then
    return json_build_object('ok', false, 'message', 'Unknown action. Use list, confirm, cancel, no_show, complete, move, note or book.');
  end if;
  if nm is null then return json_build_object('ok', false, 'message', 'Need customer_name.'); end if;

  select count(*) into n from zekri.appointments x join zekri.customers c on c.id = x.customer_id
   where x.staff_id = st.id and x.status = any(actv) and (x.starts_at at time zone bz.timezone)::date = d and c.name ilike '%' || nm || '%';
  if n > 1 then
    select json_agg(json_build_object('time', to_char(x.starts_at at time zone bz.timezone, 'HH24:MI'), 'customer', c.name) order by x.starts_at) into lst
      from zekri.appointments x join zekri.customers c on c.id = x.customer_id
     where x.staff_id = st.id and x.status = any(actv) and (x.starts_at at time zone bz.timezone)::date = d and c.name ilike '%' || nm || '%';
    return json_build_object('ok', false, 'message', 'More than one match. Ask which one (by time) and send time.', 'matches', lst);
  end if;
  select x.* into ap from zekri.appointments x join zekri.customers c on c.id = x.customer_id
   where x.staff_id = st.id and x.status = any(actv) and c.name ilike '%' || nm || '%'
     and (case when a ? 'date' then (x.starts_at at time zone bz.timezone)::date = d else x.starts_at >= date_trunc('day', now()) - interval '1 day' end)
   order by abs(extract(epoch from x.starts_at - now())) limit 1;
  if ap.id is null then return json_build_object('ok', false, 'message', 'No open appointment of yours for this customer.'); end if;

  if act = 'confirm' then update zekri.appointments set status = 'confirmed' where id = ap.id;
  elsif act = 'cancel' then update zekri.appointments set status = 'cancelled' where id = ap.id;
  elsif act = 'no_show' then update zekri.appointments set status = 'no_show' where id = ap.id;
  elsif act = 'complete' then
    update zekri.appointments set status = 'completed' where id = ap.id;
    if not exists (select 1 from zekri.service_records where appointment_id = ap.id) then
      insert into zekri.service_records (business_id, appointment_id, customer_id, staff_id, service_id, price_minor, list_price_minor)
      select bz.id, ap.id, ap.customer_id, ap.staff_id, ap.service_id,
             coalesce(round((a->>'price')::numeric * 100)::bigint, s.price_minor), s.price_minor
        from zekri.services s where s.id = ap.service_id;
    end if;
  elsif act = 'move' then
    begin
      lt := (coalesce(nullif(a->>'new_date', ''), to_char(ap.starts_at at time zone bz.timezone, 'YYYY-MM-DD')) || ' ' || (a->>'new_time'))::timestamp;
      t0 := lt at time zone bz.timezone;
    exception when others then return json_build_object('ok', false, 'message', 'Need new_time as HH:MM (and optional new_date YYYY-MM-DD).'); end;
    begin
      update zekri.appointments set starts_at = t0, ends_at = t0 + (ap.ends_at - ap.starts_at) where id = ap.id;
    exception when exclusion_violation then
      return json_build_object('ok', false, 'message', 'You already have an appointment at that time.');
    end;
  end if;
  return json_build_object('ok', true, 'message', 'Done.', 'action', act,
    'customer', (select name from zekri.customers where id = ap.customer_id),
    'was', to_char(ap.starts_at at time zone bz.timezone, 'YYYY-MM-DD HH24:MI'));
end $$;
revoke execute on function zekri.staff_core(uuid, jsonb) from public, anon, authenticated;

drop function if exists zekri.zekri_staff(jsonb);

create table if not exists zekri.staff_chats (
  chat_id bigint primary key,
  staff_id uuid not null references zekri.staff on delete cascade,
  linked_at timestamptz not null default now()
);
create table if not exists zekri.staff_pin_fails (
  chat_id bigint primary key,
  n int not null default 0,
  last_at timestamptz not null default now()
);
create table if not exists zekri.staff_chat_log (
  id bigint generated always as identity primary key,
  chat_id bigint not null,
  role text not null check (role in ('user','model')),
  body text not null,
  created_at timestamptz not null default now()
);
create index if not exists staff_chat_log_chat on zekri.staff_chat_log (chat_id, created_at);
alter table zekri.staff_chats enable row level security;
alter table zekri.staff_pin_fails enable row level security;
alter table zekri.staff_chat_log enable row level security;

create or replace function zekri.tg_whoami(p_chat bigint) returns json
language sql security definer set search_path = zekri as $$
  select json_build_object('staff_id', s.id, 'name', s.name, 'business', b.name, 'timezone', b.timezone)
    from zekri.staff_chats c join zekri.staff s on s.id = c.staff_id and s.active join zekri.businesses b on b.id = s.business_id
   where c.chat_id = p_chat $$;

create or replace function zekri.tg_link(p_chat bigint, p_token text, p_pin text) returns json
language plpgsql security definer set search_path = zekri, extensions as $$
declare b uuid; sid uuid; f zekri.staff_pin_fails;
begin
  select * into f from zekri.staff_pin_fails where chat_id = p_chat;
  if f.n >= 5 and f.last_at > now() - interval '1 hour' then
    return json_build_object('ok', false, 'message', 'locked');
  end if;
  select business_id into b from zekri.bot_tokens where label = 'staff' and token_hash = encode(digest(coalesce(p_token,''), 'sha256'), 'hex');
  if b is not null then
    select id into sid from zekri.staff where business_id = b and active and pin_hash = encode(digest(b::text || trim(coalesce(p_pin,'')), 'sha256'), 'hex');
  end if;
  if sid is null then
    insert into zekri.staff_pin_fails (chat_id, n, last_at) values (p_chat, 1, now())
      on conflict (chat_id) do update set n = case when staff_pin_fails.last_at < now() - interval '1 hour' then 1 else staff_pin_fails.n + 1 end, last_at = now();
    return json_build_object('ok', false, 'message', 'wrong_pin');
  end if;
  delete from zekri.staff_pin_fails where chat_id = p_chat;
  insert into zekri.staff_chats (chat_id, staff_id) values (p_chat, sid)
    on conflict (chat_id) do update set staff_id = excluded.staff_id, linked_at = now();
  return json_build_object('ok', true, 'name', (select name from zekri.staff where id = sid));
end $$;

create or replace function zekri.tg_unlink(p_chat bigint) returns void
language sql security definer set search_path = zekri as $$
  delete from zekri.staff_chats where chat_id = p_chat; delete from zekri.staff_chat_log where chat_id = p_chat $$;

create or replace function zekri.tg_cmd(p_chat bigint, p_args jsonb) returns json
language plpgsql security definer set search_path = zekri as $$
declare sid uuid;
begin
  select staff_id into sid from zekri.staff_chats where chat_id = p_chat;
  if sid is null then return json_build_object('ok', false, 'message', 'not_linked'); end if;
  return zekri.staff_core(sid, p_args);
end $$;

create or replace function zekri.tg_log(p_chat bigint, p_role text, p_body text) returns json
language plpgsql security definer set search_path = zekri as $$
begin
  if p_role is not null then
    insert into zekri.staff_chat_log (chat_id, role, body) values (p_chat, p_role, left(p_body, 2000));
    delete from zekri.staff_chat_log where created_at < now() - interval '2 days';
  end if;
  return coalesce((select json_agg(json_build_object('role', role, 'body', body) order by id)
    from (select * from zekri.staff_chat_log where chat_id = p_chat and created_at > now() - interval '30 minutes' order by id desc limit 10) x), '[]'::json);
end $$;

revoke execute on function zekri.tg_whoami(bigint), zekri.tg_link(bigint, text, text), zekri.tg_unlink(bigint),
  zekri.tg_cmd(bigint, jsonb), zekri.tg_log(bigint, text, text) from public, anon, authenticated;
grant execute on function zekri.tg_whoami(bigint), zekri.tg_link(bigint, text, text), zekri.tg_unlink(bigint),
  zekri.tg_cmd(bigint, jsonb), zekri.tg_log(bigint, text, text), zekri.staff_core(uuid, jsonb) to service_role;
grant usage on schema zekri to service_role;
notify pgrst, 'reload schema';
```

## returns.sql

```sql
alter table zekri.services add column if not exists return_days int;
update zekri.services set return_days = case name
  when 'Kadın saç kesimi' then 42 when 'Dip boya' then 35 when 'Tüm boya' then 42
  when 'Röfle' then 56 when 'Keratin' then 90 when 'Manikür' then 21 else return_days end;
create table if not exists zekri.staff_service_prefs (
  business_id uuid not null references zekri.businesses on delete cascade,
  staff_id uuid not null references zekri.staff on delete cascade,
  service_id uuid not null references zekri.services on delete cascade,
  return_days int,
  primary key (staff_id, service_id)
);
alter table zekri.staff_service_prefs enable row level security;
drop policy if exists prefs_read on zekri.staff_service_prefs;
drop policy if exists prefs_write on zekri.staff_service_prefs;
create policy prefs_read on zekri.staff_service_prefs for select to authenticated using (zekri.is_member(business_id));
create policy prefs_write on zekri.staff_service_prefs for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
grant all on zekri.staff_service_prefs to authenticated, service_role;
notify pgrst, 'reload schema';
```

## growth.sql

```sql
alter table zekri.businesses
  add column if not exists google_review_url text,
  add column if not exists ref_new_kind text not null default 'percent',
  add column if not exists ref_new_value numeric not null default 10,
  add column if not exists ref_old_kind text not null default 'percent',
  add column if not exists ref_old_value numeric not null default 10,
  add column if not exists ref_new_item text,
  add column if not exists ref_old_item text;
alter table zekri.customers
  add column if not exists ref_code text default upper(substr(md5(random()::text), 1, 6)),
  add column if not exists referred_by uuid references zekri.customers on delete set null;
update zekri.customers set ref_code = upper(substr(md5(random()::text || id::text), 1, 6)) where ref_code is null;

create table if not exists zekri.packages (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  name text not null,
  service_id uuid not null references zekri.services on delete cascade,
  sessions int not null check (sessions > 0),
  price_minor bigint not null check (price_minor >= 0),
  active boolean not null default true
);
create table if not exists zekri.customer_packages (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  customer_id uuid not null references zekri.customers on delete cascade,
  package_id uuid not null references zekri.packages on delete cascade,
  sessions_left int not null,
  created_at timestamptz not null default now()
);
create table if not exists zekri.rewards (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  customer_id uuid not null references zekri.customers on delete cascade,
  kind text not null check (kind in ('percent','fixed','gift')),
  value numeric not null default 0,
  item text,
  reason text,
  used boolean not null default false,
  created_at timestamptz not null default now()
);
do $$ declare t text; begin
  foreach t in array array['packages','customer_packages','rewards'] loop
    execute format('alter table zekri.%I enable row level security', t);
    execute format('drop policy if exists %I on zekri.%I', t||'_read', t);
    execute format('drop policy if exists %I on zekri.%I', t||'_write', t);
    execute format('create policy %I on zekri.%I for select to authenticated using (zekri.is_member(business_id))', t||'_read', t);
    execute format('create policy %I on zekri.%I for all to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id))', t||'_write', t);
    execute format('grant all on zekri.%I to authenticated, service_role', t);
  end loop;
end $$;
notify pgrst, 'reload schema';
```

## loyalty.sql

```sql
alter table zekri.businesses
  add column if not exists cashback_pct numeric not null default 0,
  add column if not exists pts_per_100 numeric not null default 0,
  add column if not exists pts_goal int not null default 100,
  add column if not exists pts_kind text not null default 'percent',
  add column if not exists pts_value numeric not null default 10,
  add column if not exists pts_item text;
create table if not exists zekri.wallet_tx (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  customer_id uuid not null references zekri.customers on delete cascade,
  amount_minor bigint not null,
  kind text not null check (kind in ('cashback','topup','spend','adjust')),
  note text,
  created_at timestamptz not null default now()
);
create table if not exists zekri.points_tx (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  customer_id uuid not null references zekri.customers on delete cascade,
  points int not null,
  reason text,
  created_at timestamptz not null default now()
);
do $$ declare t text; begin
  foreach t in array array['wallet_tx','points_tx'] loop
    execute format('alter table zekri.%I enable row level security', t);
    execute format('drop policy if exists %I on zekri.%I', t||'_read', t);
    execute format('drop policy if exists %I on zekri.%I', t||'_write', t);
    execute format('create policy %I on zekri.%I for select to authenticated using (zekri.is_member(business_id))', t||'_read', t);
    execute format('grant all on zekri.%I to authenticated, service_role', t);
  end loop;
end $$;
drop policy if exists wallet_tx_write on zekri.wallet_tx;
drop policy if exists points_tx_write on zekri.points_tx;
create policy wallet_tx_write on zekri.wallet_tx for insert to authenticated with check (zekri.is_manager(business_id));
create policy points_tx_write on zekri.points_tx for insert to authenticated with check (zekri.is_member(business_id));
drop policy if exists rewards_points on zekri.rewards;
create policy rewards_points on zekri.rewards for insert to authenticated with check (zekri.is_member(business_id) and reason like 'pts:%');
notify pgrst, 'reload schema';
```

## campaigns.sql

```sql
-- ZEKRI v1.7: kampanyalar, personel botu (hediye, kampanya, rapor), akşam raporu
alter table zekri.businesses
  add column if not exists camp_kind text not null default 'percent',
  add column if not exists camp_value numeric not null default 15,
  add column if not exists camp_item text,
  add column if not exists camp_segment text not null default 'lost',
  add column if not exists camp_days int not null default 14,
  add column if not exists report_hour int not null default 21,
  add column if not exists report_sent_on date;
alter table zekri.staff add column if not exists gets_report boolean not null default false;

create table if not exists zekri.campaigns (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references zekri.businesses on delete cascade,
  title text not null,
  kind text not null check (kind in ('percent','fixed','gift')),
  value numeric not null default 0,
  item text,
  service_id uuid references zekri.services on delete set null,
  segment text not null default 'all' check (segment in ('all','new','loyal','lost','due')),
  staff_id uuid references zekri.staff on delete set null,
  ends_on date not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table zekri.rewards
  add column if not exists expires_on date,
  add column if not exists campaign_id uuid references zekri.campaigns on delete cascade;

alter table zekri.campaigns enable row level security;
drop policy if exists campaigns_read on zekri.campaigns;
drop policy if exists campaigns_write on zekri.campaigns;
create policy campaigns_read on zekri.campaigns for select to authenticated using (zekri.is_member(business_id));
create policy campaigns_write on zekri.campaigns for update to authenticated using (zekri.is_manager(business_id)) with check (zekri.is_manager(business_id));
grant all on zekri.campaigns to authenticated, service_role;
-- personel de hediyeyi "kullanıldı" yapabilsin
drop policy if exists rewards_use on zekri.rewards;
create policy rewards_use on zekri.rewards for update to authenticated using (zekri.is_member(business_id)) with check (zekri.is_member(business_id));

-- hedef müşteriler (panel segmentleriyle aynı mantık)
create or replace function zekri.camp_targets(p_biz uuid, p_seg text, p_staff uuid) returns setof uuid
language sql stable security definer set search_path = zekri as $$
  with tz as (select (now() at time zone timezone)::date as today from zekri.businesses where id = p_biz),
  v as (
    select c.id,
      (select count(*) from zekri.appointments a where a.customer_id = c.id and a.status = 'completed') as n,
      (select max((a.starts_at at time zone b.timezone)::date) from zekri.appointments a where a.customer_id = c.id and a.status = 'completed') as last_d,
      exists (select 1 from zekri.appointments a where a.customer_id = c.id and a.status in ('requested','confirmed','awaiting_reply')
              and a.starts_at >= date_trunc('day', now())) as fut,
      (select coalesce(p.return_days, s.return_days)
         from zekri.appointments a join zekri.services s on s.id = a.service_id
         left join zekri.staff_service_prefs p on p.staff_id = a.staff_id and p.service_id = a.service_id
        where a.customer_id = c.id and a.status = 'completed' order by a.starts_at desc limit 1) as ret
    from zekri.customers c join zekri.businesses b on b.id = c.business_id
    where c.business_id = p_biz
      and (p_staff is null or exists (select 1 from zekri.appointments a where a.customer_id = c.id and a.staff_id = p_staff))
  )
  select v.id from v, tz where
    case coalesce(p_seg, 'all')
      when 'all' then true
      when 'lost' then v.n >= 1 and v.last_d < tz.today - 60 and not v.fut
      when 'loyal' then v.n >= 3 and not (v.last_d < tz.today - 60 and not v.fut)
      when 'new' then v.n < 3 and not (v.n >= 1 and v.last_d < tz.today - 60 and not v.fut)
      when 'due' then v.ret > 0 and not v.fut and v.last_d + v.ret <= tz.today + 3
      else false end $$;

-- kampanya oluştur + hedef müşterilere hediye yaz (iç fonksiyon)
create or replace function zekri.camp_core(p_biz uuid, p_staff uuid, a jsonb) returns json
language plpgsql security definer set search_path = zekri as $$
declare bz zekri.businesses; cid uuid; n int; sv uuid; k text; seg text; ends date;
begin
  select * into bz from zekri.businesses where id = p_biz;
  k := coalesce(nullif(a->>'kind', ''), bz.camp_kind);
  if k not in ('percent','fixed','gift') then k := bz.camp_kind; end if;
  seg := coalesce(nullif(a->>'segment', ''), bz.camp_segment);
  if seg not in ('all','new','loyal','lost','due') then seg := bz.camp_segment; end if;
  ends := (now() at time zone bz.timezone)::date + coalesce(nullif(a->>'days', '')::int, bz.camp_days);
  if coalesce(a->>'service', '') <> '' then
    select id into sv from zekri.services where business_id = p_biz and active
       and (name ilike '%' || (a->>'service') || '%' or (a->>'service') ilike '%' || name || '%') order by length(name) limit 1;
  end if;
  insert into zekri.campaigns (business_id, title, kind, value, item, service_id, segment, staff_id, ends_on)
  values (p_biz, coalesce(nullif(trim(a->>'title'), ''), 'Kampanya'), k,
          coalesce(nullif(a->>'value', '')::numeric, case when k = bz.camp_kind then bz.camp_value else 0 end),
          coalesce(nullif(trim(a->>'item'), ''), case when k = 'gift' then bz.camp_item end), sv, seg, p_staff, ends)
  returning id into cid;
  insert into zekri.rewards (business_id, customer_id, kind, value, item, reason, used, expires_on, campaign_id)
  select p_biz, t, c.kind, c.value, c.item, 'camp:' || c.title, false, c.ends_on, c.id
    from zekri.camp_targets(p_biz, seg, p_staff) t, zekri.campaigns c where c.id = cid;
  get diagnostics n = row_count;
  return (select json_build_object('ok', true, 'id', c.id, 'title', c.title, 'kind', c.kind, 'value', c.value, 'item', c.item,
    'segment', c.segment, 'ends_on', c.ends_on, 'service', (select name from zekri.services where id = c.service_id), 'customers', n)
    from zekri.campaigns c where c.id = cid);
end $$;
revoke execute on function zekri.camp_core(uuid, uuid, jsonb), zekri.camp_targets(uuid, text, uuid) from public, anon, authenticated;

-- panelden (yönetici)
create or replace function zekri.camp_create(p_biz uuid, p_args jsonb) returns json
language plpgsql security definer set search_path = zekri as $$
begin
  if not zekri.is_manager(p_biz) then return json_build_object('ok', false, 'message', 'not_allowed'); end if;
  return zekri.camp_core(p_biz, null, p_args);
end $$;
create or replace function zekri.camp_stop(p_id uuid) returns text
language plpgsql security definer set search_path = zekri as $$
declare b uuid;
begin
  select business_id into b from zekri.campaigns where id = p_id;
  if b is null or not zekri.is_manager(b) then return 'not_allowed'; end if;
  update zekri.campaigns set active = false where id = p_id;
  delete from zekri.rewards where campaign_id = p_id and not used;
  return 'ok';
end $$;
revoke execute on function zekri.camp_create(uuid, jsonb), zekri.camp_stop(uuid) from public, anon;
grant execute on function zekri.camp_create(uuid, jsonb), zekri.camp_stop(uuid) to authenticated;

-- günlük rapor metni
create or replace function zekri.report_text(p_biz uuid) returns text
language sql stable security definer set search_path = zekri as $$
  with b as (select *, (now() at time zone timezone)::date as today from zekri.businesses where id = p_biz),
  ap as (select a.* from zekri.appointments a, b where a.business_id = p_biz and (a.starts_at at time zone b.timezone)::date = b.today)
  select format('📊 %s — %s%sBugün %s hizmet tamamlandı, ciro %s TL, tahsilat %s TL. %s iptal, %s gelmeyen. Bekleyen %s talep var. Yarın %s randevu var.',
    b.name, to_char(b.today, 'DD.MM.YYYY'), E'\n',
    (select count(*) from ap where status = 'completed'),
    to_char(coalesce((select sum(r.price_minor) from zekri.service_records r where r.business_id = p_biz and (r.completed_at at time zone b.timezone)::date = b.today), 0) / 100.0, 'FM999G999G990'),
    to_char(coalesce((select sum(case when p.kind = 'refund' then -1 else 1 end * p.amount_minor) from zekri.payments p
       where p.business_id = p_biz and p.method <> 'wallet' and (p.created_at at time zone b.timezone)::date = b.today), 0) / 100.0, 'FM999G999G990'),
    (select count(*) from ap where status = 'cancelled'), (select count(*) from ap where status = 'no_show'),
    (select count(*) from zekri.appointments a where a.business_id = p_biz and a.status = 'requested'),
    (select count(*) from zekri.appointments a where a.business_id = p_biz and a.status in ('requested','confirmed','awaiting_reply')
       and (a.starts_at at time zone b.timezone)::date = b.today + 1))
  from b $$;

-- saati gelen salonların raporu (her saat çağrılır, günde bir kez gönderir)
create or replace function zekri.report_due() returns json
language plpgsql security definer set search_path = zekri as $$
declare r record; out jsonb := '[]'::jsonb; txt text;
begin
  for r in select * from zekri.businesses
            where extract(hour from now() at time zone timezone) >= report_hour
              and report_sent_on is distinct from (now() at time zone timezone)::date loop
    update zekri.businesses set report_sent_on = (now() at time zone r.timezone)::date where id = r.id;
    txt := zekri.report_text(r.id);
    out := out || coalesce((select jsonb_agg(jsonb_build_object('chat', c.chat_id, 'text', txt))
      from zekri.staff_chats c join zekri.staff s on s.id = c.staff_id
     where s.business_id = r.id and s.active and s.gets_report), '[]'::jsonb);
  end loop;
  return out;
end $$;
revoke execute on function zekri.report_text(uuid), zekri.report_due() from public, anon, authenticated;
grant execute on function zekri.report_text(uuid), zekri.report_due(), zekri.camp_core(uuid, uuid, jsonb), zekri.camp_targets(uuid, text, uuid) to service_role;

-- personel botu: yeni komutlar (gift, campaign, report), eskiler staff_core'da
create or replace function zekri.tg_cmd(p_chat bigint, p_args jsonb) returns json
language plpgsql security definer set search_path = zekri as $$
declare sid uuid; st zekri.staff; act text; nm text; cid uuid; n int; rw zekri.rewards; k text;
begin
  select staff_id into sid from zekri.staff_chats where chat_id = p_chat;
  if sid is null then return json_build_object('ok', false, 'message', 'not_linked'); end if;
  select * into st from zekri.staff where id = sid;
  act := lower(coalesce(p_args->>'action', 'list'));

  if act = 'report' then
    if not st.gets_report then return json_build_object('ok', false, 'message', 'Only the salon manager receives the report.'); end if;
    return json_build_object('ok', true, 'report', zekri.report_text(st.business_id));
  end if;

  if act = 'campaign' then
    return zekri.camp_core(st.business_id, st.id, p_args);
  end if;

  if act = 'gift' then
    nm := nullif(trim(coalesce(p_args->>'customer_name', '')), '');
    if nm is null then return json_build_object('ok', false, 'message', 'Need customer_name.'); end if;
    select count(*) into n from zekri.customers c where c.business_id = st.business_id and c.name ilike '%' || nm || '%'
       and exists (select 1 from zekri.appointments x where x.customer_id = c.id and x.staff_id = st.id);
    if n = 0 then return json_build_object('ok', false, 'message', 'No customer of yours with this name.'); end if;
    if n > 1 then return json_build_object('ok', false, 'message', 'More than one customer. Ask for the full name.',
      'matches', (select json_agg(c.name) from zekri.customers c where c.business_id = st.business_id and c.name ilike '%' || nm || '%'
        and exists (select 1 from zekri.appointments x where x.customer_id = c.id and x.staff_id = st.id))); end if;
    select c.id into cid from zekri.customers c where c.business_id = st.business_id and c.name ilike '%' || nm || '%'
       and exists (select 1 from zekri.appointments x where x.customer_id = c.id and x.staff_id = st.id);
    k := coalesce(nullif(p_args->>'kind', ''), 'gift');
    if k not in ('percent','fixed','gift') then k := 'gift'; end if;
    select * into rw from zekri.rewards where customer_id = cid and not used and (expires_on is null or expires_on >= current_date)
      order by created_at desc limit 1;
    if rw.id is not null then
      update zekri.rewards set kind = k, value = coalesce(nullif(p_args->>'value', '')::numeric, case when k = 'gift' then 0 else value end),
        item = case when k = 'gift' then coalesce(nullif(trim(p_args->>'item'), ''), item) else null end where id = rw.id;
      return json_build_object('ok', true, 'message', 'Gift changed.', 'customer', (select name from zekri.customers where id = cid),
        'was', json_build_object('kind', rw.kind, 'value', rw.value, 'item', rw.item));
    end if;
    insert into zekri.rewards (business_id, customer_id, kind, value, item, reason, used)
    values (st.business_id, cid, k, coalesce(nullif(p_args->>'value', '')::numeric, 0), nullif(trim(p_args->>'item'), ''), 'staff:' || st.name, false);
    return json_build_object('ok', true, 'message', 'New gift added.', 'customer', (select name from zekri.customers where id = cid));
  end if;

  return zekri.staff_core(sid, p_args);
end $$;
revoke execute on function zekri.tg_cmd(bigint, jsonb) from public, anon, authenticated;
grant execute on function zekri.tg_cmd(bigint, jsonb) to service_role;
notify pgrst, 'reload schema';
```

## cron.sql

```sql
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
select cron.unschedule('zekri-report') where exists (select 1 from cron.job where jobname = 'zekri-report');
select cron.schedule('zekri-report', '5 * * * *', $$
  select net.http_post(
    url := 'https://zchmizereowcdmpmwjgv.supabase.co/functions/v1/Staff-bot',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', '<GİZLİ>'),
    body := '{"cron":"report"}'::jsonb)
$$);
```

## staff-bot.ts

```ts
// ZEKRI personel botu — Supabase Edge Function (Telegram webhook + OpenAI)
const TG = Deno.env.get("TELEGRAM_TOKEN") ?? "";
const TG_SECRET = Deno.env.get("TG_SECRET") ?? "";
const AI_KEY = Deno.env.get("AI_KEY") ?? "";
const AI_BASE = Deno.env.get("AI_BASE") ?? "https://api.openai.com/v1";
const MODEL = Deno.env.get("AI_MODEL") ?? "gpt-4.1-mini";
const STT_MODEL = Deno.env.get("STT_MODEL") ?? "gpt-4o-mini-transcribe";
const STAFF_TOKEN = Deno.env.get("STAFF_BOT_TOKEN") ?? "";
const SB_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SB_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

async function rpc(fn: string, args: Record<string, unknown>) {
  const headers: Record<string, string> = {
    apikey: SB_KEY, "Content-Type": "application/json",
    "Content-Profile": "zekri", "Accept-Profile": "zekri",
  };
  if (SB_KEY.startsWith("eyJ")) headers.Authorization = `Bearer ${SB_KEY}`;
  const r = await fetch(`${SB_URL}/rest/v1/rpc/${fn}`, { method: "POST", headers, body: JSON.stringify(args) });
  const txt = await r.text();
  if (!r.ok) throw new Error(`db ${fn} ${r.status}: ${txt.slice(0, 200)}`);
  return txt ? JSON.parse(txt) : null;
}

async function tg(method: string, body: Record<string, unknown>) {
  const r = await fetch(`https://api.telegram.org/bot${TG}/${method}`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
  });
  return r.json();
}
const say = (chat: number, text: string) => tg("sendMessage", { chat_id: chat, text });

const TOOLS = [{
  type: "function",
  function: {
    name: "staff_command",
    description: "Read or change this staff member's appointments in the salon system.",
    parameters: {
      type: "object",
      properties: {
        action: { type: "string", enum: ["list", "confirm", "cancel", "no_show", "complete", "move", "note", "book", "gift", "campaign", "report"] },
        customer_name: { type: "string", description: "Customer name as the staff member said it" },
        date: { type: "string", description: "YYYY-MM-DD. Leave empty for today." },
        time: { type: "string", description: "HH:MM 24h, for book" },
        new_date: { type: "string", description: "YYYY-MM-DD, for move (optional)" },
        new_time: { type: "string", description: "HH:MM 24h, for move" },
        service: { type: "string", description: "Service name, for book" },
        phone: { type: "string", description: "Customer phone, for book (optional)" },
        price: { type: "number", description: "Final price in TL, for complete (optional)" },
        text: { type: "string", description: "Note text, for note" },
        kind: { type: "string", enum: ["note", "formula", "percent", "fixed", "gift"], description: "note/formula for note; percent, fixed (TL) or gift (a product) for gift and campaign" },
        value: { type: "number", description: "For gift/campaign: percent or TL amount" },
        item: { type: "string", description: "For gift/campaign with kind gift: the product, e.g. Saç maskesi" },
        title: { type: "string", description: "Campaign title, for campaign" },
        segment: { type: "string", enum: ["all", "new", "loyal", "lost", "due"], description: "Campaign target. lost = not come for 60+ days, due = time to come back. Leave empty for the salon default." },
        days: { type: "number", description: "Campaign length in days (optional, salon default)" },
      },
      required: ["action"],
    },
  },
}];

class Limit extends Error {}

async function ai(path: string, init: RequestInit) {
  const r = await fetch(`${AI_BASE}${path}`, { ...init, headers: { Authorization: `Bearer ${AI_KEY}`, ...(init.headers ?? {}) } });
  if (r.status === 429) throw new Limit("limit");
  const j = await r.json();
  if (!r.ok) throw new Error(`ai ${r.status}: ${JSON.stringify(j).slice(0, 200)}`);
  return j;
}

async function transcribe(buf: ArrayBuffer) {
  const fd = new FormData();
  fd.append("file", new Blob([buf], { type: "audio/ogg" }), "voice.ogg");
  fd.append("model", STT_MODEL);
  fd.append("response_format", "json");
  const j = await ai("/audio/transcriptions", { method: "POST", body: fd });
  return String(j.text ?? "").trim();
}

async function askLLM(messages: unknown[]) {
  const j = await ai("/chat/completions", {
    method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ model: MODEL, messages, tools: TOOLS, tool_choice: "auto", temperature: 0.2 }),
  });
  return j?.choices?.[0]?.message ?? { role: "assistant", content: "" };
}

function system(name: string, tz: string) {
  const now = new Date();
  const today = now.toLocaleDateString("en-CA", { timeZone: tz });
  const wd = now.toLocaleDateString("en-US", { timeZone: tz, weekday: "long" });
  const hm = now.toLocaleTimeString("en-GB", { timeZone: tz, hour: "2-digit", minute: "2-digit" });
  return `You are the internal assistant of a hair salon. You talk only with the staff member "${name}".
Today is ${wd} ${today}, time ${hm} (${tz}).
The staff member writes or speaks short commands in Turkish or Persian, e.g. "bugün kim var", "Elif gelmedi", "Deniz'i 16:00'ya al", "Zeynep bitti 450", "yarın 14:00 Deniz kesim yaz", "Elif formül 7.1 + %6".
Use the staff_command tool: list, confirm (approve a request), cancel, no_show, complete (optional final price in TL), move (new_time, optional new_date), note (text, kind note or formula), book (customer_name, service, date, time, optional phone).
Convert relative days (bugün, yarın, cuma, امروز, فردا) to YYYY-MM-DD. Times are 24h HH:MM.
For cancel, move, book, gift and campaign: first repeat the change in one short line and ask "Onaylıyor musun?" and call the tool only after the staff member says yes (evet, tamam, olur, بله, آره). Run list, confirm, no_show, complete and note at once.
gift: change this customer's waiting gift/discount (e.g. "Elif'in hediyesini indirim yerine saç maskesi yap" → kind gift, item Saç maskesi; "%20 indirim yap" → kind percent, value 20).
campaign: the staff member describes an offer for their own customers (e.g. "kış kampanyası, uzun süredir gelmeyenlere %20, 2 hafta"). Fill only what they said; empty fields use the salon default. After it runs, tell how many customers got it and give one short ready WhatsApp text they can send.
report: today's salon summary (only for the manager).
If the tool returns "matches", ask which one by time. If it fails, explain briefly. Use only tool results; never invent appointments, names or times.
Reply in one or two short lines, in the staff member's language (Turkish by default). No markdown.`;
}

async function handle(msg: any) {
  const chat: number = msg.chat.id;
  const text: string = (msg.text ?? msg.caption ?? "").trim();

  if (/^\/(cikis|çıkış|logout)/i.test(text)) {
    await rpc("tg_unlink", { p_chat: chat });
    return say(chat, "Çıkış yapıldı. Tekrar girmek için PIN kodunu yaz.");
  }
  const me = await rpc("tg_whoami", { p_chat: chat });
  if (!me) {
    const pin = text.replace(/\D/g, "");
    if (/^\/start/.test(text) || pin.length < 4) return say(chat, "Merhaba 👋 Lütfen personel PIN kodunu yaz.");
    const r = await rpc("tg_link", { p_chat: chat, p_token: STAFF_TOKEN, p_pin: pin });
    if (r?.ok) {
      await tg("deleteMessage", { chat_id: chat, message_id: msg.message_id }).catch(() => {});
      return say(chat, `Hoş geldin ${r.name} 👋\nÖrnek: "bugün kim var", "Elif gelmedi", "Deniz'i 16:00'ya al", "Zeynep bitti". Sesli mesaj da gönderebilirsin.\nÇıkmak için /cikis`);
    }
    return say(chat, r?.message === "locked" ? "Çok fazla yanlış deneme. 1 saat sonra tekrar dene." : "PIN yanlış. Tekrar dene.");
  }

  // kullanıcı mesajı: metin veya ses
  let userText = text;
  let heard = "";
  const audio = msg.voice ?? msg.audio;
  await tg("sendChatAction", { chat_id: chat, action: "typing" });
  if (audio) {
    if ((audio.duration ?? 0) > 120) return say(chat, "Sesli mesaj en fazla 2 dakika olabilir.");
    const f = await tg("getFile", { file_id: audio.file_id });
    const buf = await (await fetch(`https://api.telegram.org/file/bot${TG}/${f.result.file_path}`)).arrayBuffer();
    heard = await transcribe(buf);
    if (!heard) return say(chat, "Sesi anlayamadım, tekrar söyler misin?");
    userText = heard;
  }
  if (!userText) return say(chat, "Yazılı veya sesli mesaj gönder lütfen.");

  const hist = (await rpc("tg_log", { p_chat: chat, p_role: null, p_body: null })) as { role: string; body: string }[];
  while (hist.length && hist[0].role !== "user") hist.shift();
  const messages: any[] = [{ role: "system", content: system(me.name, me.timezone || "Europe/Istanbul") }];
  for (const h of hist) messages.push({ role: h.role === "model" ? "assistant" : "user", content: h.body });
  messages.push({ role: "user", content: userText });

  let answer = "";
  for (let i = 0; i < 4; i++) {
    const m = await askLLM(messages);
    const calls = m.tool_calls ?? [];
    if (!calls.length) { answer = String(m.content ?? "").trim(); break; }
    messages.push({ role: "assistant", content: m.content ?? "", tool_calls: calls });
    for (const c of calls) {
      let args: Record<string, unknown> = {};
      try { args = JSON.parse(c.function?.arguments || "{}"); } catch { /* boş */ }
      const res = await rpc("tg_cmd", { p_chat: chat, p_args: args });
      messages.push({ role: "tool", tool_call_id: c.id, content: JSON.stringify(res ?? {}) });
    }
  }
  if (!answer) answer = "Bir sorun oldu, tekrar dener misin?";
  await rpc("tg_log", { p_chat: chat, p_role: "user", p_body: userText });
  await rpc("tg_log", { p_chat: chat, p_role: "model", p_body: answer });
  return say(chat, heard ? `🎤 “${heard}”\n${answer}` : answer);
}

async function cronReport() {
  const list = (await rpc("report_due", {})) as { chat: number; text: string }[];
  for (const r of list ?? []) await say(r.chat, r.text).catch(() => {});
  return new Response(`sent ${list?.length ?? 0}`);
}

Deno.serve(async (req) => {
  if (req.method === "POST" && TG_SECRET && req.headers.get("x-cron-secret") === TG_SECRET) {
    try { return await cronReport(); } catch (e) { console.error(e); return new Response("error", { status: 500 }); }
  }
  if (req.method !== "POST" || req.headers.get("x-telegram-bot-api-secret-token") !== TG_SECRET || !TG_SECRET) {
    return new Response("forbidden", { status: 403 });
  }
  let upd: any = null;
  try { upd = await req.json(); } catch { return new Response("ok"); }
  const msg = upd?.message;
  if (msg?.chat?.type === "private") {
    try { await handle(msg); } catch (e) {
      console.error(e);
      const t = e instanceof Limit ? "Yapay zekâ kredisi bitti veya limit doldu. Şimdilik paneli kullan, salon sahibine haber ver." : "Şu an bir hata oldu. Biraz sonra tekrar dene.";
      await say(msg.chat.id, t).catch(() => {});
    }
  }
  return new Response("ok");
});
```

