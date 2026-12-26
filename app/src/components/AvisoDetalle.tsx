import { fechaEs } from '../lib/fechas'
import type { Periodo } from '../lib/contexto'

// Aviso cuando el periodo elegido empieza antes del detalle por solicitud que guarda la base (mes en curso y anterior).
// Los meses anteriores están en Resumen y Comparativo (todo el año).
export default function AvisoDetalle({ periodo, detalleDesde }: { periodo: Periodo; detalleDesde: string | null }) {
  if (!detalleDesde || periodo.desde >= detalleDesde) return null
  return (
    <p className="aviso-detalle">
      El detalle por solicitud está disponible desde el {fechaEs(detalleDesde)}: esta página muestra del {fechaEs(detalleDesde)} en
      adelante. Para meses anteriores usá Resumen y Comparativo, que tienen todo el año.
    </p>
  )
}
