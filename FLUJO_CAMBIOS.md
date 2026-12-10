# Flujo de cambios por país

Esta guía explica cómo cada país puede tener su **encargado de cambios** sin modificar el sitio original.

---

## 1. Regla principal

- **El sitio original** es el repositorio `torresparadaarchivoss/tiempos-web`, rama `master`. Cualquier push a `master` se despliega solo a GitHub Pages.
- **Ningún encargado de país escribe en `master` del original.** Solo lo hace el dueño del proyecto, y solo con un pull request revisado.
- **Cada país trabaja en su propia copia** (un *fork*). Sus cambios viven en su copia y su sitio se publica en su propia URL. El original no cambia.

---

## 2. Qué se separa y qué no

| Cambio | Dónde va | Quién lo decide |
|---|---|---|
| Reglas del país (SLA, roles DAC, asuetos, clasificación de usuarios) | Parámetros en la base. No es código | Admin de país (ya lo puede hacer) |
| Un cambio de código que solo le sirve a un país | Fork del país | Encargado del país |
| Un cambio que sirve a todos (corrección, mejora general) | Fork → pull request al original | Dueño del proyecto aprueba |
| Cambios de la base (tablas, funciones, migraciones) | Solo el dueño del proyecto | Dueño del proyecto |

Regla de oro: **si el cambio es solo de datos o de configuración, no es código.** Si necesita código, va en el fork del país.

---

## 3. Configuración inicial (la hace el dueño, una sola vez)

### 3.1 Proteger `master` del original

En GitHub: **Settings → Branches → Add branch protection rule**, para la rama `master`:

- [x] Require a pull request before merging
- [x] Require approvals: 1 (el dueño)
- [x] Require status checks to pass before merging: el job de build (`Verificar tipos y construir`)
- [x] Do not allow bypassing the above settings
- [x] Restrict who can push to matching branches: solo el dueño

Con esto, nadie puede hacer push directo a `master`, y el deploy solo corre con un PR aprobado.

### 3.2 Dar acceso de fork a cada encargado

Los encargados no necesitan permisos en el original. Basta con que tengan cuenta de GitHub. Ellos hacen el fork desde la página del repositorio.

---

## 4. Para cada país: crear su copia

### 4.1 El encargado hace el fork

1. Entra a `https://github.com/torresparadaarchivoss/tiempos-web`.
2. Botón **Fork** → nombre sugerido: `tiempos-web-<pais>` (por ejemplo `tiempos-web-nicaragua`).
3. En su copia, **Settings → Pages → Source: GitHub Actions**. El workflow `pages.yml` ya está en el repositorio y se publicará en su propia URL.

### 4.2 Configurar la conexión a Supabase de la copia

El archivo `app/.env.production` contiene la **clave anónima pública** de Supabase, que sirve para el frontend. Es pública por diseño, pero **nunca** pongas la clave `service_role` ni contraseñas en el repositorio.

Si la copia usa la misma base de datos, no hace falta cambiar nada. Si necesita otra base, el encargado cambia solo `VITE_SUPABASE_URL` y `VITE_SUPABASE_ANON_KEY`, nunca otro secreto.

---

## 5. Trabajo diario en el fork

### 5.1 Crear una rama por cambio

Nunca trabajar en `master` del fork. Nombre de la rama:

```
<pais>/<tema-corto>
```

Ejemplos: `nicaragua/etiquetas-dac`, `panama/cuellos-filtro`.

```
git clone https://github.com/<usuario>/tiempos-web-<pais>.git
cd tiempos-web-<pais>
git remote add upstream https://github.com/torresparadaarchivoss/tiempos-web.git
git checkout -b nicaragua/mi-cambio
```

### 5.2 Mantener el fork al día con el original

Antes de empezar un cambio nuevo:

```
git fetch upstream
git checkout master
git merge upstream/master
git push origin master
```

### 5.3 Probar antes de subir

```
cd app
npm ci
npm run build
```

Si el build falla, no subas el cambio.

### 5.4 Subir la rama

```
git add <archivos>
git commit -m "Descripción clara del cambio"
git push -u origin nicaragua/mi-cambio
```

---

## 6. Pull request al original (solo si el cambio sirve a todos)

1. En GitHub, entra al original → **Pull requests → New pull request**.
2. **base**: `torresparadaarchivoss/tiempos-web` `master`.
3. **compare**: el fork del país, rama `nicaragua/mi-cambio`.
4. Describe: qué cambia, por qué, a qué países afecta, cómo se probó.
5. El dueño revisa, pide cambios si hace falta, y aprueba.
6. Al unir el PR, el build corre y el sitio original se despliega.

Si el cambio solo le sirve al país, **no se abre PR**. Se queda en el fork y su sitio lo muestra.

---

## 7. Cambios en la base de datos

Las migraciones (`supabase/migrations/`) afectan a todos los países porque usan la misma base. Por eso:

- Un encargado de país **no aplica migraciones** en la base compartida.
- Si necesita un cambio de base, lo propone como PR con la migración numerada y su explicación. El dueño la aplica en el SQL Editor.
- Los cambios que solo cambian datos de un país (asuetos, reglas, usuarios) se hacen desde Parámetros, sin migración.

---

## 8. Lista de revisión antes de pedir un PR

- [ ] La rama tiene nombre `<pais>/<tema>`.
- [ ] `npm run build` pasa sin errores.
- [ ] No hay claves, contraseñas ni `service_role` en los archivos.
- [ ] El cambio no altera datos de otros países.
- [ ] Se probó en el sitio del fork con datos del país.
- [ ] La descripción del PR explica qué cambia y por qué.

---

## 9. Qué hace cada rol

| Rol | Puede | No puede |
|---|---|---|
| **Dueño del proyecto** | Aprobar y unir PR, aplicar migraciones, administrar la protección de `master` | — |
| **Encargado de país** | Crear su fork, subir ramas, abrir PR, cambiar parámetros de su país desde la app | Hacer push a `master` del original, aplicar migraciones, cambiar la protección |
| **Admin de país (app)** | Cambiar Parámetros de su país | Tocar el código ni la base |

---

## 10. Preguntas frecuentes

- **¿Un cambio en mi fork afecta el sitio original?** No. Cada fork tiene su propio sitio.
- **¿Puedo traer mejoras del original a mi fork?** Sí, con la sección 5.2.
- **¿Y si el original cambia algo que mi fork necesita?** Se resuelve con `git merge upstream/master` y revisando los conflictos.
- **¿Puedo borrar mi fork?** Sí. Solo se pierden los cambios que no estén en el original.
