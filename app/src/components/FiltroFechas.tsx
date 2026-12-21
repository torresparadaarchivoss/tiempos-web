import { useState } from 'react'

// Filtro de periodo compacto: un solo bloque con modo "Rango" (desde–hasta) o "Un día".
// Mantiene desde/hasta como siempre; en modo "Un día" ambos valen la misma fecha.
type Props = {
  desde: string
  hasta: string
  onChange: (p: { desde: string; hasta: string }) => void
  disabled?: boolean
}

export default function FiltroFechas({ desde, hasta, onChange, disabled = false }: Props) {
  const [modo, setModo] = useState<'rango' | 'dia'>(desde === hasta ? 'dia' : 'rango')

  const cambiarModo = (m: 'rango' | 'dia') => {
    setModo(m)
    if (m === 'dia') onChange({ desde, hasta: desde })
  }

  return (
    <div className="filtro-fechas">
      <div className="filtro-fechas-modo" role="group" aria-label="Modo de fecha">
        <button type="button" className={modo === 'rango' ? 'activo' : ''} onClick={() => cambiarModo('rango')} disabled={disabled}>Rango</button>
        <button type="button" className={modo === 'dia' ? 'activo' : ''} onClick={() => cambiarModo('dia')} disabled={disabled}>Un día</button>
      </div>
      {modo === 'rango' ? (
        <div className="filtro-fechas-campos">
          <label>Desde<input type="date" lang="es-CR" value={desde} disabled={disabled} onChange={(e) => e.target.value && onChange({ desde: e.target.value, hasta: e.target.value > hasta ? e.target.value : hasta })} /></label>
          <label>Hasta<input type="date" lang="es-CR" value={hasta} disabled={disabled} onChange={(e) => e.target.value && onChange({ desde: e.target.value < desde ? e.target.value : desde, hasta: e.target.value })} /></label>
        </div>
      ) : (
        <div className="filtro-fechas-campos">
          <label>Fecha<input type="date" lang="es-CR" value={desde} disabled={disabled} onChange={(e) => e.target.value && onChange({ desde: e.target.value, hasta: e.target.value })} /></label>
        </div>
      )}
    </div>
  )
}
