-- ═══════════════════════════════════════════════════════════════
-- NEXORA · UN SOLO SQL PARA TODO (App1, App2, App3 y Admin)
-- Copia TODO este archivo, pégalo en Supabase > SQL Editor > Run.
-- Se puede ejecutar varias veces sin problema. Cuando agreguemos
-- más cosas, este mismo archivo se actualiza y lo vuelves a pegar.
-- ═══════════════════════════════════════════════════════════════

-- ── Configuración (la maneja el admin) ──
create table if not exists settings(key text primary key, value jsonb not null);
insert into settings values
 ('markup_default','2'),('markup_min_price','5'),('delivery_mode','"per_km"'),
 ('delivery_min','15'),('delivery_per_km','20'),('platform_pct','20'),
 ('card_enabled','false'),('support_phone','""'),('auto_approve_stores','true')
on conflict do nothing;

-- ── Tablas ──
create sequence if not exists public_id_seq start 1001;
create table if not exists profiles(
 id uuid primary key references auth.users on delete cascade,
 public_id int unique default nextval('public_id_seq'),
 phone text unique not null, full_name text not null,
 role text not null default 'client' check(role in('client','seller','driver','admin')),
 community text, home_lat float8, home_lng float8, created_at timestamptz default now());
-- Repartidor EMPLEADO: gana sueldo diario y TODO lo que cobra le pertenece al patrón (admin)
-- Registro con correo + teléfono: el correo real se guarda también en el perfil
alter table profiles add column if not exists email text;
create unique index if not exists profiles_email_uq on profiles(lower(email));
alter table profiles add column if not exists employed bool default false, add column if not exists daily_wage numeric default 0, add column if not exists employed_since timestamptz;

create table if not exists stores(
 id uuid primary key default gen_random_uuid(), owner_id uuid references profiles(id),
 name text not null, community text not null, description text, image_url text,
 lat float8, lng float8, accepts_cash bool default true, accepts_card bool default false,
 active bool default true, approved bool default false, created_at timestamptz default now());
alter table stores add column if not exists approved bool default false;
create unique index if not exists stores_owner_uq on stores(owner_id);

create table if not exists products(
 id uuid primary key default gen_random_uuid(), store_id uuid references stores(id) on delete cascade,
 name text not null, price numeric not null check(price>=0), unit text default 'pieza',
 image_url text, markup numeric, available bool default true);

create table if not exists banners(
 id uuid primary key default gen_random_uuid(), title text, body text, image_url text,
 community text, active bool default true);

create table if not exists orders(
 id uuid primary key default gen_random_uuid(), public_no bigint generated always as identity,
 client_id uuid references profiles(id), driver_id uuid references profiles(id),
 status text default 'new', payment text default 'cash', delivery_fee numeric default 0,
 items_total numeric default 0, lat float8, lng float8, note text, created_at timestamptz default now());

create table if not exists order_items(
 id uuid primary key default gen_random_uuid(), order_id uuid references orders(id) on delete cascade,
 product_id uuid, store_id uuid, name text, qty numeric, unit_price numeric, customer_price numeric);

create table if not exists messages(
 id uuid primary key default gen_random_uuid(), order_id uuid references orders(id) on delete cascade,
 sender_id uuid references profiles(id), body text not null check(length(body) between 1 and 500),
 created_at timestamptz default now());

create table if not exists store_payouts(
 order_id uuid references orders(id) on delete cascade, store_id uuid references stores(id) on delete cascade,
 amount numeric, method text check(method in('cash','card')), status text default 'pending' check(status in('pending','paid')),
 paid_at timestamptz, primary key(order_id,store_id));

-- ── Ampliaciones para Nexora Driver ──
alter table profiles add column if not exists driver_status text check(driver_status in('pending','approved','rejected','suspended')),
 add column if not exists ine_path text, add column if not exists face_path text, add column if not exists vehicle text,
 add column if not exists online bool default false, add column if not exists last_lat float8, add column if not exists last_lng float8,
 add column if not exists last_seen timestamptz;
alter table orders add column if not exists dest_community text, add column if not exists km numeric, add column if not exists stores_n int default 1,
 add column if not exists markup_total numeric default 0, add column if not exists cash_advance numeric default 0, add column if not exists card_total numeric default 0,
 add column if not exists platform_cut numeric, add column if not exists driver_earn numeric, add column if not exists driver_due numeric,
 add column if not exists accepted_at timestamptz, add column if not exists delivered_at timestamptz;
alter table order_items add column if not exists unit text;
alter table store_payouts add column if not exists picked bool default false, add column if not exists picked_at timestamptz;
create table if not exists settlements(
 id uuid primary key default gen_random_uuid(), driver_id uuid references profiles(id) on delete cascade,
 amount numeric not null check(amount>0), method text, reference text, proof_path text,
 status text default 'pending' check(status in('pending','confirmed','rejected')),
 created_at timestamptz default now(), confirmed_at timestamptz);

-- ── Funciones ──
create or replace function is_admin() returns bool language sql stable security definer set search_path=public as $$
 select exists(select 1 from profiles where id=auth.uid() and role='admin') $$;

-- security definer: el cliente no puede leer 'settings' (solo admin), sin esto el precio salía NULL ($0)
create or replace function customer_price(p numeric, m numeric) returns numeric language sql stable security definer set search_path=public as $$
 select case when p < coalesce((select (value #>> '{}')::numeric from settings where key='markup_min_price'),5) then p
 else p + coalesce(m,(select (value #>> '{}')::numeric from settings where key='markup_default'),2) end $$;

create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
declare v_role text := case when new.raw_user_meta_data->>'role' in('seller','driver') then new.raw_user_meta_data->>'role' else 'client' end;
begin
 insert into profiles(id,phone,email,full_name,role,driver_status)
 values(new.id,new.raw_user_meta_data->>'phone',lower(new.email),new.raw_user_meta_data->>'full_name',v_role,
  case when v_role<>'driver' then null
   when false then 'approved'
   else 'pending' end);
 return new; end $$;
update profiles p set email=lower(u.email) from auth.users u where u.id=p.id and p.email is null;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

create or replace function stores_guard() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or is_admin() then return new; end if;
 if tg_op='INSERT' then
  new.owner_id := auth.uid();
  new.approved := coalesce((select (value)::text='true' from settings where key='auto_approve_stores'),false);
 else new.approved := old.approved; new.owner_id := old.owner_id; end if;
 return new; end $$;
drop trigger if exists trg_stores_guard on stores;
create trigger trg_stores_guard before insert or update on stores for each row execute function stores_guard();

create or replace function products_guard() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or is_admin() then return new; end if;
 if tg_op='INSERT' then new.markup := null; else new.markup := old.markup; end if;
 return new; end $$;
drop trigger if exists trg_products_guard on products;
create trigger trg_products_guard before insert or update on products for each row execute function products_guard();

create or replace function place_order(p_items jsonb, p_km numeric, p_lat float8, p_lng float8, p_note text)
returns bigint language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_no bigint; v_km numeric; r record;
begin
 if auth.uid() is null then raise exception 'login requerido'; end if;
 insert into orders(client_id,lat,lng,note,dest_community)
  values(auth.uid(),p_lat,p_lng,p_note,(select community from profiles where id=auth.uid())) returning id, public_no into v_id, v_no;
 for r in select (e->>'id')::uuid pid, (e->>'qty')::numeric qty from jsonb_array_elements(p_items) e loop
  if r.qty > 0 then
   insert into order_items(order_id,product_id,store_id,name,unit,qty,unit_price,customer_price)
   select v_id,p.id,p.store_id,p.name,p.unit,r.qty,p.price,customer_price(p.price,p.markup) from products p where p.id=r.pid and p.available;
  end if;
 end loop;
 if not exists(select 1 from order_items where order_id=v_id) then raise exception 'carrito vacío'; end if;
 insert into store_payouts(order_id,store_id,amount,method)
  select v_id,i.store_id,sum(i.qty*i.unit_price),
   case when s.accepts_cash then 'cash' when s.accepts_card and coalesce((select (value)::text='true' from settings where key='card_enabled'),false) then 'card' else 'cash' end
  from order_items i join stores s on s.id=i.store_id where i.order_id=v_id group by i.store_id,s.accepts_cash,s.accepts_card;
 -- la distancia mínima es la línea recta: nadie puede mandar 0 km para pagar menos envío
 select max(hav_km(p_lat,p_lng,s.lat,s.lng)) into v_km from stores s where s.id in(select store_id from order_items where order_id=v_id);
 v_km := greatest(coalesce(p_km,0), coalesce(v_km,0));
 update orders set km=v_km, delivery_fee=calc_fee(v_km), stores_n=(select count(*) from store_payouts where order_id=v_id),
  items_total=(select coalesce(sum(qty*customer_price),0) from order_items where order_id=v_id),
  markup_total=(select coalesce(sum(qty*(customer_price-unit_price)),0) from order_items where order_id=v_id) where id=v_id;
 return v_no; end $$;

-- ── Vistas ──
create or replace view communities as select distinct community as name from stores where active and approved;

create or replace view products_public as
 select id, store_id, name, unit, image_url, customer_price(price,markup) as price
 from products where available and store_id in (select id from stores where active and approved);

create or replace view public_settings as
 select key, value from settings where key in ('delivery_min','delivery_per_km','delivery_mode','delivery_tiers','ref_point','card_enabled','support_phone','pay_methods','debt_limit');

create or replace view my_orders as
 select o.id, o.public_no as no, o.status, o.delivery_fee, o.items_total, o.created_at,
  (select d.public_id from profiles d where d.id=o.driver_id) as driver_pid
 from orders o where o.client_id=auth.uid();

create or replace view seller_orders as
select o.id, o.public_no as no, o.status, o.created_at, c.full_name as client_name, c.public_id as client_pid,
 (select d.public_id from profiles d where d.id=o.driver_id) as driver_pid, s.id as store_id,
 (select jsonb_agg(jsonb_build_object('name',i.name,'qty',i.qty,'price',i.unit_price)) from order_items i where i.order_id=o.id and i.store_id=s.id) as items,
 (select sum(i.qty*i.unit_price) from order_items i where i.order_id=o.id and i.store_id=s.id) as amount,
 coalesce(sp.status,'pending') as pay_status, sp.method as pay_method
from orders o join profiles c on c.id=o.client_id
join stores s on s.owner_id=auth.uid()
left join store_payouts sp on sp.order_id=o.id and sp.store_id=s.id
where exists(select 1 from order_items i where i.order_id=o.id and i.store_id=s.id);

-- ── Seguridad (RLS) ──
alter table settings enable row level security; alter table profiles enable row level security;
alter table stores enable row level security; alter table products enable row level security;
alter table banners enable row level security; alter table orders enable row level security;
alter table order_items enable row level security; alter table messages enable row level security;
alter table store_payouts enable row level security;

drop policy if exists p_prof_self on profiles; drop policy if exists p_prof_upd on profiles;
drop policy if exists p_store_read on stores; drop policy if exists p_store_own on stores;
drop policy if exists p_prod_own on products; drop policy if exists p_ban_read on banners;
drop policy if exists p_ban_admin on banners; drop policy if exists p_set_admin on settings;
drop policy if exists p_ord_client on orders; drop policy if exists p_oi_read on order_items;
drop policy if exists p_msg_read on messages; drop policy if exists p_msg_ins on messages;
drop policy if exists p_sp_admin on store_payouts;

create policy p_prof_self on profiles for select using (id=auth.uid() or is_admin());
create policy p_prof_upd on profiles for update using (id=auth.uid()) with check (id=auth.uid());
create policy p_store_read on stores for select using ((active and approved) or owner_id=auth.uid() or is_admin());
create policy p_store_own on stores for all using (owner_id=auth.uid() or is_admin()) with check (owner_id=auth.uid() or is_admin());
create policy p_prod_own on products for all using (store_id in (select id from stores where owner_id=auth.uid()) or is_admin())
 with check (store_id in (select id from stores where owner_id=auth.uid()) or is_admin());
create policy p_ban_read on banners for select using (active or is_admin());
create policy p_ban_admin on banners for all using (is_admin()) with check (is_admin());
create policy p_set_admin on settings for all using (is_admin()) with check (is_admin());
create policy p_ord_client on orders for select using (client_id=auth.uid() or driver_id=auth.uid() or is_admin());
create policy p_oi_read on order_items for select using (order_id in (select id from orders) or is_admin());
create policy p_msg_read on messages for select using (
 order_id in (select id from orders where client_id=auth.uid() or driver_id=auth.uid()) or is_admin());
create policy p_msg_ins on messages for insert with check (sender_id=auth.uid() and order_id in
 (select id from orders where (client_id=auth.uid() or driver_id=auth.uid()) and driver_id is not null and status in('accepted','picked')));
create policy p_sp_admin on store_payouts for all using (is_admin()) with check (is_admin());

-- El usuario solo puede cambiar su ubicación; nunca su ID, rol ni teléfono
revoke update on profiles from authenticated, anon;
grant update(home_lat, home_lng, community, ine_path, face_path, vehicle, online, last_lat, last_lng, last_seen) on profiles to authenticated;

grant select on communities, products_public, public_settings to anon, authenticated;
grant select on my_orders, seller_orders to authenticated;

-- ── Fotos (bucket público "media"; cada quien sube solo a su carpeta) ──
insert into storage.buckets(id,name,public) values('media','media',true) on conflict do nothing;
drop policy if exists "media_read" on storage.objects; drop policy if exists "media_up" on storage.objects; drop policy if exists "media_del" on storage.objects;
create policy "media_read" on storage.objects for select using (bucket_id='media');
create policy "media_up" on storage.objects for insert to authenticated with check (bucket_id='media' and (storage.foldername(name))[1]=auth.uid()::text);
create policy "media_del" on storage.objects for delete to authenticated using (bucket_id='media' and (storage.foldername(name))[1]=auth.uid()::text);

-- ── Tiempo real ──
do $$ begin alter publication supabase_realtime add table orders; exception when others then null; end $$;
do $$ begin alter publication supabase_realtime add table messages; exception when others then null; end $$;

-- ═══════════════ NEXORA DRIVER ═══════════════
insert into settings values
 ('delivery_tiers','[{"upto":3,"per_km":20},{"upto":8,"per_km":15},{"upto":999,"per_km":10}]'),
 ('ref_point','{"lat":null,"lng":null,"km":null,"price":null}'),
 ('driver_radius_km','40'),('driver_max_active','2'),('debt_limit','1500'),('settle_cutoff_hour','5'),
 ('trust_pending','false'),('auto_approve_drivers','false'),('auto_confirm_settlements','false'),('pay_methods','[]')
on conflict do nothing;

create or replace function sett(k text) returns text language sql stable security definer set search_path=public as $$ select value #>> '{}' from settings where key=k $$;
create or replace function sett_n(k text) returns numeric language sql stable security definer set search_path=public as $$ select (value #>> '{}')::numeric from settings where key=k $$;
create or replace function hav_km(a_lat float8,a_lng float8,b_lat float8,b_lng float8) returns float8 language sql immutable as $$
 select 12742*asin(sqrt(power(sin(radians(b_lat-a_lat)/2),2)+cos(radians(a_lat))*cos(radians(b_lat))*power(sin(radians(b_lng-a_lng)/2),2))) $$;
create or replace function is_driver() returns bool language sql stable security definer set search_path=public as $$
 select exists(select 1 from profiles where id=auth.uid() and role='driver' and driver_status='approved') $$;

-- Envío: 3 modos que el admin elige (per_km · tiered · reference)
create or replace function calc_fee(p_km numeric) returns numeric language plpgsql stable security definer set search_path=public as $$
declare v_mode text:=sett('delivery_mode'); v_fee numeric:=0; v_lo numeric:=0; t jsonb; rp jsonb;
begin
 if v_mode='tiered' then
  for t in select e from jsonb_array_elements((select value from settings where key='delivery_tiers')) e order by (e->>'upto')::numeric loop
   exit when p_km<=v_lo;
   v_fee:=v_fee+(least(p_km,(t->>'upto')::numeric)-v_lo)*(t->>'per_km')::numeric; v_lo:=(t->>'upto')::numeric;
  end loop;
 elsif v_mode='reference' then
  rp:=(select value from settings where key='ref_point');
  if (rp->>'km') is not null and (rp->>'price') is not null and (rp->>'km')::numeric>0 then v_fee:=p_km*(rp->>'price')::numeric/(rp->>'km')::numeric;
  else v_fee:=p_km*sett_n('delivery_per_km'); end if;
 else v_fee:=p_km*sett_n('delivery_per_km'); end if;
 return greatest(sett_n('delivery_min'),round(v_fee)); end $$;
create or replace function quote_fee(p_km numeric) returns numeric language sql stable security definer set search_path=public as $$ select calc_fee(p_km) $$;

-- Caja del repartidor: lo que debe depositar y si está bloqueado
create or replace function driver_balance() returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_cut int:=sett_n('settle_cutoff_hour')::int; v_start timestamptz; v_due numeric; v_old numeric; v_conf numeric; v_pend numeric; v_eff numeric; v_owed numeric; v_over numeric; v_emp bool:=false; v_wage numeric:=0; v_since timestamptz; v_extra numeric:=0;
begin
 if auth.uid() is null then raise exception 'login requerido'; end if;
 v_start:=(date_trunc('day',(now() at time zone 'America/Mexico_City')-make_interval(hours=>v_cut))+make_interval(hours=>v_cut)) at time zone 'America/Mexico_City';
 select coalesce(sum(driver_due),0), coalesce(sum(driver_due) filter(where delivered_at<v_start),0) into v_due,v_old from orders where driver_id=auth.uid() and status='delivered';
 select coalesce(sum(amount) filter(where status='confirmed'),0), coalesce(sum(amount) filter(where status='pending'),0) into v_conf,v_pend from settlements where driver_id=auth.uid();
 v_eff:=v_conf+case when sett('trust_pending')='true' then v_pend else 0 end;
 select coalesce(employed,false),coalesce(daily_wage,0),employed_since into v_emp,v_wage,v_since from profiles where id=auth.uid();
 if v_emp then select coalesce(sum(driver_earn),0) into v_extra from orders where driver_id=auth.uid() and status='delivered' and delivered_at>=coalesce(v_since,'-infinity'::timestamptz); end if;
 v_owed:=greatest(0,v_due+v_extra-v_eff); v_over:=case when v_emp then 0 else greatest(0,v_old-v_eff) end;
 return jsonb_build_object('owed',v_owed,'overdue',v_over,'limit',sett_n('debt_limit'),'blocked',(not v_emp and (v_over>0 or v_owed>sett_n('debt_limit'))),'pending',v_pend,'employee',v_emp,'wage',v_wage,
  'earned_today',(select coalesce(sum(driver_earn),0) from orders where driver_id=auth.uid() and status='delivered' and delivered_at>=v_start),
  'deliveries_today',(select count(*) from orders where driver_id=auth.uid() and status='delivered' and delivered_at>=v_start)); end $$;

-- Solicitudes abiertas, las más cercanas primero
create or replace function driver_open_orders(p_lat float8,p_lng float8)
returns table(order_id uuid,no bigint,client_name text,from_comms text[],to_comm text,stores_n int,km numeric,earn numeric,dist_km float8,created_at timestamptz)
language sql stable security definer set search_path=public as $$
 select o.id,o.public_no,c.full_name,x.comms,o.dest_community,o.stores_n,o.km,o.delivery_fee-round(o.delivery_fee*sett_n('platform_pct')/100),x.dist,o.created_at
 from orders o join profiles c on c.id=o.client_id
 cross join lateral(select min(hav_km(p_lat,p_lng,s.lat,s.lng)) dist, array_agg(distinct s.community) comms
   from store_payouts sp join stores s on s.id=sp.store_id where sp.order_id=o.id) x
 where is_driver() and o.status='new' and o.driver_id is null and coalesce(x.dist,0)<=sett_n('driver_radius_km')
 order by x.dist nulls last,o.created_at $$;

-- Detalle completo (tiendas, productos, cobros). El teléfono del cliente solo se ve después de aceptar.
create or replace function driver_order_detail(p_id uuid) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare r jsonb;
begin
 if not is_driver() then raise exception 'no autorizado'; end if;
 select jsonb_build_object('id',o.id,'no',o.public_no,'status',o.status,'mine',o.driver_id=auth.uid(),'fee',o.delivery_fee,'km',o.km,'note',o.note,'to_comm',o.dest_community,
  'earn',o.delivery_fee-round(o.delivery_fee*sett_n('platform_pct')/100),'items_total',o.items_total,'collect',o.items_total+o.delivery_fee,
  'client',jsonb_build_object('name',c.full_name,'pid',c.public_id,'lat',o.lat,'lng',o.lng,'phone',case when o.driver_id=auth.uid() then c.phone end),
  'stores',(select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'image',s.image_url,'community',s.community,'lat',s.lat,'lng',s.lng,
     'method',sp.method,'amount',sp.amount,'picked',sp.picked,
     'items',(select jsonb_agg(jsonb_build_object('name',i.name,'qty',i.qty,'unit',i.unit)) from order_items i where i.order_id=o.id and i.store_id=s.id))
    ) from store_payouts sp join stores s on s.id=sp.store_id where sp.order_id=o.id))
 into r from orders o join profiles c on c.id=o.client_id
 where o.id=p_id and ((o.status='new' and o.driver_id is null) or o.driver_id=auth.uid());
 return r; end $$;

create or replace function accept_order(p_id uuid) returns text language plpgsql security definer set search_path=public as $$
begin
 if not is_driver() then return 'no_autorizado'; end if;
 if (driver_balance()->>'blocked')::bool then return 'bloqueado'; end if;
 if (select count(*) from orders where driver_id=auth.uid() and status in('accepted','picked'))>=sett_n('driver_max_active') then return 'limite'; end if;
 update orders set driver_id=auth.uid(),status='accepted',accepted_at=now() where id=p_id and status='new' and driver_id is null;
 if not found then return 'ya_tomado'; end if;
 return 'ok'; end $$;

create or replace function release_order(p_id uuid) returns bool language plpgsql security definer set search_path=public as $$
begin
 update orders set driver_id=null,status='new',accepted_at=null where id=p_id and driver_id=auth.uid() and status='accepted'
  and not exists(select 1 from store_payouts where order_id=p_id and picked);
 return found; end $$;

create or replace function mark_picked(p_id uuid,p_store uuid) returns bool language plpgsql security definer set search_path=public as $$
begin
 if not exists(select 1 from orders where id=p_id and driver_id=auth.uid() and status in('accepted','picked')) then return false; end if;
 update store_payouts set picked=true,picked_at=now(),status=case when method='cash' then 'paid' else status end,paid_at=case when method='cash' then now() else paid_at end
  where order_id=p_id and store_id=p_store;
 update orders set status='picked' where id=p_id and status='accepted' and not exists(select 1 from store_payouts where order_id=p_id and not picked);
 return true; end $$;

-- Al entregar: gana el repartidor = envío − % ; debe depositar = tiendas con tarjeta + extra de productos + %
create or replace function deliver_order(p_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare o orders%rowtype; v_card numeric; v_cash numeric; v_cut numeric;
begin
 select * into o from orders where id=p_id and driver_id=auth.uid() and status='picked' for update;
 if not found then return null; end if;
 select coalesce(sum(amount) filter(where method='card'),0),coalesce(sum(amount) filter(where method='cash'),0) into v_card,v_cash from store_payouts where order_id=p_id;
 v_cut:=round(o.delivery_fee*sett_n('platform_pct')/100);
 update orders set status='delivered',delivered_at=now(),card_total=v_card,cash_advance=v_cash,platform_cut=v_cut,
  driver_earn=o.delivery_fee-v_cut,driver_due=v_card+coalesce(o.markup_total,0)+v_cut where id=p_id;
 return jsonb_build_object('earn',o.delivery_fee-v_cut,'due',v_card+coalesce(o.markup_total,0)+v_cut,'collected',o.items_total+o.delivery_fee); end $$;

create or replace function submit_settlement(p_amount numeric,p_method text,p_ref text,p_proof text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_test bool;
begin
 if not is_driver() then raise exception 'no autorizado'; end if;
 v_test:=false;
 insert into settlements(driver_id,amount,method,reference,proof_path,status,confirmed_at)
  values(auth.uid(),p_amount,p_method,left(p_ref,120),p_proof,case when v_test or sett('auto_confirm_settlements')='true' then 'confirmed' else 'pending' end,
   case when v_test or sett('auto_confirm_settlements')='true' then now() end) returning id into v_id;
 return v_id; end $$;

-- Funciones del admin (las usará el panel web)
create or replace function admin_set_driver(p_id uuid,p_status text) returns void language plpgsql security definer set search_path=public as $$
begin if not is_admin() then raise exception 'no autorizado'; end if;
 update profiles set driver_status=p_status where id=p_id and role='driver'; end $$;
create or replace function admin_confirm_settlement(p_id uuid,p_ok bool) returns void language plpgsql security definer set search_path=public as $$
begin if not is_admin() then raise exception 'no autorizado'; end if;
 update settlements set status=case when p_ok then 'confirmed' else 'rejected' end,confirmed_at=now() where id=p_id; end $$;

alter table settlements enable row level security;
drop policy if exists p_stl_read on settlements; drop policy if exists p_stl_admin on settlements;
create policy p_stl_read on settlements for select using (driver_id=auth.uid() or is_admin());
create policy p_stl_admin on settlements for all using (is_admin()) with check (is_admin());


-- Documentos del repartidor (INE y rostro): bucket PRIVADO. Solo el dueño y el admin los ven.
insert into storage.buckets(id,name,public) values('kyc','kyc',false) on conflict do nothing;
drop policy if exists kyc_up on storage.objects; drop policy if exists kyc_upd on storage.objects; drop policy if exists kyc_read on storage.objects;
create policy kyc_up on storage.objects for insert to authenticated with check (bucket_id='kyc' and (storage.foldername(name))[1]=auth.uid()::text);
create policy kyc_upd on storage.objects for update to authenticated using (bucket_id='kyc' and (storage.foldername(name))[1]=auth.uid()::text);
create policy kyc_read on storage.objects for select to authenticated using (bucket_id='kyc' and ((storage.foldername(name))[1]=auth.uid()::text or is_admin()));

-- ═══════════════ NEXORA ADMIN (panel web · App4) ═══════════════
insert into settings values ('demo_mode','false') on conflict do nothing;
alter table profiles add column if not exists blocked bool default false;

-- El admin tiene control total sobre pedidos, productos del pedido y mensajes
drop policy if exists p_ord_admin on orders; drop policy if exists p_oi_admin on order_items; drop policy if exists p_msg_admin on messages;
create policy p_ord_admin on orders for all using (is_admin()) with check (is_admin());
create policy p_oi_admin on order_items for all using (is_admin()) with check (is_admin());
create policy p_msg_admin on messages for all using (is_admin()) with check (is_admin());

create or replace function admin_update_profile(p_id uuid,p_name text,p_role text,p_community text,p_driver_status text) returns void language plpgsql security definer set search_path=public as $$
begin if not is_admin() then raise exception 'no autorizado'; end if;
 if p_role not in('client','seller','driver','admin') then raise exception 'rol inválido'; end if;
 if p_id=auth.uid() and p_role<>'admin' then raise exception 'no puedes quitarte tu propio rol de admin'; end if;
 update profiles set full_name=coalesce(nullif(p_name,''),full_name),role=p_role,community=p_community,
  driver_status=case when p_role='driver' then coalesce(p_driver_status,driver_status,'pending') else null end where id=p_id; end $$;

-- Bloquear / desbloquear (no puede iniciar sesión)
create or replace function admin_ban_user(p_id uuid,p_ban bool) returns void language plpgsql security definer set search_path=public,auth as $$
begin if not is_admin() then raise exception 'no autorizado'; end if;
 if p_id=auth.uid() then raise exception 'no puedes bloquearte a ti mismo'; end if;
 update auth.users set banned_until=case when p_ban then 'infinity'::timestamptz else null end where id=p_id;
 update profiles set blocked=p_ban,online=case when p_ban then false else online end where id=p_id; end $$;

create or replace function admin_delete_user(p_id uuid) returns void language plpgsql security definer set search_path=public,auth as $$
begin if not is_admin() then raise exception 'no autorizado'; end if;
 if p_id=auth.uid() then raise exception 'no puedes borrarte a ti mismo'; end if;
 if exists(select 1 from orders where client_id=p_id or driver_id=p_id) then raise exception 'Tiene pedidos. Mejor bloquéalo para no perder el historial.'; end if;
 delete from stores where owner_id=p_id; delete from auth.users where id=p_id; end $$;

-- Resumen para el tablero (todo calculado en el servidor)
create or replace function admin_dashboard(p_days int default 14) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare tz text:='America/Mexico_City'; v_from timestamptz; r jsonb;
begin if not is_admin() then raise exception 'no autorizado'; end if;
 p_days:=greatest(1,least(coalesce(p_days,14),90)); v_from:=now()-make_interval(days=>p_days);
 select jsonb_build_object(
  'orders_today',(select count(*) from orders where (created_at at time zone tz)::date=(now() at time zone tz)::date),
  'orders_active',(select count(*) from orders where status in('new','accepted','picked')),
  'orders_new',(select count(*) from orders where status='new'),
  'delivered',(select count(*) from orders where status='delivered' and created_at>=v_from),
  'cancelled',(select count(*) from orders where status='cancelled' and created_at>=v_from),
  'sales',(select coalesce(sum(items_total+delivery_fee),0) from orders where status='delivered' and created_at>=v_from),
  'platform',(select coalesce(sum(coalesce(platform_cut,0)+coalesce(markup_total,0)+case when coalesce(driver_employed,false) then coalesce(driver_earn,0) else 0 end),0) from orders where status='delivered' and created_at>=v_from),
  'clients',(select count(*) from profiles where role='client'),
  'sellers',(select count(*) from profiles where role='seller'),
  'drivers',(select count(*) from profiles where role='driver' and driver_status='approved'),
  'drivers_pending',(select count(*) from profiles where role='driver' and driver_status='pending'),
  'drivers_online',(select count(*) from profiles where role='driver' and online and last_seen>now()-interval '15 minutes'),
  'stores',(select count(*) from stores where active and approved),
  'stores_pending',(select count(*) from stores where not approved),
  'settle_pending',(select count(*) from settlements where status='pending'),
  'settle_pending_amount',(select coalesce(sum(amount),0) from settlements where status='pending'),
  'debt_total',(select coalesce(sum(owed),0) from admin_drivers()),
  'series',(select coalesce(jsonb_agg(jsonb_build_object('d',to_char(x.d,'YYYY-MM-DD'),'n',x.n,'g',x.g,'p',x.p) order by x.d),'[]'::jsonb) from (
     select g.d::date d,count(o.id) n,
      coalesce(sum(o.items_total+o.delivery_fee) filter(where o.status='delivered'),0) g,
      coalesce(sum(coalesce(o.platform_cut,0)+coalesce(o.markup_total,0)+case when coalesce(o.driver_employed,false) then coalesce(o.driver_earn,0) else 0 end) filter(where o.status='delivered'),0) p
     from generate_series(((now() at time zone tz)::date-(p_days-1))::timestamp,(now() at time zone tz)::date::timestamp,interval '1 day') g(d)
     left join orders o on (o.created_at at time zone tz)::date=g.d::date group by g.d) x),
  'by_community',(select coalesce(jsonb_agg(jsonb_build_object('c',y.c,'n',y.n)),'[]'::jsonb) from (
     select coalesce(dest_community,'—') c,count(*) n from orders where created_at>=v_from group by 1 order by 2 desc limit 8) y),
  'top_stores',(select coalesce(jsonb_agg(jsonb_build_object('s',z.s,'n',z.n,'t',z.t)),'[]'::jsonb) from (
     select s.name s,count(distinct i.order_id) n,sum(i.qty*i.unit_price) t from order_items i join stores s on s.id=i.store_id
     join orders o on o.id=i.order_id and o.status='delivered' and o.created_at>=v_from group by s.name order by 3 desc limit 6) z)
 ) into r; return r; end $$;

-- Contratar / dejar de contratar a un repartidor (sueldo por día, haga o no haga pedidos)
create or replace function admin_set_employee(p_id uuid,p_on bool,p_wage numeric) returns void language plpgsql security definer set search_path=public as $$
begin if not is_admin() then raise exception 'no autorizado'; end if;
 update profiles set employed=p_on,daily_wage=greatest(0,coalesce(p_wage,0)),
  employed_since=case when p_on and not coalesce(employed,false) then now() when p_on then employed_since else null end
 where id=p_id and role='driver'; end $$;

-- Recibí dinero en persona de un repartidor (queda confirmado al instante)
create or replace function admin_record_cash(p_driver uuid,p_amount numeric) returns uuid language plpgsql security definer set search_path=public as $$
declare v_id uuid;
begin if not is_admin() then raise exception 'no autorizado'; end if;
 if p_amount is null or p_amount<=0 then raise exception 'monto inválido'; end if;
 insert into settlements(driver_id,amount,method,reference,status,confirmed_at) values(p_driver,p_amount,'En persona','Recibido en persona','confirmed',now()) returning id into v_id; return v_id; end $$;


-- Administrador: Ivan Ortuño González (221 986 1564). Primero él se registra con ese número en cualquier app;
-- luego se vuelve a pegar este SQL y queda como admin. (Si aún no se registra, esta línea no hace nada.)
update profiles set role='admin',driver_status=null where (phone='2219861564' or lower(email)='ortunoivan2000@gmail.com') and role<>'admin';



-- ═══════════════════════════════════════════════════════════════
-- ═══════════════  NEXORA V9 · SEGURIDAD, FINANZAS Y REGLAS  ═══════════════
-- (todo lo de abajo reemplaza o completa lo de arriba; se puede ejecutar varias veces)
-- ═══════════════════════════════════════════════════════════════

-- ── 0. Eliminar cuentas de prueba y modo demo ──
do $$ declare v_ids uuid[];
begin
 select array_agg(id) into v_ids from profiles where phone like '555000000%' or lower(coalesce(email,'')) like '555000000%@nexora.app';
 if v_ids is not null then
  delete from messages where sender_id = any(v_ids) or order_id in (select id from orders where client_id = any(v_ids) or driver_id = any(v_ids));
  delete from orders where client_id = any(v_ids) or driver_id = any(v_ids);
  delete from stores where owner_id = any(v_ids);
  delete from auth.users where id = any(v_ids);
 end if;
 delete from auth.users where lower(email) like '555000000%@nexora.app';
end $$;

insert into settings values ('max_qty','50'),('max_open_orders','5'),('driver_position_max_min','10'),('dup_window_sec','60')
 on conflict do nothing;
update settings set value='false'::jsonb where key in('demo_mode','auto_approve_drivers','auto_confirm_settlements','trust_pending');
update settings set value='true'::jsonb where key='auto_approve_stores';

-- ── 1. Columnas nuevas ──
alter table orders add column if not exists driver_employed bool, add column if not exists req_hash text,
 add column if not exists cancelled_by text, add column if not exists cancel_reason text, add column if not exists cancelled_at timestamptz;
create index if not exists orders_req_idx on orders(client_id, req_hash, created_at desc);

-- Pedidos viejos: se guarda si el repartidor era empleado al entregar (sus ganancias son de NEXORA)
update orders o set
 driver_employed=(coalesce(p.employed,false) and p.employed_since is not null and o.delivered_at>=p.employed_since),
 driver_due=case when (coalesce(p.employed,false) and p.employed_since is not null and o.delivered_at>=p.employed_since)
                 then coalesce(o.driver_due,0)+coalesce(o.driver_earn,0) else o.driver_due end
from profiles p where p.id=o.driver_id and o.status='delivered' and o.driver_employed is null;

-- Registro libre: todas las tiendas existentes quedan activas (una sola vez)
do $$ begin
 if not exists(select 1 from settings where key='migr_v9_stores') then
  update stores set approved=true where not approved;
  insert into settings values('migr_v9_stores','true');
 end if;
end $$;

-- ── 2. Tablas nuevas ──
create table if not exists ledger(
 id bigint generated always as identity primary key,
 created_at timestamptz not null default now(),
 kind text not null check(kind in('customer_collection','platform_commission','platform_markup','employee_delivery_income','driver_earning','store_payout','driver_deposit','payroll_payment','employee_advance','employee_deduction','employee_bonus','adjustment')),
 amount numeric not null check(amount<>0 and (kind='adjustment' or amount>0)),
 order_id uuid, store_id uuid, driver_id uuid, employee_id uuid,
 memo text, dedupe_key text not null unique, actor uuid);
create index if not exists ledger_created_idx on ledger(created_at desc);

create table if not exists audit_log(
 id bigint generated always as identity primary key,
 at timestamptz not null default now(), actor uuid, source text not null, action text not null, target text, detail jsonb);
create index if not exists audit_at_idx on audit_log(at desc);

create table if not exists order_incidents(
 id uuid primary key default gen_random_uuid(), order_id uuid references orders(id) on delete cascade,
 kind text not null, detail text, reporter_id uuid, reporter_role text, created_at timestamptz default now(),
 resolved bool default false, resolved_at timestamptz, resolved_by uuid);
create index if not exists inc_order_idx on order_incidents(order_id);

create table if not exists employment_history(
 id uuid primary key default gen_random_uuid(), driver_id uuid not null references profiles(id) on delete restrict,
 started_at timestamptz not null, ended_at timestamptz, daily_wage numeric, created_by uuid);

create table if not exists attendance(
 id uuid primary key default gen_random_uuid(), employee_id uuid not null references profiles(id) on delete restrict,
 day date not null, status text not null check(status in('present','late','absent','rest','vacation')),
 wage numeric not null default 0 check(wage>=0), note text, created_by uuid, created_at timestamptz default now(),
 unique(employee_id,day));

create table if not exists payroll_entries(
 id uuid primary key default gen_random_uuid(), employee_id uuid not null references profiles(id) on delete restrict,
 kind text not null check(kind in('advance','deduction','bonus','payment')), amount numeric not null check(amount>0),
 note text, created_by uuid, created_at timestamptz default now());

create table if not exists image_library(
 id uuid primary key default gen_random_uuid(), name text not null, url text not null, category text,
 active bool default true, created_at timestamptz default now());

-- ── 3. Candados: lo contable no se modifica ni se borra ──
create or replace function immutable_guard() returns trigger language plpgsql as $$
begin raise exception 'Este registro es contable y no se puede modificar ni borrar (%). Para corregir, haz un ajuste.',tg_table_name; end $$;
drop trigger if exists trg_ledger_imm on ledger; drop trigger if exists trg_ledger_trunc on ledger;
create trigger trg_ledger_imm before update or delete on ledger for each row execute function immutable_guard();
create trigger trg_ledger_trunc before truncate on ledger for each statement execute function immutable_guard();
drop trigger if exists trg_audit_imm on audit_log; drop trigger if exists trg_audit_trunc on audit_log;
create trigger trg_audit_imm before update or delete on audit_log for each row execute function immutable_guard();
create trigger trg_audit_trunc before truncate on audit_log for each statement execute function immutable_guard();
drop trigger if exists trg_payroll_imm on payroll_entries;
create trigger trg_payroll_imm before update or delete on payroll_entries for each row execute function immutable_guard();

create or replace function settlements_guard() returns trigger language plpgsql as $$
begin
 if tg_op='DELETE' then
  if old.status='confirmed' then raise exception 'Un depósito confirmado no se puede borrar.'; end if;
  return old; end if;
 if old.status in('confirmed','rejected') and (new.status is distinct from old.status or new.amount is distinct from old.amount or new.driver_id is distinct from old.driver_id) then
  raise exception 'Este depósito ya fue % y no se puede cambiar.',old.status; end if;
 return new; end $$;
drop trigger if exists trg_settlements_guard on settlements;
create trigger trg_settlements_guard before update or delete on settlements for each row execute function settlements_guard();

create or replace function payouts_guard() returns trigger language plpgsql as $$
begin
 if old.status='paid' and (new.status is distinct from 'paid' or new.amount is distinct from old.amount) then raise exception 'Un pago a negocio ya realizado no se puede cambiar.'; end if;
 return new; end $$;
drop trigger if exists trg_payouts_guard on store_payouts;
create trigger trg_payouts_guard before update on store_payouts for each row execute function payouts_guard();

-- Estados permitidos de un pedido (un pedido cancelado o entregado nunca se reactiva)
create or replace function orders_guard() returns trigger language plpgsql as $$
begin
 if new.status is distinct from old.status then
  if old.status in('cancelled','delivered') then raise exception 'Un pedido % no se puede reactivar ni cambiar.',case old.status when 'cancelled' then 'cancelado' else 'entregado' end; end if;
  if not ((old.status,new.status) in (('new','accepted'),('new','cancelled'),('accepted','new'),('accepted','picked'),('accepted','cancelled'),('accepted','delivered'),('picked','delivered'),('picked','cancelled'))) then
   raise exception 'Cambio de estado no permitido: % → %',old.status,new.status; end if;
 end if;
 if old.status='delivered' and (new.delivery_fee is distinct from old.delivery_fee or new.items_total is distinct from old.items_total or new.driver_id is distinct from old.driver_id
   or new.driver_due is distinct from old.driver_due or new.driver_earn is distinct from old.driver_earn or new.platform_cut is distinct from old.platform_cut) then
  raise exception 'Pedido entregado: sus importes están cerrados. Usa un ajuste contable.'; end if;
 return new; end $$;
drop trigger if exists trg_orders_guard on orders;
create trigger trg_orders_guard before update on orders for each row execute function orders_guard();

-- Datos personales y documentos protegidos
create or replace function profiles_guard() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or is_admin() then return new; end if;
 if old.driver_status='approved' and (new.ine_path is distinct from old.ine_path or new.face_path is distinct from old.face_path) then
  new.ine_path:=old.ine_path; new.face_path:=old.face_path; end if;
 if coalesce(new.online,false) and not (old.role='driver' and old.driver_status='approved' and not coalesce(old.blocked,false)) then new.online:=false; end if;
 return new; end $$;
drop trigger if exists trg_profiles_guard on profiles;
create trigger trg_profiles_guard before update on profiles for each row execute function profiles_guard();

-- Negocios: registro libre (sin aprobación). El admin solo puede suspender.
create or replace function stores_guard() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or is_admin() then return new; end if;
 if tg_op='INSERT' then
  if not exists(select 1 from profiles where id=auth.uid() and role='seller') then raise exception 'Solo una cuenta de negocio puede crear un negocio.'; end if;
  new.owner_id:=auth.uid(); new.approved:=true;
 else new.approved:=old.approved; new.owner_id:=old.owner_id; end if;
 return new; end $$;

create or replace function products_guard() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if auth.uid() is null or is_admin() then return new; end if;
 if new.price is null or new.price<0 or new.price>100000 then raise exception 'Precio inválido'; end if;
 if tg_op='INSERT' then new.markup:=null; else new.markup:=old.markup; end if;
 return new; end $$;

-- ── 4. Auditoría y libro contable automáticos ──
create or replace function log_audit(p_src text,p_action text,p_target text,p_detail jsonb default null) returns void language sql security definer set search_path=public as $$
 insert into audit_log(actor,source,action,target,detail) values(auth.uid(),p_src,p_action,p_target,p_detail) $$;

create or replace function trg_audit_row() returns trigger language plpgsql security definer set search_path=public as $$
declare v_src text:=tg_argv[0]; v_old jsonb; v_new jsonb; v_row jsonb; v_id text;
begin
 if v_src='admin' and (auth.uid() is null or not is_admin()) then if tg_op='DELETE' then return old; else return new; end if; end if;
 if tg_op='INSERT' then v_new:=to_jsonb(new); v_row:=v_new;
 elsif tg_op='DELETE' then v_old:=to_jsonb(old); v_row:=v_old;
 else v_old:=to_jsonb(old); v_new:=to_jsonb(new); v_row:=v_new; if v_old=v_new then return new; end if; end if;
 v_id:=coalesce(v_row->>'id',v_row->>'key',v_row->>'order_id');
 insert into audit_log(actor,source,action,target,detail) values(auth.uid(),v_src,lower(tg_op),tg_table_name||':'||coalesce(v_id,''),jsonb_build_object('old',v_old,'new',v_new));
 if tg_op='DELETE' then return old; else return new; end if; end $$;

do $$ declare t text; begin
 foreach t in array array['settings','stores','products','banners','image_library'] loop
  execute format('drop trigger if exists trg_audit_%1$s on %1$I',t);
  execute format('create trigger trg_audit_%1$s after insert or update or delete on %1$I for each row execute function trg_audit_row(%2$L)',t,'admin');
 end loop;
 foreach t in array array['settlements','store_payouts','attendance','employment_history'] loop
  execute format('drop trigger if exists trg_audit_%1$s on %1$I',t);
  execute format('create trigger trg_audit_%1$s after insert or update or delete on %1$I for each row execute function trg_audit_row(%2$L)',t,'finance');
 end loop;
end $$;

create or replace function trg_orders_audit() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.status is distinct from old.status or new.driver_id is distinct from old.driver_id or new.delivery_fee is distinct from old.delivery_fee or new.items_total is distinct from old.items_total
  or new.driver_earn is distinct from old.driver_earn or new.driver_due is distinct from old.driver_due or new.platform_cut is distinct from old.platform_cut or new.markup_total is distinct from old.markup_total then
  insert into audit_log(actor,source,action,target,detail) values(auth.uid(),'finance','order_change','order:'||new.public_no,
   jsonb_build_object('old',jsonb_build_object('status',old.status,'driver',old.driver_id,'fee',old.delivery_fee,'items',old.items_total,'earn',old.driver_earn,'due',old.driver_due,'cut',old.platform_cut,'markup',old.markup_total),
    'new',jsonb_build_object('status',new.status,'driver',new.driver_id,'fee',new.delivery_fee,'items',new.items_total,'earn',new.driver_earn,'due',new.driver_due,'cut',new.platform_cut,'markup',new.markup_total)));
 end if; return new; end $$;
drop trigger if exists trg_orders_audit on orders;
create trigger trg_orders_audit after update on orders for each row execute function trg_orders_audit();

create or replace function ledger_add(p_kind text,p_amount numeric,p_key text,p_order uuid default null,p_store uuid default null,p_driver uuid default null,p_emp uuid default null,p_memo text default null,p_at timestamptz default null)
returns void language plpgsql security definer set search_path=public as $$
begin
 if p_amount is null or p_amount=0 or (p_kind<>'adjustment' and p_amount<0) then return; end if;
 insert into ledger(kind,amount,order_id,store_id,driver_id,employee_id,memo,dedupe_key,actor,created_at)
 values(p_kind,p_amount,p_order,p_store,p_driver,p_emp,p_memo,p_key,auth.uid(),coalesce(p_at,now())) on conflict(dedupe_key) do nothing;
end $$;

create or replace function trg_orders_ledger() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.status='delivered' and old.status is distinct from 'delivered' then
  perform ledger_add('customer_collection',coalesce(new.items_total,0)+coalesce(new.delivery_fee,0),'ord:'||new.id||':collect',new.id,null,new.driver_id,null,null,new.delivered_at);
  perform ledger_add('platform_commission',new.platform_cut,'ord:'||new.id||':comm',new.id,null,new.driver_id,null,null,new.delivered_at);
  perform ledger_add('platform_markup',new.markup_total,'ord:'||new.id||':mk',new.id,null,new.driver_id,null,null,new.delivered_at);
  if coalesce(new.driver_employed,false) then
   perform ledger_add('employee_delivery_income',new.driver_earn,'ord:'||new.id||':emp',new.id,null,new.driver_id,new.driver_id,'Ganancia de empleado (es de NEXORA)',new.delivered_at);
  else
   perform ledger_add('driver_earning',new.driver_earn,'ord:'||new.id||':earn',new.id,null,new.driver_id,null,'Ganancia del repartidor independiente',new.delivered_at);
  end if;
 end if; return new; end $$;
drop trigger if exists trg_orders_ledger on orders;
create trigger trg_orders_ledger after update on orders for each row execute function trg_orders_ledger();

create or replace function trg_payout_ledger() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if new.status='paid' and old.status is distinct from 'paid' then
  perform ledger_add('store_payout',new.amount,'pay:'||new.order_id||':'||new.store_id,new.order_id,new.store_id,(select driver_id from orders where id=new.order_id),null,
   case when new.method='cash' then 'Pagado en efectivo por el repartidor' else 'Pagado por NEXORA (tarjeta)' end,new.paid_at);
 end if; return new; end $$;
drop trigger if exists trg_payout_ledger on store_payouts;
create trigger trg_payout_ledger after update on store_payouts for each row execute function trg_payout_ledger();

create or replace function trg_settlement_ledger() returns trigger language plpgsql security definer set search_path=public as $$
begin
 if tg_op='INSERT' then
  if new.status='confirmed' then perform ledger_add('driver_deposit',new.amount,'stl:'||new.id,null,null,new.driver_id,null,new.method,coalesce(new.confirmed_at,now())); end if;
 elsif new.status='confirmed' and old.status is distinct from 'confirmed' then
  perform ledger_add('driver_deposit',new.amount,'stl:'||new.id,null,null,new.driver_id,null,new.method,coalesce(new.confirmed_at,now()));
 end if; return new; end $$;
drop trigger if exists trg_settlement_ledger on settlements;
create trigger trg_settlement_ledger after insert or update on settlements for each row execute function trg_settlement_ledger();

create or replace function trg_payroll_ledger() returns trigger language plpgsql security definer set search_path=public as $$
begin
 perform ledger_add(case new.kind when 'payment' then 'payroll_payment' when 'advance' then 'employee_advance' when 'deduction' then 'employee_deduction' else 'employee_bonus' end,
  new.amount,'prl:'||new.id,null,null,null,new.employee_id,new.note,new.created_at);
 return new; end $$;
drop trigger if exists trg_payroll_ledger on payroll_entries;
create trigger trg_payroll_ledger after insert on payroll_entries for each row execute function trg_payroll_ledger();

-- Relleno único del libro con lo que ya existía (no duplica nada)
insert into ledger(kind,amount,order_id,driver_id,memo,dedupe_key,created_at)
 select 'customer_collection',coalesce(items_total,0)+coalesce(delivery_fee,0),id,driver_id,null,'ord:'||id||':collect',coalesce(delivered_at,created_at) from orders where status='delivered' and coalesce(items_total,0)+coalesce(delivery_fee,0)>0 on conflict(dedupe_key) do nothing;
insert into ledger(kind,amount,order_id,driver_id,dedupe_key,created_at)
 select 'platform_commission',platform_cut,id,driver_id,'ord:'||id||':comm',coalesce(delivered_at,created_at) from orders where status='delivered' and coalesce(platform_cut,0)>0 on conflict(dedupe_key) do nothing;
insert into ledger(kind,amount,order_id,driver_id,dedupe_key,created_at)
 select 'platform_markup',markup_total,id,driver_id,'ord:'||id||':mk',coalesce(delivered_at,created_at) from orders where status='delivered' and coalesce(markup_total,0)>0 on conflict(dedupe_key) do nothing;
insert into ledger(kind,amount,order_id,driver_id,employee_id,memo,dedupe_key,created_at)
 select case when coalesce(driver_employed,false) then 'employee_delivery_income' else 'driver_earning' end,driver_earn,id,driver_id,case when coalesce(driver_employed,false) then driver_id end,null,
  'ord:'||id||case when coalesce(driver_employed,false) then ':emp' else ':earn' end,coalesce(delivered_at,created_at) from orders where status='delivered' and coalesce(driver_earn,0)>0 on conflict(dedupe_key) do nothing;
insert into ledger(kind,amount,order_id,store_id,driver_id,memo,dedupe_key,created_at)
 select 'store_payout',sp.amount,sp.order_id,sp.store_id,o.driver_id,sp.method,'pay:'||sp.order_id||':'||sp.store_id,coalesce(sp.paid_at,o.created_at)
 from store_payouts sp join orders o on o.id=sp.order_id where sp.status='paid' and coalesce(sp.amount,0)>0 on conflict(dedupe_key) do nothing;
insert into ledger(kind,amount,driver_id,memo,dedupe_key,created_at)
 select 'driver_deposit',amount,driver_id,method,'stl:'||id,coalesce(confirmed_at,created_at) from settlements where status='confirmed' and amount>0 on conflict(dedupe_key) do nothing;

-- ── 5. Funciones base reforzadas ──
create or replace function is_admin() returns bool language sql stable security definer set search_path=public as $$
 select exists(select 1 from profiles where id=auth.uid() and role='admin' and not coalesce(blocked,false)) $$;
create or replace function is_driver() returns bool language sql stable security definer set search_path=public as $$
 select exists(select 1 from profiles where id=auth.uid() and role='driver' and driver_status='approved' and not coalesce(blocked,false)) $$;

create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
declare v_role text:=case when new.raw_user_meta_data->>'role' in('seller','driver') then new.raw_user_meta_data->>'role' else 'client' end;
 v_phone text:=regexp_replace(coalesce(new.raw_user_meta_data->>'phone',''),'\D','','g'); v_name text:=btrim(coalesce(new.raw_user_meta_data->>'full_name',''));
begin
 if length(v_phone)<10 then raise exception 'Escribe un teléfono válido de 10 dígitos'; end if;
 if length(v_name)<2 then raise exception 'Escribe tu nombre'; end if;
 insert into profiles(id,phone,email,full_name,role,driver_status)
 values(new.id,right(v_phone,10),lower(new.email),left(v_name,120),v_role,case when v_role='driver' then 'pending' else null end);
 return new; end $$;

create or replace function add_incident(p_order uuid,p_kind text,p_detail text,p_role text default 'system') returns void language sql security definer set search_path=public as $$
 insert into order_incidents(order_id,kind,detail,reporter_id,reporter_role) values(p_order,p_kind,left(coalesce(p_detail,''),500),auth.uid(),p_role) $$;

-- ── 6. Pedidos ──
create or replace function place_order(p_items jsonb,p_km numeric,p_lat float8,p_lng float8,p_note text)
returns bigint language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_no bigint; v_km numeric; v_hav numeric; v_hash text; v_dup bigint; v_n int; v_cnt int; r record;
 v_max numeric:=coalesce(sett_n('max_qty'),50);
begin
 if auth.uid() is null then raise exception 'login requerido'; end if;
 if exists(select 1 from profiles where id=auth.uid() and coalesce(blocked,false)) then raise exception 'Tu cuenta está bloqueada'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 60 then raise exception 'carrito inválido'; end if;
 if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'ubicación inválida'; end if;
 for r in select e->>'id' pid, e->>'qty' qty from jsonb_array_elements(p_items) e loop
  if r.pid is null or r.qty is null or r.pid !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or r.qty !~ '^[0-9]+(\.[0-9]+)?$' then raise exception 'carrito inválido'; end if;
  if r.qty::numeric<=0 or r.qty::numeric>v_max then raise exception 'Cantidad inválida (máximo % por producto)',v_max; end if;
 end loop;
 -- anti-duplicado: el mismo carrito enviado dos veces seguidas devuelve el mismo pedido
 v_hash:=md5((select string_agg((e->>'id')||':'||round((e->>'qty')::numeric,2)::text,',' order by (e->>'id'),(e->>'qty')) from jsonb_array_elements(p_items) e));
 select public_no into v_dup from orders where client_id=auth.uid() and req_hash=v_hash and status<>'cancelled'
  and created_at>now()-make_interval(secs=>coalesce(sett_n('dup_window_sec'),60)::int) order by created_at desc limit 1;
 if found then return v_dup; end if;
 select count(*) into v_cnt from orders where client_id=auth.uid() and status in('new','accepted','picked');
 if v_cnt>=coalesce(sett_n('max_open_orders'),5) then raise exception 'Ya tienes % pedidos en curso. Espera a que se entreguen.',v_cnt; end if;

 insert into orders(client_id,lat,lng,note,dest_community,req_hash)
  values(auth.uid(),p_lat,p_lng,left(p_note,300),(select community from profiles where id=auth.uid()),v_hash) returning id,public_no into v_id,v_no;
 -- precios y disponibilidad SIEMPRE del servidor; el cliente solo manda producto y cantidad
 insert into order_items(order_id,product_id,store_id,name,unit,qty,unit_price,customer_price)
 select v_id,p.id,p.store_id,p.name,p.unit,q.qty,p.price,customer_price(p.price,p.markup)
 from (select (e->>'id')::uuid pid,sum(round((e->>'qty')::numeric,2)) qty from jsonb_array_elements(p_items) e group by 1) q
 join products p on p.id=q.pid join stores s on s.id=p.store_id where p.available and s.active and s.approved;
 select count(distinct (e->>'id')::uuid) into v_n from jsonb_array_elements(p_items) e;
 if (select count(*) from order_items where order_id=v_id)<>v_n then raise exception 'Uno o más productos ya no están disponibles o el negocio está cerrado. Actualiza tu carrito.'; end if;
 if exists(select 1 from order_items where order_id=v_id and qty>v_max) then raise exception 'Cantidad inválida (máximo % por producto)',v_max; end if;

 insert into store_payouts(order_id,store_id,amount,method)
  select v_id,i.store_id,sum(i.qty*i.unit_price),
   case when s.accepts_cash then 'cash' when s.accepts_card and coalesce((select (value)::text='true' from settings where key='card_enabled'),false) then 'card' else 'cash' end
  from order_items i join stores s on s.id=i.store_id where i.order_id=v_id group by i.store_id,s.accepts_cash,s.accepts_card;
 -- distancia: nunca menos que la línea recta; tampoco absurdamente más (tope 3x + 3 km)
 select max(hav_km(p_lat,p_lng,s.lat,s.lng)) into v_hav from stores s where s.id in(select store_id from order_items where order_id=v_id);
 v_km:=case when v_hav is null then least(greatest(coalesce(p_km,0),0),200) else least(greatest(coalesce(p_km,0),v_hav),v_hav*3+3) end;
 update orders set km=round(v_km,2),delivery_fee=calc_fee(v_km),stores_n=(select count(*) from store_payouts where order_id=v_id),
  items_total=(select coalesce(sum(qty*customer_price),0) from order_items where order_id=v_id),
  markup_total=(select coalesce(sum(qty*(customer_price-unit_price)),0) from order_items where order_id=v_id) where id=v_id;
 return v_no; end $$;

drop function if exists cancel_order(uuid);
create function cancel_order(p_id uuid) returns text language plpgsql security definer set search_path=public as $$
declare o orders%rowtype;
begin
 select * into o from orders where id=p_id and client_id=auth.uid() for update;
 if not found then return 'no_existe'; end if;
 if o.status='cancelled' then return 'ya_cancelado'; end if;
 if o.status not in('new','accepted') or exists(select 1 from store_payouts where order_id=p_id and picked) then return 'ya_en_camino'; end if;
 update orders set status='cancelled',cancelled_by='client',cancelled_at=now() where id=p_id;
 if o.driver_id is not null then perform add_incident(p_id,'cancelado_por_cliente','El cliente canceló con repartidor asignado','client'); end if;
 return 'ok'; end $$;

create or replace function report_incident(p_order uuid,p_kind text,p_detail text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_role text; v_id uuid;
begin
 if auth.uid() is null then raise exception 'login requerido'; end if;
 if p_kind not in('retraso','producto_faltante','producto_equivocado','cliente_ausente','direccion_incorrecta','pago','otro') then raise exception 'tipo inválido'; end if;
 select case when o.client_id=auth.uid() then 'client' when o.driver_id=auth.uid() then 'driver'
  when exists(select 1 from order_items i join stores s on s.id=i.store_id where i.order_id=o.id and s.owner_id=auth.uid()) then 'seller' end
  into v_role from orders o where o.id=p_order;
 if v_role is null then raise exception 'No participas en este pedido'; end if;
 if (select count(*) from order_incidents where order_id=p_order and reporter_id=auth.uid())>=5 then raise exception 'Ya reportaste varias incidencias en este pedido'; end if;
 insert into order_incidents(order_id,kind,detail,reporter_id,reporter_role) values(p_order,p_kind,left(coalesce(p_detail,''),500),auth.uid(),v_role) returning id into v_id;
 return v_id; end $$;

-- ── 7. Repartidores: cierre de entrega, saldo, aceptar ──
create or replace function _close_delivery(p_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare o orders%rowtype; v_card numeric; v_cash numeric; v_cut numeric; v_earn numeric; v_due numeric; v_emp bool;
begin
 select * into o from orders where id=p_id for update;
 select coalesce(sum(amount) filter(where method='card'),0),coalesce(sum(amount) filter(where method='cash'),0) into v_card,v_cash from store_payouts where order_id=p_id;
 select coalesce(employed,false) and employed_since is not null into v_emp from profiles where id=o.driver_id;
 v_cut:=round(o.delivery_fee*coalesce(sett_n('platform_pct'),20)/100); v_earn:=o.delivery_fee-v_cut;
 -- repartidor independiente: se queda con su ganancia. Empleado: TODO lo cobrado es de NEXORA.
 v_due:=v_card+coalesce(o.markup_total,0)+v_cut+case when coalesce(v_emp,false) then v_earn else 0 end;
 update orders set status='delivered',delivered_at=now(),card_total=v_card,cash_advance=v_cash,platform_cut=v_cut,driver_earn=v_earn,driver_due=v_due,driver_employed=coalesce(v_emp,false) where id=p_id;
 return jsonb_build_object('earn',v_earn,'due',v_due,'collected',o.items_total+o.delivery_fee,'employee',coalesce(v_emp,false)); end $$;

create or replace function driver_balance() returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_cut int:=coalesce(sett_n('settle_cutoff_hour'),5)::int; v_start timestamptz; v_due numeric; v_old numeric; v_conf numeric; v_pend numeric; v_owed numeric; v_over numeric; v_emp bool:=false; v_wage numeric:=0;
begin
 if auth.uid() is null then raise exception 'login requerido'; end if;
 v_start:=(date_trunc('day',(now() at time zone 'America/Mexico_City')-make_interval(hours=>v_cut))+make_interval(hours=>v_cut)) at time zone 'America/Mexico_City';
 select coalesce(sum(driver_due),0),coalesce(sum(driver_due) filter(where delivered_at<v_start),0) into v_due,v_old from orders where driver_id=auth.uid() and status='delivered';
 select coalesce(sum(amount) filter(where status='confirmed'),0),coalesce(sum(amount) filter(where status='pending'),0) into v_conf,v_pend from settlements where driver_id=auth.uid();
 select coalesce(employed,false),coalesce(daily_wage,0) into v_emp,v_wage from profiles where id=auth.uid();
 -- SOLO los depósitos confirmados bajan la deuda; los pendientes se muestran aparte
 v_owed:=greatest(0,v_due-v_conf); v_over:=case when v_emp then 0 else greatest(0,v_old-v_conf) end;
 return jsonb_build_object('owed',v_owed,'overdue',v_over,'limit',sett_n('debt_limit'),'blocked',(not v_emp and (v_over>0 or v_owed>sett_n('debt_limit'))),
  'pending',v_pend,'owed_after_pending',greatest(0,v_owed-v_pend),'credit',greatest(0,v_conf-v_due),'employee',v_emp,'wage',v_wage,
  'earned_today',(select coalesce(sum(driver_earn),0) from orders where driver_id=auth.uid() and status='delivered' and delivered_at>=v_start),
  'deliveries_today',(select count(*) from orders where driver_id=auth.uid() and status='delivered' and delivered_at>=v_start)); end $$;

create or replace function accept_order(p_id uuid) returns text language plpgsql security definer set search_path=public as $$
declare me profiles%rowtype; v_dist float8; v_stale int:=coalesce(sett_n('driver_position_max_min'),10)::int;
begin
 select * into me from profiles where id=auth.uid() for update;
 if not found or me.role<>'driver' or me.driver_status is distinct from 'approved' or coalesce(me.blocked,false) then return 'no_autorizado'; end if;
 if not coalesce(me.online,false) then return 'desconectado'; end if;
 if me.last_lat is null or me.last_lng is null or me.last_seen is null or me.last_seen<now()-make_interval(mins=>v_stale) then return 'sin_ubicacion'; end if;
 if (driver_balance()->>'blocked')::bool then return 'bloqueado'; end if;
 if (select count(*) from orders where driver_id=auth.uid() and status in('accepted','picked'))>=coalesce(sett_n('driver_max_active'),2) then return 'limite'; end if;
 select min(hav_km(me.last_lat,me.last_lng,s.lat,s.lng)) into v_dist from store_payouts sp join stores s on s.id=sp.store_id where sp.order_id=p_id;
 if v_dist is not null and v_dist>coalesce(sett_n('driver_radius_km'),40) then return 'lejos'; end if;
 update orders set driver_id=auth.uid(),status='accepted',accepted_at=now() where id=p_id and status='new' and driver_id is null;
 if not found then return 'ya_tomado'; end if;
 return 'ok'; end $$;

create or replace function release_order(p_id uuid) returns bool language plpgsql security definer set search_path=public as $$
begin
 update orders set driver_id=null,status='new',accepted_at=null where id=p_id and driver_id=auth.uid() and status='accepted'
  and not exists(select 1 from store_payouts where order_id=p_id and picked);
 if found then perform add_incident(p_id,'liberado_por_repartidor','El repartidor liberó el pedido','driver'); return true; end if;
 return false; end $$;

create or replace function mark_picked(p_id uuid,p_store uuid) returns bool language plpgsql security definer set search_path=public as $$
begin
 if not exists(select 1 from orders where id=p_id and driver_id=auth.uid() and status in('accepted','picked')) then return false; end if;
 update store_payouts set picked=true,picked_at=coalesce(picked_at,now()),status=case when method='cash' then 'paid' else status end,
  paid_at=case when method='cash' then coalesce(paid_at,now()) else paid_at end where order_id=p_id and store_id=p_store;
 if not found then return false; end if;
 update orders set status='picked' where id=p_id and status='accepted' and not exists(select 1 from store_payouts where order_id=p_id and not coalesce(picked,false));
 return true; end $$;

create or replace function deliver_order(p_id uuid) returns jsonb language plpgsql security definer set search_path=public as $$
begin
 perform 1 from orders where id=p_id and driver_id=auth.uid() and status='picked' for update;
 if not found then return null; end if;
 if exists(select 1 from store_payouts where order_id=p_id and not coalesce(picked,false)) then return null; end if;
 return _close_delivery(p_id); end $$;

create or replace function submit_settlement(p_amount numeric,p_method text,p_ref text,p_proof text) returns uuid language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_bal jsonb; v_free numeric; v_auto bool:=coalesce(sett('auto_confirm_settlements'),'false')='true';
begin
 if not is_driver() then raise exception 'no autorizado'; end if;
 if p_amount is null or p_amount<=0 or p_amount>1000000 then raise exception 'monto inválido'; end if;
 p_amount:=round(p_amount,2);
 v_bal:=driver_balance(); v_free:=greatest(0,(v_bal->>'owed')::numeric-(v_bal->>'pending')::numeric);
 if p_amount>v_free+0.5 then raise exception 'El depósito ($%) es mayor que lo que debes depositar ($%).',p_amount,v_free; end if;
 select id into v_id from settlements where driver_id=auth.uid() and status='pending' and amount=p_amount and created_at>now()-interval '2 minutes' limit 1;
 if found then return v_id; end if;
 if (select count(*) from settlements where driver_id=auth.uid() and status='pending')>=5 then raise exception 'Ya tienes varios depósitos en revisión. Espera a que se confirmen.'; end if;
 insert into settlements(driver_id,amount,method,reference,proof_path,status,confirmed_at)
 values(auth.uid(),p_amount,left(p_method,60),left(p_ref,120),case when p_proof like auth.uid()::text||'/%' then p_proof end,case when v_auto then 'confirmed' else 'pending' end,case when v_auto then now() end) returning id into v_id;
 return v_id; end $$;

-- ── 8. Funciones del administrador ──
create or replace function assert_driver_docs(p_id uuid) returns void language plpgsql security definer set search_path=public as $$
declare p profiles%rowtype; v_need int;
begin
 select * into p from profiles where id=p_id;
 if p.ine_path is null or p.face_path is null or p.ine_path in('demo','x') or p.face_path in('demo','x') then
  raise exception 'Faltan documentos: el repartidor debe subir su INE y su foto de rostro antes de ser aprobado.'; end if;
 v_need:=case when p.ine_path=p.face_path then 1 else 2 end;
 if (select count(distinct name) from storage.objects where bucket_id='kyc' and name in(p.ine_path,p.face_path))<v_need then
  raise exception 'Los archivos de INE o rostro no se encuentran en el almacenamiento. Pídele que los suba otra vez.'; end if;
end $$;

create or replace function admin_set_driver(p_id uuid,p_status text) returns void language plpgsql security definer set search_path=public as $$
declare p profiles%rowtype;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_status not in('pending','approved','rejected','suspended') then raise exception 'estado inválido'; end if;
 select * into p from profiles where id=p_id and role='driver'; if not found then raise exception 'No es un repartidor'; end if;
 if p_status='approved' then perform assert_driver_docs(p_id); end if;
 update profiles set driver_status=p_status,online=case when p_status<>'approved' then false else online end where id=p_id;
 perform log_audit('admin','set_driver_status','driver:'||p_id,jsonb_build_object('from',p.driver_status,'to',p_status)); end $$;

create or replace function admin_update_profile(p_id uuid,p_name text,p_role text,p_community text,p_driver_status text) returns void language plpgsql security definer set search_path=public as $$
declare p profiles%rowtype; v_ds text;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_role not in('client','seller','driver','admin') then raise exception 'rol inválido'; end if;
 select * into p from profiles where id=p_id; if not found then raise exception 'no existe'; end if;
 if p_id=auth.uid() and p_role<>'admin' then raise exception 'no puedes quitarte tu propio rol de admin'; end if;
 if p.role='admin' and p_id<>auth.uid() then raise exception 'No se puede modificar a otro administrador'; end if;
 if p.role='driver' and p_role<>'driver' and coalesce(p.employed,false) then raise exception 'Primero termina su contratación como empleado'; end if;
 v_ds:=case when p_role='driver' then coalesce(p_driver_status,p.driver_status,'pending') else null end;
 if v_ds='approved' and p.driver_status is distinct from 'approved' then perform assert_driver_docs(p_id); end if;
 update profiles set full_name=coalesce(nullif(btrim(p_name),''),full_name),role=p_role,community=p_community,driver_status=v_ds,
  online=case when p_role='driver' and v_ds='approved' then online else false end where id=p_id;
 perform log_audit('admin','update_profile','user:'||p_id,jsonb_build_object('role',jsonb_build_object('from',p.role,'to',p_role),'driver_status',jsonb_build_object('from',p.driver_status,'to',v_ds))); end $$;

create or replace function admin_ban_user(p_id uuid,p_ban bool) returns void language plpgsql security definer set search_path=public,auth as $$
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_id=auth.uid() then raise exception 'no puedes bloquearte a ti mismo'; end if;
 if exists(select 1 from profiles where id=p_id and role='admin') then raise exception 'No se puede bloquear a un administrador'; end if;
 update auth.users set banned_until=case when p_ban then 'infinity'::timestamptz else null end where id=p_id;
 update profiles set blocked=p_ban,online=case when p_ban then false else online end where id=p_id;
 if p_ban then
  update orders o set driver_id=null,status='new',accepted_at=null where o.driver_id=p_id and o.status='accepted' and not exists(select 1 from store_payouts sp where sp.order_id=o.id and sp.picked);
 end if;
 perform log_audit('admin',case when p_ban then 'ban_user' else 'unban_user' end,'user:'||p_id,null); end $$;

create or replace function admin_delete_user(p_id uuid) returns void language plpgsql security definer set search_path=public,auth as $$
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_id=auth.uid() then raise exception 'no puedes borrarte a ti mismo'; end if;
 if exists(select 1 from profiles where id=p_id and role='admin') then raise exception 'No se puede borrar a un administrador'; end if;
 if exists(select 1 from orders where client_id=p_id or driver_id=p_id) then raise exception 'Tiene pedidos. Mejor bloquéalo para no perder el historial.'; end if;
 if exists(select 1 from settlements where driver_id=p_id) or exists(select 1 from attendance where employee_id=p_id) or exists(select 1 from payroll_entries where employee_id=p_id) then
  raise exception 'Tiene movimientos financieros. Mejor bloquéalo para conservar el historial.'; end if;
 perform log_audit('admin','delete_user','user:'||p_id,(select jsonb_build_object('name',full_name,'role',role,'phone',phone) from profiles where id=p_id));
 delete from stores where owner_id=p_id; delete from auth.users where id=p_id; end $$;

drop function if exists admin_order_action(uuid,text,uuid);
create or replace function admin_order_action(p_id uuid,p_action text,p_driver uuid default null,p_note text default null) returns text language plpgsql security definer set search_path=public as $$
declare o orders%rowtype; v_picked bool;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 select * into o from orders where id=p_id for update; if not found then return 'no_existe'; end if;
 if o.status in('delivered','cancelled') then return 'cerrado'; end if;
 v_picked:=exists(select 1 from store_payouts where order_id=p_id and picked);
 if p_action='cancel' then
  update orders set status='cancelled',cancelled_by='admin',cancel_reason=left(p_note,300),cancelled_at=now() where id=p_id;
  perform add_incident(p_id,case when v_picked then 'cancelado_tras_recoger' else 'cancelado_por_admin' end,
   coalesce(nullif(p_note,''),'Cancelado por el administrador')||case when v_picked then ' · OJO: ya se pagó a negocios; revisa si hay que hacer un ajuste contable' else '' end,'admin');
 elsif p_action='release' then
  if o.status<>'accepted' or v_picked then return 'ya_recogido'; end if;
  update orders set driver_id=null,status='new',accepted_at=null where id=p_id;
  perform add_incident(p_id,'liberado_por_admin',coalesce(nullif(p_note,''),'Liberado por el administrador'),'admin');
 elsif p_action='assign' then
  if o.status not in('new','accepted') or v_picked then return 'ya_recogido'; end if;
  if not exists(select 1 from profiles where id=p_driver and role='driver' and driver_status='approved' and not coalesce(blocked,false)) then return 'repartidor_invalido'; end if;
  if o.driver_id is not null and o.driver_id<>p_driver then perform add_incident(p_id,'reasignado','Pedido reasignado a otro repartidor','admin'); end if;
  update orders set driver_id=p_driver,status='accepted',accepted_at=now() where id=p_id;
 elsif p_action='deliver' then
  if o.driver_id is null then return 'sin_repartidor'; end if;
  update store_payouts set picked=true,picked_at=coalesce(picked_at,now()),status=case when method='cash' then 'paid' else status end,
   paid_at=case when method='cash' then coalesce(paid_at,now()) else paid_at end where order_id=p_id;
  perform _close_delivery(p_id);
 else return 'accion_invalida'; end if;
 perform log_audit('admin','order_'||p_action,'order:'||o.public_no,jsonb_build_object('driver',p_driver,'note',p_note));
 return 'ok'; end $$;

create or replace function admin_confirm_settlement(p_id uuid,p_ok bool) returns void language plpgsql security definer set search_path=public as $$
declare s settlements%rowtype;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 select * into s from settlements where id=p_id for update; if not found then raise exception 'No existe ese depósito'; end if;
 if s.status<>'pending' then raise exception 'Este depósito ya fue % y no se puede cambiar.',case s.status when 'confirmed' then 'confirmado' else 'rechazado' end; end if;
 update settlements set status=case when p_ok then 'confirmed' else 'rejected' end,confirmed_at=now() where id=p_id; end $$;

create or replace function admin_record_cash(p_driver uuid,p_amount numeric) returns uuid language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_owed numeric;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_amount is null or p_amount<=0 or p_amount>1000000 then raise exception 'monto inválido'; end if;
 select d.owed into v_owed from admin_drivers() d where d.id=p_driver;
 if v_owed is null then raise exception 'No es un repartidor'; end if;
 if p_amount>v_owed+0.5 then raise exception 'El monto ($%) es mayor que lo que debe ($%).',p_amount,v_owed; end if;
 insert into settlements(driver_id,amount,method,reference,status,confirmed_at) values(p_driver,round(p_amount,2),'En persona','Recibido en persona','confirmed',now()) returning id into v_id; return v_id; end $$;

create or replace function admin_pay_payout(p_order uuid,p_store uuid) returns void language plpgsql security definer set search_path=public as $$
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 update store_payouts sp set status='paid',paid_at=now() where sp.order_id=p_order and sp.store_id=p_store and sp.status='pending' and sp.method='card'
  and exists(select 1 from orders o where o.id=sp.order_id and o.status='delivered');
 if not found then raise exception 'Ese pago ya se hizo o no corresponde.'; end if; end $$;

create or replace function admin_resolve_incident(p_id uuid) returns void language plpgsql security definer set search_path=public as $$
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 update order_incidents set resolved=true,resolved_at=now(),resolved_by=auth.uid() where id=p_id;
 perform log_audit('admin','resolve_incident','incident:'||p_id,null); end $$;

create or replace function admin_drivers() returns table(id uuid,public_id int,phone text,full_name text,community text,driver_status text,vehicle text,online bool,
 last_lat float8,last_lng float8,last_seen timestamptz,blocked bool,ine_path text,face_path text,created_at timestamptz,owed numeric,deliveries bigint,earned numeric,pending_dep numeric,
 employed bool,daily_wage numeric,employed_since timestamptz)
language sql stable security definer set search_path=public as $$
 select p.id,p.public_id,p.phone,p.full_name,p.community,p.driver_status,p.vehicle,p.online,p.last_lat,p.last_lng,p.last_seen,coalesce(p.blocked,false),p.ine_path,p.face_path,p.created_at,
  greatest(0,coalesce(o.due,0)-coalesce(s.conf,0)),coalesce(o.n,0),coalesce(o.earn,0),coalesce(s.pend,0),coalesce(p.employed,false),coalesce(p.daily_wage,0),p.employed_since
 from profiles p
 left join (select od.driver_id,sum(od.driver_due) due,count(*) n,sum(od.driver_earn) earn from orders od where od.status='delivered' group by od.driver_id) o on o.driver_id=p.id
 left join (select st.driver_id,sum(st.amount) filter(where st.status='confirmed') conf,sum(st.amount) filter(where st.status='pending') pend from settlements st group by st.driver_id) s on s.driver_id=p.id
 where p.role='driver' and is_admin() order by p.created_at desc $$;

-- ── 9. Empleados: contratación, asistencia, sueldos, anticipos, descuentos y pagos ──
create or replace function payroll_balance(p_emp uuid) returns numeric language sql stable security definer set search_path=public as $$
 select (select coalesce(sum(a.wage),0) from attendance a where a.employee_id=p_emp)
  + (select coalesce(sum(e.amount) filter(where e.kind='bonus'),0)-coalesce(sum(e.amount) filter(where e.kind<>'bonus'),0) from payroll_entries e where e.employee_id=p_emp) $$;

create or replace function admin_set_employee(p_id uuid,p_on bool,p_wage numeric) returns void language plpgsql security definer set search_path=public as $$
declare p profiles%rowtype;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 select * into p from profiles where id=p_id and role='driver'; if not found then raise exception 'Solo se puede contratar a repartidores'; end if;
 if p_on then
  if p.driver_status is distinct from 'approved' then raise exception 'Primero aprueba al repartidor.'; end if;
  if p_wage is null or p_wage<0 or p_wage>5000 then raise exception 'Sueldo diario inválido'; end if;
  if not coalesce(p.employed,false) then
   update profiles set employed=true,daily_wage=p_wage,employed_since=now() where id=p_id;
   insert into employment_history(driver_id,started_at,daily_wage,created_by) values(p_id,now(),p_wage,auth.uid());
  else
   update profiles set daily_wage=p_wage where id=p_id;
   update employment_history set daily_wage=p_wage where driver_id=p_id and ended_at is null;
  end if;
 elsif coalesce(p.employed,false) then
  update profiles set employed=false,employed_since=null where id=p_id;
  update employment_history set ended_at=now() where driver_id=p_id and ended_at is null;
 end if;
 perform log_audit('admin',case when p_on then 'hire_employee' else 'end_employment' end,'employee:'||p_id,jsonb_build_object('wage',p_wage)); end $$;

create or replace function admin_attendance_set(p_emp uuid,p_day date,p_status text,p_note text default null) returns void language plpgsql security definer set search_path=public as $$
declare v_wage numeric;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_status not in('present','late','absent','rest','vacation') then raise exception 'estado inválido'; end if;
 if p_day is null or p_day>(now() at time zone 'America/Mexico_City')::date then raise exception 'No se puede registrar asistencia de días futuros'; end if;
 select daily_wage into v_wage from profiles where id=p_emp and role='driver' and (coalesce(employed,false) or exists(select 1 from employment_history h where h.driver_id=p_emp));
 if not found then raise exception 'Esa persona no es empleado'; end if;
 insert into attendance(employee_id,day,status,wage,note,created_by) values(p_emp,p_day,p_status,case when p_status in('present','late') then coalesce(v_wage,0) else 0 end,left(p_note,200),auth.uid())
 on conflict(employee_id,day) do update set status=excluded.status,note=excluded.note,
  wage=case when excluded.status in('present','late') then case when attendance.status in('present','late') then attendance.wage else excluded.wage end else 0 end; end $$;

create or replace function admin_payroll_add(p_emp uuid,p_kind text,p_amount numeric,p_note text default null) returns uuid language plpgsql security definer set search_path=public as $$
declare v_id uuid; v_bal numeric;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_kind not in('advance','deduction','bonus','payment') then raise exception 'tipo inválido'; end if;
 if p_amount is null or p_amount<=0 or p_amount>100000 then raise exception 'monto inválido'; end if;
 if not exists(select 1 from profiles where id=p_emp and role='driver' and (coalesce(employed,false) or exists(select 1 from employment_history h where h.driver_id=p_emp))) then raise exception 'Esa persona no es empleado'; end if;
 v_bal:=payroll_balance(p_emp);
 if p_kind='payment' and p_amount>v_bal+0.5 then raise exception 'El pago ($%) es mayor que su saldo de sueldo ($%). Si es un adelanto, regístralo como anticipo.',p_amount,v_bal; end if;
 insert into payroll_entries(employee_id,kind,amount,note,created_by) values(p_emp,p_kind,round(p_amount,2),left(p_note,200),auth.uid()) returning id into v_id; return v_id; end $$;

create or replace function admin_payroll_summary() returns table(employee_id uuid,public_id int,full_name text,employed bool,daily_wage numeric,days_worked bigint,wages numeric,bonus numeric,advances numeric,deductions numeric,paid numeric,balance numeric,owed_cash numeric)
language sql stable security definer set search_path=public as $$
 select p.id,p.public_id,p.full_name,coalesce(p.employed,false),coalesce(p.daily_wage,0),
  (select count(*) from attendance a where a.employee_id=p.id and a.status in('present','late')),
  (select coalesce(sum(a.wage),0) from attendance a where a.employee_id=p.id),
  (select coalesce(sum(e.amount),0) from payroll_entries e where e.employee_id=p.id and e.kind='bonus'),
  (select coalesce(sum(e.amount),0) from payroll_entries e where e.employee_id=p.id and e.kind='advance'),
  (select coalesce(sum(e.amount),0) from payroll_entries e where e.employee_id=p.id and e.kind='deduction'),
  (select coalesce(sum(e.amount),0) from payroll_entries e where e.employee_id=p.id and e.kind='payment'),
  payroll_balance(p.id),
  coalesce((select d.owed from admin_drivers() d where d.id=p.id),0)
 from profiles p where p.role='driver' and is_admin() and (coalesce(p.employed,false) or exists(select 1 from employment_history h where h.driver_id=p.id))
 order by 4 desc,p.full_name $$;

create or replace function admin_attendance_list(p_emp uuid,p_days int default 31) returns table(day date,status text,wage numeric,note text)
language sql stable security definer set search_path=public as $$
 select a.day,a.status,a.wage,a.note from attendance a where is_admin() and a.employee_id=p_emp
 and a.day>=(now() at time zone 'America/Mexico_City')::date-greatest(1,least(coalesce(p_days,31),366)) order by a.day desc $$;

create or replace function admin_payroll_entries(p_emp uuid,p_limit int default 100) returns table(id uuid,created_at timestamptz,kind text,amount numeric,note text)
language sql stable security definer set search_path=public as $$
 select e.id,e.created_at,e.kind,e.amount,e.note from payroll_entries e where is_admin() and e.employee_id=p_emp order by e.created_at desc limit least(greatest(coalesce(p_limit,100),1),500) $$;

create or replace function admin_employee_days(p_driver uuid,p_days int default 14) returns table(day date,deliveries bigint,earn numeric,collected numeric,wage numeric)
language sql stable security definer set search_path=public as $$
 select d::date,coalesce(o.n,0),coalesce(o.e,0),coalesce(o.u,0),coalesce((select a.wage from attendance a where a.employee_id=p_driver and a.day=d::date),0)
 from generate_series((now() at time zone 'America/Mexico_City')::date-(greatest(1,least(coalesce(p_days,14),366))-1),(now() at time zone 'America/Mexico_City')::date,'1 day') d
 left join (select (od.delivered_at at time zone 'America/Mexico_City')::date dd,count(*) n,sum(od.driver_earn) e,
   sum(case when coalesce(od.driver_employed,false) then od.driver_due else od.driver_due+od.driver_earn end) u
   from orders od where od.driver_id=p_driver and od.status='delivered' group by 1) o on o.dd=d::date
 where is_admin() order by d desc $$;

-- ── 10. Libro contable, auditoría e incidencias (lectura para el admin) ──
create or replace function admin_finance_summary(p_days int default 30) returns jsonb language plpgsql stable security definer set search_path=public as $$
declare v_from timestamptz;
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 v_from:=now()-make_interval(days=>greatest(1,least(coalesce(p_days,30),3650)));
 return jsonb_build_object('days',p_days,
  'by_kind',(select coalesce(jsonb_object_agg(x.k,x.t),'{}'::jsonb) from (select l.kind k,sum(l.amount) t from ledger l where l.created_at>=v_from group by l.kind) x),
  'all_time',(select coalesce(jsonb_object_agg(x.k,x.t),'{}'::jsonb) from (select l.kind k,sum(l.amount) t from ledger l group by l.kind) x),
  'rows',(select count(*) from ledger)); end $$;

create or replace function admin_ledger(p_limit int default 200,p_kind text default null) returns table(id bigint,created_at timestamptz,kind text,amount numeric,order_no bigint,store_name text,driver_name text,employee_name text,memo text)
language sql stable security definer set search_path=public as $$
 select l.id,l.created_at,l.kind,l.amount,o.public_no,s.name,pd.full_name,pe.full_name,l.memo
 from ledger l left join orders o on o.id=l.order_id left join stores s on s.id=l.store_id left join profiles pd on pd.id=l.driver_id left join profiles pe on pe.id=l.employee_id
 where is_admin() and (p_kind is null or l.kind=p_kind) order by l.id desc limit least(greatest(coalesce(p_limit,200),1),1000) $$;

create or replace function admin_ledger_adjust(p_amount numeric,p_memo text) returns void language plpgsql security definer set search_path=public as $$
begin
 if not is_admin() then raise exception 'no autorizado'; end if;
 if p_amount is null or p_amount=0 or abs(p_amount)>1000000 then raise exception 'monto inválido'; end if;
 if length(btrim(coalesce(p_memo,'')))<5 then raise exception 'Explica el motivo del ajuste (mínimo 5 letras)'; end if;
 perform ledger_add('adjustment',round(p_amount,2),'adj:'||gen_random_uuid(),null,null,null,null,left(btrim(p_memo),200),now());
 perform log_audit('finance','ledger_adjustment','ledger',jsonb_build_object('amount',p_amount,'memo',p_memo)); end $$;

create or replace function admin_audit(p_limit int default 200,p_source text default null) returns table(id bigint,at timestamptz,actor_name text,source text,action text,target text,detail jsonb)
language sql stable security definer set search_path=public as $$
 select a.id,a.at,coalesce(p.full_name,'Sistema'),a.source,a.action,a.target,a.detail
 from audit_log a left join profiles p on p.id=a.actor where is_admin() and (p_source is null or a.source=p_source) order by a.id desc limit least(greatest(coalesce(p_limit,200),1),1000) $$;

create or replace function admin_incidents(p_only_open bool default true) returns table(id uuid,created_at timestamptz,order_no bigint,kind text,detail text,reporter text,reporter_role text,resolved bool)
language sql stable security definer set search_path=public as $$
 select i.id,i.created_at,o.public_no,i.kind,i.detail,coalesce(p.full_name,'Sistema'),i.reporter_role,coalesce(i.resolved,false)
 from order_incidents i join orders o on o.id=i.order_id left join profiles p on p.id=i.reporter_id
 where is_admin() and (not p_only_open or not coalesce(i.resolved,false)) order by i.created_at desc limit 300 $$;

-- ── 11. Políticas RLS de las tablas nuevas ──
alter table ledger enable row level security; alter table audit_log enable row level security; alter table order_incidents enable row level security;
alter table employment_history enable row level security; alter table attendance enable row level security; alter table payroll_entries enable row level security;
alter table image_library enable row level security;
drop policy if exists p_ledger_admin on ledger; drop policy if exists p_audit_admin on audit_log; drop policy if exists p_inc_read on order_incidents;
drop policy if exists p_emp_hist on employment_history; drop policy if exists p_att_read on attendance; drop policy if exists p_pay_read on payroll_entries;
drop policy if exists p_lib_read on image_library; drop policy if exists p_lib_admin on image_library;
create policy p_ledger_admin on ledger for select using (is_admin());
create policy p_audit_admin on audit_log for select using (is_admin());
create policy p_inc_read on order_incidents for select using (is_admin() or order_id in (select id from orders where client_id=auth.uid() or driver_id=auth.uid()));
create policy p_emp_hist on employment_history for select using (is_admin() or driver_id=auth.uid());
create policy p_att_read on attendance for select using (is_admin() or employee_id=auth.uid());
create policy p_pay_read on payroll_entries for select using (is_admin() or employee_id=auth.uid());
create policy p_lib_read on image_library for select using (active or is_admin());
create policy p_lib_admin on image_library for all using (is_admin()) with check (is_admin());

-- ── 12. Permisos de tablas y funciones (la única fuente de verdad) ──
revoke all on table ledger, audit_log, order_incidents, employment_history, attendance, payroll_entries, image_library from anon, authenticated;
grant select on ledger, audit_log, order_incidents, employment_history, attendance, payroll_entries to authenticated;
grant select, insert, update, delete on image_library to authenticated;
revoke all on table profiles, orders, order_items, messages, store_payouts, settlements, settings from anon;

revoke execute on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

-- Ambos (RLS las necesita)
grant execute on function is_admin() to anon, authenticated;
-- Cliente / negocio
grant execute on function place_order(jsonb,numeric,float8,float8,text), cancel_order(uuid), report_incident(uuid,text,text) to authenticated;
grant execute on function quote_fee(numeric) to anon, authenticated;
-- Precio al cliente: la vista products_public lo llama con los permisos de QUIEN CONSULTA (no del dueño de la vista), así que debe poder ejecutarse.
-- Es security definer y solo devuelve precio + comisión; no expone la tabla settings.
grant execute on function customer_price(numeric,numeric) to anon, authenticated;
-- Repartidor
grant execute on function driver_balance(), driver_open_orders(float8,float8), driver_order_detail(uuid), accept_order(uuid), release_order(uuid),
 mark_picked(uuid,uuid), deliver_order(uuid), submit_settlement(numeric,text,text,text) to authenticated;
-- Administrador (todas revisan is_admin() por dentro y quedan en el historial)
grant execute on function admin_set_driver(uuid,text), admin_update_profile(uuid,text,text,text,text), admin_ban_user(uuid,bool), admin_delete_user(uuid),
 admin_order_action(uuid,text,uuid,text), admin_confirm_settlement(uuid,bool), admin_record_cash(uuid,numeric), admin_pay_payout(uuid,uuid), admin_resolve_incident(uuid),
 admin_dashboard(int), admin_drivers(), admin_set_employee(uuid,bool,numeric), admin_attendance_set(uuid,date,text,text), admin_payroll_add(uuid,text,numeric,text),
 admin_payroll_summary(), admin_attendance_list(uuid,int), admin_payroll_entries(uuid,int), admin_employee_days(uuid,int),
 admin_finance_summary(int), admin_ledger(int,text), admin_ledger_adjust(numeric,text), admin_audit(int,text), admin_incidents(bool) to authenticated;
-- (hav_km, sett, sett_n, calc_fee, ledger_add, log_audit, add_incident, _close_delivery, assert_driver_docs, payroll_balance y los triggers
--  son internos: nadie puede llamarlos desde la app.)
grant select on communities, products_public, public_settings to anon, authenticated;
grant select on my_orders, seller_orders to authenticated;

-- ── 13. Fotos: tamaño/tipo permitidos y reemplazo solo en tu carpeta ──
update storage.buckets set file_size_limit=5242880, allowed_mime_types=array['image/jpeg','image/png','image/webp'] where id in('media','kyc');
drop policy if exists "media_upd" on storage.objects;
create policy "media_upd" on storage.objects for update to authenticated using (bucket_id='media' and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists kyc_upd on storage.objects;
create policy kyc_upd on storage.objects for update to authenticated using (bucket_id='kyc' and (storage.foldername(name))[1]=auth.uid()::text
 and not exists(select 1 from profiles where id=auth.uid() and driver_status='approved'));

-- ── 14. Administrador ──
-- Primero te registras en cualquier app con tu correo; después pegas este SQL otra vez y quedas como admin.
update profiles set role='admin',driver_status=null where (phone='2219861564' or lower(email)='ortunoivan2000@gmail.com') and role<>'admin';

-- Estado final (se muestra al terminar): debe decir demo_mode=false y 0 cuentas de prueba
select (select value from settings where key='demo_mode') as demo_mode,
       (select count(*) from profiles where phone like '555000000%') as cuentas_de_prueba,
       (select count(*) from ledger) as movimientos_contables;
