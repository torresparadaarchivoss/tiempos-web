-- 0044_cache_resultados.sql (2026-12-26): resultados precalculados para las funciones pesadas de la web.
-- Cada función pesada se renombra a <función>__calc (el cálculo de siempre, sin cambios) y en su lugar queda una
-- función con la misma firma (la web no cambia) que:
--   1. arma la llamada exacta con sus parámetros (v_llamada, también es la clave);
--   1b. exige acceso al país (paises_del_usuario(), la misma regla del RLS; todas las políticas de datos son por país);
--   2. si el resultado ya está en cache_resultado, lo devuelve al instante;
--   3. si no, calcula con <función>__calc y lo guarda.
-- Seguridad: la función envolvente es security definer (el cálculo filtra por p_pais, que ya se validó); __calc,
-- cache_leer y cache_guardar no se pueden llamar desde la web, así nadie puede escribir un resultado falso.
-- El worker, después de cargar cada país, llama a cache_renovar(país): borra los resultados del país (datos nuevos) y
-- recalcula las llamadas que se usaron en los últimos 7 días (la vista por defecto de cada página queda lista).
-- equipo_dac_mes depende del mes en curso: su clave incluye la fecha del día.
-- No se guarda consulta (una solicitud, rápida). Los resultados de meses que salen de la ventana quedan guardados
-- mientras se sigan usando (se borran los que nadie usó en 30 días).

create table if not exists public.cache_resultado (
  llamada      text primary key,
  fn           text not null,
  id_pais      smallint not null,
  resultado    json not null,
  calculado_en timestamptz not null default now(),
  usado_en     timestamptz not null default now(),
  usos         integer not null default 1
);
create index if not exists ix_cache_resultado_pais on public.cache_resultado (id_pais, usado_en);
alter table public.cache_resultado enable row level security;
-- Sin políticas: solo se lee y escribe por las funciones security definer de abajo.
revoke all on public.cache_resultado from anon, authenticated;

create or replace function public.cache_leer(p_llamada text)
returns json language plpgsql volatile security definer set search_path = public as $f$
declare r json;
begin
  update public.cache_resultado set usado_en = now(), usos = usos + 1 where llamada = p_llamada returning resultado into r;
  return r;
end $f$;

create or replace function public.cache_guardar(p_fn text, p_pais smallint, p_llamada text, p_resultado json)
returns void language sql volatile security definer set search_path = public as $f$
  insert into public.cache_resultado (llamada, fn, id_pais, resultado)
  values (p_llamada, p_fn, p_pais, p_resultado)
  on conflict (llamada) do update set resultado = excluded.resultado, calculado_en = now(), usado_en = now()
$f$;

-- Después de cargar un país: borra sus resultados y recalcula las llamadas usadas en los últimos p_dias (máx. p_max).
create or replace function public.cache_renovar(p_pais smallint, p_dias int default 7, p_max int default 60)
returns text language plpgsql volatile security definer set search_path = public set statement_timeout = '1800s' as $f$
declare x record; r json; n int := 0; fallas int := 0; usadas text[];
begin
  select array_agg(llamada order by usos desc) into usadas
  from (select llamada, usos from public.cache_resultado
        where id_pais = p_pais and usado_en >= now() - make_interval(days => p_dias)
          and fn <> 'equipo_dac_mes' order by usos desc limit p_max) t;
  delete from public.cache_resultado where id_pais = p_pais;
  delete from public.cache_resultado where usado_en < now() - interval '30 days';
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
  return format('Caché del país %s: %s resultados recalculados, %s con error', p_pais, n, fallas);
end $f$;

revoke execute on function public.cache_leer(text) from public, anon;
revoke execute on function public.cache_guardar(text, smallint, text, json) from public, anon;
revoke execute on function public.cache_renovar(smallint, int, int) from public, anon, authenticated;
revoke execute on function public.cache_leer(text) from authenticated;
revoke execute on function public.cache_guardar(text, smallint, text, json) from authenticated;

-- equipo
alter function public.equipo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_roles text[], p_roles_resp text[], p_asig text, p_habil boolean, p_dim text, p_roles_dac text[], p_sin_pend boolean, p_etapas text[]) rename to equipo__calc;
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
  r := public.equipo__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_roles => p_roles, p_roles_resp => p_roles_resp, p_asig => p_asig, p_habil => p_habil, p_dim => p_dim, p_roles_dac => p_roles_dac, p_sin_pend => p_sin_pend, p_etapas => p_etapas);
  perform public.cache_guardar('equipo', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.equipo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_roles text[], p_roles_resp text[], p_asig text, p_habil boolean, p_dim text, p_roles_dac text[], p_sin_pend boolean, p_etapas text[]) from public, anon;
grant execute on function public.equipo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_roles text[], p_roles_resp text[], p_asig text, p_habil boolean, p_dim text, p_roles_dac text[], p_sin_pend boolean, p_etapas text[]) to authenticated;
revoke execute on function public.equipo__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_roles text[], p_roles_resp text[], p_asig text, p_habil boolean, p_dim text, p_roles_dac text[], p_sin_pend boolean, p_etapas text[]) from public, anon, authenticated;
-- equipo_dac
alter function public.equipo_dac(p_pais smallint, p_desde date, p_hasta date, p_solo_analistas boolean, p_asociados text[], p_pend text, p_tipos text[], p_canales text[], p_verif boolean, p_etapas text[]) rename to equipo_dac__calc;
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
  r := public.equipo_dac__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_solo_analistas => p_solo_analistas, p_asociados => p_asociados, p_pend => p_pend, p_tipos => p_tipos, p_canales => p_canales, p_verif => p_verif, p_etapas => p_etapas);
  perform public.cache_guardar('equipo_dac', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.equipo_dac(p_pais smallint, p_desde date, p_hasta date, p_solo_analistas boolean, p_asociados text[], p_pend text, p_tipos text[], p_canales text[], p_verif boolean, p_etapas text[]) from public, anon;
grant execute on function public.equipo_dac(p_pais smallint, p_desde date, p_hasta date, p_solo_analistas boolean, p_asociados text[], p_pend text, p_tipos text[], p_canales text[], p_verif boolean, p_etapas text[]) to authenticated;
revoke execute on function public.equipo_dac__calc(p_pais smallint, p_desde date, p_hasta date, p_solo_analistas boolean, p_asociados text[], p_pend text, p_tipos text[], p_canales text[], p_verif boolean, p_etapas text[]) from public, anon, authenticated;
-- equipo_dac_tiempos
alter function public.equipo_dac_tiempos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_etapas text[]) rename to equipo_dac_tiempos__calc;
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
  r := public.equipo_dac_tiempos__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_etapas => p_etapas);
  perform public.cache_guardar('equipo_dac_tiempos', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.equipo_dac_tiempos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_etapas text[]) from public, anon;
grant execute on function public.equipo_dac_tiempos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_etapas text[]) to authenticated;
revoke execute on function public.equipo_dac_tiempos__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_etapas text[]) from public, anon, authenticated;
-- equipo_dac_mes
alter function public.equipo_dac_mes(p_pais smallint, p_roles_dac text[]) rename to equipo_dac_mes__calc;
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
revoke execute on function public.equipo_dac_mes__calc(p_pais smallint, p_roles_dac text[]) from public, anon, authenticated;
-- cuellos
alter function public.cuellos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) rename to cuellos__calc;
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
  r := public.cuellos__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('cuellos', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.cuellos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.cuellos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;
revoke execute on function public.cuellos__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon, authenticated;
-- lead_time_periodo
alter function public.lead_time_periodo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) rename to lead_time_periodo__calc;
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
  r := public.lead_time_periodo__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('lead_time_periodo', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.lead_time_periodo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.lead_time_periodo(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;
revoke execute on function public.lead_time_periodo__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon, authenticated;
-- insights
alter function public.insights(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_dimension text, p_sla numeric, p_etapas text[]) rename to insights__calc;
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
  r := public.insights__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_dimension => p_dimension, p_sla => p_sla, p_etapas => p_etapas);
  perform public.cache_guardar('insights', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.insights(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_dimension text, p_sla numeric, p_etapas text[]) from public, anon;
grant execute on function public.insights(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_dimension text, p_sla numeric, p_etapas text[]) to authenticated;
revoke execute on function public.insights__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_dimension text, p_sla numeric, p_etapas text[]) from public, anon, authenticated;
-- insights_distribucion
alter function public.insights_distribucion(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) rename to insights_distribucion__calc;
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
  r := public.insights_distribucion__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('insights_distribucion', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.insights_distribucion(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.insights_distribucion(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;
revoke execute on function public.insights_distribucion__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon, authenticated;
-- pendientes_generados
alter function public.pendientes_generados(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) rename to pendientes_generados__calc;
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
  r := public.pendientes_generados__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_resultados => p_resultados, p_etapas => p_etapas);
  perform public.cache_guardar('pendientes_generados', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.pendientes_generados(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon;
grant execute on function public.pendientes_generados(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) to authenticated;
revoke execute on function public.pendientes_generados__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_resultados text[], p_etapas text[]) from public, anon, authenticated;
-- abiertas
alter function public.abiertas(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_sla numeric, p_etapas text[]) rename to abiertas__calc;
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
  r := public.abiertas__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_todo => p_todo, p_sla => p_sla, p_etapas => p_etapas);
  perform public.cache_guardar('abiertas', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.abiertas(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_sla numeric, p_etapas text[]) from public, anon;
grant execute on function public.abiertas(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_sla numeric, p_etapas text[]) to authenticated;
revoke execute on function public.abiertas__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_sla numeric, p_etapas text[]) from public, anon, authenticated;
-- abiertas_graficos
alter function public.abiertas_graficos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_etapas text[]) rename to abiertas_graficos__calc;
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
  r := public.abiertas_graficos__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta, p_tipos => p_tipos, p_canales => p_canales, p_todo => p_todo, p_etapas => p_etapas);
  perform public.cache_guardar('abiertas_graficos', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.abiertas_graficos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_etapas text[]) from public, anon;
grant execute on function public.abiertas_graficos(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_etapas text[]) to authenticated;
revoke execute on function public.abiertas_graficos__calc(p_pais smallint, p_desde date, p_hasta date, p_tipos text[], p_canales text[], p_todo boolean, p_etapas text[]) from public, anon, authenticated;
-- rechazos_serie
alter function public.rechazos_serie(p_pais smallint, p_desde date, p_hasta date) rename to rechazos_serie__calc;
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
  r := public.rechazos_serie__calc(p_pais => p_pais, p_desde => p_desde, p_hasta => p_hasta);
  perform public.cache_guardar('rechazos_serie', p_pais, v_llamada, r);
  return r;
end $f$;
revoke execute on function public.rechazos_serie(p_pais smallint, p_desde date, p_hasta date) from public, anon;
grant execute on function public.rechazos_serie(p_pais smallint, p_desde date, p_hasta date) to authenticated;
revoke execute on function public.rechazos_serie__calc(p_pais smallint, p_desde date, p_hasta date) from public, anon, authenticated;
