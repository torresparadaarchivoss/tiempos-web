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
import io
import logging
import tomllib
from datetime import date
from pathlib import Path

import pandas as pd

# psycopg, pyodbc y win32cred se importan donde se usan: así las pruebas de las funciones puras corren en CI (Linux).

RAIZ = Path(__file__).resolve().parent
ESTADO_CORTE = "FORMALIZADO"
MESES = 3
# (id en el DWH, id en Supabase, meses de ventana).
# Costa Rica solo guarda el mes en curso por límite de espacio del plan gratuito (500 MB).
PAISES = [(1, 1, 1), (2, 3, MESES), (3, 2, MESES), (4, 4, MESES)]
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


def leer_dwh(cfg: dict, id_dwh: int, desde: date) -> tuple[pd.DataFrame, ...]:
    """Ejecuta la consulta del lote y devuelve sus cuatro conjuntos: ciclo, solicitudes, estados y usuarios."""
    usuario, clave = credencial(cfg["credencial"])
    cadena = (f"DRIVER={{{cfg['driver']}}};SERVER={cfg['server']};DATABASE={cfg['database']};"
              f"Encrypt=yes;TrustServerCertificate=yes;UID={usuario};PWD={clave};")
    import pyodbc
    sql = (RAIZ / "sql" / "carga_tiempos.sql").read_text(encoding="utf-8-sig")
    with pyodbc.connect(cadena, timeout=30) as cn:
        cur = cn.cursor()
        cur.execute(sql, (id_dwh, desde, ESTADO_CORTE))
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


def controlar(tablas: dict[str, pd.DataFrame], hoy: date, cargadas: int | None = None) -> list[str]:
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
    if pd.notna(ultimo) and (pd.Timestamp(hoy) - ultimo.normalize()).days > DIAS_SIN_MOVIMIENTO_MAX:
        fallas.append(f"el último movimiento es del {ultimo:%Y-%m-%d} (más de {DIAS_SIN_MOVIMIENTO_MAX} días)")
    if cargadas is not None and cargadas >= MINIMO_PARA_CAIDA and len(s) < cargadas * (1 - CAIDA_MAX):
        fallas.append(f"caída de solicitudes: {cargadas:,} cargadas y el DWH trae {len(s):,} ({1 - len(s) / cargadas:.0%})")
    return fallas


def cargadas_en_supabase(conn, id_sb: int, desde: date) -> int:
    with conn.cursor() as cur:
        cur.execute("select count(*) from public.solicitud where id_pais = %s and fecha_creacion >= %s", (id_sb, desde))
        return int(cur.fetchone()[0])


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
    with psycopg.connect(host=cfg["supabase"]["host"], port=cfg["supabase"]["port"], dbname=cfg["supabase"]["database"],
                         user=usuario, password=clave, sslmode="require") as conn:
        for id_dwh, id_sb, meses in PAISES:
            desde = inicio_ventana(hoy, meses)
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
