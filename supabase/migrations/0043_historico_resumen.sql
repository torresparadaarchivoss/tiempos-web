-- 0043_historico_resumen.sql (2026-12-26): el histórico de Resumen y Comparativo queda como resultado procesado.
-- Antes refrescar_resumen borraba todo resumen_mensual del país y lo rearmaba con el detalle de la ventana (CR 1 mes,
-- el resto 3): cuando un mes salía de la ventana se perdía también su resumen. Ahora solo recalcula desde el mes más
-- antiguo que sigue en el detalle; los meses anteriores se conservan (unas 100 filas por país y mes).
-- Permite achicar la ventana de detalle (ciclo_estado y solicitud, el 88 % de la base) sin perder el histórico.
create or replace function public.refrescar_resumen(p_pais smallint)
returns text
language plpgsql
security definer
set search_path = public
set statement_timeout = '600s'
as $$
declare n_filas int; v_desde date;
begin
  -- Histórico: solo se recalculan los meses que siguen en el detalle (ventana). Los meses que ya salieron de la
  -- ventana quedan como resultado procesado y no se borran.
  select date_trunc('month', min(s.fecha_creacion))::date into v_desde
  from public.solicitud s where s.id_pais = p_pais and s.fecha_creacion is not null;
  if v_desde is null then
    return format('Resumen del país %s: sin detalle, se conserva el histórico', p_pais);
  end if;
  delete from public.resumen_mensual where id_pais = p_pais and mes >= v_desde;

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

  return format('Resumen del país %s recalculado desde %s: %s filas (meses anteriores conservados)', p_pais, v_desde, n_filas);
end;
$$;

revoke execute on function public.refrescar_resumen(smallint) from anon, authenticated;
