import { useEffect, useRef, useState } from 'react'
import { DayPicker, type DateRange } from 'react-day-picker'
import { es } from 'react-day-picker/locale'
import 'react-day-picker/style.css'
import { mesCompleto, periodoPorDefecto } from '../lib/fechas'

// Un solo selector de calendario: un clic elige un día, dos clics eligen un rango.
// Desde y hasta siguen siendo aaaa-mm-dd; un día es desde === hasta.
type Props = {
  desde: string
  hasta: string
  onChange: (p: { desde: string; hasta: string }) => void
  disabled?: boolean
  minimo?: string | null  // primer día con detalle por solicitud (páginas de detalle); antes no se puede elegir
}

const aDate = (iso: string) => {
  const [y, m, d] = iso.split('-').map(Number)
  return new Date(y, m - 1, d)
}

const aIso = (d: Date) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`

const corto = (iso: string) =>
  aDate(iso).toLocaleDateString('es', { day: 'numeric', month: 'short', year: 'numeric' })

export default function FiltroFechas({ desde, hasta, onChange, disabled = false, minimo = null }: Props) {
  const [abierto, setAbierto] = useState(false)
  const caja = useRef<HTMLDivElement>(null)

  // Cierra al hacer clic afuera
  useEffect(() => {
    if (!abierto) return
    const fuera = (e: MouseEvent) => {
      if (caja.current && !caja.current.contains(e.target as Node)) setAbierto(false)
    }
    document.addEventListener('mousedown', fuera)
    return () => document.removeEventListener('mousedown', fuera)
  }, [abierto])

  const seleccion: DateRange = { from: aDate(desde), to: aDate(hasta) }

  const elegir = (r: DateRange | undefined) => {
    if (!r?.from) return
    const ini = aIso(r.from)
    const fin = aIso(r.to ?? r.from)
    onChange({ desde: ini, hasta: fin })
  }

  const etiqueta = desde === hasta ? corto(desde) : `${corto(desde)} – ${corto(hasta)}`

  // Meses del año en curso: el mes completo es el periodo con que quedan guardados los meses del histórico; el mes en
  // curso va del día 1 a hoy (es el que tiene detalle).
  const actual = periodoPorDefecto()
  const meses = Array.from({ length: Number(actual.desde.slice(5, 7)) }, (_, i) => {
    const iso = `${actual.desde.slice(0, 4)}-${String(i + 1).padStart(2, '0')}-01`
    const p = iso === actual.desde ? actual : mesCompleto(iso)
    return { ...p, nombre: aDate(iso).toLocaleDateString('es', { month: 'long' }) }
  }).filter((m) => !minimo || m.hasta >= minimo).reverse()
  const mesElegido = meses.find((m) => m.desde === desde && m.hasta === hasta)?.desde ?? ''

  return (
    <div className="filtro-fechas" ref={caja}>
      <span className="filtro-fechas-titulo">Periodo</span>
      <select className="filtro-fechas-mes" value={mesElegido} disabled={disabled} aria-label="Mes"
        onChange={(e) => { const m = meses.find((x) => x.desde === e.target.value); if (m) onChange({ desde: m.desde, hasta: m.hasta }) }}>
        <option value="" disabled>Mes…</option>
        {meses.map((m) => <option key={m.desde} value={m.desde}>{m.nombre.charAt(0).toUpperCase() + m.nombre.slice(1)}</option>)}
      </select>
      <button
        type="button"
        className="filtro-fechas-boton"
        disabled={disabled}
        aria-expanded={abierto}
        onClick={() => setAbierto((v) => !v)}
      >
        📅 {etiqueta}
      </button>
      {minimo && <span className="filtro-fechas-minimo">Detalle desde el {minimo.split('-').reverse().join('/')}</span>}
      {abierto && !disabled && (
        <div className="filtro-fechas-pop">
          <DayPicker
            mode="range"
            selected={seleccion}
            onSelect={elegir}
            defaultMonth={aDate(hasta)}
            disabled={minimo ? { before: aDate(minimo) } : undefined}
            locale={es}
            showOutsideDays
          />
          <p className="filtro-fechas-ayuda">Un clic = un día · dos clics = rango.{minimo ? ' Para meses anteriores: Resumen y Comparativo.' : ''}</p>
        </div>
      )}
    </div>
  )
}
