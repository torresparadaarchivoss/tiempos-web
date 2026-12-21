import { useEffect, useRef, useState } from 'react'
import { DayPicker, type DateRange } from 'react-day-picker'
import { es } from 'react-day-picker/locale'
import 'react-day-picker/style.css'

// Un solo selector de calendario: un clic elige un día, dos clics eligen un rango.
// Desde y hasta siguen siendo aaaa-mm-dd; un día es desde === hasta.
type Props = {
  desde: string
  hasta: string
  onChange: (p: { desde: string; hasta: string }) => void
  disabled?: boolean
}

const aDate = (iso: string) => {
  const [y, m, d] = iso.split('-').map(Number)
  return new Date(y, m - 1, d)
}

const aIso = (d: Date) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`

const corto = (iso: string) =>
  aDate(iso).toLocaleDateString('es', { day: 'numeric', month: 'short', year: 'numeric' })

export default function FiltroFechas({ desde, hasta, onChange, disabled = false }: Props) {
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

  return (
    <div className="filtro-fechas" ref={caja}>
      <span className="filtro-fechas-titulo">Periodo</span>
      <button
        type="button"
        className="filtro-fechas-boton"
        disabled={disabled}
        aria-expanded={abierto}
        onClick={() => setAbierto((v) => !v)}
      >
        📅 {etiqueta}
      </button>
      {abierto && !disabled && (
        <div className="filtro-fechas-pop">
          <DayPicker
            mode="range"
            selected={seleccion}
            onSelect={elegir}
            defaultMonth={aDate(hasta)}
            locale={es}
            showOutsideDays
          />
          <p className="filtro-fechas-ayuda">Un clic = un día · dos clics = rango</p>
        </div>
      )}
    </div>
  )
}
