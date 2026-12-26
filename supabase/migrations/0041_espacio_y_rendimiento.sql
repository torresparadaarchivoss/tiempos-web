-- 0041_espacio_y_rendimiento.sql (2026-12-26). La base estaba en 466 de 500 MB.
-- 1. aplicar_ventana: el upsert diario actualizaba TODAS las filas aunque no cambiaran; cada actualización deja una
--    fila muerta y las tablas quedaban al doble de su tamaño real (ciclo_estado 169 MB con 77 MB de datos). Ahora
--    solo actualiza las filas que cambiaron («is distinct from»). El conteo «actualizadas/insertadas» pasa a contar
--    solo las que cambiaron.
-- 2. Se borra ix_ciclo_estado_pais_fecha (52 MB, 10 usos en total contra millones de los otros índices).
-- Después de aplicarla: VACUUM FULL de solicitud y luego de ciclo_estado (fuera de transacción), en ese orden, para
-- que el espacio temporal de la compactación no pase el límite.

drop index if exists public.ix_ciclo_estado_pais_fecha;

CREATE OR REPLACE FUNCTION public.aplicar_ventana(p_desde date)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
 SET statement_timeout TO '600s'
AS $function$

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

    cliente_reprocesado = excluded.cliente_reprocesado, motivo_rechazo = excluded.motivo_rechazo, cargado_en = now()
    where (solicitud.tipo_solicitud, solicitud.promotor, solicitud.sucursal, solicitud.etapa_bitacora, solicitud.registros_bitacora, solicitud.fecha_creacion, solicitud.creacion_posterior_a_primer_mov, solicitud.fecha_primer_mov, solicitud.fecha_ultimo_mov, solicitud.fecha_fin_ciclo, solicitud.estado_final, solicitud.resultado_final, solicitud.es_abierta, solicitud.dias_sin_movimiento, solicitud.registros_solicitud, solicitud.estados_visitados, solicitud.estados_repetidos, solicitud.leadtime_horas, solicitud.leadtime_habil_horas, solicitud.leadtime_habil_formalizado, solicitud.fecha_aprob_informa, solicitud.usuario_crea, solicitud.solicitudes_cliente, solicitud.cliente_reprocesado, solicitud.motivo_rechazo)
      is distinct from (excluded.tipo_solicitud, excluded.promotor, excluded.sucursal, excluded.etapa_bitacora, excluded.registros_bitacora, excluded.fecha_creacion, excluded.creacion_posterior_a_primer_mov, excluded.fecha_primer_mov, excluded.fecha_ultimo_mov, excluded.fecha_fin_ciclo, excluded.estado_final, excluded.resultado_final, excluded.es_abierta, excluded.dias_sin_movimiento, excluded.registros_solicitud, excluded.estados_visitados, excluded.estados_repetidos, excluded.leadtime_horas, excluded.leadtime_habil_horas, excluded.leadtime_habil_formalizado, excluded.fecha_aprob_informa, excluded.usuario_crea, excluded.solicitudes_cliente, excluded.cliente_reprocesado, excluded.motivo_rechazo);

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

    cargado_en = now()
    where (ciclo_estado.orden_estado, ciclo_estado.id_estado, ciclo_estado.estado, ciclo_estado.id_estado_destino, ciclo_estado.estado_destino, ciclo_estado.clase_estado, ciclo_estado.fecha_hora, ciclo_estado.fecha_salida, ciclo_estado.fecha_fin_efectiva, ciclo_estado.id_usuario_modifica, ciclo_estado.usuario_modifica, ciclo_estado.antes_formalizado, ciclo_estado.post_corte, ciclo_estado.horas_habiles, ciclo_estado.horas_estado)
      is distinct from (excluded.orden_estado, excluded.id_estado, excluded.estado, excluded.id_estado_destino, excluded.estado_destino, excluded.clase_estado, excluded.fecha_hora, excluded.fecha_salida, excluded.fecha_fin_efectiva, excluded.id_usuario_modifica, excluded.usuario_modifica, excluded.antes_formalizado, excluded.post_corte, excluded.horas_habiles, excluded.horas_estado);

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

$function$;
