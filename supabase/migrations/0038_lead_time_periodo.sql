-- Lead Time promedio y mediano del periodo, con los mismos filtros que insights (Hallazgos).
-- Sirve para el delta contra el periodo anterior. Solo lectura.
create or replace function public.lead_time_periodo(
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
    from public.usuario_operativo u where u.id_pais = p_pais
),
f as (
    select s.leadtime_habil_formalizado as lt
    from public.solicitud s
    left join canal_usuario cu on cu.usuario = s.usuario_crea
    where s.id_pais = p_pais and s.leadtime_habil_formalizado is not null
      and s.fecha_creacion::date between p_desde and p_hasta
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_resultados is null or s.resultado_final = any(p_resultados))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
)
select json_build_object(
    'n', count(*),
    'promedio', round(avg(lt)::numeric, 3),
    'mediana', round((percentile_cont(0.5) within group (order by lt))::numeric, 3)
) from f;
$$;

grant execute on function public.lead_time_periodo(smallint, date, date, text[], text[], text[], text[]) to authenticated;
revoke execute on function public.lead_time_periodo(smallint, date, date, text[], text[], text[], text[]) from anon;
