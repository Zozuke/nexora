-- NEXORA v10 · VERIFICACIÓN (solo lee, no cambia nada). Pégalo en Supabase > SQL Editor > Run
-- Cada fila debe decir OK. Si dice REVISAR, vuelve a ejecutar nexora.sql completo.
select 'Modo demo apagado' as prueba, case when coalesce((select value #>> '{}' from settings where key='demo_mode'),'false')='false' then 'OK' else 'REVISAR' end as resultado
union all select 'Sin cuentas de prueba', case when (select count(*) from profiles where phone like '555000000%')=0 then 'OK' else 'REVISAR' end
union all select 'Repartidores NO se aprueban solos', case when coalesce((select value #>> '{}' from settings where key='auto_approve_drivers'),'false')='false' then 'OK' else 'REVISAR' end
union all select 'Depósitos NO se confirman solos', case when coalesce((select value #>> '{}' from settings where key='auto_confirm_settlements'),'false')='false' then 'OK' else 'REVISAR' end
union all select 'Depósitos pendientes no bajan deuda', case when coalesce((select value #>> '{}' from settings where key='trust_pending'),'false')='false' then 'OK' else 'REVISAR' end
union all select 'Negocios sin aprobación (registro libre)', case when coalesce((select value #>> '{}' from settings where key='auto_approve_stores'),'true')='true' and (select count(*) from stores where not approved)=0 then 'OK' else 'REVISAR (hay negocios suspendidos o apagado)' end
union all select 'RLS activo en TODAS las tablas', case when (select count(*) from pg_tables where schemaname='public' and not rowsecurity)=0 then 'OK' else 'REVISAR: '||(select string_agg(tablename,', ') from pg_tables where schemaname='public' and not rowsecurity) end
union all select 'anon sin acceso a funciones SQL', case when (select count(*) from information_schema.routine_privileges where specific_schema='public' and grantee='anon' and privilege_type='EXECUTE' and routine_name not in('is_admin','quote_fee','customer_price'))=0 then 'OK' else 'REVISAR: '||(select string_agg(distinct routine_name,', ') from information_schema.routine_privileges where specific_schema='public' and grantee='anon' and privilege_type='EXECUTE' and routine_name not in('is_admin','quote_fee','customer_price')) end
union all select 'Funciones internas no expuestas', case when (select count(*) from information_schema.routine_privileges where specific_schema='public' and grantee in('authenticated','PUBLIC') and privilege_type='EXECUTE' and routine_name in('sett','sett_n','calc_fee','ledger_add','log_audit','add_incident','_close_delivery','assert_driver_docs','payroll_balance','hav_km'))=0 then 'OK' else 'REVISAR' end
union all select 'Clientes pueden ver precios de productos', case when has_function_privilege('authenticated','customer_price(numeric,numeric)','EXECUTE') and has_table_privilege('authenticated','products_public','SELECT') then 'OK' else 'REVISAR: vuelve a ejecutar nexora.sql completo' end
union all select 'Libro contable protegido (no editable)', case when exists(select 1 from pg_trigger where tgname='trg_ledger_imm') and exists(select 1 from pg_trigger where tgname='trg_ledger_trunc') then 'OK' else 'REVISAR' end
union all select 'Candado de estados de pedidos', case when exists(select 1 from pg_trigger where tgname='trg_orders_guard') then 'OK' else 'REVISAR' end
union all select 'Documentos (INE/rostro) en bucket privado', case when exists(select 1 from storage.buckets where id='kyc' and not public) then 'OK' else 'REVISAR' end
union all select 'Hay al menos un administrador real', case when exists(select 1 from profiles where role='admin') then 'OK' else 'REVISAR: aún no hay admin (regístrate y vuelve a pegar nexora.sql)' end
union all select 'Realtime en pedidos y mensajes', case when (select count(*) from pg_publication_tables where pubname='supabase_realtime' and tablename in('orders','messages'))=2 then 'OK' else 'REVISAR' end;

-- Cuadre contable: lo cobrado a clientes debe ser = comisión + extra + ganancias (repartidor y empleado) + lo que va a negocios
select 'Cuadre de pedidos entregados' as prueba,
 coalesce(sum(items_total+delivery_fee),0) as cobrado_a_clientes,
 coalesce(sum(coalesce(platform_cut,0)+coalesce(markup_total,0)+coalesce(driver_earn,0)),0)+coalesce(sum(coalesce(card_total,0)+coalesce(cash_advance,0)),0) as repartido,
 case when abs(coalesce(sum(items_total+delivery_fee),0)-(coalesce(sum(coalesce(platform_cut,0)+coalesce(markup_total,0)+coalesce(driver_earn,0)),0)+coalesce(sum(coalesce(card_total,0)+coalesce(cash_advance,0)),0)))<1 then 'OK' else 'REVISAR' end as resultado
from orders where status='delivered';
