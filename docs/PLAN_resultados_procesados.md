# Tiempos: espacio, timeouts y resultados procesados (2026-12-26)

## Diagnóstico (base de Supabase de tiempos)
- **466 MB de 500 MB** del plan gratuito. `ciclo_estado` 303 MB (169 de datos + 135 de índices) y `solicitud` 105 MB: el 88 % de la base es detalle por solicitud y movimiento.
- **Tablas infladas:** `ciclo_estado` tiene 77 MB de datos reales pero ocupa 169; `solicitud` 26 contra 67. Causa: `aplicar_ventana` actualizaba cada día todas las filas aunque no cambiaran (cada actualización deja una fila muerta).
- **Índice sin uso:** `ix_ciclo_estado_pais_fecha`, 52 MB y 10 usos en total.
- **Timeouts:** el rol `authenticated` corta a los 8 s. El `set statement_timeout = '90s'` de las funciones no alarga ese límite (el reloj arranca con el valor del rol). `equipo` y `equipo_dac` tardaban 45 a 83 s.
- **Histórico:** `refrescar_resumen` borraba todo `resumen_mensual` del país; cuando un mes salía de la ventana, se perdía su resumen.

## Fase 1: migraciones 0041 a 0043 — APLICADAS 2026-12-26 (base 422 → 153 MB; equipo_dac del mes 14 s CR, 6 s NI)
| Migración | Qué hace | Efecto esperado |
|---|---|---|
| 0041 | Borra el índice sin uso; `aplicar_ventana` solo actualiza filas que cambiaron | -52 MB al instante; la base deja de inflarse |
| VACUUM FULL | `solicitud` y luego `ciclo_estado` (en ese orden, para no pasar el límite durante la compactación) | 466 → unos 230 MB |
| 0042 | `authenticated` a 90 s (anon sigue en 3 s) | Se acaban los «canceling statement due to statement timeout» |
| 0043 | `refrescar_resumen` recalcula solo los meses del detalle y conserva los anteriores | Resumen y Comparativo con histórico que no se pierde |

## Fase 2: resultados procesados — 0044 escrita (2026-12-26)

Hecho en la 0044: las 12 funciones pesadas devuelven resultados guardados (`cache_resultado`) con la misma firma; el worker renueva los del país después de cada carga (`cache_renovar`: las llamadas usadas en los últimos 7 días). Hecho el mismo día: histórico 2026 cargado (12 meses de resumen por país), ventana de detalle de 1 mes para los 4 países (luego 2: el mes en curso y el anterior, para que la web abra en el mes en curso y compare con el periodo anterior) y tablas compactadas. **Base: 87 MB** (arrancó en 466).

Plan original:
Mismo principio que cartera: la nube guarda resultados, y el detalle solo lo que hace falta para operar.
1. **Precalcular las funciones pesadas** (`equipo`, `equipo_dac`, `equipo_dac_mes`, `lead_time_periodo`, `insights`) al terminar cada carga, por país y por mes, en tablas de resultado (`resultado_equipo_mes`, …). La web lee la tabla (milisegundos) y solo calcula en vivo los filtros fuera de lo precalculado.
2. **Histórico de esas tablas:** como `resumen_mensual` desde la 0043, los meses que salen de la ventana se conservan.
3. **Achicar la ventana de detalle** cuando lo anterior esté listo: Consulta (una solicitud), Abiertas y Cuellos necesitan detalle reciente; el histórico sale de los resultados. Con 1 a 2 meses de detalle por país la base quedaría muy por debajo del límite.
4. **Paridad:** cada tabla precalculada se compara con la función en vivo antes de que la web la use (como `test_paridad.py` en cartera).

## Operación
- Worker: controles de calidad por país, `worker/.venv`, estado y aviso (ver CLAUDE.md).
- Vigilar el tamaño: `select pg_size_pretty(pg_database_size(current_database()))`.
