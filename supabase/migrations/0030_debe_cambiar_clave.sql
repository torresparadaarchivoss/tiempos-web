-- 0030_debe_cambiar_clave.sql
-- Obliga a cambiar la contraseña genérica en el primer inicio de sesión.
-- perfil.debe_cambiar_clave = true: la app muestra solo la pantalla de cambio de contraseña.
-- La persona no puede editar su perfil (las políticas solo dejan al super admin), así que
-- la marca se quita con una función SECURITY DEFINER que solo afecta a quien la llama.

alter table public.perfil add column if not exists debe_cambiar_clave boolean not null default false;

create or replace function public.marcar_clave_cambiada()
returns void
language sql
security definer
set search_path = public
as $$
  update public.perfil
     set debe_cambiar_clave = false, actualizado_en = now()
   where user_id = auth.uid();
$$;

revoke execute on function public.marcar_clave_cambiada() from anon;
grant execute on function public.marcar_clave_cambiada() to authenticated;

notify pgrst, 'reload schema';
