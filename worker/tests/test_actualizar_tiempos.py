"""Pruebas de las funciones puras del worker. No tocan el DWH ni Supabase.

Ejecutar desde worker/:  python -m unittest discover -s tests
"""
import sys
import unittest
from datetime import date
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import actualizar_tiempos as at  # noqa: E402


class VentanaTest(unittest.TestCase):
    def test_mes_en_curso_con_una_ventana(self):
        self.assertEqual(at.inicio_ventana(date(2026, 11, 23), 1), date(2026, 11, 1))

    def test_tres_meses_en_el_mismo_anio(self):
        self.assertEqual(at.inicio_ventana(date(2026, 11, 23), 3), date(2026, 9, 1))

    def test_cruza_el_cambio_de_anio(self):
        self.assertEqual(at.inicio_ventana(date(2026, 2, 10), 3), date(2025, 12, 1))

    def test_tres_meses_desde_enero(self):
        self.assertEqual(at.inicio_ventana(date(2026, 1, 5), 3), date(2025, 11, 1))


class TransformarTest(unittest.TestCase):
    def setUp(self):
        self.ciclo = pd.DataFrame({
            "SOLICITUD": [10, 10], "ID_MOVIMIENTO": [1, 2], "ID_ESTADO": [100, 200],
            "ID_ESTADO_DESTINO": [200, None], "ID_USUARIO_MODIFICA": [7, 99],
        })
        self.sol = pd.DataFrame({"SOLICITUD": [10], "CLIENTE": ["no debe pasar"],
                                 "FECHA_CREACION": [pd.Timestamp("2026-11-02")]})
        self.est = pd.DataFrame({"ID_ESTADO": [100, 200], "ESTADO": ["NUEVO", "FORMALIZADO"]})
        self.usu = pd.DataFrame({"ID_USUARIO": [7, None], "USUARIO": ["Ana", "sin id"]})

    def test_nombres_salen_de_los_catalogos(self):
        t = at.transformar(self.ciclo, self.sol, self.est, self.usu, id_sb=3)
        c = t["stg_ciclo_estado"]
        self.assertEqual(list(c["estado"]), ["NUEVO", "FORMALIZADO"])
        self.assertEqual(c["estado_destino"].iloc[0], "FORMALIZADO")
        self.assertTrue(pd.isna(c["estado_destino"].iloc[1]))
        self.assertEqual(c["usuario_modifica"].iloc[0], "Ana")
        self.assertTrue(pd.isna(c["usuario_modifica"].iloc[1]))

    def test_todas_las_filas_llevan_el_id_de_supabase(self):
        t = at.transformar(self.ciclo, self.sol, self.est, self.usu, id_sb=3)
        for nombre in ("stg_ciclo_estado", "stg_solicitud", "stg_estado_catalogo", "stg_usuario_real"):
            self.assertTrue((t[nombre]["id_pais"] == 3).all(), nombre)

    def test_cliente_no_se_carga(self):
        t = at.transformar(self.ciclo, self.sol, self.est, self.usu, id_sb=3)
        self.assertNotIn("cliente", t["stg_solicitud"].columns)

    def test_usuarios_sin_id_se_descartan(self):
        t = at.transformar(self.ciclo, self.sol, self.est, self.usu, id_sb=3)
        self.assertEqual(list(t["stg_usuario_real"]["id_usuario"]), [7])


class ConfiguracionTest(unittest.TestCase):
    def test_paises_cubren_los_cuatro_de_supabase(self):
        self.assertEqual(sorted(p[1] for p in at.PAISES), [1, 2, 3, 4])

    def test_todos_con_la_misma_ventana_de_dos_meses(self):
        # Desde el 2026-12-26: detalle del mes en curso y el anterior; lo más viejo es histórico congelado.
        self.assertEqual({p[2] for p in at.PAISES}, {2})


if __name__ == "__main__":
    unittest.main()


class ControlesTest(unittest.TestCase):
    """Controles de calidad antes de cargar un país (at.controlar)."""

    def _tablas(self, n=100, ultimo="2026-12-24", vacia=False):
        s = pd.DataFrame({"solicitud": [] if vacia else list(range(n)),
                          "fecha_ultimo_mov": [] if vacia else [pd.Timestamp(ultimo)] * n})
        c = pd.DataFrame({"solicitud": [1, 2], "id_movimiento": [10, 11]})
        return {"stg_solicitud": s, "stg_ciclo_estado": c}

    def test_carga_normal_sin_fallas(self):
        self.assertEqual(at.controlar(self._tablas(), date(2026, 12, 26), cargadas=105), [])

    def test_sin_solicitudes_falla(self):
        self.assertTrue(at.controlar(self._tablas(vacia=True), date(2026, 12, 26)))

    def test_datos_viejos_falla(self):
        f = at.controlar(self._tablas(ultimo="2026-12-10"), date(2026, 12, 26))
        self.assertTrue(any("último movimiento" in x for x in f))

    def test_caida_de_solicitudes_falla(self):
        f = at.controlar(self._tablas(n=60), date(2026, 12, 26), cargadas=100)
        self.assertTrue(any("caída" in x for x in f))

    def test_inicio_de_mes_no_mide_caida(self):
        self.assertEqual(at.controlar(self._tablas(n=5), date(2026, 12, 26), cargadas=20), [])

    def test_movimiento_sin_clave_falla(self):
        t = self._tablas()
        t["stg_ciclo_estado"] = pd.DataFrame({"solicitud": [1, None], "id_movimiento": [10, 11]})
        self.assertTrue(at.controlar(t, date(2026, 12, 26)))


class HistoricoTest(unittest.TestCase):
    """Plantillas del histórico: la misma llamada con el periodo del mes (at.con_fechas, meses_entre, fin_de_mes)."""

    def test_cambia_solo_las_fechas(self):
        ll = ("public.equipo__calc(p_pais => '2'::smallint, p_desde => '2026-12-01'::date, p_hasta => '2026-12-26'::date, "
              "p_tipos => NULL::text[])")
        out = at.con_fechas(ll, date(2026, 3, 1), date(2026, 3, 31))
        self.assertIn("p_desde => '2026-03-01'", out)
        self.assertIn("p_hasta => '2026-03-31'", out)
        self.assertIn("p_pais => '2'::smallint", out)
        self.assertIn("p_tipos => NULL::text[]", out)

    def test_meses_antes_de_la_ventana(self):
        self.assertEqual(at.meses_entre(date(2026, 1, 1), date(2026, 4, 1)),
                         [date(2026, 1, 1), date(2026, 2, 1), date(2026, 3, 1)])
        self.assertEqual(at.meses_entre(date(2026, 1, 1), date(2026, 1, 1)), [])

    def test_fin_de_mes(self):
        self.assertEqual(at.fin_de_mes(date(2026, 2, 1)), date(2026, 2, 28))
        self.assertEqual(at.fin_de_mes(date(2026, 12, 1)), date(2026, 12, 31))

    def test_controles_del_historico_no_miden_frescura(self):
        s = pd.DataFrame({"solicitud": [1], "fecha_ultimo_mov": [pd.Timestamp("2026-02-10")]})
        c = pd.DataFrame({"solicitud": [1], "id_movimiento": [1]})
        self.assertEqual(at.controlar({"stg_solicitud": s, "stg_ciclo_estado": c}, date(2026, 12, 26), frescura=False), [])
