import { useEffect, useState, type CSSProperties } from 'react'
import { sb } from '../lib/supabase'
import { Kpi, Grafico, PALETA } from '../components/ui'
import { tiposConsulta, etapaConsulta } from '../lib/tipos'

// Sección DAC (función equipo_dac y equipo_dac_mes). Solo roles DAC; sin solicitudes de prueba;
// solicitudes con a lo sumo un paso por PENDIENTES.
type Res = { total: number; aprobadas: number; rechazadas: number; rech_recepcion: number; desercion: number; en_proceso: number }
type PersonaLt = { usuario: string; rol: string; estadias: number; solicitudes: number; promedio_hh: number | null; horas: number; promedio_hh_sin_pend: number | null }
type Prod = { usuario: string; rol: string; solicitudes: number; por_dia: number; teorico: number | null; diferencia: number | null; hh_sin_pend: number | null }
type Asesor = { usuario: string; rol: string; solicitudes: number; pendientes: number; pend_por_solicitud: number | null; rech_recepcion: number; rech_recepcion_pct: number | null; rech_analista: number; rech_analista_pct: number | null }
type DacDato = {
  dias_habiles: number
  resultados: Res
  lead_time: { n: number; promedio_creacion_dias: number | null; promedio_asignacion_dias: number | null; promedio_hh_asignacion: number | null }
  persona_lt: PersonaLt[]
  flujo_dia: { dia: number; n: number }[]
  flujo_hora: { hora: number; n: number }[]
  flujo_dia_hora: { dia: number; hora: number; n: number }[]
  pendientes: { grupo: string; orden: number; n: number }[]
  productividad: Prod[]
  asesores: Asesor[]
  capacidad: { hh_promedio_estadia: number | null; minutos_optimos: number | null; max_teorico_dia: number | null; max_observado_dia: number }
}
// Tiempos por analista: solicitudes cuyo tiempo es menor o igual a cada encabezado (de 5 en 5 minutos)
// Tope de 40 min: lo que tarda más va a la columna "+40" (casos como preaprobado que aún no se tratan)
type Distribucion = { cabeceras: number[]; filas: { usuario: string; total: number; valores: number[]; mas: number }[] }
type Mes = { tiempos: { mes: string; promedio_dias: number | null; n: number }[]; productividad: { mes: string; solicitudes: number; personas: number }[] }

const pct = (a: number, b: number) => (b > 0 ? `${((a / b) * 100).toFixed(1)}%` : '—')
const nf = (n: number) => n.toLocaleString('es-CR')
// Horas hábiles: menos de 1 HH se muestra en minutos para que se aprecie el dato
const hh = (v: number | null | undefined, decimales = 1) => {
  if (v == null) return '—'
  if (v < 1) return `${Math.round(v * 60)} min`
  return `${v.toFixed(decimales)} HH`
}

// Formato condicional con la paleta del mapa de calor: 0 = fondo claro, medio = verde, máximo = navy
const mezclar = (a: string, b: string, t: number) => {
  const pa = [1, 3, 5].map((i) => parseInt(a.slice(i, i + 2), 16))
  const pb = [1, 3, 5].map((i) => parseInt(b.slice(i, i + 2), 16))
  return '#' + pa.map((x, i) => Math.round(x + (pb[i] - x) * t).toString(16).padStart(2, '0')).join('')
}
const colorCelda = (v: number, max: number) => {
  const t = max > 0 ? Math.min(1, Math.max(0, v / max)) : 0
  return t < 0.5 ? mezclar('#F2F4F7', PALETA.verde, t * 2) : mezclar(PALETA.verde, PALETA.navy, (t - 0.5) * 2)
}
const celda = (v: number, max: number): CSSProperties => {
  const fondo = colorCelda(v, max)
  return { background: fondo, color: max > 0 && v / max > 0.6 ? '#fff' : undefined }
}

// parte: qué subpágina muestra (cada pestaña de Equipo y DAC renderiza una parte)
// Roles asociados al DAC (sin contar analistas, que son el rol DAC). Comercial y SIN CLASIFICAR no entran.
const ASOCIADOS = ['DAC', 'JEFATURA DAC', 'OTRO']

export type Pendientes = 'hasta_uno' | 'todas' | 'sin' | 'una' | 'dos_o_mas'

export default function EquipoDac({ idPais, desde, hasta, parte, soloAnalistas, pend, verif, tipo, etapa, canal }: { idPais: number; desde: string; hasta: string; parte: 'dac' | 'prod' | 'mes'; soloAnalistas: boolean; pend: Pendientes; verif: boolean; tipo: string; etapa: string; canal: string }) {
  const [dato, setDato] = useState<DacDato | null>(null)
  const [mes, setMes] = useState<Mes | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [tiempos, setTiempos] = useState<Distribucion | null>(null)

  useEffect(() => {
    let vivo = true
    sb.rpc('equipo_dac_tiempos', { p_pais: idPais, p_desde: desde, p_hasta: hasta, p_tipos: tiposConsulta(tipo), p_etapas: etapaConsulta(etapa) }).then(({ data, error: err }) => {
      if (vivo && !err && data) setTiempos(data as Distribucion)
    })
    return () => { vivo = false }
  }, [idPais, desde, hasta, tipo, etapa])

  useEffect(() => {
    let vivo = true
    sb.rpc('equipo_dac', { p_pais: idPais, p_desde: desde, p_hasta: hasta, p_solo_analistas: soloAnalistas, p_asociados: ASOCIADOS, p_pend: pend, p_tipos: tiposConsulta(tipo), p_etapas: etapaConsulta(etapa), p_canales: canal ? [canal] : null, p_verif: verif }).then(({ data, error: err }) => {
      if (!vivo) return
      if (err) setError('No se pudo calcular el equipo DAC: ' + err.message)
      else {
        // Si la función en la base no trae algún campo (migración sin reaplicar), se usa lista vacía
        const d = data as Partial<DacDato>
        setDato({ ...d, flujo_dia_hora: d.flujo_dia_hora ?? [], flujo_hora: d.flujo_hora ?? [], persona_lt: d.persona_lt ?? [], productividad: d.productividad ?? [], asesores: d.asesores ?? [], pendientes: d.pendientes ?? [] } as DacDato)
      }
    })
    return () => { vivo = false }
  }, [idPais, desde, hasta, soloAnalistas, pend, verif, tipo, etapa, canal])

  // Series mensuales: no dependen del periodo ni de los filtros de la página
  useEffect(() => {
    let vivo = true
    sb.rpc('equipo_dac_mes', { p_pais: idPais, p_roles_dac: ASOCIADOS }).then(({ data, error: err }) => {
      if (vivo && !err) setMes(data as Mes)
    })
    return () => { vivo = false }
  }, [idPais])

  if (error) return <p className="error">{error}</p>
  if (!dato) return <p className="cargando">Calculando equipo DAC…</p>

  const r = dato.resultados
  // Horas hábiles del modelo (L-V 8:00–17:00). Días: hasta el último día del periodo o el último con datos
  const HORAS_HABILES = Array.from({ length: 10 }, (_, i) => 8 + i)
  const diasMes = Math.max(1, new Date(hasta + 'T00:00:00').getDate(), ...dato.flujo_dia_hora.map((x) => x.dia))
  // Resumen gerencial: promedios de los analistas DAC (no del equipo completo)
  const analistasDac = dato.persona_lt.filter((p) => p.rol === 'DAC' && p.promedio_hh_sin_pend != null)
  const promSinPend = analistasDac.length ? analistasDac.reduce((a, p) => a + (p.promedio_hh_sin_pend ?? 0), 0) / analistasDac.length : null
  const asesoresDac = dato.asesores.filter((a) => a.rol === 'DAC')
  const pendTotal = asesoresDac.reduce((a, x) => a + x.pendientes, 0)
  const solTotal = asesoresDac.reduce((a, x) => a + x.solicitudes, 0)

  return (
    <>
      {parte === 'dac' && <>
      {/* Un solo bloque de indicadores clave, en orden de lectura gerencial */}
      <div className="kpis">
        <Kpi label="Aprobadas" value={pct(r.aprobadas, r.total)} foot={`${nf(r.aprobadas)} de ${nf(r.total)}`} tono="verde" />
        <Kpi label="Rechazadas" value={pct(r.rechazadas, r.total)} foot={`Recepción: ${pct(r.rech_recepcion, r.total)}`} tono="naranja" />
        <Kpi label="Minutos óptimos" value={dato.capacidad.minutos_optimos != null ? `${dato.capacidad.minutos_optimos.toFixed(1)} min` : '—'} foot="suma de estados DAC por solicitud, sin PENDIENTE ni estados de aprobación" tono="verde" />
        <Kpi label="Teórico diario"value={dato.capacidad.max_teorico_dia?.toFixed(2) ?? '—'} foot="solicitudes por analista" tono="navy" />
        <Kpi label="Tiempo por solicitud" value={hh(promSinPend, 2)} foot="analistas DAC, sin pendientes ni aprobación" tono="cielo" />
        <Kpi label="Pendientes por solicitud" value={solTotal > 0 ? (pendTotal / solTotal).toFixed(2) : '—'} foot={`${nf(pendTotal)} en ${nf(solTotal)} solicitudes`} tono="naranja" />
        <Kpi label="Lead time" value={dato.lead_time.promedio_creacion_dias?.toFixed(1) ?? '—'} foot="días, creación a resolución" tono="navy" />
      </div>

      <div className="tarjeta-seccion">
        <h2>Solicitudes por analista según su tiempo</h2>
        <p className="sub">Cada celda cuenta las solicitudes del analista que tardaron igual o menos que el encabezado (minutos hábiles). Mismo cálculo que el tiempo óptimo.</p>
        {!tiempos || tiempos.cabeceras.length === 0 ? (
          <p className="sub">Sin solicitudes con tiempo en el periodo.</p>
        ) : (() => {
          const reales = tiempos.filas.flatMap((f) => [...f.valores.map((v, i) => v - (i > 0 ? f.valores[i - 1] : 0)), f.mas])
          const mx = Math.max(1, ...reales)
          return (
            <div className="tabla-scroll">
              <table>
                <thead>
                  <tr>
                    <th>Analista</th><th>Solicitudes</th>
                    {tiempos.cabeceras.map((c) => <th key={c}>-{c}</th>)}
                    <th>+40</th>
                  </tr>
                </thead>
                <tbody>{tiempos.filas.map((f) => (
                  <tr key={f.usuario}>
                    <td>{f.usuario}</td><td>{f.total}</td>
                    {f.valores.map((v, i) => {
                      // La base devuelve acumulados (≤ encabezado): cada celda muestra solo su intervalo
                      const real = v - (i > 0 ? f.valores[i - 1] : 0)
                      return <td key={i} style={celda(real, mx)}>{real}</td>
                    })}
                    <td style={celda(f.mas, mx)}>{f.mas}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )
        })()}
      </div>

      {tiempos && tiempos.cabeceras.length > 0 && (() => {
        // Cascada: solo analistas DAC, suma en cada rango de 5 min (intervalo, no acumulado) y caída frente al rango anterior
        const analistasDacNombres = new Set(dato.asesores.filter((a) => a.rol === 'DAC').map((a) => a.usuario))
        const filasDac = tiempos.filas.filter((f) => analistasDacNombres.has(f.usuario))
        const sumas = tiempos.cabeceras.map((_, i) => filasDac.reduce((a, f) => a + (f.valores[i] - (i > 0 ? f.valores[i - 1] : 0)), 0))
        const masTotal = filasDac.reduce((a, f) => a + f.mas, 0)
        const valores = [...sumas, masTotal]
        const total = valores.reduce((a, v) => a + v, 0)
        if (total === 0) return null
        const etiquetas = tiempos.cabeceras.map((c, i) => `${i > 0 ? tiempos.cabeceras[i - 1] : 0}–${c} min`).concat([`+${tiempos.cabeceras[tiempos.cabeceras.length - 1]} min`])
        const porcentaje = valores.map((v) => v / total)
        const caida = valores.map((v, i) => (i === 0 || valores[i - 1] === 0 ? null : (v - valores[i - 1]) / valores[i - 1]))
        const textos = porcentaje.map((p, i) => `${(p * 100).toFixed(1)}%${caida[i] == null ? '' : `<br>${caida[i]! > 0 ? '+' : ''}${(caida[i]! * 100).toFixed(0)}%`}`)
        return (
          <div className="tarjeta-seccion">
            <h2>Cascada de solicitudes por rango de tiempo</h2>
            <p className="sub">Porcentaje de solicitudes del equipo y DAC en cada rango de 5 minutos hábiles, de menor a mayor tiempo. La caída compara cada rango con el anterior</p>
            <Grafico height={340} data={[{
              type: 'bar', x: etiquetas, y: porcentaje, text: textos, textposition: 'outside', cliponaxis: false,
              marker: { color: PALETA.verde },
              customdata: valores, hovertemplate: '<b>%{x}</b><br>%{customdata} solicitudes (%{y:.1%})<extra></extra>',
            }]}
              layout={{ showlegend: false, yaxis: { title: { text: 'Porcentaje de solicitudes' }, tickformat: '.0%' }, xaxis: { tickangle: -35 }, margin: { t: 30 } }} />
          </div>
        )
      })()}

      <div className="grid-dos">
      <div className="tarjeta-seccion">
        <h2>Lead time por analista y jefatura</h2>
        <p className="sub">Horas hábiles que cada persona tuvo las solicitudes</p>
        <div className="tabla-scroll">
          <table>
            <thead><tr><th>Usuario</th><th>Rol</th><th>Estadías</th><th>Solicitudes</th><th>Promedio HH por estadía</th><th>Horas hábiles</th></tr></thead>
            <tbody>{(() => {
              const mxSol = Math.max(1, ...dato.persona_lt.map((p) => p.solicitudes))
              const mxHoras = Math.max(1, ...dato.persona_lt.map((p) => p.horas))
              return dato.persona_lt.map((p) => (
                <tr key={p.usuario + p.rol}><td>{p.usuario}</td><td>{p.rol}</td><td>{nf(p.estadias)}</td>
                  <td style={celda(p.solicitudes, mxSol)}>{nf(p.solicitudes)}</td>
                  <td>{hh(p.promedio_hh)}</td>
                  <td style={celda(p.horas, mxHoras)}>{hh(p.horas, 0)}</td></tr>
              ))
            })()}</tbody>
          </table>
        </div>
      </div>

      <div className="tarjeta-seccion">
        <h2>Solicitudes por PENDIENTES</h2>
        <p className="sub">Solicitudes que tocó el equipo elegido, según cuántas veces pasaron por PENDIENTES</p>
        <table>
          <thead><tr><th>Grupo</th><th>Solicitudes</th><th>%</th></tr></thead>
          <tbody>{(() => {
            const total = dato.pendientes.reduce((a, g) => a + g.n, 0)
            const mx = Math.max(1, ...dato.pendientes.map((g) => g.n))
            return dato.pendientes.map((g) => (
              <tr key={g.grupo}><td>{g.grupo}</td><td style={celda(g.n, mx)}>{nf(g.n)}</td><td style={celda(g.n, total)}>{pct(g.n, total)}</td></tr>
            ))
          })()}</tbody>
        </table>
      </div>
      </div>

      <div className="tarjeta-seccion">
            <h2>Solicitudes ingresadas al DAC por día del mes y hora</h2>
            <p className="sub">Cada celda cuenta las solicitudes que entraron al DAC ese día del mes a esa hora</p>
            <Grafico height={420} data={[{
              type: 'heatmap', x: Array.from({ length: diasMes }, (_, i) => i + 1), y: HORAS_HABILES.map((h) => `${h}:00`),
              z: HORAS_HABILES.map((h) => Array.from({ length: diasMes }, (_, d) => dato.flujo_dia_hora.find((x) => x.dia === d + 1 && x.hora === h)?.n ?? 0)),
              zmin: 0, colorscale: [[0, '#F2F4F7'], [0.5, PALETA.verde], [1, PALETA.navy]], hovertemplate: 'día %{x}, %{y}: %{z} solicitudes<extra></extra>',
              colorbar: { title: { text: 'Solicitudes', side: 'right' }, thickness: 12, len: 0.9, outlinewidth: 0, tickfont: { size: 11 } },
            }]}
              layout={{ showlegend: false, margin: { t: 10, r: 10, b: 50, l: 60 }, xaxis: { title: { text: 'Día del mes' }, dtick: 1, tickfont: { size: 11 }, automargin: true }, yaxis: { title: { text: 'Hora' }, autorange: 'reversed', dtick: 2, tickfont: { size: 10 }, automargin: true } }} />
      </div>

      </>}
      {parte === 'prod' && <>
      <div className="kpis">
        <Kpi label="Minutos óptimos por solicitud" value={dato.capacidad.minutos_optimos != null ? `${dato.capacidad.minutos_optimos.toFixed(1)} min` : '—'} foot="suma de estados DAC por solicitud, sin PENDIENTE ni estados de aprobación" tono="verde" />
        <Kpi label="Teórico diario por analista" value={dato.capacidad.max_teorico_dia?.toFixed(2) ?? '—'} foot="solicitudes: 540 min ÷ minutos óptimos" tono="navy" />
        <Kpi label="Máximo observado en un día" value={dato.capacidad.max_observado_dia} foot="solicitudes distintas, un analista, un día" tono="naranja" />
      </div>
      <div className="tarjeta-seccion">
        <h2>Productividad por analista</h2>
        <p className="sub">Solo analistas DAC. Solicitudes distintas por día hábil del periodo ({dato.dias_habiles} días). Teórico diario = 9 HH ÷ tiempo óptimo</p>
        <div className="tabla-scroll">
          <table>
            <thead><tr><th>Usuario</th><th>Solicitudes</th><th>Por día hábil</th><th>Teórico diario</th><th>Diferencia diaria</th><th>Tiempo por solicitud</th></tr></thead>
            <tbody>{dato.productividad.filter((p) => p.rol === 'DAC').map((p) => (
              <tr key={p.usuario}><td>{p.usuario}</td><td>{nf(p.solicitudes)}</td><td>{p.por_dia.toFixed(2)}</td>
                <td>{p.teorico == null ? '—' : p.teorico.toFixed(2)}</td>
                <td>{p.diferencia == null ? '—' : `${p.diferencia > 0 ? '+' : ''}${p.diferencia.toFixed(2)}`}</td>
                <td>{hh(p.hh_sin_pend, 2)}</td></tr>
            ))}</tbody>
          </table>
        </div>
        <p className="sub">Tiempo por solicitud de cada analista: suma de sus HH hábiles en cada solicitud, sin PENDIENTE ni estados de aprobación o expediente (misma regla que el tiempo óptimo).</p>
      </div>

      <div className="tarjeta-seccion">
        <h2>Asesores: pendientes y rechazos</h2>
        <p className="sub">Solo analistas DAC. Pendientes generados = veces que la envió a PENDIENTE. Rechazos por solicitud, en recepción y por analista</p>
        <div className="tabla-scroll">
          <table>
            <thead><tr><th>Usuario</th><th>Rol</th><th>Solicitudes</th><th>Pendientes generados</th><th>Pendientes por solicitud</th><th>Rechazo recepción</th><th>Rechazo analista</th></tr></thead>
            <tbody>{dato.asesores.filter((a) => a.rol === 'DAC').map((a) => (
              <tr key={a.usuario + a.rol}><td>{a.usuario}</td><td>{a.rol}</td><td>{nf(a.solicitudes)}</td><td>{nf(a.pendientes)}</td>
                <td>{a.pend_por_solicitud == null ? '—' : a.pend_por_solicitud.toFixed(2)}</td>
                <td>{nf(a.rech_recepcion)} ({pct(a.rech_recepcion, a.solicitudes)})</td>
                <td>{nf(a.rech_analista)} ({pct(a.rech_analista, a.solicitudes)})</td></tr>
            ))}</tbody>
          </table>
        </div>
      </div>

      </>}
      {parte === 'mes' && mes && (
        <div className="grid-dos">
          <div className="tarjeta-seccion">
            <h2>Tiempo de respuesta por mes</h2>
            <p className="sub">Promedio de días de creación a resolución. Año en curso, sin filtros de periodo, tipo ni canal</p>
            <Grafico height={300} data={[{ type: 'scatter', mode: 'lines+markers', x: mes.tiempos.map((t) => t.mes), y: mes.tiempos.map((t) => t.promedio_dias), line: { color: PALETA.verde } }]}
              layout={{ showlegend: false, yaxis: { title: { text: 'Días' } } }} />
          </div>
          <div className="tarjeta-seccion">
            <h2>Productividad por mes</h2>
            <p className="sub">Solicitudes distintas que tocó el DAC cada mes. Año en curso, sin filtros</p>
            <Grafico height={300} data={[{ type: 'bar', x: mes.productividad.map((t) => t.mes), y: mes.productividad.map((t) => t.solicitudes), marker: { color: PALETA.navy } }]}
              layout={{ showlegend: false, yaxis: { title: { text: 'Solicitudes' } } }} />
          </div>
        </div>
      )}
    </>
  )
}
