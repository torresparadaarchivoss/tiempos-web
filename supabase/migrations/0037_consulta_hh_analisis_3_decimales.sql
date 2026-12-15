-- Consulta por solicitud: hh_analisis se redondeaba a 1 decimal (0.747 HH salía como 0.7 = 42 min).
-- Se redondea a 3 decimales para que la tarjeta coincida con los movimientos (42 min -> 45 min).
-- Resto de la función igual a 0015_sla_roles_dac.sql.

create or replace function public.consulta(p_pais smallint, p_solicitud bigint default null, p_roles_dac text[] default array['DAC'])
returns json
language sql
stable
as $$
with roles as (
    select u.usuario, u.rol from public.usuario_operativo u where u.id_pais = p_pais
),
rec as (
    select s.solicitud, s.resultado_final, s.estado_final, s.tipo_solicitud, s.fecha_creacion
    from public.solicitud s where s.id_pais = p_pais
    order by s.fecha_creacion desc limit 8
),
sol as (
    select s.* from public.solicitud s where s.id_pais = p_pais and s.solicitud = p_solicitud
),
mov as (
    select ce.orden_estado, ce.estado, ce.fecha_hora, ce.fecha_fin_efectiva, ce.horas_habiles, ce.horas_estado,
           ce.usuario_modifica, coalesce(r.rol, 'SIN CLASIFICAR') as rol, ce.post_corte
    from public.ciclo_estado ce
    left join roles r on r.usuario = ce.usuario_modifica
    where ce.id_pais = p_pais and ce.solicitud = p_solicitud
),
dac as (select count(*) as movs from mov where rol = any(p_roles_dac))
select json_build_object(
    'recientes', coalesce((select json_agg(json_build_object('solicitud', solicitud, 'resultado', resultado_final,
        'estado_actual', estado_final, 'tipo', tipo_solicitud, 'creacion', fecha_creacion) order by fecha_creacion desc) from rec), '[]'::json),
    'solicitud', (select json_build_object(
        'solicitud', solicitud, 'resultado', resultado_final, 'estado_final', estado_final,
        'tipo', tipo_solicitud, 'promotor', promotor, 'sucursal', sucursal,
        'leadtime_formalizado', round(leadtime_habil_formalizado::numeric, 1),
        'hh_analisis', round(leadtime_habil_horas::numeric, 3), 'solo_un_estado', resultado_final = 'SOLO_UN_ESTADO',
        'movs_dac', (select movs from dac), 'tocada_dac', (select movs from dac) > 0)
        from sol limit 1),
    'movimientos', coalesce((select json_agg(json_build_object(
        'orden', orden_estado, 'estado', estado, 'fecha_hora', fecha_hora, 'fecha_fin', fecha_fin_efectiva,
        'hh', round(horas_habiles::numeric, 2), 'horas_estado', round(horas_estado::numeric, 1),
        'usuario', usuario_modifica, 'rol', rol, 'fuera_analisis', post_corte = 1)
        order by orden_estado) from mov), '[]'::json)
);
$$;
grant execute on function public.consulta(smallint, bigint, text[]) to authenticated;
revoke execute on function public.consulta(smallint, bigint, text[]) from anon;
