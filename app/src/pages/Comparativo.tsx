import { useEffect, useMemo, useState } from 'react'
import { sb } from '../lib/supabase'
import { useContexto, mesDe, finDeMes } from '../lib/contexto'
import { fmtDHM, claseTiempo } from '../lib/duracion'
import { listaTipos, unificarTipo, etiquetaResultado, listaEtapas } from '../lib/tipos'
import { leerTodas } from '../lib/paginar'
import { ymd } from '../lib/fechas'
import { Cabecera, Kpi, Grafico, PALETA } from '../components/ui'

// Comparativo regional: todos los países en una sola vista (overview e insights).
// Usa solo cifras agregadas (resumen_mensual). Los tiempos salen de las formalizadas.
type Fila = {
  id_pais: number; mes: string; tipo_solicitud: string; etapa: string; resultado_final: string; creadas: number
  formalizadas: number; suma_hh_formalizado: number; dentro_sla: number
  hasta_8_hh: number; de_8_a_16_hh: number; de_16_a_24_hh: number; mas_de_24_hh: number
}
type Pais = { id_pais: number; codigo: string; nombre: string }

const SLA_HH = 24
const MIN_N = 5
const COLOR_PAIS = [PALETA.verde, PALETA.cielo, PALETA.naranja, PALETA.navy]
const fmtNum = (n: number) => n.toLocaleString('es-CR')
const fmtPct = (x: number) => (Number.isFinite(x) ? `${(x * 100).toFixed(1)}%` : '—')
const fmtHH = (x: number) => fmtDHM(Number.isFinite(x) ? x : null)
const etiquetaMes = (iso: string) => new Date(iso + 'T00:00:00').toLocaleDateString('es-CR', { month: 'short', year: 'numeric' })

export default function Comparativo() {
  const [filas, setFilas] = useState<Fila[]>([])
  const [paises, setPaises] = useState<Pais[]>([])
  const [cargando, setCargando] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const { periodo, setPeriodo } = useContexto()
  const [tipo, setTipo] = useState('')
  const [etapa, setEtapa] = useState('')

  useEffect(() => {
    let vivo = true
    Promise.all([
      leerTodas<Fila>((a, b) => sb.from('resumen_mensual')
        .select('id_pais, mes, tipo_solicitud, etapa, resultado_final, creadas, formalizadas, suma_hh_formalizado, dentro_sla, hasta_8_hh, de_8_a_16_hh, de_16_a_24_hh, mas_de_24_hh')
        .order('id_pais').order('mes').order('tipo_solicitud').order('etapa').order('resultado_final')
        .range(a, b)),
      sb.from('pais').select('id_pais, codigo, nombre').order('id_pais'),
    ]).then(([r1, r2]) => {
      if (!vivo) return
      if (r1.error || r2.error) setError('No se pudieron cargar las cifras: ' + (r1.error ?? r2.error?.message))
      setFilas(r1.data)
      setPaises((r2.data as Pais[]) ?? [])
      setCargando(false)
    })
    return () => { vivo = false }
  }, [])

  const meses = useMemo(() => [...new Set(filas.map((f) => f.mes))].sort(), [filas])
  const tipos = useMemo(() => listaTipos(filas.map((f) => f.tipo_solicitud)), [filas])
  const etapas = useMemo(() => listaEtapas(filas.map((f) => f.etapa)), [filas])
  // Meses del periodo compartido, ajustados a los meses que tienen datos
  const primero = meses[0] ?? ''
  const ultimo = meses[meses.length - 1] ?? ''
  const ajustar = (m: string) => (m < primero ? primero : m > ultimo ? ultimo : m)
  const mDesde = ajustar(mesDe(periodo.desde))
  const mHasta = ajustar(mesDe(periodo.hasta))
  const cambiarDesde = (m: string) => setPeriodo({ desde: m, hasta: m > mesDe(periodo.hasta) ? finDeMes(m) : periodo.hasta })
  const cambiarHasta = (m: string) => {
    const fin = finDeMes(m) > ymd(new Date()) ? ymd(new Date()) : finDeMes(m)
    setPeriodo({ desde: m < mesDe(periodo.desde) ? m : periodo.desde, hasta: fin })
  }
  const f = useMemo(
    () => filas.filter((x) => x.mes >= mDesde && x.mes <= mHasta
      && (!tipo || unificarTipo(x.tipo_solicitud) === tipo)
      && (!etapa || (x.etapa || 'SIN CATEGORIZAR') === etapa)),
    [filas, mDesde, mHasta, tipo, etapa],
  )

  if (cargando) return <div className="resumen"><Cabecera kicker="Comparativo regional" titulo="Todos los países, una sola mirada" pose="prestamito_explicando" /><p className="cargando">Cargando comparativo…</p></div>
  if (error) return <p className="error">{error}</p>

  // Totales por país
  const nombrePais = (id: number) => paises.find((p) => p.id_pais === id)?.nombre ?? `País ${id}`
  const idsPaises = [...new Set(f.map((x) => x.id_pais))].sort((a, b) => a - b)
  const agg = (rows: Fila[]) => {
    const creadas = rows.reduce((a, x) => a + x.creadas, 0)
    const formal = rows.reduce((a, x) => a + x.formalizadas, 0)
    const hh = rows.reduce((a, x) => a + Number(x.suma_hh_formalizado), 0)
    const dentro = rows.reduce((a, x) => a + x.dentro_sla, 0)
    const exitosa = rows.filter((x) => x.resultado_final === 'EXITOSA').reduce((a, x) => a + x.creadas, 0)
    const rech = rows.filter((x) => x.resultado_final === 'RECHAZADA').reduce((a, x) => a + x.creadas, 0)
    const des = rows.filter((x) => x.resultado_final === 'DESERCION').reduce((a, x) => a + x.creadas, 0)
    const rangos = [0, 1, 2, 3].map((i) => rows.reduce((a, x) => a + [x.hasta_8_hh, x.de_8_a_16_hh, x.de_16_a_24_hh, x.mas_de_24_hh][i], 0))
    return { creadas, formal, prom: formal ? hh / formal : NaN, sla: formal ? dentro / formal : NaN,
      conv: creadas ? exitosa / creadas : NaN, rech: creadas ? rech / creadas : NaN, des: creadas ? des / creadas : NaN, rangos }
  }
  const porPais = idsPaises.map((id) => ({ id, nombre: nombrePais(id), ...agg(f.filter((x) => x.id_pais === id)) }))
  const total = agg(f)
  // Comparación contra el periodo anterior: mismo número de meses, justo antes del periodo elegido
  const nMes = meses.filter((m) => m >= mDesde && m <= mHasta).length
  const mesesPrev = meses.filter((m) => m < mDesde).slice(-nMes)
  const fPrev = filas.filter((x) => mesesPrev.includes(x.mes)
    && (!tipo || unificarTipo(x.tipo_solicitud) === tipo)
    && (!etapa || (x.etapa || 'SIN CATEGORIZAR') === etapa))
  const totalPrev = agg(fPrev)
  const deltaProm = Number.isFinite(total.prom) && Number.isFinite(totalPrev.prom) ? total.prom - totalPrev.prom : null
  const textoDelta = deltaProm == null
    ? 'sin periodo anterior con datos'
    : Math.abs(deltaProm) < 1 / 60
      ? 'igual que el periodo anterior'
      : `${deltaProm < 0 ? '▼' : '▲'} ${fmtDHM(Math.abs(deltaProm))} ${deltaProm < 0 ? 'más rápido' : 'más lento'} que el periodo anterior`
  // Deltas de volumen, conversión y SLA contra el periodo anterior
  const textoPct = (a: number, b: number) => (b ? `${a >= b ? '▲' : '▼'} ${Math.abs(((a - b) / b) * 100).toFixed(0)}% vs. periodo anterior` : 'sin periodo anterior con datos')
  const textoPp = (a: number, b: number) => (Number.isFinite(a) && Number.isFinite(b)
    ? `${a >= b ? '▲' : '▼'} ${Math.abs((a - b) * 100).toFixed(1)} pp vs. periodo anterior`
    : 'sin periodo anterior con datos')
  // Mismo periodo del año anterior: queda lista para cuando haya histórico cargado
  const desplazarAnio = (m: string, n: number) => `${Number(m.slice(0, 4)) + n}${m.slice(4)}`
  const mesesAnio = meses.filter((m) => m >= desplazarAnio(mDesde, -1) && m <= desplazarAnio(mHasta, -1))
  const fAnio = filas.filter((x) => mesesAnio.includes(x.mes)
    && (!tipo || unificarTipo(x.tipo_solicitud) === tipo)
    && (!etapa || (x.etapa || 'SIN CATEGORIZAR') === etapa))
  const totalAnio = agg(fAnio)
  const dAnio = Number.isFinite(total.prom) && Number.isFinite(totalAnio.prom) ? total.prom - totalAnio.prom : null
  const textoAnio = dAnio == null
    ? 'sin histórico del año anterior aún'
    : `${dAnio < 0 ? '▼' : '▲'} ${fmtDHM(Math.abs(dAnio))} vs. mismo periodo del año anterior`
  const nombres = porPais.map((p) => p.nombre)
  const colores = porPais.map((p) => COLOR_PAIS[p.id % COLOR_PAIS.length])

  // Lead time mensual por país (mínimo 5 formalizadas por mes)
  const mesesF = [...new Set(f.map((x) => x.mes))].sort()
  const leadTrazas = idsPaises.map((id, i) => {
    const x: string[] = [], y: number[] = []
    for (const m of mesesF) {
      const rows = f.filter((r) => r.id_pais === id && r.mes === m)
      const a = agg(rows)
      if (a.formal >= MIN_N) { x.push(m); y.push(a.prom) }
    }
    return { type: 'scatter', mode: 'lines+markers', name: nombrePais(id), x, y, line: { color: COLOR_PAIS[id % COLOR_PAIS.length], width: 3 }, marker: { size: 8, color: COLOR_PAIS[i % COLOR_PAIS.length] } }
  })

  // Tipo: promedio HH por tipo y país (mínimo 5 formalizadas)
  // Solo tipos con datos suficientes (MIN_N formalizadas) en algún país: lo demás no se grafica
  const tiposF = listaTipos(f.map((x) => x.tipo_solicitud)).filter((t) => idsPaises.some((id) =>
    agg(f.filter((r) => r.id_pais === id && unificarTipo(r.tipo_solicitud) === t)).formal >= MIN_N))
  const tipoTrazas = idsPaises.map((id) => {
    const y = tiposF.map((t) => {
      const rows = f.filter((r) => r.id_pais === id && unificarTipo(r.tipo_solicitud) === t)
      const a = agg(rows)
      return a.formal >= MIN_N ? a.prom : null
    })
    return { type: 'bar', name: nombrePais(id), x: tiposF, y, marker: { color: COLOR_PAIS[id % COLOR_PAIS.length] } }
  })

  const rangosNombres = ['≤ 8 HH', '8–16 HH', '16–24 HH', '> 24 HH']
  const rangosTrazas = rangosNombres.map((r, i) => ({
    type: 'bar', name: r, x: nombres,
    y: porPais.map((p) => (p.formal ? p.rangos[i] / p.formal : 0)),
    marker: { color: [PALETA.verde, PALETA.cielo, PALETA.amarillo, PALETA.rojo][i] },
  }))

  const resultados = ['EXITOSA', 'RECHAZADA', 'DESERCION', 'EN_PROCESO', 'ESTANCADA', 'SOLO_UN_ESTADO']
  const resColor: Record<string, string> = { EXITOSA: PALETA.verde, RECHAZADA: PALETA.rojo, DESERCION: PALETA.naranja, EN_PROCESO: PALETA.cielo, ESTANCADA: PALETA.amarillo, SOLO_UN_ESTADO: '#9AA6C4' }
  const resTrazas = resultados.map((r) => ({
    type: 'bar', name: etiquetaResultado(r), x: nombres,
    y: idsPaises.map((id) => {
      const rows = f.filter((x) => x.id_pais === id)
      const c = rows.reduce((a, x) => a + x.creadas, 0)
      return c ? rows.filter((x) => x.resultado_final === r).reduce((a, x) => a + x.creadas, 0) / c : 0
    }),
    marker: { color: resColor[r] },
  }))

  return (
    <div className="resumen">
      <Cabecera kicker="Comparativo regional" titulo="Todos los países, una sola mirada" sub="Panorama y hallazgos de Costa Rica, Panamá, Nicaragua y El Salvador. Lead Time solo de formalizadas." pose="prestamito_explicando" />

      <div className="filtros-resumen">
        <label>Desde<select value={mDesde} onChange={(e) => cambiarDesde(e.target.value)}>{meses.map((m) => <option key={m} value={m}>{etiquetaMes(m)}</option>)}</select></label>
        <label>Hasta<select value={mHasta} onChange={(e) => cambiarHasta(e.target.value)}>{meses.map((m) => <option key={m} value={m}>{etiquetaMes(m)}</option>)}</select></label>
        <label>Tipo de solicitud<select value={tipo} onChange={(e) => setTipo(e.target.value)}><option value="">Todos</option>{tipos.map((t) => <option key={t} value={t}>{t}</option>)}</select></label>
        <label>Categorización<select value={etapa} onChange={(e) => setEtapa(e.target.value)}><option value="">Todas</option>{etapas.map((t) => <option key={t} value={t}>{t}</option>)}</select></label>
      </div>

      <h2 className="seccion">Panorama</h2>
      <div className="kpis">
        <Kpi label="Solicitudes creadas (todos)" value={fmtNum(total.creadas)} foot={`${fmtNum(total.formal)} formalizadas · ${textoPct(total.creadas, totalPrev.creadas)}`} tono="navy" />
        <Kpi label="Conversión regional" value={fmtPct(total.conv)} foot={textoPp(total.conv, totalPrev.conv)} tono="verde" relleno />
        <Kpi label="Lead Time promedio de formalización" value={fmtHH(total.prom)} foot={`${textoDelta} · ${textoAnio}`} tono="cielo" />
        <Kpi label={`Dentro del SLA (${SLA_HH} HH)`} value={fmtPct(total.sla)} foot={textoPp(total.sla, totalPrev.sla)} tono="lima" />
      </div>

      <div className="tarjeta-seccion">
        <h2>Comparativo por país</h2>
        <div className="tabla-scroll">
          <table>
            <thead><tr><th>País</th><th>Creadas</th><th>Formalizadas</th><th>Conversión</th><th>Rechazo</th><th>Deserción</th><th>Lead Time prom.</th><th>% SLA</th></tr></thead>
            <tbody>{porPais.map((p) => (
              <tr key={p.id}><td><strong>{p.nombre}</strong></td><td>{fmtNum(p.creadas)}</td><td>{fmtNum(p.formal)}</td>
                <td>{fmtPct(p.conv)}</td><td>{fmtPct(p.rech)}</td><td>{fmtPct(p.des)}</td><td className={claseTiempo(p.prom)}>{fmtHH(p.prom)}</td><td>{fmtPct(p.sla)}</td></tr>
            ))}</tbody>
          </table>
        </div>
      </div>

      <h2 className="seccion">Tiempos</h2>
      <div className="grid-dos">
        <div className="tarjeta-seccion">
          <h2>Lead Time promedio de formalización por mes</h2>
          <p className="sub">Horas hábiles promedio, por país (meses con {MIN_N}+ formalizadas)</p>
          <Grafico height={320} data={leadTrazas} layout={{ xaxis: { dtick: 'M1', tickformat: '%b %Y' }, yaxis: { title: { text: 'Lead Time promedio (HH)' }, rangemode: 'tozero' }, shapes: [{ type: 'line', xref: 'paper', x0: 0, x1: 1, y0: SLA_HH, y1: SLA_HH, line: { color: PALETA.gris, dash: 'dash' } }] }} />
        </div>
        <div className="tarjeta-seccion">
          <h2>Lead Time de formalización por rango</h2>
          <p className="sub">Participación de cada rango de horas hábiles por país</p>
          <Grafico height={320} data={rangosTrazas} layout={{ barmode: 'group', yaxis: { tickformat: '.0%' } }} />
        </div>
      </div>

      <div className="tarjeta-seccion">
        <h2>Cumplimiento del SLA por país</h2>
        <p className="sub">Porcentaje de formalizadas dentro de {SLA_HH} HH. La línea punteada es la meta de 80%</p>
        <Grafico
          height={300}
          data={[{
            type: 'bar', x: nombres, y: porPais.map((p) => p.sla),
            marker: { color: porPais.map((p) => (p.sla >= 0.8 ? PALETA.verde : p.sla >= 0.5 ? PALETA.amarillo : PALETA.rojo)) },
            text: porPais.map((p) => fmtPct(p.sla)), textposition: 'outside',
          }]}
          layout={{ showlegend: false, yaxis: { tickformat: '.0%', range: [0, 1.15] }, shapes: [{ type: 'line', xref: 'paper', x0: 0, x1: 1, y0: 0.8, y1: 0.8, line: { color: PALETA.gris, dash: 'dash' } }] }}
        />
      </div>

      <div className="tarjeta-seccion">
        <h2>Lead Time promedio por tipo de solicitud</h2>
        <p className="sub">Cada tipo por país (mínimo {MIN_N} formalizadas; PERSONAL se suma a NO ASALARIADO)</p>
        <Grafico height={340} data={tipoTrazas} layout={{ barmode: 'group', yaxis: { title: { text: 'Lead Time promedio (HH)' } }, shapes: [{ type: 'line', xref: 'paper', x0: 0, x1: 1, y0: SLA_HH, y1: SLA_HH, line: { color: PALETA.gris, dash: 'dash' } }] }} />
      </div>

      <h2 className="seccion">Solicitudes</h2>
      <div className="grid-dos">
        <div className="tarjeta-seccion">
          <h2>Solicitudes creadas por país</h2>
          <Grafico height={300} data={[{ type: 'bar', x: nombres, y: porPais.map((p) => p.creadas), marker: { color: colores }, text: porPais.map((p) => fmtNum(p.creadas)), textposition: 'outside' }]} layout={{ showlegend: false }} />
        </div>
        <div className="tarjeta-seccion">
          <h2>Conversión a formalizada</h2>
          <Grafico height={300} data={[{ type: 'bar', x: nombres, y: porPais.map((p) => p.conv), marker: { color: colores }, text: porPais.map((p) => fmtPct(p.conv)), textposition: 'outside' }]} layout={{ showlegend: false, yaxis: { tickformat: '.0%' } }} />
        </div>
      </div>

      <div className="tarjeta-seccion">
        <h2>Resultado final por país</h2>
        <p className="sub">Participación de cada resultado en las solicitudes creadas</p>
        <Grafico height={320} data={resTrazas} layout={{ barmode: 'stack', yaxis: { tickformat: '.0%' } }} />
      </div>
    </div>
  )
}
