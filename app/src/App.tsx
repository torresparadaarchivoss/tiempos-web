import type { ReactNode } from 'react'
import { HashRouter, Navigate, Route, Routes } from 'react-router-dom'
import { AuthProvider, useAuth } from './lib/auth'
import { configuracionLista } from './lib/supabase'
import Layout from './components/Layout'
import Login from './pages/Login'
import Resumen from './pages/Resumen'
import Cuellos from './pages/Cuellos'
import Hallazgos from './pages/Hallazgos'
import Abiertas from './pages/Abiertas'
import Consulta from './pages/Consulta'
import Equipo from './pages/Equipo'
import Parametros from './pages/Parametros'
import ErrorBoundary from './components/ErrorBoundary'
import Comparativo from './pages/Comparativo'
import CambiarClave from './pages/CambiarClave'

// Parámetros: super admin o administrador de algún país; los demás son redirigidos al Resumen
function SoloAdmin({ children }: { children: ReactNode }) {
  const { perfil, adminPaises, cargando } = useAuth()
  if (cargando) return <p className="cargando">Cargando…</p>
  if (!perfil?.es_admin && adminPaises.length === 0) return <Navigate to="/resumen" replace />
  return children
}

function Protegido({ children }: { children: ReactNode }) {
  const { session, perfil, cargando } = useAuth()
  if (cargando) return <p className="cargando">Cargando…</p>
  if (!session) return <Navigate to="/login" replace />
  // Contraseña genérica: no puede usar el sitio hasta cambiarla
  if (perfil?.debe_cambiar_clave) return <CambiarClave />
  return children
}

export default function App() {
  if (!configuracionLista) {
    return (
      <div className="aviso">
        <h1>Falta configurar Supabase</h1>
        <p>
          Pegá la <strong>anon key</strong> en <code>app/.env.production</code> (VITE_SUPABASE_ANON_KEY) y vuelve a construir.
        </p>
      </div>
    )
  }
  return (
    <AuthProvider>
      <HashRouter>
        <Routes>
          <Route path="/login" element={<Login />} />
          <Route
            element={
              <Protegido>
                <ErrorBoundary>
                  <Layout />
                </ErrorBoundary>
              </Protegido>
            }
          >
            <Route path="/" element={<Navigate to="/resumen" replace />} />
            <Route path="/resumen" element={<Resumen />} />
            <Route path="/cuellos" element={<Cuellos />} />
            <Route path="/hallazgos" element={<Hallazgos />} />
            <Route path="/insights" element={<Navigate to="/hallazgos" replace />} />
            <Route path="/abiertas" element={<Abiertas />} />
            <Route path="/consulta" element={<Consulta />} />
            <Route path="/equipo" element={<Equipo />} />
            <Route path="/comparativo" element={<Comparativo />} />
            <Route path="/parametros" element={<SoloAdmin><Parametros /></SoloAdmin>} />
          </Route>
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </HashRouter>
    </AuthProvider>
  )
}
