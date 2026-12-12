# Auditoría Total v2 — Plan Maestro de Remediación (`HEIRLOG TMS`)

- **Fecha:** 2026-12-12
- **Commit base:** `62e176e` (rama `main`, posterior al cierre de Fases 1–4)
- **Fuentes consolidadas:** `01_auditoria_seguridad.md` (34), `02_auditoria_contable_normativa.md` (41), `03_auditoria_bateria_rendimiento.md` (32), `04_auditoria_logica_inventario.md` (24) → **131 fichas brutas** (**100% trazadas**).
- **Objetivo:** Hoja de ruta operativa, secuenciada y verificable para llevar el producto a estado seguro, auditable y comercializable **primero en Firebase Spark (`$0`)** (`B00`–`B10`) y luego escalar en **Blaze** (`B11`).

---

## 1. Resumen Ejecutivo y Decisiones de Producto Aprobadas

### 1.1 Decisiones Obligatorias del Dueño
1. **Remuneraciones v1 = Pre-Liquidación interna (no nómina legal completa):** corregir comisiones, relevos Web↔APK y doble pago de viáticos; eliminar la opción ilegal `'Imponer sobre Sueldo Base'` y toggles libres sin causal (`CNT-012`, `CNT-013`, `CNT-015`). Rotular UI/PDF de Remuneraciones como **`PRE-LIQUIDACIÓN / ESTIMADOR DE COSTO LABORAL — USO INTERNO (NO REEMPLAZA LIQUIDACIÓN PREVIRED/LRE)`** con Razón Social/RUT del tenant (sin AFC `0.6%` en Plazo Fijo, `CNT-019`) y Cierre Mensual/F29 como **`BORRADOR TRIBUTARIO REFERENCIAL — VALIDAR CON CONTADOR ANTES DE DECLARAR EN SII`**. El motor legal completo (`CNT-014`) pasa a `POSTERGADO v2`.
2. **Modo Chofer Pasivo (100% Web) = Prioridad Alta en v1:** `ARQ-007`, `ARQ-008`, `ARQ-009` y `ARQ-010` entran en `B07` sin romper el flujo activo de la APK.
3. **Firebase = Spark (`$0`) primero, Blaze después:** `B00`–`B10` operan 100% gratis y seguros en Spark. Todo lo que requiera servidor pago (proxies Groq/ModoGPS, Custom Claims, revocación de refresh tokens, canje server-side de invitaciones, trigger FCM `onViajeWrite`, migración `functions/index.js` v2, App Check y ruteo comercial con SLA/DPA) queda consolidado en `B11`.
4. **Identidad comercial definitiva = `HEIRLOG TMS` (`cl.heirlog.tms`):** unificar marca y paquete reemplazando `cl.medlog.bitacora.bitacora`, `"Bitácora TMS"` y `"A new Flutter project."`; leer Razón Social, RUT y logo de cada cliente desde `empresas/{id}` + `configuraciones_empresa/{id}`.

### 1.2 Conteo Verificado F1–F4 y Balance de Deduplicación

| Fase / Informe | `[CRÍTICO]` | `[ALTO]` | `[MEDIO]` | `[BAJO]` | `[INFO]` | Total Bruto |
|---|---:|---:|---:|---:|---:|---:|
| F1 — Seguridad (`SEC-001..034`) *(conteo real de encabezados)* | 17 | 10 | 5 | 2 | 0 | **34** |
| F2 — Contable / Normativa (`CNT-001..041`) | 18 | 15 | 6 | 1 | 1 | **41** |
| F3 — Batería / Rendimiento (`PRF-001..032`) | 14 | 13 | 3 | 1 | 1 | **32** |
| F4 — Arquitectura / Lógica (`ARQ-001..024`) | 8 | 11 | 3 | 1 | 1 | **24** |
| **TOTAL BRUTO** | **57** | **49** | **17** | **5** | **3** | **131** |

- **Deduplicación exacta:** **131 fichas brutas** → **5 fusionadas** (`SEC-011`, `SEC-027`, `SEC-029`, `SEC-031`, `SEC-034`) → **126 fichas únicas**:
  - **Spark v1 (`B00`–`B10`):** **114** fichas únicas activas.
  - **Blaze / Escalado SaaS (`B11`):** **6** fichas únicas activas (`SEC-010`, `SEC-026`, `SEC-030`, `PRF-014`, `PRF-030`, `ARQ-006`) + endurecimiento server-side complementario de `SEC-001/004/009/016/018`.
  - **Postergado v2 / Descartado:** **3** fichas (`CNT-010`, `CNT-014`, `PRF-031`).
  - **Preservar:** **3** fichas (`CNT-041`, `PRF-032`, `ARQ-024`).
  - **Cuadratura:** `114 + 6 + 5 + 3 + 3 = 131 / 131` (**0 omitidas, 0 huérfanas**).

### 1.3 Correcciones y Matices Obligatorios (Erratas Corregidas de F1–F4)
- **Impacto real de `get(/usuarios/$(uid))` en Spark (`PRF-014`):** En `B02` (Spark) se mantiene `get()` en `firestore.rules`. Tras aplicar `B01` y `B08A`, el costo oculto cae de `~207.300 R/día` a **~`40 R/camión/día` + `40 R/Admin/día`**: en 1 camión `~400 R/día` (`0,8%` Spark), en 5 camiones `~1.190 R/día` (`2,4%`), en 10 camiones `~2.380 R/día` (`4,8%`) y en 25 camiones `~5.950 R/día` (`11,9%` de los 50k gratis). Custom Claims pasa a `B11`.
- **Constantes legales (`CNT-004`, `CNT-014`, `CNT-037`):** No fijar IMM, UTM, UF, tasas previsionales ni prórrogas Ley 19.764 como verdad definitiva; modelarlos **100% parametrizables por fecha de vigencia en Firestore** y etiquetar semillas como `[VERIFICAR CON CONTADOR / SII / DT / PREVIRED]`.
- **Erratas corregidas:** `CNT-034` (el estanque Genset queda clavado en **`100% lleno`**, no vacío); `CNT-031` (casos de test RUT Módulo 11 verificados: `76.543.210-3` y `15.123.456-9`); `PRF-030` (estado real de cierre en Firestore = **`'Finalizado'`**, no `'Completado'`).
- **Compuerta legal pre-venta (`SEC-022`/`PRF-028`):** Verificar elegibilidad de licencia Community de `syncfusion_flutter_pdf` o reemplazar el lector PDF de Ziyu antes de vender SaaS.

---

## 2. Protocolo Pre-Vuelo (Checklist Manual del Dueño Antes de `B00`)

- [ ] **1. Redactar datos sensibles en informe F4:** reemplazar en `docs/auditoria_v2/04_auditoria_logica_inventario.md` la SIM GPS (`[REDACTADO]`) e IMEI (`[REDACTADO]`) expuestos al inventariar el archivo `.wlp`.
- [ ] **2. Revocar / rotar credenciales y verificar Functions:**
  - Revocar de inmediato el token OAuth de GitHub (`gho_...` / `[REDACTADO]`) en GitHub → Developer Settings.
  - Planificar rotación del token de producción ModoGPS/Wialon (`[REDACTADO]`) en el momento de ejecutar `B00`.
  - Confirmar en **Firebase Console → Functions** que **NO existen Cloud Functions desplegadas** (para evitar cobros/triggers `onTripFinished` o `syncLiotGps` durante `B00`–`B10`).
- [ ] **3. Congelar línea base y respaldo:**
  - Hacer commit de `docs/auditoria_v2/` (incluyendo este plan maestro).
  - Crear tag de seguridad: `git tag -a v1.1.25-pre-remediacion -m "Estado estable previo a remediacion"`.
  - Exportar respaldo completo de Firestore y guardarlo **cifrado fuera del repositorio** (jamás dentro de `d:\bitacora`).
- [ ] **4. Regla operativa de ejecución (para cada bloque/sub-bloque):**
  - **1 rama Git** por bloque/sub-bloque (`fix/b00-...`, `fix/b01a-...`, etc.) partiendo de `main` actualizado.
  - **1 hilo nuevo (`+`)** en Antigravity por bloque/sub-bloque (evitar contaminación de contexto).
  - **0 cambios fuera de "Archivos permitidos"** del bloque en curso.
  - **Compuerta obligatoria antes de merge/siguiente bloque:** `flutter analyze --no-pub` + `flutter test --no-pub` en verde + prueba manual de la compuerta + commit limpio.

---

## 3. Tabla Maestra de Bloques (`B00` a `B11`)

| Bloque | Nombre | Rama Git | Plan | Hallazgos (IDs) | Dependencias | ¿Requiere Deploy Web / APK / Rules? |
|---|---|---|---|---|---|---|
| **`B00`** | Higiene, Secretos y Código Muerto | `fix/b00-higiene-codigo-muerto` | Spark `$0` | `SEC-009`, `ARQ-019`, `ARQ-020` *(+`SEC-011`)* | Pre-Vuelo | Web + APK *(sin Rules)* |
| **`B01`** *(A/B)* | Contención Spark, Índices, Crash `<1180px` y `GoRouter` | `fix/b01a-spark-urgente` · `fix/b01b-spark-streams` | Spark `$0` | `PRF-007`, `008`, `009`, `010`, `011`, `012`, `015`, `016`, `019` *(+`SEC-027/029/031`)* | `B00` | **Indexes** + Web + APK |
| **`B02`** *(A/B)* | Cliente APK + `firestore/storage.rules` + `signOut` + Headers Web | `fix/b02a-cliente-seguridad` · `fix/b02b-rules-headers` | Spark `$0` | `SEC-001..008`, `015..020`, `024`, `025`, `028`, `033` | `B01` · **`B02A` antes de `B02B`** | **Web + APK primero (`B02A`) → Rules + Hosting (`B02B`)** |
| **`B03`** *(A/B)* | `startDate`, `NumberUtils`, Máquinas de Estado y Relevos | `fix/b03a-datos-estados` · `fix/b03b-flujos-relevos` | Spark `$0` | `CNT-001`, `002`, `006`, `016`, `039`, `SEC-032`, `ARQ-001..005` | `B02` | Migración `startDate` + Web + APK |
| **`B04`** *(A/B)* | Contabilidad F29, IEPD, Cotizador, Viáticos, Pre-Liquidación v1 y RUT | `fix/b04a-tributario-rut` · `fix/b04b-nomina-cotizador` | Spark `$0` | `CNT-003..005`, `007..009`, `011..013`, `015`, `018..025`, `031`, `037`, `SEC-021` | `B03` | Web + APK |
| **`B05`** *(A/B)* | MOP D.S. 158, ISO 6346, Art. 25 bis y Estanque Digital | `fix/b05a-mop-iso-25bis` · `fix/b05b-estanque-jornada` | Spark `$0` | `CNT-017`, `029`, `030`, `032`, `033`, `034`, `035`, `036` | `B03`, `B04A` | Web + APK |
| **`B06`** | Liquidaciones y Conciliación Ziyu | `fix/b06-liquidaciones-ziyu` | Spark `$0` | `CNT-026`, `027`, `028` | `B03`, `B04A` | Web *(+ APK si cambia `tarifaFlete`)* |
| **`B07`** *(A/B)* | Modo Chofer Pasivo (100% Web) | `fix/b07a-pasivo-viajes` · `fix/b07b-pasivo-gastos` | Spark `$0` | `ARQ-007`, `008`, `009`, `010` | `B02`, `B03`, `B05B`, `B06` | Web *(+ Rules si agrega `authUid`/campos)* |
| **`B08`** *(A/B)* | Cabina Offline, Batería 12 h, Impo/Expo y PTT | `fix/b08a-offline-bateria` · `fix/b08b-cabina-ptt` | Spark `$0` | `PRF-001..006`, `025..027`, `ARQ-011..013`, `SEC-023` *(+cliente `ARQ-006`)* | `B02`, `B03`, `B05` | APK + Web (`main.dart` caché) |
| **`B09`** *(A/B)* | Rebranding `HEIRLOG TMS`, `release.jks`, OTA y Onboarding Empresa B | `fix/b09a-marca-firma-ota` · `fix/b09b-onboarding-saas` | Spark `$0` | `ARQ-017`, `018`, `023`, `SEC-012..014`, `022`, `CNT-038`, `PRF-028` | `B02`, `B04A`, `B07`, `B08` | **Web + APK (1 sola reinstalación manual)** + Hosting |
| **`B10`** *(A/B)* | Memoria, GPU, Modo Claro, Arranque y Tests Mínimos | `fix/b10a-memoria-gpu-ux` · `fix/b10b-arq-tests` | Spark `$0` | `PRF-013`, `017`, `018`, `020..024`, `029`, `ARQ-014..016`, `021`, `022`, `CNT-040` *(+`SEC-034`)* | `B07`, `B08`, `B09` | Web + APK |
| **`B11`** | Etapa Blaze y Escalado SaaS | `feat/b11-blaze-saas` | **Blaze (Pago)** | `SEC-010`, `026`, `030`, `PRF-014`, `030`, `ARQ-006` *(+server `SEC-001/004/009/016/018`)* | `B00`–`B10` cerrados | **Cloud Functions v2 + Rules + App Check + Web + APK** |

---

## 4. Fichas Compactas por Bloque (`B00` a `B11`)

### `B00` — Higiene, Secretos y Código Muerto *(1 sesión)*
- **Objetivo:** Eliminar secretos en cliente/workspace, limpiar los 12.731 archivos basura del índice Git y retirar módulos muertos confirmados sin tocar servicios activos.
- **Sub-pasos en orden:**
  1. Rotar token ModoGPS/Wialon y eliminar `_fallbackToken` de `modogps_service.dart` (`SEC-009`).
  2. Reforzar `.gitignore` (`functions/node_modules/`, `android/build/`, `backups/`, `scratch/`, `*.wlp`, `*.xlsx`, `*.csv`, `*.jks`, `*.keystore`, `key.properties`, `docs/audit_raw_blocks.json`), ejecutar `git rm -r --cached` sobre `functions/node_modules/`, `android/build/` y archivos de datos reales en raíz (`ziyu_converted.csv`, planilla de facturación `[REDACTADO].xlsx`, `clientes_limpio_mayusculas.txt`, `distancias_clientes_puertos.xlsx`, `install_n8n_d.ps1`), borrar `scratch/`, el archivo `[REDACTADO].wlp` y `docs/audit_raw_blocks.json`, sacar `backups/` fuera del workspace y mover `docs/` v1 + `PLAN_MAESTRO_BITACORA_TMS.md` a `docs/archive/` (`ARQ-020`, absorbe `SEC-011`).
  3. Eliminar código muerto confirmado (`ARQ-019`): `service_requests_inbox_view.dart`, `service_request_model.dart`, Tab 3 de `admin_dashboard_screen.dart`, `gps_harvest_service.dart`, `shift_start_screen.dart` (+ ruta `/start-shift` en `app_router.dart`), `test/analyze_excel.dart` y los 20+ métodos/símbolos sin consumidores listados en F4. Actualizar `README.md`.
- **Archivos permitidos:** `.gitignore`, `README.md`, `lib/features/admin/domain/services/modogps_service.dart`, `lib/features/admin/presentation/screens/admin_dashboard_screen.dart`, `lib/features/admin/presentation/widgets/control_tower_view.dart` *(solo quitar llamadas a `GpsHarvestService`)*, `lib/core/router/app_router.dart` *(solo quitar `/start-shift`)*, archivos con símbolos muertos puntuales de `ARQ-019`; eliminar `service_requests_inbox_view.dart`, `service_request_model.dart`, `gps_harvest_service.dart`, `shift_start_screen.dart`, `test/analyze_excel.dart`, `scratch/`, datos reales en raíz.
- **Zona intangible:** **NO eliminar** `route_intelligence_service.dart`, `route_comparator_widget.dart` ni `silent_navigator_service.dart`. No tocar `firestore.rules`, lógica contable ni `functions/index.js` todavía.
- **Migración de datos:** No aplica.
- **Compuerta (DoD):** `git ls-files | wc -l` < 350 archivos; 0 tokens/WLP/CSV reales en repo/workspace; `flutter analyze --no-pub` y `flutter test --no-pub` en verde; Web y APK compilan sin Tab 3 ni `/start-shift`.

---

### `B01` — Contención Spark (`$0`), Índices, Crash `<1180px` y `GoRouter` *(Dividir en `B01A` + `B01B`)*
- **Objetivo:** Bajar >98% las lecturas/escrituras de Firestore para operar gratis en Spark, corregir los 2 índices faltantes, el crash `<1180px` y la recreación destructiva de `GoRouter`.
- **División obligatoria:**
  - **`B01A` (`fix/b01a-spark-urgente`):** `PRF-007`, `PRF-008` *(absorbe `SEC-027`)*, `PRF-015`, `PRF-016`, `PRF-019`.
  - **`B01B` (`fix/b01b-spark-streams`):** `PRF-009` *(absorbe `SEC-029` queries)*, `PRF-010`, `PRF-011` *(absorbe `SEC-031` queries)*, `PRF-012`.
- **Sub-pasos en orden:**
  1. *(B01A)* Pasar `DriverDashboardScreen` a `ConsumerStatefulWidget`, mover `checkForUpdate()` a `initState` con TTL 6 h (`PRF-007`).
  2. *(B01A)* Cachear `_cachedHost` (TTL 2 h) en `ModoGpsService`, sacar los 3 streams de `build()` en `dispatch_central_view.dart` y `clientes_tarifario_view.dart` a `StreamProvider.autoDispose`, convertir `fleetStreamProvider` a `.autoDispose` (`PRF-008`).
  3. *(B01A)* Actualizar `firestore.indexes.json`: añadir `(invitaciones: idEmpresa ASC, creadaEn DESC)`, `(viajes: idEmpresa ASC, startDate DESC)` y los 3 índices post-fix (`jornadas`, `viajes` chofer, `incidencias` chofer); eliminar los 3 índices huérfanos (`PRF-015`).
  4. *(B01A)* Corregir `appRouterProvider` con `refreshListenable` + `ref.onDispose`, implementar `==`/`hashCode` en `UserModel` y `.select(idEmpresa)` en `tripRepositoryProvider` (`PRF-016`).
  5. *(B01A)* Corregir `unbounded height` `<1180px` en `dispatch_central_view.dart` y tope `maxDays = 62` en `dispatch_availability_service.dart` (`PRF-019`).
  6. *(B01B)* Reemplazar `allTripsProvider`/`allExpensesProvider` en Tab 0 y APK por consultas acotadas/90 días; cambiar `driverRoadMasterBundleProvider` a `FutureProvider.autoDispose` sin `ref.watch(vehiclesProvider)` (`PRF-009`).
  7. *(B01B)* Esperar `.isLoading`/`.future` en `unclosedCarryover`/`threeMonthsWindow`/`trendProvider`, reutilizar mes actual, mover `_lock_$idEmpresa` a `cierres_locks` y agregar debounce 5 s en `CierreMensualService` (`PRF-010`).
  8. *(B01B)* Memoizar `FutureBuilder` en `viaticos_admin_view`, `monthly_summary_screen`, `kpi_dashboard_view`; quitar `StreamBuilder` en `retro_trip_form_screen`; deduplicar `_ensureOfficialRoutesLoaded`; eliminar segundo `resolveStopGeofence` en `cabin_navigator_screen` (`PRF-011`).
  9. *(B01B)* Agregar `.autoDispose` y `.limit()` a providers de pestaña en `admin_provider.dart` y `trip_provider.dart`; usar `.count()` para badge de viáticos y eliminar 3er stream en `cabin_navigator_screen` (`PRF-012`).
- **Archivos permitidos:** `firestore.indexes.json`, `lib/core/router/app_router.dart`, `lib/core/services/app_update_service.dart`, `lib/features/auth/domain/models/user_model.dart`, `lib/features/admin/domain/services/modogps_service.dart`, `cierre_mensual_service.dart`, `dispatch_availability_service.dart`, `admin_repository.dart`, `infraestructura_repository.dart`, `admin_provider.dart`, `cotizador_provider.dart`, `admin_dashboard_screen.dart`, `dispatch_central_view.dart`, `clientes_tarifario_view.dart`, `control_tower_view.dart`, `kpi_dashboard_view.dart`, `viaticos_admin_view.dart`, `driver_dashboard_screen.dart`, `cabin_navigator_screen.dart`, `monthly_summary_screen.dart`, `trip_provider.dart`, `trip_form_screen.dart`, `retro_trip_form_screen.dart`, `expense_form_screen.dart`.
- **Zona intangible:** No cambiar aún `firestore.rules`, fórmulas contables ni flujos de negocio.
- **Migración de datos:** Desplegar `firestore.indexes.json` (`firebase deploy --only firestore:indexes`) y esperar estado `ENABLED`.
- **Compuerta (DoD):** Abrir Despacho Central a `900px` sin error de layout; editar perfil de usuario no resetea la navegación; 1 apertura de Admin Tab 0 consume <600 lecturas en Firestore Usage; `flutter analyze` + `flutter test` en verde.

---

### `B02` — Seguridad Cliente APK + `firestore.rules` / `storage.rules` / `signOut` / Headers Web *(Dividir en `B02A` + `B02B`)*
- **Objetivo:** Cerrar escalaciones de privilegios, aislamiento multi-tenant, PII Ley 21.719, fraude desde cliente, fugas de sesión y hardening Web a `$0`.
- **DEPENDENCIA CRÍTICA (Obligatoria):** Ejecutar, probar y desplegar **`B02A` (cliente APK/Web)** **ANTES** de desplegar las reglas restrictivas de **`B02B`**; de lo contrario, las consultas multi-usuario actuales de la APK recibirán `PERMISSION_DENIED`.
- **División obligatoria:**
  - **`B02A` (`fix/b02a-cliente-seguridad`):** `SEC-024`, `SEC-015`, `SEC-016`, `SEC-017`, `SEC-025`, `SEC-033` + prefijo `${idEmpresa}_` de `SEC-006` + desacoplo imports `driver/trips → admin_provider` (`ARQ-016` parcial) + `hasError`/`!kIsWeb` (`ARQ-006` parcial).
  - **`B02B` (`fix/b02b-rules-headers`):** `SEC-001..008`, `SEC-018`, `SEC-019`, `SEC-020`, `SEC-028` + regla `app_version` solo `SUPER_ADMIN` (`SEC-013` parcial).
- **Sub-pasos en orden:**
  1. *(B02A)* Refactorizar lecturas multi-usuario de la APK (`monthly_summary_screen.dart`, `trip_provider.dart`, `expense_form_screen.dart`) para consultar únicamente datos del propio `uid` (sin leer `usuarios` de terceros ni `admin_provider.dart`) y forzar `userId = user.uid` para choferes en `/monthly-summary` (`SEC-024`).
  2. *(B02A)* Implementar `signOut()` atómico (Web y APK): limpiar `dispatchDraftProvider`/`tripDraftProvider`, invalidar providers/reiniciar `ProviderScope` al cambiar `uid`, resetear cachés `ModoGpsService`, detener GPS/limpiar `SharedPreferences`, desuscribir FCM, borrar `.m4a` y corregir `ensureHydrated` en `dispatch_central_view.dart` (`SEC-015`).
  3. *(B02A)* Endurecer invitaciones (12+ chars alfanuméricos, `expiresAt` 48 h, `runTransaction`, UI revocar en `conductores_view.dart`, `SEC-016`); cambiar `PushNotificationService` a `.update` condicional, validar `idEmpresa.isNotEmpty` y `hasError` en `app_router.dart`, proteger `stopKeepAlive` con `!kIsWeb`, añadir verificación de email, clave ≥10 chars y `sendPasswordResetEmail` (`SEC-017`).
  4. *(B02A)* Prefijar `rutas_oficiales` con `${idEmpresa}_` y guardar `idEmpresa`/`idChofer` en `incidencias_ruta` (`SEC-006` cliente); crear `AppLogger` con `kDebugMode` purgado de tokens/PII (`SEC-025`); sanitizar ID patente `^[A-Z0-9-]+$`, abortar si `idEmpresa.isEmpty` y mapear errores Auth genéricos (`SEC-033`).
  5. *(B02B)* Reescribir `firestore.rules` (manteniendo `get(/usuarios/$(uid))` en Spark — impacto estimado ~`1.200 R/día` en 25 camiones): cerrar `usuarios.create` y backdoor email (`SEC-001`), lista blanca `usuarios.update` (`SEC-002`), `isCreatingForSameEmpresa()` en todos los `update`/`invitaciones.create`/`empresas.create` (`SEC-003`), `isActiveUser()` (`SEC-004`), restringir `vehiculos`/`incidencias`/`mensajes` (`SEC-005`), aislar `rutas_oficiales`/`incidencias_ruta` (`SEC-006`), bloquear campos financieros/estado cerrado en `viajes` (`SEC-007`) y `update`/`delete`/negativos en `gastos` (`SEC-008`), restringir PII/finanzas a `ADMIN` (`SEC-024`), `app_version` solo `SUPER_ADMIN` (`SEC-013`), y límites `.size()`/`hasOnly` + tope CSV 500 filas/2 MB + `CsvImporterDialog` solo `SUPER_ADMIN` (`SEC-028`).
  6. *(B02B)* Endurecer `storage.rules` (`exists()`, 10 MB, MIME `image|audio|pdf`, `delete` solo `ADMIN`, `isActiveUser`, `SEC-020`), añadir cabeceras HTTP en `firebase.json` (CSP, HSTS, `X-Frame-Options: DENY`, `nosniff`, `Referrer-Policy`, `Permissions-Policy`, `SEC-019`), y asegurar `window.wialonJsonp` con whitelist host + `state` anti-CSRF + `replaceState` + `obscureText` (`SEC-018`).
- **Archivos permitidos:** `firestore.rules`, `storage.rules`, `firebase.json`, `web/index.html`, `lib/core/utils/app_logger.dart` *(nuevo)*, `app_router.dart`, `push_notification_service.dart`, `location_service.dart`, `auth_provider.dart`, `auth_repository.dart`, `user_model.dart`, `invitation_model.dart`, `login_screen.dart`, `register_profile_screen.dart`, `conductores_view.dart`, `dispatch_central_view.dart`, `control_tower_view.dart`, `config_admin_view.dart`, `csv_importer_dialog.dart`, `flota_admin_view.dart`, `create_incidencia_dialog.dart`, `kpi_dashboard_view.dart`, `cabin_routing_service.dart`, `monthly_summary_screen.dart`, `trip_provider.dart`, `trip_draft_provider.dart`, `expense_form_screen.dart`, `modogps_service.dart`.
- **Zona intangible:** No desplegar `functions/index.js` ni activar Custom Claims todavía (`B11`). No alterar cálculos contables.
- **Migración de datos:** Si existen docs `rutas_oficiales` legacy sin `idEmpresa`, migrar/eliminar antes de endurecer su regla. Desplegar primero APK+Web (`B02A`), confirmar uso normal de choferes, y luego `firebase deploy --only firestore:rules,storage,hosting`.
- **Compuerta (DoD):** Chofer bloqueado al leer `liquidaciones`/`cierres_mensuales`/`usuarios` ajenos o editar `comisionMontoCalculado`; chofer desvinculado expulsado; cambio de cuenta Web/APK sin fugas; `curl -I` Hosting confirma HSTS/CSP/`X-Frame-Options`; `flutter analyze` + `flutter test` en verde.

---

### `B03` — `startDate`, `NumberUtils`, Máquinas de Estado y Relevos *(Dividir en `B03A` + `B03B`)*
- **Objetivo:** Reparar la integridad transaccional de los viajes (desaparición de despachos por `Timestamp`, parseo CLP, doble odómetro, hitos, anulaciones, borradores y relevos extremo a extremo).
- **División obligatoria:**
  - **`B03A` (`fix/b03a-datos-estados`):** `CNT-001`, `CNT-002`, `CNT-006`, `CNT-039`, `SEC-032`, `ARQ-004`.
  - **`B03B` (`fix/b03b-flujos-relevos`):** `ARQ-001`, `ARQ-002`, `ARQ-003`, `ARQ-005`, `CNT-016`.
- **Sub-pasos en orden:**
  1. *(B03A)* Unificar tipo de `startDate` en `viajes` (quitar `FieldValue.serverTimestamp()` mixto en `iniciarViajeProgramado()` o migrar toda la colección a `Timestamp` junto con las queries de rango) (`CNT-001`).
  2. *(B03A)* Implementar `TripModel.isRealizadoOperativo` (`isOperativo && {'Finalizado','Liquidada','Facturada','Pagada'}.contains(status)`) y aplicarlo en F29, P&L, comisiones, viáticos, reportes y rankings (`CNT-002`).
  3. *(B03A)* Implementar `NumberUtils.parseClpInt` y `parseClDecimal` con tests unitarios y sustituir todos los `double.tryParse`/`int.tryParse` crudos en formularios (`CNT-006`).
  4. *(B03A)* Definir `enum TripMilestone` único (arreglar salto T1→T2 en `CabinNavigatorScreen`, retroceso `'En Planta / Carga'` y highlight Finalizar, sincronizar `tramos[].estado`, `ARQ-004`); usar `FieldValue.serverTimestamp()` en auditoría/cierres (`SEC-032`) y dejar fuente única atómica de odómetro con `odometerApplied: true` + `kmTramoA`/`kmTramoB` en relevos (`CNT-039` Spark).
  5. *(B03B)* Blindar anulación (`ARQ-001`): `CabinNavigatorScreen` sale con alerta ante `'Cancelado'`/`idChofer != uid`, tarjeta roja `'SERVICIO ANULADO'` en Cabina, `runTransaction` en `endTripWithGuide` exigiendo `status == 'En Ruta'` + `idChofer == uid`, motivo obligatorio en `anularDespacho`.
  6. *(B03B)* Reparar reasignación y relevos `'En Ruta'` (`ARQ-002`): consultar viajes activos del chofer por `idChofer + status == 'En Ruta'`, actualizar `idJornada`/`driverName` y odómetro Tracto A en `registrarRelevoViaje`, medir `kmTramoB` desde `relevoInicioAt` en `EndTripDialog`, mostrar historial `tramosRelevo` en Web.
  7. *(B03B)* Añadir pestaña `"Borradores"` en Despacho Central con `Retomar en Despacho` y `Despachar ahora` (`ARQ-003`); guardar retro-viajes en `'Pendiente_Aprobacion'` con auditoría y fix `Autocomplete` patente (`CNT-016`); cerrar inconsistencias en Viáticos (`$0` abort), Incidencias (`fechaIngresoTaller`/`fechaResolucion`), Liquidaciones (`fechaPago` `Timestamp`) y bloquear edición/anulación sobre viajes `'Liquidada'`/`'Facturada'`/`'Pagada'` (`ARQ-005`).
- **Archivos permitidos:** `lib/core/utils/number_utils.dart`, `chilean_financial_calculator.dart`, `tms_backbone.dart`, `silent_navigator_service.dart`, `trip_model.dart`, `viatico_model.dart`, `liquidacion_model.dart`, `trip_repository.dart`, `admin_repository.dart`, `admin_provider.dart`, `cierre_mensual_service.dart`, `dispatch_central_view.dart`, `kpi_dashboard_view.dart`, `viaticos_admin_view.dart`, `mantenimiento_admin_view.dart`, `conductores_view.dart`, `config_admin_view.dart`, `flota_admin_view.dart`, `fuel_performance_view.dart`, `cotizador_screen.dart`, `driver_dashboard_screen.dart`, `cabin_navigator_screen.dart`, `cabin_routing_service.dart`, `end_trip_dialog.dart`, `monthly_summary_screen.dart`, `expense_form_screen.dart`, `retro_trip_form_screen.dart`.
- **Zona intangible:** No implementar aún F29 avanzado/IEPD (`B04`), MOP (`B05`), Ziyu (`B06`) ni `WebFinalizeTripDialog` (`B07`).
- **Migración de datos (Obligatoria en `B03A`):** Tras confirmar respaldo externo de Pre-Vuelo, correr script idempotente de normalización sobre documentos `viajes` cuyo `startDate` tenga tipo mixto (`Timestamp` vs `String`), verificando conteo antes/después en un mes de prueba.
- **Compuerta (DoD):** 100% viajes despachados aparecen en F29/KPIs; `"150.000"` guarda `150000` y `"10,58"` guarda `10.58`; anular viaje en ruta cierra navegador y no se resucita; relevo A→B aparece en Chofer B y desaparece de A; borrador se despacha; odómetro suma `1 × totalKm`.

---

### `B04` — Contabilidad F29, IEPD, Cotizador, Viáticos, Pre-Liquidación v1 y RUT *(Dividir en `B04A` + `B04B`)*
- **Objetivo:** Cuadrar el motor tributario (borrador F29 referencial), corregir Pre-Liquidación v1 y Cotizador, eliminar doble pago de viáticos, corregir crashes PDF/CSV e incorporar validación RUT Módulo 11.
- **División obligatoria:**
  - **`B04A` (`fix/b04a-tributario-rut`):** `CNT-003`, `CNT-004`, `CNT-005`, `CNT-007`, `CNT-008`, `CNT-031`, `CNT-037`.
  - **`B04B` (`fix/b04b-nomina-cotizador`):** `CNT-009`, `CNT-011`, `CNT-012`, `CNT-013`, `CNT-015`, `CNT-018`, `CNT-019`, `CNT-020`, `CNT-021`, `CNT-022`, `CNT-023`, `CNT-024`, `CNT-025`, `SEC-021`.
- **Sub-pasos en orden:**
  1. *(B04A)* Crear `lib/core/utils/rut_validator.dart` (Módulo 11 + `format`/`canonical`, tests verificados con **`76.543.210-3`** y **`15.123.456-9`**), añadir `rut` a `CompanyModel` y validar en todos los formularios (`CNT-031`).
  2. *(B04A)* Crear parámetros tributarios/laborales **100% parametrizables por fecha de vigencia en Firestore** (semillas marcadas `[VERIFICAR CON CONTADOR / SII / DT / PREVIRED]`); actualizar `TaxIndicatorService` con timeout 6 s, UF + UTM, caché y alerta de desactualización (`CNT-037`).
  3. *(B04A)* Añadir `tipoDocumento` obligatorio (`FACTURA_AFECTA`, `FACTURA_EXENTA`, `BOLETA`, `COMPROBANTE_PEAJE`, `SIN_DOC`), bloquear IVA crédito fuera de `FACTURA_AFECTA`, corregir default `'Seguro'` afecto, `isExento` en `RecurringExpenseModel` y `isExento: true` en peajes (`CNT-003`).
  4. *(B04A)* Corregir tramos Ley 19.764 parametrizables por vigencia (`0 / 31 / 52,5 / 70 / 80%` sin fallback forzado a `80%`, `CNT-004`) y separar régimen `CAMION_PBV_GE_3860` vs `AUXILIAR_GENSET` (Ley 18.502/D.S. 311) vs `<3.860 kg` + campos `iepdFactura`/`customIva` (`CNT-005`).
  5. *(B04A)* Implementar `remanenteUtm` (Art. 27 D.L. 825), corregir los 3 bugs de arrastre y eliminar tope de 6 meses (`CNT-007`); agregar bloqueo inmutable `locked` + snapshots históricos de nómina/tasas + disparadores de recálculo faltantes + transacción idempotente `applyRecurringExpenses` (`CNT-008`).
  6. *(B04B)* Eliminar `'Imponer sobre Sueldo Base'` y toggles libres sin causal (`CNT-012`); centralizar `resolveDriverTripShare` compartido Web↔APK con prorrateo ≤1.0 y recálculo al editar tarifas (`CNT-013`); arreglar rango `±1 día` en viáticos, congelar `montoTotal` y descontar `(-) Viáticos ya pagados` del líquido (`CNT-015`).
  7. *(B04B)* Aplicar **Decisión #1** (`CNT-019`): rotular Remuneraciones UI/PDF como **`PRE-LIQUIDACIÓN / ESTIMADOR DE COSTO LABORAL — USO INTERNO (NO REEMPLAZA LIQUIDACIÓN PREVIRED/LRE)`** y F29 como **`BORRADOR TRIBUTARIO REFERENCIAL — VALIDAR CON CONTADOR ANTES DE DECLARAR EN SII`**; leer Razón Social/RUT del tenant, quitar AFC `0.6%` en Plazo Fijo y añadir firma/RUT a comprobante de viáticos.
  8. *(B04B)* Unificar `_netPricePerLiter` + fórmula diésel del Cotizador (`CNT-009`), cuadrar desglose visual separando flujo IVA, corregir `tarifaMinimaSugerida = costoSinCom / (1 - m - c)` y `cpk` (`CNT-021`); corregir DST (`DateTime(y,m,d+1)`), feriados dinámicos (19-sep-2027/2028+), corte de mes y guarda `endDate < startDate` (`CNT-018`); bloquear edición `totalKm` por chofer en viajes liquidados (`CNT-020`).
  9. *(B04B)* Prorratear nómina al filtrar 1 vehículo y propagar filtro a PDF/CSV (`CNT-022`); unificar Neto vs Bruto en tendencia/PDF/fondo mantenimiento + `topClientsProvider` (`CNT-023`); reparar crash PDF `h['f29Empresa']` + `pw.MultiPage` (`CNT-024`); etiquetar alcance de márgenes (`CNT-025`); redondeo `.round()`, BOM UTF-8 `es_CL`, `-$0` (`CNT-011`) y `sanitizeCsvCell` (`SEC-021`).
- **Archivos permitidos:** `lib/core/utils/rut_validator.dart` *(nuevo)*, `chilean_financial_calculator.dart`, `tms_backbone.dart`, `chilean_holidays.dart`, `pdf_generator.dart`, `file_downloader.dart`, `company_model.dart`, `company_config_model.dart`, `recurring_expense_model.dart`, `cotizacion_model.dart`, `expense_model.dart`, `tax_indicator_service.dart`, `cierre_mensual_service.dart`, `pdf_service.dart`, `admin_repository.dart`, `trip_repository.dart`, `admin_provider.dart`, `cotizador_provider.dart`, `config_admin_view.dart`, `conductores_view.dart`, `remuneraciones_view.dart`, `viaticos_admin_view.dart`, `kpi_dashboard_view.dart`, `monthly_reports_view.dart`, `monthly_report_exporter.dart`, `analytics_view.dart`, `cotizador_screen.dart`, `dispatch_central_view.dart`, `clientes_tarifario_view.dart`, `register_profile_screen.dart`, `monthly_summary_screen.dart`, `viaticos_request_screen.dart`, `viaticos_calendar_picker_modal.dart`, `expense_form_screen.dart`, `end_trip_dialog.dart`.
- **Zona intangible:** **NO implementar** motor legal completo de `CNT-014` ni internacional/honorarios de `CNT-010` (ambos en `POSTERGADO v2`).
- **Migración de datos:** Sembrar documento de parámetros por vigencia en `configuraciones_empresa` manteniendo retrocompatibilidad con campos previos (`remanenteUtm` opcional en cierres antiguos).
- **Compuerta (DoD):** Tests unitarios de RUT (`76.543.210-3`, `15.123.456-9`), F29/boletas/Genset/UTM, relevo 60/40 idéntico Web↔APK, viáticos sin doble pago y Cotizador cuadrado en verde; exportar PDF mensual sin crash y CSV abriendo limpio en Excel `es_CL` sin ejecutar `=1+1`.

---

### `B05` — MOP D.S. 158, ISO 6346, Art. 25 bis y Estanque Digital *(Dividir en `B05A` + `B05B`)*
- **Objetivo:** Blindar control legal de pesos MOP, validación ISO 6346, jornada Art. 25 bis y la precisión real del Estanque Digital de tracto y Genset.
- **División obligatoria:**
  - **`B05A` (`fix/b05a-mop-iso-25bis`):** `CNT-029`, `CNT-030`, `CNT-032`, `CNT-017`.
  - **`B05B` (`fix/b05b-estanque-jornada`):** `CNT-033`, `CNT-034`, `CNT-035`, `CNT-036`.
- **Sub-pasos en orden:**
  1. *(B05A)* En `MopComplianceService`, diferenciar `Peso Neto` vs `VGM`, sumar tara de contenedor (20'/40'/HC/Reefer/Genset) + margen combustible (~0,5 t) y emitir alerta bloqueante si falta `taraKg` (`CNT-029`).
  2. *(B05A)* Añadir soporte `8x4` (`32 t`), ejes `2RS`/`3RS`/`2RS+RD`, aclarar etiqueta `RS+2RD (23 t)`, exigir `>2,40 m` en `RD_2RD`, reemplazar fallbacks permisivos por `'FICHA_INCOMPLETA'` y leer `configuracionesContenedor` (`CNT-030`).
  3. *(B05A)* Permitir categorías ISO `U/J/Z/R` en `ContainerValidator` e invocarlo en Despacho Central, `EndTripDialog` y `TripRepository` (`CNT-032`).
  4. *(B05A)* Corregir consulta de jornadas en Despacho Central (rango del mes + `orderBy('startTime', descending: true)`), modelar conducción/espera/descanso (5 h/2 h/8 h) y bloquear siempre `estadoLaboral != 'activo'` (`CNT-017`).
  5. *(B05B)* Corregir Full Tank en `expense_form_screen.dart`: consultar parciales desde último llenado (`.limit(30)`), agregar lock `_isSubmitting`, calcular `L/h` para Genset, validar `>0` y monotonía de odómetro/horómetro y propagar errores de `updateVehicle` (`CNT-033`).
  6. *(B05B)* Corregir estanque auxiliar/Genset clavado en **`100% lleno`** (`CNT-034`): añadir `tanqueAuxiliarCalibrado`, `ultimoLlenadoFechaAuxiliar` y `ultimoLlenadoHorometroAuxiliar` en `VehicleModel`, usar ventana desde último llenado, aplicar `TmsBackbone.matchesVehicle` y excluir no calibrados de `totalCap`.
  7. *(B05B)* Excluir `destinoCombustible == 'AUXILIAR'` de `km/L` tracto, Road Master Score y Matriz Eficiencia, mostrando `'L/h'` en filas auxiliares (`CNT-035`).
  8. *(B05B)* Bloquear cierre de jornada con viajes `'En Ruta'`, quitar motivo por defecto en km muertos `>50 km`, deduplicar peajes ida/vuelta por sentido/ventana 20 min y categoría de vehículo, y extender bloqueo de ocupación en `SmartUnitSelector` a ramplas (`CNT-036`).
- **Archivos permitidos:** `mop_compliance_service.dart`, `vehicle_spec_catalog.dart`, `axle_schematic_widget.dart`, `container_validator.dart`, `dispatch_availability_service.dart`, `dispatch_central_view.dart`, `vehicle_model.dart`, `fuel_performance_service.dart`, `fuel_performance_view.dart`, `expense_form_screen.dart`, `tms_backbone.dart`, `driver_efficiency_matrix_view.dart`, `monthly_reports_view.dart`, `end_shift_dialog.dart`, `end_trip_dialog.dart`, `smart_unit_selector.dart`, `driver_dashboard_screen.dart`, `driver_profile_screen.dart`, `trip_repository.dart`.
- **Zona intangible:** No añadir todavía carga de combustible Web (`B07B`) ni refactor masivo de `flota_admin_view.dart`.
- **Migración de datos:** Campos nuevos en `vehiculos` (`tanqueAuxiliarCalibrado`, `ultimoLlenadoFechaAuxiliar`, `ultimoLlenadoHorometroAuxiliar`) son aditivos con defaults seguros (`false`/`null`).
- **Compuerta (DoD):** Contenedor 40' Reefer con 28,5 t netas alerta sobrepeso MOP (`49,8 t`); camión `8x4` da `32 t`; Genset con 10% real marca 10% (no 100%); Full Tank con carga intermedia de 200 L calcula `2,50 km/L`; cierre jornada bloqueado si hay viaje `'En Ruta'`.

---

### `B06` — Liquidaciones y Conciliación Ziyu *(1 sesión)*
- **Objetivo:** Blindar el flujo de liquidación contra doble facturación y reparar integralmente el motor de conciliación Ziyu (cruce, signos, patentes, uploader y rendimiento).
- **Sub-pasos en orden:**
  1. Endurecer `AdminRepository.createLiquidacion` (`CNT-026`): exigir `status == 'Finalizado' && liquidacionId == null && idEmpresa == liq.idEmpresa`, correlativo atómico `LIQ-YYYY-NNN` en `contadores/`, chunking ≤450 ops, y prohibir borrar liquidaciones `'facturada'`/`'pagada'` (requerir anulación con folio Nota de Crédito).
  2. Reparar `ZiyuService` y `ZiyuConciliationView` (`CNT-027`): corregir `fileName: null` al abrir (muestra uploader), resolver patente vía `TmsBackbone.findVehicle`, priorizar columna `Neto` sobre `Total`, filtrar `Estado` (`Rechazada`/`No aprobada`), preservar signos negativos `-`, endurecer `isSmartMatch` (sin mutilar `'G'` ni falsos positivos), sumar `extraCostos + sobreEstadia`, agregar conteo y botón de override manual para `warningPlate`, indexar cruce en $O(N+M)$ y envolver `PdfDocument` en `try/finally` (`PRF-023`/`PRF-018` parcial).
  3. Unificar `value`↔`tarifaFlete`, invertir convención a `diferencia = ziyu - bitacora` con signo y colores legibles, corregir los 3 crashes de `liquidaciones_admin_view.dart` (>6 meses, selector vehículo, `substring`) y restringir `FilePicker` a `['xlsx','csv','pdf']` (`CNT-028`).
  4. **Compuerta pre-venta (`SEC-022`/`PRF-028`):** Documentar en el commit si el negocio califica para Syncfusion Community License o registrar reemplazo del parser PDF Ziyu antes de la venta comercial.
- **Archivos permitidos:** `admin_repository.dart`, `liquidacion_model.dart`, `liquidaciones_admin_view.dart`, `ziyu_service.dart`, `ziyu_models.dart`, `ziyu_conciliation_view.dart`, `trip_form_screen.dart` *(solo sync `tarifaFlete`)*, `retro_trip_form_screen.dart` *(solo sync `tarifaFlete`)*.
- **Zona intangible:** No agregar aún el campo `osNumber` manual de `ARQ-010` (entra en `B07A` para mantener cohesión del flujo Modo Chofer Pasivo).
- **Migración de datos:** Inicializar contador `contadores/liquidaciones_${idEmpresa}_$year` al vuelo en la primera transacción.
- **Compuerta (DoD):** Intentar liquidar 2 veces un viaje `'Facturada'` falla controlado; abrir Ziyu muestra uploader de inmediato; archivo con `Neto`+`Total`, 1 OS rechazada y 1 nota de crédito `-120.000` cuadra al peso; `liquidaciones_admin_view` abre un mes de hace 12 meses sin crash.

---

### `B07` — Modo Chofer Pasivo (100% Web — Prioridad Alta v1) *(Dividir en `B07A` + `B07B`)*
- **Objetivo:** Permitir operar el ciclo completo de un camión 100% desde Web sin que el chofer abra jamás la APK, manteniendo 100% intacto el modo activo APK.
- **División obligatoria:**
  - **`B07A` (`fix/b07a-pasivo-viajes`):** `ARQ-007`, `ARQ-008` *(alta chofer pasivo)*, `ARQ-010` + extracción Boy Scout (`ARQ-015`) de `WebFinalizeTripDialog`.
  - **`B07B` (`fix/b07b-pasivo-gastos`):** `ARQ-008` *(viáticos Web)*, `ARQ-009` + extracción Boy Scout (`ARQ-015`) de `WebExpenseFormDialog` y `WebCreateViaticoDialog`.
- **Sub-pasos en orden:**
  1. *(B07A)* Añadir `modoOperacion: 'activo_apk' | 'pasivo_web'` y `authUid: String?` a `UserModel`; agregar botón **"Nuevo Conductor (Modo Pasivo Web)"** + edición nombre/baja + opción futura de vincular a invitación en `ConductoresView` (`ARQ-008`).
  2. *(B07A)* Extraer `WebFinalizeTripDialog` (reutilizando `TripRepository.endTripWithGuide` + botón "Traer KM ModoGPS" + guía/contenedor/OS/peajes/comisión) y agregar menú de ciclo de vida en `Despacho Central` y `KPI Dashboard`: **Iniciar en Ruta**, **Actualizar Hito** y **Finalizar desde Web** (`ARQ-007`).
  3. *(B07A)* Añadir campo `osNumber` y selector editable `billingType` (`OS`/`OT`/`Directo`) en `TripModel`, Despacho, KPI y fila de `ZiyuConciliationView` (acción `"Vincular OS"` con desfase de 2 días); reemplazar bloqueo duro en Despacho por checkbox `"Documentos pendientes (completar al cierre/conciliación)"` (`ARQ-010`).
  4. *(B07B)* Implementar `AdminRepository.createViatico` y `WebCreateViaticoDialog` en `ViaticosAdminView` seleccionando chofer + rango de fechas (`ARQ-008`).
  5. *(B07B)* Extraer `WebExpenseFormDialog` compartido (accesible desde KPI, Rendimiento & Diésel y Despacho Central) con selector de chofer, unidad (incluyendo semirremolques), destino `CAMION`/`AUXILIAR`, `odometer`/`horometroAuxiliar`, `isFullTank` y `tripId` opcional conectado al Estanque Digital; usar ventana 60–90 días en `FuelPerformanceView` (`ARQ-009`).
- **Archivos permitidos:** `user_model.dart`, `trip_model.dart`, `admin_repository.dart`, `trip_repository.dart`, `conductores_view.dart`, `dispatch_central_view.dart`, `kpi_dashboard_view.dart`, `ziyu_conciliation_view.dart`, `viaticos_admin_view.dart`, `fuel_performance_view.dart`, y nuevos widgets extraídos (`lib/features/admin/presentation/widgets/dispatch/web_finalize_trip_dialog.dart`, `web_expense_form_dialog.dart`, `web_create_viatico_dialog.dart`).
- **Zona intangible:** No romper ningún flujo de `lib/features/driver/`. No hacer refactor Big-Bang de los monolitos (solo Boy Scout de los 3 diálogos).
- **Migración de datos:** Campos nuevos (`modoOperacion`, `authUid`, `osNumber`) aditivos con defaults seguros (`'activo_apk'`, `null`, `null`).
- **Compuerta (DoD):** Ciclo end-to-end sin tocar APK: crear chofer pasivo → despachar sin OS → pasar a `'En Ruta'` → cargar diésel tracto + Genset (actualiza Estanque Digital) → registrar viático Web → finalizar con KM ModoGPS → asociar `osNumber` 2 días después → conciliar en Ziyu y ver en Pre-Liquidación.

---

### `B08` — Cabina Offline, Batería 12 h, Impo/Expo y PTT *(Dividir en `B08A` + `B08B`)*
- **Objetivo:** Garantizar operación offline sin bloqueos en carretera, autonomía de batería >16 h en turno de 12 h, consistencia Impo/Expo/Carga General y chat PTT acotado a `$0`.
- **División obligatoria:**
  - **`B08A` (`fix/b08a-offline-bateria`):** `PRF-025`, `PRF-026`, `PRF-001`, `PRF-002`, `PRF-003`, `PRF-005`, `PRF-006`, `PRF-027`.
  - **`B08B` (`fix/b08b-cabina-ptt`):** `ARQ-011`, `ARQ-012`, `ARQ-013`, `PRF-004`, `SEC-023` + parte cliente `$0` de `ARQ-006` + Boy Scout `ARQ-015` en `DriverDashboardScreen`.
- **Sub-pasos en orden:**
  1. *(B08A)* Migrar las 6 escrituras del chofer en `TripRepository` a patrón offline-first (`unawaited`/timeout 3 s + snackbar `"Guardado offline"`), eliminar `Source.server` en `getMonthlyViaticos` y poner timeout 6 s al GPS en cierre (`PRF-025`); habilitar `persistenceEnabled: true` (100 MB) en Web `main.dart`, flush de `pointsBuffer` antes de `stopTracking` y debounce 500 ms + `try/catch` en `trip_draft_provider` (`PRF-026`).
  2. *(B08A)* Eliminar 2° FGS y `enableWakeLock: true` en `LocationService`, pausar GPS tras 5 min detenido (`<3 km/h`), sustituir `prefs.reload()` 10 m por IPC, cancelar `StreamSubscription` y llamar `stopKeepAlive()` al salir (`PRF-001`); arreglar fallback GPS (`high`, 25 m), añadir `WidgetsBindingObserver` + `wakelock_plus` en Navegador, `android:stopWithTask="false"` y asistente OEM (`PRF-002`).
  3. *(B08A)* Apagar subida a `viajes/{id}/puntos` cuando `usaGpsSatelital == true` (o empaquetado 20–30 pts/500 m si `false`); quitar polling Wialon de tarjetas completadas y espaciarlo a 30 s (`PRF-003`); `http.Client` compartido con timeout 10 s, modo mapa 2D `tilt: 0` y `CabinVoiceService` singleton (`PRF-005`); dedup `fcmToken` en `SharedPreferences` + bounding-box 50 m en `RouteLiveMonitor` (`PRF-006`); wrapper HTTP con *exponential backoff* + cola Nominatim 1 req/1,1 s (`PRF-027`).
  4. *(B08B)* Unificar `tipoOperacion` (`importacion`/`exportacion`/`carga_general`) en `TripFormScreen`, `RetroTripFormScreen`, `DispatchCentralView`, `RouteMissionService` y `EndTripDialog` (exigir ISO 6346 + guía en Exportación, ocultar contenedor en Carga General, limpiar inputs ocultos en `_opChip`, `ARQ-011`).
  5. *(B08B)* Guardar `ultimoCambioResumen` y mostrarlo en banner `requiereConfirmacionCambio` (`Programado` y `En Ruta`), y hacer atómico `startShift + iniciarViajeProgramado` con `WriteBatch` (`ARQ-012`); corregir Drawer (`SUPER_ADMIN`, `Salud Camión`, `null null`, Viáticos), eliminar 4 `static` en `DriverDashboardScreen`, aislar `trip_draft_${idEmpresa}_${uid}`, arreglar `ActionChip`, validar permiso antes de animar PTT y separar `previousPhonePos`/`previousSatPos` en `RouteLiveMonitor` (`ARQ-013`).
  6. *(B08B)* **Chequeo previo Storage (`PRF-004`):** confirmar en Firebase Console si el bucket de Firebase Storage está activo en Spark. Aplicar los **arreglos obligatorios a `$0`**: auto-stop grabación 30 s (≤100 KB), `.autoDispose` en `fleetMessagesStreamProvider`, reemplazar `readBy` ($N^2$) por `lastReadAt` en `usuarios/{uid}`, `ref.onDispose(service.dispose)` y borrado de `.m4a` temporales; validar `https://` + allowlist bucket en `AudioVoiceService` (`SEC-023`). Si Storage está activo en Spark, subir binarios PTT a Storage; si requiere Blaze, mantener Base64 ≤100 KB hasta `B11`.
  7. *(B08B)* Implementar parte cliente `$0` de `ARQ-006`: handlers `onDidReceiveNotificationResponse` / `onMessageOpenedApp` / `getInitialMessage` con payload `{route, tripId}`, evitar duplicar notificaciones con bloque `notification` en background y suscribir tópico de avisos post-login (trigger `onViajeWrite` queda en `B11`).
- **Archivos permitidos:** `pubspec.yaml` *(solo `wakelock_plus` si se agrega)*, `android/app/src/main/AndroidManifest.xml` *(`stopWithTask`)*, `lib/main.dart`, `location_service.dart`, `push_notification_service.dart`, `route_live_monitor.dart`, `silent_navigator_service.dart`, `trip_repository.dart`, `trip_draft_provider.dart`, `trip_model.dart`, `trip_form_screen.dart`, `retro_trip_form_screen.dart`, `route_mission_service.dart`, `driver_dashboard_screen.dart`, `cabin_navigator_screen.dart`, `cabin_routing_service.dart`, `cabin_voice_service.dart`, `end_trip_dialog.dart`, `dispatch_central_view.dart`, `wialon_caller_stub.dart`, `modogps_service.dart`, `tax_indicator_service.dart`, `ai_analytic_service.dart`, `fleet_chat_repository.dart`, `audio_voice_service.dart`, `fleet_chat_screen.dart`, `driver_drawer.dart` *(extraído Boy Scout)*.
- **Zona intangible:** No tocar reglas ni `functions/index.js` (`onViajeWrite` va en `B11`). No cambiar `applicationId` ni keystore (`B09A`).
- **Migración de datos:** No aplica (`lastReadAt` aditivo en `usuarios/{uid}`).
- **Compuerta (DoD):** En modo avión, chofer ejecuta las 6 acciones sin spinner colgado y al reconectar sincroniza todo; Viáticos abre offline desde caché; Exportación bloquea cierre sin contenedor ISO+guía; grabación PTT se detiene a los 30 s sin acumular `.m4a`; tap en notificación navega al viaje.

---

### `B09` — Rebranding `HEIRLOG TMS`, `release.jks`, OTA y Onboarding Multi-Tenant *(Dividir en `B09A` + `B09B`)*
- **Objetivo:** Consolidar identidad comercial `HEIRLOG TMS` (`cl.heirlog.tms`), firmar y asegurar el canal OTA en una sola reinstalación, retirar catálogos privados de `assets/` y dejar el onboarding de Empresa B funcional en <10 min.
- **DEPENDENCIA CRÍTICA (Obligatoria):** Ejecutar cambio de `applicationId` (`cl.heirlog.tms`) y migración a keystore `release.jks` (`SEC-014`) **en el mismo bloque/release (`B09A`)** para exigir **una sola reinstalación manual** en los teléfonos existentes.
- **División obligatoria:**
  - **`B09A` (`fix/b09a-marca-firma-ota`):** `ARQ-017` *(marca/paquete/OTA)*, `SEC-014`, `SEC-013`, `SEC-022`, `PRF-028`, `ARQ-023`.
  - **`B09B` (`fix/b09b-onboarding-saas`):** `SEC-012`, `CNT-038`, `ARQ-017` *(catálogos/feature flags)*, `ARQ-018`.
- **Sub-pasos en orden:**
  1. *(B09A)* Unificar identidad **`HEIRLOG TMS`** y paquete **`cl.heirlog.tms`** en `android/app/build.gradle.kts`, `AndroidManifest.xml`, `firebase_options.dart`, `web/index.html`, `web/manifest.json`, `pubspec.yaml`, `main.dart` y `admin_dashboard_screen.dart` (quitando `"Bitácora TMS"` y `"A new Flutter project."`); crear `currentCompanyProvider` leyendo `empresas/{id}` + `configuraciones_empresa/{id}` y retirar botón global OTA de `ConfigAdminView` (`ARQ-017`).
  2. *(B09A)* Generar keystore `release.jks` fuera del repo + `android/key.properties` (ignorado en `.gitignore`), activar `signingConfig` release + `--obfuscate --split-debug-info` (`SEC-014`), activar `isShrinkResources = true` + `--split-per-abi`, eliminar 4 deps muertas (`dartz`, `freezed_annotation`, `json_annotation`, `riverpod_annotation`) y comprimir `bitacora_alert.wav`→`.ogg` (`PRF-028`).
  3. *(B09A)* Endurecer `app_update_service.dart` (exigir `https://`, allowlist dominio oficial y `sha256checksum` obligatorio), quitar URL hardcoded `v1.1.0` de `driver_dashboard_screen.dart` y preparar flujo CI/script con hash SHA-256 (`SEC-013`); endurecer `AndroidManifest.xml` (`allowBackup="false"`, `usesCleartextTraffic="false"`, `network_security_config.xml`, `maxSdkVersion`) y cerrar compuerta licencia Syncfusion (`SEC-022`); usar `PackageInfo` para versión y corregir textos menores (`ARQ-023`).
  4. *(B09B)* Retirar `clientes_limpio_mayusculas.txt`, `clientes_geocercas.csv` y `distancias_clientes.json` privados de `assets/` (`SEC-012`); eliminar `'MEDLOG TRUCK'` y terminales Biobío hardcodeados, añadir alias `'DP WORLD LIRQUÉN'`/`'PUERTO SVTI'` en `DistanceService` devolviendo `null` en destinos desconocidos (`CNT-038`) y activar feature flags por tenant (`integracionZiyuHabilitada`, `modogpsHabilitado`, `iaHabilitada`, `ARQ-017`).
  5. *(B09B)* Onboarding Empresa B <10 min (`ARQ-018`): bootstrap atómico de `empresas/{id}` + `configuraciones_empresa/{id}` en `createAdminProfile`, `SetOptions(merge: true)` en `applyRecurringExpenses`, fallback defaults en `cotizador_provider`/`config_admin_view`/`remuneraciones_view`, empty states con CTA en 7 vistas, desacoplar `CsvImporterDialog` de ModoGPS y agregar checklist "Primeros Pasos (0/4)" en Dashboard.
- **Archivos permitidos:** `pubspec.yaml`, `android/app/build.gradle.kts`, `android/app/src/main/AndroidManifest.xml`, `android/app/src/main/res/xml/network_security_config.xml` *(nuevo)*, `web/index.html`, `web/manifest.json`, `lib/firebase_options.dart`, `lib/main.dart`, `app_update_service.dart`, `company_model.dart`, `company_config_model.dart`, `auth_repository.dart`, `admin_repository.dart`, `admin_provider.dart`, `cotizador_provider.dart`, `admin_dashboard_screen.dart`, `config_admin_view.dart`, `remuneraciones_view.dart`, `cotizador_screen.dart`, `conductores_view.dart`, `fuel_performance_view.dart`, `analytics_view.dart`, `control_tower_view.dart`, `csv_importer_dialog.dart`, `dispatch_central_view.dart`, `kpi_dashboard_view.dart`, `ziyu_conciliation_view.dart`, `liquidaciones_admin_view.dart`, `fleet_announcements_admin_view.dart`, `route_comparator_widget.dart`, `flota_admin_view.dart`, `register_profile_screen.dart`, `driver_dashboard_screen.dart`, `fleet_chat_screen.dart`, `viaticos_request_screen.dart`, `trip_form_screen.dart`, `retro_trip_form_screen.dart`, `distance_service.dart`, `fuzzy_search_service.dart`, `route_mission_service.dart`, `modogps_service.dart`, `pdf_generator.dart`, `pdf_service.dart`, `monthly_report_exporter.dart`, `cotizacion_pdf_service.dart`, `scripts/publicar_ota.js` *(archivar o actualizar con SHA-256)*.
- **Zona intangible:** No activar Cloud Functions ni proxies Blaze (`B11`).
- **Migración de datos:** Reconfigurar `google-services.json` y Firebase app Android para `cl.heirlog.tms`; planificar ventana de reinstalación única del APK firmado con `release.jks` en todos los camiones.
- **Compuerta (DoD):** APK `arm64-v8a` <35 MB firmado con `release.jks` y SHA-256 validado; `bitacora-tms.web.app/assets/...` devuelve 404 para listas privadas de clientes; cuenta nueva "Empresa B" en Valparaíso completa alta y despacha su primer viaje en <10 min sin errores ni marcas ajenas.

---

### `B10` — Memoria, GPU, Modo Claro, Arranque y Tests Mínimos *(Dividir en `B10A` + `B10B`)*
- **Objetivo:** Eliminar fugas de memoria/GPU/jank, reparar Modo Claro y escalado de fuentes, desbloquear arranque offline y cerrar la red de análisis estático y tests de regresión.
- **División obligatoria:**
  - **`B10A` (`fix/b10a-memoria-gpu-ux`):** `PRF-013`, `PRF-017` *(absorbe `SEC-034`)*, `PRF-018`, `PRF-020`, `PRF-021`, `PRF-022`, `PRF-023`, `PRF-024`, `PRF-029`, `ARQ-014`.
  - **`B10B` (`fix/b10b-arq-tests`):** `ARQ-015`, `ARQ-016`, `ARQ-021`, `ARQ-022`, `CNT-040`.
- **Sub-pasos en orden:**
  1. *(B10A)* Liberar los 58 recursos sin `dispose()` y reemplazar los 4 `innerCtrl.addListener` en `Autocomplete` (`PRF-017`); añadir `if (!mounted) return;` en 50+ `await` y limitar los 8 cachés en RAM/disco con LRU/ring buffer (`PRF-018`).
  2. *(B10A)* Migrar `csv_importer_dialog` a `WriteBatch` 450 ops, añadir lock `_isSaving` en diálogos CRUD, deduplicar alertas de vencimientos y quitar migración legacy de `listOfficialRoutes` (`PRF-013`).
  3. *(B10A)* Optimizar GPU y main isolate: quitar root `setState`/60 FPS `moveCamera` en `CabinNavigatorScreen` (`PRF-020`), `RepaintBoundary` + memoizar capas + quitar `2×BoxShadow` 60 FPS en `ControlTowerView` (`PRF-021`), desactivar `BackdropFilter` en `GlassContainer` con opacidad ≥0,85 (`PRF-022`), pre-compilar `RegExp` + `Isolate.run()`/chunks en `fuzzy_search`/Wialon/logo/PDF (`PRF-023`), `horizontalInterval` dinámico + `ListView.builder` + `.select()` (`PRF-024`) y mover `PushNotificationService`/`LocationService` post-frame en `main.dart` (`PRF-029`).
  4. *(B10A)* Aplicar `textScaler.clamp(0.9, 1.25)` en `MaterialApp.builder`, corregir los 15 hotspots de overflow, añadir estados `error:` con reintento en `MonthlySummaryScreen`/`DriverProfileScreen`, corregir puntaje con 0 viajes y migrar colores fijos en 9 vistas a `context.palette` para Modo Claro (`ARQ-014`).
  5. *(B10B)* Cerrar extracciones Boy Scout pendientes en los 6 monolitos y eliminar las 16 llamadas directas `FirebaseFirestore.instance.collection` en presentación (`ARQ-015`); unificar `config_empresas` → `configuraciones_empresa`, promover modelos compartidos a `lib/shared/` y consolidar `SharedMonthSelector`, `SharedVehicleSelector`, `ClpFormatter` y `EditTripDriverDialog` (`ARQ-016`).
  6. *(B10B)* Activar reglas estrictas en `analysis_options.yaml` (`cancel_subscriptions`, `close_sinks`, `use_build_context_synchronously`, `unawaited_futures`, `avoid_print`, `strict-casts`, `ARQ-021`).
  7. *(B10B)* Renombrar tests `bloque_*`/`widget_test.dart` y construir la **Suite Mínima de Regresión** (`ARQ-022` + `CNT-040`): máquina de estados `viajes`, relevos, Impo/Expo/Carga General, Modo Chofer Pasivo, onboarding Empresa B y casos oficiales chilenos SII/DT/MOP/Ziyu/RUT/`NumberUtils`.
- **Archivos permitidos:** `analysis_options.yaml`, `lib/main.dart`, `lib/core/widgets/glass_container.dart`, `app_update_dialog.dart`, `lib/shared/**` *(nuevos)*, vistas/diálogos listados en `PRF-013/017/018/020..024` y `ARQ-014..016`, y `test/**`.
- **Zona intangible:** No activar servicios pagos ni desplegar `functions/` (`B11`).
- **Migración de datos:** Si existen tokens en `config_empresas/{id}`, copiarlos a `configuraciones_empresa/{id}` (o subcolección `integrations/modogps`) antes de retirar `config_empresas`.
- **Compuerta (DoD):** Arranque en frío offline <1,5 s; Modo Claro 100% legible en todas las vistas; celular con fuente `1.4x` sin overflows; `flutter analyze --no-pub` con 0 warnings bajo reglas estrictas y suite completa `flutter test --no-pub` (≥80 tests) en verde.

---

### `B11` — Etapa Blaze y Escalado SaaS *(Requiere Plan Blaze Pago)*
- **Objetivo:** Llevar el SaaS a producción comercial multi-cliente eliminando todo secreto y lógica sensible del cliente, activando notificaciones Push de despacho y blindando costos y cumplimiento legal.
- **Sub-pasos en orden:**
  1. **Migración y limpieza `functions/index.js` a Cloud Functions v2 (`PRF-030`):** migrar sintaxis v1→v2 (`firebase-functions/v2`, región `southamerica-west1` / `us-central1`, `maxInstances`, `memory: "256MiB"`, lazy `axios`); **eliminar** `syncLiotGps`, `publishAppUpdate` sin auth y `onServiceRequestUpdated`; corregir `onTripFinished` para disparar solo en transición a **`'Finalizado'`** con filtro `idEmpresa` e idempotencia `odometerApplied: true` (`CNT-039` server); corregir `dailyDocumentCheck` con `.timeZone("America/Santiago")` y paginación; corregir `onIncidenceCreated` (`vehiclePatente`/`vehicleId`) y `onViaticoUpdated`; añadir suite `jest` / `firebase-functions-test`.
  2. **Trigger FCM `onViajeWrite` (`ARQ-006`):** enviar push automático al chofer afectado ante nuevo `'Programado'`, reasignación (A y B), relevo, edición con `requiereConfirmacionCambio: true` y anulación `'Cancelado'`.
  3. **Proxies server-side de APIs y secretos (`SEC-010`, `SEC-030`, `SEC-009`/`SEC-018` server):** mover Groq AI a Callable Function con rol `ADMIN`, rate-limiting por `idEmpresa` (ej. 30/día), `max_tokens: 800`, truncamiento de historial y defensa anti-Prompt Injection (retirando `secrets/ai_config` del cliente); mover ModoGPS/Wialon a proxy server-side eliminando JSONP (`web/index.html`) y secretos en cliente (`access_type` solo lectura y duración limitada).
  4. **Identidad y seguridad server-side (`PRF-014`, `SEC-001`/`SEC-004`/`SEC-016` server):** emitir **Custom Claims** (`idEmpresa`, `rol`, `isSuperAdmin`) en Firebase Auth y actualizar `firestore.rules`/`storage.rules` para leer `request.auth.token.*` (**0 lecturas por reglas**); añadir Callable de despido (`updateUser({disabled: true})` + `revokeRefreshTokens`) y canje server-side de invitaciones con rate-limit; calcular/validar comisiones y bloqueos de cierre mensual desde backend.
  5. **Blindaje comercial y privacidad (`SEC-026`):** habilitar **Firebase App Check** (Play Integrity Android + reCAPTCHA Enterprise Web), restringir Firebase API keys en Google Cloud (HTTP Referrer + Android SHA-1), migrar de servidores demo OSRM/Nominatim a proveedor comercial/propio con SLA y DPA, y publicar Política de Privacidad Ley 21.719.
- **Archivos permitidos:** `functions/index.js` *(modularizado en `functions/src/**`)*, `functions/package.json`, `functions/test/**`, `firestore.rules`, `storage.rules`, `web/index.html`, `lib/features/admin/domain/services/ai_analytic_service.dart`, `modogps_service.dart`, `wialon_caller_web.dart`, `cabin_routing_service.dart`, `route_mission_service.dart`, `auth_repository.dart`.
- **Zona intangible:** No romper contratos de datos de `B00`–`B10` ni desactivar funcionamiento offline de cabina.
- **Migración de datos:** Script único Admin SDK para poblar Custom Claims (`idEmpresa`, `rol`, `isSuperAdmin`) en todos los usuarios existentes antes de activar reglas basadas en claims; forzar `getIdToken(true)` en primer login post-migración.
- **Compuerta (DoD):** 0 secretos en Firestore legibles por cliente ni en JS/APK; `onViajeWrite` entrega push en <3 s; `onTripFinished` suma odómetro 1 sola vez aislado por `idEmpresa`; `firestore.rules` con 0 lecturas ocultas; App Check activo en modo enforce y alertas de presupuesto Billing configuradas.

---

## 5. `POSTERGADO v2 / DESCARTADO`

| ID / Referencia | Descripción | Motivo de Postergación / Descarte | Cuándo Retomarlo |
|---|---|---|---|
| **`CNT-014`** | Motor legal completo de remuneraciones: Semana Corrida Art. 45 CT, topes imponibles UF, tabla IUSC en UTM, gradualidad Ley 21.735, Isapre en UF, licencias médicas subsidiadas, asignación familiar, APV, finiquitos y *gross-up* algebraico. | **Decisión #1 del dueño:** en v1 Remuneraciones se comercializa como *Pre-Liquidación / Estimador de Costo Laboral* exportable al contador (sin sustituir PreviRed/LRE). | **v2** (al construir módulo de Nómina Legal certificada con contador auditor o integración vía API con software de remuneraciones). |
| **`CNT-010`** | Soporte para transporte internacional exento de IVA (Art. 12 E N°2 D.L. 825 + proporcionalidad Art. 23 N°3), boletas de honorarios con retención F29 (Cód. 151) y desglose IVA de cargos accesorios TAG *(el fix `isExento: true` en peajes sí se ejecuta en `B04A`)*. | No bloquea operación de transporte nacional de carga en v1; exige reglas específicas de proporcionalidad IVA y tabla anual de retención. | **v1.1 / v2** (al incorporar primer cliente con rutas internacionales o pago directo de honorarios). |
| **`PRF-031`** | Migrar `emisorLogoBase64` de `configuraciones_empresa` a Firebase Storage + cachear `AppTheme` `static final` *(doble JSONP se resuelve automáticamente en `B11` al retirar JSONP)*. | Impacto bajo en v1 (un logo optimizado ≤100 KB no rompe Spark) y Storage puede requerir Blaze según configuración del proyecto. | **v2 / junto a `B11`** cuando Storage esté activo con ciclo de vida gestionado. |
| *Sub-tarea `ARQ-020`* | Reescritura del historial Git con `git filter-repo` para purgar commits antiguos con `node_modules` y planillas reales. | En repo privado con un solo dueño, `git rm --cached` + rotación de tokens protege hoy; reescribir historial exige coordinación de clones. | **Obligatorio antes de abrir el repo** a un 2° desarrollador, auditor externo o cliente. |
| *Sub-tarea `PRF-004`* | Migración de binarios PTT Base64 a Firebase Storage con TTL 30 días *(solo si el chequeo previo en `B08B` confirma que Storage no está habilitado en Spark)*. | En Spark `$0`, el tope de 30 s (≤100 KB) + `.autoDispose` + `lastReadAt` elimina el crash y el fan-out $N^2$. | **En `B11`** (o inmediatamente en `B08B` si el bucket Storage ya está activo en Spark). |

---

## 6. Cimientos a Preservar (`CNT-041`, `PRF-032`, `ARQ-024` y Servicios Activos)

No reescribir ni degradar los siguientes aciertos verificados:
- **Normativa y dominio (`CNT-041`):** matemática exacta del dígito verificador ISO 6346 (`container_validator.dart`), separación del IEPD antes de dividir por `1.19` en `TmsBackbone.calculateExpenseTaxBreakdown`, correlativo atómico transaccional de cotizaciones (`admin_repository.dart`), topes base MOP D.S. 158 (45 t y configuraciones `690/692/510/630/590/520/420`), resolución jerárquica de unidad auxiliar Genset en `expense_form_screen.dart` y partición multi-tenant de `DispatchDraftNotifier`.
- **Rendimiento (`PRF-032`):** navegación lazy con `switch` en `AdminDashboardScreen`, splash inline + carga `async` en `web/index.html`, `AppTheme` sin descargas de fuentes en runtime, `shouldRepaint` limpio en `AxleSchematicWidget`, debounce 350 ms con `ref.onDispose` en `DispatchDraftProvider`, chunking `WriteBatch` a 450 ops en `CierreMensualService` y `.limit(35)` en `FleetChatRepository`.
- **Arquitectura y tests base (`ARQ-024`):** `CierreMensualService` + `test/cierre_mensual_service_test.dart` (`FakeFirebaseFirestore` + `fakeAsync`), `SmartUnitSelectorLogic`, `VehicleSpecCatalog`, `DispatchAvailabilityService` y `AdminResponsiveHeader` (16 consumidores).
- **3 módulos activos verificados (PROHIBIDO ELIMINAR en `B00`):**
  1. `lib/features/driver/domain/services/route_intelligence_service.dart` (consumido por `CabinNavigatorScreen`).
  2. `lib/features/admin/presentation/widgets/route_comparator_widget.dart` (consumido por `ControlTowerView`).
  3. `lib/core/services/silent_navigator_service.dart` (consumido por `DriverDashboardScreen`).

---

## 7. Matriz de Deduplicación y Trazabilidad Total (`131 / 131` Fichas)

### 7.1 Fase 1 — Seguridad (`SEC-001` .. `SEC-034` · 34/34)

| ID | Destino | Duplicado o Ref. principal | ID | Destino | Duplicado o Ref. principal |
|---|---|---|---|---|---|
| `SEC-001` | `B02B` | Principal *(Claims en `B11`)* | `SEC-018` | `B02B` | Principal *(proxy sin JSONP en `B11`)* |
| `SEC-002` | `B02B` | Principal | `SEC-019` | `B02B` | Principal |
| `SEC-003` | `B02B` | Principal | `SEC-020` | `B02B` | Principal |
| `SEC-004` | `B02B` | Principal *(revokeTokens en `B11`)* | `SEC-021` | `B04B` | Principal *(CSV junto a `CNT-011`)* |
| `SEC-005` | `B02B` | Principal | `SEC-022` | `B09A` | Principal *(+compuerta Syncfusion)* |
| `SEC-006` | `B02B` | Principal *(prefijo cliente en `B02A`)* | `SEC-023` | `B08B` | Principal *(`liot.cl` en `PRF-030`)* |
| `SEC-007` | `B02B` | Principal *(UI KM en `CNT-020`)* | `SEC-024` | `B02A` | Principal *(rules tras cliente en `B02B`)* |
| `SEC-008` | `B02B` | Principal *(validador UI en `CNT-033`)* | `SEC-025` | `B02A` | Principal |
| `SEC-009` | `B00` | Principal *(proxy server en `B11`)* | `SEC-026` | `B11` | Principal *(ruteo SLA/DPA + App Check)* |
| `SEC-010` | `B11` | Principal *(proxy Groq AI)* | `SEC-027` | **Fusionado** | Duplicado de `PRF-008` (`B01A`) |
| `SEC-011` | **Fusionado** | Duplicado de `ARQ-020` (`B00`) | `SEC-028` | `B02B` | Principal *(PTT en `PRF-004`, CSV `PRF-013`)* |
| `SEC-012` | `B09B` | Principal *(restricción keys en `B11`)* | `SEC-029` | **Fusionado** | Duplicado de `PRF-009` (`B01B`) *(+`PRF-003`/`CNT-018`)* |
| `SEC-013` | `B09A` | Principal *(regla OTA en `B02B`)* | `SEC-030` | `B11` | Principal *(rate-limit Groq AI)* |
| `SEC-014` | `B09A` | Principal *(mismo release `cl.heirlog.tms`)* | `SEC-031` | **Fusionado** | Duplicado de `PRF-011` (`B01B`) *(+`PRF-004`/`PRF-013`)* |
| `SEC-015` | `B02A` | Principal | `SEC-032` | `B03A` | Principal *(`onTripFinished` en `PRF-030`)* |
| `SEC-016` | `B02A` | Principal *(canje server en `B11`)* | `SEC-033` | `B02A` | Principal *(viático `$0` en `ARQ-005`)* |
| `SEC-017` | `B02A` | Principal | `SEC-034` | **Fusionado** | Duplicado de `PRF-017` (`B10A`) *(+`PRF-005`/`CNT-026`)* |

### 7.2 Fase 2 — Contabilidad y Normativa (`CNT-001` .. `CNT-041` · 41/41)

| ID | Destino | Duplicado o Ref. principal | ID | Destino | Duplicado o Ref. principal |
|---|---|---|---|---|---|
| `CNT-001` | `B03A` | Principal *(migración `startDate`)* | `CNT-022` | `B04B` | Principal |
| `CNT-002` | `B03A` | Principal | `CNT-023` | `B04B` | Principal |
| `CNT-003` | `B04A` | Principal *(+peaje `isExento: true`)* | `CNT-024` | `B04B` | Principal |
| `CNT-004` | `B04A` | Principal *(parametrizable por vigencia)* | `CNT-025` | `B04B` | Principal |
| `CNT-005` | `B04A` | Principal | `CNT-026` | `B06` | Principal |
| `CNT-006` | `B03A` | Principal | `CNT-027` | `B06` | Principal |
| `CNT-007` | `B04A` | Principal | `CNT-028` | `B06` | Principal |
| `CNT-008` | `B04A` | Principal | `CNT-029` | `B05A` | Principal |
| `CNT-009` | `B04B` | Principal | `CNT-030` | `B05A` | Principal |
| `CNT-010` | **Postergado v2** | v1.1/v2 *(peaje `isExento` en `B04A`)* | `CNT-031` | `B04A` | Principal *(tests `76.543.210-3`/`15.123.456-9`)* |
| `CNT-011` | `B04B` | Principal | `CNT-032` | `B05A` | Principal |
| `CNT-012` | `B04B` | Principal *(obligatorio v1)* | `CNT-033` | `B05B` | Principal |
| `CNT-013` | `B04B` | Principal *(coordinado con `ARQ-002`)* | `CNT-034` | `B05B` | Principal *(Genset clavado en `100% lleno`)* |
| `CNT-014` | **Postergado v2** | Decisión #1 *(v1 = Pre-Liquidación)* | `CNT-035` | `B05B` | Principal |
| `CNT-015` | `B04B` | Principal | `CNT-036` | `B05B` | Principal |
| `CNT-016` | `B03B` | Principal | `CNT-037` | `B04A` | Principal *(parametrizable por vigencia)* |
| `CNT-017` | `B05A` | Principal | `CNT-038` | `B09B` | Principal |
| `CNT-018` | `B04B` | Principal | `CNT-039` | `B03A` | Principal *(trigger server en `PRF-030`)* |
| `CNT-019` | `B04B` | Principal *(rotulación Decisión #1)* | `CNT-040` | `B10B` | Principal |
| `CNT-020` | `B04B` | Principal | `CNT-041` | **Preservar** | Cimientos contables/normativos |
| `CNT-021` | `B04B` | Principal | — | — | — |

### 7.3 Fase 3 — Batería, Rendimiento y Costos (`PRF-001` .. `PRF-032` · 32/32)

| ID | Destino | Duplicado o Ref. principal | ID | Destino | Duplicado o Ref. principal |
|---|---|---|---|---|---|
| `PRF-001` | `B08A` | Principal | `PRF-017` | `B10A` | Principal *(absorbe `SEC-034`)* |
| `PRF-002` | `B08A` | Principal | `PRF-018` | `B10A` | Principal |
| `PRF-003` | `B08A` | Principal | `PRF-019` | `B01A` | Principal |
| `PRF-004` | `B08B` | Principal *(chequeo bucket Storage)* | `PRF-020` | `B10A` | Principal |
| `PRF-005` | `B08A` | Principal | `PRF-021` | `B10A` | Principal |
| `PRF-006` | `B08A` | Principal | `PRF-022` | `B10A` | Principal |
| `PRF-007` | `B01A` | Principal | `PRF-023` | `B10A` | Principal *(Ziyu $O(N+M)$ adelantado en `B06`)* |
| `PRF-008` | `B01A` | Principal *(absorbe `SEC-027`)* | `PRF-024` | `B10A` | Principal |
| `PRF-009` | `B01B` | Principal *(absorbe `SEC-029`)* | `PRF-025` | `B08A` | Principal |
| `PRF-010` | `B01B` | Principal | `PRF-026` | `B08A` | Principal |
| `PRF-011` | `B01B` | Principal *(absorbe `SEC-031`)* | `PRF-027` | `B08A` | Principal |
| `PRF-012` | `B01B` | Principal | `PRF-028` | `B09A` | Principal *(+compuerta Syncfusion)* |
| `PRF-013` | `B10A` | Principal | `PRF-029` | `B10A` | Principal |
| `PRF-014` | `B11` | Principal *(Spark `get()` evaluado en `B02`)* | `PRF-030` | `B11` | Principal *(estado cierre = `'Finalizado'`)* |
| `PRF-015` | `B01A` | Principal | `PRF-031` | **Postergado v2** | Logo en Storage / `AppTheme` |
| `PRF-016` | `B01A` | Principal | `PRF-032` | **Preservar** | Buenas prácticas de rendimiento |

### 7.4 Fase 4 — Arquitectura, Lógica e Inventario (`ARQ-001` .. `ARQ-024` · 24/24)

| ID | Destino | Duplicado o Ref. principal | ID | Destino | Duplicado o Ref. principal |
|---|---|---|---|---|---|
| `ARQ-001` | `B03B` | Principal | `ARQ-013` | `B08B` | Principal |
| `ARQ-002` | `B03B` | Principal | `ARQ-014` | `B10A` | Principal |
| `ARQ-003` | `B03B` | Principal | `ARQ-015` | `B10B` | Principal *(Boy Scout desde `B07`/`B08`)* |
| `ARQ-004` | `B03A` | Principal | `ARQ-016` | `B10B` | Principal *(corte `driver→admin` en `B02A`)* |
| `ARQ-005` | `B03B` | Principal | `ARQ-017` | `B09A` | Principal *(catálogos/flags en `B09B`)* |
| `ARQ-006` | `B11` | Principal *(`onViajeWrite` Blaze; taps en `B08B`)* | `ARQ-018` | `B09B` | Principal |
| `ARQ-007` | `B07A` | Principal | `ARQ-019` | `B00` | Principal *(preservar 3 servicios activos)* |
| `ARQ-008` | `B07A` | Principal *(viáticos Web en `B07B`)* | `ARQ-020` | `B00` | Principal *(absorbe `SEC-011`)* |
| `ARQ-009` | `B07B` | Principal | `ARQ-021` | `B10B` | Principal *(Functions v2 en `B11`)* |
| `ARQ-010` | `B07A` | Principal | `ARQ-022` | `B10B` | Principal *(borrar `analyze_excel` en `B00`)* |
| `ARQ-011` | `B08B` | Principal | `ARQ-023` | `B09A` | Principal |
| `ARQ-012` | `B08B` | Principal | `ARQ-024` | **Preservar** | Cimientos de arquitectura |

### 7.5 Verificación Numérica Final (`131 / 131`)

| Destino | `SEC` | `CNT` | `PRF` | `ARQ` | Total |
|---|---:|---:|---:|---:|---:|
| **Spark v1 (`B00`–`B10`)** | 26 | 38 | 28 | 22 | **114** |
| **Blaze / Escalado SaaS (`B11`)** | 3 | 0 | 2 | 1 | **6** |
| **Duplicado / Fusionado** | 5 | 0 | 0 | 0 | **5** |
| **Postergado v2 / Descartado** | 0 | 2 | 1 | 0 | **3** |
| **Preservar** | 0 | 1 | 1 | 1 | **3** |
| **TOTAL VERIFICADO** | **34** | **41** | **32** | **24** | **131** |

> **Confirmación de integridad:** **131 / 131 IDs** (`SEC-001..034`, `CNT-001..041`, `PRF-001..032`, `ARQ-001..024`) asignados de forma única, **0 omitidos**, **0 huérfanos**.

