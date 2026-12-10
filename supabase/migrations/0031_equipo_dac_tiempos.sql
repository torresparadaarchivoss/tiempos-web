-- 0031_equipo_dac_tiempos.sql
-- Tabla de distribución de tiempos por analista (Equipo y DAC, "Tiempos por analista").
-- Filas: analistas DAC. Columnas: encabezados de 5 en 5 minutos, desde 5 hasta el máximo del periodo.
-- Cada celda cuenta las solicitudes del analista cuyo tiempo (suma de sus HH hábiles en la solicitud,
-- sin PENDIENTE ni estados de aprobación/expediente, misma regla que el tiempo óptimo) es menor o igual al encabezado.
-- SECURITY INVOKER: aplica RLS del usuario.

create or replace function public.equipo_dac_tiempos(
    p_pais     smallint,
    p_desde    date,
    p_hasta    date,
    p_tipos    text[] default null,
    p_etapas   text[] default null
)
returns json
language sql
stable
security invoker
set statement_timeout = '90s'
as $$
with s as (
    select s.solicitud
    from public.solicitud s
    where s.id_pais = p_pais
      and s.fecha_creacion::date between p_desde and p_hasta
      and coalesce(s.estado_final, '') not ilike '%PRUEBA%'
      and coalesce(s.tipo_solicitud, '') not ilike '%PRUEBA%'
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
dac as (
    select c.solicitud, c.estado, c.horas_habiles, c.usuario_modifica as usuario
    from public.ciclo_estado c
    join s on s.solicitud = c.solicitud
    join public.usuario_operativo u on u.id_pais = c.id_pais and u.usuario = c.usuario_modifica
    where c.id_pais = p_pais and c.post_corte = 0 and u.rol = 'DAC'
      and upper(c.estado) not like 'VERIFICADOR MOTORIZADO%'
),
sol as (   -- minutos hábiles de cada solicitud para cada analista
    select usuario, solicitud, sum(horas_habiles) * 60 as minutos
    from dac
    where upper(estado) not like 'PENDIENTE%'
      and upper(trim(estado)) not in ('APROBADO', 'APROBADO INFORMA', 'FORMALIZADO', 'EXPEDIENTE COMPLETO', 'EXPEDIENTE INCOMPLETO', 'PRE ANALISIS')
    group by usuario, solicitud
    having sum(horas_habiles) > 0
),
cab as (   -- encabezados de 5 en 5 minutos, desde 5 hasta el máximo del periodo, con tope de 40 min (lo demás va a "+40")
    select generate_series(5, least(40, greatest(5, ceiling(coalesce((select max(minutos) from sol), 0) / 5)::int * 5)), 5) as c
)
select json_build_object(
  'cabeceras', coalesce((select json_agg(c order by c) from cab), '[]'::json),
  'filas', coalesce((
      select json_agg(json_build_object(
          'usuario', u.usuario,
          'total', (select count(*) from sol x where x.usuario = u.usuario),
          'valores', (select json_agg(n order by c) from (
                select cab.c, (select count(*) from sol x where x.usuario = u.usuario and x.minutos <= cab.c) as n from cab) z),
          'mas', (select count(*) from sol x where x.usuario = u.usuario and x.minutos > 40)
        ) order by u.usuario)
      from (select distinct usuario from sol) u), '[]'::json)
);
$$;

grant execute on function public.equipo_dac_tiempos(smallint, date, date, text[], text[]) to authenticated;
revoke execute on function public.equipo_dac_tiempos(smallint, date, date, text[], text[]) from anon;

notify pgrst, 'reload schema';
