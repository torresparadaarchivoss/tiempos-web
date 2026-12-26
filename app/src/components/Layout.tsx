import { useEffect, useState } from 'react'
import { NavLink, Outlet } from 'react-router-dom'
import { useAuth } from '../lib/auth'
import { sb } from '../lib/supabase'
import { periodoPorDefecto } from '../lib/fechas'
import type { Periodo } from '../lib/contexto'

// Periodo compartido entre páginas; se guarda en la sesión del navegador para sobrevivir a una recarga
// v2 (2026-12-26): el periodo por defecto pasó a ser el mes en curso; se ignora el de 3 meses guardado antes.
const CLAVE_PERIODO = 'tiempos.periodo.v2'
function periodoInicial(): Periodo {
  try {
    const p = JSON.parse(sessionStorage.getItem(CLAVE_PERIODO) ?? 'null')
    if (p && /^\d{4}-\d{2}-\d{2}$/.test(p.desde) && /^\d{4}-\d{2}-\d{2}$/.test(p.hasta)) return p
  } catch { /* sin almacenamiento: se usa el periodo por defecto */ }
  return periodoPorDefecto()
}

const logo = `${import.meta.env.BASE_URL}brand/logo_claro.png`

// Secciones del tablero original. Las marcadas "pronto" aún no están portadas.
const SECCIONES = [
  { to: '/comparativo', titulo: 'Comparativo regional', listo: true },
  { to: '/resumen', titulo: 'Resumen', listo: true },
  { to: '/hallazgos', titulo: 'Hallazgos', listo: true },
  { to: '/cuellos', titulo: 'Cuellos y reprocesos', listo: true },
  { to: '/abiertas', titulo: 'Abiertas/En proceso', listo: true },
  { to: '/equipo', titulo: 'Equipo y DAC', listo: true },
  { to: '/consulta', titulo: 'Consulta por solicitud', listo: true },
  { to: '/parametros', titulo: 'Parámetros', listo: true },
]

export default function Layout() {
  const { perfil, adminPaises, paises, salir } = useAuth()
  const [elegido, setElegido] = useState<number | null>(null)
  const [resultado, setResultado] = useState<'EXITOSA' | 'TODOS'>('EXITOSA')
  const [periodo, setPeriodoEstado] = useState<Periodo>(periodoInicial)
  const setPeriodo = (p: Periodo) => {
    setPeriodoEstado(p)
    try { sessionStorage.setItem(CLAVE_PERIODO, JSON.stringify(p)) } catch { /* sin almacenamiento */ }
  }
  const pais = paises.find((p) => p.id_pais === elegido) ?? paises[0]
  // SLA y roles DAC del país, tomados de Parámetros (valores por defecto mientras carga)
  const [params, setParams] = useState<{ sla: number; rolesDac: string[] }>({ sla: 24, rolesDac: ['DAC'] })
  const paisId = pais?.id_pais
  useEffect(() => {
    if (paisId == null) return
    let vivo = true
    sb.from('parametro_pais').select('clave, valor').eq('id_pais', paisId).then(({ data }) => {
      if (!vivo || !data) return
      const m = Object.fromEntries(data.map((x: { clave: string; valor: string }) => [x.clave, x.valor]))
      setParams({
        sla: Number(m.SLA_HH ?? 24),
        rolesDac: String(m.ROLES_DAC ?? 'DAC').split(',').map((r) => r.trim()).filter(Boolean),
      })
    })
    return () => { vivo = false }
  }, [paisId])

  // Desde cuándo hay detalle por solicitud en el país (migración 0047): el periodo de las páginas de detalle se recorta ahí.
  const [detalle, setDetalle] = useState<{ pais: number; desde: string | null } | null>(null)
  useEffect(() => {
    if (paisId == null) return
    let vivo = true
    sb.rpc('detalle_desde', { p_pais: paisId }).then(({ data, error }) => {
      if (vivo) setDetalle({ pais: paisId, desde: !error && typeof data === 'string' ? data : null })
    })
    return () => { vivo = false }
  }, [paisId])
  // Meses del resumen mensual del país (Resumen y Comparativo): para el recuadro «Datos disponibles».
  const [resumen, setResumen] = useState<{ pais: number; desde: string; hasta: string } | null>(null)
  useEffect(() => {
    if (paisId == null) return
    let vivo = true
    Promise.all([
      sb.from('resumen_mensual').select('mes').eq('id_pais', paisId).order('mes', { ascending: true }).limit(1),
      sb.from('resumen_mensual').select('mes').eq('id_pais', paisId).order('mes', { ascending: false }).limit(1),
    ]).then(([a, b]) => {
      const d = (a.data as { mes: string }[] | null)?.[0]?.mes
      const h = (b.data as { mes: string }[] | null)?.[0]?.mes
      if (vivo && d && h) setResumen({ pais: paisId, desde: d, hasta: h })
    })
    return () => { vivo = false }
  }, [paisId])
  const mesCorto = (iso: string) => new Date(Number(iso.slice(0, 4)), Number(iso.slice(5, 7)) - 1, 1)
    .toLocaleDateString('es', { month: 'short', year: 'numeric' })

  // Hasta saber desde cuándo hay detalle no se muestra la página: así nunca pide fechas sin detalle.
  const detalleListo = detalle?.pais === paisId
  const detalleDesde = detalleListo ? detalle!.desde : null
  const periodoDetalle: Periodo = detalleDesde && periodo.desde < detalleDesde
    ? { desde: detalleDesde, hasta: periodo.hasta < detalleDesde ? detalleDesde : periodo.hasta }
    : periodo

  return (
    <div className="app">
      <aside className="menu">
        <img className="logo" src={logo} alt="Instacredit" />

        {paises.length > 0 && (
          <label className="menu-pais">
            País
            <select value={pais.id_pais} onChange={(e) => setElegido(Number(e.target.value))}>
              {paises.map((p) => (
                <option key={p.id_pais} value={p.id_pais}>
                  {p.nombre}
                </option>
              ))}
            </select>
          </label>
        )}

        {detalleListo && (
          <div className="menu-disponible" title="Qué meses se pueden consultar sin errores en este país">
            <strong>Datos disponibles</strong>
            <span>Todas las páginas: {detalleDesde ? `desde ${mesCorto(detalleDesde)}` : '—'} hasta hoy</span>
            {resumen?.pais === paisId && (
              <span>Resumen y Comparativo: {mesCorto(resumen.desde)} – {mesCorto(resumen.hasta)}</span>
            )}
          </div>
        )}

        <label className="menu-pais">
          Resultado
          <select value={resultado} onChange={(e) => setResultado(e.target.value as 'EXITOSA' | 'TODOS')}>
            <option value="EXITOSA">Formalizadas (exitosas)</option>
            <option value="TODOS">Todos los resultados</option>
          </select>
        </label>

        <nav className="menu-secciones">
          {SECCIONES.filter((s) => s.to !== '/parametros' || perfil?.es_admin || adminPaises.length > 0).map((s) =>
            s.listo ? (
              <NavLink key={s.to} to={s.to}>{s.titulo}</NavLink>
            ) : (
              <span key={s.to} className="pendiente" title="Pendiente de portar">
                {s.titulo} <small>pronto</small>
              </span>
            ),
          )}
        </nav>

        <div className="usuario">
          <span>{perfil?.nombre ?? 'Usuario'}</span>
          <button type="button" onClick={salir}>Salir</button>
        </div>
        <p className="slogan">¡Apoyándote siempre!</p>
      </aside>
      <main className="contenido">
        {paises.length === 0 ? (
          <div className="vacio">
            <h1>Sin países asignados</h1>
            <p>Tu cuenta todavía no tiene acceso a ningún país. Pedí a un administrador que te lo asigne.</p>
          </div>
        ) : !detalleListo ? (
          <p className="vacio">Cargando…</p>
        ) : (
          <Outlet context={{ pais, sla: params.sla, rolesDac: params.rolesDac, resultado, periodo, setPeriodo, periodoDetalle, detalleDesde }} />
        )}
      </main>
    </div>
  )
}
