# Auditoría Total v2 — Fase 4 (Final): Arquitectura, Lógica de Negocio, Autonomía Web e Inventario 100%

- **Fecha:** 2026-12-12
- **Alcance:** Auditoría integral de solo lectura sobre el **100% del código activo** (`lib/` 118 archivos, `functions/index.js`, `functions/package.json`, `scripts/publicar_ota.js`, `test/` 12 archivos, `web/index.html`, `web/manifest.json`, `analysis_options.yaml`, `android/app/build.gradle.kts`, `android/app/src/main/AndroidManifest.xml`, `pubspec.yaml`), más inventario completo y verificación en `git ls-files` de `scratch/` (42), `docs/` antiguos (5), `backups/` (15) y archivos sueltos en raíz (8).
- **Cierre de Censo `F4-Lóg`:** **378 / 378 filas (100%)** en `docs/auditoria_v2/00_censo_archivos.md` (**0 casilleros en `[ ]`**).
- **Referencias cruzadas:** No se duplican hallazgos ya fichados en Fase 1 (`SEC-001..034`), Fase 2 (`CNT-001..041`) ni Fase 3 (`PRF-001..032`); cuando un defecto arquitectónico o de flujo interactúa con ellos se indica `Ref:`.
- **Nota de líneas:** Algunos archivos crecieron ligeramente respecto al snapshot inicial de `00_censo_archivos.md` (`dispatch_central_view.dart` 4.341 L, `driver_dashboard_screen.dart` 4.129 L, `control_tower_view.dart` 3.490 L, `flota_admin_view.dart` 2.566 L, `kpi_dashboard_view.dart` 2.241 L, `cabin_navigator_screen.dart` 2.095 L). Todas las citas `archivo:línea` están verificadas sobre el árbol actual en disco.

---

## Vector 1 — Máquinas de Estado y Callejones sin Salida (Extremo a Extremo)

### `ARQ-001` · `[CRÍTICO]` · `FLUJO ROTO` · `Ref: CNT-002`
**Viaje anulado (`'Cancelado'`) sigue navegándose en `CabinNavigatorScreen`, se muestra como `'VIAJE COMPLETADO'` verde en Cabina y puede ser "resucitado" a `'Finalizado'` en `EndTripDialog`**

- **Ubicación exacta:**
  - `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:174-251`
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:1131,1161-1164,1776,2760-2867`
  - `lib/features/driver/presentation/widgets/end_trip_dialog.dart:955-1007`
  - `lib/features/trips/data/repositories/trip_repository.dart:478-483,525,737-756`
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:3328-3383`
  - `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:1902`
- **Qué ocurre hoy:**
  1. Cuando el Admin presiona **Anular Servicio** desde `Despacho Central` (`dispatch_central_view.dart:3367`), llama a `anularDespacho(trip.id)` **sin campo ni parámetro `motivo`** (el campo `motivoCancelacion` nunca se escribe) y escribe `status: 'Cancelado'`, `hitoActual: 'Cancelado'` (`trip_repository.dart:739-740`).
  2. Si el chofer ya tenía ese viaje abierto en `CabinNavigatorScreen`, el listener `_startTripLiveListener` (`cabin_navigator_screen.dart:177-250`) **nunca revisa `trip.status`**. Al detectar que `hitoActual` cambió a `'Cancelado'`, recalcula la ruta y **sigue dando indicaciones por voz de un viaje anulado** (`"Hito: Cancelado"`).
  3. En `DriverDashboardScreen`, `currentShiftTripsProvider` no filtra por estado; `_buildTripCard` (`:1776`) solo pregunta `status == 'En Ruta'` y envía `'Cancelado'` a `_buildCompletedTripCard` (`:2760-2867`), pintando **`'VIAJE COMPLETADO'`** con insignia **verde de éxito** (`:2801-2807`) y botón activo `"EDITAR KM / GUÍA"` (`:2859`). También entra en el conteo de cierre de jornada (`:1131`) y Road Master Score (`driver_profile_screen.dart:472`).
  4. Si el chofer ya tenía abierto `EndTripDialog` (o alcanza a presionar Finalizar), `endTripWithGuide` (`end_trip_dialog.dart:969` → `trip_repository.dart:478,525`) no verifica el `status` actual en Firestore: **sobrescribe `'Cancelado'` con `'Finalizado'`**, suma kilómetros al odómetro del camión y crea gastos de peajes en `/gastos`.
  5. En Web, `kpi_dashboard_view.dart:1902` chequea `t.status != 'En Ruta'` y dispara falsas alertas de "viaje finalizado con 0 KM" para viajes anulados o programados.
- **Impacto en la operación real (5–25 camiones):** Un cliente cancela un retiro de puerto con el camión ya saliendo; el despachador anula el servicio en Web, pero el chofer sigue manejando hacia el puerto guiado por la app, o ve el viaje en verde como "completado", o al cerrarlo revive un flete anulado que luego se cobra erróneamente al cliente y genera comisión/peajes fantasma.
- **Solución recomendada (pragmática):**
  - En `CabinNavigatorScreen._startTripLiveListener`: si `!snap.exists` o `status` es `'Cancelado'`/`'Finalizado'` o `idChofer != currentUid`, detener guía de voz, mostrar alerta modal con el motivo y cerrar el navegador.
  - En `DriverDashboardScreen`: crear tarjeta específica gris/roja `'SERVICIO ANULADO'` sin botón de edición y excluir `'Cancelado'`/`'Borrador'` de conteos de jornada y KPIs.
  - En `TripRepository.endTripWithGuide`: usar `runTransaction` validando `status == 'En Ruta'` y `idChofer == currentUid` antes de cerrar.
  - En `dispatch_central_view.dart`: exigir motivo obligatorio en diálogo de anulación y avisar explícitamente si el viaje ya está `'En Ruta'`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-002` · `[CRÍTICO]` · `FLUJO ROTO` · `Ref: CNT-013`
**Reasignación y Relevo en carretera (`'En Ruta'`) rotos extremo a extremo: Chofer A conserva control del viaje y Chofer B queda 100% ciego**

- **Ubicación exacta:**
  - `lib/features/trips/data/repositories/trip_repository.dart:193-202,430-483,681-686,759-816`
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:3118-3142,3467-3563,3986-3991`
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:190,1276,1941-2017`
  - `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:177-250`
  - `lib/features/driver/presentation/widgets/end_trip_dialog.dart:147-152`
  - `lib/features/driver/presentation/screens/monthly_summary_screen.dart:67-78,118,271-292`
- **Qué ocurre hoy:**
  1. **Escenario B (Reasignar viaje `'En Ruta'` de Chofer A → Chofer B):** `editarDespachoEnVivo` (`trip_repository.dart:681-686`) cambia `idChofer` y `driverName` a Chofer B, pero **deja `idJornada` apuntando a la jornada del Chofer A**. Como `DriverDashboardScreen` carga los viajes activos desde `currentShiftTripsProvider` (`watchShiftTrips`, `:193-202`), que filtra únicamente por `idJornada == shiftId` sin validar `idChofer`, **el viaje nunca desaparece de la pantalla del Chofer A** (puede seguir marcando hitos o finalizarlo) y **nunca aparece en la pantalla del Chofer B** (ni le llega push FCM). *(Solo funciona limpio cuando el viaje aún está `'Programado'`, porque `watchScheduledTrips` sí filtra por `idChofer`.)*
  2. **Escenario C (Relevo en carretera Chofer A → Chofer B):**
     - No existe **ningún botón ni flujo en la APK** para que Chofer A entregue un relevo ni para que Chofer B lo reciba.
     - Al registrarlo desde Web (`_showRelayDialog`, `dispatch_central_view.dart:3536` → `registrarRelevoViaje`, `trip_repository.dart:759-816`), **tampoco actualiza `idJornada` ni `driverName`** (mantiene el nombre del Chofer A), no suma `kmTramoA` al odómetro de Tracto A y no recalcula comisión para el régimen de Chofer B.
     - Chofer A sigue viendo el viaje como `'VIAJE EN CURSO'`, recibe el banner amarillo pensado para Chofer B y puede cerrarlo; **Chofer B queda totalmente ciego**.
     - Incluso si Chofer B llegara a `EndTripDialog` (`:147-152`), el modal pide KM satelitales de Tracto B desde `trip.startDate` y `_commitTripClosure` (`:442`) calcula `kmTramoB = totalKm - kmTramoA`, dejando frecuentemente `kmTramoB = 0`, sumando el 100% de `totalKm` solo a Tracto B (`:481`) y en `monthly_summary_screen.dart:118` sumando el 100% de los KM a ambos choferes.
     - En Web (`dispatch_central_view.dart`), las tarjetas del Cronograma Diario **no muestran historial de `tramosRelevo`** y permiten relevar viajes `'Programado'` aún no iniciados (`:3990`).
- **Impacto en la operación real (5–25 camiones):** En un relevo real por fatiga (Art. 25 bis) o falla mecánica en ruta (ej. Chillán o Ruta 5 Sur), el relevo simplemente **no opera en terreno**: Chofer B no puede ver ni cerrar el viaje en su celular, Chofer A sigue recibiendo alertas de un camión que ya entregó, los odómetros quedan mal y el pago de comisiones se descalabra (`CNT-013`).
- **Solución recomendada (pragmática):**
  - Cambiar la vista de viajes activos del chofer para consultar `where('idChofer', isEqualTo: uid).where('status', isEqualTo: 'En Ruta')` (independiente de `idJornada`), y al relevar/reasignar actualizar `idJornada` a la jornada activa de Chofer B (o `null` hasta que Chofer B tome el relevo) y `driverName`.
  - Actualizar `registrarRelevoViaje` con `runTransaction`: registrar `driverName`, sumar `kmTramoA` a Tracto A, exigir `status == 'En Ruta'` y mostrar el historial de tramos en la tarjeta de Despacho Central.
  - En `EndTripDialog`: si existe `tramosRelevo` activo, solicitar/medir KM desde `relevoInicioAt` (no `trip.startDate`) y sumar solo `kmTramoB` a Tracto B.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-003` · `[CRÍTICO]` · `FLUJO ROTO` · `Ref: CNT-002`
**Borradores guardados en Firestore desde Despacho Central (`asDraft: true`) son un callejón sin salida: se pierden de vista y es imposible despacharlos después**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:1304-1361,1413-1417,2740-2758,3578-3581,3986-3991,4132-4160`
  - `lib/features/trips/data/repositories/trip_repository.dart:581-733`
  - `lib/features/admin/presentation/providers/admin_provider.dart:532-546`
- **Qué ocurre hoy:**
  1. Existen **dos sistemas desconectados** de borrador: el autoguardado local en `SharedPreferences` (`dispatch_draft_provider.dart`, que funciona bien) y el botón **`Guardar Borrador`** (`dispatch_central_view.dart:2751`, `asDraft: true`), que escribe un documento en `viajes` con `status: 'Borrador'` y `hitoActual: 'Borrador'` (`:1324,1337`) y luego limpia el formulario.
  2. **Dónde se ve:** No existe ninguna pestaña, filtro ni bandeja de Borradores en todo el panel Web. Solo aparece mezclado en `Cronograma Diario` si el usuario navega manualmente al día exacto de `_fechaProgramada` y únicamente si cae dentro de una consulta `.limit(150)` **sin `orderBy`** (`:1413-1417`). Con >150 viajes históricos, el borrador desaparece de forma aleatoria.
  3. **Cómo se retoma/despacha:** **NO SE PUEDE.** El único botón de edición en la tarjeta es `'Editar'` (`:4143`), que abre `_showLiveEditDialog` → `editarDespachoEnVivo` (`trip_repository.dart:581-733`), método que **nunca modifica `status` ni `hitoActual`**. Tampoco existe botón `"Cargar en Formulario"` ni `"Despachar a Cabina"`. La única transición de estado posible sobre un `'Borrador'` es **`Anular Servicio`** → `'Cancelado'`.
  4. **Efecto colateral:** `topClientsProvider` y `topRoutesProvider` (`admin_provider.dart:532-546`) suman todos los `monthlyTrips` sin excluir `'Borrador'` ni `'Cancelado'`, inflando rankings comerciales (`CNT-002`).
- **Impacto en la operación real (5–25 camiones):** El despachador prepara 8 viajes del día siguiente como borrador mientras espera confirmación de contenedores o choferes. A la mañana siguiente no tiene dónde listarlos y, aunque encuentre uno en el calendario, **no existe botón para enviarlo al chofer**: tiene que anularlos y volver a digitar los 8 servicios desde cero.
- **Solución recomendada (pragmática):**
  - Añadir pestaña/filtro `"Borradores"` en el panel derecho de `Despacho Central` alimentado por query explícita `where('status', isEqualTo: 'Borrador')`.
  - Agregar dos acciones sobre toda tarjeta `'Borrador'`: **`Retomar en Despacho`** (carga sus datos en el formulario central manteniendo `editingTripId` para actualizar el mismo doc) y **`Despachar ahora`** (valida campos y transiciona `'Borrador'` → `'Programado'` y `hitoActual: 'Asignado'`).
  - Excluir `status == 'Borrador'` y `'Cancelado'` en `topClientsProvider`, `topRoutesProvider` y consultas operativas.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-004` · `[ALTO]` · `FLUJO ROTO`
**Máquina de hitos (`hitoActual`) incoherente y rota en 3 puntos críticos: salto a T2 atascado, bucle de retroceso y botón Finalizar que nunca se activa visualmente**

- **Ubicación exacta:**
  - `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:404-411,723-730,1162-1171`
  - `lib/features/driver/domain/services/cabin_routing_service.dart:856,878-895`
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:2516,2558,2621,2869-2900`
  - `lib/features/trips/data/repositories/trip_repository.dart:173,295,348,512-544,820-877`
  - `lib/core/services/silent_navigator_service.dart:163-201`
- **Qué ocurre hoy:**
  1. **Salto T1 → T2 roto en Navegador:** `_jumpDirectlyToT2()` (`cabin_navigator_screen.dart:1162,1171`) guarda `'En Tránsito a Destino'` y luego llama a su copia local `_isHitoInTramoT2()` (`:723-730`), que solo busca `'ruta a destino'`, `'en destino'`, `'entrega'`, `'finaliz'`, `'retorno'` — **omitiendo `'tránsito a destino'`** (que sí existe en `cabin_routing_service.dart:880`). Resultado: el Navegador queda atrapado en Tramo 1 mandando al chofer de vuelta a la planta de carga.
  2. **Bucle de retroceso al avanzar hito:** Cuando el chofer está dentro de la geocerca del cliente, el Dashboard escribe `'En Planta / Carga'` (`:2558`), y al iniciar viaje programado `TripRepository` escribe `'En Ruta a Origen'` (`:173`). Ninguno coincide con las ramas de `_getNextHito()` (`:2869-2884`), por lo que tocar **Avanzar** retrocede a `'En Tránsito a Carga'` (`:2883`). Además, `'En Tránsito a Destino'` calza con `.contains('destino')` (`:2880`) y salta directo a `'Retorno a Base / Cierre'`, saltándose `'Llegada a Destino (Descarga)'`.
  3. **Botón Finalizar nunca se destaca:** `driver_dashboard_screen.dart:2621` evalúa `hitoActual.contains('en destino')`, lo que **nunca coincide** con `'Llegada a Destino (Descarga)'` generado por `_getNextHito` (`:2879`) ni por el modal (`:2891`).
  4. **Vocabulario caótico de 20+ literales libres:** `startTrip` escribe `'Inicio'` (`:348`), `addIntermediateStopToActiveTrip` sobrescribe `hitoActual` con `'Parada agregada: <texto>'` (`:295`), `SilentNavigatorService` escribe strings interpolados (`'En Ruta a ${nextLeg['destino']}'`, `:182`), `endTripWithGuide` nunca actualiza `hitoActual` ni cierra `tramos[].estado` a `'completado'`, y `registrarHito` nunca avanza `tramos[].estado`.
- **Impacto en la operación real (5–25 camiones):** El chofer presiona "Ir a Destino" en el GPS de cabina y el mapa insiste en devolverlo a la planta donde ya cargó; o toca "Avanzar Hito" y la bitácora retrocede al inicio del viaje, destruyendo la confianza en la app y ensuciando la trazabilidad horaria que exigen clientes portuarios.
- **Solución recomendada (pragmática):**
  - Definir un `enum TripMilestone` único en `trips/domain` (ej. `asignado`, `enRutaOrigen`, `enFaenaCarga`, `enRutaDestino`, `enDestinoDescarga`, `retornoBase`, `finalizado`, `cancelado`) con etiqueta UI separada del código persistido.
  - Eliminar las copias locales `_isHitoInTramoT2`/`_isHitoInFaena` de `cabin_navigator_screen.dart` y delegar 100% a `CabinMissionSegments`.
  - Sincronizar `tramos[].estado` y `hitoActual` en `registrarHito` y `endTripWithGuide`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-005` · `[ALTO]` · `FLUJO ROTO` · `Ref: CNT-002, CNT-027, CNT-039`
**Inconsistencias de estados, transiciones faltantes y corrupción silenciosa en Viáticos, Incidencias, Liquidaciones y Edición en Vivo**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/widgets/viaticos_admin_view.dart:50-51,376-394`
  - `lib/features/trips/domain/models/viatico_model.dart:10,27-28,50` y `functions/index.js:329-340`
  - `lib/features/admin/presentation/widgets/mantenimiento_admin_view.dart:730,781-791` y `functions/index.js:235`
  - `lib/features/admin/data/repositories/admin_repository.dart:371,403,416,421,432-437,509` y `lib/features/admin/domain/models/liquidacion_model.dart:43,54-62`
  - `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart:190`
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:2890-2931,3126-3139,4132`
  - `lib/features/trips/data/repositories/trip_repository.dart:164-190,684,719-723,737-756`
- **Qué ocurre hoy:**
  1. **Viáticos:** `ViaticoModel` y `viaticos_admin_view.dart` solo manejan `'pendiente'` y `'pagado'` (cualquier otro valor desaparece de la UI en `:50-51`), mientras `functions/index.js:329-340` espera `'aprobado'` y `'rechazado'` (inexistentes en la app). Peor aún: `viaticos_admin_view.dart:376-394` captura excepciones al calcular `montoTotal` y **aun así marca el viático como `'pagado'` con `$0`**.
  2. **Incidencias / Taller:** `mantenimiento_admin_view.dart:783,791` cambia el estado a `'En Taller'` y `'Solucionado'` **sin enviar `fechaIngresoTaller` ni `fechaResolucion`**, pese a que `monthly_reports_view.dart:600` y `monthly_report_exporter.dart:266` dependen de `fechaResolucion` para detener el conteo de días de detención del camión. Además `functions/index.js:235` lee `data.vehiculoId` en lugar de `vehicleId`/`vehiclePatente`, notificando siempre `"Vehículo Desconocido"`, y `admin_repository.dart:509` guarda patente en `vehicleId` al convertir a gasto, distinto a `create_incidencia_dialog.dart:672`.
  3. **Liquidaciones y Conciliación:** Mezcla género/casing (`viajes.status`: `'Finalizado'` vs `'Liquidada'`/`'Facturada'`/`'Pagada'`; `liquidaciones.estado`: `'pendiente'`/`'facturada'`/`'pagada'`). `admin_repository.dart:433` escribe `fechaPago` como ISO `String` mientras `LiquidacionModel.toMap()` (`:43`) escribe `Timestamp`. En `ziyu_conciliation_view.dart:190`, los viajes con `ReconciliationStatus.warningPlate` quedan atrapados sin botón de aprobación/override manual y se omiten del resumen (`ziyu_service.dart:520-527`).
  4. **Despacho y edición sin guardas de transición:**
     - `dispatch_central_view.dart:4132` permite abrir **Editar** sobre viajes ya `'Finalizado'`/`'Liquidada'`/`'Facturada'`/`'Pagada'`, destruyendo además comisiones `fijo_tramo` (`:2890,2919-2931`), permitiendo reasignar a choferes `[AUSENTE]` (`:3126-3139`) y saltándose `_queueHistoricalRecalcIfNeeded`.
     - `iniciarViajeProgramado` (`trip_repository.dart:164-190`) no verifica `status == 'Programado'` (puede revivir un viaje anulado) ni inicializa `odometroInicioTramo`/`latInicioTramo`/`lngInicioTramo` (rompiendo `kmTramo1` en `registrarHito:846`).
     - `anularDespacho` (`trip_repository.dart:737`) permite anular viajes ya facturados/pagados sin recalcular cierres.
     - `editarDespachoEnVivo` (`:684,719-723`) escribe un campo huérfano `'driverName'` que `TripModel` no declara y deja `requiereConfirmacionCambio: true` incluso al desasignar (`idChofer == ''`).
- **Impacto en la operación real (5–25 camiones):** Un viático puede quedar pagado en `$0` por un fallo de red; un camión reparado sigue sumando días de taller falsos todo el mes en el reporte gerencial; una edición rápida en Despacho puede corromper un viaje ya facturado; y discrepancias menores de patente en Ziyu bloquean la liquidación del mes sin salida en pantalla.
- **Solución recomendada (pragmática):**
  - Centralizar constantes/enums de estado por entidad y validar transiciones permitidas dentro de los repositorios (`TripRepository` / `AdminRepository`).
  - Abortar `markViaticoPaid` si falla el cálculo de monto (nunca pagar `$0`).
  - Pasar `fechaIngresoTaller`/`fechaResolucion` en `mantenimiento_admin_view.dart:783,791` y corregir `data.vehiclePatente ?? data.vehicleId` en `functions/index.js:235`.
  - Bloquear edición operativa y anulación sobre viajes en estado `'Liquidada'`/`'Facturada'`/`'Pagada'` (permitiendo solo ajustes contables auditados) y añadir acción explícita `"Aprobar con patente distinta"` en `warningPlate`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-006` · `[ALTO]` · `FLUJO ROTO` · `Ref: SEC-015, SEC-017, PRF-016`
**Ceguera de notificaciones Push en eventos críticos de despacho, taps de notificación que no hacen nada y errores de ruteo/cierre de sesión**

- **Ubicación exacta:**
  - `functions/index.js:185-347`
  - `lib/core/services/push_notification_service.dart:22-32,68,122-147,350-359`
  - `lib/core/services/silent_navigator_service.dart:127`
  - `lib/core/router/app_router.dart:38-52,65-71`
  - `lib/features/auth/presentation/providers/auth_provider.dart:56-59` y `lib/core/services/location_service.dart:457-463`
  - `lib/features/chat/presentation/screens/fleet_chat_screen.dart:37-42`
- **Qué ocurre hoy:**
  1. **Sin triggers FCM en `functions/index.js` para el ciclo real de `viajes`:** Solo existe `onServiceRequestUpdated` (para el módulo legacy `service_requests`). Crear un viaje `'Programado'` en Despacho Central, editarlo en vivo, reasignarlo a Chofer B, registrar un relevo o anularlo **no envía ningún Push FCM** — si el chofer tiene el teléfono bloqueado o la app cerrada, jamás se entera.
  2. **Notificaciones duplicadas y taps muertos:** `push_notification_service.dart:68` inicializa `flutter_local_notifications` sin `onDidReceiveNotificationResponse`, y no implementa `onMessageOpenedApp` ni `getInitialMessage()`. Tocar cualquier notificación —incluida la alerta de `SilentNavigatorService:127` *"Toca aquí para confirmar tu llegada"*— no navega ni abre ningún diálogo. En segundo plano, `firebaseMessagingBackgroundHandler` (`:22-32`) vuelve a dibujar mensajes que ya tienen bloque `notification`, duplicándolos en Android.
  3. **Suscripción tardía a avisos masivos:** La suscripción al tópico `empresa_<id>_avisos` ocurre solo dentro de `FleetChatScreen.initState` (`:37-42`); un chofer que nunca abra el chat jamás recibe comunicados masivos por push.
  4. **Ruteo y `signOut` frágiles:**
     - `app_router.dart:38-47` solo verifica `userProfileAsync.isLoading`, no `hasError`: un microcorte de red al cargar el perfil devuelve `value == null` y redirige a un usuario existente a `/register-profile` (donde podría sobrescribir su documento).
     - Al salir de `/register-profile` (`:50-52`), un `ADMIN` en APK es enviado a `/admin` ignorando `kIsWeb`, contradiciendo `:70` (`kIsWeb ? '/admin' : '/driver'`).
     - `AuthService.signOut()` (`auth_provider.dart:56-59`) invoca `await LocationService.stopKeepAlive()` sin `!kIsWeb` ni `try/catch` (riesgo de excepción en Web antes de cerrar sesión) y nunca desuscribe tópicos FCM (`unsubscribeFromCompanyAnnouncements` está sin uso).
- **Impacto en la operación real (5–25 camiones):** El despachador asigna un servicio urgente o cancela una salida a las 06:30 AM y el chofer con la pantalla apagada no recibe aviso; al llegar a planta toca la notificación de llegada y no ocurre nada; en una zona con mala señal, un error de lectura puede sacar al chofer de su turno hacia la pantalla de registro.
- **Solución recomendada (pragmática):**
  - Implementar un único trigger Firestore `onViajeWrite` en `functions/index.js` que envíe FCM al chofer afectado en: nuevo `'Programado'`, cambio de `idChofer` (avisando a A y B), relevo, edición con `requiereConfirmacionCambio: true`, y anulación `'Cancelado'`.
  - Registrar `onDidReceiveNotificationResponse` / `onMessageOpenedApp` con payload `{route, tripId}` y mover la suscripción a avisos al flujo post-login (y desuscribir en `signOut()`).
  - En `app_router.dart`: manejar `userProfileAsync.hasError` con pantalla de reintento (nunca redirigir a `/register-profile`), validar `user.idEmpresa.isNotEmpty` y proteger `stopKeepAlive()` con `!kIsWeb`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

## Vector 2 — Autonomía 100% Web ("Modo Chofer Pasivo" frente a Ziyu)

### `ARQ-007` · `[CRÍTICO]` · `AUTONOMÍA WEB`
**Un viaje despachado desde Web queda atrapado en `'Programado'` si el chofer no abre la APK: faltan acciones Web para pasarlo a `'En Ruta'`, marcar hitos y Finalizarlo**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:1324,2797-3465,3980-4165`
  - `lib/features/admin/presentation/widgets/control_tower_view.dart:1-3490`
  - `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:994-1526`
  - `lib/features/admin/data/repositories/admin_repository.dart:72-94,116-128`
- **Qué ocurre hoy:**
  1. Cuando el Admin crea un servicio en `Despacho Central`, este nace con `status: 'Programado'` (`dispatch_central_view.dart:1324`).
  2. Ni `Despacho Central` (en su tarjeta ni en `_showLiveEditDialog`), ni `Torre de Control` (que es 100% solo lectura de mapa GPS + CRUD de infraestructura vial), ni `KPI Dashboard` (`_showEditTripDialog`) ofrecen botón o selector para:
     - Pasar el viaje de `'Programado'` → `'En Ruta'`.
     - Marcar o avanzar hitos (`hitoActual` / `registrarHito` nunca se invoca en `lib/features/admin/`).
     - **Finalizar el viaje** (`status: 'Finalizado'`) registrando kilómetros reales (manuales o traídos de ModoGPS), odómetro de cierre y comisión calculada.
  3. El único atajo existente (`kpi_dashboard_view.dart:994-1111`, `_showAddTripDialog`) crea un viaje nuevo ya `'Finalizado'`, pero **hardcodea `billingType: 'OT'`** (`:1087`, haciéndolo invisible para Conciliación Ziyu que exige `billingType == 'OS'` en `admin_repository.dart:120`), hardcodea `cargoType: 'Carga General'` (`:1083`), omite rampla/tramo/operación y obliga a duplicar un viaje dejando el despacho original colgado en `'Programado'`.
- **Impacto en la operación real (5–25 camiones):** Si 3 o 4 choferes mayores solo operan la app obligatoria de Ziyu y no tocan la APK de Bitácora, el dueño **no puede completar el ciclo de ninguno de sus viajes desde la oficina**: quedan eternamente en `'Programado'`, no entran a Conciliación Ziyu, no generan comisión de nómina y el odómetro de la flota se desactualiza.
- **Solución recomendada (pragmática):**
  - Añadir un menú de ciclo de vida en cada tarjeta de `Cronograma Diario` (`Despacho Central`) y en `KPI Dashboard`: **`Iniciar en Ruta`** (pide odómetro inicial opcional / lee ModoGPS), **`Actualizar Hito`** y **`Finalizar Viaje desde Web`** (`WebFinalizeTripDialog`).
  - `WebFinalizeTripDialog` reutiliza `TripRepository.endTripWithGuide` (con opción de auto-completar KM desde `ModoGpsService.fetchTripInterval`), permite completar contenedor/guía/OS/sobreestadía/peajes y calcula la comisión + actualización de odómetro con paridad 100% respecto a la APK.
  - Agregar flag por conductor `modoOperacion: 'activo_apk' | 'pasivo_web'` para que la UI destaque controles rápidos de despacho/cierre web en choferes pasivos sin interferir con quienes sí usan la APK.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-008` · `[CRÍTICO]` · `AUTONOMÍA WEB`
**Imposible dar de alta choferes pasivos (sin APK/cuenta Auth) ni emitir viáticos a su nombre desde Web**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/widgets/conductores_view.dart:169-176,473-1037`
  - `lib/features/admin/presentation/widgets/viaticos_admin_view.dart:15-47,416`
  - `lib/features/admin/data/repositories/admin_repository.dart:296-334`
  - `lib/features/admin/presentation/widgets/remuneraciones_view.dart:77-84`
- **Qué ocurre hoy:**
  1. **Alta de choferes (`conductores_view.dart`):** La única vía para incorporar un conductor es `_generarCodigo()` (`:169-176,473-485`), que exige que el chofer instale la APK, cree una cuenta Firebase Auth y canjee el código. **No existe botón `"Nuevo Conductor (Solo Web / Sin App)"`**, y el formulario de edición tampoco permite editar `nombre`, `email` ni desactivar/desvincular al chofer.
  2. **Creación de viáticos (`viaticos_admin_view.dart` + `admin_repository.dart`):** `AdminRepository` solo tiene `watchAllViaticos`, `markViaticoPaid`, `deleteViatico` y `getTripsForViatico` (`:296-334`) — **no existe `createViatico()`**. La pantalla Web (`:31,416`) asume que el chofer siempre envía su rendición desde el celular. Consecuencia directa: en `remuneraciones_view.dart:77-84`, todo chofer pasivo aparece con `$0` en viáticos.
- **Impacto en la operación real (5–25 camiones):** En una flota real chilena donde 40% de los conductores mayores se rehúsa a usar una segunda app, el dueño queda bloqueado en el minuto 1: ni siquiera puede crear la ficha del conductor en su sistema (a menos que se invente correos falsos y se registre él mismo en otro teléfono), y nunca puede emitirle viáticos desde oficina.
- **Solución recomendada (pragmática):**
  - En `ConductoresView` + `AdminRepository`: añadir botón **`Crear Conductor (Modo Pasivo)`** que cree el documento `usuarios/{uuid}` con `rol: 'CHOFER'`, `modoOperacion: 'pasivo_web'`, `authUid: null`, y permita vincularlo después a una invitación si algún día decide usar la APK. Añadir edición de nombre y toggle `activo/inactivo`.
  - En `ViaticosAdminView` + `AdminRepository`: agregar **`Registrar Viático desde Web`** seleccionando chofer + rango de fechas (reutilizando el cálculo automático de días/viajes ya existente) y opción de dejarlo `'pendiente'` o `'pagado'` al instante.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-009` · `[ALTO]` · `AUTONOMÍA WEB` · `Ref: CNT-005, CNT-034`
**Carga de combustible (tracto y Genset) y gastos de viaje desde Web incompleta, sin vínculo a chofer/viaje y desconectada del Estanque Digital**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:33,876-992,1528-1666`
  - `lib/features/admin/presentation/widgets/fuel_performance_view.dart:25,555,823,1063`
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:1316-1346,2620-2656`
- **Qué ocurre hoy:**
  1. `FuelPerformanceView` (`:555,823`) **no permite registrar cargas de combustible** (solo calibrar tanque sin crear gasto); su propia UI dice *"El chofer puede ingresar este dato al cargar combustible"*. Además depende de `monthlyExpensesProvider` (`:25`) sin tener selector de mes propio.
  2. El único modal Web de gastos (`kpi_dashboard_view.dart:876-992,1528-1666`) tiene 5 vacíos críticos para operar sin APK:
     - Hardcodea `idChofer: profile?.uid ?? 'ADMIN'` e `idJornada: 'ADMIN'` (`:983`) — imposible atribuir el consumo al chofer real (rompe Matriz de Eficiencia y Road Master Score).
     - **Omite todos los campos de telemetría diésel:** no tiene selector `destinoCombustible` (`CAMION` vs `AUXILIAR`/Genset), ni `odometer`, ni `horometroAuxiliar`, ni switch `isFullTank`, ni `onboardComputerL100km`.
     - Filtra `vehicles` a `.where((v) => v.isTractocamion)` (`:33`), por lo que **los semirremolques con Genset/Reefer ni siquiera aparecen en el selector de vehículos**.
     - El selector de `tripId` está bloqueado detrás de `if (type.toLowerCase() == 'peaje')` (`:958,1620`), impidiendo asociar combustible o gastos varios a un viaje, y el filtro `t.vehicleId == selectedVehicle` (`:959`) no normaliza patentes vs IDs.
  3. En `dispatch_central_view.dart:2620-2656`, las horas Genset solo se estiman en la tarjeta visual de rentabilidad: nunca se guardan en `viajes` ni crean un gasto auxiliar.
- **Impacto en la operación real (5–25 camiones):** Si el administrador carga facturas Copec/Enex/Shell o boletas de Genset desde la oficina para sus choferes pasivos, el Estanque Digital nunca se calibra, el rendimiento km/L y L/h queda en cero, el consumo no se asigna al conductor y los peajes/diésel de semirremolques no cuadran por viaje.
- **Solución recomendada (pragmática):**
  - Extraer un modal compartido `WebExpenseFormDialog` (accesible desde `KPI Dashboard`, `Rendimiento & Diésel` y tarjetas de `Despacho Central`) que soporte: selector de **chofer** (opcional), selector de **unidad incluyendo semirremolques**, destino `CAMION` vs `AUXILIAR/Genset`, `odometer`/`horometroAuxiliar`, `isFullTank`, y vínculo opcional a `tripId` para cualquier tipo de gasto (normalizando patente/ID).
  - En `FuelPerformanceView`: usar ventana móvil de últimos 60–90 días (o selector propio) en vez de `monthlyExpensesProvider` sin control.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-010` · `[ALTO]` · `AUTONOMÍA WEB` · `Ref: CNT-027`
**Imposible asociar/corregir el N° de OS de Ziyu con 2 días de desfase desde Web y bloqueo rígido de despacho sin contenedor/guía previo**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:1293-1298,1333,3270-3426`
  - `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:1087,1113-1526`
  - `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart:90,190,439`
  - `lib/features/admin/presentation/widgets/liquidaciones_admin_view.dart:1-496`
  - `lib/features/trips/domain/models/trip_model.dart:1-370`
- **Qué ocurre hoy:**
  1. `TripModel` **ni siquiera posee un campo `osNumber`** (solo `billingType: 'OS'|'OT'`, `containerNumber` y `guideNumber`). Ni `Despacho Central`, ni `KPI Dashboard`, ni `Conciliación Ziyu`, ni `Liquidaciones` permiten escribir/asociar un N° de OS manualmente a un viaje finalizado 2 días después, ni cambiar `billingType` de `'OT'` a `'OS'`.
  2. Si un viaje se creó en `KPI Dashboard`, nace como `'OT'` (`:1087`) y queda **invisible para Conciliación Ziyu**; si nació en `Despacho Central` sin contenedor/guía, queda en `onlyInBitacora` con clave `'Sin ID'` sin botón de edición/enlace manual.
  3. En `Despacho Central`, `_canDispatch` (`:1293-1298`) **bloquea despachar Importación** si no se tiene el contenedor ISO 6346 y la guía al momento de crear el servicio, y **bloquea Carga General** sin guía — obligando a inventar datos ficticios si el camión sale temprano y el documento llega más tarde.
  4. Al abrir `ZiyuConciliationView`, `initState` ejecuta `setResults('', ...)` (`:90`), lo que falla la condición `state.fileName == null` (`:439`) y **oculta el botón de subir Excel/PDF Ziyu** hasta presionar `"Nueva Conciliación"` (`CNT-027`).
- **Impacto en la operación real (5–25 camiones):** En la operación real portuaria (Medlog/Ziyu y otros mandantes), la OS se emite con 24–72 horas de retraso respecto a la fecha del flete. Hoy el dueño no tiene dónde pegar el N° de OS recibido después, no puede corregir un viaje mal marcado como OT y ni siquiera ve el cargador de archivos al abrir Ziyu.
- **Solución recomendada (pragmática):**
  - Agregar campo opcional `osNumber` (o `referenciaMandante`) y selector editable `billingType` (`OS` / `OT` / `Directo`) en `TripModel`, `_showLiveEditDialog`, `_showEditTripDialog` y en la fila de `ZiyuConciliationView` (acción `"Vincular OS / Editar datos"`).
  - Permitir despachar Importación/Carga General con checkbox explícito `"Documentos pendientes (completar después)"` en lugar de bloqueo duro, exigiendo los documentos al momento de **finalizar o conciliar**.
  - Corregir `ziyu_conciliation_view.dart:90,439` (`state.fileName == null || state.fileName!.isEmpty`).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

## Vector 3 — Flujos Reales de Cabina y UX Defensiva

### `ARQ-011` · `[ALTO]` · `UX CABINA` · `Ref: CNT-032`
**Flujos divergentes y rotos para `Importación`, `Exportación` y `Carga General` entre Despacho Web, Creación Manual APK, Navegador y `EndTripDialog`**

- **Ubicación exacta:**
  - `lib/features/trips/presentation/screens/trip_form_screen.dart:21-30,60,257-291,1044`
  - `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:105,563`
  - `lib/features/trips/domain/services/route_mission_service.dart:248-322`
  - `lib/features/driver/presentation/widgets/end_trip_dialog.dart:876-907`
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:1327-1328,1979-2006,3019-3030,3270-3288,4259`
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:419-428,2020-2069`
- **Qué ocurre hoy:**
  1. **Creación manual en APK (`TripFormScreen` / `RetroTripFormScreen`):** No existe selector `tipoOperacion` (`importacion` | `exportacion` | `carga_general`). Todo viaje manual hereda el default `'importacion'` (`trip_model.dart:163`), incluso si el chofer eligió `CargoType.suelta` ("Carga Suelta / Sin Contenedor"). Además, `TripFormScreen:1044` exige contenedor ISO 6346 al iniciar viajes `completo`/`porteo`, impidiendo crear una **Exportación** manual donde el contenedor se asigna en depósito/planta.
  2. **Generación de tramos (`RouteMissionService.buildMissionLegs`):** Ignora `tipoOperacion` y siempre arma Tramo 1 = `'posicionamiento_vacio'` (`Origen → Cliente`) y Tramo Final = `'cargado'` (`Cliente → Puerto/Descarga`). Eso modela **solo Exportación**, invirtiendo el flujo físico real de **Importación** (Retiro lleno en Puerto → Descarga en Cliente → Devolución vacío en Depósito) y **Carga General**.
  3. **Bypass en `EndTripDialog` (`:876-907`):** En una Exportación despachada desde Web, el Dashboard muestra un banner ámbar pidiendo Contenedor ISO 6346 + Guía (con validador estricto), pero si el chofer toca **Finalizar** directamente, `EndTripDialog` presenta ambos campos como **`(opcional)` y sin validador alguno**, permitiendo cerrar la Exportación sin contenedor ni guía. Al revés, en **Carga General** muestra el campo `'Nº Contenedor Asignado (opcional)'` porque `containerNumber` está vacío.
  4. **Datos fantasma en Despacho Central:** Cambiar de chip `_opChip` (`importacion` → `exportacion` o `carga_general`, `:4259`) oculta los campos pero **no limpia `_containerCtrl` ni `_guideCtrl`**, escribiendo en Firestore valores ocultos residuales (`:1327-1328`). En `_showLiveEditDialog` (`:3019,3270`) se muestran ambos campos sin ninguna validación de tipo de operación.
- **Impacto en la operación real (5–25 camiones):** Un viaje de Exportación se cierra sin N° de contenedor ni guía y después no se puede facturar ni conciliar con Ziyu; una Importación muestra tramos invertidos en cabina ("Posicionamiento vacío a planta" cuando va con contenedor lleno desde puerto); y un viaje de Carga General arrastra contenedores basura de un despacho anterior.
- **Solución recomendada (pragmática):**
  - Unificar `tipoOperacion` (`importacion` | `exportacion` | `carga_general`) como ciudadano de primera clase en `TripFormScreen`, `RetroTripFormScreen`, `DispatchCentralView`, `RouteMissionService.buildMissionLegs` y `EndTripDialog`.
  - En `EndTripDialog`: exigir Contenedor ISO 6346 + Guía cuando `tipoOperacion == 'exportacion'` (y guía en `importacion`/`carga_general`), y ocultar totalmente el campo Contenedor en `carga_general`.
  - Limpiar `_containerCtrl`/`_guideCtrl` al cambiar de chip en `DispatchCentralView._opChip`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-012` · `[ALTO]` · `UX CABINA`
**Confirmación de cambios en ruta (`requiereConfirmacionCambio`) ciega y bypasseable + flujo no atómico en `Iniciar Jornada y Tomar Servicio`**

- **Ubicación exacta:**
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:430-623,1941-2017,2555,2657,2685,3722-3960`
  - `lib/features/trips/data/repositories/trip_repository.dart:581-723,880-889`
- **Qué ocurre hoy:**
  1. **`requiereConfirmacionCambio`:**
     - **¿Aparece el banner?** Sí en tarjetas `'En Ruta'` (`:1941-2017`), pero **NO aparece en tarjetas `'Programado'`** (`:430-623`), por lo que si el Admin modifica un viaje agendado el chofer no tiene botón de confirmación hasta que lo inicia.
     - **¿Muestra QUÉ cambió exactamente?** **NO.** `editarDespachoEnVivo` solo pone el booleano `requiereConfirmacionCambio: true`; la UI muestra siempre el texto genérico fijo (`:1980`): *"Se modificaron datos del viaje (horario, paradas, unidad o relevo)..."*. El chofer debe adivinar si cambió el horario, el destino, el contenedor o la rampla.
     - **¿Se puede saltar o trabar?** Sí: **Avanzar Hito** (`:2555`), **Navegar** (`:2685`) y **Finalizar** (`:2657`) funcionan sin exigir confirmación previa. Además el botón confirmar (`:1993-2004`) no tiene `try/catch` ni lock anti doble-tap, y la alerta sonora se dispara dentro de un `Builder` en `build()` (`:1942-1950`).
  2. **`Iniciar Jornada y Tomar Servicio` desde `Jornada Cerrada` (`:575-576,3722-3960`):**
     - Si el usuario **cancela** el modal, es seguro (no escribe nada en Firestore y el servicio sigue `'Programado'`).
     - Al confirmar, ejecuta `repo.startShift(shift)` (`:3915`) y `repo.iniciarViajeProgramado(...)` (`:3917`) como **dos escrituras separadas no atómicas**: si falla la segunda (corte 4G o anulación concurrente), la jornada queda `'Activa'` pero el viaje queda colgado en `'Programado'` sin cerrar el modal.
     - Error de unidad sugerida: `:3741` preselecciona `tripToActivate?.vehicleId ?? user.patenteAsignada`, pero `:3830` pasa `habitualPlate: user.patenteAsignada` a `SmartUnitSelector`, desordenando/marcando otra patente cuando Despacho asignó un camión distinto al habitual. El modal además no muestra qué servicio se va a activar.
- **Impacto en la operación real (5–25 camiones):** El despachador cambia el destino de descarga o la rampla a último minuto; el chofer ve una franja amarilla genérica, no sabe qué cambió, aprieta "Navegar" de largo y termina yendo al destino equivocado. Al abrir turno con servicio asignado en zona de señal débil, la app abre el turno pero deja el viaje sin iniciar.
- **Solución recomendada (pragmática):**
  - Guardar en `viajes` un campo `ultimoCambioResumen` (lista corta de campos modificados ej. `['Destino: A → B', 'Rampla: XX-11 → YY-22']`) y renderizarlo dentro del banner en tarjetas `'Programado'` y `'En Ruta'`, con lock `_isConfirming` y `try/catch`.
  - Ejecutar `startShift` + `iniciarViajeProgramado` en un único `WriteBatch` atómico, pasar `tripToActivate?.vehicleId ?? user.patenteAsignada` a `SmartUnitSelector` y mostrar un resumen compacto del viaje en la cabecera del modal.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### `ARQ-013` · `[MEDIO]` · `UX CABINA` · `Ref: SEC-015, PRF-004, PRF-026`
**Defectos operativos en `Drawer` de cabina, fuga de estado entre choferes en celulares compartidos y pérdida silenciosa de datos en formularios/GPS**

- **Ubicación exacta:**
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:101-104,358,689,712,835,879,958-971,1074-1078,1628`
  - `lib/features/trips/presentation/providers/trip_draft_provider.dart:60-74`
  - `lib/features/trips/presentation/screens/trip_form_screen.dart:207-209,908-911`
  - `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:121,318-350`
  - `lib/features/chat/presentation/screens/fleet_chat_screen.dart:513-517`
  - `lib/core/services/location_service.dart:221-223,426`
  - `lib/core/utils/route_live_monitor.dart:68,71,227-239`
- **Qué ocurre hoy:**
  1. **Menú lateral (`Drawer`) de cabina:**
     - `Salud del Camión` (`:879` → `:1628`) hace `if (activeShift == null) return;` **sin ningún aviso** (el botón parece muerto cuando la jornada está cerrada).
     - `Volver a Administración` (`:689,958-971`) verifica solo `user?.rol == 'ADMIN'`, **excluyendo a `SUPER_ADMIN`**, pese a que `app_router.dart:65-70` manda a `SUPER_ADMIN` a `/driver` en APK — dejándolo atrapado sin botón de retorno.
     - Cabecera del Drawer (`:712`) interpola `'${matched.marca} ${matched.modelo}'` sin `?? ''` (puede mostrar `"null null"`).
     - `Rendición de Viáticos` (`:835`) entra libremente con jornada cerrada, contradiciendo el texto del centro de pantalla (`:358`) que afirma *"Para registrar viajes o viáticos, debes iniciar tu día de trabajo"*.
  2. **Fuga de estado entre conductores en teléfono compartido:** Los 4 campos `static` de `DriverDashboardScreen` (`:101-104`: `_scheduledTripsInitialized`, `_knownScheduledTripIds`, etc.) no se limpian en `signOut()`, y `trip_draft_provider.dart:60` usa una clave global `'trip_draft'` (sin `idEmpresa`/`uid`) más una condición de carrera en `build()` (`:63-74`) donde `_loadFromPrefs()` corre sin `await` y es pisado al abrir `TripFormScreen`.
  3. **Pérdida silenciosa en formularios y servicios de cabina:**
     - `TripFormScreen:908-911`: tocar un `ActionChip` de destino frecuente actualiza `_puntoDescargaCtrl` pero **no el controlador interno del `Autocomplete`**, dejando el campo visualmente vacío; además no valida jornada abierta al entrar (deja llenar todo el formulario antes de fallar en `:207`).
     - `RetroTripFormScreen:318-350`: si el chofer escribe una patente manualmente (flota vacía), nunca se sincroniza a `_patenteCtrl` y guarda `vehicleId: ''`; además guarda un viaje `'Finalizado'` vía `startTrip()` (`:121`) dejándolo con `hitoActual: 'Inicio'` y `endDate: null`.
     - `FleetChatScreen:513-517`: activa visualmente la grabación PTT y el cronómetro antes de verificar si `voiceService.startRecording()` tuvo permiso o corrió en Web (simula grabar sin audio).
     - `LocationService.stopTracking()` (`:221,426`): detiene el servicio sin vaciar los `<25` puntos pendientes en `pointsBuffer` (pierde hasta ~750 m de traza al cerrar viaje).
     - `RouteLiveMonitor` (`:68,227-239`): el GPS del celular (tiempo real) y el GPS satelital ModoGPS (con 30–60 s de retardo) mutan la **misma variable `previousPos`**, creando zigzags artificiales que disparan cruces falsos de peaje o saltan pórticos reales.
- **Impacto en la operación real (5–25 camiones):** Un chofer toca un destino rápido y cree que falló la app; un retro-viaje de Empresa B se guarda sin patente; el dueño con rol `SUPER_ADMIN` en su celular queda encerrado en vista chofer; y los peajes automáticos detectan cruces fantasma por el conflicto entre ambos GPS.
- **Solución recomendada (pragmática):**
  - Mostrar SnackBar informativo en `Salud del Camión` sin turno, incluir `SUPER_ADMIN` en `Volver a Administración`, proteger `marca`/`modelo` con `?? ''`, y alinear la regla de acceso a Viáticos.
  - Migrar `DriverDashboardScreen` a `ConsumerStatefulWidget` eliminando los 4 `static`, aislar `trip_draft_${idEmpresa}_${uid}` y corregir `ActionChip`/`RetroTripFormScreen`/`FleetChatScreen` PTT.
  - Hacer `flush` de `pointsBuffer` antes de `stopSelf()` y separar `previousPhonePos` vs `previousSatPos` en `RouteLiveMonitor`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### `ARQ-014` · `[MEDIO]` · `UX CABINA` · `Ref: PRF-019`
**Ausencia de diseño defensivo ante escalado de fuente Android (`textScaler`), 15+ hotspots de overflow, spinners infinitos y Modo Claro roto**

- **Ubicación exacta:**
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:199-248,445,491,1170-1222,1809-1876,2195-2254,2613-2754,3978-3992`
  - `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:1556,1802,2070`
  - `lib/features/driver/presentation/screens/monthly_summary_screen.dart:58-63,357-381`
  - `lib/features/driver/presentation/screens/driver_profile_screen.dart:105-106,413-440,459-498`
  - `lib/features/trips/presentation/screens/expense_form_screen.dart:740-758,850` y `shift_start_screen.dart:206,240`
  - `lib/features/driver/presentation/widgets/viaticos_calendar_picker_modal.dart:153,231-251` y `end_shift_dialog.dart:141,406`
  - `lib/features/admin/presentation/widgets/control_tower_view.dart:711,1373`, `viaticos_admin_view.dart:37,95,148,194,240`, `mantenimiento_admin_view.dart:35`, `remuneraciones_view.dart:198`, `fuel_performance_view.dart:614,879`, `monthly_reports_view.dart:310,385,483`, `ziyu_conciliation_view.dart:923`
  - `lib/features/auth/presentation/screens/login_screen.dart:64,84,96,107` y `lib/core/widgets/glass_container.dart:43,61`
- **Qué ocurre hoy:**
  1. **0 protecciones de `textScaler`:** En las 12 pantallas de `driver/` y formularios de `trips/` no existe ningún clamp de `MediaQuery.textScalerOf`. Conductores mayores suelen configurar tamaño de letra Android en `1.25x–1.5x`, lo que dispara overflows amarillos/negros (`RenderFlex overflowed`) en más de 15 `Row` sin `Expanded`/`Flexible` y botones de altura fija (`height: 36/48/56/60`). En `CabinNavigatorScreen:1802`, los FABs (`bottom: 225`) colisionan con el `DraggableScrollableSheet` al desplegarse (`maxChildSize: 0.45`).
  2. **Spinners infinitos y métricas engañosas:** `MonthlySummaryScreen:58-63` (`FutureBuilder` dentro de `build()`) y `DriverProfileScreen:105-106` no manejan el estado de error (`hasError`), quedando girando indefinidamente si falla la red. Además `DriverProfileScreen:459-498` muestra puntaje **`100 / 100`** a un conductor nuevo con `0` viajes.
  3. **Modo Claro roto en Web y Móvil:** Pese a ofrecer un botón de cambio Dark/Light, al menos 9 pantallas/widgets (`LoginScreen`, `GlassContainer`, `AppUpdateDialog`, `ControlTowerView`, `ViaticosAdminView`, `MantenimientoAdminView`, `RemuneracionesView`, `FuelPerformanceView`, `ZiyuConciliationView`) hardcodean `Colors.white` sobre fondo claro o `Colors.black`/`Color(0xFF0D1117)` fijo, dejando textos, spinners y botones invisibles en Modo Claro.
  4. **Layout Web rígido:** `ControlTowerView:1373` (sidebar fijo `360px` sin fallback responsivo), `AnalyticsView:30,182`, `MonthlyReportsView:310,483`, `DriverEfficiencyMatrixView:164` y `RouteElevationProfileWidget:64,99` desbordan en notebooks pequeños o tablets.
- **Impacto en la operación real (5–25 camiones):** Un conductor de 55 años con letra grande en su celular Android ve tarjetas cortadas y botones superpuestos en plena ruta; un jefe de operaciones que cambia a Modo Claro en una oficina luminosa deja de ver los botones de Viáticos, Mantenimiento y Remuneraciones.
- **Solución recomendada (pragmática):**
  - Aplicar un `MediaQuery` global con `textScaler.clamp(minScaleFactor: 0.9, maxScaleFactor: 1.25)` en `MaterialApp.builder` y reemplazar alturas fijas por `ConstrainedBox(minHeight: ...)` + `Expanded`/`Wrap` en los 15 hotspots listados.
  - Añadir ramas explícitas `error:` con botón `"Reintentar"` en `MonthlySummaryScreen` y `DriverProfileScreen`, y mostrar `"Sin historial suficiente"` en Road Master Score con 0 viajes.
  - Migrar todos los colores fijos `Colors.white`/`Colors.black` a `context.palette.*` de `AppTheme`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 4 — Deuda Arquitectónica y Mapa de Refactorización de los 6 Monolitos

### `ARQ-015` · `[ALTO]` · `ARQUITECTURA` · `Ref: PRF-008, PRF-011, PRF-017, PRF-018, PRF-024`
**6 monolitos concentran el 32,8% de todo `lib/` (18.926 líneas) mezclando lógica de dominio, HTTP, Firestore directo y UI en un solo archivo**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/views/dispatch_central_view.dart` (**4.341 L**, 7 `.collection(` directos + HTTP OSRM + 410 L de dominio `DispatchKmCascadeCalculator` + 2 modales de 764 L)
  - `lib/features/driver/presentation/screens/driver_dashboard_screen.dart` (**4.129 L**, `ConsumerWidget` con estado `static`, `_buildActiveTripCard` de 970 L, Drawer de 465 L, 6 modales inline)
  - `lib/features/admin/presentation/widgets/control_tower_view.dart` (**3.490 L**, 4 providers Riverpod globales, wizard OAuth GPS de 315 L y CRUD completo de Infraestructura Vial de 625 L embebidos)
  - `lib/features/admin/presentation/widgets/flota_admin_view.dart` (**2.566 L**, `_showSemirremolqueDialog` de 1.021 L y `_showAddDialog` de 919 L)
  - `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart` (**2.241 L**, panel F29 + 5 modales CRUD inline de 1.000+ L)
  - `lib/features/driver/presentation/screens/cabin_navigator_screen.dart` (**2.095 L**, listener Firestore directo `:178`, motor de snap/geocercas y `build()` de 745 L)
  - Bypasses adicionales en presentación/providers: `clientes_tarifario_view.dart:116,168,548`, `create_incidencia_dialog.dart:608,650`, `service_requests_inbox_view.dart:18,234`, `end_trip_dialog.dart:134`, `trip_provider.dart:136-158`, `auth_provider.dart:25-34`, `admin_provider.dart:36`.
- **Qué ocurre hoy:**
  - Existen **16 llamadas directas `FirebaseFirestore.instance.collection(...)`** dentro de 6 archivos de presentación (`dispatch_central_view`, `clientes_tarifario_view`, `create_incidencia_dialog`, `service_requests_inbox_view`, `cabin_navigator_screen`, `end_trip_dialog`), saltándose repositorios, auditoría (`_logAction`), sanitización y recálculo de cierres mensuales (`_queueHistoricalRecalcIfNeeded`).
  - Los 6 monolitos hacen que cualquier cambio menor (ej. agregar el botón "Finalizar desde Web" o corregir un diálogo de mantenimiento) obligue a tocar archivos de 2.000–4.300 líneas con decenas de controladores y variables de estado compartidas, disparando regresiones colaterales (como fugas de `dispose()`, `setState` tras `await`, y streams recreados dentro de `build()`).
- **Impacto en la operación real (5–25 camiones):** Velocidad de corrección muy baja y alto riesgo de romper facturación o cabina cada vez que se corrige un bug urgente; además impide escribir tests unitarios limpios (hoy los tests de dominio importan vistas gigantes de 4.000 líneas).
- **Solución recomendada (Plan Pragmático — "Extraer solo al tocar"):**
  No detener el negocio para hacer una reescritura Big-Bang. Aplicar la regla **"Boy Scout por intervención"**: cada vez que una tarea de P0/P1 toque uno de los 6 monolitos, extraer primero sus piezas ya autocontenidas:
  1. **`dispatch_central_view.dart`:** (a) Mover `DispatchKmCascadeCalculator` + OSRM (`L33-443`) a `admin/domain/services/dispatch_km_cascade_service.dart`; (b) extraer `_showLiveEditDialog`, `_showRelayDialog` y el nuevo `WebFinalizeTripDialog` a `admin/presentation/widgets/dispatch/`; (c) mover las 3 queries de `build()` a providers en `admin_provider.dart` y el `.set()` a `AdminRepository`.
  2. **`driver_dashboard_screen.dart`:** (a) Convertir a `ConsumerStatefulWidget`; (b) extraer `ScheduledTripsQueueLogic` (`L36-98`) a `driver/domain/`; (c) separar `DriverDrawer` (`L625-1090`), `ActiveTripCard` (`L1775-2759`) y `ShiftStartSheet` (`L3722-3960`) en 3 widgets independientes.
  3. **`control_tower_view.dart`:** (a) Mover los 4 providers (`L21-53`) a `admin/presentation/providers/control_tower_provider.dart` con `.autoDispose`; (b) extraer `GpsConfigDialog` (`L297-612`) e `InfraestructuraVialDialogs` (`L2865-3490`).
  4. **`flota_admin_view.dart`:** Extraer `TractorFormDialog` y `TrailerFormDialog` más un widget compartido `AuxGensetFieldsSection` (eliminando la triple copia).
  5. **`kpi_dashboard_view.dart`:** Extraer `WebExpenseFormDialog` (unificando Add/Edit + soporte Genset/Chofer) y `WebTripEditDialog` + `TaxAnalysisPanel`.
  6. **`cabin_navigator_screen.dart`:** Mover el stream `viajes/{id}` a `tripByIdProvider(tripId)` en `TripRepository` y extraer el HUD + `DraggableScrollableSheet` del `build()` de 745 L.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### `ARQ-016` · `[ALTO]` · `ARQUITECTURA`
**Violaciones de fronteras de capas (`driver` → `admin`, `trips` → `admin`/`driver`, `core` → `features`), colección de configuración duplicada y código UI/dominio altamente duplicado**

- **Ubicación exacta:**
  - `driver` → `admin` (**14 imports en 6 archivos**): `driver_dashboard_screen.dart:15,17,20-22`, `monthly_summary_screen.dart:8-9`, `viaticos_request_screen.dart:7-8`, `end_shift_dialog.dart:4`, `end_trip_dialog.dart:7-9`, `cabin_routing_service.dart:7`.
  - `trips` → `admin`/`driver` (**11 imports en 8 archivos**): `trip_repository.dart:12-13,17`, `trip_provider.dart:10-11`, `trip_form_screen.dart:12,14,17`, `expense_form_screen.dart:9`, `mop_compliance_service.dart:2`, `pdf_service.dart:7`.
  - `core` → `features` (**6 archivos**): `chilean_financial_calculator.dart:1-6`, `tms_backbone.dart:2-8`, `silent_navigator_service.dart:6-9`, `route_live_monitor.dart:4-6`, `pdf_generator.dart:5-6`, `app_router.dart:1-17`.
  - Colección dividida: `modogps_service.dart:339,370` (`config_empresas/{idEmpresa}`) vs `cierre_mensual_service.dart:238,401,678` y `admin_repository.dart` (`configuraciones_empresa/{idEmpresa}`).
  - Duplicación verificada: `_buildMonthSelector` (4x: `analytics_view:113`, `liquidaciones_admin_view:202`, `remuneraciones_view:104`, `monthly_reports_view:877`), `_buildVehicleSelector` (3x: `fuel_performance_view:74`, `liquidaciones_admin_view:233`, `monthly_reports_view:155`), `_showEditTripDriverDialog` (2x: `driver_dashboard_screen:3462`, `monthly_summary_screen:975`), `_fmt()` CLP (2x: `kpi_dashboard_view:1897`, `cotizador_screen:1078`), `_ThousandsSeparatorFormatter`/`_UpperCaseFormatter` (2x: `trip_form_screen:1198`, `retro_trip_form_screen:568`), punto-a-segmento (3x), bloque Genset (3x en `flota_admin_view`), `Autocomplete` geocercas (2x en `dispatch_central_view`), `monthly_report_exporter.dart` ubicado en `presentation/widgets/` sin contener widgets, y `infraestructura_repository.dart:65-87` declarando providers dentro de `data/`.
- **Qué ocurre hoy:**
  - La APK del chofer importa `admin_provider.dart` (trayendo `choferesProvider`, `allExpensesProvider` y `adminRepositoryProvider` a pantallas de conductor), lo que explica directamente por qué la APK termina descargando datos administrativos y chocando con reglas de seguridad (`SEC-024`, `PRF-009`).
  - `ModoGpsService` lee y escribe en una colección distinta (`config_empresas`) a la del resto del sistema (`configuraciones_empresa`) — confirmado por los dos archivos en `backups/firestore_2026-11-25/` (`config_empresas.json` vacío `{}` vs `configuraciones_empresa.json` de 210 L).
  - Las 4 copias de `_buildMonthSelector` y 3 copias de `_buildVehicleSelector` divergieron al punto de que las copias en `liquidaciones_admin_view.dart:213,247` crashean mientras las otras no.
- **Impacto en la operación real (5–25 camiones):** Un arreglo hecho en una pantalla (ej. selector de mes, edición de KM, cálculo de viáticos o configuración ModoGPS) no se refleja en las copias paralelas, multiplicando bugs inconsistentes entre módulos y dificultando aislar permisos Chofer vs Admin.
- **Solución recomendada (pragmática):**
  - Promover los modelos y servicios verdaderamente compartidos (`CompanyConfigModel`, `IncidenciaModel`, `InfraestructuraVialModel`, `ModoGpsService`) a un módulo `lib/shared/` (o `lib/core/domain/`), rompiendo el import `driver/trips → admin_provider.dart`.
  - Unificar `config_empresas` dentro de `configuraciones_empresa` (o subcolección privada `empresas/{id}/integrations/modogps` protegida solo para backend/admin).
  - Extraer 4 componentes compartidos pequeños: `SharedMonthSelector`, `SharedVehicleSelector`, `ClpFormatter` (`NumberUtils`), y `EditTripDriverDialog`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 5 — Preparación Multi-Tenant Funcional y Onboarding desde Cero (Empresa B)

### `ARQ-017` · `[CRÍTICO]` · `MULTI-TENANT` · `Ref: SEC-006, SEC-009, SEC-010, SEC-012, CNT-038`
**Identidad de app, marca, cliente mandante y geografía acoplados a un solo cliente (Medlog/Ziyu/Biobío) + botón global de OTA expuesto a cualquier empresa**

- **Ubicación exacta:**
  - `android/app/build.gradle.kts:12,28` y `lib/firebase_options.dart:73` (`cl.medlog.bitacora.bitacora`)
  - `lib/main.dart:33-39,65`, `android/app/src/main/AndroidManifest.xml:18,50`, `web/index.html:21,26,32,116-119`, `web/manifest.json:2-8`, `pubspec.yaml:2`
  - `lib/features/admin/presentation/screens/admin_dashboard_screen.dart:318,496,541,551`
  - `lib/features/admin/presentation/widgets/config_admin_view.dart:566-681,983`
  - `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart:402,593,891` y `liquidaciones_admin_view.dart:147,301`
  - `lib/features/admin/domain/services/modogps_service.dart:311,347-407,504,540-589`
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:730-732`
  - `lib/features/trips/presentation/screens/trip_form_screen.dart:61,142,233,556,861-878` y `retro_trip_form_screen.dart:36,254,404`
  - `lib/features/trips/domain/services/route_mission_service.dart:112-349` y `fuzzy_search_service.dart:13-23`
  - `lib/features/auth/domain/models/company_model.dart:24-31`, `register_profile_screen.dart:90,219,320,443`, `fleet_announcements_admin_view.dart:115`
  - `lib/core/utils/pdf_generator.dart:49,255,355`, `lib/features/trips/domain/services/pdf_service.dart:49,80,183`, `monthly_report_exporter.dart:50`, `cotizacion_pdf_service.dart:196`
  - `lib/features/driver/domain/services/cabin_routing_service.dart:112,119-122,535-537,689-701,771,810-823`
- **Qué ocurre hoy:**
  1. **Identificador de paquete de un tercero:** El `applicationId` Android y `iosBundleId` es `cl.medlog.bitacora.bitacora` — imposible publicar un SaaS comercial bajo el dominio de un cliente mandante.
  2. **Tres marcas mezcladas + plantilla sin editar:** Conviven `HEIRLOG-TMS` (sidebar, PDFs, título Web, Android label, manifest), `Bitácora TMS` (notificaciones, LocationService, script OTA) y `"A new Flutter project."` (`web/index.html:21`, `web/manifest.json:8`, `pubspec.yaml:2`). Mientras tanto, `CompanyModel.fromMap` nunca se llama: la Empresa B nunca ve su propia razón social en la app ni en sus PDFs, y en invitaciones/comunicados ve su slug técnico crudo (`mi_empresa_A1B2`).
  3. **Módulos, clientes y geografía de Empresa A impuestos a Empresa B:**
     - `main.dart:33-39` precarga en RAM los **3.647 clientes de Ziyu** y **1.376 distancias** para cualquier tenant; `FuzzySearchService` los muestra en el autocompletado de Empresa B.
     - `modogps_service.dart:504` inyecta **111 geocercas del Biobío** (`FORSAC CHILLAN`, `PUERTO CORONEL`, `MASONITE`) a toda empresa y, si Empresa B no tiene token propio, cae al token hardcodeado mostrando los camiones de Empresa A (`SEC-009`).
     - `DispatchCentralView` agrega `'PUERTO SAN VICENTE'` (`:730`); `TripFormScreen` fija `'MEDLOG TRUCK'` arriba de todo y 7 terminales del Biobío (`:861-878`); `RouteMissionService` hardcodea 12 terminales, 9 clientes y 3 corredores del Biobío; el menú lateral expone permanentemente `Ziyu / Proformas` y `Liquidaciones Ziyu` a empresas que no trabajan con Ziyu.
     - `cabin_routing_service.dart:112,119,535,689,771,810` guarda `rutas_oficiales` con ID `ORIGIN__DEST` sin `idEmpresa` (colisión cross-tenant), apropia rutas ajenas estampando `idEmpresa` al leer y descarta `idEmpresa` al reportar incidencias viales (`SEC-006`).
  4. **Control global de OTA abierto a cualquier Admin:** `config_admin_view.dart:566-681` muestra a **todo** administrador (incluso de Empresa B) un botón que publica la versión global `app_version/android_driver` apuntando a un APK hardcodeado (`v1.1.3`) en `github.com/criszz92/bitacora-tms` (`SEC-013`).
- **Impacto en la operación real (5–25 camiones):** Si se vende el SaaS a una transportista de Valparaíso, Antofagasta o Puerto Montt que opera con otro mandante, sus choferes ven clientes y puertos del Biobío de otra empresa, sus PDFs salen con marca "HEIRLOG-TMS", su menú les habla de "Ziyu" y su pantalla de configuración tiene un botón capaz de sobrescribir la actualización global de todos los clientes del SaaS.
- **Solución recomendada (pragmática):**
  - Definir nombre comercial único del producto (ej. `cl.bitacoratms.app` o `cl.heirlog.tms`), actualizar `applicationId`, `AndroidManifest`, `web/index.html`, `web/manifest.json` y `firebase_options.dart`.
  - Crear `currentCompanyProvider` leyendo `empresas/{idEmpresa}` + `configuraciones_empresa/{idEmpresa}` para inyectar razón social/RUT/logo en headers, PDFs e invitaciones.
  - Hacer modulares por tenant (feature flags en `configuraciones_empresa`): `integracionZiyuHabilitada` (renombrando por defecto a `"Conciliación Mandante"` / `"Liquidaciones"`), `modogpsHabilitado`, `iaHabilitada`. Mover catálogos de clientes/geocercas/terminales a datos del tenant (no assets globales).
  - Ocultar el bloque de publicación OTA de `config_admin_view.dart` para todos los clientes (solo panel interno `SUPER_ADMIN` / CI-CD).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-018` · `[CRÍTICO]` · `MULTI-TENANT` · `Ref: SEC-017`
**Onboarding desde cero roto para Empresa B: alta incompleta sin documento de configuración, 7 vistas en blanco/colgadas/crash con 0 datos y sin guía para el primer despacho**

- **Ubicación exacta:**
  - `lib/features/auth/data/repositories/auth_repository.dart:21-48,145-172`
  - `lib/features/admin/presentation/widgets/remuneraciones_view.dart:65`
  - `lib/features/admin/presentation/providers/cotizador_provider.dart:183` y `cotizador_screen.dart:47-50,157,859`
  - `lib/features/admin/presentation/widgets/config_admin_view.dart:89,410`
  - `lib/features/admin/data/repositories/admin_repository.dart:284`
  - `lib/features/admin/presentation/widgets/conductores_view.dart:57-59,99-101`
  - `lib/features/admin/presentation/widgets/fuel_performance_view.dart:201`
  - `lib/features/admin/presentation/widgets/analytics_view.dart:290,469`
  - `lib/features/admin/presentation/widgets/control_tower_view.dart:48-50,726,1329`
  - `lib/features/admin/presentation/widgets/csv_importer_dialog.dart:653-655`
  - `lib/features/admin/presentation/widgets/liquidaciones_admin_view.dart:213,247,417`
  - `lib/features/admin/presentation/views/dispatch_central_view.dart:1613-1631`
  - `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:1070`
- **Qué ocurre hoy:**
  Al simular el registro de **Empresa B** desde cero (0 camiones, 0 ramplas, 0 choferes, 0 clientes, 0 tarifas, sin token ModoGPS, sin API key Groq):
  1. **En Android, el registro ni siquiera termina:** `PushNotificationService` crea un doc `usuarios/{uid}` vacío con `fcmToken` antes de `/register-profile`, expulsando al dueño hacia `/driver` con `idEmpresa: ''` (`SEC-017`).
  2. **En Web, `createAdminProfile` (`auth_repository.dart:21-48`) no inicializa `configuraciones_empresa/{idEmpresa}`**, provocando 4 fallos inmediatos:
     - `RemuneracionesView:65` queda **colgado eternamente** en `'Cargando configuración...'`.
     - `Cotizador`: `cotizadorResultProvider:183` retorna `null` y los campos diésel/margen quedan en blanco (`:47-50`) con botón PDF sin respuesta (`:157,859`).
     - `ConfigAdminView:89,410` muestra los 19 parámetros vacíos en vez de los valores legales chilenos por defecto.
     - `applyRecurringExpenses` (`admin_repository.dart:284`) crashea con `NOT_FOUND` porque ejecuta `batch.update` sobre un documento inexistente.
  3. **Pantallas vacías/rotas con 0 datos operativos:**
     - `ConductoresView:57,99`, `FuelPerformanceView:201` y `DispatchCentralView:1613-1631` muestran áreas en blanco sin empty state ni botón de acción.
     - `AnalyticsView:290,469` muestra **`'Cargando datos...'` para siempre** cuando las series vienen vacías (`isLoading == false` sin mensaje).
     - `ControlTowerView:48-50,726,1329` traga errores dentro de `fleetStreamProvider` y queda eternamente en `'Conectando con ModoGPS...'` sin ofrecer CTA de configuración GPS.
     - `CsvImporterDialog:653` llama a ModoGPS para importar clientes CSV (falla si Empresa B no tiene GPS configurado) y clasifica a todos los clientes como `TipoPuntoInfraestructura.descanso` (`:710`).
     - `KpiDashboardView:1070` permite abrir "Nuevo Viaje" con 0 choferes y al pulsar Guardar no hace nada ni avisa por qué.
     - `LiquidacionesAdminView` crashea en 3 puntos (`:213` mes >6 meses atrás, `:247` selector de vehículo sin guarda, `:417` `substring(0,6)`).
     - Sin Groq API key, el chat IA devuelve excepciones técnicas crudas (`ai_analytic_service.dart:27-29`).
- **Configuración mínima real para que Empresa B despache su primer viaje en <10 minutos:**
  1. **Bootstrap automático al crear empresa (0 min, en backend/transacción):** Crear `empresas/{id}` + `configuraciones_empresa/{id}` con defaults legales vigentes de Chile (IVA 19%, UTM/UF actualizada, tramos Ley 19.764, comisión base, viático base) + feature flags por defecto.
  2. **Checklist de Activación (5 pasos en Tab 0 Dashboard, ~7 min):**
     - Paso 1 (1 min): Completar RUT y Razón Social en *Configuración* (opcional: logo).
     - Paso 2 (2 min): Crear al menos **1 tractocamión** en *Flota* (patente, configuración ejes, odómetro).
     - Paso 3 (2 min): Crear **1 conductor** (en Modo Pasivo Web sin esperar APK, o generar código invitación).
     - Paso 4 (1 min): Crear **1 cliente** con al menos **1 ruta/tarifa** (o permitir ingreso libre de origen/destino/tarifa en el primer despacho).
     - Paso 5 (1 min): Ir a *Despacho Central* y crear el primer servicio (ModoGPS, Groq IA y Ziyu deben ser **100% opcionales** con empty states claros "No configurado — Configurar ahora").
- **Impacto en la operación real (5–25 camiones):** Hoy el primer cliente SaaS externo que se registre solo vería pantallas en blanco, loaders eternos ("Cargando configuración...", "Conectando con ModoGPS...", "Cargando datos...") y crashes antes de lograr despachar su primer camión.
- **Solución recomendada (pragmática):**
  - Hacer que `createAdminProfile` escriba atómicamente `empresas/{id}` + `configuraciones_empresa/{id}` con defaults válidos; usar `SetOptions(merge: true)` en `applyRecurringExpenses`.
  - Agregar empty states con CTA directo en `ConductoresView`, `FuelPerformanceView`, `DispatchCentralView`, `AnalyticsView`, `ControlTowerView` (exponiendo estado "Sin GPS configurado") y `KpiDashboardView`.
  - Desacoplar `CsvImporterDialog` de ModoGPS y agregar un banner de "Primeros Pasos (0/4)" en `Dashboard` hasta que exista 1 camión + 1 chofer + 1 viaje.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

## Vector 6 — Inventario de Código Muerto, Módulos Legacy e Higiene del Repositorio

### `ARQ-019` · `[ALTO]` · `CÓDIGO MUERTO` · `Ref: PRF-008, PRF-030`
**Módulo legacy `Solicitudes IA`, `GpsHarvestService` write-only, Cloud Functions muertas, ruta huérfana `/start-shift` y 20+ símbolos sin consumidores**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/widgets/service_requests_inbox_view.dart` (348 L), `lib/features/admin/domain/models/service_request_model.dart` (77 L), `admin_dashboard_screen.dart:283,373,533`, `functions/index.js:300-319`
  - `lib/features/admin/domain/services/gps_harvest_service.dart` (378 L — 0 lectores de `telemetry/{empresa}/...`, 3 métodos de consulta con 0 callers: `:310,337,371`)
  - `functions/index.js:10-53` (`analyzeProfitability`, 0 callers) y `:58-107` (`syncLiotGps`, 0 lectores de `gps_monitor`)
  - `lib/core/router/app_router.dart:61,119-121` y `lib/features/trips/presentation/screens/shift_start_screen.dart` (311 L — 0 navegaciones)
  - Símbolos muertos confirmados con grep:
    - `trip_repository.dart:498` (`endTrip`), `:972` (`addVehicle`), `:977` (`deleteVehicle`)
    - `trip_provider.dart:60` (`totalExpensesProvider`)
    - `auth_repository.dart:129` (`watchInvitationCodes`) y `company_model.dart:24` (`fromMap`)
    - `push_notification_service.dart:55,350` (`localNotificationsPlugin`, `unsubscribeFromCompanyAnnouncements`)
    - `location_service.dart:27,33,160` (`_currentEmpresaIdKey`, `_ipcForwardSub`, `openAppSettings`)
    - `cabin_routing_service.dart:761` (`saveOfficialRoute`), `cabin_voice_service.dart:48` (`playAlert`), `cabin_navigator_screen.dart:720` (`canAutoAdvanceToFaena`)
    - `modogps_service.dart:361` (`resetSession`)
    - `route_mission_service.dart:584` (`fetchDemElevationProfile`)
    - `route_tariff_baseline_service.dart:4,64-96` (`AnomalySeverity`, `RouteTariffBaselineExt`)
    - `distance_service.dart:81` (`nearestPort`), `number_utils.dart:17` (`commaToPointFormatter`), `app_theme.dart:236` (`panelBackground`)
    - `audio_voice_service.dart:26-31` (`storagePathForAudio`/`Photo`), `trip_model.dart:40` (`kmTramo2`), `fleet_message_model.dart:18` (`activeDestination`), `audit_log_model.dart` (write-only, sin visor ni `fromMap`).
- **Verificación honesta de sospechosos que SÍ están activos (NO eliminar):**
  - `route_intelligence_service.dart`: **ACTIVO** (consumido en `cabin_navigator_screen.dart:927`, aunque `originName` y `recommendAlternative` no se aprovechan).
  - `route_comparator_widget.dart`: **ACTIVO** (consumido en `control_tower_view.dart:2682`).
  - `silent_navigator_service.dart`: **ACTIVO** (consumido en `driver_dashboard_screen.dart:1781,1796,2136`).
- **Qué ocurre hoy:** El menú lateral Admin mantiene la pestaña legacy **`Solicitudes IA`** (Tab 3), que no tiene ningún productor en el código, no crea documentos en `viajes`, no asigna camión ni valida Art. 25 bis y confunde a los operadores frente a `Despacho Central` (Tab 1). Paralelamente, `GpsHarvestService` y `syncLiotGps` queman cientos de miles de escrituras Firestore hacia colecciones que nadie lee, y `ShiftStartScreen` (`/start-shift`) quedó obsoleta al migrarse el inicio de jornada a un bottom sheet en `DriverDashboardScreen`.
- **Impacto en la operación real (5–25 camiones):** Confusión de usuarios con pantallas duplicadas que no hacen nada, desperdicio de cuota Firebase (`PRF-008`, `PRF-030`) y ruido cognitivo para mantener el código.
- **Solución recomendada (pragmática):**
  - Retirar `ServiceRequestsInboxView`, `ServiceRequestModel`, la pestaña 3 y `onServiceRequestUpdated` (si a futuro entra ingesta IA de pedidos por WhatsApp/correo, debe prellenar directamente `Despacho Central`).
  - Eliminar `gps_harvest_service.dart`, `syncLiotGps`, `analyzeProfitability`, `shift_start_screen.dart` (+ ruta `/start-shift`) y los 20+ métodos/campos huérfanos verificados.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### `ARQ-020` · `[CRÍTICO]` · `CÓDIGO MUERTO` · `Ref: SEC-011, SEC-012`
**Higiene crítica del repositorio Git y disco local: 12.730 archivos de `functions/node_modules/` rastreados en Git, datos reales de facturación/clientes en raíz, 42 scripts `scratch/` y 15 backups de producción**

- **Ubicación exacta:**
  - `git ls-files`: **13.025 archivos rastreados totales**, de los cuales **12.730 (97,7%) pertenecen a `functions/node_modules/`** y 1 a `android/build/reports/configuration-cache/.../configuration-cache-report.html`.
  - Raíz rastreada en Git: `Listado OS factura 14137.xlsx` (6,3 KB, facturación real), `ziyu_converted.csv` (2,1 KB, liquidación real \$1.308.840 — `SEC-011`), `clientes_limpio_mayusculas.txt` (72,5 KB, duplicado de `assets/`), `distancias_clientes_puertos.xlsx` (233 KB), `install_n8n_d.ps1` (script personal para `D:\n8n_servidor`), `PLAN_MAESTRO_BITACORA_TMS.md` (desactualizado oct-2026), `README.md` (plantilla vacía).
  - Raíz y carpetas locales sin rastrear en disco (alto riesgo de `git add .`):
    - `JH-BZ-64.wlp` (configuración real Wialon de camión DAF XF 105.460 con teléfono SIM `+56934432276` e IMEI `862476052272803`).
    - `backups/firestore_2026-11-25/` (15 JSON, 30.794 líneas de dump real de producción con usuarios, viajes, sueldos, gastos y liquidaciones).
    - `scratch/` (42 scripts temporales desechables: 19 `publish_*.js` con token OAuth GitHub `gho_...` hardcodeado —`SEC-011`—, 1 `check_wialon_geofences.py` con token Wialon, 1 `test_fcm.js`, 2 `*_firestore_v1_*.js` y 19 parches JS antiguos).
    - `docs/` antiguos: 4 rastreados (`AUDITORIA_COMPLETA_34_BLOQUES.md`, `AUDITORIA_SISTEMA_ACTUAL.md`, `MAPA_MAESTRO_FUNCIONES.md`, `PLAN_MAESTRO_TRABAJO.md`) + 1 sin rastrear (`audit_raw_blocks.json`, 1.350 L).
    - `scripts/publicar_ota.js` (rastreado): acoplado a repo personal `criszz92/bitacora-tms`, `gh.exe` Windows y `firebase-tools.json` local.
- **Qué ocurre hoy:** El repositorio Git está inflado con 12.730 archivos de `node_modules`, contiene planillas Excel/CSV reales de facturación y clientes en el historial y convive en disco con dumps de producción y scripts con secretos sin blindaje completo en `.gitignore`.
- **Impacto en la operación real (5–25 camiones):** Cualquier clonación, revisión de código o incorporación de un segundo desarrollador descarga datos comerciales confidenciales de clientes reales (incumplimiento de confidencialidad y Ley 21.719) y 12.730 archivos de dependencias que ensucian diffs, búsquedas y CI/CD. Un solo `git add .` subiría `backups/` y los tokens de `scratch/` al remoto.
- **Solución recomendada (pragmática):**
  - Reforzar `.gitignore` con `functions/node_modules/`, `android/build/`, `backups/`, `scratch/`, `*.wlp`, `*.xlsx`, `*.csv`, `docs/audit_raw_blocks.json`.
  - Ejecutar `git rm -r --cached functions/node_modules android/build` y retirar de raíz los archivos de datos reales y `install_n8n_d.ps1` (rotando tokens y evaluando limpieza de historial con `git filter-repo` antes de abrir el repo a terceros).
  - Mover `backups/` a almacenamiento cifrado externo y archivar `docs/` antiguos en `docs/archive/` dejando `docs/auditoria_v2/` como fuente vigente. Reemplazar `scripts/publicar_ota.js` por GitHub Actions.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### `ARQ-021` · `[MEDIO]` · `ARQUITECTURA` · `Ref: PRF-017, PRF-018`
**`analysis_options.yaml` sin reglas estrictas de análisis estático y `functions/package.json` en v5 con código legacy v1**

- **Ubicación exacta:**
  - `analysis_options.yaml:1-28`
  - `functions/package.json:12-22` y `functions/index.js:1,58,185`
- **Qué ocurre hoy:**
  1. `analysis_options.yaml` conserva intacta la plantilla por defecto de Flutter: solo incluye `package:flutter_lints/flutter.yaml` sin ninguna regla adicional ni configuración `analyzer:`. Reglas que habrían detectado automáticamente la mayoría de los bugs de F3 y F4 están apagadas: `unawaited_futures`, `cancel_subscriptions`, `close_sinks`, `use_build_context_synchronously`, `always_declare_return_types`, `avoid_dynamic_calls`, `avoid_void_async`, `strict-casts` y `strict-raw-types`.
  2. `functions/package.json` declara `"firebase-functions": "^5.0.0"`, pero `functions/index.js` importa `require("firebase-functions")` con la sintaxis legacy v1 (`functions.pubsub.schedule`, `functions.firestore.document`, `functions.https.onCall`), que quedó obsoleta y requiere `firebase-functions/v1` o migración a `firebase-functions/v2`.
- **Impacto en la operación real (5–25 camiones):** Sin red de seguridad en `flutter analyze`, los mismos bugs de fugas de memoria (`dispose`), crashes post-`await` (`mounted`) y llamadas `dynamic` volverán a entrar en futuros cambios. En backend, una actualización menor de dependencias de Cloud Functions puede impedir el despliegue de producción.
- **Solución recomendada (pragmática):**
  - Activar gradualmente en `analysis_options.yaml`:
    - **Fase inmediata (en `errors:` como `warning` → luego `error`):** `cancel_subscriptions`, `close_sinks`, `use_build_context_synchronously`, `unawaited_futures`, `avoid_print`, `avoid_void_async`.
    - **Fase 2 (al limpiar `dynamic`):** `always_declare_return_types`, `avoid_dynamic_calls`, `prefer_final_locals`, `analyzer.language.strict-casts: true`, `strict-raw-types: true`.
  - Fijar import explícito `firebase-functions/v1` temporalmente mientras se migra el backend a Cloud Functions v2 (con región `southamerica-west1` / `us-central1` y zona horaria `America/Santiago`).
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 7 — Auditoría de Calidad de la Suite `test/` (12 archivos)

### `ARQ-022` · `[ALTO]` · `TESTING` · `Ref: CNT-040`
**Suite `test/` con archivo vacío basura, tests acoplados a monolitos de UI y 0% cobertura en máquinas de estado, Cloud Functions, formularios de cabina y multi-tenancy**

- **Ubicación exacta:**
  - `test/analyze_excel.dart:1-2` (vacío: `void main() {}`)
  - `test/bloque_4a_test.dart` (276 L), `test/bloque_4b_test.dart` (134 L), `test/bloque_5a_test.dart` (91 L), `test/fix_6b_mission_segments_test.dart` (89 L), `test/widget_test.dart` (57 L)
  - `test/cierre_mensual_service_test.dart` (382 L), `test/dispatch_draft_provider_test.dart` (122 L), `test/mop_compliance_service_test.dart` (138 L), `test/road_master_score_test.dart` (196 L), `test/smart_unit_selector_test.dart` (142 L), `test/vehicle_spec_catalog_test.dart` (181 L)
- **Diagnóstico de los 12 archivos actuales:**
  - **Útiles y bien estructurados (5 — `MANTENER`):** `cierre_mensual_service_test.dart` (excelente uso de `FakeFirebaseFirestore` + `fakeAsync` para locks/cascadas), `dispatch_draft_provider_test.dart`, `road_master_score_test.dart`, `smart_unit_selector_test.dart`, `vehicle_spec_catalog_test.dart`.
  - **Útiles pero mal nombrados/acoplados o incompletos (6 — `CORREGIR`):**
    - `bloque_4a_test.dart`, `bloque_4b_test.dart`, `bloque_5a_test.dart` y `fix_6b_mission_segments_test.dart` tienen nombres de sprint/parche e importan directamente los monolitos UI (`dispatch_central_view.dart`, `expense_form_screen.dart`, `driver_dashboard_screen.dart`); además `bloque_4b_test.dart` solapa `smart_unit_selector_test.dart`.
    - `widget_test.dart` no prueba ningún widget: es un test unitario de `DistanceService` que conserva el nombre de la plantilla.
    - `mop_compliance_service_test.dart` omite el bug de `configuracionesContenedor` (`mop_compliance_service.dart:230`) y casos sin rampla.
  - **Basura / vacío (1 — `ELIMINAR`):** `test/analyze_excel.dart` (2 líneas: `void main() {}`).
  - **Huecos críticos (0% cobertura):** `TripRepository` (máquina de estados completa), `AdminRepository`, `functions/index.js` (0 tests pese a tener `firebase-functions-test` en `devDependencies`), `AuthRepository` (onboarding Empresa B), `TripDraftNotifier`, `RouteMissionService`, `ContainerValidator`, y **0 widget tests reales**.
- **Set Mínimo de Pruebas de Regresión (obligatorio antes y durante la remediación):**
  1. **Máquina de estados `viajes` (`FakeFirebaseFirestore`):** `Borrador → Programado → En Ruta → Finalizado → Liquidada → Facturada → Pagada`, más anulación en cada etapa (verificando que `EndTripDialog`/`endTripWithGuide` NO resucita un `'Cancelado'`).
  2. **Reasignación y Relevo:** Chofer A → Chofer B en `'Programado'` y `'En Ruta'`, verificando `idJornada`, `idChofer`, `driverName`, `kmTramoA`/`kmTramoB`, odómetros de ambos tractos y comisiones proporcionales.
  3. **Hitos y Tramos por `tipoOperacion`:** Secuencia completa `Importación`, `Exportación` (bloqueo sin contenedor/guía al cerrar) y `Carga General` (sin contenedor), más `isHitoInTramoT2` unificado.
  4. **Autonomía Web ("Modo Chofer Pasivo"):** Crear chofer pasivo → despachar → iniciar → cargar diésel tracto y Genset → crear viático Web → finalizar desde Web → asociar OS Ziyu 2 días después → conciliar.
  5. **Onboarding Multi-Tenant Empresa B:** `createAdminProfile` inicializando `configuraciones_empresa`, aislamiento de queries por `idEmpresa` (0 fugas de clientes/geocercas/rutas de Empresa A), y widget smoke test de las 6 vistas críticas con 0 datos.
  6. **Cloud Functions (`jest` / `firebase-functions-test`):** `onTripFinished` (sin doble suma de odómetro y filtrado por `idEmpresa`), `onViajeWrite` (FCM en despacho/reasignación/relevo/anulación) y `onIncidenceCreated` (campos `vehiclePatente`/`vehicleId`).
- **Impacto en la operación real (5–25 camiones):** Sin este colchón mínimo de regresión, refactorizar los 6 monolitos y corregir las Fases 1–3 tiene alta probabilidad de romper silenciosamente despachos, cierres de viaje o pagos a choferes en producción.
- **Solución recomendada (pragmática):** Eliminar `analyze_excel.dart`, renombrar los 5 tests mal nombrados cuando se extraigan sus clases de dominio, y construir el Set Mínimo de 6 suites antes de tocar P0/P1.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### `ARQ-023` · `[BAJO]` · `UX CABINA`
**Versiones hardcodeadas desfasadas y textos/etiquetas menores inconsistentes en Cabina y Web**

- **Ubicación exacta:**
  - `pubspec.yaml:19` (`1.1.25+36`) vs `driver_dashboard_screen.dart:1015` (`'v1.1.0'`), `admin_dashboard_screen.dart:496` (`'HEIRLOG-TMS v1.0'`), `config_admin_view.dart:591,642` (`'v1.1.3 (Build 14)'`)
  - `lib/features/chat/presentation/screens/fleet_chat_screen.dart:483` (`'16kbps Opus'` cuando `audio_voice_service.dart:49` graba `AudioEncoder.aacLc` `.m4a`)
  - `lib/features/driver/presentation/screens/viaticos_request_screen.dart:352` (ternario redundante `Colors.black : Colors.black` + leyenda distinta al modal calendario)
  - `lib/features/admin/presentation/widgets/route_comparator_widget.dart:241,295-301` (`$distDiff`/`$climbDiff` sin formatear, empate declara ganadora a Ruta 2 y falta signo `'+'`)
  - `lib/features/admin/presentation/widgets/flota_admin_view.dart:2537` (empty state dice siempre `"camiones"` incluso en pestaña Semirremolques)
- **Qué ocurre hoy:** Múltiples etiquetas visibles al usuario muestran versiones viejas hardcodeadas, códecs de audio inexactos y decimales sin redondear en veredictos de rutas.
- **Impacto en la operación real (5–25 camiones):** Resta credibilidad comercial en demos frente a clientes B2B y confunde al soporte técnico cuando un chofer reporta "tengo la v1.1.0" estando en la v1.1.25.
- **Solución recomendada (pragmática):** Leer versión real vía `PackageInfo.fromPlatform()` en Drawer y Sidebar, corregir los 4 textos menores y formatear con `.toStringAsFixed(1)` en `RouteComparatorWidget`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### `ARQ-024` · `[INFORMATIVO]` · `ARQUITECTURA` · `Ref: CNT-041, PRF-032`
**Cimientos de arquitectura y producto bien diseñados que deben preservarse durante la remediación**

- **Ubicación exacta:**
  - `lib/features/admin/presentation/providers/dispatch_draft_provider.dart:1-355`
  - `lib/features/admin/domain/services/cierre_mensual_service.dart:1-696` + `test/cierre_mensual_service_test.dart`
  - `lib/features/driver/presentation/widgets/smart_unit_selector.dart:1-483` (`SmartUnitSelectorLogic`)
  - `lib/features/trips/domain/models/vehicle_spec_catalog.dart:1-391`
  - `lib/features/admin/domain/services/dispatch_availability_service.dart:1-288`
  - `lib/features/admin/presentation/widgets/admin_responsive_header.dart:1-138` (16 consumidores)
  - `lib/features/trips/presentation/widgets/axle_schematic_widget.dart:1-412`
- **Qué ocurre hoy:** El proyecto ya cuenta con piezas de ingeniería sólidas: persistencia local multi-tenant con debounce (`DispatchDraftNotifier`), motor de cierre mensual con lock y pruebas determinísticas (`CierreMensualService`), lógica pura testeable separada del widget (`SmartUnitSelectorLogic`, `DispatchAvailabilityService`, `VehicleSpecCatalog`), layout responsivo reutilizable (`AdminResponsiveHeader`) y esquemas vectoriales autocontenidos (`AxleSchematicWidget`).
- **Impacto en la operación real (5–25 camiones):** Estas piezas sirven como plantilla de referencia exacta para refactorizar el resto del sistema sin sobre-ingenierizar.
- **Solución recomendada (pragmática):** Conservar intactos estos patrones y replicarlos al desdoblar los 6 monolitos y construir `WebFinalizeTripDialog` / `TripDraftNotifier`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Sección 8 — Semáforo General de Arquitectura, Lógica y Producto

| # | Pilar Auditado | Estado | Nota | Diagnóstico Ejecutivo |
|---:|---|---:|---:|---|
| 1 | **Máquinas de Estado y Flujos Críticos** | 🔴 Rojo | **3.5 / 10** | Anulación, reasignación/relevo en ruta, borradores Firestore y salto de hitos T1→T2 presentan callejones sin salida y corrupción activa de viajes. |
| 2 | **Autonomía 100% Web ("Modo Chofer Pasivo")** | 🔴 Rojo | **3.0 / 10** | Imposible completar un servicio sin APK: faltan alta de chofer pasivo, viáticos Web, combustible Genset/tracto completo, finalización Web y enlace posterior de OS. |
| 3 | **Flujos de Cabina y UX Defensiva** | 🟠 Naranja | **5.0 / 10** | Base funcional útil en ruta, pero Impo/Expo/Carga General divergen, `EndTripDialog` bypassea validación Expo, 0 clamp de `textScaler` y Modo Claro roto en 9 vistas. |
| 4 | **Arquitectura y Modularidad (`lib/`)** | 🟠 Naranja | **4.5 / 10** | 6 monolitos (32,8% del código), 16 accesos directos a Firestore en UI, 25 imports cruzados `driver/trips → admin` y colección de config duplicada (`config_empresas`). |
| 5 | **Preparación Multi-Tenant y Onboarding** | 🔴 Rojo | **2.5 / 10** | `applicationId` con marca de cliente (`medlog`), 3 marcas mezcladas, catálogos Ziyu/Biobío globales, botón OTA global abierto y 7 vistas rotas/vacías para Empresa B. |
| 6 | **Higiene de Repositorio y Código Muerto** | 🔴 Rojo | **2.0 / 10** | 12.730 archivos de `functions/node_modules/` en Git, planillas reales de facturación rastreadas, 42 `scratch/`, 15 dumps de prod locales y módulo `Solicitudes IA` legacy. |
| 7 | **Calidad de Tests y Análisis Estático** | 🟠 Naranja | **4.5 / 10** | 5 tests de dominio sólidos, pero 0% cobertura en máquina de estados, Cloud Functions y multi-tenancy, más `analysis_options.yaml` en plantilla vacía. |
| — | **NOTA GLOBAL FASE 4** | **🔴 Rojo** | **3.6 / 10** | **Producto operativo para piloto asistido del dueño fundador, NO listo aún para venta SaaS multi-tenant ni operación pasiva 100% Web sin ejecutar P0 y P1.** |

---

## Sección 9 — Tabla de Verificación Exacta de Conteo

### 9.1 Verificación por Severidad (1 a 1 con las fichas `ARQ-001`..`ARQ-024`)

| Severidad | Cantidad | IDs Exactos |
|---|---:|---|
| `[CRÍTICO]` | **8** | `ARQ-001`, `ARQ-002`, `ARQ-003`, `ARQ-007`, `ARQ-008`, `ARQ-017`, `ARQ-018`, `ARQ-020` |
| `[ALTO]` | **11** | `ARQ-004`, `ARQ-005`, `ARQ-006`, `ARQ-009`, `ARQ-010`, `ARQ-011`, `ARQ-012`, `ARQ-015`, `ARQ-016`, `ARQ-019`, `ARQ-022` |
| `[MEDIO]` | **3** | `ARQ-013`, `ARQ-014`, `ARQ-021` |
| `[BAJO]` | **1** | `ARQ-023` |
| `[INFORMATIVO]` | **1** | `ARQ-024` |
| **TOTAL** | **24** | `ARQ-001` .. `ARQ-024` |

### 9.2 Verificación por Categoría Obligatoria

| Categoría | Cantidad | IDs Exactos |
|---|---:|---|
| `FLUJO ROTO` | **6** | `ARQ-001`, `ARQ-002`, `ARQ-003`, `ARQ-004`, `ARQ-005`, `ARQ-006` |
| `AUTONOMÍA WEB` | **4** | `ARQ-007`, `ARQ-008`, `ARQ-009`, `ARQ-010` |
| `UX CABINA` | **5** | `ARQ-011`, `ARQ-012`, `ARQ-013`, `ARQ-014`, `ARQ-023` |
| `ARQUITECTURA` | **4** | `ARQ-015`, `ARQ-016`, `ARQ-021`, `ARQ-024` |
| `MULTI-TENANT` | **2** | `ARQ-017`, `ARQ-018` |
| `CÓDIGO MUERTO` | **2** | `ARQ-019`, `ARQ-020` |
| `TESTING` | **1** | `ARQ-022` |
| **TOTAL** | **24** | Verificado: `6+4+5+4+2+2+1 = 24` |

### 9.3 Verificación de Bloqueantes para Venta a Clientes Externos

| Clasificación Comercial | Cantidad | IDs Exactos |
|---|---:|---|
| `SÍ — Bloqueante` | **14** | `ARQ-001`, `ARQ-002`, `ARQ-003`, `ARQ-004`, `ARQ-005`, `ARQ-006`, `ARQ-007`, `ARQ-008`, `ARQ-009`, `ARQ-010`, `ARQ-011`, `ARQ-017`, `ARQ-018`, `ARQ-020` |
| `NO — Mejora recomendada` | **10** | `ARQ-012`, `ARQ-013`, `ARQ-014`, `ARQ-015`, `ARQ-016`, `ARQ-019`, `ARQ-021`, `ARQ-022`, `ARQ-023`, `ARQ-024` |
| **TOTAL** | **24** | Verificado: `14+10 = 24` |

---

## Sección 10 — Matriz de Máquinas de Estado (Las 7 Entidades Críticas)

| # | Entidad (Colección) | Campo(s) | Estados Escritos (literales exactos) | Estados Leídos (literales exactos) | Discrepancias / Casing / Huérfanos | Transiciones Faltantes o Rotas |
|---:|---|---|---|---|---|---|
| 1 | **Jornada** (`jornadas`) | `status` | `'Activa'`, `'Cerrada'` | `'Activa'`, `'activa'` (lowercased), `'Cerrada'` | Limpio en 2 valores, pero sin guarda en servidor contra 2 jornadas `'Activa'` simultáneas ni contra cierre con viajes `'En Ruta'` (`CNT-036`). | Bloquear cierre con viajes activos; desvincular dependencia rígida de `idJornada` para relevos/reasignaciones. |
| 2 | **Viaje** (`viajes`) | `status` · `hitoActual` · `tramos[].estado` | `status`: `'Borrador'`, `'Programado'`, `'En Ruta'`, `'Finalizado'`, `'Cancelado'`, `'Liquidada'`, `'Facturada'`, `'Pagada'`.<br>`hitoActual`: `'Borrador'`, `'Asignado'`, `'Inicio'`, `'En Ruta a Origen'`, `'En Tránsito a Carga'`, `'En Planta / Carga'`, `'En Faena (Carga / Retiro)'`, `'En Ruta a Destino'`, `'En Tránsito a Destino'`, `'Llegada a Destino (Descarga)'`, `'Retorno a Base / Cierre'`, `'Cancelado'`, `'Parada agregada: ...'`, `'En Ruta a <dest>'`, `'En Destino Final / Puerto'` + 10 textos de modal.<br>`tramos`: `'pendiente'`, `'en_ruta'`, `'completado'`. | `status`: `'En Ruta'`, `'en tránsito'`/`'en transito'`, `'Programado'`, `'Asignado'` (nunca escrito), `'Borrador'`, `'Cancelado'`, `'Finalizado'`, `'Liquidada'`, `!= 'En Ruta'` (trata `'Cancelado'`/`'Borrador'` como completados).<br>`hitoActual`: substrings frágiles (`'en destino'`, `'ruta a destino'`, `'destino'`). | Mezcla masculino/femenino (`Finalizado` vs `Liquidada/Facturada/Pagada`). `'Asignado'` se lee en `canRelay` pero nunca se escribe en `status`. `'En Tránsito a Destino'` no calza `_isHitoInTramoT2` en `CabinNavigatorScreen`. `'En Planta / Carga'` retrocede en `_getNextHito`. `'Llegada a Destino (Descarga)'` nunca calza `'en destino'`. | **Faltan:** `'Borrador' → 'Programado'`; `'Programado' → 'En Ruta'` (Web); `'En Ruta' → 'Finalizado'` (Web); bloquear `'Cancelado' → 'Finalizado'` (resurrección) y edición/anulación sobre `'Liquidada'`/`'Facturada'`/`'Pagada'`; cerrar `tramos[].estado` al finalizar. |
| 3 | **Despacho / Relevo** (`viajes.tramosRelevo[]`) | `estadoTramo` | `'cerrado_relevo'`, `'en_curso_relevo'`, `'cerrado_destino'` | Solo `monthly_summary_screen` lee `conductorId`/`comisionProporcional` (0 lecturas de `estadoTramo` en UI). | `registrarRelevoViaje` no actualiza `idJornada` ni `driverName`; `tramosRelevo` queda en `'en_curso_relevo'` si el viaje cierra con `totalKm <= 0` o se anula. | Falta flujo de entrega/recepción en APK, visibilidad de `tramosRelevo` en Web, cálculo de `kmTramoB` desde hora de relevo y actualización de odómetro de Tracto A. |
| 4 | **Viático** (`viaticos`) | `estado` | `'pendiente'`, `'pagado'` (minúscula) | App: `'pendiente'`, `'pagado'`.<br>Cloud Function `onViaticoUpdated`: `'pagado'`, `'aprobado'`, `'rechazado'`. | Desfase App vs Cloud Function (`'aprobado'` y `'rechazado'` no existen en UI). `viaticos_admin_view.dart:50-51` oculta silenciosamente cualquier valor distinto. `markViaticoPaid` marca `'pagado'` con `$0` si falla el cálculo. | **Falta:** creación de viático desde Web (Admin); transición `'pendiente' → 'rechazado'` con motivo (hoy solo borra el doc). |
| 5 | **Liquidación** (`liquidaciones`) | `estado` | `'pendiente'`, `'facturada'`, `'pagada'` (minúscula) | `'pendiente'`, `'facturada'`, `'pagada'` | Minúscula en `liquidaciones.estado` vs TitleCase en `viajes.status` (`'Liquidada'`/`'Facturada'`/`'Pagada'`). `fechaPago` escrito como `String` en repo vs `Timestamp` en modelo. | Falta reversa controlada `'facturada' → 'pendiente'` (con Nota de Crédito, `CNT-026`) y desbloqueo/aprobación de viajes `warningPlate` en Ziyu. |
| 6 | **Incidencia** (`incidencias`) | `estado` | `'Pendiente'`, `'En Taller'`, `'Solucionado'` (TitleCase) | `'Pendiente'`, `'En Taller'`, `'Solucionado'` (`else` en `:730` pinta cualquier otro valor como verde/Solucionado). | `functions/index.js:235` lee campo inexistente `vehiculoId`. `mantenimiento_admin_view.dart:783,791` transiciona sin guardar `fechaIngresoTaller`/`fechaResolucion`. | Pasar fechas de transición al repositorio y alinear `vehicleId`/`vehiclePatente` al convertir incidencia a gasto. |
| 7 | **Solicitud IA** (`service_requests`) | `status` | `'assigned'`, `'rejected'`, `'completed'` (inglés minúscula; `'pending'` nunca creado por la app) | `'pending'`, `'assigned'` | Idioma/casing en inglés distinto al resto del sistema; 0 productores en `lib/`; desconectado de `viajes` y `Despacho Central`. | **Módulo legacy a retirar** (`ARQ-019`) o reconvertir en prellenado directo hacia `Despacho Central`. |

---

## Sección 11 — Checklist de Autonomía 100% Web ("Modo Chofer Pasivo")

> **Pregunta de negocio:** *¿Puede hoy el dueño/administrador ejecutar el ciclo completo de un camión 100% desde Web sin que el chofer abra jamás la APK (porque ya usa Ziyu)?*
> **Respuesta ejecutiva:** **NO.** Solo 0 de 5 pasos están completos; 3 son **PARCIALES** con trabas graves y 2 son **NO (imposibles hoy)**.

| Paso | Operación Requerida sin APK | Estado Actual | Qué Sí Funciona Hoy | Qué Falta Exactamente (Evidencia `archivo:línea`) |
|---:|---|:---:|---|---|
| **1** | Crear/despachar un servicio el día que realmente se hace (aún sin OS de Ziyu) | **PARCIAL** | `Despacho Central` no exige `osNumber` y crea con `billingType: 'OS'` (`dispatch_central_view.dart:1333`). Funciona directo para **Exportación**. | • **Bloqueo Importación/Carga General:** `_canDispatch` (`:1293-1298`) impide despachar sin contenedor ISO y/o guía.<br>• **Bloqueo Chofer Pasivo:** `conductores_view.dart` no permite crear choferes sin APK/invitación Auth (`ARQ-008`).<br>• **Bloqueo camión ocupado hoy:** `:1287` exige `fechaProgramada > now + 15min`.<br>• No permite elegir `billingType` distinto de `'OS'`. |
| **2** | Cambiar a `'En Ruta'`, editar ruta/contenedor/guía/tarifa/relevo y marcar hitos | **PARCIAL** | `_showLiveEditDialog` (`dispatch_central_view.dart:2797-3465`) permite editar ruta, contenedor, guía y tarifa; `_showRelayDialog` (`:3467-3563`) registra relevos. | • **Imposible pasar `'Programado'` → `'En Ruta'`** desde Web.<br>• **Imposible marcar/avanzar hitos** (`hitoActual` / `registrarHito` no existen en Admin).<br>• `ControlTowerView` no tiene ninguna acción sobre viajes.<br>• `_showLiveEditDialog` destruye `fijo_tramo` (`:2919-2931`) y relevo no actualiza `driverName`/`idJornada`. |
| **3** | Registrar combustible (tracto y Genset), peajes y viáticos a nombre del chofer/camión | **PARCIAL** | `KPI Dashboard` (`:876-992`) permite ingresar gastos de Peaje (con `tripId`), Combustible básico (litros y monto) y Mantenimiento. | • **Combustible:** sin `destinoCombustible` (`CAMION`/`AUXILIAR`), sin `odometer`, sin `horometroAuxiliar`, sin `isFullTank`, sin `tripId` fuera de Peaje; semirremolques excluidos del dropdown (`:33`); hardcodea `idChofer: 'ADMIN'` (`:983`).<br>• **Viáticos:** **0% soporte** — no existe `createViatico` en `AdminRepository` ni botón en `ViaticosAdminView` (`ARQ-008`). |
| **4** | **Finalizar el viaje** desde Web dejando KM, odómetro, comisión y estado `'Finalizado'` | **NO** | Existe solo `_showAddTripDialog` en `KPI Dashboard` (`:994-1111`), que crea un viaje paralelo nuevo ya `'Finalizado'`. | • **No existe botón ni modal para finalizar un viaje despachado** en `Despacho Central`, `Torre de Control` ni `KPI Dashboard`.<br>• El viaje despachado queda eternamente en `'Programado'`.<br>• El atajo `_showAddTripDialog` hardcodea `billingType: 'OT'` (`:1087`, excluido de Ziyu) y duplica registros. |
| **5** | Asociar después el N° de OS de Ziyu cuando el mandante lo carga con 2 días de desfase | **NO** | Solo se pueden editar `containerNumber` y `guideNumber` en `_showEditTripDialog` (`kpi_dashboard_view.dart:1113`) o `_showLiveEditDialog` (`dispatch_central_view.dart:3270`). | • `TripModel` **no tiene campo `osNumber`**, y ninguna pantalla Web permite asociar/editar OS ni cambiar `billingType` (`OT` → `OS`).<br>• `ZiyuConciliationView` no tiene edición/emparejamiento manual, bloquea `warningPlate` (`:190`) y oculta el uploader al cargar (`:90,439`). |

### Diseño Mínimo Recomendado para `Modo Chofer Pasivo` (Sin Romper el Modo APK Actual)
1. **Atributo de conductor:** Agregar `modoOperacion: 'activo_apk' | 'pasivo_web'` y `authUid: String?` en `UserModel` (`conductores_view.dart` permite crear choferes pasivos sin invitación y vincularlos después).
2. **Controles de ciclo de vida en `Despacho Central` (tarjeta de Cronograma Diario):** Botones contextuales **`Iniciar`** (`→ En Ruta`), **`Hito`** (`dropdown enum`), **`Finalizar`** (`WebFinalizeTripDialog` con botón "Traer KM ModoGPS", odómetro final, contenedor/guía/OS, peajes y cálculo de comisión vía `TripRepository.endTripWithGuide`). Visibles siempre para Admin, con badge `"Modo Web"` si el chofer es pasivo.
3. **Modal unificado `WebExpenseFormDialog` + `WebCreateViaticoDialog`:** Accesibles desde `KPI Dashboard`, `Rendimiento & Diésel` y `Viáticos`, con selector de chofer, unidad (tracto o semirremolque), `CAMION`/`AUXILIAR`, `odometer`/`horometroAuxiliar`, `isFullTank` y vínculo opcional a `tripId`.
4. **Campo `osNumber` + enlace tardío en `ZiyuConciliationView`:** Permitir editar `osNumber`, `containerNumber`, `guideNumber` y `billingType` sobre viajes `'Finalizado'` (antes de `'Facturada'`) y aprobar manualmente filas `warningPlate`.

---

## Sección 12 — Tabla de Dictamen por Archivo (206 Archivos Auditados e Inventariados)

> **Resumen exacto de dictámenes (206 archivos):** `MANTENER`: **28** · `CORREGIR`: **84** · `DIVIDIR`: **19** · `ELIMINAR`: **53** *(+ `functions/node_modules/` 12.730 archivos y 1 HTML de `android/build/` del índice Git)* · `ARCHIVAR`: **22**.

### 12.1 `lib/` — 118 Archivos (118/118 Rastreados en Git)

| # | Archivo (`lib/...`) | Dictamen | En Git | Motivo Conciso |
|---:|---|---|:---:|---|
| 1 | `lib/main.dart` | `CORREGIR` | SÍ | Quitar precarga global de clientes/distancias Ziyu (`:33-39`) y marca `HEIRLOG-TMS` (`:65`); activar caché Web (`PRF-026`). |
| 2 | `lib/firebase_options.dart` | `CORREGIR` | SÍ | Reemplazar `iosBundleId: 'cl.medlog.bitacora.bitacora'` al reconfigurar producto SaaS (`ARQ-017`). |
| 3 | `lib/core/models/audit_log_model.dart` | `CORREGIR` | SÍ | Write-only (`fromMap` faltante y sin visor); completar lectura o mover a módulo `audit`. |
| 4 | `lib/core/router/app_router.dart` | `CORREGIR` | SÍ | Migrar a `refreshListenable` (`PRF-016`), manejar `hasError` e `idEmpresa.isEmpty`, quitar ruta muerta `/start-shift`, alinear admin móvil (`ARQ-006`). |
| 5 | `lib/core/services/app_update_service.dart` | `MANTENER` | SÍ | Servicio OTA limpio y activo; validar HTTPS/SHA-256 (`SEC-013`). |
| 6 | `lib/core/services/location_service.dart` | `CORREGIR` | SÍ | Flush de `pointsBuffer` al detener (`ARQ-013`), guard `!kIsWeb` en `stopKeepAlive`, `distanceFilter`/WakeLock (`PRF-001/002`), quitar 3 símbolos muertos. |
| 7 | `lib/core/services/push_notification_service.dart` | `CORREGIR` | SÍ | No crear `usuarios/{uid}` prematuro (`SEC-017`), agregar handler de tap/deep-link, evitar duplicado background y cablear desuscripción (`ARQ-006`). |
| 8 | `lib/core/services/silent_navigator_service.dart` | `CORREGIR` | SÍ | Activo en cabina; mover fuera de `core/`, reemplazar strings libres de `hitoActual` por enum y cablear tap de notificación (`ARQ-004/006/016`). |
| 9 | `lib/core/theme/app_theme.dart` | `MANTENER` | SÍ | Sistema de tema Dark/Light bien diseñado; quitar `panelBackground` sin uso. |
| 10 | `lib/core/utils/chilean_financial_calculator.dart` | `DIVIDIR` | SÍ | 661+ L acoplado a 6 modelos de features; separar Nómina, F29, Rentabilidad y Cotización, deduplicar con `TmsBackbone` y corregir fórmulas (`CNT-002..021`). |
| 11 | `lib/core/utils/chilean_holidays.dart` | `CORREGIR` | SÍ | Feriados hardcodeados vencen en 2027 (falta 19-sep-2027 y 2028+; `CNT-018`). |
| 12 | `lib/core/utils/file_downloader.dart` | `CORREGIR` | SÍ | Ramas `kIsWeb`/`else` idénticas, `sharePdf` sin `await` para CSV y sanitización CSV (`SEC-021`). |
| 13 | `lib/core/utils/number_utils.dart` | `CORREGIR` | SÍ | Corregir parseo CLP miles/coma/negativos (`CNT-006`) y quitar `commaToPointFormatter` muerto. |
| 14 | `lib/core/utils/pdf_generator.dart` | `CORREGIR` | SÍ | Quitar marca `HEIRLOG-TMS` fija (`ARQ-017`), usar razón social/RUT del tenant y requisitos Art. 54 CT (`CNT-019`). |
| 15 | `lib/core/utils/road_infrastructure_detector.dart` | `CORREGIR` | SÍ | Arreglar ventana horaria nocturna (`22:00-06:00`) y día de semana (`:199`); alinear radio comentario vs código. |
| 16 | `lib/core/utils/route_live_monitor.dart` | `CORREGIR` | SÍ | Separar `previousPos` teléfono vs ModoGPS (`ARQ-013`), usar `watch` en infraestructura y sacar de `core/` (`ARQ-016`). |
| 17 | `lib/core/utils/security_utils.dart` | `CORREGIR` | SÍ | Regex `&[^;]+;` (`:9`) corrompe textos normales con `&` y `;`. |
| 18 | `lib/core/utils/tms_backbone.dart` | `DIVIDIR` | SÍ | 413+ L multiuso importando 7 modelos de features (`ARQ-016`); separar utilidades puras (fechas/patentes) de lógica de negocio (viáticos/score/SII). |
| 19 | `lib/core/widgets/app_update_dialog.dart` | `CORREGIR` | SÍ | Cancelar `StreamSubscription` OTA en `dispose()` (`PRF-017`) y adaptar colores a Modo Claro (`ARQ-014`). |
| 20 | `lib/core/widgets/glass_container.dart` | `CORREGIR` | SÍ | Adaptar a `context.palette` en Modo Claro (`ARQ-014`) y evitar `BackdropFilter` opaco (`PRF-022`). |
| 21 | `lib/features/admin/data/repositories/admin_repository.dart` | `CORREGIR` | SÍ | Agregar `createViatico`, CRUD chofer pasivo (`ARQ-008`), `SetOptions(merge: true)` en `applyRecurringExpenses` (`ARQ-018`), unificar `fechaPago`/estados y `WriteBatch` seguro. |
| 22 | `lib/features/admin/data/repositories/infraestructura_repository.dart` | `CORREGIR` | SÍ | Mover providers Riverpod (`:65-87`) fuera de la capa `data/` (`ARQ-016`). |
| 23 | `lib/features/admin/domain/models/analytics_models.dart` | `MANTENER` | SÍ | DTOs puros y limpios. |
| 24 | `lib/features/admin/domain/models/client_tariff_model.dart` | `MANTENER` | SÍ | Modelos inmutables y parseo defensivo correcto. |
| 25 | `lib/features/admin/domain/models/company_config_model.dart` | `CORREGIR` | SÍ | Parseo seguro en mapas `utmHistory`/`dieselHistory`/`extras`, defaults legales vigentes (`CNT-004/037`) y feature flags multi-tenant (`ARQ-017`). |
| 26 | `lib/features/admin/domain/models/cotizacion_model.dart` | `CORREGIR` | SÍ | Cambiar `DateTime.parse` a `tryParse` (`:102`) y corregir campo `cpk` (`CNT-021`). |
| 27 | `lib/features/admin/domain/models/incidencia_model.dart` | `MANTENER` | SÍ | Modelo limpio; alinear opciones de tipo en comentario. |
| 28 | `lib/features/admin/domain/models/infraestructura_vial_model.dart` | `MANTENER` | SÍ | Modelo bien estructurado. |
| 29 | `lib/features/admin/domain/models/liquidacion_model.dart` | `CORREGIR` | SÍ | Usar `DateTime.tryParse` (`:60,62`), cast seguro de `viajesCount` y alinear `fechaPago` (`ARQ-005`). |
| 30 | `lib/features/admin/domain/models/recurring_expense_model.dart` | `MANTENER` | SÍ | Modelo inmutable limpio; revisar flag IVA exento (`CNT-003`). |
| 31 | `lib/features/admin/domain/models/service_request_model.dart` | `ELIMINAR` | SÍ | Ligado al módulo huérfano/legacy `Solicitudes IA` (`ARQ-019`) y con cast inseguro `Timestamp`. |
| 32 | `lib/features/admin/domain/models/ziyu_models.dart` | `MANTENER` | SÍ | DTOs de conciliación claros; tipar `tripModel` (`:79`). |
| 33 | `lib/features/admin/domain/services/ai_analytic_service.dart` | `CORREGIR` | SÍ | Mover llamada Groq a backend/proxy (`SEC-010/030`), aislar por tenant y no filtrar excepciones crudas (`ARQ-018`). |
| 34 | `lib/features/admin/domain/services/cierre_mensual_service.dart` | `MANTENER` | SÍ | Motor de cierres sólido con lock/heartbeat (`ARQ-024`); corregir manejo `Timestamp` vs `String` (`CNT-001`) y ubicación de `_lock` (`PRF-010`). |
| 35 | `lib/features/admin/domain/services/cotizacion_pdf_service.dart` | `CORREGIR` | SÍ | Eliminar fallback `'HEIRLOG-TMS'` (`:196`, `ARQ-017`) y soportar flete exento (`CNT-010`). |
| 36 | `lib/features/admin/domain/services/dispatch_availability_service.dart` | `MANTENER` | SÍ | Lógica pura y testeable (`ARQ-024`); completar reglas Art. 25 bis (`CNT-017`) y guarda de fechas (`PRF-019`). |
| 37 | `lib/features/admin/domain/services/fuel_performance_service.dart` | `CORREGIR` | SÍ | Separar `ultimoLlenadoFechaAuxiliar` en estanque auxiliar (`:129`, `CNT-034`). |
| 38 | `lib/features/admin/domain/services/gps_harvest_service.dart` | `ELIMINAR` | SÍ | Bomba de escrituras `raw_positions` nunca leídas; 100% de sus 3 métodos de lectura son código muerto (`ARQ-019`, `PRF-008`). |
| 39 | `lib/features/admin/domain/services/modogps_service.dart` | `CORREGIR` | SÍ | Eliminar `_fallbackToken` (`SEC-009`), cachés/colección `config_empresas` cross-tenant (`ARQ-016/017`), geocercas Biobío globales y método muerto `resetSession`. |
| 40 | `lib/features/admin/domain/services/tax_indicator_service.dart` | `CORREGIR` | SÍ | Agregar timeout HTTP, UF/IMM y manejo explícito de fallo (`CNT-037`, `PRF-027`). |
| 41 | `lib/features/admin/domain/services/wialon_caller.dart` | `MANTENER` | SÍ | Puente condicional limpio de 2 líneas. |
| 42 | `lib/features/admin/domain/services/wialon_caller_stub.dart` | `CORREGIR` | SÍ | Agregar timeout y `http.Client` reutilizable (`PRF-005`). |
| 43 | `lib/features/admin/domain/services/wialon_caller_web.dart` | `MANTENER` | SÍ | Puente JS interop limpio (reemplazar por proxy backend al cerrar `SEC-018`). |
| 44 | `lib/features/admin/domain/services/ziyu_service.dart` | `CORREGIR` | SÍ | Incluir `warningPlate` en `summarize()`, quitar `else if` muerto, ajustar regex PDF y parseo de columnas (`CNT-027`). |
| 45 | `lib/features/admin/presentation/providers/admin_provider.dart` | `DIVIDIR` | SÍ | 567+ L mezclando repos, IA, KPIs, F29 y Ziyu; añadir `.autoDispose` (`PRF-012`), arreglar `topClientsProvider` (`:535`) y excluir `'Borrador'`/`'Cancelado'` (`ARQ-003`). |
| 46 | `lib/features/admin/presentation/providers/cotizador_provider.dart` | `CORREGIR` | SÍ | Fallback a `CompanyConfigModel` default cuando `config == null` para Empresa B (`:183`, `ARQ-018`). |
| 47 | `lib/features/admin/presentation/providers/dispatch_draft_provider.dart` | `MANTENER` | SÍ | Referencia de calidad: multi-tenant, debounced y con tests (`ARQ-024`). |
| 48 | `lib/features/admin/presentation/screens/admin_dashboard_screen.dart` | `CORREGIR` | SÍ | Quitar tab #3 `Solicitudes IA` (`ARQ-019`), reemplazar marca `HEIRLOG TMS`/`v1.0` (`ARQ-017/023`), condicionar tabs Ziyu por tenant y tipar `vehicle`. |
| 49 | `lib/features/admin/presentation/screens/cotizador_screen.dart` | `CORREGIR` | SÍ | Deduplicar `_fmt()`, inicializar defaults si `config == null` (`ARQ-018`), mejorar CTA flota vacía y corregir desglose (`CNT-021`). |
| 50 | `lib/features/admin/presentation/views/dispatch_central_view.dart` | `DIVIDIR` | SÍ | Monolito 4.341 L (`ARQ-015`): extraer cascada KM/OSRM y modales; arreglar borradores (`ARQ-003`), añadir ciclo Web Iniciar/Hito/Finalizar (`ARQ-007`), limpiar hidden inputs (`ARQ-011`) y sacar streams de `build()` (`PRF-008/019`). |
| 51 | `lib/features/admin/presentation/widgets/admin_responsive_header.dart` | `MANTENER` | SÍ | Primitiva responsiva limpia con 16 consumidores (`ARQ-024`). |
| 52 | `lib/features/admin/presentation/widgets/analytics_view.dart` | `CORREGIR` | SÍ | Arreglar empty state `'Cargando datos...'` eterno (`:290,469`, `ARQ-018`), responsividad (`:30,182`) y selector compartido (`ARQ-016`). |
| 53 | `lib/features/admin/presentation/widgets/clientes_tarifario_view.dart` | `CORREGIR` | SÍ | Mover 3 queries Firestore directas a `AdminRepository` (`ARQ-015`, `PRF-008`) y liberar `kmEstimadosCtrl` (`PRF-017`). |
| 54 | `lib/features/admin/presentation/widgets/commission_rule_banner.dart` | `MANTENER` | SÍ | Widget informativo limpio con 2 consumidores activos. |
| 55 | `lib/features/admin/presentation/widgets/conductores_view.dart` | `CORREGIR` | SÍ | Agregar alta de **chofer pasivo sin APK** + edición nombre/baja (`ARQ-008`), agregar empty state (`ARQ-018`) y corregir base imponible (`CNT-012`). |
| 56 | `lib/features/admin/presentation/widgets/config_admin_view.dart` | `CORREGIR` | SÍ | Retirar botón OTA global (`:566-681`, `ARQ-017`), cargar defaults cuando `config == null` (`ARQ-018`), quitar placeholder Inostroza y arreglar IEPD (`CNT-004`). |
| 57 | `lib/features/admin/presentation/widgets/control_tower_view.dart` | `DIVIDIR` | SÍ | Monolito 3.490 L (`ARQ-015`): extraer providers `.autoDispose`, wizard GPS y CRUD vial; arreglar `catch` que oculta error en Empresa B (`ARQ-018`), Modo Claro y sidebar fijo (`ARQ-014`). |
| 58 | `lib/features/admin/presentation/widgets/create_incidencia_dialog.dart` | `CORREGIR` | SÍ | Enrutar escrituras Firestore por `AdminRepository` (`ARQ-015`), liberar 4 controllers (`PRF-017`) y unificar `vehicleId` (`ARQ-005`). |
| 59 | `lib/features/admin/presentation/widgets/csv_importer_dialog.dart` | `CORREGIR` | SÍ | Desacoplar de ModoGPS (`:653`, `ARQ-018`), corregir clasificación `descanso` (`:710`), soportar Latin-1, `WriteBatch` (`PRF-013`) y Modo Claro. |
| 60 | `lib/features/admin/presentation/widgets/driver_efficiency_matrix_view.dart` | `CORREGIR` | SÍ | Agregar selector de mes propio, corregir empty state sin búsqueda (`:74`), responsividad móvil y excluir Genset (`CNT-035`). |
| 61 | `lib/features/admin/presentation/widgets/fleet_announcements_admin_view.dart` | `CORREGIR` | SÍ | Mostrar razón social en vez de slug crudo (`:115`, `ARQ-017`), validar `companyId` no vacío y quitar import directo a `chat/data` (`ARQ-016`). |
| 62 | `lib/features/admin/presentation/widgets/flota_admin_view.dart` | `DIVIDIR` | SÍ | Monolito 2.566 L (`ARQ-015`): separar diálogos tracto/rampla y bloque Genset triplicado, liberar 5 controllers (`PRF-017`) y añadir `estadoOperativo` a tractos. |
| 63 | `lib/features/admin/presentation/widgets/fuel_performance_view.dart` | `DIVIDIR` | SÍ | 1.213 L: añadir carga de combustible tracto/Genset desde Web (`ARQ-009`), corregir dependencia sin selector de `monthlyExpensesProvider` (`:25`), empty state (`:201`) y Modo Claro. |
| 64 | `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart` | `DIVIDIR` | SÍ | Monolito 2.241 L (`ARQ-015`): extraer modales gastos/viajes con soporte Modo Chofer Pasivo (`ARQ-007/009/010`), arreglar `FutureBuilder` en `StatefulBuilder` (`:1265`), alerta 0-KM (`:1902`) y 24 controllers. |
| 65 | `lib/features/admin/presentation/widgets/liquidaciones_admin_view.dart` | `CORREGIR` | SÍ | Corregir 3 crashes (`:213,247,417`, `ARQ-018`), des-acoplar marca Ziyu (`ARQ-017`) y bloquear doble liquidación (`CNT-026`). |
| 66 | `lib/features/admin/presentation/widgets/mantenimiento_admin_view.dart` | `DIVIDIR` | SÍ | 849 L: separar tabs/diálogos; pasar `fechaIngresoTaller`/`fechaResolucion` (`:783,791`, `ARQ-005`), soportar horómetro Genset y Modo Claro (`:35`). |
| 67 | `lib/features/admin/presentation/widgets/monthly_report_exporter.dart` | `CORREGIR` | SÍ | Mover a `domain/services/` (`ARQ-016`), arreglar crash `h['f29']` (`CNT-024`), quitar marca `HEIRLOG-TMS` (`:50`), usar `pw.MultiPage` y escapar CSV. |
| 68 | `lib/features/admin/presentation/widgets/monthly_reports_view.dart` | `DIVIDIR` | SÍ | 982 L: extraer 4 tabs y cálculos; corregir exportación sin filtro de vehículo (`CNT-022`), responsividad y Modo Claro (`:385`). |
| 69 | `lib/features/admin/presentation/widgets/remuneraciones_view.dart` | `CORREGIR` | SÍ | Evitar cuelgue eterno si `config == null` (`:65`, `ARQ-018`), arreglar botón invisible en Modo Claro (`:198`), cast `num→double` y selector compartido. |
| 70 | `lib/features/admin/presentation/widgets/route_comparator_widget.dart` | `CORREGIR` | SÍ | Activo en `ControlTowerView`; formatear decimales, arreglar empate y signo `'+'` (`ARQ-023`). |
| 71 | `lib/features/admin/presentation/widgets/route_elevation_profile_widget.dart` | `CORREGIR` | SÍ | Activo y seguro en matemática; envolver `Row` (`:64,99`) en `Expanded`/`Flexible` (`ARQ-014`). |
| 72 | `lib/features/admin/presentation/widgets/service_requests_inbox_view.dart` | `ELIMINAR` | SÍ | Bandeja legacy desconectada de `viajes`/`Despacho Central`, sin productor en el código (`ARQ-019`). |
| 73 | `lib/features/admin/presentation/widgets/viaticos_admin_view.dart` | `CORREGIR` | SÍ | Agregar creación de viáticos Web (`ARQ-008`), abortar pago si falla cálculo (`:390`, `ARQ-005`), arreglar Modo Claro (`:37,148`) y usar `AdminRepository` (`ARQ-016`). |
| 74 | `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart` | `CORREGIR` | SÍ | Arreglar uploader oculto (`:90,439`, `ARQ-010`), agregar enlace OS manual y override `warningPlate` (`ARQ-005`), des-acoplar marca Ziyu (`ARQ-017`) y Modo Claro. |
| 75 | `lib/features/auth/data/repositories/auth_repository.dart` | `CORREGIR` | SÍ | Bootstrap atómico de `configuraciones_empresa` en `createAdminProfile` (`ARQ-018`), `runTransaction` en invitaciones (`SEC-016`), quitar o cablear `watchInvitationCodes`. |
| 76 | `lib/features/auth/domain/models/company_model.dart` | `CORREGIR` | SÍ | Ampliar con RUT/razón social/logo y consumir `fromMap` vía `currentCompanyProvider` (`ARQ-017`). |
| 77 | `lib/features/auth/domain/models/invitation_model.dart` | `CORREGIR` | SÍ | Agregar `expiresAt` (`SEC-016`) y `empresaNombre` para no exponer el slug técnico (`ARQ-017`). |
| 78 | `lib/features/auth/domain/models/user_model.dart` | `CORREGIR` | SÍ | Quitar backdoor `isSuperAdmin` por email (`SEC-001/002`), añadir `modoOperacion` (`ARQ-008`) y unificar `parseDate`. |
| 79 | `lib/features/auth/presentation/providers/auth_provider.dart` | `CORREGIR` | SÍ | Mover stream `usuarios` a `AuthRepository`, proteger `stopKeepAlive()` con `!kIsWeb` y limpiar suscripciones/cachés en `signOut()` (`ARQ-006`, `SEC-015`). |
| 80 | `lib/features/auth/presentation/screens/login_screen.dart` | `CORREGIR` | SÍ | Agregar `SingleChildScrollView`, recuperación de clave (`SEC-017`), toggle de contraseña y soporte Modo Claro (`ARQ-014`). |
| 81 | `lib/features/auth/presentation/screens/register_profile_screen.dart` | `CORREGIR` | SÍ | Quitar menciones Ziyu/Inostroza (`ARQ-017`), mostrar nombre de empresa en vez de slug (`:90,443`), validar RUT (`CNT-031`) y `mounted` (`PRF-018`). |
| 82 | `lib/features/chat/data/repositories/fleet_chat_repository.dart` | `CORREGIR` | SÍ | Añadir `.autoDispose`, migrar audio PTT a Storage (`PRF-004`) y quitar dependencia `dart:io` en Web. |
| 83 | `lib/features/chat/domain/models/fleet_message_model.dart` | `CORREGIR` | SÍ | Alinear `senderRole` (`'CHOFER'` vs `'DRIVER'`) y retirar campo muerto `activeDestination` (`ARQ-019`). |
| 84 | `lib/features/chat/domain/services/audio_voice_service.dart` | `CORREGIR` | SÍ | Registrar `ref.onDispose`, corregir reproducción en Web, borrar `.m4a` temporales (`PRF-004`) y quitar helpers muertos. |
| 85 | `lib/features/chat/presentation/screens/fleet_chat_screen.dart` | `DIVIDIR` | SÍ | 601+ L: separar tabs; validar resultado de `startRecording()` antes de animar PTT (`ARQ-013`), tope duración, arreglar `"Opus"` (`ARQ-023`), tipar `user` y sacar suscripción de tópico. |
| 86 | `lib/features/driver/domain/services/cabin_routing_service.dart` | `DIVIDIR` | SÍ | 951+ L: aislar `rutas_oficiales`/`infraestructura_vial`/`incidencias_ruta` por `idEmpresa` (`SEC-006`, `ARQ-017`), quitar `saveOfficialRoute` muerto y separar `CabinMissionSegments`. |
| 87 | `lib/features/driver/domain/services/cabin_voice_service.dart` | `MANTENER` | SÍ | Pequeño y limpio; solo retirar `playAlert()` sin uso (`ARQ-019`) y reutilizar instancia `FlutterTts` (`PRF-005`). |
| 88 | `lib/features/driver/domain/services/route_intelligence_service.dart` | `CORREGIR` | SÍ | Activo en `CabinNavigatorScreen:927`; mover queries a repo, usar `originName` y unificar cálculo geométrico (`ARQ-016`). |
| 89 | `lib/features/driver/presentation/screens/cabin_navigator_screen.dart` | `DIVIDIR` | SÍ | Monolito 2.095 L (`ARQ-015`): detener guía si viaje es anulado/reasignado (`ARQ-001/002`), corregir `_isHitoInTramoT2` (`ARQ-004`), mover listener a repo y optimizar 60 FPS (`PRF-020`). |
| 90 | `lib/features/driver/presentation/screens/driver_dashboard_screen.dart` | `DIVIDIR` | SÍ | Monolito 4.129 L (`ARQ-015`): pasar a `ConsumerStatefulWidget`, arreglar escenarios A/B/C (`ARQ-001/002`), hitos (`ARQ-004`), Drawer/diff/shift atómico (`ARQ-012/013`), overflows (`ARQ-014`) y `addPostFrameCallback` (`PRF-007`). |
| 91 | `lib/features/driver/presentation/screens/driver_profile_screen.dart` | `CORREGIR` | SÍ | Arreglar spinner infinito (`:105`), puntaje `100/100` con 0 viajes (`ARQ-014`), duplicación de `TmsBackbone` y overflows. |
| 92 | `lib/features/driver/presentation/screens/monthly_summary_screen.dart` | `CORREGIR` | SÍ | Quitar `admin_provider` (`ARQ-016`), sacar `FutureBuilder` de `build()` y manejar error (`ARQ-014`), arreglar doble KM en relevos (`ARQ-002`) y deduplicar edición KM. |
| 93 | `lib/features/driver/presentation/screens/viaticos_request_screen.dart` | `CORREGIR` | SÍ | Quitar import `admin_provider` (`ARQ-016`), filtrar viajes cancelados, alinear leyenda/bloqueo jornada (`ARQ-013/023`) y quitar `Source.server` (`PRF-025`). |
| 94 | `lib/features/driver/presentation/widgets/end_shift_dialog.dart` | `CORREGIR` | SÍ | Bloquear cierre con viajes `'En Ruta'`, excluir `'Cancelado'`, quitar import `admin` (`ARQ-016`) y corregir `width: 440` fijo (`ARQ-014`). |
| 95 | `lib/features/driver/presentation/widgets/end_trip_dialog.dart` | `CORREGIR` | SÍ | Validar estado/chofer para no resucitar cancelados (`ARQ-001`), exigir ISO 6346/guía en Expo y ocultar contenedor en Carga General (`ARQ-011`), soportar relevo (`ARQ-002`) y sacar query directo. |
| 96 | `lib/features/driver/presentation/widgets/smart_unit_selector.dart` | `MANTENER` | SÍ | Diseño sólido y limpio (`ARQ-024`); solo envolver header `Row` en `Expanded` (`:176`). |
| 97 | `lib/features/driver/presentation/widgets/viaticos_calendar_picker_modal.dart` | `CORREGIR` | SÍ | Envolver contenido en `SingleChildScrollView` y leyenda en `Wrap` (`ARQ-014`); validar `endDate >= startDate` (`CNT-018`). |
| 98 | `lib/features/trips/data/repositories/trip_repository.dart` | `DIVIDIR` | SÍ | 1.070 L sobre 7 colecciones: separar Shift/Trip/Expense/Viatico; transacciones en cierre/relevo/anulación/inicio (`ARQ-001/002/005`), quitar doble odómetro (`CNT-039`), 3 métodos muertos y guardas `idEmpresa`. |
| 99 | `lib/features/trips/domain/models/expense_model.dart` | `MANTENER` | SÍ | Modelo limpio; revisar clasificación IVA boleta/factura (`CNT-003`). |
| 100 | `lib/features/trips/domain/models/shift_model.dart` | `MANTENER` | SÍ | Modelo compacto y limpio. |
| 101 | `lib/features/trips/domain/models/trip_model.dart` | `CORREGIR` | SÍ | Agregar `osNumber` (`ARQ-010`) y `ultimoCambioResumen` (`ARQ-012`), completar `copyWith`, quitar `kmTramo2` muerto y unificar `startDate` (`CNT-001`). |
| 102 | `lib/features/trips/domain/models/vehicle_model.dart` | `MANTENER` | SÍ | Modelo retrocompatible bien estructurado; añadir `ultimoLlenadoFechaAuxiliar` (`CNT-034`). |
| 103 | `lib/features/trips/domain/models/vehicle_spec_catalog.dart` | `MANTENER` | SÍ | Catálogo puro y bien testeado (`ARQ-024`); corregir `8x4` 32 t (`CNT-030`). |
| 104 | `lib/features/trips/domain/models/viatico_model.dart` | `CORREGIR` | SÍ | Alinear estados con Cloud Function (`ARQ-005`) y usar `DateTime.tryParse` en `fechaPago` (`:53`). |
| 105 | `lib/features/trips/domain/services/container_validator.dart` | `MANTENER` | SÍ | Validador ISO 6346 limpio; aceptar categorías `J`/`Z`/`R` (`CNT-032`). |
| 106 | `lib/features/trips/domain/services/distance_service.dart` | `CORREGIR` | SÍ | Desacoplar de asset global multi-tenant (`ARQ-017`), agregar alias puertos (`CNT-038`) y quitar `nearestPort` muerto (`ARQ-019`). |
| 107 | `lib/features/trips/domain/services/fuzzy_search_service.dart` | `CORREGIR` | SÍ | Dejar de cargar clientes de Empresa A globalmente (`ARQ-017`, `SEC-012`) y pre-normalizar índice (`PRF-023`). |
| 108 | `lib/features/trips/domain/services/mop_compliance_service.dart` | `CORREGIR` | SÍ | Corregir clave `configuracionesContenedor` (`:230`), incluir tara contenedor (`CNT-029`) y romper import a `admin` (`ARQ-016`). |
| 109 | `lib/features/trips/domain/services/pdf_service.dart` | `CORREGIR` | SÍ | Quitar marca `HEIRLOG-TMS` y slug crudo `Empresa ID` (`:49,80,183`, `ARQ-017`). |
| 110 | `lib/features/trips/domain/services/route_mission_service.dart` | `DIVIDIR` | SÍ | 585+ L: separar catálogos regionales Biobío (mover a datos del tenant, `ARQ-017`), soportar Impo/Expo/Carga General en `buildMissionLegs` (`ARQ-011`) y quitar `fetchDemElevationProfile` muerto. |
| 111 | `lib/features/trips/domain/services/route_tariff_baseline_service.dart` | `CORREGIR` | SÍ | Tipar `AnomalySeverity` (hoy `dynamic`), eliminar extensión muerta `RouteTariffBaselineExt` (`ARQ-019`) y alinear comentario de redondeo. |
| 112 | `lib/features/trips/presentation/providers/trip_draft_provider.dart` | `CORREGIR` | SÍ | Aislar clave por `idEmpresa`+`uid`, corregir carrera async en `build()` y agregar `try/catch` en `json.decode` (`ARQ-013`). |
| 113 | `lib/features/trips/presentation/providers/trip_provider.dart` | `CORREGIR` | SÍ | Sacar Firestore directo de `driverRoadMasterBundleProvider` (`ARQ-015`), quitar `totalExpensesProvider` muerto (`ARQ-019`) y agregar `.autoDispose` (`PRF-012`). |
| 114 | `lib/features/trips/presentation/screens/expense_form_screen.dart` | `DIVIDIR` | SÍ | 831+ L: extraer `ExpenseFuelGuardLogic`, corregir mutaciones en `build()`, lock `_isLoading` + `try/catch`, import `admin` (`ARQ-016`) y rendimiento Full Tank (`CNT-033`). |
| 115 | `lib/features/trips/presentation/screens/retro_trip_form_screen.dart` | `CORREGIR` | SÍ | Corregir pérdida de patente manual (`:330`, `ARQ-013`), `StreamBuilder` en `build()` (`PRF-011`), `tipoOperacion`, `MEDLOG TRUCK` fijo (`ARQ-017`) y flujo aprobación (`CNT-016`). |
| 116 | `lib/features/trips/presentation/screens/shift_start_screen.dart` | `ELIMINAR` | SÍ | Pantalla huérfana (ruta `/start-shift` tiene 0 navegaciones; reemplazada por modal en `DriverDashboardScreen`, `ARQ-019`). |
| 117 | `lib/features/trips/presentation/screens/trip_form_screen.dart` | `DIVIDIR` | SÍ | 1.153+ L: agregar `tipoOperacion` Impo/Expo/Carga General (`ARQ-011`), quitar `MEDLOG TRUCK`/Biobío (`ARQ-017`), arreglar `ActionChip` (`ARQ-013`), guarda turno y formatters duplicados. |
| 118 | `lib/features/trips/presentation/widgets/axle_schematic_widget.dart` | `MANTENER` | SÍ | `CustomPainter` limpio y autocontenido (`ARQ-024`); corregir etiqueta `RSRDRD` (`CNT-030`). |

---

### 12.2 `functions/`, `scripts/`, `web/`, `analysis_options.yaml` y `test/` — 18 Archivos Activos

| # | Archivo | Dictamen | En Git | Motivo Conciso |
|---:|---|---|:---:|---|
| 119 | `functions/index.js` | `DIVIDIR` | SÍ | Separar por dominio; eliminar `syncLiotGps`/`analyzeProfitability` (`ARQ-019`), autenticar `publishAppUpdate` (`SEC-013`), arreglar `onTripFinished`/`onIncidenceCreated` (`ARQ-005`, `CNT-039`), agregar trigger FCM `onViajeWrite` (`ARQ-006`) y migrar sintaxis v1→v2 (`ARQ-021`). |
| 120 | `functions/package.json` | `CORREGIR` | SÍ | Alinear `firebase-functions` v5/v2 y agregar script `test` para `firebase-functions-test` (`ARQ-021/022`). |
| 121 | `scripts/publicar_ota.js` | `ARCHIVAR` | SÍ | Script local acoplado a repo personal/Windows `gh.exe`/token local; reemplazar por GitHub Actions (`ARQ-020`). |
| 122 | `web/index.html` | `CORREGIR` | SÍ | Quitar `"A new Flutter project."`, unificar branding (`ARQ-017`) y retirar JSONP inseguro (`SEC-018`). |
| 123 | `web/manifest.json` | `CORREGIR` | SÍ | Quitar `"A new Flutter project."`, alinear marca y color de splash `#090A0D` (`ARQ-017`). |
| 124 | `analysis_options.yaml` | `CORREGIR` | SÍ | Activar reglas críticas (`unawaited_futures`, `cancel_subscriptions`, `close_sinks`, `use_build_context_synchronously`, `strict-casts`, `avoid_print`; `ARQ-021`). |
| 125 | `test/analyze_excel.dart` | `ELIMINAR` | SÍ | Stub vacío de 2 líneas (`void main() {}`, `ARQ-022`). |
| 126 | `test/bloque_4a_test.dart` | `CORREGIR` | SÍ | Renombrar por dominio y desacoplar de `dispatch_central_view.dart` (`ARQ-022`). |
| 127 | `test/bloque_4b_test.dart` | `CORREGIR` | SÍ | Renombrar/fusionar solape con `smart_unit_selector_test.dart` y desacoplar de `expense_form_screen.dart` (`ARQ-022`). |
| 128 | `test/bloque_5a_test.dart` | `CORREGIR` | SÍ | Renombrar por dominio y desacoplar de `driver_dashboard_screen.dart` (`ARQ-022`). |
| 129 | `test/cierre_mensual_service_test.dart` | `MANTENER` | SÍ | Suite determinística de alta calidad (`ARQ-022/024`; ajustar casos UTM tras `CNT-007`). |
| 130 | `test/dispatch_draft_provider_test.dart` | `MANTENER` | SÍ | Suite limpia y bien enfocada (`ARQ-022/024`). |
| 131 | `test/fix_6b_mission_segments_test.dart` | `CORREGIR` | SÍ | Renombrar y ampliar con casos Impo/Expo/Carga General (`ARQ-011/022`). |
| 132 | `test/mop_compliance_service_test.dart` | `CORREGIR` | SÍ | Agregar cobertura de `configuracionesContenedor`, tara contenedor y casos sin rampla (`ARQ-022`, `CNT-029/030`). |
| 133 | `test/road_master_score_test.dart` | `MANTENER` | SÍ | Suite determinística limpia (`ARQ-022`). |
| 134 | `test/smart_unit_selector_test.dart` | `MANTENER` | SÍ | Suite limpia y bien estructurada (`ARQ-022/024`). |
| 135 | `test/vehicle_spec_catalog_test.dart` | `MANTENER` | SÍ | Suite completa de especificaciones y compatibilidad (`ARQ-022/024`). |
| 136 | `test/widget_test.dart` | `CORREGIR` | SÍ | Renombrar a `distance_service_test.dart` (no prueba widgets) y crear widget tests reales (`ARQ-022`). |

---

### 12.3 `scratch/` (42), `docs/` Antiguos (5), `backups/` (15) y Archivos Raíz Propios (8) — 70 Archivos

| Familia / Archivo | Conteo | Dictamen | En Git | Motivo Conciso |
|---|---:|---|:---:|---|
| `scratch/publish_*.js` (`publish_github_ota`, `publish_ota`, `publish_v1_0_2..9`, `publish_v1_1_2..11`) | 19 | `ELIMINAR` | NO | Scripts OTA desechables con token GitHub OAuth `gho_...` hardcodeado (`SEC-011`, `ARQ-020`). |
| `scratch/fix_firestore_v1_1_3.js`, `scratch/update_firestore_v1_0_2.js` | 2 | `ELIMINAR` | NO | Parches puntuales ya aplicados sobre Firestore OTA (`ARQ-020`). |
| `scratch/check_wialon_geofences.py` | 1 | `ELIMINAR` | NO | Script diagnóstico con token Wialon de producción hardcodeado (`ARQ-020`). |
| `scratch/test_fcm.js` | 1 | `ELIMINAR` | NO | Prueba manual puntual de envío FCM (`ARQ-020`). |
| `scratch/` parches de código (`add_fleet_notification`, `apply_fixes_v2`, `fix_chat_errors`, `fix_dead_code`, `fix_deprecations`, `fix_kIsWeb`, `patch_*` ×10, `update_admin_dashboard`, `update_drawer`, `update_router`) | 19 | `ELIMINAR` | NO | Scripts temporales de edición masiva ya consumidos (`ARQ-020`). |
| `docs/audit_raw_blocks.json` | 1 | `ELIMINAR` | NO | Salida cruda intermedia (1.350 L) de auditoría v1 reemplazada por `docs/auditoria_v2/`. |
| `docs/AUDITORIA_COMPLETA_34_BLOQUES.md`, `AUDITORIA_SISTEMA_ACTUAL.md`, `MAPA_MAESTRO_FUNCIONES.md`, `PLAN_MAESTRO_TRABAJO.md` | 4 | `ARCHIVAR` | SÍ | Documentación histórica v1 (oct–nov 2026); mover a `docs/archive/` para no confundir con `docs/auditoria_v2/`. |
| `backups/firestore_2026-11-25/*.json` (15 colecciones: `app_version`, `config_empresas`, `configuraciones_empresa`, `cotizaciones`, `empresas`, `gastos`, `incidencias`, `infraestructura_vial`, `jornadas`, `liquidaciones`, `service_requests`, `usuarios`, `vehiculos`, `viajes`, `viaticos`) | 15 | `ARCHIVAR` | NO | Dump completo real de producción (30.794 L con PII y facturación); sacar del workspace a almacenamiento cifrado (`ARQ-020`). |
| `ziyu_converted.csv` | 1 | `ELIMINAR` | SÍ | Datos reales de liquidación Ziyu (\$1.308.840) rastreados en Git (`SEC-011`, `ARQ-020`). |
| `Listado OS factura 14137.xlsx` | 1 | `ELIMINAR` | SÍ | Planilla real de factura rastreada en Git (`ARQ-020`). |
| `JH-BZ-64.wlp` | 1 | `ELIMINAR` | NO | Export Wialon real del camión DAF `JH-BZ-64` con SIM `+56934432276` e IMEI (`ARQ-020`). |
| `clientes_limpio_mayusculas.txt` | 1 | `ELIMINAR` | SÍ | Duplicado exacto en raíz de `assets/clientes_limpio_mayusculas.txt` (3.646 clientes reales, `ARQ-020`). |
| `distancias_clientes_puertos.xlsx` | 1 | `ARCHIVAR` | SÍ | Planilla comercial de 233 KB; retirar de Git y resguardar fuera del repo (`ARQ-020`). |
| `install_n8n_d.ps1` | 1 | `ELIMINAR` | SÍ | Script personal de instalación de n8n en `D:\n8n_servidor`, ajeno al proyecto (`ARQ-020`). |
| `PLAN_MAESTRO_BITACORA_TMS.md` | 1 | `ARCHIVAR` | SÍ | Snapshot histórico del 26-oct-2026; mover a `docs/archive/`. |
| `README.md` | 1 | `CORREGIR` | SÍ | Plantilla Flutter vacía (`10 L`); documentar arquitectura, setup, scripts y variables del producto. |
| **Nota crítica Git fuera del censo de 378 filas:** `functions/node_modules/**` (12.730 archivos) y `android/build/reports/configuration-cache/.../configuration-cache-report.html` (1 archivo) | *(12.731)* | `ELIMINAR` (del índice Git) | SÍ | Des-rastrear con `git rm -r --cached` y agregar a `.gitignore` (`ARQ-020`). |

---

## Sección 13 — Tabla Priorizada de Remediación (P0 a P3 — Solo Plan, Sin Modificar Código)

| Prioridad | Ventana Sugerida | Hallazgos Cubiertos | Acciones Clave (Pragmáticas) | Resultado Operativo / Comercial |
|---|---|---|---|---|
| **P0 — Bloqueantes de Operación y Limpieza Git** | **Semana 1** *(4–5 días)* | `ARQ-001`, `ARQ-002`, `ARQ-003`, `ARQ-004`, `ARQ-005`, `ARQ-006`, `ARQ-020` *(junto a `SEC-017`, `CNT-039`)* | 1. Limpiar índice Git (`functions/node_modules/`, planillas reales, `android/build`) + reforzar `.gitignore` + sacar `backups/` y `scratch/`.<br>2. Blindar máquina de estados de `viajes` (transacción en cierre que impide resucitar `'Cancelado'`, `CabinNavigatorScreen` sale ante anulación/reasignación, tarjeta anulada roja en Cabina, botón `Despachar`/`Retomar` para `'Borrador'`).<br>3. Corregir reasignación/relevo en ruta: consultar viajes activos por `idChofer` + actualizar `idJornada`/`driverName` + `kmTramoA`/`kmTramoB`.<br>4. Unificar `enum TripMilestone` (arreglar T1→T2, retroceso `'En Planta / Carga'` y highlight Finalizar), pasar fechas de taller en Incidencias y abortar pago `$0` en Viáticos.<br>5. Crear trigger FCM `onViajeWrite`, handler de tap de notificaciones y `hasError` en `AppRouter`. | **Cero viajes zombis/anulados en cabina**, relevos y reasignaciones funcionales, borradores despachables y repositorio limpio sin datos reales ni `node_modules`. |
| **P1 — Autonomía 100% Web y Multi-Tenant Comercial** | **Semanas 2–3** *(5–7 días)* | `ARQ-007`, `ARQ-008`, `ARQ-009`, `ARQ-010`, `ARQ-011`, `ARQ-017`, `ARQ-018` | 1. **Modo Chofer Pasivo completo:** alta de chofer pasivo sin APK (`conductores_view`), `WebFinalizeTripDialog` + acciones Iniciar/Hito en `Despacho Central`, `WebExpenseFormDialog` (chofer, semirremolque, tracto/Genset, odómetro, `isFullTank`, `tripId`), creación de viáticos desde Web y campo `osNumber` + override `warningPlate` + fix uploader Ziyu.<br>2. **Onboarding Empresa B <10 min:** bootstrap atómico de `configuraciones_empresa` en `createAdminProfile`, empty states con CTA en 7 pantallas, fix 3 crashes en `Liquidaciones` y desacoplar CSV de ModoGPS.<br>3. **Des-acoplamiento Multi-Tenant:** nuevo `applicationId` comercial, marca única + `currentCompanyProvider`, feature flags Ziyu/GPS/IA, retirar botón OTA global de `ConfigAdminView`, retirar catálogos Biobío/Medlog globales.<br>4. Unificar `tipoOperacion` (`Importación`/`Exportación`/`Carga General`) en Web, `TripFormScreen`, `RouteMissionService` y `EndTripDialog`. | **Flotas con choferes pasivos (solo Ziyu) operan 100% desde Web** y **Empresa B puede registrarse y despachar en <10 minutos** sin ver datos de otro cliente. |
| **P2 — Desdoblamiento Pragmático, Código Muerto y Tests** | **Semanas 4–5** *(5–6 días)* | `ARQ-012`, `ARQ-013`, `ARQ-015`, `ARQ-016`, `ARQ-019`, `ARQ-021`, `ARQ-022` | 1. Implementar **Set Mínimo de 6 suites de regresión** (máquina de estados, relevos, Impo/Expo, Modo Pasivo, onboarding Empresa B y Cloud Functions) + borrar `test/analyze_excel.dart` y renombrar tests `bloque_*`.<br>2. Eliminar módulo legacy `Solicitudes IA`, `gps_harvest_service.dart`, `syncLiotGps`, `analyzeProfitability`, `shift_start_screen.dart` y 20+ símbolos muertos.<br>3. Extraer de los 6 monolitos (al intervenirlos) los componentes críticos, unificar `config_empresas` → `configuraciones_empresa`, romper imports `driver/trips → admin_provider` y consolidar `SharedMonthSelector`/`SharedVehicleSelector`/`ClpFormatter`.<br>4. Guardar `ultimoCambioResumen` para banner `requiereConfirmacionCambio`, hacer atómico `Iniciar Jornada y Tomar Servicio`, limpiar `static`/drafts y activar reglas estrictas en `analysis_options.yaml`. | **Base mantenible, sin código muerto ni duplicación crítica**, con red de pruebas automáticas y `flutter analyze` estricto. |
| **P3 — Pulido UX Cabina, Modo Claro y CI/CD** | **Mes 2** *(2–3 días)* | `ARQ-014`, `ARQ-023`, `ARQ-024` | 1. Clamping `textScaler` (`0.9–1.25`) en `MaterialApp.builder` y corrección de los 15 hotspots de overflow + `MonthlySummaryScreen`/`DriverProfileScreen` error states y puntaje 0 viajes.<br>2. Migrar colores fijos en 9 vistas a `context.palette` (Modo Claro 100% legible).<br>3. Leer versión real con `PackageInfo`, corregir textos menores (`Opus`, `RouteComparatorWidget`, `Flota`) y reemplazar `scripts/publicar_ota.js` por GitHub Actions + `README.md` real. | **Experiencia pulida nivel SaaS comercial** en celulares Android de choferes mayores y oficinas con tema claro. |

