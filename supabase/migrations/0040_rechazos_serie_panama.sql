-- 0040_rechazos_serie_panama.sql
-- Rechazos por día y por regla (Regla_Nombre) de Panamá, desde v_rechazos_con_motivo_pa_V3.
--   * rechazo_regla_diario: agregado (dia, regla) con una fila por solicitud (la regla de mayor prioridad).
--     Lo carga el proceso externo; la app solo lee.
--   * rechazos_serie(): total, serie diaria y ranking por regla del rango. SECURITY INVOKER: respeta la RLS.
-- Otros países se consolidan después en esta misma tabla.

create table if not exists public.rechazo_regla_diario (
    id_pais      smallint not null references public.pais(id_pais),
    dia          date     not null,
    regla        text     not null,
    solicitudes  integer  not null,
    cargado_en   timestamptz not null default now(),
    constraint pk_rechazo_regla_diario primary key (id_pais, dia, regla)
);

create index if not exists ix_rechazo_regla_diario_dia on public.rechazo_regla_diario (id_pais, dia);

alter table public.rechazo_regla_diario enable row level security;

create policy rechazo_regla_diario_lectura on public.rechazo_regla_diario for select to authenticated
    using (id_pais in (select public.paises_del_usuario()));

create or replace function public.rechazos_serie(
    p_pais   smallint,
    p_desde  date,
    p_hasta  date
)
returns json
language sql
stable
security invoker
set search_path = public
as $$
with base as (
    select dia, regla, solicitudes
    from public.rechazo_regla_diario
    where id_pais = p_pais and dia between p_desde and p_hasta
),
por_dia as (
    select dia, sum(solicitudes)::int as solicitudes from base group by dia
),
por_regla as (
    select regla, sum(solicitudes)::int as solicitudes from base group by regla
)
select json_build_object(
    'total', coalesce((select sum(solicitudes) from base), 0),
    'por_dia', coalesce((select json_agg(json_build_object('dia', dia, 'solicitudes', solicitudes) order by dia)
                         from por_dia), '[]'::json),
    'por_regla', coalesce((select json_agg(json_build_object('regla', regla, 'solicitudes', solicitudes)
                                           order by solicitudes desc, regla)
                           from por_regla), '[]'::json)
);
$$;

grant execute on function public.rechazos_serie(smallint, date, date) to authenticated;
