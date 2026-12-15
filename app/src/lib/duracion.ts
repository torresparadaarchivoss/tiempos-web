// Horas hábiles en formato días-horas-minutos (12d4h10min). Un día hábil = 9 HH (teórico diario de Equipo).
// Las partes en cero no se muestran: 45min, 2h10min, 1d0h5min.
export function fmtDHM(h: number | null | undefined): string {
  if (h == null || !Number.isFinite(h)) return '—'
  const total = Math.round(h * 60)
  const d = Math.floor(total / 540)
  const hr = Math.floor((total % 540) / 60)
  const mi = total % 60
  return `${d > 0 ? `${d}d` : ''}${d > 0 || hr > 0 ? `${hr}h` : ''}${mi}min`
}
