-- 0026_filtro_categorizacion.sql
-- Filtro "Categorización" (solicitud.etapa_bitacora) junto al filtro de tipo de solicitud, en todas las páginas
-- que tienen tipo: Abiertas, Comparativo, Cuellos, Equipo (incluido Equipo y DAC), Hallazgos y Resumen.
--   * Valor de la categorización: coalesce(nullif(trim(etapa_bitacora), ''), 'SIN CATEGORIZAR').
--     Null NO significa abandonada: significa que no hay fila en la bitácora o que no trae categorización.
--   * p_etapas null = todas las categorizaciones (igual que antes).
-- Cambios de firma: se agrega p_etapas al final; se eliminan las firmas anteriores.
-- SECURITY INVOKER en las funciones de lectura (RLS del usuario).

-- ===== 1) resumen_mensual con la dimensión etapa =====
alter table public.resumen_mensual add column if not exists etapa text not null default 'SIN CATEGORIZAR';
alter table public.resumen_mensual drop constraint if exists pk_resumen_mensual;
alter table public.resumen_mensual add constraint pk_resumen_mensual primary key (id_pais, mes, tipo_solicitud, etapa, resultado_final);

create or replace function public.refrescar_resumen(p_pais smallint)
returns text
language plpgsql
security definer
set search_path = public
set statement_timeout = '600s'
as $$
declare n_filas int;
begin
  delete from public.resumen_mensual where id_pais = p_pais;

  insert into public.resumen_mensual (
    id_pais, mes, tipo_solicitud, etapa, resultado_final, creadas, formalizadas, suma_hh_formalizado,
    dentro_sla, hasta_8_hh, de_8_a_16_hh, de_16_a_24_hh, mas_de_24_hh, actualizado_en)
  select
    s.id_pais,
    date_trunc('month', s.fecha_creacion)::date,
    coalesce(s.tipo_solicitud, ''),
    coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR'),
    coalesce(s.resultado_final, 'EN_PROCESO'),
    count(*),
    count(*) filter (where s.resultado_final = 'EXITOSA'),
    coalesce(sum(s.leadtime_habil_formalizado) filter (where s.resultado_final = 'EXITOSA'), 0),
    count(*) filter (where s.resultado_final = 'EXITOSA' and s.leadtime_habil_formalizado <= 24),
    count(*) filter (where s.resultado_final = 'EXITOSA' and s.leadtime_habil_formalizado <= 8),
    count(*) filter (where s.resultado_final = 'EXITOSA' and s.leadtime_habil_formalizado > 8 and s.leadtime_habil_formalizado <= 16),
    count(*) filter (where s.resultado_final = 'EXITOSA' and s.leadtime_habil_formalizado > 16 and s.leadtime_habil_formalizado <= 24),
    count(*) filter (where s.resultado_final = 'EXITOSA' and s.leadtime_habil_formalizado > 24),
    now()
  from public.solicitud s
  where s.id_pais = p_pais and s.fecha_creacion is not null
  group by 1, 2, 3, 4, 5;
  get diagnostics n_filas = row_count;

  return format('Resumen del país %s recalculado: %s filas', p_pais, n_filas);
end;
$$;

revoke execute on function public.refrescar_resumen(smallint) from anon, authenticated;

-- Reconstruye el resumen de todos los países con la nueva dimensión
do $$
declare p int;
begin
  for p in select distinct id_pais from public.solicitud loop
    perform public.refrescar_resumen(p::smallint);
  end loop;
end
$$;

-- ===== 2) cuellos (página Cuellos) =====
drop function if exists public.cuellos(smallint, date, date, text[], text[], text[]);
create or replace function public.cuellos(
    p_pais        smallint,
    p_desde       date,
    p_hasta       date,
    p_tipos       text[] default null,
    p_canales     text[] default null,
    p_resultados  text[] default null,
    p_etapas      text[] default null
)
returns json
language sql
stable
as $$
with canal_usuario as (
    select u.usuario, coalesce(nullif(u.canal, ''), 'SIN CANAL') as canal
    from public.usuario_operativo u
    where u.id_pais = p_pais
),
sol as (
    select s.solicitud, s.resultado_final, s.estados_repetidos, s.cliente_reprocesado,
           coalesce(cu.canal, 'SIN CANAL') as canal
    from public.solicitud s
    left join canal_usuario cu on cu.usuario = s.usuario_crea
    where s.id_pais = p_pais
      and s.fecha_creacion::date between p_desde and p_hasta
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
-- Los tiempos por estado sí se filtran por resultado; los indicadores de retrocesos no (igual que el original)
sol_tiempos as (
    select solicitud from sol
    where p_resultados is null or resultado_final = any(p_resultados)
),
c as (
    select ce.estado, ce.solicitud, ce.horas_habiles
    from public.ciclo_estado ce
    join sol_tiempos on sol_tiempos.solicitud = ce.solicitud
    where ce.id_pais = p_pais
      and ce.horas_habiles is not null
      and ce.post_corte = 0
),
g as (
    select estado,
           count(distinct solicitud)                                   as solicitudes,
           percentile_cont(0.5) within group (order by horas_habiles)  as mediana,
           percentile_cont(0.9) within group (order by horas_habiles)  as p90,
           sum(horas_habiles)                                          as horas
    from c
    group by estado
),
tot as (select coalesce(sum(horas), 0) as horas_total from g)
select json_build_object(
    'solicitudes_periodo', (select count(*) from sol),
    'pct_con_retrocesos',  (select avg(case when estados_repetidos > 0 then 1.0 else 0 end) from sol),
    'retrocesos_promedio', (select avg(estados_repetidos::numeric) from sol),
    'pct_cliente_reprocesado', (select avg(cliente_reprocesado::numeric) from sol),
    'estados', coalesce((
        select json_agg(json_build_object(
            'estado', estado,
            'solicitudes', solicitudes,
            'mediana', round(mediana::numeric, 2),
            'p90', round(p90::numeric, 2),
            'horas', round(horas::numeric, 2),
            'share', round((horas / nullif((select horas_total from tot), 0))::numeric, 4)
        ) order by horas desc)
        from g), '[]'::json)
);
$$;

grant execute on function public.cuellos(smallint, date, date, text[], text[], text[], text[]) to authenticated;
revoke execute on function public.cuellos(smallint, date, date, text[], text[], text[], text[]) from anon;

-- ===== 3) insights (página Hallazgos) =====
drop function if exists public.insights(smallint, date, date, text[], text[], text[], text, numeric);
create or replace function public.insights(
    p_pais        smallint,
    p_desde       date,
    p_hasta       date,
    p_tipos       text[] default null,
    p_canales     text[] default null,
    p_resultados  text[] default null,
    p_dimension   text   default 'promotor',
    p_sla         numeric default 24,
    p_etapas      text[] default null
)
returns json
language sql
stable
as $$
with canal_usuario as (
    select u.usuario, coalesce(nullif(u.canal, ''), 'SIN CANAL') as canal
    from public.usuario_operativo u where u.id_pais = p_pais
),
sol_all as (   -- todas las creadas del periodo (volumen y conversión)
    select s.solicitud, s.fecha_creacion, s.resultado_final, s.estados_repetidos,
           s.tipo_solicitud, s.promotor, s.sucursal, s.usuario_crea,
           s.leadtime_habil_formalizado as lt,
           coalesce(cu.canal, 'SIN CANAL') as canal
    from public.solicitud s
    left join canal_usuario cu on cu.usuario = s.usuario_crea
    where s.id_pais = p_pais
      and s.fecha_creacion::date between p_desde and p_hasta
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
f as (         -- formalizadas del filtro de resultado (tiempos)
    select * from sol_all
    where lt is not null
      and (p_resultados is null or resultado_final = any(p_resultados))
),
f_stats as (
    select count(*) as n,
           count(*) filter (where estados_repetidos = 0) as n_sin,
           count(*) filter (where estados_repetidos > 0) as n_con,
           percentile_cont(0.5) within group (order by lt) filter (where estados_repetidos = 0) as med_sin,
           percentile_cont(0.5) within group (order by lt) filter (where estados_repetidos > 0) as med_con
    from f
),
por_tipo as (
    select tipo_solicitud as grupo, count(*) as formalizadas,
           percentile_cont(0.5) within group (order by lt) as mediana,
           percentile_cont(0.9) within group (order by lt) as p90,
           avg(case when lt <= p_sla then 1.0 else 0 end) as sla
    from f group by tipo_solicitud having count(*) >= 5
),
por_canal as (
    select canal as grupo, count(*) as formalizadas,
           percentile_cont(0.5) within group (order by lt) as mediana,
           percentile_cont(0.9) within group (order by lt) as p90,
           avg(case when lt <= p_sla then 1.0 else 0 end) as sla
    from f group by canal having count(*) >= 5
),
por_dia as (
    select case extract(isodow from fecha_creacion)::int
             when 1 then 'Lun' when 2 then 'Mar' when 3 then 'Mié' when 4 then 'Jue'
             when 5 then 'Vie' when 6 then 'Sáb' else 'Dom' end as grupo,
           extract(isodow from fecha_creacion)::int as orden,
           count(*) as formalizadas,
           percentile_cont(0.5) within group (order by lt) as mediana,
           percentile_cont(0.9) within group (order by lt) as p90,
           avg(case when lt <= p_sla then 1.0 else 0 end) as sla
    from f group by 1, 2 having count(*) >= 5
),
heat as (
    select extract(isodow from fecha_creacion)::int as dia,
           extract(hour from fecha_creacion)::int   as hora,
           percentile_cont(0.5) within group (order by lt) as mediana
    from f
    where extract(hour from fecha_creacion) between 7 and 18
    group by 1, 2
),
ranking as (
    select case p_dimension
             when 'sucursal' then sa.sucursal
             when 'usuario' then sa.usuario_crea
             else sa.promotor end as grupo,
           count(*) as creadas,
           count(*) filter (where sa.resultado_final = 'EXITOSA') as formalizadas_tot,
           avg(case when sa.resultado_final = 'EXITOSA' then 1.0 else 0 end) as conversion,
           percentile_cont(0.5) within group (order by sa.lt) filter (where sa.lt is not null) as mediana,
           avg(case when sa.lt <= p_sla then 1.0 else 0 end) filter (where sa.lt is not null) as sla,
           count(sa.lt) as formalizadas
    from sol_all sa
    where case p_dimension
             when 'sucursal' then sa.sucursal
             when 'usuario' then sa.usuario_crea
             else sa.promotor end is not null
    group by 1 having count(sa.lt) >= 5
),
tendencia as (
    select date_trunc('month', fecha_creacion)::date as mes, resultado_final, count(*) as n
    from sol_all group by 1, 2
),
conv_mes as (
    select date_trunc('month', fecha_creacion)::date as mes,
           avg(case when resultado_final = 'EXITOSA' then 1.0 else 0 end) as conv
    from sol_all group by 1
),
-- Retrocesos: transición hacia un estado ya visitado (antes del corte), como en views/insights.py
ciclo_sol as (
    select ce.solicitud, ce.orden_estado, ce.estado
    from public.ciclo_estado ce
    join sol_all on sol_all.solicitud = ce.solicitud
    where ce.id_pais = p_pais and ce.post_corte = 0
),
ciclo_seq as (
    select solicitud, estado,
           lag(estado) over (partition by solicitud order by orden_estado) as desde,
           row_number() over (partition by solicitud, estado order by orden_estado) as veces_visto
    from ciclo_sol
),
retro as (
    select desde, estado, count(*) as veces, count(distinct solicitud) as solicitudes
    from ciclo_seq where veces_visto > 1 and desde is not null
    group by desde, estado order by veces desc limit 12
),
tot_conv as (select count(*) as n from sol_all)
select json_build_object(
  'n_formalizadas', (select n from f_stats),
  'pct_sin_retrocesos', (select round((n_sin::numeric / nullif(n,0)), 4) from f_stats),
  'costo_retroceso', (select round((med_con - med_sin)::numeric, 2) from f_stats),
  'tipo', (select json_agg(json_build_object('grupo',grupo,'formalizadas',formalizadas,'mediana',round(mediana::numeric,2),'p90',round(p90::numeric,2),'sla',round(sla::numeric,4)) order by mediana desc) from por_tipo),
  'canal', (select json_agg(json_build_object('grupo',grupo,'formalizadas',formalizadas,'mediana',round(mediana::numeric,2),'p90',round(p90::numeric,2),'sla',round(sla::numeric,4)) order by mediana desc) from por_canal),
  'dia', (select json_agg(json_build_object('grupo',grupo,'orden',orden,'formalizadas',formalizadas,'mediana',round(mediana::numeric,2),'p90',round(p90::numeric,2),'sla',round(sla::numeric,4)) order by orden) from por_dia),
  'heat', (select json_agg(json_build_object('dia',dia,'hora',hora,'mediana',round(mediana::numeric,2))) from heat),
  'box', (select json_build_object(
            'sin', json_build_object('n',(select n_sin from f_stats)),
            'con', json_build_object('n',(select n_con from f_stats))
          )),
  'ranking', (select json_agg(json_build_object('grupo',grupo,'creadas',creadas,'formalizadas',formalizadas,'conversion',round(conversion::numeric,4),'mediana',round(mediana::numeric,2),'sla',round(sla::numeric,4)) order by mediana desc) from ranking),
  'tendencia', (select json_agg(json_build_object('mes',mes,'resultado',resultado_final,'n',n) order by mes) from tendencia),
  'conversion_mes', (select json_agg(json_build_object('mes',mes,'conv',round(conv::numeric,4)) order by mes) from conv_mes),
  'retrocesos', (select json_agg(json_build_object('desde',desde,'hacia',estado,'veces',veces,'solicitudes',solicitudes)) from retro),
  'creadas', (select n from tot_conv)
);
$$;

grant execute on function public.insights(smallint, date, date, text[], text[], text[], text, numeric, text[]) to authenticated;
revoke execute on function public.insights(smallint, date, date, text[], text[], text[], text, numeric, text[]) from anon;

-- ===== 4) insights_distribucion (página Hallazgos) =====
drop function if exists public.insights_distribucion(smallint, date, date, text[], text[], text[]);
create or replace function public.insights_distribucion(
    p_pais smallint, p_desde date, p_hasta date,
    p_tipos text[] default null, p_canales text[] default null, p_resultados text[] default array['EXITOSA'],
    p_etapas text[] default null
)
returns json language sql stable as $$
with canal_usuario as (
    select u.usuario, coalesce(nullif(u.canal, ''), 'SIN CANAL') as canal
    from public.usuario_operativo u where u.id_pais = p_pais
),
f as (
    select s.leadtime_habil_formalizado as lt,
           case when s.estados_repetidos > 0 then 'con' else 'sin' end as grupo
    from public.solicitud s
    left join canal_usuario cu on cu.usuario = s.usuario_crea
    where s.id_pais = p_pais and s.leadtime_habil_formalizado is not null
      and s.fecha_creacion::date between p_desde and p_hasta
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_resultados is null or s.resultado_final = any(p_resultados))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
b as (
    select grupo, least(greatest(floor(lt / 4)::int, 0), 15) as tramo, count(*) as n
    from f group by 1, 2
)
select json_build_object(
  'tramos', coalesce((select json_agg(json_build_object('grupo', grupo, 'tramo', tramo, 'n', n) order by grupo, tramo) from b), '[]'::json),
  'n_sin', (select count(*) from f where grupo = 'sin'),
  'n_con', (select count(*) from f where grupo = 'con'),
  'med_sin', (select round((percentile_cont(0.5) within group (order by lt))::numeric, 2) from f where grupo = 'sin'),
  'med_con', (select round((percentile_cont(0.5) within group (order by lt))::numeric, 2) from f where grupo = 'con')
);
$$;
grant execute on function public.insights_distribucion(smallint, date, date, text[], text[], text[], text[]) to authenticated;
revoke execute on function public.insights_distribucion(smallint, date, date, text[], text[], text[], text[]) from anon;
alter function public.insights_distribucion(smallint, date, date, text[], text[], text[], text[]) set statement_timeout = '90s';

-- ===== 5) pendientes_generados (página Hallazgos) =====
drop function if exists public.pendientes_generados(smallint, date, date, text[], text[], text[]);
create or replace function public.pendientes_generados(
    p_pais smallint, p_desde date, p_hasta date,
    p_tipos text[] default null, p_canales text[] default null, p_resultados text[] default null,
    p_etapas text[] default null
)
returns json language sql stable as $$
with canal_usuario as (
    select u.usuario, coalesce(nullif(u.canal, ''), 'SIN CANAL') as canal
    from public.usuario_operativo u where u.id_pais = p_pais
),
s as (
    select s.solicitud
    from public.solicitud s
    left join canal_usuario cu on cu.usuario = s.usuario_crea
    where s.id_pais = p_pais
      and s.fecha_creacion::date between p_desde and p_hasta
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_resultados is null or s.resultado_final = any(p_resultados))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
p as (
    select ce.solicitud
    from public.ciclo_estado ce
    join s on s.solicitud = ce.solicitud
    where ce.id_pais = p_pais and upper(ce.estado) like 'PENDIENTE%'
)
select json_build_object(
  'veces', (select count(*) from p),
  'solicitudes_con', (select count(distinct solicitud) from p),
  'solicitudes_total', (select count(*) from s)
);
$$;
grant execute on function public.pendientes_generados(smallint, date, date, text[], text[], text[], text[]) to authenticated;
revoke execute on function public.pendientes_generados(smallint, date, date, text[], text[], text[], text[]) from anon;
alter function public.pendientes_generados(smallint, date, date, text[], text[], text[], text[]) set statement_timeout = '90s';

-- ===== 6) abiertas (página Abiertas) =====
drop function if exists public.abiertas(smallint, date, date, text[], text[], boolean, numeric);
create or replace function public.abiertas(
    p_pais     smallint,
    p_desde    date default null,
    p_hasta    date default null,
    p_tipos    text[] default null,
    p_canales  text[] default null,
    p_todo     boolean default false,
    p_sla      numeric default 24,
    p_etapas   text[] default null
)
returns json
language sql
stable
as $$
with canal_usuario as (
    select u.usuario, coalesce(nullif(u.canal, ''), 'SIN CANAL') as canal, u.rol
    from public.usuario_operativo u where u.id_pais = p_pais
),
base as (   -- todas las solicitudes del periodo (filtros de tipo, canal y categorización), para el denominador
    select s.solicitud, s.resultado_final
    from public.solicitud s
    left join canal_usuario cu on cu.usuario = s.usuario_crea
    where s.id_pais = p_pais
      and (p_todo or s.fecha_creacion::date between p_desde and p_hasta)
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
s as (
    select sol.solicitud, sol.resultado_final, sol.estado_final, sol.dias_sin_movimiento,
           sol.leadtime_habil_horas as hh, sol.fecha_creacion, sol.fecha_ultimo_mov, sol.estados_visitados,
           sol.tipo_solicitud, sol.promotor, coalesce(cu.canal, 'SIN CANAL') as canal,
           upper(coalesce(sol.estado_final, '')) as ef,
           (upper(coalesce(sol.estado_final, '')) ~ '(ANULAD|CANCELAD|DESIST|\mTUD\M|RECHAZ|DENEGAD|DESEMBOLSAD|CERRAD|FINALIZAD|DECLINAD|NO INTERES)') as terminal
    from public.solicitud sol
    left join canal_usuario cu on cu.usuario = sol.usuario_crea
    where sol.id_pais = p_pais
      and sol.resultado_final in ('EN_PROCESO', 'ESTANCADA', 'SOLO_UN_ESTADO')
      and (p_todo or sol.fecha_creacion::date between p_desde and p_hasta)
      and (p_tipos is null or sol.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_etapas is null or coalesce(nullif(trim(sol.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
ult as (    -- último movimiento de cada abierta: usuario y rol
    select distinct on (ce.solicitud) ce.solicitud, ce.usuario_modifica
    from public.ciclo_estado ce
    join s on s.solicitud = ce.solicitud
    where ce.id_pais = p_pais
    order by ce.solicitud, ce.orden_estado desc
),
lista as (
    select s.solicitud, s.resultado_final, s.estado_final, s.tipo_solicitud, s.canal, s.promotor,
           s.fecha_creacion, s.fecha_ultimo_mov, s.dias_sin_movimiento, s.hh,
           ult.usuario_modifica as ultimo_usuario,
           coalesce(cu2.rol, 'SIN CLASIFICAR') as ultimo_rol,
           s.terminal,
           (s.resultado_final <> 'EN_PROCESO' or s.terminal) as posible_error,
           array_remove(array[
               case when s.terminal then 'Estado final parece terminal: revisar clasificación' end,
               case when s.resultado_final = 'SOLO_UN_ESTADO' then 'Un solo estado: no avanzó desde la creación' end,
               case when s.resultado_final = 'ESTANCADA' then 'Estancada: 30+ días sin movimiento' end,
               case when s.resultado_final = 'EN_PROCESO' and s.hh > p_sla then 'Supera el SLA estando abierta' end,
               case when s.resultado_final = 'EN_PROCESO' and s.hh > 0.75 * p_sla and s.hh <= p_sla
                    then 'En riesgo: más del 75% del SLA' end
           ], null) as alertas
    from s
    left join ult on ult.solicitud = s.solicitud
    left join canal_usuario cu2 on cu2.usuario = ult.usuario_modifica
),
ef as (
    select estado_final, count(*) as solicitudes,
           percentile_cont(0.5) within group (order by dias_sin_movimiento) as dias_mediana,
           bool_or(terminal) as parece_terminal
    from s group by estado_final
)
select json_build_object(
    'total_base', (select count(*) from base),
    'abiertas', (select count(*) from s),
    'en_proceso', (select count(*) from s where resultado_final = 'EN_PROCESO'),
    'estancadas', (select count(*) from s where resultado_final = 'ESTANCADA'),
    'solo_un_estado', (select count(*) from s where resultado_final = 'SOLO_UN_ESTADO'),
    'terminal', (select count(*) from s where terminal),
    'en_proceso_sobre_sla', (select count(*) from s where resultado_final = 'EN_PROCESO' and hh > p_sla),
    'en_proceso_riesgo', (select count(*) from s where resultado_final = 'EN_PROCESO' and hh > 0.75 * p_sla and hh <= p_sla),
    'posibles_errores', (select count(*) from lista where posible_error),
    'sla', p_sla,
    'estados_finales', coalesce((select json_agg(json_build_object(
        'estado_final', estado_final, 'solicitudes', solicitudes,
        'dias_mediana', round(dias_mediana::numeric, 0), 'parece_terminal', parece_terminal)
        order by solicitudes desc) from ef), '[]'::json),
    'lista', coalesce((select json_agg(json_build_object(
        'solicitud', solicitud, 'resultado', resultado_final, 'estado_actual', estado_final,
        'alertas', array_to_string(alertas, ' · '), 'tipo', tipo_solicitud, 'canal', canal, 'promotor', promotor,
        'creacion', fecha_creacion, 'ultimo_mov', fecha_ultimo_mov, 'dias_sin_mov', dias_sin_movimiento,
        'hh_abierta', round(hh::numeric, 1), 'ultimo_usuario', ultimo_usuario, 'ultimo_rol', ultimo_rol,
        'posible_error', posible_error)
        order by posible_error desc, dias_sin_movimiento desc nulls last) from (select * from lista order by posible_error desc, dias_sin_movimiento desc nulls last limit 500) l), '[]'::json)
);
$$;

grant execute on function public.abiertas(smallint, date, date, text[], text[], boolean, numeric, text[]) to authenticated;
revoke execute on function public.abiertas(smallint, date, date, text[], text[], boolean, numeric, text[]) from anon;

-- ===== 7) abiertas_graficos (página Abiertas) =====
drop function if exists public.abiertas_graficos(smallint, date, date, text[], text[], boolean);
create or replace function public.abiertas_graficos(
    p_pais smallint, p_desde date default null, p_hasta date default null,
    p_tipos text[] default null, p_canales text[] default null, p_todo boolean default false,
    p_etapas text[] default null
)
returns json language sql stable as $$
with canal_usuario as (
    select u.usuario, coalesce(nullif(u.canal, ''), 'SIN CANAL') as canal
    from public.usuario_operativo u where u.id_pais = p_pais
),
s as (
    select sol.estado_final, sol.resultado_final, sol.dias_sin_movimiento
    from public.solicitud sol
    left join canal_usuario cu on cu.usuario = sol.usuario_crea
    where sol.id_pais = p_pais
      and sol.resultado_final in ('EN_PROCESO', 'ESTANCADA', 'SOLO_UN_ESTADO')
      and (p_todo or sol.fecha_creacion::date between p_desde and p_hasta)
      and (p_tipos is null or sol.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_etapas is null or coalesce(nullif(trim(sol.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
)
select json_build_object(
  'por_estado', coalesce((select json_agg(json_build_object('estado', estado_final, 'resultado', resultado_final, 'n', n)
                 order by n desc) from (select estado_final, resultado_final, count(*) n from s group by 1, 2) x), '[]'::json),
  'dias', coalesce((select json_agg(json_build_object('tramo', tramo, 'n', n) order by orden) from (
            select case when dias_sin_movimiento <= 2 then '0–2' when dias_sin_movimiento <= 7 then '3–7'
                        when dias_sin_movimiento <= 15 then '8–15' when dias_sin_movimiento <= 29 then '16–29'
                        else '30+' end as tramo,
                   case when dias_sin_movimiento <= 2 then 1 when dias_sin_movimiento <= 7 then 2
                        when dias_sin_movimiento <= 15 then 3 when dias_sin_movimiento <= 29 then 4 else 5 end as orden,
                   count(*) as n
            from s where dias_sin_movimiento is not null and resultado_final in ('EN_PROCESO', 'ESTANCADA')
            group by 1, 2) d), '[]'::json)
);
$$;
grant execute on function public.abiertas_graficos(smallint, date, date, text[], text[], boolean, text[]) to authenticated;
revoke execute on function public.abiertas_graficos(smallint, date, date, text[], text[], boolean, text[]) from anon;

-- ===== 8) equipo (página Equipo, pestañas de productividad y respuesta) =====
drop function if exists public.equipo(smallint, date, date, text[], text[], text[], text[], text[], text, boolean, text, text[], boolean);

create or replace function public.equipo(
    p_pais          smallint,
    p_desde         date,
    p_hasta         date,
    p_tipos         text[]  default null,
    p_canales       text[]  default null,
    p_resultados    text[]  default array['EXITOSA'],
    p_roles         text[]  default null,        -- roles de productividad (null = por defecto)
    p_roles_resp    text[]  default null,        -- roles de respuesta el mismo día (null = por defecto)
    p_asig          text    default 'atiende',   -- 'atiende' | 'dejo'
    p_habil         boolean default true,        -- true = criterio hábil, false = calendario
    p_dim           text    default 'estado',    -- 'estado' | 'usuario' | 'rol'
    p_roles_dac     text[]  default array['DAC'],
    p_sin_pend      boolean default false,       -- true = excluye las estadías en PENDIENTES
    p_etapas        text[]  default null         -- categorización de la bitácora (null = todas)
)
returns json
language sql
stable
as $$
with cal as (
    select d::date as dia,
           case when extract(isodow from d) = 7 or a.fecha is not null then 0
                when extract(isodow from d) = 6 then 14400
                else 32400 end as seg
    from generate_series('2026-01-01'::timestamp, '2030-12-31'::timestamp, interval '1 day') d
    left join public.asueto a on a.id_pais = p_pais and a.fecha = d::date
),
calc as (
    select dia, seg,
           sum(seg) over (order by dia rows unbounded preceding) - seg as acum,
           sum(case when seg > 0 then 1 else 0 end) over (order by dia rows unbounded preceding) as nhab
    from cal
),
roles as (
    select usuario, rol, activo from public.usuario_operativo where id_pais = p_pais
),
s_todas as (
    select s.solicitud, s.resultado_final, s.leadtime_habil_formalizado as lt
    from public.solicitud s
    left join public.usuario_operativo u on u.id_pais = s.id_pais and u.usuario = s.usuario_crea
    where s.id_pais = p_pais
      and s.fecha_creacion::date between p_desde and p_hasta
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(nullif(u.canal, ''), 'SIN CANAL') = any(p_canales))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
s_form as (
    select solicitud, resultado_final, lt from s_todas where p_resultados is null or resultado_final = any(p_resultados)
),
cb as (
    select ce.solicitud, ce.orden_estado, ce.id_movimiento, ce.estado, ce.fecha_hora, ce.fecha_salida,
           ce.horas_habiles, ce.post_corte, ce.usuario_modifica as usuario,
           coalesce(r.rol, 'SIN CLASIFICAR') as rol, coalesce(r.activo, true) as activo,
           lead(ce.usuario_modifica) over (partition by ce.solicitud order by ce.orden_estado) as usuario_sale,
           lead(coalesce(r.rol, 'SIN CLASIFICAR')) over (partition by ce.solicitud order by ce.orden_estado) as rol_sale
    from public.ciclo_estado ce
    join s_todas st on st.solicitud = ce.solicitud
    left join roles r on r.usuario = ce.usuario_modifica
    where ce.id_pais = p_pais
),
tocada as (
    select solicitud, bool_or(rol = any(p_roles_dac)) as tocada from cb group by solicitud
),
-- ===== Productividad =====
prod as (
    select cb.solicitud, cb.usuario, cb.rol from cb
    where cb.post_corte = 0 and cb.usuario is not null and cb.activo
      and cb.solicitud in (select solicitud from s_form)
),
roles_prod as (select distinct rol from prod),
sel_prod as (
    select rol from roles_prod
    where (p_roles is not null and rol = any(p_roles))
       or (p_roles is null and rol not in ('SIN CLASIFICAR', 'JEFATURA', 'JEFATURA DAC')
           and rol <> all(p_roles_dac))
),
sel_prod_final as (
    select rol from sel_prod
    union all select rol from roles_prod where not exists (select 1 from sel_prod) and p_roles is null
),
dh as (
    select greatest(coalesce(sum(seg), 0)::numeric / 32400, 1) as dias
    from calc where dia between p_desde and p_hasta
),
prod_u as (
    select p.usuario, count(distinct p.solicitud) as solicitudes
    from prod p where p.rol in (select rol from sel_prod_final)
    group by p.usuario
),
-- ===== Respuesta el mismo día =====
resp_base as (
    select cb.solicitud, cb.estado, cb.fecha_hora, cb.fecha_salida, cb.post_corte, cb.id_movimiento,
           cb.rol, cb.usuario, cb.horas_habiles,
           (upper(cb.estado) like 'PENDIENTE%') as es_pend,
           case when p_asig = 'atiende' and cb.fecha_salida is not null then cb.rol_sale else cb.rol end as rol_r,
           case when p_asig = 'atiende' and cb.fecha_salida is not null then cb.usuario_sale else cb.usuario end as usuario_r
    from cb where cb.post_corte = 0
),
resp_dias as (
    select rb.*,
           case when p_habil then
             greatest(
               (cb_n.nhab - ca.nhab) - case when (ca.seg = 0 or rb.fecha_hora >= (ca.dia + interval '8 hours' + make_interval(secs => ca.seg))) then 1 else 0 end,
               0)
           else greatest((rb.fecha_salida::date - rb.fecha_hora::date), 0) end as dias
    from resp_base rb
    left join calc ca on ca.dia = rb.fecha_hora::date
    left join calc cb_n on cb_n.dia = rb.fecha_salida::date
    where rb.fecha_salida is null or rb.fecha_salida >= rb.fecha_hora
),
roles_resp as (select distinct rol_r from resp_dias where fecha_salida is not null and rol_r is not null),
sel_resp as (
    select rol_r from roles_resp
    where (p_roles_resp is not null and rol_r = any(p_roles_resp))
       or (p_roles_resp is null and rol_r = any(p_roles_dac))
),
e0 as (   -- estadías de los roles elegidos, con y sin PENDIENTES
    select * from resp_dias
    where (case when (select count(*) from sel_resp) > 0 then rol_r in (select rol_r from sel_resp) else true end)
),
e as (select * from e0 where not (p_sin_pend and es_pend)),
cerr as (select * from e where fecha_salida is not null),
pend as (select * from e where fecha_salida is null),
cerr_k as (
    select (case p_dim when 'usuario' then usuario_r when 'rol' then rol_r else estado end) as clave,
           solicitud, dias, (dias = 0) as mismo
    from cerr
),
t_grupo as (
    select clave, count(*) as estadias, count(distinct solicitud) as solicitudes,
           sum(case when mismo then 1 else 0 end) as mismo,
           percentile_cont(0.5) within group (order by dias::numeric) as mediana_dias
    from cerr_k group by clave
),
pend_k as (
    select (case p_dim when 'usuario' then usuario_r when 'rol' then rol_r else estado end) as clave, count(*) as n
    from pend group by 1
),
t_final as (
    select g.clave, g.solicitudes, g.estadias, g.mismo, g.estadias - g.mismo as cambio,
           round((g.mismo::numeric / nullif(g.estadias, 0)), 4) as pct_mismo,
           round(((g.estadias - g.mismo)::numeric / nullif(g.estadias, 0)), 4) as pct_cambio,
           round(g.mediana_dias::numeric, 0) as mediana_dias,
           coalesce(p.n, 0) as pendientes
    from t_grupo g left join pend_k p on p.clave = g.clave
),
dist as (
    select case when dias = 0 then 'Mismo día' when dias = 1 then '1 día' when dias = 2 then '2 días' else '3 o más' end as tramo,
           case when dias = 0 then 1 when dias = 1 then 2 when dias = 2 then 3 else 4 end as orden,
           count(*) as n
    from cerr group by 1, 2
),
comp as (   -- comparación con y sin PENDIENTES (estadías cerradas de los roles elegidos)
    select v.version,
           count(*) as estadias,
           round(avg(case when x.dias = 0 then 1.0 else 0 end)::numeric, 4) as pct_mismo,
           round((percentile_cont(0.5) within group (order by x.dias::numeric))::numeric, 1) as mediana_dias,
           round(avg(x.horas_habiles)::numeric, 2) as horas_prom,
           round(sum(x.horas_habiles)::numeric, 1) as horas
    from (values ('con'), ('sin')) v(version)
    join e0 x on x.fecha_salida is not null and (v.version = 'con' or not x.es_pend)
    group by v.version
)
select json_build_object(
  'dias_habiles', (select round(dias::numeric, 1) from dh),
  'prod_personas', (select count(*) from prod_u),
  'prod_promedio_dia', (select round(avg(solicitudes / (select dias from dh))::numeric, 2) from prod_u),
  'prod_mediana', (select percentile_cont(0.5) within group (order by solicitudes) from prod_u),
  'prod_roles', coalesce((select json_agg(rol order by rol) from roles_prod), '[]'::json),
  'prod_roles_sel', coalesce((select json_agg(rol) from sel_prod_final), '[]'::json),
  'prod_usuarios', coalesce((select json_agg(json_build_object('usuario', usuario, 'solicitudes', solicitudes,
        'por_dia', round((solicitudes / (select dias from dh))::numeric, 2)) order by solicitudes desc) from prod_u), '[]'::json),
  'dac_solicitudes_con', (select count(*) from s_todas st join tocada t on t.solicitud = st.solicitud where t.tocada),
  'dac_solicitudes_total', (select count(*) from s_todas),
  'dac_dif_medianas', (select round((
        percentile_cont(0.5) within group (order by lt) filter (where solicitud in (select solicitud from tocada where tocada) and lt is not null)
      - percentile_cont(0.5) within group (order by lt) filter (where solicitud in (select solicitud from tocada where not tocada) and lt is not null))::numeric, 1) from s_form),
  'dac_conv_con', (select round(avg(case when st.resultado_final = 'EXITOSA' then 1.0 else 0 end)::numeric, 4) from s_todas st join tocada t on t.solicitud = st.solicitud where t.tocada),
  'dac_conv_sin', (select round(avg(case when st.resultado_final = 'EXITOSA' then 1.0 else 0 end)::numeric, 4) from s_todas st join tocada t on t.solicitud = st.solicitud where not t.tocada),
  'dac_horas_pct', (select round((sum(horas_habiles) filter (where rol = any(p_roles_dac)) / nullif(sum(horas_habiles), 0))::numeric, 4) from cb where post_corte = 0),
  'dac_usuarios', coalesce((select json_agg(json_build_object('usuario', usuario, 'solicitudes', solicitudes,
        'movimientos', movimientos, 'horas', round(horas::numeric, 1)) order by movimientos desc) from (
        select usuario, count(distinct solicitud) as solicitudes, count(*) as movimientos, sum(horas_habiles) as horas
        from cb where post_corte = 0 and rol = any(p_roles_dac) and usuario is not null group by usuario) x), '[]'::json),
  'resp_roles', coalesce((select json_agg(rol_r order by rol_r) from roles_resp), '[]'::json),
  'resp_roles_sel', coalesce((select json_agg(rol_r) from sel_resp), '[]'::json),
  'resp_cerradas', (select count(*) from cerr),
  'resp_mismo', (select round(avg(case when dias = 0 then 1.0 else 0 end)::numeric, 4) from cerr),
  'resp_cambio', (select round(avg(case when dias > 0 then 1.0 else 0 end)::numeric, 4) from cerr),
  'resp_pendientes', (select count(*) from pend),
  'resp_solicitudes_mismo', (select round(avg(case when todos then 1.0 else 0 end)::numeric, 4) from (
        select solicitud, bool_and(dias = 0) as todos from cerr group by solicitud) z),
  'resp_tabla', coalesce((select json_agg(json_build_object('clave', clave, 'solicitudes', solicitudes,
        'estadias', estadias, 'mismo', mismo, 'pct_mismo', pct_mismo, 'cambio', cambio, 'pct_cambio', pct_cambio,
        'mediana_dias', mediana_dias, 'pendientes', pendientes) order by estadias desc) from t_final), '[]'::json),
  'resp_distribucion', coalesce((select json_agg(json_build_object('tramo', tramo, 'n', n) order by orden) from dist), '[]'::json),
  'pend_comp', json_build_object(
        'con', (select json_build_object('estadias', estadias, 'pct_mismo', pct_mismo, 'mediana_dias', mediana_dias, 'horas_prom', horas_prom, 'horas', horas) from comp where version = 'con'),
        'sin', (select json_build_object('estadias', estadias, 'pct_mismo', pct_mismo, 'mediana_dias', mediana_dias, 'horas_prom', horas_prom, 'horas', horas) from comp where version = 'sin'),
        'estadias_pend', (select count(*) from e0 where es_pend and fecha_salida is not null),
        'horas_pend', (select round(coalesce(sum(horas_habiles), 0)::numeric, 1) from e0 where es_pend and fecha_salida is not null))
);
$$;

grant execute on function public.equipo(smallint, date, date, text[], text[], text[], text[], text[], text, boolean, text, text[], boolean, text[]) to authenticated;
revoke execute on function public.equipo(smallint, date, date, text[], text[], text[], text[], text[], text, boolean, text, text[], boolean, text[]) from anon;
alter function public.equipo(smallint, date, date, text[], text[], text[], text[], text[], text, boolean, text, text[], boolean, text[]) set statement_timeout = '90s';

-- ===== 9) equipo_dac (página Equipo y DAC) =====
drop function if exists public.equipo_dac(smallint, date, date, boolean, text[], text, text[], text[], boolean);

create or replace function public.equipo_dac(
    p_pais           smallint,
    p_desde          date,
    p_hasta          date,
    p_solo_analistas boolean default false,
    p_asociados      text[]  default array['DAC', 'JEFATURA DAC', 'OTRO'],
    p_pend           text    default 'hasta_uno',
    p_tipos          text[]  default null,   -- tipo de solicitud (null = todos)
    p_canales        text[]  default null,   -- canal del usuario que mueve (null = todos)
    p_verif          boolean default false,  -- true = contar VERIFICADOR MOTORIZADO en Todo el DAC; en Solo analistas siempre se excluye
    p_etapas         text[]  default null    -- categorización de la bitácora (null = todas)
)
returns json
language sql
stable
security invoker
set statement_timeout = '90s'
as $$
with s as (
    select s.solicitud, s.resultado_final, s.fecha_creacion, s.fecha_fin_ciclo
    from public.solicitud s
    where s.id_pais = p_pais
      and s.fecha_creacion::date between p_desde and p_hasta
      and coalesce(s.estado_final, '') not ilike '%PRUEBA%'
      and coalesce(s.tipo_solicitud, '') not ilike '%PRUEBA%'
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
pc as (   -- veces que cada solicitud pasó por PENDIENTES
    select ce.solicitud, count(*) filter (where upper(ce.estado) like 'PENDIENTE%') as pend_veces
    from public.ciclo_estado ce
    where ce.id_pais = p_pais and ce.solicitud in (select solicitud from s)
    group by ce.solicitud
),
sb as (   -- solicitudes del periodo con su número de pasos por PENDIENTES
    select s.*, coalesce(pc.pend_veces, 0) as pend_veces
    from s left join pc on pc.solicitud = s.solicitud
),
ce_b as (   -- movimientos antes de formalización
    select c.solicitud, c.id_movimiento, c.orden_estado, c.estado, c.clase_estado, c.fecha_hora, c.horas_habiles,
           c.usuario_modifica as usuario, coalesce(u.rol, 'SIN CLASIFICAR') as rol
    from public.ciclo_estado c
    join sb on sb.solicitud = c.solicitud
    left join public.usuario_operativo u on u.id_pais = c.id_pais and u.usuario = c.usuario_modifica
    where c.id_pais = p_pais and c.post_corte = 0 and c.usuario_modifica is not null
      and (p_canales is null or coalesce(nullif(u.canal, ''), 'SIN CANAL') = any(p_canales))
),
tocadas_b as (   -- solicitudes que tocó el equipo elegido (antes del filtro de PENDIENTES)
    select distinct solicitud from ce_b
    where rol = any(case when p_solo_analistas then array['DAC'] else p_asociados end)
),
grupos_pend as (   -- desglose por PENDIENTES de las solicitudes que tocó el equipo elegido
    select case when pend_veces = 0 then 'Sin pendientes'
                when pend_veces = 1 then 'Con 1 pendiente'
                else 'Con 2 o más' end as grupo,
           case when pend_veces = 0 then 0 when pend_veces = 1 then 1 else 2 end as orden,
           count(*) as n
    from sb where solicitud in (select solicitud from tocadas_b)
    group by 1, 2
),
sf as (   -- base del análisis según el filtro de PENDIENTES elegido
    select sb.* from sb
    where case p_pend
            when 'todas' then true
            when 'sin' then pend_veces = 0
            when 'una' then pend_veces = 1
            when 'dos_o_mas' then pend_veces >= 2
            else pend_veces <= 1
          end
),
dac as (   -- movimientos del equipo elegido dentro de la base
    select ce_b.* from ce_b
    join sf on sf.solicitud = ce_b.solicitud
    where ce_b.rol = any(case when p_solo_analistas then array['DAC'] else p_asociados end)
      and ((p_verif and not p_solo_analistas) or upper(ce_b.estado) not like 'VERIFICADOR MOTORIZADO%')
),
tocadas as (select distinct solicitud from dac),
sd as (select sf.* from sf where sf.solicitud in (select solicitud from tocadas)),
ce as (select * from ce_b where solicitud in (select solicitud from sd)),
-- ===== Resultados (lógica del resultado final) =====
resultados as (
    select count(*) as total,
           count(*) filter (where resultado_final = 'EXITOSA') as aprobadas,
           count(*) filter (where resultado_final = 'RECHAZADA') as rechazadas,
           count(*) filter (where resultado_final = 'RECHAZADA' and solicitud in (select solicitud from ce where upper(estado) like '%RECEP%')) as rech_recepcion,
           count(*) filter (where resultado_final = 'DESERCION') as desercion,
           count(*) filter (where resultado_final not in ('EXITOSA', 'RECHAZADA', 'DESERCION')) as en_proceso
    from sd
),
-- ===== Lead time =====
asig as (
    select solicitud, min(fecha_hora) as t_asig from ce where upper(estado) like '%POR ASIGNAR%ANALISTA%' group by solicitud
),
lt as (
    select sd.solicitud,
           extract(epoch from (sd.fecha_fin_ciclo - sd.fecha_creacion)) / 86400.0 as dias_creacion,
           extract(epoch from (sd.fecha_fin_ciclo - a.t_asig)) / 86400.0 as dias_asignacion,
           (select coalesce(sum(c.horas_habiles), 0) from ce c where c.solicitud = sd.solicitud and c.fecha_hora >= a.t_asig) as hh_asignacion
    from sd left join asig a on a.solicitud = sd.solicitud
    where sd.fecha_fin_ciclo is not null
),
lt_resumen as (
    select count(*) as n,
           avg(dias_creacion) as promedio_creacion,
           avg(dias_asignacion) as promedio_asignacion,
           avg(hh_asignacion) as promedio_hh_asignacion
    from lt
),
lt_sol as (   -- HH por solicitud de cada analista: suma de sus estadías, sin PENDIENTE ni estados de aprobación/expediente
    select usuario, rol, solicitud, sum(horas_habiles) as hh from dac
    where upper(estado) not like 'PENDIENTE%'
      and upper(trim(estado)) not in ('APROBADO', 'APROBADO INFORMA', 'FORMALIZADO', 'EXPEDIENTE COMPLETO', 'EXPEDIENTE INCOMPLETO', 'PRE ANALISIS')
    group by usuario, rol, solicitud
),
lt_persona as (
    select d.usuario, d.rol, count(*) as estadias, count(distinct d.solicitud) as solicitudes,
           round(avg(d.horas_habiles)::numeric, 1) as promedio_hh,
           round(sum(d.horas_habiles)::numeric, 1) as horas,
           -- promedio por solicitud del analista (suma de sus estadías válidas, HH hábiles), solo solicitudes con HH > 0
           (select round(avg(s.hh) filter (where s.hh > 0)::numeric, 2) from lt_sol s
             where s.usuario = d.usuario and s.rol = d.rol) as promedio_hh_sin_pend
    from dac d group by d.usuario, d.rol
),
-- ===== Flujo de ingreso al equipo =====
ingreso as (select solicitud, min(fecha_hora) as t from dac group by solicitud),
flujo_dia as (select extract(day from t)::int as dia, count(*) as n from ingreso group by 1),
flujo_hora as (select extract(hour from t)::int as hora, count(*) as n from ingreso group by 1),
flujo_dia_hora as (select extract(day from t)::int as dia, extract(hour from t)::int as hora, count(*) as n from ingreso group by 1, 2),
-- ===== Productividad y capacidad =====
dias_habiles as (   -- días hábiles equivalentes: L-V = 1, sábado = 4 HH de 9 (0.44), domingo y asuetos = 0; igual que la página general
    select greatest(coalesce(sum(case when extract(isodow from d) = 7 or a.fecha is not null then 0
                                     when extract(isodow from d) = 6 then 14400
                                     else 32400 end)::numeric / 32400, 0), 1) as n
    from generate_series(p_desde::timestamp, p_hasta::timestamp, interval '1 day') d
    left join public.asueto a on a.id_pais = p_pais and a.fecha = d::date
),
optimo_ciclo as (   -- HH del ciclo DAC de cada solicitud: suma de sus estadías del equipo, sin estados que no son del analista
    select solicitud, sum(horas_habiles) as hh_ciclo from dac
    where upper(estado) not like 'PENDIENTE%'
      and upper(trim(estado)) not in ('APROBADO', 'APROBADO INFORMA', 'FORMALIZADO', 'EXPEDIENTE COMPLETO', 'EXPEDIENTE INCOMPLETO', 'PRE ANALISIS')
    group by solicitud
),
optimo_hh as (   -- tiempo óptimo: promedio del ciclo DAC por solicitud (solo ciclos con HH > 0)
    select avg(hh_ciclo) as hh from optimo_ciclo
    where hh_ciclo > 0
),
prod_persona as (
    select d.usuario, d.rol, count(distinct d.solicitud) as solicitudes,
           round((count(distinct d.solicitud)::numeric / greatest((select n from dias_habiles), 1)), 2) as por_dia,
           -- teórico diario: 9 HH ÷ tiempo óptimo (solicitudes por día hábil); solo aplica a analistas DAC
           case when d.rol = 'DAC' then round((9 / nullif((select hh from optimo_hh), 0))::numeric, 2) end as teorico,
           (select l.promedio_hh_sin_pend from lt_persona l where l.usuario = d.usuario and l.rol = d.rol) as hh_sin_pend
    from dac d group by d.usuario, d.rol
),
max_dia as (
    select usuario, fecha_hora::date as dia, count(distinct solicitud) as n from dac group by 1, 2
),
-- ===== Asesores: pendientes generados y rechazos (cualquier rol, dentro de la base) =====
ases as (
    select c.usuario, c.rol,
           count(distinct c.solicitud) as solicitudes,
           count(*) filter (where upper(c.estado) like 'PENDIENTE%') as pendientes,
           count(*) filter (where c.clase_estado = 'RECHAZADA' and upper(c.estado) like '%RECEP%') as rech_recepcion,
           count(*) filter (where c.clase_estado = 'RECHAZADA' and upper(c.estado) not like '%RECEP%') as rech_analista
    from ce_b c
    join sf on sf.solicitud = c.solicitud
    group by c.usuario, c.rol
)
select json_build_object(
  'dias_habiles', (select round(n, 1) from dias_habiles),
  'resultados', (select json_build_object('total', total, 'aprobadas', aprobadas, 'rechazadas', rechazadas,
        'rech_recepcion', rech_recepcion, 'desercion', desercion, 'en_proceso', en_proceso) from resultados),
  'lead_time', (select json_build_object('n', n, 'promedio_creacion_dias', round(promedio_creacion::numeric, 1),
        'promedio_asignacion_dias', round(promedio_asignacion::numeric, 1), 'promedio_hh_asignacion', round(promedio_hh_asignacion::numeric, 1)) from lt_resumen),
  'persona_lt', coalesce((select json_agg(json_build_object('usuario', usuario, 'rol', rol, 'estadias', estadias,
        'solicitudes', solicitudes, 'promedio_hh', promedio_hh, 'horas', horas, 'promedio_hh_sin_pend', promedio_hh_sin_pend) order by horas desc) from lt_persona), '[]'::json),
  'flujo_dia', coalesce((select json_agg(json_build_object('dia', dia, 'n', n) order by dia) from flujo_dia), '[]'::json),
  'flujo_hora', coalesce((select json_agg(json_build_object('hora', hora, 'n', n) order by hora) from flujo_hora), '[]'::json),
  'flujo_dia_hora', coalesce((select json_agg(json_build_object('dia', dia, 'hora', hora, 'n', n)) from flujo_dia_hora), '[]'::json),
  'productividad', coalesce((select json_agg(json_build_object('usuario', usuario, 'rol', rol, 'solicitudes', solicitudes,
        'por_dia', por_dia, 'teorico', teorico,
        'diferencia', case when teorico is not null then round((por_dia - teorico)::numeric, 2) end,
        'hh_sin_pend', hh_sin_pend) order by solicitudes desc) from prod_persona), '[]'::json),
  'asesores', coalesce((select json_agg(json_build_object('usuario', usuario, 'rol', rol, 'solicitudes', solicitudes,
        'pendientes', pendientes,
        'pend_por_solicitud', round((pendientes::numeric / nullif(solicitudes, 0)), 2),
        'rech_recepcion', rech_recepcion,
        'rech_recepcion_pct', round((rech_recepcion::numeric / nullif(solicitudes, 0)), 4),
        'rech_analista', rech_analista,
        'rech_analista_pct', round((rech_analista::numeric / nullif(solicitudes, 0)), 4)
      ) order by (pendientes::numeric / nullif(solicitudes, 0)) desc nulls last) from ases), '[]'::json),
  'capacidad', json_build_object(
        'hh_promedio_estadia', (select round(hh::numeric, 2) from optimo_hh),
        'minutos_optimos', (select round((hh * 60)::numeric, 1) from optimo_hh),
        'max_teorico_dia', (select round((9 / nullif(hh, 0))::numeric, 2) from optimo_hh),
        'max_observado_dia', (select coalesce(max(n), 0) from max_dia)),
  'pendientes', coalesce((select json_agg(json_build_object('grupo', grupo, 'orden', orden, 'n', n) order by orden) from grupos_pend), '[]'::json)
);
$$;

grant execute on function public.equipo_dac(smallint, date, date, boolean, text[], text, text[], text[], boolean, text[]) to authenticated;
revoke execute on function public.equipo_dac(smallint, date, date, boolean, text[], text, text[], text[], boolean, text[]) from anon;

notify pgrst, 'reload schema';
