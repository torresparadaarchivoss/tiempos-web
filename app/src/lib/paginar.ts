// PostgREST devuelve como máximo 1000 filas por consulta. resumen_mensual tiene una fila por
// mes, tipo, categorización y resultado, así que puede pasar ese límite: se lee por páginas.
const TAMANO = 1000

type Pagina<T> = PromiseLike<{ data: T[] | null; error: { message: string } | null }>

export async function leerTodas<T>(consulta: (desde: number, hasta: number) => Pagina<T>): Promise<{ data: T[]; error: string | null }> {
  const todas: T[] = []
  for (let desde = 0; ; desde += TAMANO) {
    const { data, error } = await consulta(desde, desde + TAMANO - 1)
    if (error) return { data: todas, error: error.message }
    const pagina = data ?? []
    todas.push(...pagina)
    if (pagina.length < TAMANO) return { data: todas, error: null }
  }
}
