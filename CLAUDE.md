# tiempos_web

Dashboard de tiempos de formalización (Instacredit). Migración de Power BI a web.

## Estructura

- `app/`: frontend React 19 + Vite + TypeScript, con Supabase como backend (`@supabase/supabase-js`).
- `supabase/migrations/`: migraciones SQL numeradas (`0001_...` a `0043_...`). 0041 a 0043 (espacio, timeout de la web, histórico de resumen): ver `docs/PLAN_resultados_procesados.md`.
- `supabase/seed/`: datos de arranque y sintéticos (super admin, datos de prueba, corrección de id DWH).
- `worker/`: carga desde el DWH a Supabase (`actualizar_tiempos.py`, SQL en `worker/sql/`).
- `scripts/`: utilidades del repo.

## Comandos (desde `app/`)

- `npm run dev`: servidor de desarrollo (Vite).
- `npm run build`: `tsc -b && vite build`.
- `npm run lint`: oxlint.
- `npm run preview`: sirve el build.

## Migraciones

- Aplicar en orden numérico, sin saltar números. Las seeds van después de las migraciones que necesitan.
- Opciones: psycopg contra la base, o pegar el SQL en el SQL editor de Supabase.
- Claude no aplica migraciones ni seeds contra la base. Solo las escribe o revisa, y el usuario las ejecuta.
- **Cambiar una regla de una función pesada** (equipo, equipo_dac, equipo_dac_tiempos, equipo_dac_mes, cuellos, lead_time_periodo, insights, insights_distribucion, pendientes_generados, abiertas, abiertas_graficos, rechazos_serie): la migración reemplaza `public.<función>__calc` con la misma firma. La función pública es la envolvente de los resultados guardados (0044) y no se toca. El worker detecta el cambio al empezar (`cache_revisar`, 0046), borra los resultados guardados de esa función (también el histórico) y los rehace: hasta 2 meses por país por día, o todo con `python worker/actualizar_tiempos.py --historico`. Igual con `refrescar_resumen` (histórico del resumen).
- **Cambiar la consulta del DWH o `transformar`** (afecta el detalle de todos los meses): correr `python worker/actualizar_tiempos.py --rehacer-historico`, que borra el histórico congelado y lo rearma.
- Si el log dice «la función pública ya no usa los resultados guardados», una migración reemplazó la envolvente: volver a aplicar la envolvente de la 0045 para esa función.

## Worker

- `python worker/actualizar_tiempos.py`: carga real a Supabase.
- `python worker/actualizar_tiempos.py --simular`: trae del DWH y muestra conteos, sin escribir en Supabase. Usarlo para validar antes de una carga real.
- Tarea programada «Tiempos DWH to Supabase»: `worker/actualizar_tiempos.bat` a las 09:00. Escribe en `worker/actualizar_tiempos.log`.
- Credenciales del worker: en su archivo de configuración local, nunca en el repo.

## Reglas de negocio

Fuente de verdad: `C:\Users\jctorresp\Videos\Vault\boveda_tiempos\05_Reglas_de_negocio.md` (origen en el DWH: `09_Origen_DWH.md`; metodología: `10_Metodologia_calculo.md`). Si una regla cambia, se actualiza ahí primero. Resumen de las más sensibles:

- Horas hábiles: L–V 8:00 a 17:00 (9 HH) y sábado 8:00 a 12:00 (4 HH); domingo y asuetos no cuentan (consulta del DWH, `core/model.py` y Supabase). Asuetos por país: CTE `asuetos` de `worker/sql/carga_tiempos.sql` filtrada por `@IdPais` (ids DWH 1 CR · 2 NI · 3 PA · 4 SV), igual a la tabla `asueto`; los de 2027 se agregan en ambos. Horas pico y capacidad: L–V, 9 HH.
- Reloj de formalización: hasta el primer ingreso a FORMALIZADO (`ESTADO_CORTE` en el worker).
- SLA: 24 HH hábiles.
- Prueba: se excluye lo que contenga "PRUEBA" (resultado, estado o tipo) solo en la sección Equipo y DAC (migración 0020).
- Promedios (no medianas) en Equipo y DAC.
- Horas menores a 1 HH se muestran en minutos.

## Seguridad

- RLS activo en todas las tablas. Nueva tabla = RLS en la misma migración.
- Funciones `security definer` internas: `revoke execute` a `anon` y `authenticated`.
- Nunca credenciales, claves, tokens ni `.env` en el repo. No leer ni mostrar archivos `.env`, credenciales o contraseñas.
- Push a remoto solo con autorización explícita del usuario. Commits locales sí son parte del flujo normal, pero no se hacen sin pedirlos.

## Forma de trabajar

- El usuario prefiere resultados concretos y cifras validadas. Antes de dar un número, verificarlo contra el DWH o la base, y decir de dónde sale.
- Respuestas directas, en español, con "vos" cuando hablemos con el usuario.
- Si algo no se pudo validar, decirlo en vez de estimarlo.
