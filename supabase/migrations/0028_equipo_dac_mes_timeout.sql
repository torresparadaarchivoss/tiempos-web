-- 0028_equipo_dac_mes_timeout.sql
-- equipo_dac_mes tarda ~12 s en Nicaragua y no tenía límite propio: el rol authenticated de Supabase
-- corta a los 8 s por defecto y la página Equipo y DAC mostraba "canceling statement due to statement timeout".
-- Igual que equipo_dac y equipo, se le da un límite de 90 s.
alter function public.equipo_dac_mes(smallint, text[]) set statement_timeout = '90s';
