import { useEffect, useState } from 'react'
import { sb } from '../lib/supabase'
import { useContexto } from '../lib/contexto'
import { listaTipos, tiposConsulta, listaEtapas, etapaConsulta } from '../lib/tipos'
import { leerTodas } from '../lib/paginar'
import { fmtDHM } from '../lib/duracion'
import { Cabecera, Kpi, Grafico, PALETA } from '../components/ui'
import FiltroFechas from '../components/FiltroFechas'
import AvisoDetalle from '../components/AvisoDetalle'

// Cuellos y reprocesos. Cálculos en la base (función cuellos).
type Estado = { estado: string; solicitudes: number; mediana: number; p90: number; horas: number; share: number }
type Resultado = {
  solicitudes_periodo: number
  pct_con_retrocesos: number | null
  retrocesos_promedio: number | null
  pct_cliente_reprocesado: number | null
  estados: Estado[]
}

type LeadTime = { n: number; promedio: number | null; mediana: number | null }

const fmtPct = (x: number | null | undefined) => (x == null || Number.isNaN(x) ? '—' : `${(x * 100).toFixed(1)}%`)
const fmtNum = (n: number) => n.toLocaleString('es-CR')
const fmtH = (h: number | null | undefined) => fmtDHM(h)

export default function Cuellos() {
  const { pais, resultado, periodo, setPeriodo, periodoDetalle, detalleDesde } = useContexto()
  const { desde, hasta } = periodoDetalle  // recortado al detalle que hay (ver AvisoDetalle)
  const [tipo, setTipo] = useState('')
  const [etapa, setEtapa] = useState('')
  const [canal, setCanal] = useState('')
  const [datos, setDatos] = useState<Resultado | null>(null)
  const [ltCur, setLtCur] = useState<LeadTime | null>(null)
  const [ltPrev, setLtPrev] = useState<LeadTime | null>(null)
  const [tipos, setTipos] = useState<string[]>([])
  const [etapas, setEtapas] = useState<string[]>([])
  const [canales, setCanales] = useState<string[]>([])
  const [cargando, setCargando] = useState(true)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    let vivo = true
    sb.from('resumen_mensual').select('tipo_solicitud').eq('id_pais', pais.id_pais).then(({ data }) => {
      if (vivo && data) setTipos(listaTipos(data.map((r: { tipo_solicitud: string }) => r.tipo_solicitud)))
    })
    leerTodas<{ etapa: string }>((a, b) => sb.from('resumen_mensual').select('etapa').eq('id_pais', pais.id_pais)
      .order('mes').order('tipo_solicitud').order('etapa').order('resultado_final').range(a, b),
    ).then(({ data }) => { if (vivo) setEtapas(listaEtapas(data.map((r) => r.etapa))) })
    sb.from('usuario_operativo').select('canal').eq('id_pais', pais.id_pais).then(({ data }) => {
      if (vivo && data) setCanales([...new Set(data.map((r: { canal: string | null }) => r.canal || 'SIN CANAL'))].sort())
    })
    return () => { vivo = false }
  }, [pais.id_pais])

  useEffect(() => {
    let vivo = true
    setCargando(true)
    setError(null)
    sb.rpc('cuellos', {
      p_pais: pais.id_pais, p_desde: desde, p_hasta: hasta,
      p_tipos: tiposConsulta(tipo), p_etapas: etapaConsulta(etapa), p_canales: canal ? [canal] : null, p_resultados: resultado === 'TODOS' ? null : ['EXITOSA'],
    }).then(({ data, error: err }) => {
      if (!vivo) return
      if (err) setError('No se pudo calcular: ' + err.message)
      else setDatos(data as Resultado)
      setCargando(false)
    })
    return () => { vivo = false }
  }, [pais.id_pais, desde, hasta, tipo, etapa, canal, resultado])

  // Lead Time del periodo y del periodo anterior (mismo número de días, justo antes)
  useEffect(() => {
    let vivo = true
    const ms = 86400000
    const ini = new Date(desde + 'T00:00:00')
    const dias = Math.round((new Date(hasta + 'T00:00:00').getTime() - ini.getTime()) / ms) + 1
    const ymdLocal = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
    const base = {
      p_pais: pais.id_pais, p_tipos: tiposConsulta(tipo), p_etapas: etapaConsulta(etapa),
      p_canales: canal ? [canal] : null, p_resultados: resultado === 'TODOS' ? null : ['EXITOSA'],
    }
    Promise.all([
      sb.rpc('lead_time_periodo', { ...base, p_desde: desde, p_hasta: hasta }),
      sb.rpc('lead_time_periodo', { ...base, p_desde: ymdLocal(new Date(ini.getTime() - dias * ms)), p_hasta: ymdLocal(new Date(ini.getTime() - ms)) }),
    ]).then(([r1, r2]) => {
      if (!vivo) return
      setLtCur(r1.error ? null : (r1.data as LeadTime))
      setLtPrev(r2.error ? null : (r2.data as LeadTime))
    })
    return () => { vivo = false }
  }, [pais.id_pais, desde, hasta, tipo, etapa, canal, resultado])

  if (error) return <p className="error">{error}</p>

  const estados = datos?.estados ?? []
  const top = estados[0]
  const deltaLt = ltCur?.promedio != null && ltPrev?.promedio != null ? ltCur.promedio - ltPrev.promedio : null
  const textoDeltaLt = deltaLt == null
    ? 'sin periodo anterior con datos'
    : Math.abs(deltaLt) < 1 / 60
      ? 'igual que el periodo anterior'
      : `${deltaLt < 0 ? '▼' : '▲'} ${fmtH(Math.abs(deltaLt))} ${deltaLt < 0 ? 'más rápido' : 'más lento'} que el periodo anterior`

  return (
    <div className={cargando && datos ? 'resumen recalculando' : 'resumen'}>
      {cargando && datos && <div className="actualizando" role="status">Actualizando…</div>}
      <Cabecera kicker="Cuellos y reprocesos" titulo="Dónde se nos va el tiempo (y cómo recuperarlo)" sub="En qué estados se va el Lead Time de formalización. Los estados posteriores a aprobado informa quedan fuera del análisis." pose="prestamito_estrategia" />

      <div className="filtros-resumen">
        <FiltroFechas desde={desde} hasta={hasta} onChange={setPeriodo} minimo={detalleDesde} />
        <AvisoDetalle periodo={periodo} detalleDesde={detalleDesde} />
        <label>Tipo de solicitud<select value={tipo} onChange={(e) => setTipo(e.target.value)}><option value="">Todos</option>{tipos.map((t) => <option key={t} value={t}>{t}</option>)}</select></label>
        <label>Categorización<select value={etapa} onChange={(e) => setEtapa(e.target.value)}><option value="">Todas</option>{etapas.map((t) => <option key={t} value={t}>{t}</option>)}</select></label>
        <label>Canal<select value={canal} onChange={(e) => setCanal(e.target.value)}><option value="">Todos</option>{canales.map((c) => <option key={c} value={c}>{c}</option>)}</select></label>
      </div>

      {cargando && !datos && <p className="cargando">Calculando cuellos de {pais.nombre}…</p>}

      {datos && (
        <>
          <div className="kpis">
            <Kpi label="Lead Time promedio de formalización" value={fmtH(ltCur?.promedio ?? null)} foot={textoDeltaLt} tono="cielo" />
            <Kpi label="Lead Time mediano (P50)" value={fmtH(ltCur?.mediana ?? null)} foot="la mitad de las formalizadas tarda igual o menos" tono="lima" />
            <Kpi label="Estado que más tiempo consume" value={top ? top.estado : '—'} foot={top ? `${(top.share * 100).toFixed(0)}% del Lead Time de formalización` : ''} tono="rojo" />
            <Kpi label="Solicitudes con retrocesos" value={fmtPct(datos.pct_con_retrocesos)} foot="volvieron a un estado ya visitado" tono="naranja" />
            <Kpi label="Retrocesos por solicitud" value={datos.retrocesos_promedio == null ? '—' : datos.retrocesos_promedio.toFixed(2)} foot="promedio" tono="verde" />
            <Kpi label="Clientes con más de una solicitud" value={fmtPct(datos.pct_cliente_reprocesado)} foot="en el periodo cargado" tono="navy" />
          </div>

          <div className="grid-dos">
            <div className="tarjeta-seccion">
              <h2>% del Lead Time de formalización, por estado</h2>
              <p className="sub">Participación de cada estado en las horas hábiles totales del proceso</p>
              {estados.length === 0 ? <p className="sub">Sin estados con estos filtros.</p> : (
                <Grafico
                  height={Math.max(300, 30 * estados.length + 80)}
                  data={[{
                    type: 'bar', orientation: 'h', x: [...estados].reverse().map((e) => e.share), y: [...estados].reverse().map((e) => e.estado),
                    text: [...estados].reverse().map((e) => `${(e.share * 100).toFixed(0)}%`), textposition: 'auto',
                    marker: { color: PALETA.verde }, hovertemplate: '%{y}: %{x:.1%}<extra></extra>',
                  }]}
                  layout={{ xaxis: { tickformat: '.0%', rangemode: 'tozero' }, showlegend: false, margin: { t: 16 } }}
                />
              )}
            </div>
            <div className="tarjeta-seccion">
              <h2>Tiempo por estado (HH)</h2>
              <p className="sub">Mediana y P90 de cada paso</p>
              <table>
                <thead><tr><th>Estado</th><th>Solicitudes</th><th>Mediana</th><th>P90</th></tr></thead>
                <tbody>{estados.map((e) => {
                  const maxP90 = Math.max(...estados.map((x) => x.p90), 1)
                  return (
                    <tr key={e.estado}>
                      <td>{e.estado}</td><td>{fmtNum(e.solicitudes)}</td><td>{fmtH(e.mediana)}</td>
                      <td><span className="barra-mini" style={{ width: `${(e.p90 / maxP90) * 60}px` }} /> {fmtH(e.p90)}</td>
                    </tr>
                  )
                })}</tbody>
              </table>
            </div>
          </div>
        </>
      )}
    </div>
  )
}
