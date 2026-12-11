import { createContext, useContext, useEffect, useState, type ReactNode } from 'react'
import type { Session } from '@supabase/supabase-js'
import { sb } from './supabase'

export type Pais = { id_pais: number; codigo: string; nombre: string }
export type Perfil = { user_id: string; nombre: string; es_admin: boolean; activo: boolean; debe_cambiar_clave: boolean }

type Estado = {
  session: Session | null
  perfil: Perfil | null
  paises: Pais[]
  // Países donde el usuario es administrador de país (es_admin_pais)
  adminPaises: number[]
  cargando: boolean
  salir: () => Promise<void>
  recargar: () => Promise<void>
}

const AuthCtx = createContext<Estado | null>(null)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null)
  const [perfil, setPerfil] = useState<Perfil | null>(null)
  const [paises, setPaises] = useState<Pais[]>([])
  const [adminPaises, setAdminPaises] = useState<number[]>([])
  const [cargando, setCargando] = useState(true)

  // Carga perfil y países permitidos. RLS ya filtra: solo llegan los países del usuario.
  async function cargarUsuario(s: Session | null) {
    if (!s) {
      setPerfil(null)
      setPaises([])
      setAdminPaises([])
      setCargando(false)
      return
    }
    const [{ data: p }, { data: pa }, { data: ap }] = await Promise.all([
      sb.from('perfil').select('user_id, nombre, es_admin, activo, debe_cambiar_clave').eq('user_id', s.user.id).maybeSingle(),
      sb.from('pais').select('id_pais, codigo, nombre').order('id_pais'),
      sb.from('acceso_pais').select('id_pais').eq('user_id', s.user.id).eq('es_admin_pais', true),
    ])
    setPerfil((p as Perfil) ?? null)
    setPaises((pa as Pais[]) ?? [])
    setAdminPaises(((ap as { id_pais: number }[]) ?? []).map((x) => x.id_pais))
    setCargando(false)
  }

  useEffect(() => {
    sb.auth.getSession().then(({ data }) => {
      setSession(data.session)
      cargarUsuario(data.session)
    })
    const { data: sub } = sb.auth.onAuthStateChange((_evento, s) => {
      setSession(s)
      cargarUsuario(s)
    })
    return () => sub.subscription.unsubscribe()
  }, [])

  const salir = async () => {
    await sb.auth.signOut()
  }

  // Vuelve a leer el perfil (por ejemplo, después de cambiar la contraseña)
  const recargar = async () => {
    await cargarUsuario(session)
  }

  return (
    <AuthCtx.Provider value={{ session, perfil, paises, adminPaises, cargando, salir, recargar }}>
      {children}
    </AuthCtx.Provider>
  )
}

export function useAuth() {
  const ctx = useContext(AuthCtx)
  if (!ctx) throw new Error('useAuth debe usarse dentro de AuthProvider')
  return ctx
}
