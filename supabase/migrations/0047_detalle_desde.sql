-- 0047_detalle_desde.sql (2026-12-26): la web pregunta desde cuándo hay detalle por solicitud en un país, para
-- recortar el periodo de Equipo, Cuellos, Hallazgos y Abiertas y avisarlo (sin errores por fechas viejas).
-- Resumen y Comparativo leen resumen_mensual (todo el año) y no lo usan.
create or replace function public.detalle_desde(p_pais smallint)
returns date language sql stable security definer set search_path = public as $f$
  select public.ventana_inicio(p_pais) where p_pais in (select public.paises_del_usuario())
$f$;
revoke execute on function public.detalle_desde(smallint) from public, anon;
grant execute on function public.detalle_desde(smallint) to authenticated;
