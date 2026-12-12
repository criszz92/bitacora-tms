# Auditoría de Ciberseguridad — Fase 1 (Red Team / Solo Lectura)

- **Proyecto:** Bitácora TMS / HEIRLOG-TMS (`bitacora-tms`)
- **Fecha:** 2026-12-10
- **Rama / Commit:** `main` · `f18617c`
- **Modalidad:** 100% Solo Lectura (cero modificaciones al código fuente ni a reglas).
- **Cobertura efectiva verificada:**
  - `lib/`: **118 / 118 archivos (100%)** leídos línea por línea.
  - Reglas, configs críticas, Android, Web, OTA, Cloud Functions, Assets y secretos en Git/workspace: **100% de archivos críticos revisados**.
  - Cobertura global del censo (`00_censo_archivos.md`): detallada con conteo exacto por archivo en [00_censo_archivos.md](./00_censo_archivos.md).

---

## Resumen Ejecutivo y Semáforo General de Seguridad

> **SEMÁFORO GENERAL DE SEGURIDAD: ROJO — 3.0 / 10**
> **Veredicto honesto:** **NO APTO PARA VENDER A CLIENTES EXTERNOS (TERCEROS)** en su estado actual.
> **Motivo principal:** Aunque el producto tiene una arquitectura funcional rica y reglas multi-empresa parcialmente avanzadas, existen **fallas críticas de aislamiento multi-tenant, escalación de privilegios a SuperAdmin, secuestro del canal OTA, secretos de producción expuestos en el cliente y manipulación financiera directa por choferes** que permiten a un usuario externo o a una empresa competidora tomar control total de la plataforma o defraudar liquidaciones. La buena noticia es que **~80% de los hallazgos críticos y altos se pueden corregir hoy a `$0` (plan Spark)** endureciendo `firestore.rules`, `storage.rules`, `firebase.json`, `build.gradle.kts` y código Flutter, mientras que el 20% restante (proxies de API keys Groq/ModoGPS, invitaciones server-side y revocación de sesiones en Auth) **requiere Cloud Functions / Blaze** antes de comercializar masivamente a terceros.

| Severidad | Cantidad | Bloqueantes para venta SaaS | Corregibles a `$0` | Requieren Backend / Blaze |
|---|---:|---:|---:|---:|
| **`[CRÍTICO]`** | **12** | 12 | 9 | 3 *(o migración híbrida)* |
| **`[ALTO]`** | **9** | 7 | 6 | 3 |
| **`[MEDIO]`** | **7** | 0 | 6 | 1 |
| **`[BAJO]`** | **4** | 0 | 4 | 0 |
| **`[INFORMATIVO]`** | **2** | 0 | 2 | 0 |
| **TOTAL** | **34** | **19** | **27** | **7** |

---

## Hallazgos Detallados por Vector

---

### VECTOR 1 — Aislamiento Multi-Empresa (IDOR) y Escalación de Privilegios

#### `SEC-001` · `[CRÍTICO]` — Auto-escalación total a `SUPER_ADMIN` o `ADMIN` de cualquier empresa al crear perfil en `/usuarios/{userId}`
- **Ubicación exacta:** `firestore.rules:90-93`, `firestore.rules:48-67`, `lib/features/auth/domain/models/user_model.dart:45-50`, `lib/features/auth/presentation/screens/login_screen.dart:35-38`, `lib/features/auth/data/repositories/auth_repository.dart:21-48`
- **Qué se encontró (técnico breve):**
  1. En `firestore.rules:90-93`, `allow create` permite que cualquier usuario autenticado cree su documento `/usuarios/{request.auth.uid}` **sin restringir los valores** de `rol`, `isSuperAdmin` ni `idEmpresa`.
  2. En `firestore.rules:50-58`, un documento con `rol == 'SUPER_ADMIN'`, `isSuperAdmin == true`, o `rol == 'ADMIN'` + `idEmpresa == 'heirlog'` otorga permisos de `isSuperAdmin()` en toda la base de datos.
  3. En el cliente (`user_model.dart:45-50`), `isSuperAdmin` evalúa además si el correo contiene las subcadenas `'inostroza'` o `'heirlog'` sin exigir verificación de email (`emailVerified`).
- **Qué pasaría en la vida real:** Cualquier desconocido en internet puede crearse una cuenta gratuita en 30 segundos y convertirse en dueño absoluto ("SuperAdmin") de toda la plataforma o en administrador de la Empresa A. Podría leer secretos de API, borrar flotas, ver facturación y sueldos de todas las empresas clientes y secuestrar la actualización de los teléfonos.
- **Escenario de ataque paso a paso:**
  1. Un atacante anónimo registra una cuenta nueva en Firebase Auth (sin verificar correo).
  2. En lugar de usar el formulario normal, crea directamente su documento en `usuarios/{su_uid}` asignándose `rol: "SUPER_ADMIN"`, `isSuperAdmin: true` o `rol: "ADMIN"` con el `idEmpresa` de una empresa víctima (o `'heirlog'`).
  3. Firestore aprueba la escritura porque `request.auth.uid == userId`.
  4. A partir de ese instante, el atacante tiene control total sobre la empresa víctima o sobre toda la plataforma.
- **Solución recomendada:** `$0 — Reglas/Código` (parcial inmediato) + `Requiere Backend/Blaze` (definitivo).
  - Hoy a `$0`: En `firestore.rules:90-93`, prohibir en `allow create` que `rol == 'SUPER_ADMIN'`, prohibir `isSuperAdmin == true`, prohibir `idEmpresa == 'heirlog'`, y exigir que un `ADMIN` solo pueda crearse si el documento `empresas/{idEmpresa}` no existía previamente o que un `CHOFER` solo pueda crearse referenciando una invitación válida. Eliminar las subcadenas de email de `user_model.dart:45-50` y `firestore.rules:52-58`.
  - Definitivo (Blaze): Gestionar `SUPER_ADMIN` únicamente mediante Firebase Auth Custom Claims emitidos desde backend y mover el alta de empresas/usuarios a una Cloud Function.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-002` · `[CRÍTICO]` — Auto-escalación a `SUPER_ADMIN` y manipulación salarial editando el propio perfil en `/usuarios/{userId}`
- **Ubicación exacta:** `firestore.rules:78-82`, `firestore.rules:94-97`
- **Qué se encontró (técnico breve):** `isNotAlteringProtectedFields()` solo impide modificar `['rol', 'idEmpresa']`. Permite que un conductor edite libremente en su propio documento `usuarios/{uid}` los campos `isSuperAdmin`, `tipoComision`, `porcentajeComisionPersonalizado`, `sueldoBase`, `viaticoBase`, `configuracionPagos` y `estadoLaboral`.
- **Qué pasaría en la vida real:** Un chofer malicioso puede: (1) activarse `isSuperAdmin: true` y apoderarse de la plataforma completa, (2) subirse su propia comisión de 10% a 95% o su sueldo base antes de fin de mes para cobrar liquidaciones infladas, o (3) volver a marcarse como `'activo'` si el administrador lo marcó ausente o desvinculado.
- **Escenario de ataque paso a paso:**
  1. Un chofer autenticado actualiza su propio documento `usuarios/{su_uid}` sin tocar `rol` ni `idEmpresa`.
  2. Modifica `isSuperAdmin: true` o `tipoComision: 'porcentaje_personalizado'` y `porcentajeComisionPersonalizado: 80`.
  3. `firestore.rules:95` autoriza la operación porque `isNotAlteringProtectedFields()` devuelve `true`.
- **Solución recomendada:** `$0 — Reglas/Código`. Cambiar `allow update` del propio usuario de una lista negra incompleta a una **lista blanca estricta** (`affectedKeys().hasOnly(['fcmToken', 'fcmTokenWeb', 'platform', 'lastActiveAt', 'telefono', 'fotoUrl'])`). Todo dato laboral/salarial/rol debe ser editable únicamente por `isCompanyAdmin()`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-003` · `[CRÍTICO]` — Inyección de datos entre empresas en `update` (falta validar `request.resource.data.idEmpresa`) e `invitaciones` sin filtro de empresa al crear
- **Ubicación exacta:** `firestore.rules:25-31`, `firestore.rules:96`, `firestore.rules:103`, `firestore.rules:120`, `firestore.rules:148`, `firestore.rules:158`, `firestore.rules:184`, `firestore.rules:188`, `firestore.rules:210`, `firestore.rules:220`, `firestore.rules:224`, `firestore.rules:231`, `firestore.rules:237`, `firestore.rules:249`, `firestore.rules:261`
- **Qué se encontró (técnico breve):**
  1. `invitaciones` (`:120`) tiene `allow create: if isAuthenticated() && isCompanyAdmin();` **sin llamar a `isCreatingForSameEmpresa()`**, permitiendo que un Admin de Empresa B cree invitaciones apuntando al `idEmpresa` de Empresa A.
  2. Casi todas las reglas `allow update` validan únicamente `isSameEmpresa()` (que revisa el documento *antes* del cambio), pero **NO validan `isCreatingForSameEmpresa()`** (el documento *después* del cambio). Un Admin de Empresa B (o un chofer en colecciones donde puede actualizar) puede crear un documento en Empresa B y luego hacer `update` cambiándole `idEmpresa` al de Empresa A.
  3. `empresas/{empresaId}` (`:103`) permite `allow create: if isAuthenticated();` sin comprobar que no sobrescriba ni que el creador pertenezca a ella.
- **Qué pasaría en la vida real:** Un competidor (Empresa B) puede generar códigos de invitación para meter usuarios propios dentro de Empresa A, o inyectar viajes, gastos, liquidaciones o cierres mensuales falsos dentro de la contabilidad F29 de Empresa A para sabotear su operación y sus impuestos.
- **Escenario de ataque paso a paso:**
  1. Admin de Empresa B crea una invitación en `/invitaciones` escribiendo `idEmpresa: "<idEmpresa_A>"` y luego la canjea con una cuenta secundaria para entrar legalmente a Empresa A.
  2. Alternativamente, crea un gasto o cierre mensual en su propia empresa y ejecuta un `update` cambiando `idEmpresa` al de Empresa A.
- **Solución recomendada:** `$0 — Reglas/Código`. Exigir `isCreatingForSameEmpresa()` en `invitaciones.create` y en **todos** los `allow update` de todas las colecciones multi-tenant (asegurando que `request.resource.data.idEmpresa == resource.data.idEmpresa`).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-004` · `[CRÍTICO]` — Chofer desvinculado / inactivo conserva acceso total a la empresa
- **Ubicación exacta:** `firestore.rules:8-45`, `storage.rules:4-7`, `lib/core/router/app_router.dart:25-79`, `lib/features/auth/presentation/providers/auth_provider.dart:47-50`
- **Qué se encontró (técnico breve):** Ni las Firestore Rules, ni Storage Rules, ni `GoRouter`, ni `signInWithEmail` verifican `estadoLaboral` ni un campo booleano `activo`. Al no existir Cloud Functions con Admin SDK para deshabilitar la cuenta en Firebase Auth, el token JWT del chofer despedido sigue siendo válido indefinidamente.
- **Qué pasaría en la vida real:** Si despides a un conductor conflictivo hoy, desde su teléfono personal puede seguir entrando semanas después para espiar viajes y tarifas, borrar vehículos, subir gastos falsos o sabotear el chat radial de flota.
- **Escenario de ataque paso a paso:**
  1. El administrador marca al conductor con `estadoLaboral: 'desvinculado'` (o elimina su asignación) en Web.
  2. El ex-conductor abre la app o envía peticiones con su sesión de Firebase Auth aún válida.
  3. Como las reglas solo validan `isAuthenticated()` y `idEmpresa`, el sistema le permite leer y escribir sin restricción.
- **Solución recomendada:** `$0 — Reglas/Código` (inmediato) + `Requiere Backend/Blaze` (revocación total de sesiones).
  - Hoy a `$0`: Agregar helper `isActiveUser()` en `firestore.rules` validando `userData.get('activo', true) == true && userData.get('estadoLaboral', 'activo') != 'desvinculado'`, verificarlo en `app_router.dart` y bloquear el acceso en `storage.rules`.
  - Definitivo (Blaze): Al desvincular un usuario, llamar a una Cloud Function que deshabilite el UID (`auth().updateUser(uid, { disabled: true })`) y revoque sus refresh tokens (`revokeRefreshTokens(uid)`).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-005` · `[CRÍTICO]` — Choferes pueden borrar y adulterar toda la flota (`vehiculos`), incidencias, solicitudes IA y avisos oficiales
- **Ubicación exacta:** `firestore.rules:108-114`, `firestore.rules:187-190`, `firestore.rules:223-226`, `firestore.rules:258-262`, `lib/features/trips/data/repositories/trip_repository.dart:972-979`
- **Qué se encontró (técnico breve):**
  - `vehiculos/{docId}` (`:188-189`): cualquier usuario autenticado de la empresa (incluyendo choferes) tiene `read, create, update, delete` completos.
  - `incidencias/{docId}` (`:224`) y `service_requests/{docId}` (`:261`): cualquier chofer puede borrar o editar cualquier incidencia o solicitud de servicio de la empresa.
  - `empresas/{empresaId}/mensajes/{mensajeId}` (`:112`): `allow update: if isAuthenticated() && getUserEmpresa() == empresaId;` permite que un chofer reescriba el texto o remitente de avisos oficiales emitidos por gerencia (no limita el update a `readBy`).
- **Qué pasaría en la vida real:** Un conductor molesto puede eliminar todos los camiones y ramplas de la empresa en 1 segundo, borrar reportes de choques/fallas mecánicas para ocultar responsabilidad, o alterar avisos oficiales enviados por el jefe de tráfico.
- **Escenario de ataque paso a paso:**
  1. Un chofer autenticado envía peticiones de borrado sobre documentos de `/vehiculos` e `/incidencias` de su propia empresa, o sobrescribe el campo `text` en un documento de `empresas/{id}/mensajes`.
  2. Firestore aprueba todas las operaciones al no exigir `isCompanyAdmin()` ni restringir campos modificables.
- **Solución recomendada:** `$0 — Reglas/Código`.
  - `vehiculos`: `create` y `delete` exclusivamente `isCompanyAdmin()`; en `update`, permitir al chofer únicamente actualizar `currentOdometer` / `horometroActualAuxiliar` (o mejor aún, restringir campos exactos con `affectedKeys().hasOnly([...])`).
  - `incidencias` y `service_requests`: `delete` solo `isCompanyAdmin()`, `update` para chofer solo en sus propios registros o en campos de confirmación acotados.
  - `mensajes`: en `update`, si no es `isCompanyAdmin()`, exigir `affectedKeys().hasOnly(['readBy'])`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-006` · `[CRÍTICO]` — Secuestro y sobrescritura cross-tenant en `rutas_oficiales` + spam anónimo global en `incidencias_ruta`
- **Ubicación exacta:** `firestore.rules:315-336`, `lib/features/driver/domain/services/cabin_routing_service.dart:93-97, 115-122, 689-701, 761-782, 810-823`
- **Qué se encontró (técnico breve):**
  1. La clave de documento de `rutas_oficiales` (`buildRouteKey`) es `ORIGIN__DEST` sin prefijo de `idEmpresa`. Cualquier documento sin `idEmpresa` es legible globalmente y cualquier usuario autenticado puede apropiárselo mediante `update` (`firestore.rules:332`). Además, cualquier chofer (sin ser admin) puede crear o sobrescribir rutas oficiales de su empresa.
  2. `incidencias_ruta` (`firestore.rules:316`) permite `read, create: if isAuthenticated();` sin `idEmpresa`, sin autoría y sin rate-limit; `reportIncident` (`cabin_routing_service.dart:816-822`) ni siquiera guarda `idEmpresa` ni `idChofer`.
- **Qué pasaría en la vida real:** Un atacante o empresa competidora puede envenenar rutas oficiales compartidas (desviando camiones por rutas peligrosas o falsas) e inundar el mapa de cabina de todas las empresas clientes con alertas falsas de accidentes o cortes sin dejar rastro de quién las creó.
- **Escenario de ataque paso a paso:**
  1. Un usuario autenticado en Empresa B escribe en `rutas_oficiales/{ORIGIN__DEST}` apropiándose de un documento legacy o modificando coordenadas.
  2. En paralelo, inserta miles de alertas falsas en `incidencias_ruta` visibles en los navegadores de Empresa A.
- **Solución recomendada:** `$0 — Reglas/Código`. Prefijar los IDs de `rutas_oficiales` con `${idEmpresa}_`, exigir `idEmpresa` obligatorio en `firestore.rules:321-336` y restringir escritura de rutas oficiales a `isCompanyAdmin()`. En `incidencias_ruta`, exigir `idEmpresa`, `idChofer == request.auth.uid` y validación de tipos/coordenadas.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### VECTOR 2 — Integridad de Datos y Manipulación desde Cliente (Client-Side Tampering)

#### `SEC-007` · `[CRÍTICO]` — Fraude directo de comisiones, tarifas y kilometraje en `viajes` (Client-Side Tampering)
- **Ubicación exacta:** `firestore.rules:154-161`, `lib/core/utils/chilean_financial_calculator.dart:resolveTripCommission`, `lib/features/trips/data/repositories/trip_repository.dart:340-359, 498-577`, `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:96-121, 332-345`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:1020-1050`
- **Qué se encontró (técnico breve):**
  1. En `firestore.rules:160`, la lista de campos bloqueados para choferes al editar un viaje es `['value', 'extraCostos', 'sobreEstadia', 'idEmpresa', 'billingType', 'comision']`, pero **OMITE los campos nuevos reales usados en remuneraciones**: `tarifaFlete`, `comisionMontoCalculado`, `comisionPorcentajeAplicado`, `comisionTipoAplicado`, `origenRegistro`, `totalKm`, `kmTramo1`, `kmTramo2`, `status` (puede reabrir o modificar viajes ya `'Finalizado'`/`'Liquidada'`/`'Pagada'`).
  2. Como `ChileanFinancialCalculator.resolveTripCommission` prioriza el snapshot `trip.comisionMontoCalculado` por sobre cualquier cálculo, un chofer puede estampar su propia comisión arbitraria en cualquier viaje activo o pasado.
  3. En `viajes.create` (`firestore.rules:154-156`), un chofer puede crear viajes con `value: 99999999`, `comisionMontoCalculado: 50000000`, `idChofer` de otro compañero o `status: 'Finalizado'` sin jornada activa.
  4. En la UI, `updateTripDetails` (`monthly_summary_screen.dart:1020-1050`) permite editar `totalKm` post-cierre incluso en viajes ya liquidados/facturados, alterando retroactivamente el cálculo de viáticos largos.
- **Qué pasaría en la vida real:** Un conductor puede inflarse la comisión de un viaje de `$18.000` a `$500.000`, crearse viajes falsos ya finalizados o inflar los kilómetros para gatillar viáticos largos que no le corresponden, provocando pérdidas económicas directas y descuadres contables/tributarios F29.
- **Escenario de ataque paso a paso:**
  1. El conductor recibe un viaje asignado desde Web o crea un retro-viaje.
  2. Envía una actualización a `viajes/{tripId}` seteando `comisionMontoCalculado: 450000` y `tarifaFlete: 4500000` (o sube `totalKm` para activar viático largo).
  3. `firestore.rules:160` aprueba la actualización porque ninguno de esos campos está en la lista bloqueada.
  4. Al cerrar el mes, `RemuneracionesView` lee el snapshot `comisionMontoCalculado` y liquida el monto fraudulento.
- **Solución recomendada:** `$0 — Reglas/Código` (bloqueo fuerte inmediato) + `Requiere Backend/Blaze` (validación fiscal/tarifario en servidor).
  - Hoy a `$0`: En `firestore.rules:154-161`:
    - En `create` para choferes: exigir `request.resource.data.idChofer == request.auth.uid`, prohibir que envíen `comisionMontoCalculado`, `comisionPorcentajeAplicado`, `comisionTipoAplicado`, `origenRegistro == 'web_despacho'`, exigir `value >= 0 && value <= 20000000`.
    - En `update` para choferes: bloquear modificación cuando `resource.data.status in ['Finalizado', 'Cancelado', 'Liquidada', 'Facturada', 'Pagada']`, y agregar `tarifaFlete`, `comisionMontoCalculado`, `comisionPorcentajeAplicado`, `comisionTipoAplicado`, `origenRegistro`, `estadoLiquidacion`, `idChofer`, `idEmpresa` a la lista bloqueada.
  - Definitivo (Blaze): Calcular y estampar comisiones, tarifas y cierre de viajes exclusivamente en Cloud Functions.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-008` · `[ALTO]` — Manipulación de gastos y peajes: montos negativos/adulterados y sin validación de jornada activa en servidor
- **Ubicación exacta:** `firestore.rules:179-185`, `lib/features/trips/presentation/screens/expense_form_screen.dart:645-653, 684-692`, `lib/features/driver/presentation/widgets/end_trip_dialog.dart:418-455, 643-666`, `lib/features/trips/data/repositories/trip_repository.dart:340-359`
- **Qué se encontró (técnico breve):**
  1. `firestore.rules:181-184` permite `create` de `gastos` verificando solo `amount is number` (acepta montos negativos, cero o miles de millones, no exige `idChofer == request.auth.uid`, no verifica que exista jornada activa) y permite `update, delete` por el chofer en cualquier momento (incluso en meses ya cerrados ante el SII!).
  2. En la UI (`expense_form_screen.dart:645-653`), el validador solo revisa `tryParseDouble != null` (acepta negativos y cero); el bloqueo "Fail-Closed" de jornada cerrada solo vive en la UI del teléfono.
- **Qué pasaría en la vida real:** Un chofer puede registrar combustible o peajes falsos por montos inflados, borrar gastos después de que contabilidad los revisó, o insertar gastos con fecha de un mes tributario ya cerrado, distorsionando el IVA crédito fiscal F29 y el impuesto específico al diésel (IEPD).
- **Escenario de ataque paso a paso:**
  1. Un chofer con jornada cerrada omite la UI y crea un documento en `/gastos` con `amount: 950000` (o negativo para anular controles) y fecha de un mes pasado.
  2. Días después, borra o edita el gasto porque `firestore.rules:184` le otorga `update, delete` ilimitado mientras sea `isOwner()`.
- **Solución recomendada:** `$0 — Reglas/Código` (parcial) + `Requiere Backend/Blaze` (validación de jornada activa/cierre mensual).
  - Hoy a `$0`: En `firestore.rules:179-185`, exigir en `create` que `idChofer == request.auth.uid`, `amount > 0 && amount <= 10000000`, `litros == null || (litros > 0 && litros <= 2000)`, y prohibir `update`/`delete` de gastos a choferes (solo `isCompanyAdmin()`). Además corregir los validadores de `expense_form_screen.dart` para exigir `> 0`.
  - Definitivo (Blaze): Verificar jornada activa y bloqueo de períodos cerrados (`cierres_mensuales`) en Cloud Functions.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### VECTOR 3 — Secretos, Credenciales y Exposición Pública

#### `SEC-009` · `[CRÍTICO]` — Token de producción ModoGPS/Wialon hardcodeado en código fuente cliente y expuesto cross-tenant
- **Ubicación exacta:** `lib/features/admin/domain/services/modogps_service.dart:311, 393`, `scratch/check_wialon_geofences.py:3`
- **Qué se encontró (técnico breve):** Un token real de sesión Wialon/ModoGPS (`static const String _fallbackToken = '3aa34629...'`) está escrito en texto plano dentro de `modogps_service.dart:311`, quedando compilado dentro del JavaScript público de `bitacora-tms.web.app` y dentro de cada APK distribuido. Además, cualquier empresa cliente nueva sin token propio hereda automáticamente este token como fallback (`:393`).
- **Qué pasaría en la vida real:** Cualquier persona en internet (sin siquiera iniciar sesión) puede extraer el token del bundle Web, conectarse directo a la API de ModoGPS/Wialon y ver en tiempo real la ubicación GPS exacta, rutas históricas, horarios y patentes de todos los camiones de tu flota (riesgo físico de robo de carga en ruta). Además, si vendes la app a Empresa B, verá tus camiones hasta que configure su propio token.
- **Escenario de ataque paso a paso:**
  1. Un atacante abre el archivo `main.dart.js` público de `https://bitacora-tms.web.app` o descomprime el APK público en GitHub Releases.
  2. Extrae el string de 72 caracteres de `_fallbackToken` y realiza login en la API de Wialon/ModoGPS.
  3. Obtiene telemetría en vivo de toda la flota asociada a esa cuenta.
- **Solución recomendada:** `$0 — Reglas/Código` (rotación inmediata del token + eliminar `_fallbackToken` del código y de `scratch/`) + `Requiere Backend/Blaze` (mover las consultas Wialon a una Cloud Function proxy para que el token de cada empresa nunca toque el navegador ni el teléfono).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-010` · `[CRÍTICO]` — API Key privada de Groq (IA) descargada por el navegador/app desde Firestore `secrets/ai_config`
- **Ubicación exacta:** `lib/features/admin/domain/services/ai_analytic_service.dart:18-24, 39, 54-59`, `firestore.rules:253-256`
- **Qué se encontró (técnico breve):** El cliente Flutter lee `secrets/ai_config` y envía la clave privada de Groq en la cabecera `Authorization: Bearer $apiKey` directamente desde el navegador hacia `https://api.groq.com/openai/v1/chat/completions`.
- **Qué pasaría en la vida real:** Cualquier usuario que logre acceso a `secrets/ai_config` (o inspeccione la pestaña *Network* del navegador mientras usa Analítica IA) obtiene tu API key de Groq y puede usar tu cuenta de IA ilimitadamente para sus propios proyectos, disparando tu factura o bloqueando el servicio por cuota.
- **Escenario de ataque paso a paso:**
  1. Un administrador (o atacante escalado vía `SEC-001`) abre el módulo Analítica IA con las herramientas de desarrollador del navegador abiertas.
  2. Copia el `Bearer gsk_...` de la petición HTTP saliente hacia `api.groq.com` y la reutiliza externamente.
- **Solución recomendada:** `Requiere Backend/Blaze`. Ya existe un borrador de Cloud Function `exports.analyzeProfitability` en `functions/index.js:10-53` usando `process.env.GROQ_API_KEY`; debe completarse (agregando validación de rol `ADMIN`, límite de tamaño y rate-limit) y eliminar por completo la lectura de `secrets/ai_config` desde el cliente.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-011` · `[CRÍTICO]` — Token OAuth real de GitHub (`gho_...`) hardcodeado en 19 scripts locales de `scratch/` + datos reales de facturación rastreados en Git (`ziyu_converted.csv`)
- **Ubicación exacta:** `scratch/publish_github_ota.js:4`, `scratch/publish_v1_0_2.js:4` hasta `scratch/publish_v1_1_11.js:4` (19 archivos); `ziyu_converted.csv:1-13` (rastreado en `git ls-files`); `backups/firestore_2026-11-25/*.json` (15 archivos con dump completo de producción en el workspace); `.gitignore:50-66`
- **Qué se encontró (técnico breve):**
  1. 19 archivos en `scratch/` contienen el mismo token real de GitHub (`gho_...`) en texto plano. Aunque `scratch/` está en `.gitignore` y el escaneo de `git log -S "gho_"` confirmó que **no entró al historial de Git**, si se comparte o respalda la carpeta del proyecto el token queda comprometido.
  2. `ziyu_converted.csv` **SÍ está rastreado en Git** (`git ls-files`) y contiene nombres reales de clientes (`CAMANCHACA S.A.`, `PESQUERA FIORDO AUSTRAL S.A.`, `ECOMAS S A`, `MSC`), nombres completos de transportista y conductor, patente, contenedores y tarifas reales (`$1.308.840`).
  3. `functions/node_modules/` también está rastreado en Git (cientos de archivos innecesarios) y `.gitignore` omite reglas para `*.jks`, `*.keystore`, `key.properties`, `backups/` y `functions/node_modules/`.
- **Qué pasaría en la vida real:** Si alguien accede al repositorio Git (o se hace público por error), quedan expuestas facturas y clientes reales de tu operación. Si el token de GitHub en `scratch/` aún está vigente y se filtra, un atacante puede publicar un APK troyanizado en tu repositorio oficial de GitHub Releases.
- **Escenario de ataque paso a paso:**
  1. Un malware local o respaldo sin cifrar copia la carpeta `D:\bitacora`.
  2. El atacante extrae el token `gho_...` de `scratch/publish_v1_1_11.js:4` y el backup completo de producción de `backups/firestore_2026-11-25/`.
- **Solución recomendada:** `$0 — Reglas/Código`. Revocar de inmediato el token GitHub `gho_...` y el token Wialon en sus respectivos paneles; eliminar `scratch/publish_*.js` y `scratch/check_wialon_geofences.py`; sacar `ziyu_converted.csv` y `functions/node_modules/` de Git (`git rm --cached`); mover `backups/` fuera del repositorio (a almacenamiento cifrado); agregar `*.jks`, `*.keystore`, `key.properties`, `backups/`, `functions/node_modules/` a `.gitignore`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-012` · `[ALTO]` — Base comercial de 3.646 clientes y coordenadas de plantas expuesta públicamente sin login en `assets/` (Flutter Web y APK)
- **Ubicación exacta:** `pubspec.yaml:111-115`, `assets/clientes_limpio_mayusculas.txt:1-3646`, `assets/data/clientes_geocercas.csv:1-112`, `assets/distancias_clientes.json:1`, `lib/main.dart:34, 39`
- **Qué se encontró (técnico breve):** Todo archivo declarado bajo `flutter.assets` se publica como archivo estático accesible públicamente en `https://bitacora-tms.web.app/assets/assets/...` sin requerir inicio de sesión. Actualmente incluye un listado de 3.646 nombres y direcciones de clientes/plantas (`assets/clientes_limpio_mayusculas.txt`), 111 coordenadas exactas de plantas industriales y puertos (`clientes_geocercas.csv`) y 1.376 distancias comerciales (`distancias_clientes.json`). *(Nota aclaratoria sobre Firebase API keys en `lib/firebase_options.dart:50,60,68` y `android/app/google-services.json:18`: esas claves de configuración cliente son públicas por diseño de Firebase, pero DEBEN tener restricciones de dominio/SHA-1 en Google Cloud Console y Firebase App Check).*
- **Qué pasaría en la vida real:** Cualquier competidor en internet puede descargar en 1 segundo tu cartera de clientes, direcciones de plantas y coordenadas operativas desde la URL pública de Firebase Hosting sin tener cuenta.
- **Escenario de ataque paso a paso:**
  1. Un competidor consulta directamente las URLs de assets estáticos de `bitacora-tms.web.app` o descomprime el APK.
  2. Descarga los 3 archivos de clientes y geocercas completos.
- **Solución recomendada:** `$0 — Reglas/Código`. Retirar las listas comerciales privadas de `assets/` (dejando solo puertos públicos genéricos si se desea) y cargar clientes/geocercas exclusivamente desde Firestore filtrados por `idEmpresa` tras autenticarse. Aplicar restricciones de HTTP Referrer / Android SHA-1 en Google Cloud Console a las Firebase API keys.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada` *(sí bloqueante si contiene datos bajo NDA de clientes)*

---

### VECTOR 4 — Seguridad del Canal OTA (Supply-Chain)

#### `SEC-013` · `[CRÍTICO]` — Secuestro del canal OTA desde 3 frentes: `firestore.rules` abierto a cualquier Admin de empresa, Cloud Function `publishAppUpdate` sin autenticación y cliente sin validación HTTPS/dominio/SHA-256
- **Ubicación exacta:** `firestore.rules:309-312`, `functions/index.js:353-378`, `lib/core/services/app_update_service.dart:52-65, 107-142`, `lib/core/widgets/app_update_dialog.dart:15-17, 40, 84`, `lib/features/admin/presentation/widgets/config_admin_view.dart:633-675`, `scripts/publicar_ota.js:150-160, 200`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:924-927, 1031-1034`
- **Qué se encontró (técnico breve):**
  1. **`firestore.rules:311`:** `allow write: if isAuthenticated() && (isCompanyAdmin() || isSuperAdmin());` permite que el administrador de **cualquier empresa cliente (Empresa B)** sobrescriba `/app_version/android_driver` para **todos los teléfonos de todas las empresas**.
  2. **`functions/index.js:353-378`:** El endpoint `exports.publishAppUpdate` es un `https.onRequest` **100% público sin autenticación ni API secret** que acepta `req.query.url` y `req.query.mandatory` para sobrescribir `/app_version/android_driver`. Si algún día se despliega `functions/` en Blaze sin borrar/proteger esta función, cualquiera en internet secuestra la flota en 1 petición HTTP.
  3. **`app_update_service.dart:58, 109-113`:** El cliente móvil NO valida que `apkUrl` sea `https://`, NO valida dominio permitido (`github.com/criszz92/bitacora-tms/...` o bucket oficial) y **NO pasa `sha256checksum`** a `OtaUpdate().execute(...)` (y `scripts/publicar_ota.js` tampoco genera ni guarda el hash `sha256`).
  4. **`config_admin_view.dart:633-675`:** Cualquier admin de tenant ve el botón para forzar una versión global obsoleta (`v1.1.3`) en toda la plataforma.
- **Qué pasaría en la vida real:** Un competidor que compre una suscripción (Empresa B) o un atacante externo puede enviar una actualización "obligatoria" falsa a todos los celulares de los conductores de todas las empresas, bloqueándoles la operación o instalándoles una app maliciosa para robar credenciales, SMS bancarios o ubicación GPS.
- **Escenario de ataque paso a paso:**
  1. Admin de Empresa B escribe en `/app_version/android_driver` con `buildNumber: 9999`, `mandatory: true` y `apkUrl` apuntando a un servidor propio.
  2. Todos los conductores de Empresa A al abrir la app quedan bloqueados por el modal no cerrable (`barrierDismissible: false`) y se les descarga e intenta instalar el APK atacante sin verificar dominio ni hash SHA-256.
- **Solución recomendada:** `$0 — Reglas/Código`.
  - Cambiar `firestore.rules:311` a `allow write: if isAuthenticated() && isSuperAdmin();` (o `allow write: if false;` escribiendo solo desde el script/CI con privilegios de proyecto).
  - Eliminar o proteger con autenticación estricta `exports.publishAppUpdate` en `functions/index.js:353-378`.
  - En `app_update_service.dart`: exigir `uri.scheme == 'https'`, lista blanca de host (`github.com` + path oficial o bucket propio) y `sha256checksum` obligatorio; actualizar `scripts/publicar_ota.js` para calcular y publicar `sha256` en cada release.
  - Ocultar el botón OTA de `config_admin_view.dart` salvo para `isSuperAdmin` y eliminar la URL hardcoded de `v1.1.0` en `driver_dashboard_screen.dart:924, 1031`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-014` · `[CRÍTICO]` — APK `release` firmado con clave pública de `debug` y sin ofuscación Dart
- **Ubicación exacta:** `android/app/build.gradle.kts:38-50`, `scripts/publicar_ota.js:200`
- **Qué se encontró (técnico breve):**
  - `android/app/build.gradle.kts:49`: `signingConfig = signingConfigs.getByName("debug")`. Todos los APK de producción se firman con el keystore de depuración local, no con un keystore de release protegido por contraseña fuera del repositorio.
  - `scripts/publicar_ota.js:200` ejecuta `flutter build apk --release` sin `--obfuscate --split-debug-info=...` (facilitando ingeniería inversa de símbolos Dart) y `isShrinkResources = false` (`:41`).
- **Qué pasaría en la vida real:** No podrás subir la app a Google Play Store, cualquier entorno que use la firma de debug puede generar actualizaciones o suplantaciones sin control de custodia de llaves, y si pierdes o cambias tu PC de desarrollo no podrás volver a actualizar por OTA los teléfonos ya instalados (Android rechazará el APK por cambio de firma y obligará a desinstalar manualmente en cada camión).
- **Escenario de ataque paso a paso:**
  1. Un atacante descomprime el APK público en GitHub Releases y lee fácilmente nombres de clases, métodos y reglas de negocio al no existir ofuscación Dart.
  2. Ante una pérdida de la máquina de compilación o compromiso de la clave debug, la cadena de confianza de actualización queda rota.
- **Solución recomendada:** `$0 — Reglas/Código`. Generar un keystore dedicado (`release.jks`) almacenado fuera del repo con respaldo cifrado, configurarlo mediante `android/key.properties` (ignorado en `.gitignore`), activar `signingConfig` de release en `build.gradle.kts` y agregar `--obfuscate --split-debug-info=build/debug-info` al comando de compilación. *(Nota: el cambio de firma requerirá una reinstalación única en los teléfonos existentes).*
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### VECTOR 5 — Autenticación, Invitaciones, Onboarding y Cierre de Sesión

#### `SEC-015` · `[CRÍTICO]` — Fuga de datos confidenciales entre empresas/usuarios al cerrar sesión (`signOut` incompleto en Web y APK)
- **Ubicación exacta:** `lib/features/auth/presentation/providers/auth_provider.dart:56-59`, `lib/features/admin/presentation/screens/admin_dashboard_screen.dart:487-490`, `lib/features/admin/presentation/views/dispatch_central_view.dart:591-598`, `lib/features/admin/presentation/providers/admin_provider.dart` (25/26 providers sin `autoDispose`), `lib/features/admin/presentation/providers/cotizador_provider.dart:10, 174, 179`, `lib/features/admin/domain/services/modogps_service.dart:10, 314, 435-437`, `lib/features/trips/presentation/providers/trip_draft_provider.dart:60-79`, `lib/core/services/location_service.dart:385-441`, `lib/features/chat/domain/services/audio_voice_service.dart:45, 120`
- **Qué se encontró (técnico breve):**
  - `signOut()` solo ejecuta `LocationService.stopKeepAlive()` y `_auth.signOut()`.
  - **En Web (PC compartido):** No invalida ninguno de los providers persistentes (`dispatchDraftProvider`, `cotizadorFormProvider`, `ziyuConciliationProvider`, `operationalChatProvider`, `aiAnalysisResultProvider`, `modoGpsServiceProvider` con `_cachedEid`/`_cachedFleet` sin particionar por empresa). Peor aún, `dispatch_central_view.dart:591-598` toma `inMemory = ref.read(dispatchDraftProvider)` y si `hasUserData == true` **se salta `ensureHydrated`**, cargando directamente el borrador de Empresa A en la pantalla de Empresa B.
  - **En APK (teléfono de cabina compartido):** No llama `LocationService.stopTracking()`, dejando `current_trip_id`, `current_empresa_id`, `last_lat`, `last_lng` en `SharedPreferences`; no borra `trip_draft` (sin prefijo de `uid`); no desuscribe el tópico FCM de la empresa anterior ni borra `fcmToken`; no limpia la caché offline de Firestore ni borra los audios temporales `PTT_*.m4a`.
- **Qué pasaría en la vida real:** Si dos empresas o dos operadores usan el mismo PC (o dos conductores se turnan el mismo teléfono en el camión), el segundo usuario ve cotizaciones, borradores de despacho, conciliaciones Ziyu, alertas push e incluso el feed GPS en vivo del usuario anterior, y sus puntos GPS pueden terminar grabándose en el viaje de otro conductor.
- **Escenario de ataque paso a paso:**
  1. Admin A revisa conciliación Ziyu, cotizador, Torre de Control y deja un borrador en Despacho Central; luego cierra sesión.
  2. Admin B inicia sesión en el mismo navegador: hereda en memoria el borrador de Despacho, resultados Ziyu, chat IA y la sesión cacheada de Wialon de Empresa A.
- **Solución recomendada:** `$0 — Reglas/Código`.
  - Crear un método único de limpieza al cerrar sesión que: (1) invoque `dispatchDraftProvider.notifier.clearDraft()` (en memoria) y `tripDraftProvider.notifier.clearDraft()`, (2) invalide todos los providers de sesión/tenant (o reinicie el `ProviderScope` cambiando su `Key` al cambiar de `uid`), (3) reinicie cachés de `ModoGpsService`, (4) llame `LocationService.stopTracking()` limpiando TODAS las claves de sesión en `SharedPreferences`, (5) desuscriba tópicos FCM y borre archivos temporales `.m4a`, y (6) en `dispatch_central_view.dart:591-598` delegue siempre a `ensureHydrated(idEmpresa, uid)` para verificar `keyChanged`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-016` · `[ALTO]` — Códigos de invitación débiles (`BIT-XXXX`, 20.7 bits), sin expiración, enumerables y con race condition (TOCTOU)
- **Ubicación exacta:** `lib/features/auth/data/repositories/auth_repository.dart:56-101, 109-126, 164-172`, `lib/features/auth/domain/models/invitation_model.dart:3-18`, `lib/features/auth/presentation/screens/register_profile_screen.dart:72-130, 443`, `lib/features/admin/presentation/widgets/conductores_view.dart:122-145, 473-485`
- **Qué se encontró (técnico breve):**
  1. Los códigos tienen solo 4 caracteres (`36^4 = 1.679.616` combinaciones ≈ 20.68 bits) y **no tienen fecha de expiración (`expiresAt`)**.
  2. Al validar el código, se hace una consulta global en `invitaciones` sin filtro de empresa y se muestra `idEmpresa` en pantalla (`register_profile_screen.dart:443`).
  3. El canje usa `get()` seguido de `WriteBatch` en vez de `runTransaction` atómica, permitiendo que 2 usuarios canjeen simultáneamente el mismo código ("un solo uso" evadible). Además en `conductores_view.dart` no existe pantalla para ver ni revocar códigos pendientes.
- **Qué pasaría en la vida real:** Un código viejo enviado por WhatsApp hace meses sigue funcionando para siempre y cualquiera que lo consiga —o lo adivine por fuerza bruta— puede infiltrarse como chofer en una empresa ajena.
- **Escenario de ataque paso a paso:**
  1. Un atacante automatiza búsquedas sobre códigos `BIT-XXXX` o reutiliza un código antiguo compartido en un grupo.
  2. Al encontrar uno válido, ve el `idEmpresa` y registra múltiples cuentas en paralelo antes de que `usada: true` se refleje.
- **Solución recomendada:** `$0 — Reglas/Código` (mejorar entropía a 12 caracteres alfanuméricos ≥60 bits, añadir `expiresAt` de 48h validado en `firestore.rules`, usar `runTransaction` y agregar botón de revocar en `conductores_view.dart`) + `Requiere Backend/Blaze` (mover el canje a Cloud Function con App Check y rate-limiting para impedir fuerza bruta).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-017` · `[ALTO]` — Creación prematura de `usuarios/{uid}` por `PushNotificationService` permite saltarse `/register-profile` + falta verificación de correo y recuperación de contraseña
- **Ubicación exacta:** `lib/core/services/push_notification_service.dart:135-147, 255-258`, `lib/core/router/app_router.dart:44-52`, `lib/features/auth/presentation/screens/login_screen.dart:26-52, 78-123`
- **Qué se encontró (técnico breve):**
  1. En móvil, `PushNotificationService` escucha `authStateChanges` y hace `.collection('usuarios').doc(uid).set(payload, SetOptions(merge: true))` apenas el usuario crea cuenta, pudiendo crear un documento parcial (sin `idEmpresa` ni `rol` reales) antes de que termine `/register-profile`. El router detecta `doc.exists` y lo redirige a `/driver` sin empresa.
  2. No existe verificación de correo (`sendEmailVerification`), ni política mínima de contraseña fuerte en UI, ni botón de recuperación (`sendPasswordResetEmail`).
- **Qué pasaría en la vida real:** Un usuario nuevo en Android puede quedar atrapado en un dashboard roto sin empresa, o alguien puede registrar cuentas con correos falsos de terceros; además, si un cliente olvida su clave, no puede recuperarla solo.
- **Escenario de ataque paso a paso:**
  1. Un usuario se registra en Android con cualquier correo no verificado; el listener de FCM escribe el token antes de que el usuario complete el onboarding.
  2. `currentUserProfileProvider` emite un perfil con `idEmpresa: ''` y el router salta el registro obligatorio.
- **Solución recomendada:** `$0 — Reglas/Código`. Cambiar `.set(..., merge: true)` en `push_notification_service.dart:255` por `.update(...)` solo si el perfil ya existe y tiene `idEmpresa.isNotEmpty`; en `app_router.dart:44` exigir también `user.idEmpresa.isNotEmpty`; implementar verificación de correo, contraseña mínima de 10 caracteres y `sendPasswordResetEmail()`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### VECTOR 6 — Endurecimiento de Android, Flutter Web y Dependencias

#### `SEC-018` · `[CRÍTICO]` — Riesgo XSS (ejecución de JavaScript arbitrario) vía JSONP dinámico en `web/index.html` y `wialon_caller_web.dart` + OAuth Implicit Flow perpetuo con CSRF/Token Fixation
- **Ubicación exacta:** `web/index.html:143-172`, `lib/features/admin/domain/services/wialon_caller_web.dart:4-10`, `lib/features/admin/domain/services/modogps_service.dart:338-354, 396-418`, `lib/features/admin/presentation/widgets/control_tower_view.dart:135-159, 435-439, 457, 506`
- **Qué se encontró (técnico breve):**
  1. `window.wialonJsonp(url)` en `web/index.html:143-172` inyecta dinámicamente `<script src="url + &callback=...">` en el DOM sin validar esquema HTTPS ni lista blanca de dominios. El `host` se lee desde el documento global `secrets/modogps` (`modogps_service.dart:398-403`).
  2. El botón de conexión ModoGPS (`control_tower_view.dart:436`) solicita `access_type=-1` (acceso total) y `duration=0` (token perpetuo) por Implicit Flow (`response_type=token`).
  3. `_checkUrlForToken()` (`control_tower_view.dart:135-159`) toma automáticamente cualquier `access_token` de la URL sin validar `state` anti-CSRF ni limpiar el historial del navegador, y lo guarda en texto plano en `config_empresas/{idEmpresa}` y además intenta escribir en el global `secrets/modogps`. Los campos manuales de token no usan `obscureText: true`.
- **Qué pasaría en la vida real:** Un atacante que envíe un enlace manipulado a un administrador puede reemplazarle el feed GPS (Token Fixation), o si compromete el host configurado puede ejecutar código JavaScript malicioso dentro de `bitacora-tms.web.app` y robar las sesiones activas de todos los administradores conectados.
- **Escenario de ataque paso a paso:**
  1. Un atacante envía al administrador un enlace a `https://bitacora-tms.web.app/?access_token=<token_controlado>` (o modifica `secrets/modogps.host`).
  2. Al abrir Torre de Control, la app guarda silenciosamente el token atacante o inyecta `<script src="https://atacante/payload.js">` en la página.
- **Solución recomendada:** `$0 — Reglas/Código` (validación estricta de whitelist de host en `web/index.html`, agregar `state` anti-CSRF, limpiar URL con `history.replaceState`, usar `obscureText: true`, eliminar escritura en `secrets/modogps`) + `Requiere Backend/Blaze` (eliminar JSONP por completo llamando a Wialon desde una Cloud Function proxy con `access_type` de solo lectura y duración limitada).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-019` · `[ALTO]` — Ausencia total de cabeceras de seguridad HTTP en Firebase Hosting (`firebase.json`)
- **Ubicación exacta:** `firebase.json:6-19`
- **Qué se encontró (técnico breve):** La sección `hosting` de `firebase.json` no declara bloque `headers`. Faltan `Content-Security-Policy` (CSP), `Strict-Transport-Security` (HSTS), `X-Frame-Options: DENY` (o `frame-ancestors 'none'`), `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin` y `Permissions-Policy`.
- **Qué pasaría en la vida real:** El panel Web puede ser embebido dentro de una página falsa (Clickjacking) para engañar a un administrador a aprobar liquidaciones o despachos sin darse cuenta, y no cuenta con defensa del navegador frente a inyección de scripts o fugas de URL en cabeceras `Referer`.
- **Escenario de ataque paso a paso:**
  1. Un atacante monta un sitio señuelo con un `<iframe>` transparente apuntando a `https://bitacora-tms.web.app`.
  2. El administrador hace clic en botones ocultos del panel sin saberlo.
- **Solución recomendada:** `$0 — Reglas/Código`. Agregar el bloque `headers` en `firebase.json` (HSTS, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy`, `Permissions-Policy` y una `Content-Security-Policy` compatible con Flutter Web + tiles de mapas).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-020` · `[ALTO]` — `storage.rules` sin límite de tamaño, sin validación de tipo MIME ni separación de roles (borrado masivo / XSS / agotamiento de storage)
- **Ubicación exacta:** `storage.rules:1-10`
- **Qué se encontró (técnico breve):** `allow read, write: if request.auth != null && firestore.get(...).data.idEmpresa == empresaId;` permite a cualquier chofer (incluso desvinculado) subir archivos ilimitados de cualquier tamaño (ej. 5 GB) y cualquier tipo MIME (ej. HTML/JS ejecutable o binarios), y **borrar o sobrescribir** cualquier boleta, factura o documento subido por su empresa. Además no verifica `firestore.exists(...)` antes del `.get(...)`.
- **Qué pasaría en la vida real:** Un conductor molesto puede borrar todos los respaldos de boletas/fotos de la empresa o llenar la cuota completa de Firebase Storage subiendo archivos gigantes para tumbar el sistema o inflar la cuenta de Google Cloud.
- **Escenario de ataque paso a paso:**
  1. Un chofer autenticado sube un archivo de varios cientos de MB o envía peticiones de borrado a toda la carpeta `empresas/{idEmpresa}/`.
  2. `storage.rules` permite la operación al no validar tamaño, tipo ni rol.
- **Solución recomendada:** `$0 — Reglas/Código`. Separar `read`, `create`, `delete` en `storage.rules`: permitir `delete` solo a `ADMIN`, limitar `request.resource.size < 10 * 1024 * 1024` (10 MB), exigir `contentType.matches('image/.*|audio/.*|application/pdf')` y validar que el usuario esté activo.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-021` · `[ALTO]` — CSV Formula Injection en exportación de informes mensuales (`monthly_report_exporter.dart` y `file_downloader.dart`)
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/monthly_report_exporter.dart:304-370` (líneas `321, 346, 354, 363`), `lib/core/utils/file_downloader.dart:5-19`
- **Qué se encontró (técnico breve):** El exportador a Excel/CSV interpola campos ingresados por usuarios (`origin`, `destination`, `client`, `guideNumber`, nombre de conductor, razón social) directamente sin comillas ni neutralización de caracteres iniciales de fórmula (`=`, `+`, `-`, `@`, `\t`, `\r`).
- **Qué pasaría en la vida real:** Si un chofer o una solicitud entrante por WhatsApp/correo incluye un texto que comienza con `=` (fórmula maliciosa) en el nombre del cliente o número de guía, cuando el contador o gerente abra el Excel mensual en Windows, Excel puede intentar ejecutar esa fórmula o exfiltrar datos de la planilla.
- **Escenario de ataque paso a paso:**
  1. Un atacante introduce una fórmula como nombre de cliente en una solicitud de servicio o viaje.
  2. El administrador exporta el informe mensual a Excel y lo abre en Microsoft Excel.
- **Solución recomendada:** `$0 — Reglas/Código`. Crear helper `sanitizeCsvCell(String v)` que prefije `'` cuando comience por `=`, `+`, `-`, `@`, `\t` o `\r`, escape comillas dobles y envuelva todas las celdas de texto entre comillas.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

#### `SEC-022` · `[MEDIO]` — Endurecimiento faltante en `AndroidManifest.xml` y dependencias (`pubspec.yaml`)
- **Ubicación exacta:** `android/app/src/main/AndroidManifest.xml:12-20`, `pubspec.yaml:36-72`
- **Qué se encontró (técnico breve):**
  1. `AndroidManifest.xml:17-20` no establece `android:allowBackup="false"` (por defecto Android habilita backup de `SharedPreferences` y bases locales) ni define `android:networkSecurityConfig` bloqueando tráfico `cleartext` (`http://`).
  2. Declara `READ_EXTERNAL_STORAGE` y `WRITE_EXTERNAL_STORAGE` (`:12-13`) sin `android:maxSdkVersion` (obsoletos en Android 13+ y generan rechazo en revisiones de seguridad/Play Store).
  3. **Dependencias (`pubspec.yaml`):** No hay versiones abiertas (`any`), lo cual es positivo; sin embargo `ota_update: ^7.1.0` requiere `REQUEST_INSTALL_PACKAGES` (permiso restringido por Google Play — aceptable solo para distribución directa/MDM), `syncfusion_flutter_pdf: ^28.1.33` tiene licencia comercial/community que debe verificarse antes de vender SaaS comercialmente, y `flutter_background_service` + `geolocator` + `record` acumulan permisos sensibles (ubicación en segundo plano + micrófono) que exigen política de privacidad explícita.
- **Qué pasaría en la vida real:** En un teléfono perdido o con acceso físico/ADB, alguien puede extraer datos locales vía backup; además, si alguna librería hace una petición `http://` accidental, Android no la bloqueará a nivel de sistema operativo.
- **Escenario de ataque paso a paso:**
  1. Un atacante con acceso físico o mediante backup en la nube extrae `SharedPreferences` (coordenadas, borradores) por `allowBackup` activo por defecto.
- **Solución recomendada:** `$0 — Reglas/Código`. Agregar `android:allowBackup="false"`, `android:usesCleartextTraffic="false"` y `network_security_config.xml` en `AndroidManifest.xml`, acotar `maxSdkVersion` en permisos de almacenamiento legacy y revisar la licencia comercial de Syncfusion antes de vender a terceros.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

#### `SEC-023` · `[MEDIO]` — Reproducción de audio en chat desde URLs `http://` arbitrarias sin TLS ni lista blanca + credenciales Basic en HTTP claro en `functions/index.js`
- **Ubicación exacta:** `lib/features/chat/domain/services/audio_voice_service.dart:114-115`, `functions/index.js:61, 68-69`
- **Qué se encontró (técnico breve):**
  1. `AudioVoiceService` reproduce cualquier URL que empiece por `http://` o `https://` sin validar dominio.
  2. `functions/index.js:61` conecta a `http://liot.cl:8082/api` enviando `Authorization: Basic ...` en texto claro sin cifrado TLS.
- **Qué pasaría en la vida real:** Un mensaje de chat manipulado puede hacer que el teléfono de cada conductor se conecte a un servidor externo por HTTP sin cifrar (exponiendo su IP y permitiendo intercepción en redes WiFi/4G), y las credenciales de Liot viajan sin cifrar si se activa esa Cloud Function.
- **Escenario de ataque paso a paso:**
  1. Un usuario inserta una URL `http://servidor-externo/audio.m4a` en un mensaje de chat.
  2. Cuando los compañeros presionan reproducir, sus teléfonos envían peticiones sin cifrar a ese dominio externo.
- **Solución recomendada:** `$0 — Reglas/Código`. Exigir `https://` y validar host del bucket Firebase Storage en `audio_voice_service.dart:114`; migrar `liot.cl` a HTTPS o eliminar `syncLiotGps` si está en desuso.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### VECTOR 7 — Privacidad, Datos Personales y Fuga en Logs (Ley 19.628 / Nueva Ley 21.719 Chile)

#### `SEC-024` · `[CRÍTICO]` — Exposición masiva de PII y datos financieros de compañeros de trabajo a cualquier chofer (incumplimiento Ley 19.628 / 21.719)
- **Ubicación exacta:** `firestore.rules:88, 152, 180, 200, 218, 224, 229, 247`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:17, 30, 35, 57-70`, `lib/core/router/app_router.dart:59, 134-140`, `lib/features/trips/data/repositories/trip_repository.dart:910-927`, `lib/features/trips/presentation/providers/trip_provider.dart:154-171`
- **Qué se encontró (técnico breve):**
  1. En `firestore.rules`, un chofer tiene `allow read: if isAuthenticated() && isSameEmpresa();` sobre **toda** la colección `usuarios` (RUT, correos, teléfonos, sueldos base, % comisión, vencimiento de licencias/cédulas de todos sus compañeros), **todos** los `viajes`, `gastos`, `viaticos`, `liquidaciones`, `cotizaciones` y `cierres_mensuales` (contabilidad F29 e IVA de toda la empresa!).
  2. Incluso desde la propia UI móvil, `monthly_summary_screen.dart:35, 61` descarga todos los `usuarios` y todos los `viajes` de la empresa para filtrar en el teléfono, y la ruta `/monthly-summary?userId=<otro_uid>` (`app_router.dart:134-140`) permite a un chofer ver la liquidación mensual de cualquier compañero si cambia el parámetro.
- **Qué pasaría en la vida real:** Cualquier conductor de la empresa puede leer cuánto gana cada compañero, sus RUTs y teléfonos personales, cuánto cobra la empresa a cada cliente en `cotizaciones` y `liquidaciones`, y el estado tributario F29 completo de la empresa. Bajo la nueva **Ley 21.719 de Protección de Datos Personales en Chile**, la filtración indebida de datos personales y salariales por falta de control de acceso expone a multas graves y demandas laborales.
- **Escenario de ataque paso a paso:**
  1. Un chofer consulta directamente `/usuarios`, `/liquidaciones`, `/cotizaciones` y `/cierres_mensuales` filtrados por su propio `idEmpresa` (o navega a `/monthly-summary?userId=<uid_compañero>`).
  2. Firestore le entrega el 100% de la nómina salarial, RUTs y facturación de la empresa.
- **Solución recomendada:** `$0 — Reglas/Código`.
  - En `firestore.rules`: restringir lectura de `liquidaciones`, `cotizaciones`, `cierres_mensuales`, `contadores`, `auditoria` **exclusivamente a `isCompanyAdmin()`**.
  - En `viajes`, `gastos`, `jornadas`, `viaticos`, `incidencias`: permitir lectura solo si `isCompanyAdmin() || isOwner()`.
  - En `usuarios`: permitir lectura solo si `request.auth.uid == userId || isCompanyAdmin()` (para mostrar patentes ocupadas en `SmartUnitSelector`, guardar solo el nombre del chofer en `jornadas` o en un campo mínimo en `vehiculos`, sin descargar `usuarios`).
  - En `app_router.dart:134-140`: forzar `userId = user.uid` cuando `user.rol != 'ADMIN'`.
  - Refactorizar `monthly_summary_screen.dart` para consultar únicamente `where('idChofer', isEqualTo: user.uid)` y `currentUserProfileProvider`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-025` · `[ALTO]` — Fuga de token FCM, URLs con tokens Wialon, UIDs y geolocalización laboral en logs de producción (`debugPrint` activo en `release`)
- **Ubicación exacta:** `lib/core/services/push_notification_service.dart:129, 138, 259, 343, 355`, `lib/features/admin/domain/services/modogps_service.dart:353, 390, 750, 805, 1127-1131, 1156-1160, 1185, 1244`, `lib/features/admin/presentation/widgets/control_tower_view.dart:49`, `lib/core/services/silent_navigator_service.dart:142`, `lib/features/admin/domain/services/gps_harvest_service.dart:207, 280`, `lib/core/services/location_service.dart:366, 375` (55 llamadas `debugPrint` en total en `lib/` sin guarda `kDebugMode`)
- **Qué se encontró (técnico breve):** En Flutter, `debugPrint()` se ejecuta también en compilaciones `release`. Se imprimen en consola/logcat: el token FCM completo (`push_notification_service.dart:129`), excepciones HTTP crudas que pueden incluir `token`/`sid` de Wialon en la URL (`modogps_service.dart:750, 1185, 1244`, `control_tower_view.dart:49`), UIDs, patentes, horarios de turno y geocercas de llegada. Además, `location_service.dart:366, 375` imprime `$error` crudo en la notificación de pantalla bloqueada.
- **Qué pasaría en la vida real:** Cualquier técnico o app con acceso a consola del navegador o `logcat` de Android puede recolectar tokens de notificación, credenciales de telemetría en URLs fallidas y movimientos laborales del conductor.
- **Escenario de ataque paso a paso:**
  1. Se abre la consola del navegador en producción o `adb logcat` en un teléfono Android en modo release.
  2. Ante un fallo de red con ModoGPS o al refrescar FCM, quedan registrados tokens, UIDs, patentes y geocercas en texto claro.
- **Solución recomendada:** `$0 — Reglas/Código`. Centralizar un helper `AppLogger.d(...)` protegido con `if (kDebugMode)` y eliminar por completo el logging de tokens FCM, URLs con credenciales, UIDs y datos de geolocalización/turnos.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

#### `SEC-026` · `[MEDIO]` — Transferencia de coordenadas GPS y datos financieros a servicios públicos externos sin DPA (OSRM demo, Nominatim, Open-Meteo, Groq, WhatsApp)
- **Ubicación exacta:** `lib/features/driver/domain/services/cabin_routing_service.dart:175-176, 630`, `lib/features/admin/presentation/views/dispatch_central_view.dart:844`, `lib/features/trips/domain/services/route_mission_service.dart:424, 604`, `lib/features/admin/domain/services/ai_analytic_service.dart:103-134`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:1114-1118`
- **Qué se encontró (técnico breve):** Se envían coordenadas GPS en vivo, nombres de plantas/clientes y trayectorias completas a servidores demo públicos (`router.project-osrm.org`, `nominatim.openstreetmap.org`, `api.open-meteo.com`) sin contrato ni SLA comercial; además `monthly_summary_screen.dart:1114` exporta facturación, comisiones y detalle de viajes por query string a `api.whatsapp.com`, y `ai_analytic_service.dart` envía métricas de costos de personal y rutas a Groq (EE.UU.).
- **Qué pasaría en la vida real:** Los servidores demo públicos pueden bloquear tu app en cualquier momento por uso comercial (dejando sin rutas a toda la flota), y bajo la Ley 21.719 transferir datos operativos/laborales al extranjero exige informar y contar con acuerdos de procesamiento (DPA).
- **Escenario de ataque paso a paso:**
  1. Al escalar a 50+ camiones, los servidores demo OSRM/Nominatim bloquean por rate-limit (`HTTP 429`) y paralizan el trazado de rutas.
- **Solución recomendada:** `Requiere Backend/Blaze` (o servidor OSRM propio / proveedor comercial con DPA y política de privacidad actualizada para clientes).
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### VECTOR 8 — Abuso de Cuota / Denial of Wallet (Spark & Blaze)

#### `SEC-027` · `[CRÍTICO]` — Recreación de streams Firestore dentro de `build()` en cada tecla + polling infinito de `fleetStreamProvider` + cosecha masiva en `GpsHarvestService`
- **Ubicación exacta:** `lib/features/admin/presentation/views/dispatch_central_view.dart:1404-1417`, `lib/features/admin/presentation/widgets/clientes_tarifario_view.dart:547-550`, `lib/features/admin/presentation/widgets/control_tower_view.dart:36-53`, `lib/features/admin/domain/services/gps_harvest_service.dart:172-187, 290-305`
- **Qué se encontró (técnico breve):**
  1. `dispatch_central_view.dart:1404-1417` crea 3 `.snapshots()` (`clientes` sin `.limit()`, `jornadas` 150, `viajes` 150) **dentro de `build()`**: cada pulsación de tecla en cualquier campo dispara `setState()` y re-abre los 3 streams, facturando cientos de lecturas por segundo. Lo mismo ocurre en `clientes_tarifario_view.dart:547-550` al escribir en el buscador.
  2. `fleetStreamProvider` (`control_tower_view.dart:36-53`) NO usa `.autoDispose` y corre `while (true)` cada 5 s indefinidamente (incluso al salir de Torre de Control o cerrar sesión!), llamando `harvest.ingest(...)`.
  3. `GpsHarvestService.ingest()` (`gps_harvest_service.dart:291`) escribe 1 documento en `telemetry/{empresa}/raw_positions` por cada camión cada ~15 s (~28.800 escrituras/día para 10 camiones), superando la cuota diaria Spark (20k) con un solo cliente, y usa fallback `'default'` (`:177`) si falta `idEmpresa`.
- **Qué pasaría en la vida real:** Con solo 1 o 2 administradores trabajando normalmente en Despacho Central y Torre de Control, se agota la cuota gratuita de Firebase Spark en menos de 2 horas (dejando toda la app caída con `RESOURCE_EXHAUSTED`) o dispara facturas de cientos de dólares al mes si migras a Blaze.
- **Escenario de ataque paso a paso:**
  1. Un usuario escribe 50 caracteres en el formulario de Despacho Central: genera 50 re-suscripciones × ~300 docs = ~15.000 lecturas en 1 minuto.
  2. Abre Torre de Control 1 vez y se queda trabajando en otra pestaña: el bucle infinito sigue escribiendo en `raw_positions` todo el día.
- **Solución recomendada:** `$0 — Reglas/Código`. Mover los streams de `dispatch_central_view.dart` y `clientes_tarifario_view.dart` a `StreamProvider.autoDispose` (o memoizar en `initState`/`didUpdateWidget` por `idEmpresa`), convertir `fleetStreamProvider` en `StreamProvider.autoDispose` con `ref.onDispose`, y desactivar/agrupar la escritura de `raw_positions` (solo guardar eventos/resúmenes o mover a servidor).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-028` · `[CRÍTICO]` — Ausencia total de límites de tamaño/tipo/campos (`hasOnly`, `.size()`) en `firestore.rules` + audios PTT Base64 ilimitados y CSV sin tope de filas
- **Ubicación exacta:** `firestore.rules` (todas las colecciones, L87-336), `lib/features/chat/data/repositories/fleet_chat_repository.dart:89-108`, `lib/features/chat/presentation/screens/fleet_chat_screen.dart:513-533`, `lib/features/admin/presentation/widgets/csv_importer_dialog.dart:432-442, 585-606, 706-720`, `lib/features/admin/presentation/widgets/config_admin_view.dart:127-162`
- **Qué se encontró (técnico breve):**
  1. Ninguna regla en `firestore.rules` valida `.size()` de strings/arrays ni limita los campos permitidos (`keys().hasOnly(...)`). Cualquier usuario autenticado puede inyectar documentos de ~1 MB llenos de basura en `viajes`, `gastos`, `incidencias`, `auditoria`, `mensajes`, `incidencias_ruta` o `reportes_infraestructura`.
  2. `fleet_chat_repository.dart:89-108` guarda audios PTT en Base64 directamente dentro de documentos Firestore sin límite de duración ni bytes.
  3. `csv_importer_dialog.dart:585-606, 706-720` importa archivos CSV sin límite de tamaño ni filas y ejecuta escrituras secuenciales una a una (además `config_admin_view.dart:950` se lo habilita a cualquier admin de empresa para escribir en el catálogo global `infraestructura_vial`).
- **Qué pasaría en la vida real:** Un usuario malicioso (o un archivo CSV corrupto de 50.000 filas) puede saturar instantáneamente el almacenamiento y ancho de banda de Firestore, congelar la app de todos los compañeros al descargar 35 mensajes de chat de 900 KB cada uno, o agotar el presupuesto mensual de Blaze en minutos.
- **Escenario de ataque paso a paso:**
  1. Un chofer autenticado crea 500 documentos de ~900 KB en `mensajes` o `incidencias_ruta` en un bucle automatizado.
  2. Cada cliente conectado descarga decenas de MB en tiempo real, disparando costos de egress y lecturas.
- **Solución recomendada:** `$0 — Reglas/Código`. Agregar validaciones de tamaño máximo de campos (`string.size() <= 500`, listas `<= 20`) y tipos en `firestore.rules`; limitar grabación PTT a 30 s y tamaño máximo (idealmente migrar audio a Storage); poner tope de 500 filas y 2 MB en `csv_importer_dialog.dart`, `ziyu_conciliation_view.dart` y `_pickLogo()`, y restringir `CsvImporterDialog` solo a `isSuperAdmin`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-029` · `[ALTO]` — Bug de `WriteBatch` > 500 ops y 20k escrituras/viaje en `LocationService` + queries históricas sin `.limit()` + bucle infinito en `ChileanFinancialCalculator`
- **Ubicación exacta:** `lib/core/services/location_service.dart:307-345`, `lib/features/trips/presentation/providers/trip_provider.dart:138-158`, `lib/features/trips/data/repositories/trip_repository.dart:207-211, 310-314`, `lib/features/admin/data/repositories/admin_repository.dart:43, 52, 322`, `lib/features/driver/domain/services/cabin_routing_service.dart:535-537`, `lib/core/utils/chilean_financial_calculator.dart:467-476, 549-558`
- **Qué se encontró (técnico breve):**
  1. `location_service.dart:307-345`: El buffer offline guarda hasta 2.500 puntos GPS y trata de subirlos en un solo `WriteBatch` (el límite de Firestore es 500). Si un camión queda 15 km sin señal (>500 puntos a 30 m), el batch falla para siempre y entra en bucle de reintentos cada 10 m. Además, 1 doc cada 30 m = ~20.000 escrituras en un solo viaje de 600 km.
  2. `trip_provider.dart:138-158` (`driverRoadMasterBundleProvider`) y `admin_repository.dart:43, 52` (`watchAllTrips`, `watchAllExpenses`) descargan **todo el historial de por vida** sin `.limit()`. `cabin_routing_service.dart:535-537` lee hasta 1.000 docs (`infraestructura_vial` + `geocercas`) por cada parada no resuelta en ModoGPS.
  3. `chilean_financial_calculator.dart:467-476, 549-558`: Si `endDate < startDate`, el bucle `while (true)` congela permanentemente la pestaña Web (DoS en cliente).
- **Qué pasaría en la vida real:** A los pocos meses de uso real con varios camiones, las lecturas y escrituras se disparan exponencialmente, los viajes largos en zonas sin señal pierden toda la traza GPS, y un viaje con reloj desfasado en el teléfono congela completamente el panel de remuneraciones/KPI.
- **Escenario de ataque paso a paso:**
  1. Un camión sin señal acumula >500 puntos GPS -> fallo perpetuo del `WriteBatch`.
  2. Un viaje manipulado o con reloj atrasado guarda `endDate < startDate` -> congela el navegador del administrador al abrir el Dashboard o Remuneraciones.
- **Solución recomendada:** `$0 — Reglas/Código`. Trocear `WriteBatch` en chunks de ≤400 (o empaquetar puntos GPS en bloques de 50 coordenadas por documento); añadir `.limit()` + filtro de período en `driverRoadMasterBundleProvider` y consultas históricas; cachear `infraestructura_vial` en memoria; agregar condición `if (current.isAfter(endD)) break;` en `chilean_financial_calculator.dart`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

#### `SEC-030` · `[ALTO]` — API paga de Groq AI sin rate-limiting, sin `max_tokens`, con Prompt Injection y reintento en cascada de 4 modelos
- **Ubicación exacta:** `lib/features/admin/domain/services/ai_analytic_service.dart:43-91, 115, 162, 173-174`, `lib/features/admin/presentation/providers/admin_provider.dart:59-67, 88-109`, `functions/index.js:10-53`
- **Qué se encontró (técnico breve):** No existe cooldown, rate-limit, timeout HTTP ni tope `max_tokens` al invocar Groq. El chat envía el historial completo sin truncar (crecimiento cuadrático de tokens), reintenta hasta 4 modelos por error, y `functions/index.js:10` solo valida `context.auth` (cualquier chofer puede llamarla). Los prompts interpolan datos controlados por usuario sin delimitación (Prompt Injection).
- **Qué pasaría en la vida real:** Un usuario puede automatizar cientos de preguntas seguidas en el chat IA o inyectar instrucciones para usar tu cuota paga de Groq como un ChatGPT gratuito, agotando el límite o generando sobrecostos.
- **Escenario de ataque paso a paso:**
  1. Un usuario autenticado envía preguntas extensas en bucle al chat operativo.
  2. Cada turno reenvía todo el historial sin límite y sin cooldown.
- **Solución recomendada:** `Requiere Backend/Blaze`. Mover la llamada a Cloud Function con verificación de rol `ADMIN`, rate-limiting por `idEmpresa` (ej. 30 consultas/día), truncamiento de historial (últimos 8 turnos) y `max_tokens: 800`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada` *(sí bloqueante si se habilita pago por uso en Groq)*

---

### HALLAZGOS ADICIONALES `[MEDIO]` / `[BAJO]` / `[INFORMATIVO]`

#### `SEC-031` · `[MEDIO]` — Amplificación de escrituras duplicadas en `_setupAutoDocumentReportListener` y `markAsRead` en `ListView.builder` + `FutureBuilder` en `build()`
- **Ubicación exacta:** `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:277, 1585-1623`, `lib/features/chat/presentation/screens/fleet_chat_screen.dart:156-168`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:60-61`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:1265-1273`
- **Qué se encontró (técnico breve):** `_setupAutoDocumentReportListener` crea nuevas `incidencias` + `auditoria` sin deduplicación cada vez que cambia el odómetro del vehículo si hay un documento por vencer; `fleet_chat_screen.dart` dispara `markAsRead` individual dentro de `ListView.builder`; `monthly_summary_screen.dart` y `kpi_dashboard_view.dart` instancian `Future`s dentro de `build()`/`StatefulBuilder`.
- **Qué pasaría en la vida real:** Se llenan las bandejas de incidencias con decenas de alertas repetidas y se multiplican lecturas/escrituras de Firestore y llamadas a ModoGPS innecesariamente.
- **Escenario de ataque paso a paso:** Operación normal con un documento próximo a vencer y actualizaciones de odómetro en cada viaje dispara múltiples reportes duplicados en el mismo día.
- **Solución recomendada:** `$0 — Reglas/Código`. Deduplicar reportes de documentos por `(vehicleId, docName, YYYY-MM-DD)`, agrupar `markAsRead` fuera de `itemBuilder` y memoizar los `Future` en `State`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

#### `SEC-032` · `[MEDIO]` — Timestamps generados con el reloj del teléfono (`DateTime.now()`) y auditoría cliente con fallo silencioso + `onTripFinished` sin filtro `idEmpresa` en `functions/index.js`
- **Ubicación exacta:** `lib/features/trips/data/repositories/trip_repository.dart:80, 178, 452, 470, 503, 526, 555, 1045-1069`, `functions/index.js:204`
- **Qué se encontró (técnico breve):** Fechas críticas de viajes, jornadas, gastos y auditoría usan el reloj local del celular en lugar de `FieldValue.serverTimestamp()`. Además, `functions/index.js:204` busca `vehiculos` por `where("patente", "==", vehicleRefId)` sin filtrar `idEmpresa` (riesgo de alterar el odómetro del camión de otra empresa si coincide la patente al desplegar `functions/`).
- **Qué pasaría en la vida real:** Un conductor puede atrasar la hora de su teléfono para registrar un viaje o gasto en otro mes, o en el futuro al activar `functions/`, una patente repetida entre empresas alteraría el odómetro equivocado.
- **Escenario de ataque paso a paso:** El usuario cambia la fecha del sistema operativo Android antes de iniciar/cerrar jornada o gasto.
- **Solución recomendada:** `$0 — Reglas/Código`. Usar `FieldValue.serverTimestamp()` en timestamps de auditoría y registros críticos, y agregar `.where("idEmpresa", "==", after.idEmpresa)` en `functions/index.js:204`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

#### `SEC-033` · `[BAJO]` — Inyección de ruta en IDs de documento Firestore (`flota_admin_view.dart`), escrituras con `idEmpresa: ''` y errores técnicos crudos (`$e`) mostrados al usuario
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/flota_admin_view.dart:1404`, `lib/features/admin/presentation/widgets/create_incidencia_dialog.dart:608-615`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:983, 1075`, `lib/features/admin/presentation/widgets/viaticos_admin_view.dart:391-394`, `lib/features/auth/presentation/screens/login_screen.dart:45`
- **Qué se encontró (técnico breve):** `flota_admin_view.dart:1404` arma el ID `${idEmpresa}_$pat` sin sanitizar `/` en la patente; `create_incidencia_dialog.dart` y `kpi_dashboard_view.dart` no abortan si `idEmpresa` es vacío; `viaticos_admin_view.dart:391-394` continúa y marca pagado con `$0` si ocurre excepción al calcular; `login_screen.dart:45` muestra `e.toString()` permitiendo enumerar correos existentes en registro.
- **Qué pasaría en la vida real:** Fallos inesperados al ingresar patentes con `/`, viáticos marcados como pagados en `$0` ante un error de red, y exposición de mensajes internos de Firebase al usuario final.
- **Escenario de ataque paso a paso:** Un atacante prueba correos en el formulario de registro para confirmar qué correos tienen cuenta creada gracias al mensaje crudo `email-already-in-use`.
- **Solución recomendada:** `$0 — Reglas/Código`. Validar patentes con `^[A-Z0-9-]+$`, abortar escrituras si `idEmpresa.isEmpty`, abortar `markViaticoPaid` en `catch`, y mapear excepciones de Auth/Firestore a mensajes genéricos.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

#### `SEC-034` · `[BAJO / INFORMATIVO]` — Higiene menor: `WriteBatch` sin chunking de 500 en `admin_repository.dart`, `base64Decode` sin `try/catch`, suscripciones sin `dispose()` y timeouts HTTP faltantes
- **Ubicación exacta:** `lib/features/admin/data/repositories/admin_repository.dart:258-288, 364-441`, `lib/features/admin/presentation/widgets/config_admin_view.dart:118`, `lib/core/widgets/app_update_dialog.dart:40`, `lib/features/chat/domain/services/audio_voice_service.dart:9-11`, `lib/features/admin/domain/services/tax_indicator_service.dart:9`, `lib/features/admin/domain/services/wialon_caller_stub.dart:5`, `lib/core/utils/security_utils.dart:4-13`
- **Qué se encontró (técnico breve):** `createLiquidacion` no valida que todos los `tripIds` pertenezcan a `liq.idEmpresa` ni divide batches >500; `config_admin_view.dart:118` decodifica Base64 sin `try/catch`; `app_update_dialog.dart:40` no cancela su `StreamSubscription` en `dispose`; `tax_indicator_service.dart:9` y `wialon_caller_stub.dart:5` carecen de `.timeout(...)`.
- **Qué pasaría en la vida real:** Cierres inesperados al abrir configuración con un logo corrupto, fugas menores de memoria o bloqueos en llamadas externas lentas.
- **Escenario de ataque paso a paso:** Una respuesta colgada de `mindicador.cl` deja la petición abierta indefinidamente en memoria.
- **Solución recomendada:** `$0 — Reglas/Código`. Aplicar chunks de ≤450 ops, `try/catch` en `base64Decode`, cancelar suscripciones en `dispose()` y agregar `.timeout(const Duration(seconds: 10))` en clientes HTTP.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Matriz de Cobertura de Colecciones (`lib/` + `functions/` vs. `firestore.rules`)

| Colección / Subcolección | Usada en código | Regla en `firestore.rules` | Read | Create | Update | Delete | Brecha / Riesgo detectado |
|---|---|---|---|---|---|---|---|
| `usuarios` | Auth, Admin, Driver, Functions | `L87-99` | Misma empresa (`L88`) | Propio UID **sin validar campos** (`L90`) o Admin | Propio UID **no bloquea `isSuperAdmin`/sueldos** (`L95`) o Admin | Admin misma empresa | **`[CRÍTICO]`** `SEC-001`, `SEC-002`, `SEC-024` (PII a choferes) |
| `empresas` | Auth, Admin | `L102-105` | Misma empresa | **Cualquier autenticado** (`L103`) | Admin misma empresa | Denegado | **`[ALTO]`** `SEC-003` (create sin restricción) |
| `empresas/{id}/mensajes` | Chat, Admin | `L108-114` | Misma empresa | Misma empresa | **Cualquier usuario misma empresa** (`L112`) | Admin misma empresa | **`[CRÍTICO]`** `SEC-005` (chofer puede alterar avisos), `SEC-028` (Base64 ilimitado) |
| `invitaciones` | Auth, Conductores | `L118-128` | Email destino o misma empresa | **Admin SIN `isCreatingForSameEmpresa()`** (`L120`) | Admin misma empresa | Admin misma empresa | **`[CRÍTICO]`** `SEC-003`, `SEC-016` (baja entropía, sin TTL, TOCTOU) |
| `configuraciones_empresa` | Admin, Cierre, Driver | `L131-134` | Misma empresa | Admin misma empresa | Admin misma empresa | Admin misma empresa | Sin límite de tamaño (logo Base64) |
| `config_empresas` | `modogps_service.dart` | `L136-139` | Misma empresa (**incluye choferes**) | Admin misma empresa | Admin misma empresa | Admin misma empresa | **`[CRÍTICO]`** `SEC-018` (token ModoGPS en texto plano legible por choferes) |
| `jornadas` | Trips, Admin | `L144-149` | Misma empresa (todos) | Misma empresa | Owner o Admin (sin check `idEmpresa` nuevo) | Owner o Admin | **`[ALTO]`** `SEC-003`, `SEC-024`, chofer puede borrar su jornada |
| `viajes` | Trips, Driver, Admin, Functions | `L151-164` | Misma empresa (todos) | Misma empresa + `value is number` | Admin o Owner (**no bloquea `comisionMontoCalculado`, `tarifaFlete`, `totalKm`, `status`**) | Admin misma empresa | **`[CRÍTICO]`** `SEC-007` (fraude comisiones), `SEC-024` |
| `viajes/{id}/puntos` | `location_service.dart` | `L166-176` | Misma empresa del viaje padre | Misma empresa del viaje padre | Admin misma empresa | Admin misma empresa | `SEC-029` (batch >500 y 20k writes/viaje) |
| `gastos` | Trips, Admin | `L179-185` | Misma empresa (todos) | Misma empresa + `amount is number` (acepta negativos) | **Owner o Admin** (puede editar/borrar meses cerrados) | **Owner o Admin** | **`[ALTO]`** `SEC-008`, `SEC-024` |
| `vehiculos` | Trips, Admin, Functions | `L187-190` | Misma empresa | **Cualquier usuario misma empresa** | **Cualquier usuario misma empresa** | **Cualquier usuario misma empresa** | **`[CRÍTICO]`** `SEC-005` (chofer puede borrar/editar toda la flota) |
| `clientes` | `clientes_tarifario_view`, `dispatch_central_view` | `L192-197` | Misma empresa | Admin misma empresa | Admin misma empresa (`isCreatingForSameEmpresa` OK) | Admin misma empresa | Bien aislada en rules; falta límite de tamaño y memoizar streams UI (`SEC-027`) |
| `viaticos` | Trips, Driver, Admin, Functions | `L199-215` | Misma empresa (todos) | Admin o chofer (`estado == 'pendiente'`) | Admin misma empresa | Admin o Owner si pendiente | **`[MEDIO]`** `SEC-024` (choferes leen viáticos de otros) |
| `liquidaciones` | Admin | `L217-221` | **Misma empresa (incluye choferes)** | Admin misma empresa | Admin misma empresa | Admin misma empresa | **`[CRÍTICO]`** `SEC-024` (choferes leen facturación/cobranza) |
| `incidencias` | Trips, Admin, Functions | `L223-226` | Misma empresa | Misma empresa | **Cualquier usuario misma empresa** | **Cualquier usuario misma empresa** | **`[CRÍTICO]`** `SEC-005` (chofer borra cualquier incidencia) |
| `cotizaciones` | Admin | `L228-232` | **Misma empresa (incluye choferes)** | Admin misma empresa | Admin misma empresa | Admin misma empresa | **`[CRÍTICO]`** `SEC-024` (choferes leen márgenes/tarifas) |
| `contadores` | `admin_repository.dart` | `L234-238` | Misma empresa | Admin misma empresa | Admin misma empresa | Admin misma empresa | Restringir `read` solo a Admin |
| `auditoria` | `trip_repository.dart` | `L240-244` | Misma empresa | Misma empresa | Denegado (`false`) | Denegado (`false`) | Inmutable (positivo), restringir `read` solo a Admin y validar tamaño |
| `cierres_mensuales` | `cierre_mensual_service.dart`, Admin | `L246-250` | **Misma empresa (incluye choferes)** | Admin misma empresa | Admin misma empresa | Admin misma empresa | **`[CRÍTICO]`** `SEC-024` (choferes leen F29/IVA completo) |
| `secrets` | `ai_analytic_service.dart`, `modogps_service.dart` | `L253-256` | SuperAdmin o Admin si `docId == idEmpresa` | Denegado (`false`) | Denegado (`false`) | Denegado (`false`) | **`[CRÍTICO]`** `SEC-010`, `SEC-018` (`ai_config` y `modogps` leídos en cliente) |
| `service_requests` | Admin, Trips, Functions | `L258-262` | Misma empresa | Misma empresa | **Cualquier usuario misma empresa** | **Cualquier usuario misma empresa** | **`[CRÍTICO]`** `SEC-005` (chofer puede borrar solicitudes IA) |
| `telemetry/{empresa}/...` (`raw_positions`, `events`, `trip_summaries`) | `gps_harvest_service.dart` | `L266-285` | Misma empresa | Misma empresa | Misma empresa | Solo Admin en `trip_summaries` (`raw_positions`/`events` sin delete) | **`[CRÍTICO]`** `SEC-027` (28.8k writes/día + fallback `'default'`) |
| `infraestructura_vial` | Admin, Driver, Trips | `L290-293` | Cualquier autenticado | Solo SuperAdmin | Solo SuperAdmin | Solo SuperAdmin | UI (`config_admin_view.dart:950`) expone importador a admins normales |
| `reportes_infraestructura` | *(no encontrada en `lib/`)* | `L298-304` | Misma empresa o SuperAdmin | **Cualquier autenticado** (`estado == 'pendiente'`, sin `idEmpresa`) | Solo SuperAdmin | Solo SuperAdmin | **`[MEDIO]`** `SEC-028` (spam sin `idEmpresa` ni tamaño) |
| `app_version` | `app_update_service.dart`, `config_admin_view.dart`, `scripts/publicar_ota.js`, `functions/index.js` | `L309-312` | Público (`true`) | **Cualquier Admin de empresa** o SuperAdmin | **Cualquier Admin de empresa** o SuperAdmin | **Cualquier Admin de empresa** o SuperAdmin | **`[CRÍTICO]`** `SEC-013` (secuestro OTA cross-tenant + endpoint sin auth) |
| `incidencias_ruta` | `cabin_routing_service.dart`, `route_intelligence_service.dart` | `L315-318` | **Cualquier autenticado** | **Cualquier autenticado** (sin `idEmpresa` ni autor) | Solo SuperAdmin | Solo SuperAdmin | **`[CRÍTICO]`** `SEC-006`, `SEC-028` |
| `rutas_oficiales` | `cabin_routing_service.dart`, `dispatch_central_view.dart` | `L321-336` | Misma empresa o **cualquier doc sin `idEmpresa`** | Misma empresa | Misma empresa o **apropiar doc sin `idEmpresa`** | Admin misma empresa | **`[CRÍTICO]`** `SEC-006` (hijacking de docs legacy y claves sin tenant) |
| **`geocercas`** | `cabin_routing_service.dart:535`, `dispatch_central_view.dart:762` | **SIN REGLA EXPLÍCITA (denegada por defecto)** | Denegado | Denegado | Denegado | Denegado | **`[INFORMATIVO]`** Genera errores `PERMISSION_DENIED` silenciosos en cliente (falla cerrada); o añadir regla multi-tenant o eliminar consulta si no se usa |
| **`gps_monitor`** | `functions/index.js:86` *(solo Admin SDK)* | **SIN REGLA EXPLÍCITA (denegada a clientes)** | Denegado | Denegado | Denegado | Denegado | Sin impacto en Spark; si se activa `syncLiotGps`, asegurar aislamiento por `idEmpresa` |

---

## Tabla Priorizada de Remediación (Sin Aplicar Cambios Todavía)

| Prioridad | IDs | Acción Concreta | Costo / Plan | Bloqueante SaaS |
|---:|---|---|---|---|
| **P0 — Inmediato (Hoy)** | `SEC-009`, `SEC-011` | **Rotar ya** el token Wialon (`3aa34629...`) y el token GitHub (`gho_...`); eliminar `_fallbackToken` de `modogps_service.dart`, purgar `scratch/publish_*.js` y `scratch/check_wialon_geofences.py`; sacar `ziyu_converted.csv` y `functions/node_modules/` de Git; actualizar `.gitignore`. | `$0` | **SÍ** |
| **P0 — Inmediato (Hoy)** | `SEC-001`, `SEC-002`, `SEC-003`, `SEC-004`, `SEC-005`, `SEC-006`, `SEC-007`, `SEC-008`, `SEC-013`, `SEC-024`, `SEC-028` | **Reescritura integral de `firestore.rules` y `storage.rules`:** cerrar auto-creación/auto-escalación de `usuarios`, bloquear `isSuperAdmin`/salarios/comisiones en `update`, exigir `isCreatingForSameEmpresa()` en todos los `update` e `invitaciones.create`, exigir `isActiveUser()`, restringir `app_version` a solo SuperAdmin/CI, bloquear `comisionMontoCalculado`/`tarifaFlete`/`totalKm`/`status` finalizado a choferes en `viajes`, restringir `vehiculos`/`incidencias`/`service_requests`/`mensajes`, restringir lectura de PII/finanzas (`usuarios`, `liquidaciones`, `cotizaciones`, `cierres_mensuales`) a `ADMIN`, añadir límites de tamaño/MIME en `storage.rules` y `.size()` en `firestore.rules`. | `$0` | **SÍ** |
| **P0 — Inmediato (Hoy)** | `SEC-013`, `SEC-014` | **Endurecer canal OTA y firma Android:** eliminar/proteger `exports.publishAppUpdate` en `functions/index.js`, exigir HTTPS + allowlist + `sha256checksum` en `app_update_service.dart` y `scripts/publicar_ota.js`, configurar `release.jks` + `key.properties` en `build.gradle.kts` y `--obfuscate`. | `$0` | **SÍ** |
| **P1 — Corto Plazo (Semana 1)** | `SEC-015`, `SEC-017`, `SEC-024` | **Limpieza total en `signOut()` + corrección de onboarding y PII móvil:** invalidar todos los providers persistentes (`dispatchDraftProvider`, `cotizadorFormProvider`, `ziyuConciliationProvider`, `modoGpsServiceProvider`, etc.), reparar atajo de hidratación en `dispatch_central_view.dart:591`, detener tracking GPS + limpiar `SharedPreferences`/FCM/audios al salir, arreglar `push_notification_service.dart:255`, proteger `/monthly-summary?userId=` y refactorizar consultas de chofer para no leer toda la empresa. | `$0` | **SÍ** |
| **P1 — Corto Plazo (Semana 1)** | `SEC-027`, `SEC-029`, `SEC-031` | **Estabilización anti-Denial of Wallet:** sacar los `snapshots()` fuera de `build()` en `dispatch_central_view.dart` y `clientes_tarifario_view.dart`, añadir `.autoDispose` + `onDispose` a `fleetStreamProvider`, reducir/desactivar `raw_positions` en `GpsHarvestService`, trocear `WriteBatch` ≤400 en `location_service.dart`, añadir `.limit()` a queries históricas y corregir el bucle infinito en `chilean_financial_calculator.dart`. | `$0` | **SÍ** |
| **P1 — Corto Plazo (Semana 1)** | `SEC-018`, `SEC-019`, `SEC-021`, `SEC-022`, `SEC-025` | **Endurecimiento Web, Android y Logs:** agregar cabeceras HTTP (`CSP`, `HSTS`, `X-Frame-Options`, `nosniff`, `Referrer-Policy`) en `firebase.json`, validar whitelist en `window.wialonJsonp` + anti-CSRF `state` en `control_tower_view.dart`, `allowBackup="false"` + `usesCleartextTraffic="false"` en `AndroidManifest.xml`, sanitizar CSV contra Formula Injection, y envolver los 55 `debugPrint` en `kDebugMode` eliminando tokens/PII. | `$0` | **SÍ** *(SEC-018/019)* |
| **P2 — Pre-Comercialización SaaS** | `SEC-001`, `SEC-004`, `SEC-009`, `SEC-010`, `SEC-016`, `SEC-018`, `SEC-026`, `SEC-030` | **Migración a Backend (Cloud Functions / Blaze + App Check):** proxies autenticados para Groq AI (con rate-limit y `max_tokens`) y ModoGPS/Wialon (eliminando JSONP y secretos en cliente), canje de invitaciones server-side (12+ chars + TTL 48h), Custom Claims de `SUPER_ADMIN`, revocación de tokens en despidos, Firebase App Check, restricciones de API keys en Google Cloud y proveedor de ruteo comercial con DPA. | **Requiere Backend / Blaze** | **SÍ** |
| **P3 — Mejoras de Higiene** | `SEC-012`, `SEC-023`, `SEC-032`, `SEC-033`, `SEC-034` | Retirar listados de clientes privados de `assets/`, exigir `https://` + bucket en `AudioVoiceService`, usar `FieldValue.serverTimestamp()`, sanitizar IDs de patente, corregir `viaticos_admin_view.dart` y `onTripFinished` (`functions/index.js:204`), y verificar licencia comercial de Syncfusion. | `$0` | NO |

