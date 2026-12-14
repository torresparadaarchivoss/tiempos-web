-- 0034_motivo_rechazo.sql
-- Motivo de rechazo de la bitácora (dwh.vista_bitacora_atencion_regional.Motivo_Rechazo).
--   * solicitud.motivo_rechazo: lo llena el worker (carga_tiempos.sql).
--   * motivos_rechazo(): ranking de motivos entre las solicitudes RECHAZADA del periodo.
--     Excluye "SIN MOTIVO" y "SIN DATO", igual que el tablero comercial.
-- SECURITY INVOKER: respeta la RLS del usuario, como las demás funciones de lectura.

alter table public.solicitud add column if not exists motivo_rechazo text;

create or replace function public.motivos_rechazo(
    p_pais        smallint,
    p_desde       date,
    p_hasta       date,
    p_tipos       text[] default null,
    p_canales     text[] default null,
    p_etapas      text[] default null
)
returns json
language sql
stable
security invoker
set search_path = public
as $$
with canal_usuario as (
    select u.usuario, coalesce(nullif(u.canal, ''), 'SIN CANAL') as canal
    from public.usuario_operativo u
    where u.id_pais = p_pais
),
rech as (
    select s.solicitud, nullif(trim(s.motivo_rechazo), '') as motivo
    from public.solicitud s
    left join canal_usuario cu on cu.usuario = s.usuario_crea
    where s.id_pais = p_pais
      and s.resultado_final = 'RECHAZADA'
      and s.fecha_creacion::date between p_desde and p_hasta
      and (p_tipos is null or s.tipo_solicitud = any(p_tipos))
      and (p_canales is null or coalesce(cu.canal, 'SIN CANAL') = any(p_canales))
      and (p_etapas is null or coalesce(nullif(trim(s.etapa_bitacora), ''), 'SIN CATEGORIZAR') = any(p_etapas))
),
conteo as (
    select upper(motivo) as motivo, count(*) as solicitudes
    from rech
    where motivo is not null and upper(motivo) not in ('SIN MOTIVO', 'SIN DATO')
    group by upper(motivo)
),
total as (
    select count(*) as rechazadas, count(*) filter (where motivo is not null
          and upper(motivo) not in ('SIN MOTIVO', 'SIN DATO')) as con_motivo
    from rech
)
select json_build_object(
    'rechazadas', (select rechazadas from total),
    'con_motivo', (select con_motivo from total),
    'motivos', coalesce((select json_agg(json_build_object('motivo', motivo, 'solicitudes', solicitudes)
                                         order by solicitudes desc, motivo)
                         from conteo), '[]'::json)
);
$$;

grant execute on function public.motivos_rechazo(smallint, date, date, text[], text[], text[]) to authenticated;

-- ===== Carga: el motivo viaja desde el staging hasta solicitud =====
-- stg_solicitud se creó con "like solicitud" en 0018, así que necesita la columna nueva.
alter table public.stg_solicitud add column if not exists motivo_rechazo text;

-- aplicar_ventana (0018) con motivo_rechazo en el insert y en el upsert. El resto del cuerpo no cambia.
create or replace function public.aplicar_ventana(p_desde date)
returns text
language plpgsql
security definer
set search_path = public
set statement_timeout = '600s'
as $$
declare
  n_sol int; n_cic int; n_borradas int; n_huerfanas int;
begin
  delete from public.solicitud s
  where s.fecha_creacion < p_desde
    and s.id_pais in (select distinct id_pais from public.stg_solicitud);
  get diagnostics n_borradas = row_count;

  insert into public.solicitud (
    id_pais, solicitud, cliente, tipo_solicitud, promotor, sucursal, etapa_bitacora, registros_bitacora,
    fecha_creacion, creacion_posterior_a_primer_mov, fecha_primer_mov, fecha_ultimo_mov, fecha_fin_ciclo,
    estado_final, resultado_final, es_abierta, dias_sin_movimiento, registros_solicitud, estados_visitados,
    estados_repetidos, leadtime_horas, leadtime_habil_horas, leadtime_habil_formalizado, fecha_aprob_informa,
    usuario_crea, solicitudes_cliente, cliente_reprocesado, motivo_rechazo)
  select id_pais, solicitud, null, tipo_solicitud, promotor, sucursal, etapa_bitacora, registros_bitacora,
    fecha_creacion, creacion_posterior_a_primer_mov, fecha_primer_mov, fecha_ultimo_mov, fecha_fin_ciclo,
    estado_final, resultado_final, es_abierta, dias_sin_movimiento, registros_solicitud, estados_visitados,
    estados_repetidos, leadtime_horas, leadtime_habil_horas, leadtime_habil_formalizado,
    fecha_aprob_informa, usuario_crea, solicitudes_cliente, cliente_reprocesado, motivo_rechazo
  from public.stg_solicitud
  on conflict (id_pais, solicitud) do update set
    tipo_solicitud = excluded.tipo_solicitud, promotor = excluded.promotor, sucursal = excluded.sucursal,
    etapa_bitacora = excluded.etapa_bitacora, registros_bitacora = excluded.registros_bitacora,
    fecha_creacion = excluded.fecha_creacion, creacion_posterior_a_primer_mov = excluded.creacion_posterior_a_primer_mov,
    fecha_primer_mov = excluded.fecha_primer_mov, fecha_ultimo_mov = excluded.fecha_ultimo_mov,
    fecha_fin_ciclo = excluded.fecha_fin_ciclo, estado_final = excluded.estado_final,
    resultado_final = excluded.resultado_final, es_abierta = excluded.es_abierta,
    dias_sin_movimiento = excluded.dias_sin_movimiento, registros_solicitud = excluded.registros_solicitud,
    estados_visitados = excluded.estados_visitados, estados_repetidos = excluded.estados_repetidos,
    leadtime_horas = excluded.leadtime_horas, leadtime_habil_horas = excluded.leadtime_habil_horas,
    leadtime_habil_formalizado = excluded.leadtime_habil_formalizado, fecha_aprob_informa = excluded.fecha_aprob_informa,
    usuario_crea = excluded.usuario_crea, solicitudes_cliente = excluded.solicitudes_cliente,
    cliente_reprocesado = excluded.cliente_reprocesado, motivo_rechazo = excluded.motivo_rechazo, cargado_en = now();
  get diagnostics n_sol = row_count;

  insert into public.ciclo_estado (
    id_pais, solicitud, id_movimiento, orden_estado, id_estado, estado, id_estado_destino, estado_destino,
    clase_estado, fecha_hora, fecha_salida, fecha_fin_efectiva, id_usuario_modifica, usuario_modifica,
    antes_formalizado, post_corte, horas_habiles, horas_estado)
  select id_pais, solicitud, id_movimiento, orden_estado, id_estado, estado, id_estado_destino, estado_destino,
    clase_estado, fecha_hora, fecha_salida, fecha_fin_efectiva, id_usuario_modifica, usuario_modifica,
    antes_formalizado, post_corte, horas_habiles, horas_estado
  from public.stg_ciclo_estado
  on conflict (id_pais, solicitud, id_movimiento) do update set
    orden_estado = excluded.orden_estado, id_estado = excluded.id_estado, estado = excluded.estado,
    id_estado_destino = excluded.id_estado_destino, estado_destino = excluded.estado_destino,
    clase_estado = excluded.clase_estado, fecha_hora = excluded.fecha_hora, fecha_salida = excluded.fecha_salida,
    fecha_fin_efectiva = excluded.fecha_fin_efectiva, id_usuario_modifica = excluded.id_usuario_modifica,
    usuario_modifica = excluded.usuario_modifica, antes_formalizado = excluded.antes_formalizado,
    post_corte = excluded.post_corte, horas_habiles = excluded.horas_habiles, horas_estado = excluded.horas_estado,
    cargado_en = now();
  get diagnostics n_cic = row_count;

  delete from public.ciclo_estado c
  where c.id_pais in (select distinct id_pais from public.stg_solicitud)
    and not exists (select 1 from public.solicitud s where s.id_pais = c.id_pais and s.solicitud = c.solicitud);
  get diagnostics n_huerfanas = row_count;

  delete from public.estado_catalogo where id_pais in (select distinct id_pais from public.stg_estado_catalogo);
  insert into public.estado_catalogo select * from public.stg_estado_catalogo
  on conflict (id_pais, id_estado) do update set nombre = excluded.nombre;
  delete from public.usuario_real where id_pais in (select distinct id_pais from public.stg_usuario_real);
  insert into public.usuario_real select * from public.stg_usuario_real
  on conflict (id_pais, id_usuario) do update set nombre = excluded.nombre;

  truncate public.stg_solicitud, public.stg_ciclo_estado, public.stg_estado_catalogo, public.stg_usuario_real;
  analyze public.solicitud;
  analyze public.ciclo_estado;

  return format('Ventana desde %s: solicitudes borradas=%s, actualizadas/insertadas=%s, movimientos=%s, movimientos huérfanos eliminados=%s',
    p_desde, n_borradas, n_sol, n_cic, n_huerfanas);
end;
$$;

revoke execute on function public.aplicar_ventana(date) from anon, authenticated;
