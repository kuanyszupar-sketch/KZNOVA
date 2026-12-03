-- NovaRescue: подземная доставка (заведения, аптеки, медучреждения, посылки).
-- Запускать ПОСЛЕ 0001_init.sql.
-- Можно запускать повторно.
--
-- Два маршрута:
--   intracity : партнёр (пиццерия, аптека, клиника) -> робот сразу -> клиент (ЖК/постамат)
--   intercity : другой город -> грузовик -> хаб -> сортировка -> робот -> постамат ЖК

-- ---------------------------------------------------------------------------
-- Справочники
-- ---------------------------------------------------------------------------
create table if not exists public.partners (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  type       text not null check (type in ('restaurant','shop','pharmacy','clinic','other')),
  city       text not null,
  address    text not null,
  is_active  boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.partner_items (
  id           uuid primary key default gen_random_uuid(),
  partner_id   uuid not null references public.partners(id) on delete cascade,
  title        text not null,
  price        numeric(10,2) not null check (price >= 0),
  is_available boolean not null default true
);
create index if not exists partner_items_partner_idx on public.partner_items(partner_id);

create table if not exists public.hubs (
  id      uuid primary key default gen_random_uuid(),
  name    text not null,
  city    text not null,
  address text
);

create table if not exists public.residential_complexes (
  id   uuid primary key default gen_random_uuid(),
  name text not null,
  city text not null
);

create table if not exists public.postamats (
  id        uuid primary key default gen_random_uuid(),
  complex_id uuid not null references public.residential_complexes(id) on delete cascade,
  name      text not null,
  is_active boolean not null default true
);
create index if not exists postamats_complex_idx on public.postamats(complex_id);

create table if not exists public.robots (
  id     uuid primary key default gen_random_uuid(),
  name   text not null unique,
  status text not null default 'idle' check (status in ('idle','busy','offline'))
);

-- ---------------------------------------------------------------------------
-- Доставки
-- ---------------------------------------------------------------------------
create table if not exists public.deliveries (
  id                 uuid primary key default gen_random_uuid(),
  tracking_number    text not null unique,
  guest_id           uuid not null default auth.uid(),
  kind               text not null check (kind in ('intracity','intercity')),
  priority           int  not null default 0,            -- 1 = аптека/медицина, робот берёт первыми
  partner_id         uuid references public.partners(id),
  origin_city        text,
  parcel_description text,
  weight_kg          numeric(8,2),
  dest_complex_id    uuid not null references public.residential_complexes(id),
  dest_postamat_id   uuid references public.postamats(id),
  phone              text not null,
  note               text,
  items_total        numeric(12,2) not null default 0,
  pickup_code        text not null,                      -- код для открытия ячейки постамата
  status             text not null default 'Created'
    check (status in ('Created','TruckToHub','AtHub','WaitingRobot','Underground',
                      'InPostamat','Delivered','Cancelled','Failed')),
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  constraint kind_requirements check (
    (kind = 'intracity' and partner_id is not null) or
    (kind = 'intercity' and origin_city is not null))
);
create index if not exists deliveries_guest_idx on public.deliveries(guest_id);

drop trigger if exists deliveries_set_updated_at on public.deliveries;
create trigger deliveries_set_updated_at
  before update on public.deliveries
  for each row execute function public.set_updated_at();

create table if not exists public.delivery_items (
  id              uuid primary key default gen_random_uuid(),
  delivery_id     uuid not null references public.deliveries(id) on delete cascade,
  partner_item_id uuid references public.partner_items(id),
  title           text not null,
  price           numeric(10,2) not null,
  quantity        int not null check (quantity between 1 and 99)
);
create index if not exists delivery_items_delivery_idx on public.delivery_items(delivery_id);

-- Лента отслеживания для клиента (как у курьерских служб).
create table if not exists public.delivery_events (
  id          uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  status      text not null,
  note        text,
  created_at  timestamptz not null default now()
);
create index if not exists delivery_events_delivery_idx on public.delivery_events(delivery_id, created_at);

-- Очередь задач для подземных роботов (клиенты её не видят).
create table if not exists public.robot_tasks (
  id          uuid primary key default gen_random_uuid(),
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  leg         text not null check (leg in ('partner_to_client','hub_to_postamat')),
  robot_id    uuid references public.robots(id),
  status      text not null default 'Queued'
    check (status in ('Queued','Assigned','Done','Failed','Cancelled')),
  priority    int not null default 0,
  route       jsonb not null,    -- {"from": "...", "to_complex": "...", "to_postamat": "..."}
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (delivery_id, leg)
);
create index if not exists robot_tasks_queue_idx on public.robot_tasks(status, priority desc, created_at);

drop trigger if exists robot_tasks_set_updated_at on public.robot_tasks;
create trigger robot_tasks_set_updated_at
  before update on public.robot_tasks
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- Внутренний помощник: сменить статус и записать событие в ленту.
-- ---------------------------------------------------------------------------
create or replace function public.set_delivery_status(p_id uuid, p_status text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.deliveries set status = p_status where id = p_id;
  insert into public.delivery_events (delivery_id, status, note) values (p_id, p_status, p_note);
end;
$$;
revoke execute on function public.set_delivery_status(uuid, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Создание доставки (вызывает клиент из браузера)
--   p_kind              'intracity' | 'intercity'
--   p_partner_id        обязателен для intracity
--   p_items             intracity: [{ "partner_item_id": "...", "quantity": 2 }]
--   p_parcel            intercity: { "origin_city": "...", "description": "...", "weight_kg": 3 }
--   p_dest_complex_id   ЖК получателя (обязательно)
--   p_dest_postamat_id  постамат в ЖК (необязательно)
-- Цены берутся из partner_items на сервере.
-- ---------------------------------------------------------------------------
create or replace function public.create_delivery(
  p_kind             text,
  p_partner_id       uuid,
  p_items            jsonb,
  p_parcel           jsonb,
  p_dest_complex_id  uuid,
  p_dest_postamat_id uuid,
  p_phone            text,
  p_note             text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_guest    uuid := auth.uid();
  v_partner  public.partners;
  v_complex  public.residential_complexes;
  v_post     public.postamats;
  v_deliv    public.deliveries;
  v_item     jsonb;
  v_pi       public.partner_items;
  v_qty      int;
  v_total    numeric(12,2) := 0;
  v_priority int := 0;
  v_city     text := nullif(trim(p_parcel->>'origin_city'), '');
  v_desc     text := nullif(trim(p_parcel->>'description'), '');
begin
  if v_guest is null then
    raise exception 'Sign-in is required.' using errcode = 'NOSES';
  end if;
  if p_kind is null or p_kind not in ('intracity','intercity') then
    raise exception 'Unknown delivery type.' using errcode = 'KINDX';
  end if;
  if nullif(trim(p_phone), '') is null then
    raise exception 'Phone number is required.' using errcode = 'PHNRQ';
  end if;

  select * into v_complex from public.residential_complexes where id = p_dest_complex_id;
  if not found then
    raise exception 'Choose a residential complex.' using errcode = 'CMPLX';
  end if;

  if p_dest_postamat_id is not null then
    select * into v_post from public.postamats
     where id = p_dest_postamat_id and complex_id = p_dest_complex_id and is_active;
    if not found then
      raise exception 'This parcel locker is not available.' using errcode = 'PSTMT';
    end if;
  end if;

  if p_kind = 'intracity' then
    select * into v_partner from public.partners where id = p_partner_id and is_active;
    if not found then
      raise exception 'This partner is not available right now.' using errcode = 'PRTNX';
    end if;
    if p_items is null or jsonb_typeof(p_items) <> 'array'
       or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then
      raise exception 'Your cart is empty.' using errcode = 'EMPT1';
    end if;
    if v_partner.type in ('pharmacy','clinic') then v_priority := 1; end if;
  else
    if v_city is null then
      raise exception 'Origin city is required.' using errcode = 'ORGRQ';
    end if;
    if v_desc is null then
      raise exception 'Describe the parcel.' using errcode = 'DESRQ';
    end if;
  end if;

  insert into public.deliveries
    (tracking_number, guest_id, kind, priority, partner_id, origin_city,
     parcel_description, weight_kg, dest_complex_id, dest_postamat_id,
     phone, note, pickup_code)
  values
    ('NR-' || to_char(now(), 'YYMMDD') || '-' ||
       upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6)),
     v_guest, p_kind, v_priority,
     case when p_kind = 'intracity' then p_partner_id end,
     case when p_kind = 'intercity' then v_city end,
     case when p_kind = 'intercity' then v_desc end,
     case when p_kind = 'intercity' then nullif(p_parcel->>'weight_kg','')::numeric end,
     p_dest_complex_id, p_dest_postamat_id, trim(p_phone), p_note,
     lpad((('x' || encode(gen_random_bytes(3), 'hex'))::bit(24)::int % 1000000)::text, 6, '0'))
  returning * into v_deliv;

  if p_kind = 'intracity' then
    for v_item in select value from jsonb_array_elements(p_items)
    loop
      if v_item->>'quantity' is null or v_item->>'quantity' !~ '^\d+$' then
        raise exception 'Item quantity must be a whole number between 1 and 99.'
          using errcode = 'QTYIN';
      end if;
      v_qty := (v_item->>'quantity')::int;
      if v_qty < 1 or v_qty > 99 then
        raise exception 'Item quantity must be a whole number between 1 and 99.'
          using errcode = 'QTYIN';
      end if;

      select * into v_pi from public.partner_items
       where id = (v_item->>'partner_item_id')::uuid
         and partner_id = p_partner_id and is_available;
      if not found then
        raise exception 'One of the items is no longer available.' using errcode = 'ITMUN';
      end if;

      insert into public.delivery_items (delivery_id, partner_item_id, title, price, quantity)
      values (v_deliv.id, v_pi.id, v_pi.title, v_pi.price, v_qty);
      v_total := v_total + v_pi.price * v_qty;
    end loop;

    update public.deliveries set items_total = v_total where id = v_deliv.id;

    -- Без хаба: робот едет напрямую от партнёра к клиенту.
    insert into public.robot_tasks (delivery_id, leg, priority, route)
    values (v_deliv.id, 'partner_to_client', v_priority,
            jsonb_build_object('from', v_partner.name || ', ' || v_partner.address,
                               'to_complex', v_complex.name,
                               'to_postamat', v_post.name));
    perform public.set_delivery_status(v_deliv.id, 'WaitingRobot', 'Заказ передан роботу');
  else
    perform public.set_delivery_status(v_deliv.id, 'Created', 'Ожидает отправки из ' || v_city);
  end if;

  return jsonb_build_object(
    'id',              v_deliv.id,
    'tracking_number', v_deliv.tracking_number,
    'kind',            v_deliv.kind,
    'status',          (select status from public.deliveries where id = v_deliv.id),
    'items_total',     v_total,
    'pickup_code',     v_deliv.pickup_code,
    'priority',        v_priority
  );
end;
$$;

-- Отмена клиентом, пока робот ещё не забрал посылку.
create or replace function public.cancel_delivery(p_delivery_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v_status text;
begin
  if auth.uid() is null then
    raise exception 'Sign-in is required.' using errcode = 'NOSES';
  end if;

  select status into v_status from public.deliveries
   where id = p_delivery_id and guest_id = auth.uid()
     and status in ('Created','WaitingRobot')
   for update;
  if not found then
    raise exception 'This delivery can no longer be cancelled.' using errcode = 'ORDCN';
  end if;

  update public.robot_tasks set status = 'Cancelled'
   where delivery_id = p_delivery_id and status = 'Queued';
  perform public.set_delivery_status(p_delivery_id, 'Cancelled', 'Отменено клиентом');
end;
$$;

-- ---------------------------------------------------------------------------
-- Только для сервера (service_role): хаб, роботы, постамат
-- ---------------------------------------------------------------------------
create or replace function public.truck_depart(p_delivery_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.set_delivery_status(p_delivery_id, 'TruckToHub', 'Грузовик едет в хаб');
end;
$$;

create or replace function public.hub_receive(p_delivery_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.set_delivery_status(p_delivery_id, 'AtHub', 'Принято на хабе, идёт сортировка');
end;
$$;

-- После сортировки: ставим задачу роботу хаб -> постамат ЖК.
create or replace function public.hub_dispatch(p_delivery_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v_d public.deliveries;
begin
  select * into v_d from public.deliveries where id = p_delivery_id and status = 'AtHub';
  if not found then
    raise exception 'Delivery is not at the hub.' using errcode = 'HUBST';
  end if;

  insert into public.robot_tasks (delivery_id, leg, priority, route)
  select v_d.id, 'hub_to_postamat', v_d.priority,
         jsonb_build_object('from', 'hub',
                            'to_complex', c.name,
                            'to_postamat', p.name)
    from public.residential_complexes c
    left join public.postamats p on p.id = v_d.dest_postamat_id
   where c.id = v_d.dest_complex_id;

  perform public.set_delivery_status(p_delivery_id, 'WaitingRobot', 'Отправлено роботом в ЖК');
end;
$$;

-- Робот берёт следующую задачу: сначала приоритетные (медицина), потом старые.
-- skip locked: два робота никогда не возьмут одну и ту же.
create or replace function public.robot_claim_task(p_robot_id uuid)
returns public.robot_tasks
language plpgsql
security definer
set search_path = public
as $$
declare v_task public.robot_tasks;
begin
  select * into v_task from public.robot_tasks
   where status = 'Queued'
   order by priority desc, created_at
   limit 1
   for update skip locked;
  if not found then return null; end if;

  update public.robot_tasks set status = 'Assigned', robot_id = p_robot_id
   where id = v_task.id returning * into v_task;
  update public.robots set status = 'busy' where id = p_robot_id;
  perform public.set_delivery_status(v_task.delivery_id, 'Underground', 'Робот в пути под землёй');
  return v_task;
end;
$$;

create or replace function public.robot_finish_task(p_task_id uuid, p_ok boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_task public.robot_tasks;
  v_d    public.deliveries;
begin
  update public.robot_tasks set status = case when p_ok then 'Done' else 'Failed' end
   where id = p_task_id returning * into v_task;
  update public.robots set status = 'idle' where id = v_task.robot_id;

  select * into v_d from public.deliveries where id = v_task.delivery_id;
  if not p_ok then
    perform public.set_delivery_status(v_d.id, 'Failed', 'Не удалось доставить, служба поддержки свяжется с вами');
  elsif v_d.dest_postamat_id is not null then
    perform public.set_delivery_status(v_d.id, 'InPostamat', 'Посылка в постамате, используйте код получения');
  else
    perform public.set_delivery_status(v_d.id, 'Delivered', 'Доставлено');
  end if;
end;
$$;

-- Постамат проверяет код клиента и открывает ячейку.
create or replace function public.confirm_pickup(p_delivery_id uuid, p_code text)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  perform 1 from public.deliveries
   where id = p_delivery_id and status = 'InPostamat' and pickup_code = p_code;
  if not found then return false; end if;
  perform public.set_delivery_status(p_delivery_id, 'Delivered', 'Получено клиентом');
  return true;
end;
$$;

revoke execute on function
  public.truck_depart(uuid), public.hub_receive(uuid), public.hub_dispatch(uuid),
  public.robot_claim_task(uuid), public.robot_finish_task(uuid, boolean),
  public.confirm_pickup(uuid, text)
  from public, anon, authenticated;
grant execute on function
  public.truck_depart(uuid), public.hub_receive(uuid), public.hub_dispatch(uuid),
  public.robot_claim_task(uuid), public.robot_finish_task(uuid, boolean),
  public.confirm_pickup(uuid, text)
  to service_role;

grant execute on function
  public.create_delivery(text, uuid, jsonb, jsonb, uuid, uuid, text, text),
  public.cancel_delivery(uuid)
  to anon, authenticated;

-- ---------------------------------------------------------------------------
-- RLS: справочники публичны, доставки видит только владелец, роботов не видит никто
-- ---------------------------------------------------------------------------
alter table public.partners              enable row level security;
alter table public.partner_items         enable row level security;
alter table public.hubs                  enable row level security;
alter table public.residential_complexes enable row level security;
alter table public.postamats             enable row level security;
alter table public.robots                enable row level security;
alter table public.deliveries            enable row level security;
alter table public.delivery_items        enable row level security;
alter table public.delivery_events       enable row level security;
alter table public.robot_tasks           enable row level security;

drop policy if exists "partners readable" on public.partners;
create policy "partners readable" on public.partners for select using (is_active);

drop policy if exists "partner items readable" on public.partner_items;
create policy "partner items readable" on public.partner_items for select using (is_available);

drop policy if exists "complexes readable" on public.residential_complexes;
create policy "complexes readable" on public.residential_complexes for select using (true);

drop policy if exists "postamats readable" on public.postamats;
create policy "postamats readable" on public.postamats for select using (is_active);

drop policy if exists "hubs readable" on public.hubs;
create policy "hubs readable" on public.hubs for select using (true);

drop policy if exists "guests read own deliveries" on public.deliveries;
create policy "guests read own deliveries" on public.deliveries
  for select using (guest_id = auth.uid());

drop policy if exists "guests read own delivery items" on public.delivery_items;
create policy "guests read own delivery items" on public.delivery_items
  for select using (exists (select 1 from public.deliveries d
                             where d.id = delivery_items.delivery_id and d.guest_id = auth.uid()));

drop policy if exists "guests read own delivery events" on public.delivery_events;
create policy "guests read own delivery events" on public.delivery_events
  for select using (exists (select 1 from public.deliveries d
                             where d.id = delivery_events.delivery_id and d.guest_id = auth.uid()));

revoke insert, update, delete on
  public.partners, public.partner_items, public.hubs, public.residential_complexes,
  public.postamats, public.robots, public.deliveries, public.delivery_items,
  public.delivery_events, public.robot_tasks
  from anon, authenticated;
revoke select on public.robots, public.robot_tasks from anon, authenticated;

-- ---------------------------------------------------------------------------
-- Демо-данные
-- ---------------------------------------------------------------------------
insert into public.hubs (name, city, address)
select 'NovaRescue Hub', 'Астана', 'Окраина города, промзона'
 where not exists (select 1 from public.hubs);

insert into public.robots (name) values ('Nova-1') on conflict (name) do nothing;

insert into public.residential_complexes (name, city)
select 'ЖК Алатау', 'Астана'
 where not exists (select 1 from public.residential_complexes where name = 'ЖК Алатау');

insert into public.postamats (complex_id, name)
select c.id, 'Постамат 1, подъезд А'
  from public.residential_complexes c
 where c.name = 'ЖК Алатау'
   and not exists (select 1 from public.postamats);

insert into public.partners (name, type, city, address)
select v.name, v.type, 'Астана', v.addr
  from (values
    ('Нова Пицца',        'restaurant', 'ул. Кабанбай батыра 10'),
    ('Аптека 24',         'pharmacy',   'пр. Туран 5'),
    ('Поликлиника №5',    'clinic',     'ул. Сарайшык 12')
  ) as v(name, type, addr)
 where not exists (select 1 from public.partners p where p.name = v.name);

insert into public.partner_items (partner_id, title, price)
select p.id, v.title, v.price
  from (values
    ('Нова Пицца',     'Пицца Маргарита', 3500),
    ('Нова Пицца',     'Пицца Пепперони', 4200),
    ('Аптека 24',      'Парацетамол',      600),
    ('Аптека 24',      'Витамин C',        1800),
    ('Поликлиника №5', 'Результаты анализов (доставка)', 0)
  ) as v(partner, title, price)
  join public.partners p on p.name = v.partner
 where not exists (select 1 from public.partner_items i
                    where i.partner_id = p.id and i.title = v.title);
