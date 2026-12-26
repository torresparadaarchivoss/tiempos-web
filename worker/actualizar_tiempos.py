"""Actualiza Tiempos (tiempos_web) desde el DWH con ventana móvil.

Flujo: DWH (solo lectura, consulta worker/sql/carga_tiempos.sql) -> tablas stg_* de Supabase -> aplicar_ventana().
La limpieza de meses la hace la base (migración 0018). Se carga país por país para que la tabla de paso no
ocupe el espacio de todos los países a la vez. Las credenciales NO están en este archivo: se leen del
Administrador de credenciales de Windows por el nombre indicado en config.toml.

Uso:
  python worker/actualizar_tiempos.py            carga real
  python worker/actualizar_tiempos.py --simular  trae del DWH y muestra conteos, sin escribir en Supabase
"""
from __future__ import annotations

import argparse
import re
import io
import logging
import tomllib
from datetime import date
from pathlib import Path

import pandas as pd

# psycopg, pyodbc y win32cred se importan donde se usan: así las pruebas de las funciones puras corren en CI (Linux).

RAIZ = Path(__file__).resolve().parent
ESTADO_CORTE = "FORMALIZADO"
MESES = 2
# (id en el DWH, id en Supabase, meses de ventana de detalle). Desde el 2026-12-26 todos guardan el mes en curso y el
# anterior (la web abre en el mes en curso y compara con el periodo anterior en vivo); los meses más viejos quedan
# como resultados calculados y congelados (histórico, migraciones 0043 a 0046).
PAISES = [(1, 1, MESES), (2, 3, MESES), (3, 2, MESES), (4, 4, MESES)]
TABLAS = ["stg_ciclo_estado", "stg_solicitud", "stg_estado_catalogo", "stg_usuario_real"]
ENTEROS = ("integer", "bigint", "smallint")

log = logging.getLogger("tiempos")


def credencial(nombre: str) -> tuple[str, str]:
    """Usuario y contraseña de una credencial genérica del Administrador de credenciales de Windows."""
    import win32cred
    c = win32cred.CredRead(TargetName=nombre, Type=win32cred.CRED_TYPE_GENERIC)
    blob = c["CredentialBlob"]
    try:
        clave = blob.decode("utf-16-le")
    except UnicodeDecodeError:
        clave = blob.decode("utf-8")
    return c["UserName"], clave


def inicio_ventana(hoy: date, meses: int = MESES) -> date:
    """Primer día del mes más antiguo de la ventana: el mes en curso y los meses-1 anteriores."""
    anio, mes = hoy.year, hoy.month - (meses - 1)
    while mes <= 0:
        mes += 12
        anio -= 1
    return date(anio, mes, 1)


def leer_dwh(cfg: dict, id_dwh: int, desde: date, hasta: date = date(9999, 12, 31)) -> tuple[pd.DataFrame, ...]:
    """Ejecuta la consulta del lote y devuelve sus cuatro conjuntos: ciclo, solicitudes, estados y usuarios.
    hasta es exclusivo (solicitudes creadas antes de esa fecha); la carga diaria lo deja abierto."""
    usuario, clave = credencial(cfg["credencial"])
    cadena = (f"DRIVER={{{cfg['driver']}}};SERVER={cfg['server']};DATABASE={cfg['database']};"
              f"Encrypt=yes;TrustServerCertificate=yes;UID={usuario};PWD={clave};")
    import pyodbc
    sql = (RAIZ / "sql" / "carga_tiempos.sql").read_text(encoding="utf-8-sig")
    with pyodbc.connect(cadena, timeout=30) as cn:
        cur = cn.cursor()
        cur.execute(sql, (id_dwh, desde, ESTADO_CORTE, hasta))
        conjuntos = []
        while True:
            if cur.description:
                cols = [c[0] for c in cur.description]
                conjuntos.append(pd.DataFrame.from_records(cur.fetchall(), columns=cols))
            if not cur.nextset():
                break
    if len(conjuntos) != 4:
        raise RuntimeError(f"La consulta devolvió {len(conjuntos)} conjuntos; se esperaban 4")
    return tuple(conjuntos)


def transformar(ciclo: pd.DataFrame, sol: pd.DataFrame, est: pd.DataFrame, usu: pd.DataFrame, id_sb: int) -> dict:
    """Arma las cuatro tablas de paso para un país. Los nombres salen de los catálogos del propio DWH."""
    nombre_estado = dict(zip(est["ID_ESTADO"], est["ESTADO"]))
    usu_ok = usu[usu["ID_USUARIO"].notna()]
    nombre_usu = dict(zip(usu_ok["ID_USUARIO"], usu_ok["USUARIO"]))

    c = ciclo.rename(columns=str.lower).copy()
    c["estado"] = c["id_estado"].map(nombre_estado)
    c["estado_destino"] = c["id_estado_destino"].map(nombre_estado)
    c["usuario_modifica"] = c["id_usuario_modifica"].map(nombre_usu)
    c["id_pais"] = id_sb

    s = sol.rename(columns=str.lower).drop(columns=["cliente"], errors="ignore")  # dato personal: nunca sale del DWH
    s["id_pais"] = id_sb
    s["creacion_posterior_a_primer_mov"] = 0

    e = pd.DataFrame({"id_pais": id_sb, "id_estado": est["ID_ESTADO"], "nombre": est["ESTADO"]})
    u = pd.DataFrame({"id_pais": id_sb, "id_usuario": usu_ok["ID_USUARIO"], "nombre": usu_ok["USUARIO"]})
    u = u.drop_duplicates(subset=["id_pais", "id_usuario"])

    return {"stg_ciclo_estado": c, "stg_solicitud": s, "stg_estado_catalogo": e, "stg_usuario_real": u}


# ----------------------------------------------------------------------------- controles de calidad
DIAS_SIN_MOVIMIENTO_MAX = 4   # el último movimiento del país no puede ser más viejo (fines de semana y asuetos caben)
CAIDA_MAX = 0.20              # solicitudes de la ventana: no pueden caer más del 20 % contra lo ya cargado
MINIMO_PARA_CAIDA = 50        # con menos solicitudes cargadas (inicio de mes) no se mide la caída


def controlar(tablas: dict[str, pd.DataFrame], hoy: date, cargadas: int | None = None, frescura: bool = True) -> list[str]:
    """Fallas de calidad de la carga de un país (lista vacía = OK). cargadas: solicitudes de la ventana que ya están en
    Supabase (None en la simulación, que no se conecta)."""
    fallas = []
    s, c = tablas["stg_solicitud"], tablas["stg_ciclo_estado"]
    if s.empty:
        fallas.append("el DWH no devolvió solicitudes para la ventana")
        return fallas
    if s["solicitud"].isna().any():
        fallas.append(f"{int(s['solicitud'].isna().sum())} solicitudes sin número")
    claves = [x for x in ("solicitud", "id_movimiento") if x in c]
    if claves and c[claves].isna().any(axis=None):
        fallas.append("movimientos con solicitud o id_movimiento vacíos")
    ultimo = pd.to_datetime(s.get("fecha_ultimo_mov"), errors="coerce").max()
    if frescura and pd.notna(ultimo) and (pd.Timestamp(hoy) - ultimo.normalize()).days > DIAS_SIN_MOVIMIENTO_MAX:
        fallas.append(f"el último movimiento es del {ultimo:%Y-%m-%d} (más de {DIAS_SIN_MOVIMIENTO_MAX} días)")
    if cargadas is not None and cargadas >= MINIMO_PARA_CAIDA and len(s) < cargadas * (1 - CAIDA_MAX):
        fallas.append(f"caída de solicitudes: {cargadas:,} cargadas y el DWH trae {len(s):,} ({1 - len(s) / cargadas:.0%})")
    return fallas


def cargadas_en_supabase(conn, id_sb: int, desde: date) -> int:
    with conn.cursor() as cur:
        cur.execute("select count(*) from public.solicitud where id_pais = %s and fecha_creacion >= %s", (id_sb, desde))
        return int(cur.fetchone()[0])


def revisar_reglas(conn, rehacer: bool = False) -> None:
    """Migración 0046: si cambió la regla de una función (su código), borra sus resultados guardados para que se
    rehagan; avisa si una función pública ya no usa los resultados guardados. Con rehacer, borra todo el histórico
    congelado (cambio en la consulta del DWH o en transformar). Si falla (o la 0046 no está), solo advierte."""
    try:
        with conn.cursor() as cur:
            if rehacer:
                cur.execute("select public.historico_borrar()")
                log.info("%s", cur.fetchone()[0])
            cur.execute("select public.cache_revisar()")
            r = cur.fetchone()[0]
        conn.commit()
        (log.warning if "cambió" in r or "ya no usa" in r else log.info)("Reglas: %s", r)
    except Exception as exc:  # noqa: BLE001
        conn.rollback()
        log.warning("No se revisaron los cambios de reglas: %s", exc)


def renovar_cache(conn, id_sb: int) -> None:
    """Resultados precalculados (migración 0044): borra los del país y recalcula las llamadas usadas en los últimos 7
    días, para que la web las sirva al instante. Si falla (o la 0044 no está), solo queda una advertencia."""
    try:
        with conn.cursor() as cur:
            cur.execute("select public.cache_renovar(%s::smallint)", (id_sb,))
            log.info("%s", cur.fetchone()[0])
        conn.commit()
    except Exception as exc:  # noqa: BLE001
        conn.rollback()
        log.warning("País %s: no se renovaron los resultados precalculados: %s", id_sb, exc)


# ----------------------------------------------------------------------------- histórico como resultados
ANIO_HISTORICO_DESDE = date(2026, 1, 1)   # primer mes que se guarda como resultados calculados
MESES_POR_CORRIDA = 2                     # en la carga diaria: meses pasados que se completan por país
TOPE_BASE_MB = 420                        # el histórico se pausa si la base pasa este tamaño (límite del plan: 500)


def con_fechas(llamada: str, desde: date, hasta: date) -> str:
    """La misma llamada (plantilla tomada del uso real de la web) con otro periodo: p_desde y p_hasta del mes."""
    out = re.sub(r"p_desde => '\d{4}-\d{2}-\d{2}'", f"p_desde => '{desde:%Y-%m-%d}'", llamada)
    return re.sub(r"p_hasta => '\d{4}-\d{2}-\d{2}'", f"p_hasta => '{hasta:%Y-%m-%d}'", out)


def meses_entre(desde: date, antes_de: date) -> list[date]:
    """Primer día de cada mes desde «desde» hasta antes del mes de «antes_de»."""
    out, m = [], date(desde.year, desde.month, 1)
    while m < date(antes_de.year, antes_de.month, 1):
        out.append(m)
        m = date(m.year + (m.month == 12), m.month % 12 + 1, 1)
    return out


def fin_de_mes(m: date) -> date:
    sig = date(m.year + (m.month == 12), m.month % 12 + 1, 1)
    return date.fromordinal(sig.toordinal() - 1)


def limpiar_tablas(conn) -> None:
    """VACUUM de las tablas de detalle (fuera de transacción): marca como reutilizable el espacio de lo borrado."""
    conn.autocommit = True
    try:
        conn.execute("vacuum (analyze) public.ciclo_estado, public.solicitud")
    finally:
        conn.autocommit = False


def completar_historico(conn, cfg_dwh: dict, id_dwh: int, id_sb: int, max_meses: int | None = MESES_POR_CORRIDA,
                        ventana_desde: date | None = None) -> str:
    """Meses anteriores al detalle: si falta su resumen mensual o el resultado de alguna plantilla (llamadas que la web
    usa en el mes en curso), trae ese mes del DWH, lo carga, calcula y guarda los resultados (congelados, migración
    0045) y borra el detalle de ese mes. Devuelve un resumen."""
    with conn.cursor() as cur:
        cur.execute("select public.ventana_inicio(%s::smallint)", (id_sb,))
        v_ini = cur.fetchone()[0]
        cur.execute("""select distinct llamada from public.cache_resultado
                       where id_pais = %s and fn <> 'equipo_dac_mes' and public.cache_desde(llamada) >= %s""", (id_sb, v_ini))
        plantillas = [r[0] for r in cur.fetchall()]
        cur.execute("select distinct mes from public.resumen_mensual where id_pais = %s", (id_sb,))
        con_resumen = {r[0] for r in cur.fetchall()}
        cur.execute("select llamada from public.cache_resultado where id_pais = %s", (id_sb,))
        guardadas = {r[0] for r in cur.fetchall()}
    # Hasta la ventana nueva: si la ventana se achicó, los meses que van a salir del detalle se congelan antes de borrarse.
    tope = ventana_desde or v_ini
    pendientes = []
    for m in meses_entre(ANIO_HISTORICO_DESDE, tope):
        faltan = sorted({con_fechas(p, m, fin_de_mes(m)) for p in plantillas} - guardadas)
        if faltan or m not in con_resumen:
            pendientes.append((m, faltan))
    hechos = []
    for m, faltan in pendientes[:max_meses] if max_meses else pendientes:
        with conn.cursor() as cur:  # freno: cada mes se carga y se descarta; si la base pasa el tope, sigue mañana
            cur.execute("select pg_database_size(current_database())")
            if cur.fetchone()[0] > TOPE_BASE_MB * 1024 * 1024:
                hechos.append(f"pausa: la base pasó {TOPE_BASE_MB} MB")
                break
        sig = date.fromordinal(fin_de_mes(m).toordinal() + 1)
        tablas = transformar(*leer_dwh(cfg_dwh, id_dwh, m, sig), id_sb)
        fallas = controlar(tablas, sig, frescura=False)
        if fallas:
            raise RuntimeError(f"histórico {m:%Y-%m}: " + "; ".join(fallas))
        cargar_pais(conn, tablas, m, id_sb)   # aplicar_ventana(m) no borra nada del detalle actual; refrescar_resumen guarda el mes
        ok = 0
        with conn.cursor() as cur:
            for llamada in faltan:
                try:
                    cur.execute("select public.cache_guardar_historico(%s, %s::smallint)", (llamada, id_sb))
                    ok += 1
                except Exception as exc:  # noqa: BLE001
                    conn.rollback()
                    log.warning("Histórico %s %s: no se guardó %s…: %s", id_sb, f"{m:%Y-%m}", llamada[:60], exc)
            cur.execute("""delete from public.ciclo_estado c using public.solicitud s
                           where c.id_pais = %s and s.id_pais = c.id_pais and s.solicitud = c.solicitud
                             and s.fecha_creacion >= %s and s.fecha_creacion < %s""", (id_sb, m, sig))
            cur.execute("delete from public.solicitud where id_pais = %s and fecha_creacion >= %s and fecha_creacion < %s",
                        (id_sb, m, sig))
            borradas = cur.rowcount
        conn.commit()
        limpiar_tablas(conn)  # el espacio del mes descartado se reutiliza en el siguiente: la base no crece mes a mes
        hechos.append(f"{m:%Y-%m} ({ok}/{len(faltan)} resultados, {borradas:,} solicitudes de detalle descartadas)")
    resto = len(pendientes) - len(hechos)
    return (f"Histórico país {id_sb}: " + ("; ".join(hechos) if hechos else "al día")
            + (f" · faltan {resto} meses" if resto > 0 else "") + f" · {len(plantillas)} plantillas")


def cargar_pais(conn, tablas: dict[str, pd.DataFrame], desde: date, id_sb: int) -> tuple[dict, str]:
    """Llena las tablas de paso de un país con COPY y aplica la ventana de ese país."""
    conteos = {}
    with conn.cursor() as cur:
        for tabla in TABLAS:
            df = tablas[tabla]
            cur.execute("select column_name, data_type from information_schema.columns "
                        "where table_schema = 'public' and table_name = %s", (tabla,))
            tipos = dict(cur.fetchall())
            cols = [c for c in df.columns if c in tipos]
            if not cols:
                raise RuntimeError(f"{tabla}: ninguna columna del DWH coincide con la tabla")
            d = df[cols].copy()
            for c in cols:
                if tipos[c] in ENTEROS:
                    d[c] = pd.to_numeric(d[c], errors="coerce").astype("Int64")
            cur.execute(f"truncate public.{tabla}")
            buf = io.StringIO()
            d.to_csv(buf, index=False, na_rep="")
            buf.seek(0)
            with cur.copy(f"copy public.{tabla} ({', '.join(cols)}) from stdin with (format csv, header true, null '')") as cp:
                cp.write(buf.getvalue())
            conteos[tabla] = len(d)
        cur.execute("select public.aplicar_ventana(%s)", (desde,))
        resultado = cur.fetchone()[0]
        cur.execute("select public.refrescar_resumen(%s::smallint)", (id_sb,))
        resultado += " | " + cur.fetchone()[0]
    conn.commit()
    return conteos, resultado


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--simular", action="store_true", help="no escribe en Supabase")
    ap.add_argument("--historico", action="store_true",
                    help="completa todos los meses pasados como resultados calculados (la carga diaria hace hasta 2 por país)")
    ap.add_argument("--rehacer-historico", action="store_true",
                    help="borra el histórico congelado y lo vuelve a calcular (después de cambiar la consulta del DWH o transformar)")
    args = ap.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    cfg = tomllib.loads((RAIZ / "config.toml").read_text(encoding="utf-8"))
    hoy = date.today()

    if args.simular:
        for id_dwh, id_sb, meses in PAISES:
            desde = inicio_ventana(hoy, meses)
            ciclo, sol, est, usu = leer_dwh(cfg["dwh"], id_dwh, desde)
            tablas = transformar(ciclo, sol, est, usu, id_sb)
            fallas = controlar(tablas, hoy)
            log.info("(simulación) país %s desde %s: %s%s", id_sb, desde,
                     ", ".join(f"{t}={len(df)}" for t, df in tablas.items()),
                     f" | CONTROLES: {'; '.join(fallas)}" if fallas else " | controles OK")
        return

    import psycopg
    usuario, clave = credencial(cfg["supabase"]["credencial"])
    fallidos = []
    todo_historico = args.historico or args.rehacer_historico
    with psycopg.connect(host=cfg["supabase"]["host"], port=cfg["supabase"]["port"], dbname=cfg["supabase"]["database"],
                         user=usuario, password=clave, sslmode="require") as conn:
        revisar_reglas(conn, args.rehacer_historico)
        for id_dwh, id_sb, meses in PAISES:
            desde = inicio_ventana(hoy, meses)
            try:  # antes de la carga normal: un mes viejo reemplaza los catálogos, la carga normal los deja al día
                log.info("%s", completar_historico(conn, cfg["dwh"], id_dwh, id_sb, None if todo_historico else MESES_POR_CORRIDA,
                                                    ventana_desde=desde))
            except Exception as exc:  # noqa: BLE001 (el histórico no frena la carga del día)
                conn.rollback()
                log.warning("País %s: histórico no completado: %s", id_sb, exc)
            try:
                ciclo, sol, est, usu = leer_dwh(cfg["dwh"], id_dwh, desde)
                tablas = transformar(ciclo, sol, est, usu, id_sb)
                fallas = controlar(tablas, hoy, cargadas_en_supabase(conn, id_sb, desde))
                if fallas:  # no se carga este país: Supabase queda con la última carga buena
                    raise RuntimeError("controles de calidad: " + "; ".join(fallas))
                conteos, resultado = cargar_pais(conn, tablas, desde, id_sb)
                log.info("País %s desde %s: %s | %s", id_sb, desde, conteos, resultado)
                renovar_cache(conn, id_sb)
            except Exception as exc:  # noqa: BLE001 (un país con problema no frena a los demás)
                conn.rollback()
                fallidos.append(id_sb)
                log.error("País %s NO se cargó: %s", id_sb, exc)
    if fallidos:
        raise SystemExit(f"Carga con fallas en los países {fallidos}; el resto quedó cargado.")


if __name__ == "__main__":
    main()
