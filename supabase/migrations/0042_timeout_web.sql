-- 0042_timeout_web.sql (2026-12-26): «canceling statement due to statement timeout» en la web.
-- Causa: la web llama a las funciones como rol authenticated, que tiene statement_timeout = 8s (anon 3s). El
-- «set statement_timeout = '90s'» de las funciones (migraciones 0017 a 0039) NO alarga el límite de la consulta que
-- ya está corriendo: el reloj arranca con el valor del rol al empezar el pedido. equipo y equipo_dac tardaban entre
-- 45 y 83 s (pg_stat_statements), así que se cortaban a los 8 s.
-- Arreglo: el rol authenticated pasa a 90 s, el mismo valor que ya pedían las funciones. anon sigue en 3 s.
-- Después de la 0041 (tablas compactadas) las funciones deberían tardar menos; la solución de fondo es precalcular
-- (ver docs/PLAN_resultados_procesados.md).
alter role authenticated set statement_timeout = '90s';
notify pgrst, 'reload config';
