# Administración de usuarios de Tiempos

Este documento explica qué tipos de usuario existen en el sitio y cómo agregarlos, cambiarlos y quitarlos.
Los scripts son SQL y se corren en el **SQL Editor del proyecto de tiempos** de Supabase.

---

## 1. Dos cosas distintas que se administran

| Qué es | Dónde vive | Para qué sirve |
|---|---|---|
| **Usuario de acceso** (persona que entra al sitio) | `auth.users`, `perfil`, `acceso_pais` | Iniciar sesión y ver países |
| **Usuario operativo** (persona que aparece en los datos del DWH) | `usuario_operativo` | Clasificar analistas, jefaturas y canal en Equipo y DAC |

Una persona puede ser las dos cosas, pero no es obligatorio. Un analista del DWH no necesita cuenta para aparecer en las métricas, y una persona con cuenta no siempre es analista.

---

## 2. Tipos de usuario de acceso

| Tipo | `perfil.es_admin` | `acceso_pais` | Qué puede hacer |
|---|---|---|---|
| **Super admin** | `true` | Opcional | Ve todos los países, administra perfiles y accesos de todos |
| **Admin de país** | `false` | `es_admin_pais = true` en ese país | Ve ese país, cambia Parámetros de ese país (asuetos, reglas, clasificación de usuarios operativos) |
| **Lector de un país** | `false` | `es_admin_pais = false` en **un solo** país | Ve las páginas de ese país, sin cambiar Parámetros |
| **Lector de todos los países** | `false` | `es_admin_pais = false` en **los cuatro** países | Ve las páginas de todos los países, sin cambiar Parámetros |
| **Sin acceso** | `false` | Sin filas | Ve el mensaje "Tu cuenta todavía no tiene acceso a ningún país" |
| **Inactivo** | `activo = false` | Cualquiera | No puede entrar ni ver datos, aunque tenga accesos |

**Diferencia clave**: "lector de todos los países" y "super admin" no son lo mismo. El lector de todos los países solo ve datos de los cuatro países, sin cambiar nada. El super admin, además, administra perfiles y accesos de todos.

Una persona puede tener varios países. Puede ser admin en uno y lector en otro. Por ejemplo: admin de El Salvador y lectora de Nicaragua.

Solo el **super admin** puede crear perfiles y dar o quitar accesos. Los admins de país solo administran la clasificación y los parámetros de su país. Esto lo controlan las políticas de seguridad (RLS) de la base.

**Países (id_pais):** 1 = Costa Rica, 2 = Panamá, 3 = Nicaragua, 4 = El Salvador.

---

## 3. Paso previo: crear la cuenta de inicio de sesión

Los scripts de esta guía asumen que la cuenta ya existe en Supabase Auth. Para crearla:

1. En el dashboard de Supabase del proyecto de tiempos, entra a **Authentication → Users**.
2. Usa **Add user → Create new user**. Escribe el correo de la persona y la contraseña genérica que le asignas. Marca **Auto Confirm User** para que pueda entrar sin verificar correo. No se envían invitaciones.
3. Luego corre el script de alta (sección 4.2) con ese mismo correo.
4. Entrega la contraseña genérica a la persona por un canal seguro. Al entrar por primera vez, la app le pide crear su propia contraseña (por eso el script 4.2 pone `debe_cambiar_clave = true`).

Si el correo no existe en Auth, los scripts no hacen nada y no dan error. Revisa siempre el mensaje "Success. No rows returned" o el número de filas afectadas.

---

## 4. Scripts

Reemplaza `'correo@ejemplo.com'`, `'Nombre Apellido'` y el número de país en cada script.

### 4.1 Ver todos los usuarios de acceso y sus países

```sql
select
  u.email,
  p.nombre,
  p.es_admin      as super_admin,
  p.activo,
  coalesce(
    string_agg(
      pa.id_pais::text || case when pa.es_admin_pais then ' (admin)' else ' (lector)' end,
      ', ' order by pa.id_pais
    ),
    'sin países'
  ) as accesos
from public.perfil p
join auth.users u on u.id = p.user_id
left join public.acceso_pais pa on pa.user_id = p.user_id
group by u.email, p.nombre, p.es_admin, p.activo
order by u.email;
```

### 4.2 Alta de un usuario (perfil)

```sql
insert into public.perfil (user_id, nombre, debe_cambiar_clave)
select id, 'Nombre Apellido', true
from auth.users
where email = 'correo@ejemplo.com'
on conflict (user_id) do update
  set nombre = excluded.nombre, activo = true, debe_cambiar_clave = true, actualizado_en = now();
```

`debe_cambiar_clave = true` obliga a la persona a crear su propia contraseña en el primer inicio de sesión. Hasta que lo haga, la app solo muestra la pantalla de cambio de contraseña.

Después de esto la persona no ve datos todavía. Falta darle al menos un país (4.3).

### 4.2b Obligar a cambiar la contraseña a alguien que ya existe

```sql
update public.perfil p
set debe_cambiar_clave = true, actualizado_en = now()
from auth.users u
where u.id = p.user_id and u.email = 'correo@ejemplo.com';
```

Úsalo cuando le asignas una contraseña genérica nueva a alguien que ya tiene cuenta.

### 4.3 Dar acceso a un país (como lector)

```sql
insert into public.acceso_pais (user_id, id_pais, es_admin_pais)
select u.id, 3, false          -- 3 = Nicaragua; cambia el número del país
from auth.users u
where u.email = 'correo@ejemplo.com'
on conflict (user_id, id_pais) do nothing;
```

### 4.3b Dar lectura de TODOS los países (lector de todos los países)

Da acceso como lector a los cuatro países de una vez. No cambia Parámetros en ninguno.

```sql
insert into public.acceso_pais (user_id, id_pais, es_admin_pais)
select u.id, p.id_pais, false
from auth.users u
cross join public.pais p
where u.email = 'correo@ejemplo.com'
on conflict (user_id, id_pais) do nothing;
```

Si después se agrega un país nuevo, hay que volver a correr este script para esa persona.

### 4.3c Quitar la lectura de todos los países

```sql
delete from public.acceso_pais pa
using auth.users u
where u.id = pa.user_id and u.email = 'correo@ejemplo.com';
```

Esto quita todos sus países. Si solo debe perder algunos, usa 4.6 para cada país.

### 4.4 Dar acceso como admin de un país

```sql
insert into public.acceso_pais (user_id, id_pais, es_admin_pais)
select u.id, 3, true
from auth.users u
where u.email = 'correo@ejemplo.com'
on conflict (user_id, id_pais) do update
  set es_admin_pais = true;
```

### 4.5 Cambiar un lector a admin de país (o al revés)

Pasar a admin:

```sql
update public.acceso_pais pa
set es_admin_pais = true
from auth.users u
where u.id = pa.user_id and u.email = 'correo@ejemplo.com' and pa.id_pais = 3;
```

Quitar admin (queda como lector):

```sql
update public.acceso_pais pa
set es_admin_pais = false
from auth.users u
where u.id = pa.user_id and u.email = 'correo@ejemplo.com' and pa.id_pais = 3;
```

### 4.6 Quitar acceso a un país

```sql
delete from public.acceso_pais pa
using auth.users u
where u.id = pa.user_id and u.email = 'correo@ejemplo.com' and pa.id_pais = 3;
```

### 4.7 Hacer super admin

```sql
update public.perfil p
set es_admin = true, actualizado_en = now()
from auth.users u
where u.id = p.user_id and u.email = 'correo@ejemplo.com';
```

### 4.8 Quitar super admin

```sql
update public.perfil p
set es_admin = false, actualizado_en = now()
from auth.users u
where u.id = p.user_id and u.email = 'correo@ejemplo.com';
```

### 4.9 Desactivar a una persona (sin borrarla)

Recomendado cuando alguien deja de trabajar. Conserva su historial y puede reactivarse después.

```sql
update public.perfil p
set activo = false, actualizado_en = now()
from auth.users u
where u.id = p.user_id and u.email = 'correo@ejemplo.com';
```

### 4.10 Reactivar a una persona

```sql
update public.perfil p
set activo = true, actualizado_en = now()
from auth.users u
where u.id = p.user_id and u.email = 'correo@ejemplo.com';
```

### 4.11 Eliminar a una persona por completo

**Destructivo.** Borra la cuenta de inicio de sesión, su perfil y todos sus accesos. No se puede deshacer. Para la mayoría de los casos usa la desactivación (4.9).

```sql
delete from auth.users where email = 'correo@ejemplo.com';
```

Los registros de `perfil` y `acceso_pais` se borran solos por la relación en cascada.

---

## 5. Usuarios operativos (clasificación de analistas y jefaturas)

Estos no entran al sitio. Se clasifican desde **Parámetros → Clasificación de usuarios**, que es la forma recomendada. Los scripts son para casos puntuales o revisiones.

Roles válidos: `DAC` (analista, cuenta en Equipo y DAC), `JEFATURA DAC`, `JEFATURA`, `OTRO`, o nulo (sin rol). `ANALISTA` no es válido para el cálculo de DAC.

### 5.1 Ver la clasificación de un país

```sql
select usuario, canal, rol, activo
from public.usuario_operativo
where id_pais = 3          -- cambia el país
order by rol nulls first, usuario;
```

### 5.2 Clasificar o cambiar un usuario operativo

```sql
insert into public.usuario_operativo (id_pais, usuario, canal, rol, activo)
values (3, 'NOMBRE TAL COMO APARECE EN EL DWH', 'CANAL', 'DAC', true)
on conflict (id_pais, usuario) do update
  set canal = excluded.canal, rol = excluded.rol, activo = excluded.activo, actualizado_en = now();
```

El nombre debe coincidir **exactamente** con el que aparece en los datos del DWH. Si no coincide, la persona no se cuenta en las métricas.

### 5.3 Quitar la clasificación de un usuario operativo

```sql
delete from public.usuario_operativo
where id_pais = 3 and usuario = 'NOMBRE TAL COMO APARECE EN EL DWH';
```

Si el usuario sigue en los datos, volverá a aparecer en "Sin clasificar" en Parámetros.

---

## 6. Problemas frecuentes

- **La persona entra y dice "no tiene acceso a ningún país"**: falta el script 4.3 o 4.4 para su país.
- **Entra, ve el país, pero las cifras de Equipo y DAC no le aparecen a ella**: revisa que el nombre en `usuario_operativo` coincida con el DWH (5.2), y que el rol sea `DAC`.
- **Un admin de país no puede cambiar Parámetros**: revisa en 4.1 que tenga `(admin)` en ese país. Un lector no puede editar.
- **Quien debía ver todo no ve un país**: revisa que no esté inactiva (`activo = false`) y que tenga su acceso en 4.1.
- **Ya no debería entrar y sigue entrando**: desactívala con 4.9. Desactivar corta el acceso a los datos de inmediato.

---

## 7. Buenas prácticas

- Asigna el mínimo de acceso: lector por defecto, admin de país solo a quien administra Parámetros.
- Usa desactivar (4.9) antes que eliminar (4.11).
- Revisa el listado de 4.1 cada cierto tiempo y desactiva a quien ya no trabaja.
- Super admin: pocas personas. Solo ellas pueden dar o quitar accesos.
