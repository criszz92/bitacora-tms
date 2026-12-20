# AGENTS.md — Protocolo Operativo de HEIRLOG TMS

> **Lectura obligatoria antes de cada intervención.**
> Para visión estratégica, arquitectura `V1.0` y detalle de motores `V1.1`–`V1.6`, consultar únicamente la sección relevante en `docs/HEIRLOG_MASTER_BLUEPRINT.md` (no cargar el documento completo si no es necesario).

---

## 1. Reglas Inquebrantables de Ingeniería

1. **Aislamiento Multi-Tenant Estricto:** Toda lectura, escritura, índice y consulta debe respetar `idEmpresa`. Nunca suavizar `firestore.rules` para "destrabar" un error; identificar siempre la causa raíz exacta y mantener listas blancas (*whitelists*) explícitas.
2. **Firestore Rules Eficiencia (Tope 1.000 expresiones):** Usar siempre variables `let` (Rules v2) para evaluar `userData()` y `diff().affectedKeys()` una sola vez. Separar `allow get` (contemplando `resource == null` cuando el cliente verifica existencia) de `allow list`.
3. **Cambios Estrictamente Aditivos:** Hay datos reales en producción. Nunca renombrar ni eliminar campos existentes en Firestore. Todo campo nuevo debe ser opcional con valor por defecto seguro (ej. `tipoEnergia` -> `'DIESEL'`).
4. **Cero Secretos en Git:** Nunca incluir ni imprimir claves, tokens FCM, `.jks`, `key.properties`, `serviceAccountKey.json` ni archivos `.txt` de contraseñas.
5. **Presupuesto Spark y Batería:** Evitar listeners innecesarios, lecturas redundantes o consultas sin límite. En móvil, el GPS y los procesos en segundo plano deben quedar estrictamente acotados a jornada activa.
6. **Despliegue Seguro:** No ejecutar `firebase deploy --only storage` (Storage no está activado en Spark). Para reglas usar `firebase deploy --only firestore:rules`. Verificar siempre `flutter analyze --no-pub` y la suite de emulador/tests de reglas cuando se toquen permisos.
7. **Alcance Estricto (Sin Refactorizaciones No Solicitadas):** Modificar **únicamente** los archivos necesarios para la tarea asignada. No alterar código fuera de alcance sin autorización explícita del usuario.

---

## 2. Radar de Hallazgos y Recomendaciones Proactivas (OBLIGATORIO)

Al finalizar **cada intervención**, además del resumen técnico de lo ejecutado (causa raíz, archivos modificados, tests y estado de Git/deploy), el agente **DEBE** incluir una sección final titulada:

### `Radar de Hallazgos y Recomendaciones`

Evaluando con ojo crítico lo observado durante la tarea en 4 dimensiones concretas (si en alguna dimensión no hubo hallazgos relevantes, indicar *"Sin hallazgos"*):

1. **Seguridad y Reglas:** Riesgos detectados en permisos, validación de inputs, exposición de datos sensibles, cumplimiento Ley 21.719 o posibles choques con el límite de expresiones de Firestore.
2. **Eficiencia Spark y Batería:** Lecturas/escrituras redundantes, listeners mal cerrados, falta de índices o procesos que puedan drenar batería en cabina.
3. **Deuda Técnica al Paso:** Bugs latentes, código duplicado o inconsistencias encontradas en los archivos visitados que convenga corregir en un ciclo posterior.
4. **Alineación con el Norte `V1.0`:** Oportunidades concretas para acercar el módulo tocado a los 5 pilares de `docs/HEIRLOG_MASTER_BLUEPRINT.md` (modelo energético agnóstico, línea de tiempo inmutable, desacoplamiento API-First, memoria física de corredores o gobernanza).

> **Regla de Oro del Radar:** Reportar y proponer **siempre**, pero **nunca aplicar cambios fuera del alcance solicitado** hasta recibir confirmación explícita.
## LÍNEA BASE ANTI-REGRESIÓN (OBLIGATORIA EN TODA INTERVENCIÓN)
Toda corrección, rediseño o nueva función hereda obligatoriamente las optimizaciones ya auditadas. Prohibido introducir regresiones en estos 4 frentes:

1. **Presupuesto Spark y Firestore (Ahorro de lecturas/escrituras):**
   - Prohibido crear streams `.snapshots()` globales, sin filtro `idEmpresa` o sin acotar por estado/fecha/`.limit()`.
   - Prohibido ejecutar lecturas `.get()` dentro de métodos `build()`, bucles o refrescos frecuentes de UI; usar caché en memoria/estado para catálogos y configuración.
   - No introducir consultas compuestas que requieran índices inexistentes sin declarar y desplegar el índice correspondiente en `firestore.indexes.json`.
   - Cualquier polling externo (ej. ModoGPS) debe tener intervalo controlado, timeout explícito y detenerse cuando la pantalla no está visible o no hay jornada activa.

2. **Batería y Ciclo de Vida Móvil (APK):**
   - El GPS de alta precisión y la telemetría periódica operan **exclusivamente** con jornada activa (`EN JORNADA`). Fuera de jornada: consumo en reposo cercano a cero.
   - Todo `Timer`, `StreamSubscription` y `AnimationController` debe cancelarse estrictamente en `dispose()`.
   - Mantener compatibilidad con compilación `release` ofuscada (R8) y reglas de `android/app/proguard-rules.pro`.

3. **Seguridad y `firestore.rules` (Cero relajación):**
   - Toda colección operativa debe validar `idEmpresa` y respetar el límite de **1.000 expresiones** usando variables `let` (Rules v2), evaluando `userData()` y `diff().affectedKeys()` una sola vez por regla.
   - Mantener separación `allow get` (con `resource == null` solo donde se valida existencia previa) vs `allow list` aislado por empresa.
   - El rol `CHOFER` jamás puede modificar `value`, `tarifaFlete` (salvo sincronización `0 == 0` en cierre manual), `client`, `mandante`, `osNumber`, `comisiones`, `idChofer`, `idEmpresa`, ni ejecutar `delete` en viajes.
   - Cualquier cambio en `firestore.rules` obliga a pasar `run_chofer_rules_suite.js` (29/29) y `b02b_rules_hardening_test.dart` (11/11) antes de desplegar.

4. **Integridad de Producción y Despliegue:**
   - Cambios en modelos de Firestore siempre **aditivos** (con valores por defecto seguros al leer documentos antiguos).
   - Cero secretos, `.jks` o `key.properties` en Git.
   - No ejecutar `firebase deploy --only storage` mientras Firebase Storage no esté habilitado.
   - Cierre obligatorio con `flutter analyze --no-pub` en **0 issues** y verificación explícita en el reporte de que no se aumentó el consumo de lecturas Spark ni el uso de batería en segundo plano.

5. **Disciplina Spark sobre Blaze (\$0 CLP/mes), Formato 24h, Branding, FCM e iOS:**
   - **Disciplina Spark sobre Blaze:** Aunque el proyecto opera en plan Blaze, toda la arquitectura mantiene disciplina Spark (cero listeners globales, consultas acotadas bajo demanda). Toda Cloud Function v2 debe usar región Tier 1 (`us-central1`), `maxInstances: 2`, `memory: "256MiB"`, `timeoutSeconds: 30`, triggers solo lectura (prohibido re-escribir en la misma colección para evitar bucles infinitos) y política de borrado automático en `Artifact Registry` (`<= 2` días) para no exceder 500 MB gratis.
   - **Formato 24 horas obligatorio:** Cero AM/PM en toda la plataforma (Web, APK, iOS, PDFs y pickers). `MediaQuery` global con `alwaysUse24HourFormat: true` y `DateFormat` con `HH:mm`.
   - **Identidad visual oficial:** Logo Opción 1 (Monograma `H` con doble carril blanco `#FFFFFF` y flecha de ruta ámbar `#F97316` sobre fondo carbón `#181A1F`). Activos maestros en `assets/branding/`.
   - **Arquitectura Push FCM:** Cloud Functions v2 (en reemplazo de Cloudflare Worker), disparadas únicamente por eventos reales (sin jobs programados / Cloud Scheduler).
   - **Checklist base iOS (pruebas nativas en Mac/iPhone/iPad):** Bundle ID `cl.heirlog.tms`, `GoogleService-Info.plist`, permisos en `ios/Runner/Info.plist`, guarda `Platform.isAndroid` en descargador OTA y futura llave APNs `.p8`.