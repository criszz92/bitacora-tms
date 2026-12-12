# Auditoría Total v2 — Fase 3: Optimización de Batería (APK), GPS, Memoria y Costos Firebase

- **Proyecto:** Bitácora TMS (`d:\bitacora`)
- **Rama / Commit auditado:** `main` · `f18617c`
- **Fecha de auditoría:** 12 de diciembre de 2026
- **Modalidad:** **Solo lectura estricta** (cero modificaciones a código fuente, tests, reglas, índices, scripts, configs o assets).
- **Especialidades aplicadas:**
  1. **Ingeniero Senior Android / Flutter Performance:** batería en turnos de 10–14 h, foreground services, wake locks, Doze Mode, restricciones OEM (Xiaomi/HyperOS, Samsung OneUI, Motorola), ciclo de vida/`dispose()`, GPU (`FlutterMap`, `MapLibreMap`, `BackdropFilter`), arranque y resiliencia offline en carretera.
  2. **Arquitecto Firebase / FinOps (Spark & Blaze):** listeners, lecturas/escrituras facturables, lecturas ocultas `get()`/`exists()` en `firestore.rules` y `storage.rules`, índices compuestos (`firestore.indexes.json`), caché local, Cloud Functions y proyección multi-tenant.
- **Cobertura verificada (`F3-Perf` en `00_censo_archivos.md`):**
  - `lib/`: **118 / 118 archivos (100%)** → `91 [x]` con impacto en batería, GPS, red, Firebase, memoria, estado o UI + `27 [N/A]` confirmados triviales/DTOs tras lectura.
  - Configuración / Backend / Índices: **8 / 8 archivos (100%)** → `8 [x]` (`firestore.rules`, `storage.rules`, `firestore.indexes.json`, `functions/index.js`, `AndroidManifest.xml`, `build.gradle.kts`, `web/index.html`, `pubspec.yaml`).
  - **Total Fase 3:** **126 archivos** revisados línea por línea.
- **Trazabilidad con Fases 1 y 2:** Para hallazgos ya abiertos (`SEC-027`, `SEC-028`, `SEC-029`, `SEC-031`, `SEC-034`, `CNT-017`, `CNT-033`, `CNT-034`, `CNT-036`, `CNT-039`) se referencia su ID sin repetir su ficha base, profundizando su **cuantificación numérica exacta** y documentando todos los hallazgos nuevos de rendimiento.

---

## Vector 1 — GPS, Servicio en Segundo Plano y Batería Android (Turno de 12 h)

### PRF-001 · [CRÍTICO] · (BATERÍA) · `Ref: SEC-029`
**Doble Foreground Service + `enableWakeLock: true` durante 12 h continuas (incluso detenido 5 h), `prefs.reload()` + notificación cada 10 m (~2,2 Hz) y suscripción GPS sin cancelar**
- **Ubicación exacta:** `lib/core/services/location_service.dart:221-223,252-300,347-360,444-463`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:114,131,1074-1078`.
- **Qué ocurre hoy (técnico breve):**
  1. Al abrir turno, `startKeepAlive()` arranca `flutter_background_service` (`foregroundServiceNotificationId: 888`) y `onStart()` abre **de inmediato** `Geolocator.getPositionStream(AndroidSettings(accuracy: LocationAccuracy.high, distanceFilter: 10, foregroundNotificationConfig: ForegroundNotificationConfig(..., enableWakeLock: true)))` — **sin `intervalDuration`** y creando un **segundo Foreground Service** interno de Geolocator con **CPU WakeLock permanente**, incluso cuando `!isTracking` (sin viaje) o cuando el camión espera 5 horas detenido en puerto/planta (impidiendo que Android entre a Doze Mode).
  2. En cada avance de 10 m (`2,2 Hz` a 80 km/h), el isolate ejecuta `await prefs.reload()` (lectura XML disco), 3× `await prefs.setDouble(...)` (escrituras disco), `setForegroundNotificationInfo(...)` (binder IPC a SystemUI **2,2 veces/seg**, sujeto a throttling en Android 12–15) y `service.invoke('update', ...)`.
  3. `onStart()` no guarda la `StreamSubscription` de `Geolocator`, por lo que `stopService` (`:221-223`) llama `service.stopSelf()` sin cancelar el stream/wakelock; además `Cerrar Sesión` (`driver_dashboard_screen.dart:1074-1078`) **no invoca `stopKeepAlive()`**.
- **Medición / estimación concreta:** En un turno de 12 h / 300 km: **30.000 `prefs.reload()` + 90.000 escrituras a `SharedPreferences` + 30.000 actualizaciones de notificación** + **12 h de CPU WakeLock + GNSS `high` activo 100% del turno**. Consumo estimado solo de este servicio: **`~28–38%` de batería en 12 h** en un celular estándar de 5.000 mAh (incluyendo **`~10–14%` desperdiciados en 5 h detenido esperando carga**).
- **Qué nota el chofer o el dueño en la vida real:** El celular del chofer se calienta en el bolsillo incluso mientras espera 5 horas en fila de puerto, la batería no llega al final del turno de 12 h sin cargador permanente, y al cerrar sesión la notificación y el GPS pueden quedar chupando batería en la casa.
- **Optimización exacta recomendada:** Eliminar el `foregroundNotificationConfig` redundante de Geolocator (quitar `enableWakeLock: true`, ya existe el FGS principal), desactivar el stream GPS cuando `!isTracking` o cuando el camión lleva `>5 min` con velocidad `<3 km/h` (pasar a verificación pasiva cada 60–120 s por red/geofence), reemplazar `prefs.reload()` por paso de estado vía IPC `service.on(...)`, actualizar notificación máx. cada 30 s o 500 m, guardar y cancelar la `StreamSubscription` en `stopService` y llamar `stopKeepAlive()` al cerrar sesión.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-002 · [CRÍTICO] · (BATERÍA)
**Fallback GPS en `bestForNavigation` + `distanceFilter: 0` (1 Hz perpetuo), falta de `WidgetsBindingObserver` en Navegador (rompe traza al minimizar) y sin protección OEM Xiaomi/Samsung/Motorola**
- **Ubicación exacta:** `lib/core/services/location_service.dart:74,89-106`, `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:169,260`, `android/app/src/main/AndroidManifest.xml:11,22-24`.
- **Qué ocurre hoy (técnico breve):**
  1. En `LocationService.watchUnifiedPositions()` (`:94-98`), cuando `bgRunning == false`, abre `LocationSettings(accuracy: LocationAccuracy.bestForNavigation, distanceFilter: 0)` (contradiciendo el comentario `:89` de `10 m`): emite a **1 Hz continuo** incluso detenido. Además, como verifica `service.isRunning()` una sola vez (`:74`), si el FGS arranca después, **coexisten 2 streams hardware GPS simultáneos**.
  2. `CabinNavigatorScreen` llama `LocationService.setCabinForeground(true)` en `initState` (`:169`) y `false` solo en `dispose()` (`:260`), **sin implementar `WidgetsBindingObserver`**: si el chofer minimiza la app o apaga la pantalla, `isCabinForeground` queda pegado en `true` y **bloquea silenciosamente la subida de puntos GPS** (`location_service.dart:307`), mientras el navegador sigue procesando en background.
  3. `CabinNavigatorScreen` **no usa `wakelock_plus`** (no está en `pubspec.yaml`), por lo que la pantalla se apaga en plena navegación en cabina.
  4. `AndroidManifest.xml:11` declara `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, pero **jamás se solicita en runtime** en todo el repo, y `<service ... BackgroundService>` (`:22-24`) carece de `android:stopWithTask="false"`.
- **Medición / estimación concreta:** En fallback `bestForNavigation` (`distanceFilter: 0`): **43.200 ticks GPS en 12 h** (drenaje adicional **`+15–22%` batería/12 h**). En teléfonos Xiaomi/HyperOS, Samsung OneUI y Motorola, al deslizar la app o tras 15–30 min con pantalla bloqueada sin exención de batería ni `stopWithTask="false"`, Android mata el proceso silenciando alertas de romanas y el conteo de KM.
- **Qué nota el chofer o el dueño en la vida real:** En ruta la pantalla del navegador se apaga sola; si el chofer minimiza para contestar WhatsApp pierde el registro de ruta; y en celulares Xiaomi/Samsung la app se cierra sola a mitad de turno.
- **Optimización exacta recomendada:** Corregir el fallback a `LocationAccuracy.high, distanceFilter: 25` y cerrarlo automáticamente si arranca el FGS; implementar `WidgetsBindingObserver` en `CabinNavigatorScreen` para alternar `setCabinForeground` y pausar renderizado al ir a background; agregar `wakelock_plus` exclusivamente en `CabinNavigatorScreen` (con `disable()` en `paused`/`dispose`); añadir `android:stopWithTask="false"` en `AndroidManifest.xml` y un asistente guiado de exención de batería OEM al iniciar el primer turno.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-003 · [ALTO] · (BATERÍA)
**Duplicidad total de rastreo: el teléfono graba `viajes/{id}/puntos` (colección 100% write-only con 0 lectores) mientras descarga telemetría satelital ModoGPS/Wialon cada 8 s (`81–324 MB/12 h`)**
- **Ubicación exacta:** `lib/core/services/location_service.dart:307-337`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:1778,2513`, `lib/features/admin/domain/services/modogps_service.dart:13-32`.
- **Qué ocurre hoy (técnico breve):**
  1. Verificado mediante búsqueda exhaustiva en todo `lib/` y `functions/`: **`viajes/{tripId}/puntos` tiene exactamente 0 lectores** (ninguna vista, reporte ni función lee esa subcolección; todo historial de rutas se obtiene de ModoGPS/Wialon vía `fetchTripInterval`). Sin embargo, el teléfono del chofer sube 1 documento cada 30 m en segundo plano.
  2. Simultáneamente, `DriverDashboardScreen` suscribe `singleVehicleGpsProvider(plate)` cada **8 s** (incluso en tarjetas de viajes **ya completados**, porque `:1778` corre antes del `if (isEnRuta)` de `:1780`!), descargando la flota completa de Wialon (`flags: 3150849`) sobre 4G las 12 horas.
- **Medición / estimación concreta:** Por camión en 1 turno de 12 h / 300 km:
  - `viajes/{id}/puntos` (write-only): **10.000 escrituras/día + 800 lecturas ocultas en reglas** = **0 valor funcional** (con 5 camiones = **50.000 escrituras/día = 2,5× el tope Spark** tirados a la basura!).
  - Polling Wialon cada 8 s: **5.400 requests HTTP/12 h** × 15–60 KB = **`81–324 MB` de datos móviles 4G/día por chofer** (`2,1–8,4 GB/mes` solo de polling!) + radio celular despierta permanentemente (`+12–18%` batería/12 h).
- **Qué nota el chofer o el dueño en la vida real:** Se le acaba el plan de datos 4G al chofer a mitad de mes, la batería se drena manteniendo dos rastreos paralelos y la empresa revienta el plan gratuito de Firebase guardando coordenadas que ninguna pantalla muestra.
- **Optimización exacta recomendada:** **Desactivar por completo la subida a `viajes/{id}/puntos`** cuando la empresa usa ModoGPS/Wialon (o si se requiere respaldo sin antena satelital, guardar máximo 1 doc cada 500 m agrupando 20 puntos en 1 array → baja de 10.000 a **30 escrituras/día**, `-99,7%`). En `DriverDashboardScreen`, eliminar `singleVehicleGpsProvider` de tarjetas completadas, espaciar polling a 30 s (pausado en background) y pedir solo la unidad del chofer (no toda la flota).
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

## Vector 2 — CPU, Audio PTT, Voz TTS, Notificaciones y Datos Móviles (4G)

### PRF-004 · [CRÍTICO] · (COSTO FIREBASE) · `Ref: SEC-028, SEC-031, SEC-034`
**Chat PTT Base64 sin tope de duración (crash 1 MiB a ~6m 15s), streams permanentes sin `.autoDispose` (~9,9 GB/mes egress), amplificación $N^2$ en `markAsRead` y fuga permanente de `.m4a` en disco**
- **Ubicación exacta:** `lib/features/chat/domain/services/audio_voice_service.dart:9-11,45-53,79-85,118-122,137-140`, `lib/features/chat/data/repositories/fleet_chat_repository.dart:14,35-39,89-116`, `lib/features/chat/presentation/screens/fleet_chat_screen.dart:46-60,159-168,381`.
- **Qué ocurre hoy (técnico breve):**
  1. Graba en `AudioEncoder.aacLc` `.m4a` (`16 kbps`, `16 kHz`, mono — NO Opus como muestra la UI `:483`) **sin límite de duración** (`_recordTimer` crece sin tope) ni validación `< 1 MiB` antes de `add()` Base64 en Firestore.
  2. `fleetMessagesStreamProvider` (`fleet_chat_repository.dart:14`) **NO usa `.autoDispose`**: tras entrar al chat 1 vez, los 2 canales (`announcements` + `fleet_chat`, 70 docs con Base64) permanecen abiertos toda la jornada en cada celular.
  3. `markAsRead` dentro de `ListView.builder` (`fleet_chat_screen.dart:159-168`, ref `SEC-031`) muta `readBy` con `arrayUnion`, provocando re-emisión del documento completo (con su Base64!) a todos los $N$ choferes conectados (**fan-out $N^2$**).
  4. `audioVoiceServiceProvider` no registra `ref.onDispose(service.dispose)` → `AudioRecorder` y `AudioPlayer` nunca se liberan; `FleetChatScreen.dispose()` no detiene audio/grabación; `PTT_*.m4a` (enviados y `<1 s`) y `playback_*.m4a` (uno nuevo por cada Play!) **jamás se borran del disco**; y `:381` compara strings Base64 completos (`50–200 KB`) en cada rebuild.
- **Medición / estimación concreta:**
  - Tamaño Base64 real: `~2,67 KB/s + 4 KB` → 30 s = `~84 KB`; 60 s = `~165 KB`; `~375 s` = **>1 MiB (crash Firestore)**.
  - Con 20 choferes × 15 audios/día (20 s ≈ 55 KB): `300 W/día`, `~10.200 R/día`, **`~330 MB/día = ~9,9 GB/mes` egress (99% de la cuota mensual Spark de 10 GiB!)**.
  - `markAsRead` fan-out (30 choferes × 5 avisos/día): `150 W/día + 4.500 R/día` (con 50 choferes × 10 avisos = **`25.000 R/día`**, 50% de Spark!).
  - Disco: **20–150 MB/mes** de `.m4a` huérfanos acumulados en caché temporal del teléfono.
- **Qué nota el chofer o el dueño en la vida real:** Un audio largo falla al enviar; el chat llena la memoria del teléfono y consume el 100% del límite gratuito mensual de tráfico de Firebase; si el chofer sale del chat mientras escucha un audio, el audio sigue sonando solo.
- **Optimización exacta recomendada:** Auto-detener grabación a **30 s** (`maxBytes ≤ 100 KB`), migrar binarios PTT a **Firebase Storage** (guardando solo URL en Firestore; `pubspec.yaml:68` ya lo incluye!) con lifecycle TTL de 30 días, agregar `.autoDispose` a `fleetMessagesStreamProvider`, registrar `ref.onDispose(service.dispose)`, borrar `PTT_*.m4a` tras envío/cancelación y reusar un único `playback_current.m4a`, comparar `msg.id` en `:381`, y reemplazar `readBy` por un timestamp `lastReadAt` en `usuarios/{uid}` (elimina $N^2$ → baja de `25.000` a `50 R/día`).
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-005 · [ALTO] · (BATERÍA) · `Ref: SEC-034`
**Clientes HTTP efímeros sin connection pooling ni `.timeout()`, tiles 3D `tilt: 52°` por 4G (~25–90 MB/12 h) y `FlutterTts` recreado por cada viaje**
- **Ubicación exacta:** `lib/features/admin/domain/services/wialon_caller_stub.dart:5`, `lib/features/driver/domain/services/cabin_routing_service.dart:191,634`, `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:75,81,330-332`, `lib/features/trips/domain/services/route_mission_service.dart:425,605`, `lib/features/admin/domain/services/ai_analytic_service.dart:54`, `lib/features/admin/domain/services/tax_indicator_service.dart:9`, `lib/features/driver/domain/services/cabin_voice_service.dart:6`.
- **Qué ocurre hoy (técnico breve):**
  1. Todas las llamadas externas (`wialon_caller_stub`, `cabin_routing_service`, `route_mission_service`, `ai_analytic_service`, `tax_indicator_service`) usan funciones top-level `http.get()`/`http.post()`, creando y destruyendo un `IOClient` + handshake TCP/TLS completo en cada petición (incluyendo 25 lotes en serie en `fetchTripInterval` y cada 8 s en cabina) y **sin `.timeout()`** en Wialon, Groq y `mindicador.cl` (`SEC-034`).
  2. `CabinNavigatorScreen` carga tiles vectoriales 3D (`tiles.openfreemap.org/styles/dark`) con `tilt: 52.0` (`:330-332`), multiplicando 2,5–3× los tiles visibles hacia el horizonte sin packs offline.
  3. `CabinVoiceService` instancia un nuevo `FlutterTts()` en cada apertura de `CabinNavigatorScreen` (`:81`), ejecutando `getVoices` repetidamente y sin `dispose()`.
- **Medición / estimación concreta:** Handshake TLS nuevo cada 8 s = **~5.400 handshakes/12 h** (+150–350 ms latencia/req y radio celular en estado de alta potencia). Tiles 3D en 300–600 km = **`25–90 MB` de 4G/12 h**. En zona con 4G degradada, un socket colgado sin `.timeout()` bloquea `EndTripDialog`/`EndShiftDialog` por **30–120 s**.
- **Qué nota el chofer o el dueño en la vida real:** Consumo alto de 4G en carretera (total combinado **110–420 MB/turno de 12 h por chofer**), demoras al cerrar viajes en zonas rurales y calentamiento del teléfono con el mapa 3D.
- **Optimización exacta recomendada:** Compartir un `http.Client` persistente (con HTTP Keep-Alive, `ref.onDispose(client.close)` y `.timeout(Duration(seconds: 10))`), ofrecer modo mapa 2D liviano (`tilt: 0`, `-60%` tiles 4G y GPU) y convertir `CabinVoiceService` en singleton reutilizable.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-006 · [MEDIO] · (COSTO FIREBASE)
**Escritura redundante de `fcmToken` en cada arranque/login y re-evaluación completa de `infraestructura_vial` cada 10 m en `RouteLiveMonitor`**
- **Ubicación exacta:** `lib/core/services/push_notification_service.dart:135-147,255`, `lib/features/auth/presentation/providers/auth_provider.dart:49`, `lib/core/utils/route_live_monitor.dart:70-224`.
- **Qué ocurre hoy (técnico breve):**
  1. Al iniciar sesión, `auth_provider.dart:49` llama `await PushNotificationService.syncToken()` **y** el listener `authStateChanges()` (`push_notification_service.dart:135-147`) vuelve a guardar `fcmToken` en `usuarios/{uid}` sin comprobar si cambió → **2 escrituras por login** + **1 escritura en cada arranque en frío**, disparando además la cascada de recreación de `GoRouter` (`PRF-016`).
  2. `route_live_monitor.dart:70-224` recorre el 100% de `puntosInfraestructuraProvider` (todos los peajes/romanas/restricciones de Chile) cada 10 m (y cada 8 s vía ModoGPS) calculando Haversine + proyección ortogonal en el main isolate, y emite un nuevo `RouteMonitorState` en **cada tick** aunque no haya alertas ni cambios (`:222`).
- **Medición / estimación concreta:** En 300 km con 200 puntos viales: `30.000 ticks × 200 puntos =` **6.000.000 cálculos trigonométricos Haversine/día en main isolate** + 30.000 emisiones innecesarias de estado disparando rebuilds en `DriverDashboardScreen`.
- **Qué nota el chofer o el dueño en la vida real:** Consumo extra de CPU/batería en conducción continua y micro-tirones al desplazarse por el dashboard durante el viaje.
- **Optimización exacta recomendada:** Persistir el último `fcmToken` guardado en `SharedPreferences` y escribir en Firestore solo si difiere (y quitar la llamada duplicada de `auth_provider.dart:49`). En `RouteLiveMonitor`, aplicar pre-filtro bounding-box (`|Δlat| < 0.05°`, `|Δlng| < 0.05°` antes de Haversine), evaluar máx. cada 50 m/5 s, y emitir en `controller.add` **solo cuando cambien `activeAlerts` o `passedTolls`**.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

## Vector 3 — Streams Firestore y Lecturas/Escrituras Facturables

### PRF-007 · [CRÍTICO] · (COSTO FIREBASE)
**`DriverDashboardScreen` dispara `AppUpdateService.checkForUpdate()` (`app_version.get()`) en `addPostFrameCallback` en CADA rebuild (cada 10 m / 8 s)**
- **Ubicación exacta:** `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:100,124-136,1778,2264,2513`, `lib/core/services/app_update_service.dart:52`.
- **Qué ocurre hoy (técnico breve):** `DriverDashboardScreen` es un `ConsumerWidget` monolítico de 4.129 líneas sin estado propio. En `build()` (`:124-136`), programa `WidgetsBinding.instance.addPostFrameCallback` que llama **`AppUpdateService.checkForUpdate()`** (`FirebaseFirestore.instance.collection('app_version').doc('android_driver').get()`) y `LocationService.startKeepAlive()`. Como los helpers del mismo `build()` hacen `ref.watch` sobre `routeMonitorStreamProvider` (emite cada 10 m) y `singleVehicleGpsProvider` (emite cada 8 s, incluso en tarjetas completadas!), **cada tick GPS o polling reconstruye las 4.129 líneas y dispara otra lectura a Firestore**.
- **Medición / estimación concreta:**
  - Turno de 12 h / 300 km (conservador, 50% en dashboard): **~15.000 lecturas/chofer/día** (hasta **35.400–60.000 R/chofer/día** si mantiene el dashboard abierto en 300–600 km!).
  - Con **5 camiones**: **75.000–177.000 lecturas/día** (**1,5× a 3,5× el tope diario Spark 50k** por una sola línea!).
  - Con **25 camiones**: **375.000–885.000 lecturas/día** (`~US$5,85–13,80/mes` tirados leyendo el mismo documento `android_driver` millones de veces) + riesgo de apilar múltiples `AppUpdateDialog` uno encima del otro.
- **Qué nota el chofer o el dueño en la vida real:** Agota la cuota gratuita de Firebase con solo 2–3 camiones en ruta, frena el celular reconstruyendo 4.129 líneas dos veces por segundo y puede apilar popups de actualización.
- **Optimización exacta recomendada:** Convertir `DriverDashboardScreen` en `ConsumerStatefulWidget`, ejecutar `checkForUpdate()` **una sola vez en `initState()`** (con guard booleano y TTL de 6 h en `SharedPreferences`), y aislar `_ActiveTripCard`, `_CompletedTripCard` y `_RouteMonitorBanner` en sub-widgets `ConsumerWidget` independientes.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-008 · [CRÍTICO] · (COSTO FIREBASE) · `Ref: SEC-027`
**`_getHost()` lee `secrets/modogps` SIN caché cada 5 s/8 s (hasta `108k R/día`), más cuantificación exacta de `SEC-027` (`dispatch_central_view`, `clientes_tarifario_view` y `raw_positions` write-only)**
- **Ubicación exacta:** `lib/features/admin/domain/services/modogps_service.dart:396-407,620`, `lib/features/admin/presentation/views/dispatch_central_view.dart:1404-1417`, `lib/features/admin/presentation/widgets/clientes_tarifario_view.dart:547-550`, `lib/features/admin/presentation/widgets/control_tower_view.dart:36-53`, `lib/features/admin/domain/services/gps_harvest_service.dart:172,185-187,290-297`.
- **Qué ocurre hoy (técnico breve):** Profundizando `SEC-027`:
  1. **Nuevo hallazgo oculto en `ModoGpsService._getHost()` (`:396-407`):** Aunque `_cachedEid` (2 h) y `_cachedGeofences` (15 m) están cacheados, **`_getHost()` NO tiene caché** y ejecuta `secrets/modogps.get()` en **cada** `fetchFleetData()` (cada 5 s en Admin, cada 8 s en cada Chofer). Peor: en los Choferes, `firestore.rules:254` rechaza el acceso con `PERMISSION_DENIED`, **pero Firestore igualmente factura 1 lectura en `usuarios/{uid}` por cada rechazo!**
  2. **`raw_positions` en `GpsHarvestService` (`:291`):** Verificado que tiene **0 lectores en todo `lib/`** (sus 3 métodos `getRecent*`/`getFleetStats` son código muerto sin callers!), escribe cada 15 s por **cada** camión incluso detenido/offline, y se duplica × M si hay M admins conectados.
  3. **`dispatch_central_view.dart` y `clientes_tarifario_view.dart`:** En Flutter Web, al no haber persistencia IndexedDB (`main.dart:19-21`), cada `setState` por tecla recrea el target de Watch desde servidor.
- **Medición / estimación concreta:**
  - **`_getHost()` (1 Admin 4 h + 5 Choferes 12 h):** `2.880` reads + `2.880` rule reads (Admin) + `5 × 5.400` rule reads rechazadas (Choferes) = **`32.760 lecturas/día`** (en 25 camiones + 5 admins = **`163.800 lecturas/día`**, 3,3× Spark!).
  - **`dispatch_central_view` (1 Admin 4 h, 15 despachos):** Conservador (640 builds × 330 docs) = **`211.200 lecturas/4 h`**; realista manual (1.240 builds × 350 docs) = **`434.000 lecturas/4 h`** (**4,2× a 8,7× Spark en medio día!**).
  - **`clientes_tarifario_view` (1 edición/búsqueda de cliente, 19 builds × 50 clientes):** **`950 lecturas/min`** (19× amplificación).
  - **`GpsHarvestService._saveRaw` (1 Admin 4 h / 8 h / 24 h):**
    - 5 camiones: `4.800 W (4h)` / `9.600 W (8h)` / `28.800 W (24h)` + **igual cantidad de lecturas ocultas por reglas `getUserEmpresa()`**!
    - 25 camiones (5 admins 4 h): **`24.000 W/día + 24.000 rule reads/día`** (y en 24 h: **`144.000 W/día` + `~1,30 GB/mes`**, superando el 1 GiB de Spark!).
- **Qué nota el chofer o el dueño en la vida real:** Con solo 1 administrador operando Despacho Central y Torre de Control, el plan gratuito Spark colapsa con `RESOURCE_EXHAUSTED` antes de almuerzo.
- **Optimización exacta recomendada:** Cachear `_cachedHost` (TTL 2 h) junto a `_cachedToken` por `idEmpresa`; convertir `fleetStreamProvider` a `StreamProvider.autoDispose` con `ref.onDispose`; **desactivar `_saveRaw` en cliente** (mover telemetría histórica a backend solo si existe consumidor); migrar los streams inline de `dispatch_central_view` y `clientes_tarifario_view` a `StreamProvider.autoDispose` memoizados.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-009 · [CRÍTICO] · (COSTO FIREBASE) · `Ref: SEC-029, CNT-033`
**Suscripciones ilimitadas al 100% de la historia de la empresa desde Tab 0 Admin y desde la APK Chofer (`allTripsProvider`, `allExpensesProvider` y `driverRoadMasterBundleProvider` invalidado por odómetro)**
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:746`, `lib/features/trips/presentation/screens/trip_form_screen.dart:1051`, `lib/features/trips/presentation/screens/expense_form_screen.dart:166-167`, `lib/features/trips/presentation/providers/trip_provider.dart:123-180`, `lib/features/admin/presentation/providers/admin_provider.dart:184-200`.
- **Qué ocurre hoy (técnico breve):** Profundizando `SEC-029` y `CNT-033`:
  1. **Descubrimiento crítico en Tab 0 y Choferes:** `routeTariffBaselineProvider` (`admin_provider.dart:191-194`) suscribe `allTripsProvider` (`.collection('viajes').where('idEmpresa', ==).snapshots()`, **sin `.limit()`, sin fecha, sin `.autoDispose`**). Es observado en **`kpi_dashboard_view.dart:746`** (pestaña por defecto al entrar a Admin!) **Y en `trip_form_screen.dart:1051`** (cada vez que un chofer abre el formulario de viaje!), duplicando `monthlyTripsProvider` y re-emitiendo cada cambio de viaje a todos los choferes de la empresa.
  2. **Descubrimiento crítico en `driverRoadMasterBundleProvider` (`trip_provider.dart:125`):** Además de hacer 4 `.get()` históricos sin `.limit()` ni filtro mensual (incluyendo TODAS las `incidencias` de la empresa), observa **`ref.watch(vehiclesProvider)`** → **cada vez que cualquier camión de la empresa actualiza su odómetro**, todos los choferes que abrieron su perfil re-disparan las 4 queries históricas completas!
  3. **`expense_form_screen.dart:166-167` (`CNT-033`):** Un solo Full Tank activa permanentemente **ambos** streams Admin sin `.autoDispose` (`allExpensesProvider` + `monthlyExpensesProvider`) en el celular del chofer.
- **Medición / estimación concreta:** Flota de 15 camiones con 1 año de operación (~5.400 viajes, ~6.000 gastos, ~1.500 docs/chofer):
  - `driverRoadMasterBundleProvider` (10 choferes × 45 cambios de odómetro/día × ~1.500 docs): hasta **`~675.000 lecturas/día` (13,5× Spark)**.
  - `TripFormScreen` → `allTripsProvider` (15 choferes × 5.850 docs): **`~87.750 lecturas/día` (1,75× Spark)**.
  - `ExpenseFormScreen` → `allExpensesProvider` (15 choferes × 6.500 docs): **`~97.500 lecturas` iniciales (1,95× Spark)**.
  - `KpiDashboardView` Tab 0 → `allTripsProvider`: **`+1.800 a +5.400 lecturas` en cada login del admin**.
- **Qué nota el chofer o el dueño en la vida real:** A partir del 3er–6to mes de uso, la app se vuelve cada vez más lenta al abrir formularios y los costos de Firebase crecen cuadráticamente con la antigüedad de la empresa.
- **Optimización exacta recomendada:** Reemplazar `allTripsProvider` en `routeTariffBaselineProvider` por un documento pre-calculado `tarifas_base/{idEmpresa}` (1 lectura) o `FutureProvider.autoDispose` acotado a 90 días (`.limit(200)`); cambiar `driverRoadMasterBundleProvider` a `FutureProvider.autoDispose`, usar `ref.read(vehiclesProvider)` y filtrar por mes actual + `idChofer` + `.limit(150)`; eliminar `allExpensesProvider` de `expense_form_screen.dart` y consultar solo cargas parciales desde `ultimoLlenadoFecha` (`.limit(30)`).
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-010 · [CRÍTICO] · (COSTO FIREBASE)
**Cold-start race condition en `unclosedCarryoverProvider`, `threeMonthsWindowProvider` y `trendProvider` (`+2.400 a +7.200 R`/login) + tormenta de snapshots por `_lock_$idEmpresa` en `cierres_mensuales`**
- **Ubicación exacta:** `lib/features/admin/presentation/providers/admin_provider.dart:33-49,281-356,359-438,453,565-614`, `lib/features/admin/domain/services/cierre_mensual_service.dart:595-646`.
- **Qué ocurre hoy (técnico breve):**
  1. `unclosedCarryoverProvider`, `threeMonthsWindowProvider` y `trendProvider` usan `.value ?? {}` sobre `cierresMensualesProvider`, `companyConfigProvider`, `choferesProvider` y `adminVehiclesProvider` **sin verificar `.isLoading`**. Al abrir Admin Tab 0, mientras los streams aún cargan, `unclosedCarryoverProvider` dispara 2–4 veces en cascada cayendo al fallback de 6–12 meses (12–22 `.get()` secuenciales!).
  2. `threeMonthsWindowProvider` (`:359-438`) y `trendProvider` (`:581`) **re-descargan el mes actual (`i=0`) vía `.get()`** aunque ya existe vivo en `monthlyTripsProvider`/`monthlyExpensesProvider`.
  3. `cierre_mensual_service.dart:595-646` guarda el documento `_lock_$idEmpresa` (con `idEmpresa: X` y heartbeat cada 25 s) **dentro de la misma colección `cierres_mensuales`**. Cada mutación del lock (acquire, heartbeats, commit, delete) hace emitir un nuevo `Map` en `cierresMensualesProvider`, invalidando y re-ejecutando `trendProvider` y `threeMonthsWindowProvider` 3–5+ veces por cascada (además `queueRecalculation` no tiene debounce al editar varios viajes seguidos).
- **Medición / estimación concreta:**
  - **1 apertura de Admin Tab 0 (12 meses historial):** de `443 R` necesarios reales, hoy dispara **`5.044–9.444 lecturas`** (**10%–19% de Spark en 1 solo login!**).
  - **1 cascada de `CierreMensualService` con Admin abierto:** `435–4.835 R` directas + **`4.800–8.000 R` fantasma** por emisiones del lock `_lock_$idEmpresa`.
- **Qué nota el chofer o el dueño en la vida real:** Al abrir el panel web o corregir un viaje pasado, el dashboard tarda segundos en estabilizarse y quema miles de lecturas invisibles.
- **Optimización exacta recomendada:** Esperar a los futures/streams base (`.isLoading` guard o `await ref.watch(cierresMensualesProvider.future)`) antes de lanzar queries de respaldo; en `financialSummaryProvider:453`, observar `unclosedCarryoverProvider` solo si falta el cierre previo; reutilizar `monthlyTrips`/`monthlyExpenses` para el mes actual; mover `_lock_$idEmpresa` a colección `cierres_locks/$idEmpresa` (fuera de `cierres_mensuales`) y agregar `.distinct()` + debounce de 5 s en `queueRecalculation`.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-011 · [CRÍTICO] · (COSTO FIREBASE) · `Ref: SEC-029, SEC-031`
**Queries y streams adicionales en `build()`/`StatefulBuilder` + doble fallo de 2.000 lecturas por parada en Navegador (`viaticos_admin_view`, `retro_trip_form_screen`, `dispatch_central_view`, `cabin_navigator_screen`)**
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/viaticos_admin_view.dart:184-192,263,378`, `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:319-320`, `lib/features/admin/presentation/views/dispatch_central_view.dart:712-790,1402`, `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:780-824`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:60-61,457`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:1265-1273`.
- **Qué ocurre hoy (técnico breve):** Además de `SEC-027` y `SEC-031`, la auditoría del 100% de `lib/` detectó **4 focos nuevos críticos**:
  1. **`viaticos_admin_view.dart:184-192`:** `FutureBuilder` inline dentro de `StatefulBuilder` llama `getTripsForViatico` (escaneo de **TODOS los viajes históricos del chofer sin filtro de fecha en Firestore!** `admin_repository.dart:321-325`) en cada `setDialogState` al editar KM y de nuevo al marcar pagado (`:378`).
  2. **`retro_trip_form_screen.dart:319-320`:** `StreamBuilder(stream: ref.read(tripRepositoryProvider).watchVehicles())` creado dentro de `build()`, duplicando `vehiclesProvider` en cada tecla/rebuild.
  3. **`dispatch_central_view.dart:712-790,1402`:** `_ensureOfficialRoutesLoaded()` se invoca desde `build()` sin flag `_isLoading`; mientras espera respuesta (hasta 5 s), 3–5 rebuilds iniciales disparan en paralelo `rutas_oficiales(60) + infraestructura_vial(200) + geocercas(200) + new ModoGpsService()`.
  4. **`cabin_navigator_screen.dart:780-824` (profundizando `SEC-029`):** Si `resolveStopGeofence` devuelve `null` (ya gastó hasta `1.000` reads), el fallback `_resolveStopCoord` → `geocodePlace` vuelve a llamar `resolveStopGeofence` **sin `preloadedGeofences`**, duplicando a **2.000 lecturas + 4 llamadas Nominatim por cada parada sin match**!
- **Medición / estimación concreta:**
  - Revisar y pagar 1 viático con 3 ediciones de KM: `5 × 600` = **`3.000 lecturas`**.
  - 1 viaje de 3 paradas sin match en `CabinNavigatorScreen`: hasta **`6.000 lecturas`** (20 choferes × 2 viajes = **`240.000 R/día`**).
  - Abrir Despacho Central: **`1.400–2.300 lecturas` desperdiciadas** por race condition en cada visita.
  - `monthly_summary_screen.dart:60-61` (`SEC-031`): descarga TODOS los viajes de TODA la empresa del mes (~500 docs, 96% de otros choferes) × ~6 rebuilds (agravado por `ref.watch(vehiclesProvider)` dentro de `_tripItem:457`) = **`3.000 R/visita`**.
  - `kpi_dashboard_view.dart:1265-1273` (`SEC-031`): re-dispara `fetchTripInterval` (hasta 25 lotes Wialon = 50k msgs) al pulsar "Aplicar KM GPS".
- **Qué nota el chofer o el dueño en la vida real:** Pantallas que muestran spinner repetido al editar, facturas Firebase desproporcionadas y demoras de varios segundos al abrir rutas nuevas.
- **Optimización exacta recomendada:** Filtrar `startDate` en servidor en `getTripsForViatico` y memoizar el `Future` en `State`; usar `ref.watch(vehiclesProvider)` en `retro_trip_form_screen`; mover `_ensureOfficialRoutesLoaded` a un `FutureProvider` deduplicado; eliminar el segundo `resolveStopGeofence` en `_resolveStopCoord`; filtrar `getTripsForMonth` por `idChofer` (con `Future` memoizado) en `monthly_summary_screen`; y cachear el `Future` de `fetchTripInterval` en `kpi_dashboard_view`.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-012 · [ALTO] · (COSTO FIREBASE)
**32/33 providers en `admin_provider.dart` y 8/9 en `trip_provider.dart` sin `.autoDispose` ni `.limit()` — listeners acumulados toda la sesión**
- **Ubicación exacta:** `lib/features/admin/presentation/providers/admin_provider.dart:33-656`, `lib/features/admin/presentation/screens/admin_dashboard_screen.dart:270,514-529`, `lib/features/trips/presentation/providers/trip_provider.dart:20-186`, `lib/features/admin/data/repositories/admin_repository.dart:296-334,703-710`, `lib/features/admin/presentation/providers/cotizador_provider.dart:10-14`, `lib/features/admin/presentation/widgets/service_requests_inbox_view.dart:13-24`, `lib/features/admin/data/repositories/infraestructura_repository.dart:69-72`, `lib/features/driver/domain/services/cabin_routing_service.dart:672-711`.
- **Qué ocurre hoy (técnico breve):** Aunque `AdminDashboardScreen` navega con `switch` lazy (`:505-567`), al carecer de `.autoDispose` casi todos los `StreamProvider`s (`monthlyShifts`, `adminViaticos`, `adminIncidencias`, `cotizaciones`, `serviceRequests`, `puntosInfraestructura`, `threeMonthsWindow`, `trend`), **los listeners jamás se cierran al cambiar de pestaña**. Además:
  - `admin_dashboard_screen.dart:270` suscribe **toda la historia de `viaticos`** sin `.limit()` solo para contar cuántos están `'pendiente'` (y `:514` pasa una closure no-const a `DispatchCentralView` re-disparando `SEC-027`).
  - `watchCotizaciones` descarga todas las cotizaciones (incl. `eliminada == true`) cuando la UI solo muestra `.take(20)`.
  - `liquidacionesProvider:621` observa `selectedVehicleProvider` y destruye/re-abre el stream mensual entero en cada cambio de camión solo para filtrar en cliente.
  - En cabina (`trip_provider.dart`), `activeTripsProvider` y `currentShiftTripsProvider` duplican los viajes `'En Ruta'` (y `cabin_navigator_screen.dart:177` abre un **3er stream** sobre `viajes/{tripId}`); `listOfficialRoutes` lee hasta 210 docs (`100` sin `idEmpresa`) cada apertura.
- **Medición / estimación concreta:** Tras recorrer las pestañas de Admin, cada clic de flecha de mes `‹`/`›` dispara **`~1.900 lecturas`** (`4×` lo necesario); recorrer 6 meses = **`~11.400 lecturas`**. `adminViaticosProvider` lee `~400+` docs en cada login solo para pintar un badge numérico (1 lectura agregada con `.count()`!).
- **Qué nota el chofer o el dueño en la vida real:** Navegar por meses en informes y revisar viáticos/cotizaciones consume innecesariamente la cuota diaria de Firestore y mantiene decenas de streams abiertos consumiendo RAM y tráfico.
- **Optimización exacta recomendada:** Aplicar `.autoDispose` a todos los providers específicos de pestaña; usar `where('estado', isEqualTo: 'pendiente').count()` o stream filtrado para el badge de viáticos; añadir `.where('eliminada', isEqualTo: false).limit(50)` en `watchCotizaciones`; desacoplar `selectedVehicleProvider` en un `Provider` derivado para `liquidaciones`; cambiar `puntosInfraestructuraProvider` a `FutureProvider` cacheado; y eliminar el 3er stream `_tripDocSub` en `CabinNavigatorScreen`.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-013 · [ALTO] · (COSTO FIREBASE) · `Ref: SEC-028, SEC-031, CNT-036`
**Amplificación de escrituras: mito de ahorro del `WriteBatch` GPS (`25 writes = 25 writes`), `csv_importer` secuencial (80–150 s), formularios CRUD sin lock `_isSaving` y writes duplicados**
- **Ubicación exacta:** `lib/core/services/location_service.dart:318-337`, `lib/features/admin/presentation/widgets/csv_importer_dialog.dart:585-606,706-720`, `lib/features/admin/presentation/widgets/flota_admin_view.dart:1289,2259`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:981,1069,1500,1645`, `lib/features/admin/presentation/widgets/create_incidencia_dialog.dart:598`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:277,1585-1623`, `lib/features/driver/domain/services/cabin_routing_service.dart:689-694`.
- **Qué ocurre hoy (técnico breve):**
  1. `location_service.dart:318` comenta `"reducción de 80% en escrituras Firestore"` al usar `batch.set()` de 25 docs. **Error conceptual crítico:** En Firestore, un `WriteBatch` de 25 `set()` factura **exactamente 25 escrituras** (ahorra red/batería, **0% en cuota de escrituras**).
  2. `csv_importer_dialog.dart:585-606,706-720` (`SEC-028`): importa fila a fila con `await docRef.set(...)` en bucle secuencial (y no deduplica clientes contra `infraestructura_vial`).
  3. Diálogos CRUD en `flota_admin_view`, `kpi_dashboard_view`, `create_incidencia_dialog`, `mantenimiento_admin_view`, `fuel_performance_view`, `liquidaciones_admin_view` y `expense_form_screen` carecen de guard `_isSaving`: un doble clic crea 2 documentos duplicados.
  4. `_setupAutoDocumentReportListener` (`SEC-031`/`CNT-036`) genera `2 writes` (incidencia + auditoría) por documento próximo a vencer cada vez que cambia el odómetro; `cabin_routing_service.dart:689-694` ejecuta hasta `100` writes de migración legacy cada vez que se abre el selector de rutas oficiales.
- **Medición / estimación concreta:**
  - `csv_importer` con 1.000 filas (RTT 80–150 ms): **80–150 s** bloqueados (250–300 s en 4G) vs **0,3–0,6 s** con 2 `WriteBatch` de 500 ops (**250× más rápido**).
  - `_setupAutoDocumentReportListener` (30 camiones × 6 cambios odómetro/día): **360–720 escrituras duplicadas/día**.
  - `listOfficialRoutes` legacy: hasta **100 escrituras** por apertura del sheet.
- **Qué nota el chofer o el dueño en la vida real:** Importar un CSV de peajes/clientes tarda minutos y si se cierra el diálogo queda a medias; pulsar dos veces "Guardar" duplica gastos o camiones; la bandeja de incidencias se inunda de alertas idénticas.
- **Optimización exacta recomendada:** Empaquetar puntos GPS en arrays de 20–50 coordenadas por documento (si se mantiene respaldo sin ModoGPS); migrar `csv_importer_dialog` a `WriteBatch` en chunks de 450 ops; agregar flag `_isSaving` deshabilitando el botón en todos los diálogos CRUD; deduplicar alertas de documentos por `(vehicleId, docName, YYYY-MM-DD)`; y sacar la migración legacy de `listOfficialRoutes`.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada` *(bloqueante si se mantiene `viajes/{id}/puntos`)*

---

## Vector 4 — Lecturas Ocultas en `firestore.rules` / `storage.rules` e Índices (`firestore.indexes.json`)

### PRF-014 · [CRÍTICO] · (COSTO FIREBASE)
**Multiplicador oculto de lecturas en `firestore.rules` y `storage.rules`: ausencia de Custom Claims cobra `+1` a `+2` lecturas facturables en CADA operación (incluyendo rechazos)**
- **Ubicación exacta:** `firestore.rules:13-67,87-336` (en especial `:14,20,44,65,166-176,254,266-285`), `storage.rules:4-7`.
- **Qué ocurre hoy (técnico breve):**
  - Todas las reglas multi-tenant llaman `getUserEmpresa()` (`:18-22`), `isCompanyAdmin()` (`:42-45`) o `isSuperAdmin()` (`:62-67`), que ejecutan `exists(/usuarios/$(uid))` + `get(/usuarios/$(uid))`. Aunque Firestore cachea ambos accesos al **mismo path** como **1 sola lectura facturable por evaluación de request** (y 1 vez por query `list`, no por documento retornado), **toda operación de escritura (`.add`, `.set`, `.update`, `.delete`), lectura puntual (`.get()`), apertura de listener (`.snapshots()`) o rechazo (`PERMISSION_DENIED`) factura `+1` lectura oculta**.
  - En **`viajes/{docId}/puntos/{puntoId}` (`firestore.rules:166-176`)**, cada operación consulta **2 paths distintos**: `/usuarios/$(uid)` **y** `/viajes/$(docId)` → **`+2` lecturas facturables por cada request/batch**.
  - En **`storage.rules:4-7`**, cada descarga o subida a Cloud Storage ejecuta `firestore.get(/databases/(default)/documents/usuarios/$(uid))` → **`+1` lectura facturable en Firestore** por archivo.
- **Medición / estimación concreta:**
  - Por cada 1 escritura en `raw_positions` (`.add()` individual): **1 write + 1 rule read** (`28.800` writes = **`+28.800` lecturas ocultas/día**!).
  - Por cada rechazo de chofer en `secrets/modogps` (`_getHost()` cada 8 s): **0 datos entregados + 1 rule read facturada** (`5.400 R/chofer/día`!).
  - Por cada batch de 25 puntos en `viajes/{id}/puntos` (`400` batches/camión/día): **`+800` lecturas ocultas/camión/día**.
  - **Total de lecturas ocultas por reglas HOY:** **`7.710 R/día`** (1 camión) · **`41.460 R/día`** (5 camiones) · **`82.920 R/día`** (10 camiones) · **`207.300 R/día`** (25 camiones = **4,1× Spark solo en reglas de seguridad!**).
- **Qué nota el chofer o el dueño en la vida real:** Aunque la app pida 1 solo dato o sea rechazada por permisos, Firebase descuenta lecturas invisibles del cupo gratuito en cada acción, acelerando el bloqueo de Spark y encareciendo Blaze.
- **Optimización exacta recomendada:** Estampar `idEmpresa` y `rol` (e `isSuperAdmin`) en **Firebase Auth Custom Claims** al crear/editar el usuario (vía Cloud Function o Admin SDK), y leer `request.auth.token.idEmpresa` y `request.auth.token.rol` en `firestore.rules` y `storage.rules` → **0 lecturas facturables por reglas (`-100%` costo oculto)**! En `viajes/{id}/puntos`, incluir `idEmpresa` en el documento para eliminar también el `get(viajes/{docId})`.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-015 · [CRÍTICO] · (COSTO FIREBASE) · `Ref: CNT-017`
**Auditoría de `firestore.indexes.json`: 2 índices compuestos obligatorios FALTANTES (crash `FAILED_PRECONDITION` en producción) + 3 índices huérfanos + 4 redundantes de solo igualdad**
- **Ubicación exacta:** `firestore.indexes.json:1-381`, `lib/features/auth/data/repositories/auth_repository.dart:131`, `lib/features/driver/domain/services/cabin_routing_service.dart:707`, `lib/features/admin/presentation/views/dispatch_central_view.dart:1408-1417`.
- **Qué ocurre hoy (técnico breve):** Al cruzar el 100% de las ~65 consultas Firestore en `lib/` contra los 24 índices compuestos de `firestore.indexes.json` (detalle completo en la Tabla Maestra de la Sección 13):
  1. **2 índices compuestos FALTANTES que fallan en runtime (`FAILED_PRECONDITION`):**
     - `auth_repository.dart:131` (`invitaciones`: `where('idEmpresa', ==)` + `orderBy('creadaEn', desc)`) → **NO existe** en `firestore.indexes.json`.
     - `cabin_routing_service.dart:707` (`viajes`: `where('idEmpresa', ==)` + `orderBy('startDate', desc)`) → solo existe `(idEmpresa ASC, startDate ASC)` (`:40-51`), y en Firestore un índice `ASC` **NO satisface `orderBy DESC`** cuando se combina con igualdad en otro campo.
  2. **3 índices compuestos HUÉRFANOS (0 consultas los usan, amplifican almacenamiento y escrituras):**
     - `raw_positions(plate ASC, ts DESC)` (`:248-260`) — mantenido en **decenas de miles de escrituras/día** pese a 0 lectores!
     - `service_requests(status ASC, createdAt DESC)` (`:174-186`) — legacy reemplazado por el índice multi-tenant de `:276-292`.
     - `liquidaciones(idEmpresa ASC, fechaCreacion DESC)` (`:132-144`) — `watchLiquidaciones` solo usa rango `>=`/`<` (cubierto por `ASC` `:118-130`), sin `orderBy DESC`.
  3. **4 índices de SOLO IGUALDAD redundantes** (Firestore los resuelve mediante zigzag merge de índices de campo único salvo colecciones gigantes con baja selectividad): `usuarios(idEmpresa, rol)` (`:146-158`), `jornadas(idEmpresa, idChofer, status)` (`:3-20`), `viajes(idEmpresa, idChofer, status)` (`:21-38`), `viajes(idEmpresa, billingType, status)` (`:308-324`).
  4. **Índices necesarios tras remediar `CNT-017` y `PRF-011`:** `jornadas(idEmpresa ASC, startTime DESC)`, `viajes(idEmpresa ASC, idChofer ASC, startDate DESC)`, `incidencias(idEmpresa ASC, idChofer ASC, fecha DESC)`.
- **Medición / estimación concreta:** 100% de fallos `FAILED_PRECONDITION` al consultar invitaciones o rutas históricas si se despliega `firestore.indexes.json` en un proyecto nuevo; **+1 entrada de índice escrita** en cada una de las 28.800–144.000 escrituras/día de `raw_positions` (consumiendo almacenamiento adicional en Spark 1 GiB).
- **Qué nota el chofer o el dueño en la vida real:** En un despliegue nuevo o para un cliente SaaS nuevo, la lista de códigos de invitación y el histórico de rutas del navegador arrojan error de pantalla vacía/excepción de índice faltante.
- **Optimización exacta recomendada:** Añadir `(invitaciones: idEmpresa ASC, creadaEn DESC)` y `(viajes: idEmpresa ASC, startDate DESC)` + los índices de consultas acotadas por fecha; eliminar los 3 índices huérfanos (`raw_positions`, `service_requests` sin `idEmpresa`, `liquidaciones DESC`).
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`


---

## Vector 5 — Fugas de Memoria, Ciclo de Vida y `dispose()` (100% de `lib/`)

### PRF-016 · [CRÍTICO] · (MEMORIA / CRASH)
**`appRouterProvider` recrea `GoRouter` desde cero en cada cambio de `usuarios/{uid}` (sin `ref.onDispose`) e invalida en cascada `tripRepositoryProvider`**
- **Ubicación exacta:** `lib/core/router/app_router.dart:19-23`, `lib/features/auth/domain/models/user_model.dart:3-227`, `lib/features/auth/presentation/providers/auth_provider.dart:18-35`, `lib/features/trips/presentation/providers/trip_provider.dart:14-17`.
- **Qué ocurre hoy (técnico breve):**
  1. `appRouterProvider` hace `ref.watch(userProfileProvider)` y construye una nueva instancia completa de `GoRouter(...)` cada vez que emite el stream `usuarios/{uid}`, **sin `ref.onDispose(router.dispose)`** y sin usar `refreshListenable`.
  2. Como `UserModel` (`user_model.dart:3-227`) **no implementa `operator ==` ni `hashCode`**, cualquier actualización del documento del usuario (como `fcmToken`, `ultimoAcceso` o edición desde Admin) produce una nueva instancia considerada distinta por Riverpod.
  3. Al mismo tiempo, `tripRepositoryProvider` (`trip_provider.dart:14-17`) hace `ref.watch(userProfileProvider)`: cuando el perfil re-emite, **invalida y recrea `TripRepository`**, lo que mata y re-suscribe simultáneamente los 8 streams y 2 futures del chofer (`activeShift`, `activeTrips`, `currentShiftTrips`, `vehicles`, `driverViaticos`, etc.).
- **Medición / estimación concreta:** Cada escritura en `usuarios/{uid}` fuga **1 instancia de `GoRouter` + su árbol de rutas** en memoria, destruye la pila de navegación (`Navigator`) y dispara una re-suscripción en cascada de **`+50 a +200 lecturas` Firestore** por evento.
- **Qué nota el chofer o el dueño en la vida real:** Si un chofer está llenando un gasto o cerrando un viaje y justo se actualiza su token FCM o el admin edita un campo de su perfil, la app lo saca de golpe de la pantalla actual perdiendo lo que estaba escribiendo y recarga todo el dashboard con spinner.
- **Optimización exacta recomendada:** Crear `GoRouter` una sola vez usando `refreshListenable` (escuchando cambios de auth/rol vía `ChangeNotifier` + `ref.onDispose(router.dispose)`), implementar `==`/`hashCode` en `UserModel` (o usar `.select((u) => u.value?.idEmpresa)` en `tripRepositoryProvider` para que solo se reconstruya si cambia el `idEmpresa`, jamás por `fcmToken`).
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-017 · [ALTO] · (MEMORIA / CRASH) · `Ref: SEC-034`
**58 recursos confirmados sin liberar (`TextEditingController`, `MapController`, `CurvedAnimation`, `AudioRecorder`/`AudioPlayer`, `StreamSubscription`) + fuga acumulativa de listeners en 4 `Autocomplete`**
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:877-879,995-1003,1114-1122,1529-1531`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:1681,3066,3109,3463-3464,3577-3578,3764`, `lib/features/admin/presentation/widgets/flota_admin_view.dart:534-544`, `lib/features/admin/presentation/widgets/create_incidencia_dialog.dart:28-34`, `lib/features/admin/presentation/widgets/fuel_performance_view.dart:1064-1070`, `lib/features/admin/presentation/widgets/viaticos_admin_view.dart:424-425`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:976-977`, `lib/features/driver/presentation/widgets/end_trip_dialog.dart:34,283-286,317-318`, `lib/features/trips/presentation/screens/shift_start_screen.dart:18-19,290`, `lib/features/admin/presentation/widgets/clientes_tarifario_view.dart:187`, `lib/features/admin/presentation/widgets/service_requests_inbox_view.dart:262,266`, `lib/features/admin/presentation/widgets/control_tower_view.dart:84,90,123`, `lib/features/chat/domain/services/audio_voice_service.dart:9-11,137-140`, `lib/core/widgets/app_update_dialog.dart:40`, `lib/core/services/location_service.dart:252`, `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:419`, `lib/features/trips/presentation/screens/trip_form_screen.dart:953`.
- **Qué ocurre hoy (técnico breve):** Profundizando `SEC-034` sobre el 100% de `lib/` (desglose completo en la Tabla Maestra de la Sección 13):
  1. **52 `TextEditingController`** creados dentro de `showDialog`/`showModalBottomSheet` o `State` sin `.dispose()` (24 solo en los 4 diálogos CRUD de `kpi_dashboard_view.dart`, 7 en `driver_dashboard_screen.dart`, 5 auxiliares/Genset en `flota_admin_view.dart`, 4 en `create_incidencia_dialog.dart`, 3 en `fuel_performance_view.dart`, 2 en `viaticos_admin_view.dart`, 2 en `monthly_summary_screen.dart`, 2 en `end_trip_dialog.dart`, 2 en `shift_start_screen.dart`, 1 en `clientes_tarifario_view.dart`).
  2. **6 recursos de sistema/animación/stream sin liberar:** `MapController` + `CurvedAnimation` (`control_tower_view.dart:84,90,123`), `AudioRecorder` + `AudioPlayer` (`audio_voice_service.dart`, `dispose()` nunca registrado), `StreamSubscription` OTA (`app_update_dialog.dart:40`, sigue descargando e intentando `setState` si cierran el modal) y `StreamSubscription<Position>` (`location_service.dart:252`).
  3. **Fuga acumulativa de closures en `Autocomplete.fieldViewBuilder`:** en 4 pantallas (`shift_start_screen:290`, `retro_trip_form_screen:419`, `trip_form_screen:953`, `driver_dashboard_screen:3109`), se llama `innerCtrl.addListener(...)` **dentro de `fieldViewBuilder`**, agregando una nueva suscripción duplicada en cada rebuild!
- **Medición / estimación concreta:** En una jornada de 8 h de un Admin Web abriendo/cerrando 40 diálogos de viajes/gastos/flota: **~200–400 `TextEditingController` huérfanos retenidos en heap** + `MapController` retenido al salir de Torre de Control (`~15–40 MB` acumulados en pestaña Web). En `TripFormScreen`, tras 20 rebuilds el `Autocomplete` dispara **20× el mismo callback por tecla**.
- **Qué nota el chofer o el dueño en la vida real:** Tras varias horas de uso continuo en Web o APK, la pestaña o la app empieza a sentirse pesada, con micro-congelamientos al escribir en formularios, y el consumo de RAM sube progresivamente hasta requerir recargar la página o reiniciar la app.
- **Optimización exacta recomendada:** Encapsular cada diálogo con formularios en su propio `StatefulWidget` con `.dispose()` garantizado (o usar `.whenComplete(() => ctrl.dispose())` tras el cierre del diálogo), registrar `ref.onDispose` en `audioVoiceServiceProvider`, llamar `_mapController.dispose()` y `_pulseAnim.dispose()` en `control_tower_view`, guardar y cancelar las suscripciones en `app_update_dialog` y `location_service`, y reemplazar `innerCtrl.addListener` en `fieldViewBuilder` por el parámetro `onChanged` del `TextField`.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-018 · [ALTO] · (MEMORIA / CRASH)
**50+ llamadas a `setState()`/`setDialogState()` tras `await` sin verificar `mounted` + 8 cachés/buffers en memoria y disco que crecen sin límite**
- **Ubicación exacta:** `control_tower_view.dart:147,551,1771,1818,1861,3455`, `dispatch_central_view.dart:486,2166,3048,3365,3370,3430,3548,3928`, `kpi_dashboard_view.dart:912,1035,1578,1826`, `admin_dashboard_screen.dart:235`, `csv_importer_dialog.dart:445,566-732`, `conductores_view.dart:479-763`, `config_admin_view.dart:87,159`, `cotizador_screen.dart:45-51`, `fleet_announcements_admin_view.dart:46-47`, `create_incidencia_dialog.dart:282,346,698`, `fuel_performance_view.dart:1196`, `mantenimiento_admin_view.dart:667`, `viaticos_admin_view.dart:486`, `ziyu_conciliation_view.dart:84-90,116-166,280-366`, `register_profile_screen.dart:64-126`, `retro_trip_form_screen.dart:85`, `fleet_chat_screen.dart:37,165,461`, `monthly_summary_screen.dart:1053,1084`, `viaticos_request_screen.dart:33`, `driver_dashboard_screen.dart:101-104,129,3202`, `cabin_navigator_screen.dart:76,118,621-687`, `gps_harvest_service.dart:110,212`, `cabin_routing_service.dart:74-75,364-367`, `admin_provider.dart:89-105`, `silent_navigator_service.dart:55,58`, `ziyu_service.dart:110`.
- **Qué ocurre hoy (técnico breve):**
  1. Más de **50 operaciones asíncronas** (cargas HTTP/OSRM/Wialon/Firestore/FilePicker/ImagePicker) invocan `setState()`, `setDialogState()`, `ScaffoldMessenger` o `ref.read()` al resolver el `await` **sin `if (!mounted) return;`**: si el usuario cambió de pestaña o cerró el modal antes de que responda la red, Flutter lanza `FlutterError: setState() called after dispose()` o `Looking up a deactivated widget's ancestor is unsafe`.
  2. **8 estructuras en RAM/disco sin política de evicción (LRU ni tope):**
     - `GpsHarvestService._UnitState.positions` (`:110,212`): acumula `1 punto/5 s` sin podar → **8.640 puntos/camión en 12 h** (216.000 objetos en 25 camiones si queda la pestaña Web abierta!).
     - `dispatch_central_view._osrmCache` (`:486`): `Map<String, ...>` con polilíneas completas que nunca se limpia.
     - `cabin_routing_service._routeCache` y `_geocodeMemoryCache` (`:74-75`) + claves `cabin_geo_v3_*` en `SharedPreferences` (`:364-367`) que crecen indefinidamente en disco.
     - `operationalChatProvider` (`admin_provider.dart:89-105`): historial del chat IA sin recorte ni `.autoDispose`.
     - `silent_navigator_service._altitudesBuffer` / `_notifiedLegs` (`:55,58`), sets estáticos de `driver_dashboard_screen:101-104` y listas de `cabin_navigator_screen:76,118`.
  3. En `ziyu_service.dart:110`, `PdfDocument.dispose()` está fuera de `try/finally`: si un PDF viene corrupto o con clave, fuga el buffer nativo completo.
- **Medición / estimación concreta:** Una pestaña Web abierta 5 días laborales con Torre de Control acumula **`~150–400 MB` de heap** solo en `_UnitState.positions` y `_osrmCache`. Cada cierre prematuro de diálogo en red lenta dispara excepciones no capturadas en la consola/Crashlytics.
- **Qué nota el chofer o el dueño en la vida real:** Al abrir y cerrar pestañas rápido o usar la app con 4G inestable, aparecen errores silenciosos o cierres inesperados; y si el dueño deja el panel Web abierto toda la semana en la oficina, Chrome termina consumiendo gigabytes de RAM hasta congelarse.
- **Optimización exacta recomendada:** Añadir `if (!mounted) return;` (y `if (!dialogContext.mounted) return;` en modales) tras cada `await` antes de tocar `setState`/`BuildContext`/`ref`; limitar `_UnitState.positions` a los últimos 200 puntos (ring buffer), convertir `_osrmCache` y `_routeCache` a cachés LRU (máx. 50 entradas), podar claves `cabin_geo_v3_*` >30 días y envolver `PdfDocument` en `try/finally`.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-019 · [CRÍTICO] · (MEMORIA / CRASH)
**Crash 100% reproducible en `DispatchCentralView` en pantallas `< 1180 px` (`unbounded height`) + riesgo de cuelgue/OOM en `DispatchAvailabilityService` ante fechas corruptas**
- **Ubicación exacta:** `lib/features/admin/presentation/views/dispatch_central_view.dart:1510-1536,1915`, `lib/features/admin/domain/services/dispatch_availability_service.dart:228-232`.
- **Qué ocurre hoy (técnico breve):**
  1. En `dispatch_central_view.dart:1510-1536`, cuando `constraints.maxWidth < 1180` (laptops 13", tablets o ventana Web dividida en mitad de pantalla), la rama móvil/estrecha envuelve `_buildLeftPanel(...)` dentro de un `ListView`. Sin embargo, `_buildLeftPanel` (`:1915`) contiene directamente otro `ListView` **sin `shrinkWrap: true` ni altura acotada** → Flutter lanza inmediatamente `FlutterError: Vertical viewport was given unbounded height` y rompe el render de toda la pantalla.
  2. En `dispatch_availability_service.dart:228-232` (además del bucle invertido `SEC-029`), el ciclo `while (!cur.isAfter(endD))` itera día por día **sin tope máximo de iteraciones**: si un turno importado o editado manualmente tiene un `endTime` corrupto lejano (ej. año `2099` o `9999`), el bucle congela el main isolate (ANR en Android / tab crash OOM en Chrome).
- **Medición / estimación concreta:** **100% de crash de layout** al abrir Despacho Central en cualquier pantalla/ventana `< 1180 px` de ancho. Un solo turno con `endTime` corrupto (`+100` años) ejecuta `36.500` iteraciones/build; año `9999` = `~2,9 millones` de iteraciones (**freeze total**).
- **Qué nota el chofer o el dueño en la vida real:** Si el dueño abre Despacho Central desde una tablet, un notebook pequeño o con Chrome a media pantalla al lado de Ziyu/Excel, la pantalla se pone gris/roja y queda inutilizable.
- **Optimización exacta recomendada:** Pasar `bool isScrollable` (o `shrinkWrap: !isWide, physics: NeverScrollableScrollPhysics()`) a `_buildLeftPanel` en la rama `< 1180 px`, o usar `CustomScrollView` con `SliverList`; y en `dispatch_availability_service.dart:228`, acotar el rango con `if (endD.isBefore(startD))` y `maxDays = 62` (`clamp` al mes en curso ± 1 mes).
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

## Vector 6 — Rendimiento de Renderizado (UI / Jank / GPU) en APK y Web

### PRF-020 · [ALTO] · (UI / JANK)
**`CabinNavigatorScreen` dispara root `setState()` de 2.095 líneas + `moveCamera()` por PlatformChannel a 60 FPS continuos en ruta**
- **Ubicación exacta:** `lib/features/driver/presentation/screens/cabin_navigator_screen.dart:313-374,617-688,1414`.
- **Qué ocurre hoy (técnico breve):**
  1. `_onPuckAnimTick()` (`:313-374`) corre atado a un `AnimationController` a **60 FPS** interpolando el marcador del camión: en **cada frame** llama `_mapController.moveCamera(...)` (cruce PlatformChannel Dart ↔ SDK nativo C++ MapLibre) **y** además llama `setState(() {})` sobre el widget raíz de **2.095 líneas** (reconstruyendo HUD, alertas, paneles y botones 60 veces/seg).
  2. En cada tick GPS (`:617-688`), realiza una llamada asíncrona extra innecesaria `await Geolocator.getLastKnownPosition()`, recorre O(N) la polilínea completa con Haversine en el main isolate y reconstruye secuencialmente capas GeoJSON en `_redrawMapLayers()`.
- **Medición / estimación concreta:** **120–160 cruces PlatformChannel/seg + 60 rebuilds completos/seg** del árbol HUD durante horas de conducción → uso sostenido de **35–55% CPU + GPU alta**, frame times de **22–45 ms** en gama media Android (caída a ~20–30 FPS) y **calentamiento térmico severo** del teléfono en el parabrisas (donde además le da el sol).
- **Qué nota el chofer o el dueño en la vida real:** El celular se pone muy caliente en el soporte del parabrisas, el mapa pega tirones al girar o tocar botones y la batería baja incluso conectado a un cargador de auto USB de baja potencia (5V/1A).
- **Optimización exacta recomendada:** Eliminar `setState()` de `_onPuckAnimTick()` (usar `ValueNotifier` exclusivo para velocidad/ETA que solo cambie cada 1 s), limitar `moveCamera`/actualización del GeoJSON del puck a **15–20 FPS** (o usar animación nativa de cámara de MapLibre `animateCamera(duration: 900ms)` en vez de 60 llamadas manuales/seg!), quitar `getLastKnownPosition()` del hot path y mantener un puntero del último índice de polilínea (`O(1)` amortizado).
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-021 · [ALTO] · (UI / JANK)
**`ControlTowerView`: `FlutterMap` sin `RepaintBoundary` animando `2×BoxShadow` a 60 FPS el 76% del tiempo + reconstrucción total de 110 geocercas/200 hitos cada 5 s**
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/control_tower_view.dart:669,735,749-1176,2275,2693-2698`, `lib/features/admin/presentation/widgets/route_elevation_profile_widget.dart:312-436`.
- **Qué ocurre hoy (técnico breve):**
  1. Cada marcador de camión en `ControlTowerView` anima su pulso con `2× BoxShadow` durante **3,8 s de cada ciclo de 5 s (76% del tiempo activo!)** a 60 FPS dentro de `FlutterMap` **sin `RepaintBoundary`** y reconstruyendo toda la pantalla de 3.351 líneas.
  2. Cada 5 s (cada tick de `fleetStreamProvider`), `build()` vuelve a construir desde cero las listas de ~110 `Polygon` de geocercas (sin culling por viewport) y ~200 marcadores de infraestructura vial.
  3. En `route_elevation_profile_widget.dart:312-436`, pasar el mouse (`MouseRegion`/`onHover`) sobre el perfil de elevación llama `setState()` raíz a **60 Hz** aunque el índice del punto más cercano no haya cambiado, repintando todo el `CustomPainter` de la ruta.
- **Medición / estimación concreta:** Con 20 camiones en Torre de Control: `20 camiones × 2 BoxShadow × 60 FPS` = **2.400 desenfoques GPU/seg** en Flutter Web CanvasKit (uso sostenido de **40–70% GPU/CPU** en laptops de oficina con ventilador al máximo) + `~110` polígonos y `~200` marcadores re-instanciados cada 5 s.
- **Qué nota el chofer o el dueño en la vida real:** Al abrir Torre de Control en el computador de la oficina, el ventilador del notebook se acelera a fondo, mover o hacer zoom al mapa se siente lento/pegado y la batería del laptop dura la mitad.
- **Optimización exacta recomendada:** Envolver `FlutterMap` y las capas estáticas (geocercas, infraestructura) en `RepaintBoundary` y memoizar los `Polygon`/`Marker` estáticos (no reconstruirlos cada 5 s); reemplazar `BoxShadow` animado a 60 FPS por un `ScaleTransition` simple o pulso CSS/shader liviano solo para el vehículo seleccionado; y deduplicar `_hoveredIdx` antes de `setState` en `RouteElevationProfileWidget`.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-022 · [ALTO] · (UI / JANK)
**Uso costoso de `BackdropFilter` (`GlassContainer`, `sigma: 14–18`) dentro de `ListView.builder` (con opacidad `0.96` que anula el efecto visual) + animación 60 FPS embebida**
- **Ubicación exacta:** `lib/core/widgets/glass_container.dart:108-115`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:313,724,1165,1798,2761,4094-4126`, `lib/features/trips/presentation/screens/shift_start_screen.dart:90,97`, `lib/features/admin/presentation/widgets/driver_efficiency_matrix_view.dart:204`.
- **Qué ocurre hoy (técnico breve):**
  1. `GlassContainer` (`glass_container.dart:108-115`) ejecuta `ClipRRect` + `BackdropFilter(ImageFilter.blur(sigmaX: 14, sigmaY: 14))` — una de las operaciones GPU más caras en Android/Impeller/Skia (`saveLayer` + doble pase Gaussiano por píxel en cada frame).
  2. En `DriverDashboardScreen`, se renderizan **5+ `GlassContainer`** dentro del `ListView` principal (tarjetas de viaje, banners y cabecera), **la mayoría con `backgroundOpacity: 0.96`** (96% opaco: el ojo humano apenas distingue el blur detrás, pero la GPU igualmente paga el **100% del costo de blur en cada frame de scroll**!). Peor: `_PulsingStatusDot` (`:4094-4126`) corre a **60 FPS dentro del área de blur**, obligando a recomputar el `BackdropFilter` 60 veces/seg aunque el usuario no toque la pantalla!
  3. También se usa `BackdropFilter(sigma: 18)` en el `Drawer` (`:313`), 2 `GlassContainer` dentro de scroll en `ShiftStartScreen` (`:90,97`) y 3 `GlassContainer` en `DriverEfficiencyMatrixView` (`:204`).
- **Medición / estimación concreta:** En teléfonos Android gama baja/media (típicos de flota de conductores: Moto G, Redmi A/Note, Galaxy A14/A24), 3–5 `BackdropFilter(14)` visibles simultáneamente durante scroll + pulso 60 FPS elevan el tiempo de raster GPU de **6 ms a 28–55 ms/frame** (caída a **18–35 FPS** con jank visible y **`+8–12%` extra de batería** mientras el dashboard está en pantalla).
- **Qué nota el chofer o el dueño en la vida real:** Al deslizar la lista de viajes del día en el celular, la pantalla se siente "trabada" o a saltos y el teléfono consume más batería de lo normal en reposo visual.
- **Optimización exacta recomendada:** Cuando `backgroundOpacity >= 0.85` (como en las tarjetas con `0.96`), desactivar `BackdropFilter` automáticamente dentro de `GlassContainer` (renderizando un `Container` translúcido con borde sutil — visualmente idéntico, **10× más rápido en GPU**); reservar `BackdropFilter` (máx. `sigma: 8`) únicamente para overlays modales puntuales fuera de listas con scroll, y sacar `_PulsingStatusDot` de encima de zonas con blur o bajar su frecuencia.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-023 · [ALTO] · (UI / JANK)
**Cómputo pesado síncrono bloqueando el hilo principal (main isolate): Excel/PDF Ziyu (`7,5M` RegExp), 50K mensajes Wialon, 7.294 RegExp/tecla en búsqueda y generación PDF/resize de logos**
- **Ubicación exacta:** `lib/features/admin/domain/services/ziyu_service.dart:15-110,403-518`, `lib/features/admin/domain/models/ziyu_models.dart:37-65`, `lib/features/admin/domain/services/modogps_service.dart:816-1004`, `lib/features/trips/domain/services/fuzzy_search_service.dart:26-82`, `lib/features/admin/presentation/widgets/config_admin_view.dart:137-158`, `lib/features/admin/presentation/widgets/monthly_reports_view.dart:84-123,674-875`, `lib/features/trips/domain/services/pdf_service.dart:143-190`, `lib/core/utils/pdf_generator.dart:210,362`, `lib/features/admin/presentation/widgets/monthly_report_exporter.dart:31-363`, `lib/features/admin/domain/services/cotizacion_pdf_service.dart:29-204`.
- **Qué ocurre hoy (técnico breve):** Todo el procesamiento CPU intensivo corre síncronamente en el hilo de UI (sin `compute()` / `Isolate.run()` ni pre-compilación):
  1. **`ziyu_service.dart` + `ziyu_models.dart:37-65`:** Parsea archivos XLSX/PDF completos en main isolate y reconcilia en $O(N \times M)$ llamando `normalize()` que compila **nuevos `RegExp` dentro del bucle interno** (con 500 filas Ziyu × 500 viajes = hasta **7,5 millones de compilaciones `RegExp`**!).
  2. **`modogps_service.dart:816-1004` (`fetchTripInterval`):** Procesa hasta 50.000 mensajes GPS en $O(P \times G)$ (~10M cálculos Haversine contra geocercas) en el hilo principal.
  3. **`fuzzy_search_service.dart:26-82`:** En cada tecla escrita en origen/destino, recorre los **3.646 clientes** normalizando con `RegExp` no cacheados (**7.294 `RegExp`/tecla!**).
  4. **`config_admin_view.dart:137-158`:** `img.decodeImage` + `copyResize` + `encodePng` de fotos/logos de varios MB en el hilo principal.
  5. **`monthly_reports_view.dart:84-123,674-875`:** Ejecuta **6× `calculateCompanySummary`** + agregaciones por vehículo y por ruta síncronamente dentro de `build()` (y en PDFs: `pdf_service.dart:143-190` hace $O(N^2)$ + `pdf.save()` en UI thread).
- **Medición / estimación concreta:**
  - Conciliación Ziyu (500×500): **400–4.000 ms** de congelamiento total del navegador/app.
  - `fetchTripInterval` (50k msgs): **300–2.500 ms** congelado.
  - Búsqueda de cliente (`fuzzy_search_service`): **40–120 ms por cada tecla** (3–8 frames perdidos al tipear rápido en Android!).
  - Resize de logo en `config_admin_view`: **400–3.500 ms** congelado (riesgo de diálogo "La página no responde" en Chrome).
  - Generación de PDF mensual (`monthly_report_exporter`/`pdf_generator`): **300–1.500 ms** congelado.
- **Qué nota el chofer o el dueño en la vida real:** Al escribir el nombre de un cliente en el teléfono, el teclado se siente lento; al subir un Excel de Ziyu, auditar KM GPS, subir un logo o exportar un PDF, toda la pantalla se congela varios segundos como si se hubiera colgado.
- **Optimización exacta recomendada:** Pre-compilar todos los `RegExp` como `static final`, pre-normalizar una sola vez la lista de 3.646 clientes al cargar (`fuzzy_search_service`) con debounce de 150 ms, indexar viajes por fecha/patente/OS en `ziyu_service` ($O(N+M)$ en vez de $O(N \times M)$), mover decodificación XLSX/PDF/imágenes y `pdf.save()` a `Isolate.run()` (en móvil) / chunks asíncronos con `Future.delayed(Duration.zero)` (en Web), y memoizar `vehicleStats`/`routeStats` fuera de `build()` en `monthly_reports_view`.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-024 · [MEDIO] · (UI / JANK)
**Rebuilds masivos en monolitos sin `.select()`, listas sin virtualización (`Column.map` / `shrinkWrap: true`) y grilla con `horizontalInterval: 500000` en `AnalyticsView`**
- **Ubicación exacta:** `lib/features/admin/presentation/views/dispatch_central_view.dart:1906,3523,4337`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:56,747-873`, `lib/features/admin/presentation/widgets/fuel_performance_view.dart:137-364`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:179-199,457`, `lib/features/admin/presentation/widgets/flota_admin_view.dart:179-184`, `lib/features/admin/presentation/widgets/remuneraciones_view.dart:77-91`, `lib/features/admin/presentation/widgets/analytics_view.dart:301`, `lib/features/admin/presentation/screens/cotizador_screen.dart:1-1026`, `lib/features/admin/presentation/widgets/driver_efficiency_matrix_view.dart:1-558`.
- **Qué ocurre hoy (técnico breve):**
  1. En `dispatch_central_view.dart` (4.176 líneas), cada interacción menor llama `setState(() {})` en la raíz reconstruyendo las 3 columnas completas. En toda la base de código hay **0 usos de `ref.watch(...select(...))`** sobre los más de 50 `ref.watch` activos.
  2. Listas largas renderizadas de golpe sin virtualización (`Column(children: items.map(...))` o `ListView(shrinkWrap: true)` dentro de `SingleChildScrollView`): `kpi_dashboard_view:747-873` (con búsqueda $O(E \times T)$ de gastos por viaje y `BoxShadow` por tarjeta), `fuel_performance_view:137-364` (calcula análisis de flota $O(V \times E)$ dos veces en `build`), `flota_admin_view:179-184` ($O(N^2)$), `remuneraciones_view:77-91` y `monthly_summary_screen:179-199`.
  3. **`analytics_view.dart:301`:** Fija `horizontalInterval: 500000` (CLP) en el gráfico de barras de ingresos/gastos: para una flota de 10–25 camiones facturando `$50M–$200M/mes`, `fl_chart` intenta dibujar **100 a 400 líneas horizontales + 400 widgets `Text` superpuestos** en el eje Y!
- **Medición / estimación concreta:** En `KpiDashboardView` con 300 viajes y 400 gastos del mes: `120.000` comparaciones + 300 tarjetas instanciadas de golpe (~180–350 ms de layout en Web). En `AnalyticsView` a `$100M`: **200 líneas de grilla ilegibles** + caída a <15 FPS al hacer hover en el gráfico.
- **Qué nota el chofer o el dueño en la vida real:** Con flotas medianas, el scroll en KPI y Flota se ralentiza y el gráfico de Analytics se vuelve un bloque sólido ilegible de líneas horizontales cuando las ventas pasan de `$20M` mensuales.
- **Optimización exacta recomendada:** Reemplazar `horizontalInterval: 500000` por un cálculo dinámico `(maxY / 5).clamp(500000, double.infinity)` redondeado a cifra redonda; pre-agrupar gastos por `tripId` en un `Map<String, List<ExpenseModel>>` ($O(E + T)$); migrar listas principales a `ListView.builder` / `SliverList`; usar `.select()` en providers de filtros y extraer paneles de `dispatch_central_view` en sub-widgets independientes.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

## Vector 7 — Resiliencia Offline, Reconexión en Carretera y Caché

### PRF-025 · [CRÍTICO] · (OFFLINE / RUTA)
**Bloqueo total de la UI en carretera sin señal 4G: `await` bloqueante sobre escrituras Firestore con `barrierDismissible: false` + crash duro `Source.server` en Viáticos**
- **Ubicación exacta:** `lib/features/trips/data/repositories/trip_repository.dart:55,90,314,341,357,484`, `lib/features/driver/presentation/widgets/end_trip_dialog.dart:969-1006`, `lib/features/driver/presentation/widgets/end_shift_dialog.dart:370-378`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:3457,3737,3915-3970`, `lib/features/trips/presentation/screens/shift_start_screen.dart:42`, `lib/features/trips/presentation/screens/trip_form_screen.dart:293`, `lib/features/trips/presentation/screens/expense_form_screen.dart:218`.
- **Qué ocurre hoy (técnico breve):** Simulación de viaje real de 5 h con 45 min sin cobertura (ej. Cuesta Barriga, Ruta 68 Túnel Lo Prado/Zapata, Ruta 5 Sur rural o zonas de puerto sin señal):
  1. En Firestore SDK, **`await docRef.set(...)` / `update(...)` / `batch.commit()` NO resuelve hasta recibir ACK del servidor** (aunque el dato SÍ queda encolado localmente en disco!). Como **todas** las pantallas críticas del chofer (`ShiftStartScreen`, `TripFormScreen`, `ExpenseFormScreen`, `EndTripDialog`, `EndShiftDialog`, marcado de hitos en `DriverDashboardScreen`) hacen `await` directo mostrando un spinner bloqueante (y en `EndTripDialog`/`EndShiftDialog` con **`barrierDismissible: false`**), **la pantalla queda congelada indefinidamente** hasta recuperar 4G!
  2. Peor aún: en `EndTripDialog` y `EndShiftDialog`, si el chofer mata la app por creer que se colgó, puede perder el estado de confirmación visual o volver a intentar el cierre creando inconsistencias.
  3. **`trip_repository.dart:314` (`getMonthlyViaticos`):** Fuerza explícitamente `const GetOptions(source: Source.server)` → **lanza excepción dura 100% garantizada** sin conexión (ni siquiera muestra los viáticos cacheados).
  4. Además, en `EndTripDialog`/`EndShiftDialog`, el cálculo GPS previo llama a `ModoGpsService.fetchTripInterval` sin `.timeout()` (`PRF-005`), agravando el cuelgue en señal débil.
- **Medición / estimación concreta:** **100% de congelamiento indefinido** (`∞ segundos` mientras dure la zona sin señal: 15–60 min) en las **6 acciones principales del chofer** (iniciar turno, iniciar viaje, marcar hito, cargar gasto/peaje, cerrar viaje, cerrar turno) + **100% crash** al abrir Viáticos offline.
- **Qué nota el chofer o el dueño en la vida real:** El chofer carga combustible en una estación rural o llega a una planta sin señal, toca "Guardar" o "Finalizar Viaje" y la bolita queda girando para siempre sin dejarlo volver atrás. Termina cerrando la app a la fuerza y dejando de registrar gastos o hitos en carretera.
- **Optimización exacta recomendada:** Para todas las escrituras del chofer en `TripRepository`, adoptar el patrón **offline-first de Firestore**: usar `unawaited(...)` (o `.timeout(Duration(seconds: 3), onTimeout: () {})`) tras validar localmente, mostrar un snackbar `"Guardado offline — se sincronizará al volver la señal"` y cerrar el diálogo inmediatamente (dejando que la cola nativa de Firestore sincronice al reconectar). Eliminar `Source.server` de `trip_repository.dart:314` (usar `Source.serverAndCache`) y agregar timeout de 6 s en la consulta GPS de cierre de viaje con fallback automático a odómetro manual.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante`

---

### PRF-026 · [ALTO] · (OFFLINE / RUTA)
**Caché offline de Firestore DESHABILITADA en Flutter Web (`main.dart`), buffer GPS solo en RAM (se pierden puntos al morir el proceso) y escritura a `SharedPreferences` en cada tecla sin debounce**
- **Ubicación exacta:** `lib/main.dart:19-21`, `lib/core/services/location_service.dart:234,340-344,410-441`, `lib/features/trips/presentation/providers/trip_draft_provider.dart:63-80`, `lib/features/trips/presentation/screens/trip_form_screen.dart:83-89`.
- **Qué ocurre hoy (técnico breve):**
  1. **`main.dart:19-21`:** Jamás configura `FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: true, cacheSizeBytes: ...)`. En Android la persistencia está activa por defecto (40 MB), **pero en Flutter Web viene DESACTIVADA por defecto**! Resultado: cada F5/recarga del panel Admin vuelve a descargar toda la base desde el servidor (sumando lecturas) y un micro-corte de Wi-Fi deja la web en blanco.
  2. **`location_service.dart:234,340-344,410-441`:** `pointsBuffer` vive únicamente en RAM dentro del isolate de fondo. Si Android mata el servicio en una zona sin señal (tras 45 min offline), se pierden hasta **2.500 puntos**; además `stopTracking()` (`:410-441`) limpia estado **sin hacer flush de los últimos `< 25` puntos** del buffer.
  3. **`trip_draft_provider.dart:63-80` + `trip_form_screen.dart:83-89`:** Llama `prefs.setString(...)` con el borrador JSON completo en **cada tecla** (sin debounce), tiene condición de carrera si el usuario escribe antes de que termine `_loadDraft()` y ejecuta `json.decode` sin `try/catch` (si el JSON se corrompe en un apagón, rompe la carga del formulario de viaje).
- **Medición / estimación concreta:** En Admin Web, activar persistencia IndexedDB + límites en streams reduce **`~40–65%`** las lecturas de recarga diaria. En `TripFormScreen`, escribir 40 caracteres genera **40 serializaciones + 40 escrituras a disco XML** en el main thread (vs. 1 escritura con debounce de 500 ms).
- **Qué nota el chofer o el dueño en la vida real:** Si en la oficina se corta internet 10 segundos o refrescan la página, el panel web pierde todo lo cargado; y si al chofer se le reinicia el celular sin señal, pierde el tramo reciente.
- **Optimización exacta recomendada:** Configurar explícitamente `FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: true, cacheSizeBytes: 100 * 1024 * 1024)` en `main.dart` (manejando `try/catch` multi-tab en Web); hacer flush del buffer antes de `stopTracking()` (si se conserva rastreo móvil); agregar debounce de 500 ms y `try/catch` en `trip_draft_provider.dart`.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-027 · [MEDIO] · (OFFLINE / RUTA)
**Cero *exponential backoff* ni *circuit breaker* en las 6 APIs externas (OSRM, Nominatim, Open-Meteo, ModoGPS/Wialon, `mindicador.cl`, Groq)**
- **Ubicación exacta:** `lib/features/driver/domain/services/cabin_routing_service.dart:191-215,360-395,634`, `lib/features/trips/domain/services/route_mission_service.dart:425-480,605`, `lib/features/admin/domain/services/modogps_service.dart:610-650`, `lib/features/admin/domain/services/tax_indicator_service.dart:9-20`, `lib/features/admin/domain/services/ai_analytic_service.dart:54-85`.
- **Qué ocurre hoy (técnico breve):**
  1. Cuando el celular pierde señal o una API pública responde 429/5xx, ninguna de las 6 integraciones aplica espera exponencial ni *circuit breaker*:
     - **ModoGPS/Wialon:** `Timer.periodic` sigue disparando peticiones fallidas cada 5 s (Admin) y cada 8 s (Chofer) sin pausa durante toda una caída o zona sin cobertura.
     - **Nominatim (`cabin_routing_service`):** Al resolver varias paradas sin match (`PRF-011`), dispara solicitudes en ráfaga violando la política oficial de **1 req/seg** (riesgo de baneo HTTP 429/403 por IP compartida móvil!).
     - **Groq (`ai_analytic_service.dart:54-85`):** Al fallar por `SocketException` (sin internet), intenta inmediatamente los 4 modelos de respaldo en bucle en lugar de abortar en el primer error de red.
     - **OSRM / Open-Meteo / `mindicador.cl`:** Reintentos sin jitter ni caché negativo temporal (`cooldown` ante error).
- **Medición / estimación concreta:** 1 hora sin señal con `DriverDashboardScreen` abierto = **450 intentos fallidos de socket Wialon** reactivando el módem 4G en búsqueda de red (`+3–5%` batería extra desperdiciada). Ráfaga Nominatim = **baneo temporal 429** rompiendo geocodificación de destinos.
- **Qué nota el chofer o el dueño en la vida real:** En zonas sin señal el teléfono insiste cada pocos segundos drenando batería, y en días de alta actividad Nominatim empieza a fallar al buscar direcciones de clientes nuevos.
- **Optimización exacta recomendada:** Implementar un wrapper HTTP compartido con *exponential backoff* (`2 s → 4 s → 8 s → 16 s → máx. 60 s`) + detección de conectividad (`connectivity_plus` / pausa en `SocketException`), cola con rate-limit de `1.100 ms` para Nominatim y abortar inmediatamente el fallback de modelos Groq ante `SocketException`.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

## Vector 8 — Peso del APK, Tiempo de Arranque, Bundle Flutter Web y `functions/index.js`

### PRF-028 · [ALTO] · (PESO / ARRANQUE)
**APK universal sobredimensionado (~55–75 MB): motores duplicados de mapas y PDF, `isShrinkResources = false`, sin splits por ABI, 5 dependencias muertas y audio `.wav` duplicado**
- **Ubicación exacta:** `pubspec.yaml:36-74`, `android/app/build.gradle.kts:39-44`, `assets/sounds/bitacora_alert.wav`, `android/app/src/main/res/raw/bitacora_alert.wav`.
- **Qué ocurre hoy (técnico breve):**
  1. **Doble motor de mapas:** `pubspec.yaml` empaca simultáneamente `maplibre_gl` (librerías nativas C++ `libmapbox-gl.so` para `armeabi-v7a`, `arm64-v8a` y `x86_64` — **`~18–26 MB`** solos en APK universal!) **y** `flutter_map`.
  2. **Doble motor de PDF:** incluye `pdf` + `printing` **y** `syncfusion_flutter_pdf` (`~4–6 MB` en el bundle), siendo que Syncfusion solo se usa en `ziyu_service.dart` (flujo 100% Admin Web, jamás en la APK Chofer!).
  3. **`android/app/build.gradle.kts:41`:** Tiene `isMinifyEnabled = true`, pero **`isShrinkResources = false`** y **no configura `splits { abi }`**, obligando a cada chofer a descargar librerías nativas de 3 arquitecturas en cada OTA por 4G.
  4. **5 dependencias declaradas con 0 imports en todo `lib/`** (verificado por grep completo): `firebase_storage`, `dartz`, `freezed_annotation`, `json_annotation`, `riverpod_annotation` (más `google_fonts` sin uso activo en runtime).
  5. **`bitacora_alert.wav` (`224 KB`)** está duplicado idénticamente en `assets/sounds/` y `android/app/src/main/res/raw/` (y sin comprimir a OGG/MP3 de ~18 KB).
- **Medición / estimación concreta:** Peso estimado actual del APK release universal: **`~55–75 MB`** (descarga OTA por chofer en 4G: ~1–2 min). Habilitando `--split-per-abi` (`arm64-v8a`), `isShrinkResources = true`, eliminando dependencias muertas y comprimiendo audio: baja a **`~22–32 MB` (`-50% a -60%` de peso!)**.
- **Qué nota el chofer o el dueño en la vida real:** Cada actualización OTA de la app tarda en bajar por datos móviles, ocupa demasiado espacio en celulares económicos de 32/64 GB y puede fallar la descarga en carretera.
- **Optimización exacta recomendada:** Activar `isShrinkResources = true` (manteniendo `res/raw/keep.xml` para el sonido de notificación), compilar y publicar OTA con `--split-per-abi` (o `arm64-v8a` prioritario + fallback), eliminar las 4 dependencias realmente muertas (`dartz`, `freezed_annotation`, `json_annotation`, `riverpod_annotation` — conservar `firebase_storage` para migrar el audio PTT de `PRF-004`!), convertir `bitacora_alert.wav` a `.ogg` (~18 KB) sin duplicarlo, y evaluar separar target o cargar diferidamente el visor Ziyu.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-029 · [ALTO] · (PESO / ARRANQUE)
**Arranque en frío bloqueado antes de `runApp()` en `main.dart`: `PushNotificationService.initialize()` (red FCM + permisos OS) y carga síncrona de `385 KB` de assets en el hilo principal**
- **Ubicación exacta:** `lib/main.dart:15-41`, `lib/core/services/push_notification_service.dart:118-175`, `lib/features/trips/domain/services/distance_service.dart:14-35`, `lib/features/trips/domain/services/fuzzy_search_service.dart:11-24`.
- **Qué ocurre hoy (técnico breve):** Antes de ejecutar `runApp()` (mientras el usuario solo ve el splash screen congelado), `main()` encadena **5 `await` secuenciales bloqueantes**:
  1. `await Firebase.initializeApp(...)`
  2. `await initializeDateFormatting('es_CL', null)`
  3. **`await PushNotificationService.initialize()`:** solicita permisos del sistema y hace `await _fcm.getToken()` por red **antes del primer frame**! Si el chofer abre la app sin señal 4G o con señal lenta, **`getToken()` puede colgar el arranque 10–30 segundos en pantalla blanca/splash**!
  4. `await LocationService.initializeService()`
  5. `await Future.wait([DistanceService.loadDistances(), FuzzySearchService.loadClients()])`: lee y decodifica síncronamente **`distancias_clientes.json` (305,9 KB)** + **`clientes_limpio_mayusculas.txt` (70,9 KB, 3.646 líneas)** en el main isolate, ocupando ~2–3 MB RAM incluso cuando el usuario que abre la app ni siquiera va a crear un viaje todavía.
- **Medición / estimación concreta:** Cold start estimado en gama media Android: **`~2,8–4,5 s`** con buen 4G y **`10–30+ s`** (riesgo de ANR del sistema Android a los 5 s!) al abrir la app sin conexión debido a `PushNotificationService.initialize()`.
- **Qué nota el chofer o el dueño en la vida real:** Al abrir la app en una zona rural sin internet, se queda pegada en el logo inicial durante muchos segundos (o Android muestra "Bitácora no responde") antes siquiera de mostrar el botón de turno o viajes.
- **Optimización exacta recomendada:** Dejar antes de `runApp()` únicamente `WidgetsFlutterBinding.ensureInitialized()`, `Firebase.initializeApp()` y `FirebaseFirestore.instance.settings`. Mover `PushNotificationService.initialize()`, `LocationService.initializeService()` y `initializeDateFormatting` a inicialización **diferida post-primer-frame** (`unawaited(...)` tras `runApp` o dentro del widget raíz), y cargar `DistanceService`/`FuzzySearchService` de manera perezosa (*lazy*) al abrir `TripFormScreen`/`CotizadorScreen` (o en background vía `Isolate.run()`).
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-030 · [CRÍTICO] · (COSTO FIREBASE) · `Ref: CNT-039`
**`functions/index.js`: Cron `syncLiotGps` cada 2 min 24/7 escribe hasta `540.000 docs/mes` a colección muerta `gps_monitor` (0 lectores) + `dailyDocumentCheck` full-scan + `axios` global**
- **Ubicación exacta:** `functions/index.js:1-3,58-107,185-227,251-296`.
- **Qué ocurre hoy (técnico breve):** Profundizando `CNT-039` desde el enfoque FinOps/Cloud Functions (se activa en cuanto el proyecto migre a plan Blaze):
  1. **`syncLiotGps` (`:58-107`):** Corre en schedule `"every 2 minutes"` **24 horas, 365 días** (**720 invocaciones/día = 21.600 invocaciones/mes**), incluso de madrugada o domingo con la flota apagada. Escribe cada camión en la colección **`gps_monitor`**, que verificamos tiene **0 lectores en todo `lib/`**! Además usa `positions.find(...)` en $O(N^2)$, no define `timeout` en `axios.get`, y hace un único `db.batch()` sin chunking de 500 ops (crashea si la flota supera 500 unidades).
  2. **`dailyDocumentCheck` (`:251-296`):** Ejecuta `db.collection("vehiculos").get()` (escaneo global de **todos los vehículos de todos los clientes sin paginación**) y llama `await notifyAdmins(...)` **secuencialmente dentro de un bucle `for`** (latencia lineal + riesgo de superar timeout por defecto de 60 s con cientos de alertas).
  3. **Cold starts y 1st-gen:** `const axios = require("axios");` (`:3`) en scope global penaliza **todas** las demás funciones (`onTripFinished`, `onExpenseCreated`, `onNewServiceRequest`) que no usan `axios` (+150–300 ms cold start); ninguna función declara `.runWith({ memory, timeoutSeconds, maxInstances })` (riesgo de escalado descontrolado ante bucle de triggers).
  4. **`onTripFinished` (`:185-227`, `Ref: CNT-039`):** Agrega `2–4` lecturas + `1` escritura por cierre de viaje y **vuelve a dispararse en cada edición posterior** (ej. al borrar una liquidación o corregir un monto), sumando escrituras y corrompiendo odómetros.
- **Medición / estimación concreta:**
  - `syncLiotGps` en 25 camiones: `720 runs/día × 25 camiones` = **`18.000 escrituras/día = 540.000 escrituras/mes`** tiradas a una colección que nadie lee (`90%` de la cuota diaria Spark solo por este cron + **`~US$0,97/mes` directos** solo en 25 camiones; con 100 camiones = `2,16M W/mes ≈ US$3,89/mes` + invocaciones/egress).
  - `dailyDocumentCheck` en 250 camiones multi-tenant: 250 R + hasta 500–1.000 escrituras/notificaciones secuenciales (>60 s = timeout!).
- **Qué nota el chofer o el dueño en la vida real:** El día que el dueño pase a plan Blaze para habilitar notificaciones push o crecer a más clientes, `syncLiotGps` empezará a quemar medio millón de escrituras mensuales sin que ninguna pantalla de la app muestre esos datos.
- **Optimización exacta recomendada:** **Eliminar o desactivar `syncLiotGps`** hasta que exista un lector real (y si se usa, espaciarlo a 5–10 min solo en horario laboral o bajo demanda); mover `require("axios")` a lazy-load dentro de la función que lo necesite; migrar a Cloud Functions v2 (o definir `.runWith({ memory: "256MB", timeoutSeconds: 60, maxInstances: 10 })`); paralelizar notificaciones con `Promise.allSettled` en lotes y corregir `onTripFinished` para correr únicamente en transición `before.status !== 'Completado' && after.status === 'Completado'`.
- **¿Bloquea escalar en Spark o vender a terceros?** `SÍ — Bloqueante` *(al activar Blaze)*

---

### PRF-031 · [BAJO] · (PESO / ARRANQUE)
**Doble serialización JSON en `wialonJsonp` Web, `emisorLogoBase64` inflando `configuraciones_empresa` y `ThemeData` recreado en cada acceso**
- **Ubicación exacta:** `web/index.html:143-173`, `lib/features/admin/domain/services/wialon_caller_web.dart:8-10`, `lib/features/admin/domain/models/company_config_model.dart:37`, `lib/core/theme/app_theme.dart:274,355`.
- **Qué ocurre hoy (técnico breve):**
  1. `web/index.html:143-173` recibe el objeto JS nativo de Wialon JSONP, lo convierte a texto con `JSON.stringify(data)` y lo pasa a Dart donde `wialon_caller_web.dart:8-10` hace `jsonDecode(...)`. En `fetchTripInterval` (25 lotes de 2.000 mensajes), esto genera **25–50 MB de churn de strings** en el GC del navegador.
  2. `CompanyConfigModel` guarda `emisorLogoBase64` (`~100–400 KB`) dentro del documento principal `configuraciones_empresa/{idEmpresa}`, que es descargado por **10+ vistas** que solo necesitan porcentajes de comisión o nombre de empresa.
  3. `AppTheme.darkTheme` y `AppTheme.lightTheme` son getters computados que instancian un nuevo `ThemeData` completo en cada llamada en lugar de `static final`.
- **Medición / estimación concreta:** Cada apertura de Admin Web con logo de 250 KB transfiere `250 KB` extra innecesarios; en 25 lotes Wialon Web se reservan `~25–50 MB` transitorios de heap JS/WASM.
- **Qué nota el chofer o el dueño en la vida real:** Impacto menor individual, pero contribuye a pausas breves del recolector de basura en Chrome y a tiempos de carga algo mayores al abrir el panel Web en conexiones lentas.
- **Optimización exacta recomendada:** Almacenar el logo en Firebase Storage (guardando solo `emisorLogoUrl` en `configuraciones_empresa`), cachear `AppTheme.darkTheme`/`lightTheme` como `static final` y mantener un tamaño razonable de lotes en Wialon Web (o mover a proxy Cloud Function en Blaze para evitar JSONP).
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

### PRF-032 · [INFORMATIVO] · (PESO / ARRANQUE)
**Buenas prácticas verificadas de rendimiento ya presentes en el proyecto (conservar durante remediación)**
- **Ubicación exacta:** `lib/features/admin/presentation/screens/admin_dashboard_screen.dart:505-567`, `web/index.html:34-123,174`, `lib/core/theme/app_theme.dart:1-450`, `lib/features/trips/presentation/widgets/axle_schematic_widget.dart:1-412`, `lib/features/admin/presentation/providers/dispatch_draft_provider.dart:1-331`, `lib/features/admin/domain/services/cierre_mensual_service.dart:689-696`, `lib/features/chat/data/repositories/fleet_chat_repository.dart:38`.
- **Qué ocurre hoy (técnico breve):** La auditoría del 100% de los archivos confirmó 7 decisiones de arquitectura sólidas que conviene **no romper** al corregir los hallazgos anteriores:
  1. `AdminDashboardScreen` (`:505-567`) usa `switch` perezoso en lugar de `IndexedStack` (solo monta la pestaña activa; bastará añadir `.autoDispose` a los providers para aprovecharlo al 100%).
  2. `web/index.html` (`:34-123,174`) implementa un splash inline instantáneo (sin bloquear render) y carga `flutter_bootstrap.js` con `async`.
  3. `app_theme.dart` no descarga fuentes externas en runtime (cero latencia de `google_fonts` en carretera).
  4. `AxleSchematicWidget` implementa `shouldRepaint` correctamente comparando propiedades (cero repintados ociosos).
  5. `DispatchDraftProvider` usa debounce de 350 ms y limpia correctamente su `Timer` en `ref.onDispose`.
  6. `CierreMensualService` (`:689-696`) ya implementa chunking seguro de `WriteBatch` a 450 operaciones (modelo a replicar en `csv_importer_dialog` y `functions/index.js`).
  7. `FleetChatRepository` (`:38`) ya aplica `.limit(35)` al historial del chat (faltando `.autoDispose` y migrar binarios a Storage).
- **Medición / estimación concreta:** Ahorra ~500 ms en primer pintado Web, evita montar 16 vistas simultáneas en el árbol de widgets y previene fallos de límite de 500 ops en cierres mensuales.
- **Qué nota el chofer o el dueño en la vida real:** El panel Web muestra respuesta visual inmediata al abrir el enlace y los gráficos de ejes MOP responden instantáneamente sin tirones.
- **Optimización exacta recomendada:** Preservar estos patrones y extender el chunking de 450 ops + debounce + `ref.onDispose` al resto de servicios del proyecto.
- **¿Bloquea escalar en Spark o vender a terceros?** `NO — Mejora recomendada`

---

## 9. Semáforo General de Batería, Rendimiento y Costos

| # | Pilar Auditado | Nota (1–10) | Estado | Veredicto Directo para el Dueño |
|---:|---|:---:|:---:|---|
| 1 | **GPS, Background y Batería Android (12 h)** | **2,5 / 10** | 🔴 CRÍTICO | Doble Foreground Service + WakeLock 12 h (incluso detenido 5 h) + 30k `prefs.reload()` + fallback 1 Hz + rastreo duplicado con ModoGPS drenan **65–95% de batería/turno**. |
| 2 | **Audio PTT, TTS, Notificaciones y 4G** | **3,5 / 10** | 🔴 CRÍTICO | Polling Wialon cada 8 s (`81–324 MB/12 h`) + tiles 3D + audios PTT Base64 sin `.autoDispose` (`9,9 GB/mes` egress en 20 choferes) y fuga de `.m4a` en disco. |
| 3 | **Streams Firestore y Lecturas/Escrituras** | **1,5 / 10** | 🔴 CRÍTICO | `checkForUpdate` en cada rebuild, `_getHost()` sin caché, `DispatchCentral` con streams inline y 2 colecciones write-only (`viajes/puntos`, `raw_positions`) **reventan Spark incluso con 1 camión**. |
| 4 | **Reglas Ocultas `get()` e Índices** | **3,0 / 10** | 🔴 CRÍTICO | Sin Custom Claims las reglas cobran hasta **207k lecturas fantasma/día** en 25 camiones; faltan **2 índices obligatorios** (`FAILED_PRECONDITION`) y hay 3 huérfanos. |
| 5 | **Memoria, Ciclo de Vida y `dispose()`** | **3,5 / 10** | 🔴 CRÍTICO | Recreación destructiva de `GoRouter`, **58 recursos sin `dispose()`**, 50+ `setState` sin `mounted`, 8 cachés sin tope y crash 100% en Despacho Central `< 1180 px`. |
| 6 | **Rendimiento UI / GPU / Jank** | **4,5 / 10** | 🟠 ALTO | Navegador llamando `setState` + `moveCamera` a 60 FPS, `ControlTower` con 2.400 blurs GPU/s, `BackdropFilter` sobre tarjetas 96% opacas y Excel/Ziyu/Fuzzy congelando el hilo principal. |
| 7 | **Resiliencia Offline en Carretera** | **2,0 / 10** | 🔴 CRÍTICO | **Spinner infinito bloqueante** en las 6 acciones del chofer al perder 4G + crash duro `Source.server` en Viáticos + caché offline desactivada en Flutter Web. |
| 8 | **Peso APK, Arranque y Cloud Functions** | **4,0 / 10** | 🟠 ALTO | APK universal `~55–75 MB`, `PushNotificationService` colgando arranque sin 4G, y cron `syncLiotGps` escribiendo `540k docs/mes` a colección muerta `gps_monitor`. |
| — | **NOTA GLOBAL FASE 3** | **3,1 / 10** | 🔴 **NO APTO PARA ESCALAR HOY** | **Bloqueado hoy para Spark multi-cliente y turnos 12 h sin cargador.** Lo positivo: el **95% del problema** viene de 6 causas raíz muy concretas; remediando P0+P1, el sistema baja **>99% en consumo Firebase** (caben **25+ camiones gratis en Spark**), duplica la autonomía de batería y funciona 100% offline en carretera. |

---

## 10. Tabla de Verificación Exacta de Conteo

### 10.1 Verificación por Severidad (1 a 1 con las fichas `PRF-001`..`PRF-032`)
| Severidad | Cantidad | IDs exactos verificados |
|---|---:|---|
| `[CRÍTICO]` | **14** | `PRF-001`, `PRF-002`, `PRF-004`, `PRF-007`, `PRF-008`, `PRF-009`, `PRF-010`, `PRF-011`, `PRF-014`, `PRF-015`, `PRF-016`, `PRF-019`, `PRF-025`, `PRF-030` |
| `[ALTO]` | **13** | `PRF-003`, `PRF-005`, `PRF-012`, `PRF-013`, `PRF-017`, `PRF-018`, `PRF-020`, `PRF-021`, `PRF-022`, `PRF-023`, `PRF-026`, `PRF-028`, `PRF-029` |
| `[MEDIO]` | **3** | `PRF-006`, `PRF-024`, `PRF-027` |
| `[BAJO]` | **1** | `PRF-031` |
| `[INFORMATIVO]` | **1** | `PRF-032` |
| **TOTAL** | **32** | **Suma exacta: `14 + 13 + 3 + 1 + 1 = 32` fichas `PRF-001`..`PRF-032`** |

### 10.2 Verificación por Categoría
| Categoría | Cantidad | IDs exactos verificados |
|---|---:|---|
| `BATERÍA` | **4** | `PRF-001`, `PRF-002`, `PRF-003`, `PRF-005` |
| `COSTO FIREBASE` | **12** | `PRF-004`, `PRF-006`, `PRF-007`, `PRF-008`, `PRF-009`, `PRF-010`, `PRF-011`, `PRF-012`, `PRF-013`, `PRF-014`, `PRF-015`, `PRF-030` |
| `MEMORIA / CRASH` | **4** | `PRF-016`, `PRF-017`, `PRF-018`, `PRF-019` |
| `UI / JANK` | **5** | `PRF-020`, `PRF-021`, `PRF-022`, `PRF-023`, `PRF-024` |
| `OFFLINE / RUTA` | **3** | `PRF-025`, `PRF-026`, `PRF-027` |
| `PESO / ARRANQUE` | **4** | `PRF-028`, `PRF-029`, `PRF-031`, `PRF-032` |
| **TOTAL** | **32** | **Suma exacta: `4 + 12 + 4 + 5 + 3 + 4 = 32`** |

### 10.3 Verificación de Bloqueantes (Spark / Venta SaaS a Terceros)
| Clasificación | Cantidad | IDs exactos verificados |
|---|---:|---|
| `SÍ — Bloqueante` | **16** | `PRF-001`, `PRF-002`, `PRF-003`, `PRF-004`, `PRF-007`, `PRF-008`, `PRF-009`, `PRF-010`, `PRF-011`, `PRF-012`, `PRF-014`, `PRF-015`, `PRF-016`, `PRF-019`, `PRF-025`, `PRF-030` |
| `NO — Mejora recomendada` | **16** | `PRF-005`, `PRF-006`, `PRF-013`, `PRF-017`, `PRF-018`, `PRF-020`, `PRF-021`, `PRF-022`, `PRF-023`, `PRF-024`, `PRF-026`, `PRF-027`, `PRF-028`, `PRF-029`, `PRF-031`, `PRF-032` |
| **TOTAL** | **32** | **Suma exacta: `16 + 16 = 32`** |

---

## 11. Proyección Cuantitativa de Consumo y Costo Firebase (Spark vs. Blaze)

### Supuestos Explícitos del Modelo
- **Operación por camión:** 1 turno de **12 horas/día**, **2 viajes/camión**, **300 km/camión**, **26 días laborales/mes**, empresa con ~6 meses de historial acumulado (~300 viajes y ~350 gastos/camión).
- **Operación Admin Web:**
  - *1 camión (operación personal):* 1 Admin revisando ~1 h/día (~3 despachos, 150 docs activos).
  - *5 / 10 / 25 camiones:* 1 Admin Web abierto **4 h/día por cada PyME de 5 camiones** (~15 despachos/PyME/día, escenario conservador de `PRF-008`: 211.200 R en Despacho Central + 4 h de Torre de Control/harvest).
- **Tarifas oficiales Firestore (región estándar `us-central1`):**
  - **Cuota gratuita diaria (Spark y tramo gratis de Blaze):** `50.000` lecturas/día · `20.000` escrituras/día · `1 GiB` almacenamiento · `10 GiB/mes` egress.
  - **Excedente Blaze:** `US$0,06 / 100.000 lecturas` · `US$0,18 / 100.000 escrituras`.
- **Estado HOY (sin arreglar) por unidad base:**
  - *Por camión APK:* `20.000 R` directas (`15.000` `checkForUpdate` + `4.500` formularios/perfil/resumen + `500` chat) + `6.440 R` ocultas por reglas (`5.400` rechazos `_getHost()` + `800` `viajes/puntos` + `240` resto) · **`10.080 W`** (`10.000` `viajes/puntos` + `80` viajes/gastos/chat).
  - *Por Admin Web (4 h/día, PyME 5 camiones):* `230.580 R` directas (`211.200` `DispatchCentral` + `12.000` Tab 0/meses + `2.880` `_getHost()` + `4.500` resto) + `9.260 R` ocultas por reglas (`4.800` `_saveRaw` + `2.880` `_getHost()` + `1.580` resto) · **`4.920 W`** (`4.800` `_saveRaw` + `120` CRUD).
- **Estado POST-REMEDIACIÓN (P0 + P1):** Custom Claims (`0` lecturas de reglas), `viajes/puntos`, `raw_positions` y `syncLiotGps` eliminados, `checkForUpdate` 1×/día, `_getHost()` cacheado, streams memoizados + `.autoDispose` + caché IndexedDB Web, PTT en Firebase Storage:
  - *Por camión APK:* ~`140 R/día` (`0` reglas) · ~`28 W/día`.
  - *Por Admin Web (4 h/día):* ~`250 R/día` (`0` reglas) · ~`20 W/día`.

### Tabla Comparativa: HOY (Sin Arreglar) vs. POST-REMEDIACIÓN

| Escenario | HOY Lecturas/día (Directas + Reglas `get()`) | HOY Escrituras/día | HOY ¿Cabe en Spark Gratis? | HOY Excedente Blaze/mes *(solo Firestore)* | POST-REM Lecturas/día *(0 reglas)* | POST-REM Escrituras/día | POST-REM ¿Cabe en Spark Gratis? | POST-REM Blaze/mes |
|---|---:|---:|:---:|---:|---:|---:|:---:|---:|
| **1 camión** *(personal, Admin 1 h)* | **51.590** (`43.880 + 7.710`) | **10.350** | ❌ **NO** (`103%` R) | **US$0,03** *(bloquea Spark)* | **320** | **40** | ✅ **SÍ** (`0,6%` R) | **US$0,00** |
| **5 camiones** *(1 PyME, 1 Admin 4 h)* | **372.040** (`330.580 + 41.460`) | **55.320** | ❌ **NO** (`7,4×` R · `2,8×` W) | **US$6,67** *(~US$10–12 c/Functions)* | **950** | **160** | ✅ **SÍ** (`1,9%` R) | **US$0,00** |
| **10 camiones** *(2 PyMEs, 2 Admins 4 h)* | **744.080** (`661.160 + 82.920`) | **110.640** | ❌ **NO** (`14,9×` R · `5,5×` W) | **US$15,07** *(~US$22–30 c/Functions+PTT)* | **1.900** | **320** | ✅ **SÍ** (`3,8%` R) | **US$0,00** |
| **25 camiones** *(5 PyMEs, 5 Admins 4 h)* | **1.860.200** (`1.652.900 + 207.300`) | **276.600** | ❌ **NO** (`37,2×` R · `13,8×` W) | **US$40,25** *(~US$55–95 c/Functions+PTT+12m)* | **4.750** | **800** | ✅ **SÍ** (`9,5%` R) | **US$0,00** |

> **Lectura clave para el dueño:** Hoy, **ni siquiera 1 camión personal cabe con tranquilidad en el plan gratuito Spark**, y en 25 camiones el gasto operativo mensual se dispara (y sigue subiendo mes a mes por `PRF-009` + `raw_positions` + egress PTT + `syncLiotGps`). Tras aplicar P0+P1, el consumo cae **`-99,7%` en lecturas y `-99,7%` en escrituras**: **25 camiones usan menos del 10% del tramo gratuito de Firestore** (con margen teórico hasta ~200–250 camiones antes de pagar el primer dólar de lecturas/escrituras!).

---

## 12. Perfil Estimado de Batería en Turno de 12 Horas (APK Android)

*Referencia: smartphone Android gama media de flota (`5.000 mAh`, pantalla 60 Hz brillo medio-alto en cabina, cobertura 4G mixta carretera/puerto).*

| Estado Operativo (Duración típica en turno 12 h) | Causas de Drenaje HOY | Drenaje HOY (%/h y total) | Drenaje POST-REMEDIACIÓN | Ahorro Real |
|---|---|---:|---:|---:|
| **1. Jornada Cerrada** *(noche / casa — 12 h)* | Si cerró sesión sin cerrar turno (`PRF-001`), FGS + WakeLock + GPS siguen vivos; si cerró turno bien, solo FCM pasivo. | **0,3%/h** *(cerrado limpio)* · **2,5–3,5%/h** *(si cerró sesión con turno abierto = `30–42%` en la noche!)* | **0,2–0,3%/h** (`~3%` en 12 h — stop garantizado al cerrar sesión) | **-90%** en fuga nocturna |
| **2. En Ruta con Navegador Abierto** *(conducción activa — 4 h)* | Pantalla encendida + MapLibre 3D `tilt: 52°` + 60 FPS root `setState` + 120 IPC/s + GPS `high`/fallback `bestForNavigation` + `prefs.reload()` cada 10 m + Wialon 8 s. | **14–19%/h** (**`56–76%`** en 4 h; se calienta incluso enchufado en USB 1A) | **7–10%/h** (**`28–40%`** en 4 h; 2D liviano, 15 FPS, sin root `setState`, Wialon 30 s) | **-45% a -50%** |
| **3. En Ruta en Segundo Plano** *(pantalla apagada — 3 h)* | Doble FGS + `enableWakeLock: true` + GPS `high` 10 m + 30k `prefs.reload()`/notificaciones + subida `viajes/puntos` + Wialon 8 s si vuelve al dashboard + `BackdropFilter`. | **3,5–5,0%/h** (**`11–15%`** en 3 h) | **0,6–1,2%/h** (**`2–4%`** en 3 h; o **0,3%/h** en modo ModoGPS puro!) | **-75% a -85%** |
| **4. Esperando Carga / Puerto Detenido** *(estacionado — 5 h)* | **Sin detección de inmovilidad (`PRF-001`):** WakeLock + GPS `high` impiden Doze Mode durante las 5 horas completas + polling Wialon si abre la app. | **2,2–3,2%/h** (**`11–16%`** desperdiciados parado!) | **0,3–0,5%/h** (**`1,5–2,5%`** en 5 h; pausa GPS a los 5 min detenido → Doze Mode activo) | **-85%** |
| **TOTAL TURNO DE 12 H** *(4 h nav + 3 h bg + 5 h espera)* | — | **`78–107%` (NO termina el turno sin cargador)** | **`32–47%` (termina el turno con >50% batería libre)** | **~50–60% menos consumo total** |

### Veredicto Honesto: ¿Conviene Apagar o Degradar el GPS del Celular Cuando la Empresa Usa ModoGPS/Wialon?
**SÍ — Rotundamente SÍ.** La auditoría del 100% del código demostró un hecho contundente:
1. Hoy el GPS en segundo plano del celular (`location_service.dart`) sirve para **dos cosas**: (a) grabar `viajes/{id}/puntos` — que **ninguna pantalla ni servicio lee jamás (0 lectores)**, y (b) disparar alertas de romanas/peajes en `SilentNavigatorService` / `RouteLiveMonitor`.
2. Todo el cálculo oficial de KM GPS, auditoría de rutas, geocercas de llegada y Torre de Control ya viene de **ModoGPS/Wialon** (antena conectada a la batería de 24 V del camión, cero gasto al celular del chofer).
3. **Estrategia óptima recomendada por modo de empresa:**
   - **Empresas CON ModoGPS/Wialon (modo por defecto):** **Apagar 100% la grabación a `viajes/{id}/puntos`**. Mantener el GPS del teléfono **APAGADO en reposo/espera y en Dashboard**, y encender el GNSS del celular **únicamente** en dos momentos: (i) cuando el chofer abre voluntariamente `CabinNavigatorScreen` (navegación giro a giro + alertas de romanas/peajes), o (ii) opcionalmente en modo `balanced` (`distanceFilter: 250 m`, sin WakeLock) solo si el chofer activa "Alertas de Romana en Segundo Plano". Esto reduce el drenaje en segundo plano de **~35% a <3% en todo el turno** y ahorra **10.000 escrituras/camión/día** en Firebase.
   - **Empresas SIN GPS satelital (clientes PyME futuros sin ModoGPS):** Activar un flag en `CompanyConfigModel` (`usaGpsSatelital: false`) que habilite el respaldo móvil eficiente: GPS `high` solo durante viaje `'En Ruta'` en movimiento (`>5 km/h`), empaquetando 20–30 coordenadas en **1 solo documento cada 500 m** (`~30 escrituras/día`, en vez de `10.000`), y apagándolo automáticamente al detectar detención `>5 min` o fin de viaje.

---

## 13. Tabla Maestra de Fugas de Memoria / `dispose()` y `firestore.indexes.json`

### 13.1 Inventario Completo de Recursos sin Liberar (`PRF-017` — 58 Recursos + 4 Listeners Acumulativos)

| Archivo | Línea(s) | Recurso sin liberar | Cant. | Severidad del Riesgo |
|---|---|---|---:|---|
| `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart` | `877-879, 995-1003, 1114-1122, 1529-1531` | `TextEditingController` en 4 diálogos CRUD (viajes/gastos/edición) | **24** | Alto (fuga repetida en cada apertura) |
| `lib/features/driver/presentation/screens/driver_dashboard_screen.dart` | `1681, 3066, 3463-3464, 3577-3578, 3764` | `TextEditingController` en modales/sheets de hito, gasto y turno | **7** | Alto (uso diario frecuente en APK) |
| `lib/features/admin/presentation/widgets/flota_admin_view.dart` | `534-544` | `TextEditingController` (estanque auxiliar/Genset: `auxId`, `auxCap`, `auxConsumo`, `auxHorometro`, `auxUltHorometro`) | **5** | Medio |
| `lib/features/admin/presentation/widgets/create_incidencia_dialog.dart` | `28-34` | `TextEditingController` en diálogo de incidencia | **4** | Medio |
| `lib/features/admin/presentation/widgets/fuel_performance_view.dart` | `1064-1070` | `TextEditingController` en diálogo de carga manual | **3** | Medio |
| `lib/features/admin/presentation/widgets/viaticos_admin_view.dart` | `424-425` | `TextEditingController` en diálogo de aprobación/pago | **2** | Medio |
| `lib/features/driver/presentation/screens/monthly_summary_screen.dart` | `976-977` | `TextEditingController` en modal de detalle/edición | **2** | Medio |
| `lib/features/driver/presentation/widgets/end_trip_dialog.dart` | `34, 283-286, 317-318` | `TextEditingController` (peaje manual + `DetectedTollPass.amountController` descartados) | **2** | Medio |
| `lib/features/trips/presentation/screens/shift_start_screen.dart` | `18-19` | `TextEditingController` (`State` sin método `dispose()`) | **2** | Medio |
| `lib/features/admin/presentation/widgets/clientes_tarifario_view.dart` | `187` | `TextEditingController` (`kmEstimadosCtrl`) | **1** | Bajo |
| `lib/features/admin/presentation/widgets/service_requests_inbox_view.dart` | `262, 266` | `TextEditingController` (leak condicional si `!context.mounted`) | **1** | Bajo |
| `lib/features/admin/presentation/widgets/control_tower_view.dart` | `84, 90, 123` | `MapController` + `CurvedAnimation` | **2** | Alto (retiene estado del mapa Web) |
| `lib/features/chat/domain/services/audio_voice_service.dart` | `9-11, 137-140` | `AudioRecorder` + `AudioPlayer` (`dispose()` nunca invocado vía `ref.onDispose`) | **2** | Alto (fuga codec nativo Android) |
| `lib/core/widgets/app_update_dialog.dart` | `40` | `StreamSubscription` de descarga OTA | **1** | Alto (sigue descargando en background) |
| `lib/core/services/location_service.dart` | `252` | `StreamSubscription<Position>` de `Geolocator` sin guardar ni cancelar en `stopService` | **1** | Crítico (drenaje GPS/batería) |
| **SUBTOTAL RECURSOS SIN `dispose()`** | — | *(53 `TextEditingController` + 1 `MapController` + 1 `CurvedAnimation` + 1 `AudioRecorder` + 1 `AudioPlayer` + 2 `StreamSubscription` = 59 incl. condicional; 58 garantizados)* | **58 (+1 cond.)** | — |
| `shift_start_screen:290`, `retro_trip_form_screen:419`, `trip_form_screen:953`, `driver_dashboard_screen:3109` | 4 archivos | `innerCtrl.addListener(...)` dentro de `Autocomplete.fieldViewBuilder` | **4 focos** | Alto (duplica callbacks en cada rebuild) |
| `ziyu_service.dart` | `110` | `PdfDocument.dispose()` fuera de `try/finally` | **1 foco** | Medio (fuga nativa ante PDF corrupto) |
| 20 vistas/servicios (ver `PRF-018`) | 50+ líneas | `setState()`/`setDialogState()`/`ref.read()` post-`await` sin `mounted` + 8 cachés sin tope | **50+ / 8 cachés** | Alto (crash async + OOM en sesión larga) |

### 13.2 Auditoría Completa de `firestore.indexes.json` (`PRF-015` — 24 Índices Existentes + Faltantes)

| Estado | Colección | Campos / Orden | Línea en `firestore.indexes.json` / Código | Diagnóstico y Acción |
|---|---|---|---|---|
| 🔴 **FALTANTE** | `invitaciones` | `idEmpresa ASC`, `creadaEn DESC` | `auth_repository.dart:131-133` | **Crash `FAILED_PRECONDITION`** al listar invitaciones. **Crear índice.** |
| 🔴 **FALTANTE** | `viajes` | `idEmpresa ASC`, `startDate DESC` | `cabin_routing_service.dart:707` | Solo existe `startDate ASC` (`:40-51`); Firestore exige `DESC` explícito. **Crear índice.** |
| 🟠 **HUÉRFANO (0 lectores)** | `raw_positions` | `plate ASC`, `ts DESC` | `firestore.indexes.json:248-260` | Colección write-only; infla escrituras y storage. **Eliminar índice y colección.** |
| 🟠 **HUÉRFANO (0 lectores)** | `service_requests` | `status ASC`, `createdAt DESC` | `firestore.indexes.json:174-186` | Legacy sin `idEmpresa`, reemplazado por `:276-292`. **Eliminar índice.** |
| 🟠 **HUÉRFANO (0 lectores)** | `liquidaciones` | `idEmpresa ASC`, `fechaCreacion DESC` | `firestore.indexes.json:132-144` | `watchLiquidaciones` solo filtra por rango (`ASC` `:118-130`), sin `orderBy DESC`. **Eliminar índice.** |
| 🟡 **SOLO CÓDIGO MUERTO** | `trip_summaries` | `plate ASC`, `start_time DESC` | `firestore.indexes.json:202-214` | Solo referenciado en `gps_harvest_service.dart:319,376` (0 callers UI). **Eliminar si se retira harvest.** |
| 🟡 **SOLO CÓDIGO MUERTO** | `events` | `(type ASC, timestamp DESC)` y `(plate ASC, type ASC, timestamp DESC)` | `firestore.indexes.json:216-246` | Solo referenciado en `gps_harvest_service.dart:347,395` (0 callers UI). **Eliminar si se retira harvest.** |
| 🟡 **REDUNDANTE (solo `==`)** | `jornadas` · `viajes` (×2) · `usuarios` | `(idEmpresa, idChofer, status)` · `(idEmpresa, idChofer, status)` · `(idEmpresa, billingType, status)` · `(idEmpresa, rol)` | `:3-38, 146-158, 308-324` | 4 índices de pura igualdad que Firestore resuelve vía *zigzag merge*; evaluar retirar si no hay >100k docs con baja selectividad. |
| 🔵 **REQUERIDO POST-FIX** | `jornadas` | `idEmpresa ASC`, `startTime DESC` | `admin_repository.dart` (`CNT-017`) | Requerido al acotar `watchJornadas` por mes/orden descendente. |
| 🔵 **REQUERIDO POST-FIX** | `viajes` | `idEmpresa ASC`, `idChofer ASC`, `startDate DESC` | `admin_repository.dart:321` / `monthly_summary` (`PRF-011`) | Requerido al filtrar viajes por chofer + fecha en servidor (viáticos y resumen mensual). |
| 🔵 **REQUERIDO POST-FIX** | `incidencias` | `idEmpresa ASC`, `idChofer ASC`, `fecha DESC` | `trip_provider.dart:125` (`PRF-009`) | Requerido al acotar `driverRoadMasterBundleProvider` al mes actual del chofer. |
| ✅ **ACTIVOS Y CORRECTOS** | `viajes`, `gastos` (×2), `viaticos` (×2), `liquidaciones`, `incidencias`, `cotizaciones`, `mensajes`, `service_requests`, `incidencias_ruta`, `viajes (ruta)`, `jornadas (patente)`, `jornadas (fecha)` | 14 índices compuestos restantes | `:40-130, 160-172, 188-200, 262-306, 326-378` | Confirmados en uso por queries reales en `lib/`. **Conservar.** |

---

## 14. Tabla Priorizada de Remediación (P0 a P3 — Solo Plan, Sin Modificar Código)

| Prioridad | Horizonte | IDs a Resolver | Acciones Concretas | Impacto Esperado |
|---|---|---|---|---|
| **P0 — Bloqueantes Inmediatos** | **Semana 1** *(2–3 días)* | `PRF-007`, `PRF-008`, `PRF-003`, `PRF-014`, `PRF-015`, `PRF-025`, `PRF-019`, `PRF-016` | 1. Mover `checkForUpdate()` a `initState` con TTL 6 h.<br>2. Cachear `_cachedHost` en `ModoGpsService` y sacar streams inline de `DispatchCentral` y `ClientesTarifario` a `StreamProvider.autoDispose`.<br>3. Apagar escritura a colecciones muertas `viajes/{id}/puntos` y `raw_positions` (y desactivar `syncLiotGps` antes de Blaze: `PRF-030`).<br>4. Implementar Custom Claims (`idEmpresa`, `rol`) en reglas.<br>5. Desplegar los 2 índices faltantes en `firestore.indexes.json`.<br>6. Patrón offline-first (`unawaited`/timeout 3 s) en las 6 escrituras del chofer + quitar `Source.server` en Viáticos.<br>7. Corregir layout `< 1180 px` en `DispatchCentral` y `GoRouter` con `refreshListenable`. | **Lecturas/escrituras Firebase caen `-98%`**, **25 camiones caben gratis en Spark**, desaparece congelamiento offline en carretera y crash `< 1180 px`. |
| **P1 — Batería 12 h, Escalado y Spark Sostenible** | **Semana 2** *(3–4 días)* | `PRF-001`, `PRF-002`, `PRF-004`, `PRF-009`, `PRF-010`, `PRF-011`, `PRF-012`, `PRF-030` | 1. Eliminar doble FGS y `enableWakeLock: true`; pausar GPS tras 5 min detenido; quitar `prefs.reload()` cada 10 m; arreglar fallback `bestForNavigation` y `WidgetsBindingObserver` + `wakelock_plus` + `stopWithTask="false"` + guía OEM.<br>2. Migrar audio PTT Base64 a Firebase Storage (tope 30 s) + `.autoDispose` + reemplazar `readBy` por `lastReadAt` + limpiar `.m4a`.<br>3. Eliminar `allTripsProvider`/`allExpensesProvider` de Tab 0 y APK Chofer; sacar `_lock_$idEmpresa` de `cierres_mensuales`; corregir guards `.isLoading` en `admin_provider`; añadir `.autoDispose` a providers por pestaña.<br>4. Limpiar `functions/index.js` (`syncLiotGps`, `onTripFinished`, `dailyDocumentCheck`). | **Autonomía del celular pasa de <10 h a >16 h**, consumo 4G baja `-75%`, costo Firebase estable aun con años de historial y 25+ camiones. |
| **P2 — Fluidez UI, Memoria, Arranque y Peso APK** | **Semanas 3–4** *(4–5 días)* | `PRF-005`, `PRF-013`, `PRF-017`, `PRF-018`, `PRF-020`, `PRF-021`, `PRF-022`, `PRF-023`, `PRF-026`, `PRF-028`, `PRF-029` | 1. Liberar los 58 recursos (`dispose()`), añadir `mounted` en 50+ `await`, acotar los 8 cachés (LRU / ring buffer).<br>2. Desactivar `BackdropFilter` cuando `backgroundOpacity >= 0.85`; optimizar `CabinNavigator` (quitar `setState` 60 FPS) y `ControlTower` (`RepaintBoundary` + memoizar capas).<br>3. Optimizar `ziyu_service` ($O(N+M)$), `fuzzy_search` (pre-normalizar), mover decodificación/PDF a `Isolate.run()`.<br>4. Activar `persistenceEnabled: true` en Web (`main.dart`), mover `PushNotificationService.initialize()` post-`runApp`, `isShrinkResources = true` + `--split-per-abi` + borrar deps muertas.<br>5. Migrar `csv_importer` a `WriteBatch` 450 ops + guard `_isSaving` + `http.Client` compartido con timeout. | **APK baja `-55%` (`~25 MB`)**, arranque offline <1,5 s, 60 FPS estables en celulares gama media y pestaña Web estable toda la semana. |
| **P3 — Pulido y Resiliencia Avanzada** | **Mes 2** *(2–3 días)* | `PRF-006`, `PRF-024`, `PRF-027`, `PRF-031` | 1. Dedup `fcmToken` en `SharedPreferences` + bounding-box en `RouteLiveMonitor`.<br>2. Corregir `horizontalInterval` dinámico en `AnalyticsView`, añadir `.select()` y virtualizar listas largas.<br>3. Wrapper HTTP con *exponential backoff* + rate-limit Nominatim 1 req/s.<br>4. Mover `emisorLogoBase64` a Firebase Storage y cachear `AppTheme`. | Experiencia pulida nivel SaaS comercial sin degradación a largo plazo. |
