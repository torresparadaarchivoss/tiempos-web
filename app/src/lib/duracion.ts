// Horas hábiles en formato días-horas-minutos (12d4h10min). Un día hábil = 9 HH (teórico diario de Equipo).
// Las partes en cero no se muestran: 45min, 2h10min, 1d0h5min.
// Color según HH frente al SLA de 24 HH: hasta 8 = bueno, 8–24 = atención, más de 24 = fuera de SLA
export function claseTiempo(h: number | null | undefined): string {
  if (h == null || !Number.isFinite(h)) return ''
  if (h <= 8) return 'tiempo-bueno'
  if (h <= 24) return 'tiempo-atencion'
  return 'tiempo-critico'
}

export function fmtDHM(h: number | null | undefined): string {
  if (h == null || !Number.isFinite(h)) return '—'
  const total = Math.round(h * 60)
  const d = Math.floor(total / 540)
  const hr = Math.floor((total % 540) / 60)
  const mi = total % 60
  return `${d > 0 ? `${d}d` : ''}${d > 0 || hr > 0 ? `${hr}h` : ''}${mi}min`
}
