-- 0045_historico_congelado.sql (2026-12-26): el histórico de tiempos queda como resultados ya calculados.
-- 1. ventana_inicio(país): primer mes que sigue en el detalle (solicitud).
-- 2. cache_renovar solo borra y recalcula resultados cuyo p_desde está dentro del detalle. Los de meses anteriores
--    quedan congelados (son el histórico) y no se borran por falta de uso.
-- 3. Las funciones, si piden fechas anteriores al detalle y ese resultado no está guardado, avisan con un mensaje claro
--    en lugar de calcular sobre un detalle que ya no existe (antes devolvían ceros).
-- El histórico se llena con worker/actualizar_tiempos.py --historico (un mes pasado por vez: trae el mes del DWH,
-- calcula y guarda sus resultados, y descarta el detalle).

create or replace function public.ventana_inicio(p_pais smallint)
returns date language sql stable security definer set search_path = public as $f$
  select coalesce(date_trunc('month', min(fecha_creacion))::date, date '1900-01-01')
  from public.solicitud where id_pais = p_pais
$f$;
revoke execute on function public.ventana_inicio(smallint) from public, anon, authenticated;

create or replace function public.cache_desde(p_llamada text)
returns date language sql immutable as $f$
  select (substring(p_llamada from $r$p_desde => '([0-9]{4}-[0-9]{2}-[0-9]{2})'$r$))::date
$f$;

create or replace function public.cache_renovar(p_pais smallint, p_dias int default 7, p_max int default 60)
returns text language plpgsql volatile security definer set search_path = public set statement_timeout = '1800s' as $f$
declare x record; r json; n int := 0; fallas int := 0; usadas text[]; v_ini date; congelados int;
begin
  v_ini := public.ventana_inicio(p_pais);
  select array_agg(llamada order by usos desc) into usadas
  from (select llamada, usos from public.cache_resultado
        where id_pais = p_pais and usado_en >= now() - make_interval(days => p_dias) and fn <> 'equipo_dac_mes'
          and coalesce(public.cache_desde(llamada), v_ini) >= v_ini
        order by usos desc limit p_max) t;
  -- Solo lo que está dentro del detalle; lo anterior es histórico congelado.
  delete from public.cache_resultado where id_pais = p_pais and coalesce(public.cache_desde(llamada), v_ini) >= v_ini;
  delete from public.cache_resultado c
  where c.usado_en < now() - interval '30 days'
    and coalesce(public.cache_desde(c.llamada), date '9999-12-31') >= public.ventana_inicio(c.id_pais);
  for x in select unnest(coalesce(usadas, '{}')) as llamada loop
    begin
      execute 'select ' || x.llamada into r;
      insert into public.cache_resultado (llamada, fn, id_pais, resultado, usos)
      values (x.llamada, split_part(split_part(x.llamada, '.', 2), '__calc', 1), p_pais, r, 0)
      on conflict (llamada) do update set resultado = excluded.resultado, calculado_en = now();
      n := n + 1;
    exception when others then fallas := fallas + 1;
    end;
  end loop;
  select count(*) into congelados from public.cache_resultado where id_pais = p_pais and public.cache_desde(llamada) < v_ini;
  return format('Caché del país %s: %s resultados recalculados, %s con error, %s históricos congelados (antes del %s)',
                p_pais, n, fallas, congelados, v_ini);
end $f$;
revoke execute on function public.cache_renovar(smallint, int, int) from public, anon, authenticated;

-- Guardar un resultado histórico calculado por el worker (--historico). Solo el worker (postgres).
create or replace function public.cache_guardar_historico(p_llamada text, p_pais smallint)
returns text language plpgsql volatile security definer set search_path = public set statement_timeout = '600s' as $f$
declare r json;
begin
  execute 'select ' || p_llamada into r;
  insert into public.cache_resultado (llamada, fn, id_pais, resultado, usos)
  values (p_llamada, split_part(split_part(p_llamada, '.', 2), '__calc', 1), p_pais, r, 0)
  on conflict (llamada) do update set resultado = excluded.resultado, calculado_en = now();
  return length(r::text)::text;
end $f$;
revoke execute on function public.cache_guardar_historico(text, smallint) from public, anon, authenticated;

-- equipo
create or replace function public.equipo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_resultados text[] DEFAULT ARRAY['EXITOSA'::text], p_roles text[] DEFAULT NULL::text[], p_roles_resp text[] DEFAULT NULL::text[], p_asig text DEFAULT 'atiende'::text, p_habil boolean DEFAULT true, p_dim text DEFAULT 'estado'::text, p_roles_dac text[] DEFAULT ARRAY['DAC'::text], p_sin_pend boolean DEFAULT false, p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.equipo__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_resultados => %L::text[], p_roles => %L::text[], p_roles_resp => %L::text[], p_asig => %L::text, p_habil => %L::boolean, p_dim => %L::text, p_roles_dac => %L::text[], p_sin_pend => %L::boolean, p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_resultados, p_roles, p_roles_resp, p_asig, p_habil, p_dim, p_roles_dac, p_sin_pend, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.equipo__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_roles => p_roles, p_roles_resp => p_roles_resp, p_asig => p_asig, p_habil => p_habil, p_dim => p_dim, p_roles_dac => p_roles_dac, p_sin_pend => p_sin_pend, p_etapas => p_etapas);
  perform public.cache_guardar('equipo', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.equipo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_roles text[], p_roles_resp text[], p_asig text, p_habil boolean, p_dim text, p_roles_dac text[], p_sin_pend boolean, p_etapas text[]) from public, anon;
grant execute on function public.equipo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_roles text[], p_roles_resp text[], p_asig text, p_habil boolean, p_dim text, p_roles_dac text[], p_sin_pend boolean, p_etapas text[]) to authenticated;

-- equipo_dac
create or replace function public.equipo_dac(p_pais smallint, p_desde date, p_hasta date, p_solo_analistas boolean DEFAULT false, p_asociados text[] DEFAULT ARRAY['DAC'::text, 'JEFATURA DAC'::text, 'OTRO'::text], p_pend text DEFAULT 'hasta_uno'::text, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_verif boolean DEFAULT false, p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.equipo_dac__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_solo_analistas => %L::boolean, p_asociados => %L::text[], p_pend => %L::text, p_tipos => %L::text[], p_canales => %L::text[], p_verif => %L::boolean, p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_solo_analistas, p_asociados, p_pend, p_tipos, p_canales, p_verif, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.equipo_dac__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_solo_analistas => p_solo_analistas, p_asociados => p_asociados, p_pend => p_pend, p_tipos => p_tipos, p_canales => p_canales, p_verif => p_verif, p_etapas => p_etapas);
  perform public.cache_guardar('equipo_dac', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.equipo_dac(p_pais smallint, p_desde date, p_hasta date, p_solo_analistas boolean, p_asociados text[], p_pend text, p_tipos text[], p_canales text[], p_verif boolean, p_etapas text[]) from public, anon;
grant execute on function public.equipo_dac(p_pais smallint, p_desde date, p_hasta date, p_solo_analistas boolean, p_asociados text[], p_pend text, p_tipos text[], p_canales text[], p_verif boolean, p_etapas text[]) to authenticated;

-- equipo_dac_tiempos
create or replace function public.equipo_dac_tiempos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[] DEFAULT NULL::text[], p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.equipo_dac_tiempos__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.equipo_dac_tiempos__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_etapas => p_etapas);
  perform public.cache_guardar('equipo_dac_tiempos', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.equipo_dac_tiempos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_etapas text[]) from public, anon;
grant execute on function public.equipo_dac_tiempos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_etapas text[]) to authenticated;

-- equipo_dac_mes
create or replace function public.equipo_dac_mes(p_pais smallint, p_roles_dac text[] DEFAULT ARRAY['DAC'::text])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.equipo_dac_mes__calc(p_pais => %L::smallint, p_roles_dac => %L::text[])', p_pais, p_roles_dac) || ' /*' || current_date || '*/';
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  r := public.equipo_dac_mes__calc(p_pais => p_pais, p_roles_dac => p_roles_dac);
  perform public.cache_guardar('equipo_dac_mes', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.equipo_dac_mes(p_pais smallint, p_roles_dac text[]) from public, anon;
grant execute on function public.equipo_dac_mes(p_pais smallint, p_roles_dac text[]) to authenticated;

-- cuellos
create or replace function public.cuellos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_resultados text[] DEFAULT NULL::text[], p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.cuellos__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_resultados => %L::text[], p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_resultados, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.cuellos__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('cuellos', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.cuellos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.cuellos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;

-- lead_time_periodo
create or replace function public.lead_time_periodo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_resultados text[] DEFAULT NULL::text[], p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.lead_time_periodo__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_resultados => %L::text[], p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_resultados, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.lead_time_periodo__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('lead_time_periodo', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.lead_time_periodo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.lead_time_periodo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;

-- insights
create or replace function public.insights(p_pais smallint, p_desde date, p_hasta date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_resultados text[] DEFAULT NULL::text[], p_dimension text DEFAULT 'promotor'::text, p_sla numeric DEFAULT 24, p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.insights__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_resultados => %L::text[], p_dimension => %L::text, p_sla => %L::numeric, p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_resultados, p_dimension, p_sla, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.insights__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_dimension => p_dimension, p_sla => p_sla, p_etapas => p_etapas);
  perform public.cache_guardar('insights', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.insights(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_dimension text, p_sla numeric, p_etapas text[]) from public, anon;
grant execute on function public.insights(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_dimension text, p_sla numeric, p_etapas text[]) to authenticated;

-- insights_distribucion
create or replace function public.insights_distribucion(p_pais smallint, p_desde date, p_hasta date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_resultados text[] DEFAULT ARRAY['EXITOSA'::text], p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.insights_distribucion__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_resultados => %L::text[], p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_resultados, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.insights_distribucion__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('insights_distribucion', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.insights_distribucion(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.insights_distribucion(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;

-- pendientes_generados
create or replace function public.pendientes_generados(p_pais smallint, p_desde date, p_hasta date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_resultados text[] DEFAULT NULL::text[], p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.pendientes_generados__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_resultados => %L::text[], p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_resultados, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.pendientes_generados__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('pendientes_generados', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.pendientes_generados(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.pendientes_generados(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;

-- abiertas
create or replace function public.abiertas(p_pais smallint, p_desde date DEFAULT NULL::date, p_hasta date DEFAULT NULL::date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_todo boolean DEFAULT false, p_sla numeric DEFAULT 24, p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.abiertas__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_todo => %L::boolean, p_sla => %L::numeric, p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_todo, p_sla, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.abiertas__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_todo => p_todo, p_sla => p_sla, p_etapas => p_etapas);
  perform public.cache_guardar('abiertas', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.abiertas(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_sla numeric, p_etapas text[]) from public, anon;
grant execute on function public.abiertas(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_sla numeric, p_etapas text[]) to authenticated;

-- abiertas_graficos
create or replace function public.abiertas_graficos(p_pais smallint, p_desde date DEFAULT NULL::date, p_hasta date DEFAULT NULL::date, p_tipos text[] DEFAULT NULL::text[], p_canales text[] DEFAULT NULL::text[], p_todo boolean DEFAULT false, p_etapas text[] DEFAULT NULL::text[])
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.abiertas_graficos__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date, p_tipos => %L::text[], p_canales => %L::text[], p_todo => %L::boolean, p_etapas => %L::text[])', p_pais, p_desde, p_hasta, p_tipos, p_canales, p_todo, p_etapas);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.abiertas_graficos__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_todo => p_todo, p_etapas => p_etapas);
  perform public.cache_guardar('abiertas_graficos', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.abiertas_graficos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_etapas text[]) from public, anon;
grant execute on function public.abiertas_graficos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_etapas text[]) to authenticated;

-- rechazos_serie
create or replace function public.rechazos_serie(p_pais smallint, p_desde date, p_hasta date)
returns json language plpgsql volatile security definer set search_path = public set statement_timeout = '90s' as $f$
declare v_llamada text; r json;
begin
  if p_pais is null or p_pais not in (select public.paises_del_usuario()) then
    raise exception 'Sin acceso al país %', p_pais using errcode = '42501';
  end if;
  v_llamada := format('public.rechazos_serie__calc(p_pais => %L::smallint, p_desde => %L::date, p_hasta => %L::date)', p_pais, p_desde, p_hasta);
  r := public.cache_leer(v_llamada);
  if r is not null then return r; end if;
  if p_desde < public.ventana_inicio(p_pais) then
    raise exception 'Para fechas anteriores al % solo hay resultados mensuales ya calculados y esta combinación de filtros no está guardada. Elegí un mes completo con los filtros por defecto, o fechas desde el %.', to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY'), to_char(public.ventana_inicio(p_pais), 'DD/MM/YYYY') using errcode = 'P0001';
  end if;
  r := public.rechazos_serie__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta);
  perform public.cache_guardar('rechazos_serie', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.rechazos_serie(p_pais smallint, p_desde date, p_hasta date) from public, anon;
grant execute on function public.rechazos_serie(p_pais smallint, p_desde date, p_hasta date) to authenticated;

