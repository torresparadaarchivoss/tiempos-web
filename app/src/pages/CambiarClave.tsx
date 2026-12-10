import { useState, type FormEvent } from 'react'
import { sb } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { Cabecera } from '../components/ui'

// Pantalla obligatoria para quien entra con una contraseña genérica. No deja usar el sitio hasta cambiarla.
const MINIMO = 8

export default function CambiarClave() {
  const { recargar, salir } = useAuth()
  const [nueva, setNueva] = useState('')
  const [repetir, setRepetir] = useState('')
  const [error, setError] = useState<string | null>(null)
  const [guardando, setGuardando] = useState(false)

  async function guardar(e: FormEvent) {
    e.preventDefault()
    setError(null)
    if (nueva.length < MINIMO) return setError(`La contraseña debe tener al menos ${MINIMO} caracteres.`)
    if (nueva !== repetir) return setError('Las dos contraseñas no coinciden.')
    setGuardando(true)
    const { error: errClave } = await sb.auth.updateUser({ password: nueva })
    if (errClave) {
      setGuardando(false)
      return setError('No se pudo cambiar la contraseña: ' + errClave.message)
    }
    const { error: errMarca } = await sb.rpc('marcar_clave_cambiada')
    if (errMarca) {
      setGuardando(false)
      return setError('La contraseña cambió, pero no se pudo completar. Vuelve a entrar.')
    }
    await recargar()
    setGuardando(false)
  }

  return (
    <div className="resumen">
      <Cabecera kicker="Primer ingreso" titulo="Cambiá tu contraseña" sub="Por seguridad, debes crear tu propia contraseña antes de usar el tablero." pose="prestamito_planos" />
      <form className="tarjeta-seccion" onSubmit={guardar}>
        <div className="filtros-resumen">
          <label>Nueva contraseña<input type="password" autoComplete="new-password" value={nueva} onChange={(e) => setNueva(e.target.value)} /></label>
          <label>Repetir contraseña<input type="password" autoComplete="new-password" value={repetir} onChange={(e) => setRepetir(e.target.value)} /></label>
        </div>
        {error && <p className="error">{error}</p>}
        <div className="filtros-resumen">
          <button type="submit" className="pestana activa" disabled={guardando}>{guardando ? 'Guardando…' : 'Guardar contraseña'}</button>
          <button type="button" className="pestana" onClick={salir}>Salir</button>
        </div>
      </form>
    </div>
  )
}
