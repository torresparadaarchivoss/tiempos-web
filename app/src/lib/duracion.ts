// Horas hábiles en formato "10d 11h 14min". Un día hábil = 9 HH (teórico diario de Equipo).
// Las partes en cero no se muestran: "45min", "2h 10min", "10d 14min" (sin 0h).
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
  const partes: string[] = []
  if (d > 0) partes.push(`${d}d`)
  if (hr > 0) partes.push(`${hr}h`)
  if (mi > 0 || partes.length === 0) partes.push(`${mi}min`)
  return partes.join(' ')
}
