-- 0046_cambios_de_logica.sql (2026-12-26): qué pasa con los resultados guardados cuando cambia una regla.
-- Los resultados guardados (0044) y el histórico congelado (0045) se calcularon con la regla vigente en su momento.
-- cache_revisar() (la llama el worker al empezar cada corrida):
--   1. Guarda una huella (md5 del código) de cada <función>__calc y de refrescar_resumen.
--   2. Si la huella cambió (una migración nueva cambió la regla): borra los resultados guardados de esa función, también
--      los congelados; si cambió refrescar_resumen, borra los meses del resumen anteriores al detalle. El worker los
--      vuelve a calcular trayendo cada mes del DWH (completar_historico: 2 meses por país por día, o --historico).
--   3. Avisa si una función envolvente ya no usa los resultados guardados (una migración la reemplazó en lugar de
--      cambiar <función>__calc).
-- Regla para las migraciones nuevas: para cambiar la lógica de una función pesada, se reemplaza public.<función>__calc
-- (misma firma). La función pública (envolvente) no se toca.

create table if not exists public.cache_version (
  fn          text primary key,
  huella      text not null,
  revisado_en timestamptz not null default now()
);
alter table public.cache_version enable row level security;
revoke all on public.cache_version from anon, authenticated;

create or replace function public.cache_revisar()
returns text language plpgsql volatile security definer set search_path = public as $f$
declare
  x record; v_previa text; cambios text[] := '{}'; avisos text[] := '{}'; nuevas int := 0; borrados int; p smallint;
begin
  for x in
    select regexp_replace(c.proname, '__calc$', '') as fn, md5(pg_get_functiondef(c.oid)) as huella,
           (select pg_get_functiondef(w.oid) from pg_proc w join pg_namespace wn on wn.oid = w.pronamespace
            where wn.nspname = 'public' and w.proname = regexp_replace(c.proname, '__calc$', '') limit 1) as envolvente
    from pg_proc c join pg_namespace n on n.oid = c.pronamespace
    where n.nspname = 'public' and c.prokind = 'f' and c.proname like '%\_\_calc'
    union all
    select 'refrescar_resumen', md5(pg_get_functiondef('public.refrescar_resumen(smallint)'::regprocedure)), null
  loop
    if x.fn <> 'refrescar_resumen' and (x.envolvente is null or x.envolvente not like '%cache_leer%') then
      avisos := avisos || format('%s: la función pública ya no usa los resultados guardados (¿una migración la reemplazó?)', x.fn);
    end if;
    select huella into v_previa from public.cache_version where fn = x.fn;
    if v_previa is null then
      insert into public.cache_version (fn, huella) values (x.fn, x.huella);
      nuevas := nuevas + 1;
    elsif v_previa <> x.huella then
      if x.fn = 'refrescar_resumen' then
        borrados := 0;
        for p in select distinct id_pais from public.resumen_mensual loop
          delete from public.resumen_mensual where id_pais = p and mes < public.ventana_inicio(p);
          borrados := borrados + 1;
        end loop;
        cambios := cambios || format('refrescar_resumen cambió: histórico del resumen borrado en %s países, se rehace', borrados);
      else
        delete from public.cache_resultado where fn = x.fn;
        get diagnostics borrados = row_count;
        cambios := cambios || format('%s cambió: %s resultados guardados borrados, se rehacen', x.fn, borrados);
      end if;
      update public.cache_version set huella = x.huella, revisado_en = now() where fn = x.fn;
    else
      update public.cache_version set revisado_en = now() where fn = x.fn;
    end if;
  end loop;
  return case when cardinality(cambios) = 0 and cardinality(avisos) = 0
              then format('Reglas sin cambios (%s huellas nuevas)', nuevas)
              else array_to_string(cambios || avisos, ' | ') end;
end $f$;
revoke execute on function public.cache_revisar() from public, anon, authenticated;

-- Rehacer todo el histórico (cambio en la carga del DWH: consulta o transformación): borra los resultados congelados
-- y los meses del resumen anteriores al detalle. El worker los recalcula (--historico).
create or replace function public.historico_borrar(p_pais smallint default null)
returns text language plpgsql volatile security definer set search_path = public as $f$
declare n_cache int; n_resumen int;
begin
  delete from public.cache_resultado c
  where (p_pais is null or c.id_pais = p_pais) and public.cache_desde(c.llamada) < public.ventana_inicio(c.id_pais);
  get diagnostics n_cache = row_count;
  delete from public.resumen_mensual r
  where (p_pais is null or r.id_pais = p_pais) and r.mes < public.ventana_inicio(r.id_pais);
  get diagnostics n_resumen = row_count;
  return format('Histórico borrado: %s resultados congelados y %s filas de resumen; correr --historico para rehacerlo',
                n_cache, n_resumen);
end $f$;
revoke execute on function public.historico_borrar(smallint) from public, anon, authenticated;
