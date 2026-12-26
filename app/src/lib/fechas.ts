// Fechas en hora LOCAL (no UTC): evita que "hasta" caiga en el día siguiente después de las 6 p.m. en Costa Rica.
export function ymd(d: Date): string {
  const y = d.getFullYear()
  const m = String(d.getMonth() + 1).padStart(2, '0')
  const dia = String(d.getDate()).padStart(2, '0')
  return `${y}-${m}-${dia}`
}

// Formato en español para mostrar: 10/08/2026
export function fechaEs(iso: string): string {
  const [y, m, d] = iso.split('-')
  return `${d}/${m}/${y}`
}

// Periodo por defecto: el mes en curso, del día 1 a hoy (hora local). Desde el 2026-12-26 la base guarda detalle del
// mes en curso y el anterior; los meses viejos están como resultados ya calculados por mes completo (ver mesCompleto).
export function periodoPorDefecto(): { desde: string; hasta: string } {
  const hoy = new Date()
  return { desde: ymd(new Date(hoy.getFullYear(), hoy.getMonth(), 1)), hasta: ymd(hoy) }
}

// Mes completo (día 1 al último) de una fecha aaaa-mm-dd: el periodo con que se guardan los meses del histórico.
export function mesCompleto(iso: string): { desde: string; hasta: string } {
  const [y, m] = iso.split('-').map(Number)
  return { desde: ymd(new Date(y, m - 1, 1)), hasta: ymd(new Date(y, m, 0)) }
}
