-- 0029_equipo_plpgsql.sql
-- equipo tardaba ~27 s para un mes en Nicaragua, aunque la misma consulta con valores fijos tarda ~4 s.
-- Causa: dentro de una función SQL los parámetros se planifican como marcadores y el planificador
-- elige un plan malo. Aquí la función es plpgsql: arma la consulta con los valores reales y la ejecuta,
-- así cada llamada planifica con sus valores. Misma firma y mismos resultados que la 0026.
-- Los valores se insertan con quote_nullable (no hay concatenación directa de texto de usuario).

drop function if exists public.equipo(smallint, date, date, text[], text[], text[], text[], text[], text, boolean, text, text[], boolean, text[]);

create or replace function public.equipo(
    p_pais          smallint,
    p_desde         date,
    p_hasta         date,
    p_tipos         text[]  default null,
    p_canales       text[]  default null,
    p_resultados    text[]  default array['EXITOSA'],
    p_roles         text[]  default null,
    p_roles_resp    text[]  default null,
    p_asig          text    default 'atiende',
    p_habil         boolean default true,
    p_dim           text    default 'estado',
    p_roles_dac     text[]  default array['DAC'],
    p_sin_pend      boolean default false,
    p_etapas        text[]  default null
)
returns json
language plpgsql
stable
set statement_timeout = '90s'
as $fn$
declare
  q   text;
  res json;
begin
  q := $q$
with cal as (
    select d::date as dia,
           case when extract(isodow from d) = 7 or a.fecha is not null then 0
                when extract(isodow from d) = 6 then 14400
                else 32400 end as seg
    from generate_series('2026-01-01'::timestamp, '2030-12-31'::timestamp, interval '1 day') d
    left join public.asueto a on a.id_pais = @PAIS@::smallint and a.fecha = d::date
),
calc as (
    select dia, seg,
           sum(seg) over (order by dia rows unbounded preceding) - seg as acum,
           sum(case when seg > 0 then 1 else 0 end) over (order by dia rows unbounded preceding) as nhab
    from cal
),
roles as (
    select usuario, rol, activo from public.usuario_operativo where id_pais = @PAIS@::smallint
),
s_todas as (
    select s.solicitud, s.resultado_final, s.leadtime_habil_formalizado as lt
    from public.solicitud s
    left join public.usuario_operativo u on u.id_pais = s.id_pais and u.usuario = s.usuario_crea
    where s.id_pais = @PAIS@::smallint
      and s.fecha_creacion::date between @DESDE@::date and @HASTA@::date
      and (@TIPOS@::text[] is null or s.tipo_solicitud = any(@TIPOS@::text[]))
      and (@CANALES@::text[] is null or coalesce(nullif(u.canal, ''), 'SIN CANAL') = any(@CANALES@::text[]))
      and (@ETAPAS@::text[] is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(@ETAPAS@::text[]))
),
s_form as (
    select solicitud, resultado_final, lt from s_todas
    where @RESULTADOS@::text[] is null or resultado_final = any(@RESULTADOS@::text[])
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
    where ce.id_pais = @PAIS@::smallint
),
tocada as (
    select solicitud, bool_or(rol = any(@ROLES_DAC@::text[])) as tocada from cb group by solicitud
),
prod as (
    select cb.solicitud, cb.usuario, cb.rol from cb
    where cb.post_corte = 0 and cb.usuario is not null and cb.activo
      and cb.solicitud in (select solicitud from s_form)
),
roles_prod as (select distinct rol from prod),
sel_prod as (
    select rol from roles_prod
    where (@ROLES@::text[] is not null and rol = any(@ROLES@::text[]))
       or (@ROLES@::text[] is null and rol not in ('SIN CLASIFICAR', 'JEFATURA', 'JEFATURA DAC')
           and rol <> all(@ROLES_DAC@::text[]))
),
sel_prod_final as (
    select rol from sel_prod
    union all select rol from roles_prod where not exists (select 1 from sel_prod) and @ROLES@::text[] is null
),
dh as (
    select greatest(coalesce(sum(seg), 0)::numeric / 32400, 1) as dias
    from calc where dia between @DESDE@::date and @HASTA@::date
),
prod_u as (
    select p.usuario, count(distinct p.solicitud) as solicitudes
    from prod p where p.rol in (select rol from sel_prod_final)
    group by p.usuario
),
resp_base as (
    select cb.solicitud, cb.estado, cb.fecha_hora, cb.fecha_salida, cb.post_corte, cb.id_movimiento,
           cb.rol, cb.usuario, cb.horas_habiles,
           (upper(cb.estado) like 'PENDIENTE%') as es_pend,
           case when @ASIG@::text = 'atiende' and cb.fecha_salida is not null then cb.rol_sale else cb.rol end as rol_r,
           case when @ASIG@::text = 'atiende' and cb.fecha_salida is not null then cb.usuario_sale else cb.usuario end as usuario_r
    from cb where cb.post_corte = 0
),
resp_dias as (
    select rb.*,
           case when @HABIL@::boolean then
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
    where (@ROLES_RESP@::text[] is not null and rol_r = any(@ROLES_RESP@::text[]))
       or (@ROLES_RESP@::text[] is null and rol_r = any(@ROLES_DAC@::text[]))
),
e0 as (
    select * from resp_dias
    where (case when (select count(*) from sel_resp) > 0 then rol_r in (select rol_r from sel_resp) else true end)
),
e as (select * from e0 where not (@SIN_PEND@::boolean and es_pend)),
cerr as (select * from e where fecha_salida is not null),
pend as (select * from e where fecha_salida is null),
cerr_k as (
    select (case @DIM@::text when 'usuario' then usuario_r when 'rol' then rol_r else estado end) as clave,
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
    select (case @DIM@::text when 'usuario' then usuario_r when 'rol' then rol_r else estado end) as clave, count(*) as n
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
comp as (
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
  'dac_horas_pct', (select round((sum(horas_habiles) filter (where rol = any(@ROLES_DAC@::text[])) / nullif(sum(horas_habiles), 0))::numeric, 4) from cb where post_corte = 0),
  'dac_usuarios', coalesce((select json_agg(json_build_object('usuario', usuario, 'solicitudes', solicitudes,
        'movimientos', movimientos, 'horas', round(horas::numeric, 1)) order by movimientos desc) from (
        select usuario, count(distinct solicitud) as solicitudes, count(*) as movimientos, sum(horas_habiles) as horas
        from cb where post_corte = 0 and rol = any(@ROLES_DAC@::text[]) and usuario is not null group by usuario) x), '[]'::json),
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
)
$q$;

  -- Valores como literales seguros (quote_nullable escapa comillas); ningún valor se pega sin escapar
  q := replace(q, '@PAIS@', quote_nullable(p_pais::text));
  q := replace(q, '@DESDE@', quote_nullable(p_desde::text));
  q := replace(q, '@HASTA@', quote_nullable(p_hasta::text));
  q := replace(q, '@TIPOS@', quote_nullable(p_tipos::text));
  q := replace(q, '@CANALES@', quote_nullable(p_canales::text));
  q := replace(q, '@ETAPAS@', quote_nullable(p_etapas::text));
  q := replace(q, '@RESULTADOS@', quote_nullable(p_resultados::text));
  q := replace(q, '@ROLES_DAC@', quote_nullable(p_roles_dac::text));
  q := replace(q, '@ROLES_RESP@', quote_nullable(p_roles_resp::text));
  q := replace(q, '@ROLES@', quote_nullable(p_roles::text));
  q := replace(q, '@ASIG@', quote_nullable(p_asig));
  q := replace(q, '@HABIL@', quote_nullable(p_habil::text));
  q := replace(q, '@DIM@', quote_nullable(p_dim));
  q := replace(q, '@SIN_PEND@', quote_nullable(p_sin_pend::text));

  execute q into res;
  return res;
end;
$fn$;

grant execute on function public.equipo(smallint, date, date, text[], text[], text[], text[], text[], text, boolean, text, text[], boolean, text[]) to authenticated;
revoke execute on function public.equipo(smallint, date, date, text[], text[], text[], text[], text[], text, boolean, text, text[], boolean, text[]) from anon;

notify pgrst, 'reload schema';
