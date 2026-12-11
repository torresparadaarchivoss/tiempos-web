import { useEffect, useMemo, useState } from 'react'
import { useOutletContext } from 'react-router-dom'
import { sb } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { Cabecera } from '../components/ui'

// Parámetros: reglas (SLA y roles DAC), clasificación de usuarios (canal, rol, activo) y asuetos por país.
// Toda la clasificación se hace en una tabla: se marcan varios usuarios, se aplica un rol, canal o estado
// a la selección y se guarda todo junto. RLS solo permite cambios a los administradores del país.

// Roles que cuentan en Equipo y DAC. ANALISTA ya no se ofrece: no cuenta como analista DAC.
const ROLES = ['DAC', 'JEFATURA DAC', 'JEFATURA', 'OTRO']
const ROL_LEGADO = 'ANALISTA'
// Etiquetas claras: el rol DAC es el analista; los demás roles son asociados del DAC
const ETIQUETA_ROL: Record<string, string> = {
  DAC: 'DAC: analista (cuenta en Equipo y DAC)',
  'JEFATURA DAC': 'JEFATURA DAC (asociado DAC)',
  JEFATURA: 'JEFATURA (no cuenta en DAC)',
  OTRO: 'OTRO (asociado DAC)',
  [ROL_LEGADO]: 'ANALISTA (no cuenta en DAC: cambiar a DAC)',
}

type Usuario = { usuario: string; canal: string | null; rol: string | null; activo: boolean }
type Fila = { usuario: string; canal: string; rol: string; activo: boolean; clasificado: boolean }
type Asueto = { fecha: string; descripcion: string | null }
type Filtro = 'todos' | 'sin' | 'cambios'

const clave = (f: { usuario: string; canal: string; rol: string; activo: boolean }) => JSON.stringify([f.usuario, f.canal, f.rol, f.activo])

export default function Parametros() {
  const { pais } = useOutletContext<{ pais: { id_pais: number; nombre: string } }>()
  const { perfil, adminPaises } = useAuth()
  // Solo se muestran usuarios y reglas del país que administra (o de todos, si es super admin)
  const puedeAdministrar = !!perfil?.es_admin || adminPaises.includes(pais.id_pais)
  const [filas, setFilas] = useState<Fila[]>([])
  const [original, setOriginal] = useState<Record<string, string>>({})
  const [sla, setSla] = useState('24')
  const [rolesDac, setRolesDac] = useState('DAC')
  const [asuetos, setAsuetos] = useState<Asueto[]>([])
  const [nuevoAsueto, setNuevoAsueto] = useState({ fecha: '', descripcion: '' })
  const [seleccion, setSeleccion] = useState<Set<string>>(new Set())
  const [buscar, setBuscar] = useState('')
  const [filtro, setFiltro] = useState<Filtro>('todos')
  const [bulkRol, setBulkRol] = useState('DAC')
  const [bulkCanal, setBulkCanal] = useState('')
  const [mensaje, setMensaje] = useState<string | null>(null)
  const [cargando, setCargando] = useState(true)
  const [guardando, setGuardando] = useState(false)

  async function cargar() {
    setCargando(true)
    const [u, real, p, a] = await Promise.all([
      sb.from('usuario_operativo').select('usuario, canal, rol, activo').eq('id_pais', pais.id_pais).order('usuario'),
      sb.from('usuario_real').select('nombre').eq('id_pais', pais.id_pais),
      sb.from('parametro_pais').select('clave, valor').eq('id_pais', pais.id_pais),
      sb.from('asueto').select('fecha, descripcion').eq('id_pais', pais.id_pais).order('fecha'),
    ])
    const errores = [u.error, real.error, p.error, a.error].filter(Boolean).map((e) => e!.message)
    if (errores.length) avisar('No se pudieron cargar todos los datos: ' + errores.join(' · '), false)
    const clasificados: Fila[] = ((u.data as Usuario[]) ?? []).map((x) => ({
      usuario: x.usuario, canal: x.canal ?? '', rol: x.rol ?? '', activo: x.activo, clasificado: true,
    }))
    const nombres = new Set(clasificados.map((x) => x.usuario))
    const sinClasificar: Fila[] = [...new Set((real.data ?? []).map((x: { nombre: string }) => x.nombre))]
      .filter((n) => n && !nombres.has(n))
      .sort()
      .map((n) => ({ usuario: n, canal: '', rol: '', activo: true, clasificado: false }))
    const todas = [...clasificados, ...sinClasificar].sort((x, y) => x.usuario.localeCompare(y.usuario))
    setFilas(todas)
    setOriginal(Object.fromEntries(todas.map((f) => [f.usuario, clave(f)])))
    setSeleccion(new Set())
    const par = Object.fromEntries((p.data ?? []).map((x: { clave: string; valor: string }) => [x.clave, x.valor]))
    setSla(par.SLA_HH ?? '24')
    setRolesDac(par.ROLES_DAC ?? 'DAC')
    setAsuetos((a.data as Asueto[]) ?? [])
    setCargando(false)
  }

  useEffect(() => { if (puedeAdministrar) cargar() }, [pais.id_pais, puedeAdministrar])

  function avisar(texto: string, ok: boolean) {
    setMensaje((ok ? '✔ ' : '✖ ') + texto)
    setTimeout(() => setMensaje(null), 5000)
  }

  const cambiado = (f: Fila) => original[f.usuario] !== clave(f)
  const pendientes = useMemo(() => filas.filter(cambiado), [filas, original])
  const sinClasificarN = filas.filter((f) => !f.clasificado || !f.rol).length

  const visibles = useMemo(() => filas.filter((f) => {
    if (filtro === 'sin' && f.rol) return false
    if (filtro === 'cambios' && !cambiado(f)) return false
    if (buscar && !f.usuario.toUpperCase().includes(buscar.toUpperCase())) return false
    return true
  }), [filas, original, filtro, buscar])

  const todosVisiblesSel = visibles.length > 0 && visibles.every((f) => seleccion.has(f.usuario))

  function cambiar(usuario: string, campo: 'canal' | 'rol' | 'activo', valor: string | boolean) {
    setFilas((lista) => lista.map((x) => (x.usuario === usuario ? { ...x, [campo]: valor } : x)))
  }

  function alternarSel(usuario: string) {
    setSeleccion((s) => {
      const n = new Set(s)
      if (n.has(usuario)) n.delete(usuario); else n.add(usuario)
      return n
    })
  }

  function seleccionarVisibles() {
    setSeleccion((s) => {
      const n = new Set(s)
      if (todosVisiblesSel) visibles.forEach((f) => n.delete(f.usuario))
      else visibles.forEach((f) => n.add(f.usuario))
      return n
    })
  }

  function aplicarASeleccion(campo: 'canal' | 'rol' | 'activo', valor: string | boolean) {
    if (seleccion.size === 0) return avisar('Selecciona al menos un usuario', false)
    setFilas((lista) => lista.map((x) => (seleccion.has(x.usuario) ? { ...x, [campo]: valor } : x)))
  }

  async function guardarTodo() {
    if (pendientes.length === 0) return
    setGuardando(true)
    const { error } = await sb.from('usuario_operativo').upsert(pendientes.map((f) => ({
      id_pais: pais.id_pais, usuario: f.usuario, canal: f.canal.trim() || null, rol: f.rol || null, activo: f.activo,
    })))
    setGuardando(false)
    avisar(error ? 'No se pudieron guardar los cambios: ' + error.message : `Guardados ${pendientes.length} cambios`, !error)
    if (!error) cargar()
  }

  async function quitarSeleccion() {
    const quitables = [...seleccion].filter((u) => filas.find((f) => f.usuario === u)?.clasificado)
    if (quitables.length === 0) return avisar('Ninguno de los seleccionados tiene clasificación que quitar', false)
    if (!window.confirm(`¿Quitar la clasificación de ${quitables.length} usuario(s)? Los que sigan en los datos volverán a "Sin clasificar".`)) return
    const { error } = await sb.from('usuario_operativo').delete().eq('id_pais', pais.id_pais).in('usuario', quitables)
    avisar(error ? 'No se pudo quitar: ' + error.message : `Quitados ${quitables.length} usuario(s)`, !error)
    if (!error) cargar()
  }

  async function guardarReglas() {
    const { error } = await sb.from('parametro_pais').upsert([
      { id_pais: pais.id_pais, clave: 'SLA_HH', valor: sla },
      { id_pais: pais.id_pais, clave: 'ROLES_DAC', valor: rolesDac },
    ])
    avisar(error ? 'No se pudieron guardar las reglas: ' + error.message : 'Reglas guardadas', !error)
    if (!error) setTimeout(() => window.location.reload(), 1200)
  }

  async function agregarAsueto() {
    if (!nuevoAsueto.fecha) return
    const { error } = await sb.from('asueto').upsert({
      id_pais: pais.id_pais, fecha: nuevoAsueto.fecha, descripcion: nuevoAsueto.descripcion || null,
    })
    avisar(error ? 'No se pudo agregar: ' + error.message : 'Asueto agregado', !error)
    if (!error) { setNuevoAsueto({ fecha: '', descripcion: '' }); cargar() }
  }

  async function quitarAsueto(fecha: string) {
    const { error } = await sb.from('asueto').delete().eq('id_pais', pais.id_pais).eq('fecha', fecha)
    avisar(error ? 'No se pudo quitar: ' + error.message : 'Asueto quitado', !error)
    if (!error) cargar()
  }

  if (!puedeAdministrar) {
    return <p className="cargando">No administras {pais.nombre}. Elige en el selector de País uno donde seas administrador.</p>
  }
  if (cargando) return <p className="cargando">Cargando parámetros de {pais.nombre}…</p>

  const opcionesRol = (actual: string) => [
    ...ROLES,
    ...(actual === ROL_LEGADO ? [ROL_LEGADO] : []),
  ]

  return (
    <div className="resumen">
      <Cabecera kicker="Parámetros" titulo="Ajustá las reglas del tablero" sub="Usuarios, reglas y asuetos. Se guardan en la base." pose="prestamito_planos" />
      {mensaje && <div className="aviso-guardado">{mensaje}</div>}

      <div className="tarjeta-seccion">
        <h2>Reglas</h2>
        <p className="sub">SLA en horas hábiles y roles que cuentan como gestión DAC</p>
        <div className="filtros-resumen">
          <label>SLA (HH)<input type="number" min="1" value={sla} onChange={(e) => setSla(e.target.value)} /></label>
          <label>Roles DAC (separados por coma)<input type="text" value={rolesDac} onChange={(e) => setRolesDac(e.target.value.toUpperCase())} /></label>
          <button type="button" className="pestana activa" onClick={guardarReglas}>Guardar reglas</button>
        </div>
      </div>

      <div className="tarjeta-seccion">
        <h2>Clasificación de usuarios</h2>
        <p className="sub">
          Un solo lugar para todos los usuarios del país. Marca varios con la casilla, aplica rol, canal o estado a la selección
          y guarda todo con «Guardar cambios». Los roles DAC cuentan en Equipo y DAC.
          {sinClasificarN > 0 && <> <b>{sinClasificarN}</b> sin rol.</>}
        </p>

        <div className="filtros-resumen">
          <label>Buscar<input type="text" value={buscar} onChange={(e) => setBuscar(e.target.value)} placeholder="Nombre de usuario" /></label>
          <label>Mostrar
            <select value={filtro} onChange={(e) => setFiltro(e.target.value as Filtro)}>
              <option value="todos">Todos</option>
              <option value="sin">Sin rol</option>
              <option value="cambios">Con cambios sin guardar</option>
            </select>
          </label>
        </div>

        <div className="filtros-resumen">
          <span className="sub">{seleccion.size} seleccionados</span>
          <label>Rol<select value={bulkRol} onChange={(e) => setBulkRol(e.target.value)}>{ROLES.map((r) => <option key={r} value={r}>{ETIQUETA_ROL[r]}</option>)}</select></label>
          <button type="button" className="pestana" onClick={() => aplicarASeleccion('rol', bulkRol)}>Aplicar rol a seleccionados</button>
          <button type="button" className="pestana" onClick={() => aplicarASeleccion('rol', '')}>Quitar rol a seleccionados</button>
          <label>Canal<input type="text" value={bulkCanal} onChange={(e) => setBulkCanal(e.target.value)} /></label>
          <button type="button" className="pestana" onClick={() => aplicarASeleccion('canal', bulkCanal.trim())}>Aplicar canal</button>
          <button type="button" className="pestana" onClick={() => aplicarASeleccion('activo', true)}>Marcar activos</button>
          <button type="button" className="pestana" onClick={() => aplicarASeleccion('activo', false)}>Marcar inactivos</button>
          <button type="button" className="pestana" onClick={quitarSeleccion}>Quitar clasificación de seleccionados</button>
        </div>

        <div className="tabla-scroll">
          <table>
            <thead>
              <tr>
                <th><input type="checkbox" checked={todosVisiblesSel} onChange={seleccionarVisibles} aria-label="Seleccionar visibles" /></th>
                <th>Usuario</th><th>Estado</th><th>Canal</th><th>Rol</th><th>Activo</th>
              </tr>
            </thead>
            <tbody>{visibles.map((f) => (
              <tr key={f.usuario} className={cambiado(f) ? 'fila-cambiada' : undefined}>
                <td><input type="checkbox" checked={seleccion.has(f.usuario)} onChange={() => alternarSel(f.usuario)} /></td>
                <td>{f.usuario}</td>
                <td>{f.rol ? 'Clasificado' : <b>Sin rol</b>}</td>
                <td><input type="text" value={f.canal} onChange={(e) => cambiar(f.usuario, 'canal', e.target.value)} /></td>
                <td>
                  <select value={f.rol} onChange={(e) => cambiar(f.usuario, 'rol', e.target.value)}>
                    <option value="">Sin rol</option>
                    {opcionesRol(f.rol).map((r) => <option key={r} value={r}>{ETIQUETA_ROL[r] ?? r}</option>)}
                  </select>
                </td>
                <td><input type="checkbox" checked={f.activo} onChange={(e) => cambiar(f.usuario, 'activo', e.target.checked)} /></td>
              </tr>
            ))}</tbody>
          </table>
        </div>

        <div className="filtros-resumen">
          <button type="button" className="pestana activa" disabled={pendientes.length === 0 || guardando} onClick={guardarTodo}>
            {guardando ? 'Guardando…' : `Guardar cambios (${pendientes.length})`}
          </button>
          <button type="button" className="pestana" disabled={pendientes.length === 0} onClick={cargar}>Descartar cambios</button>
        </div>
      </div>

      <div className="tarjeta-seccion">
        <h2>Asuetos</h2>
        <p className="sub">Días sin horas hábiles. Afectan los días de respuesta del tablero.</p>
        <table>
          <thead><tr><th>Fecha</th><th>Descripción</th><th></th></tr></thead>
          <tbody>{asuetos.map((a) => (
            <tr key={a.fecha}><td>{a.fecha}</td><td>{a.descripcion}</td>
              <td><button type="button" className="pestana" onClick={() => quitarAsueto(a.fecha)}>Quitar</button></td></tr>
          ))}</tbody>
        </table>
        <div className="filtros-resumen">
          <label>Fecha<input type="date" value={nuevoAsueto.fecha} onChange={(e) => setNuevoAsueto({ ...nuevoAsueto, fecha: e.target.value })} /></label>
          <label>Descripción<input type="text" value={nuevoAsueto.descripcion} onChange={(e) => setNuevoAsueto({ ...nuevoAsueto, descripcion: e.target.value })} /></label>
          <button type="button" className="pestana activa" onClick={agregarAsueto}>Agregar asueto</button>
        </div>
      </div>
    </div>
  )
}
