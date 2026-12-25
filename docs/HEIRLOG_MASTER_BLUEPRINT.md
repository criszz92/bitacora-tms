# HEIRLOG TMS — MASTER BLUEPRINT (v2.1)
**Arquitectura, Estándares Anti-Regresión y Hoja de Ruta Estratégica (V1.0 → V1.6)**  
**Última actualización:** 23 de diciembre de 2026  
**Línea base verificada en repositorio (`HEAD`):** `main` commit `6aaa1d9` (incluye Fase 0 `3720a14`, Fase 1 CxC/SII/BCI `4c0dba1`–`a844c08`, CSP `pdf.js` local `1ec4417`, formato 24h `2d955d5`, Branding Opción 1 `5feea13` y Push FCM Cloud Functions v2 Node 22 `558619c`/`36e8caa`/`8e6a43b`) · **OTA Cabina publicada:** `cl.heirlog.tms` `v1.1.27+38` (commit `17475eb`, pendiente nueva release OTA tras validación FCM con app cerrada y activos definitivos)

---

## 1. Visión y Posicionamiento del Producto

**HEIRLOG TMS** es un sistema de gestión de transporte (TMS) multi-tenant diseñado para flotas de carga pesada y transporte de contenedores en Chile (operaciones de 3 a 50+ camiones).

* **Principio rector:** Antes de escalar ventas o añadir funciones llamativas, HEIRLOG debe ser un **núcleo financiero-operativo (Pre-Contabilidad y Tesorería de Transporte) 100% confiable** cuyos números cuadren peso a peso con el banco, el SII y los mandantes corporativos (ej. Medlog / Ziyu).
* **Frontera explícita:** HEIRLOG no pretende reemplazar un ERP contable legal (Balance de 8 columnas o declaración F29); produce datos auditables, inmutables y listos para que el contador externo cierre el mes sin fricción.
* **Estrategia de infraestructura:** Arquitectura **Spark-First** en Firebase/Firestore (bajo costo operativo y consumo controlado) complementada con **Cloudflare R2** para almacenamiento de archivos y **GitHub Releases** para distribución OTA firmada de la APK de cabina.

---

## 2. Línea Base Consolidada en Producción (V1.0)

Estado verificado y operativo sobre el cual se construyen todas las fases siguientes:

* **Seguridad y Multi-Tenant (`firestore.rules`):**
  * Aislamiento estricto por `idEmpresa` en todas las colecciones operativas y administrativas.
  * Reglas optimizadas con variables `let` respetando el límite de 1.000 expresiones de Firestore (29/29 escenarios de emulador aprobados).
  * Colección `secrets/*` inaccesible para rol `CHOFER`; `app_version/android_driver` legible por usuarios autenticados y escribible exclusivamente por `SUPER_ADMIN`.
* **Presupuesto Spark y Batería Móvil:**
  * Consumo base optimizado (~271 lecturas/hora).
  * Telemetría **ModoGPS** consolidada en un único stream de polling de `30 s` activo únicamente durante viajes `En Ruta`, aislado por `idEmpresa` y con caché negativo de 2 horas para evitar rechazos repetidos.
  * Verificador OTA (`AppUpdateService`) con TTL de 6 horas y `LocationService.startKeepAlive` activo únicamente en dispositivo móvil durante jornada abierta (`EN JORNADA`).
* **Cabina Android (`cl.heirlog.tms` — `v1.1.27+38`):**
  * Canal OTA firmado con keystore de producción y validación de huella `SHA-256` entre APK, GitHub Releases y Firestore.
  * Motor de temas integral **Claro / Oscuro / Sistema** (`HeirlogColors` con contraste WCAG AA ≥ 4.5:1) y soporte `SafeArea` / Edge-to-Edge validado en 360x640 (1.2x) y 412x915.
  * Tarjeta de Viaje Activo unificada con **`TERMINAR VIAJE`** en primera línea, avance manual de hitos como respaldo compacto, adaptación por tipo de movimiento (Comercial vs. Mantenimiento/Retiro), píldora ModoGPS en vivo y cero auto-bloqueo de unidades propias en jornada.
* **Panel Web (`bitacora-tms.web.app`):**
  * Despacho Central, Torre de Control, Ziyu/Proformas, Viáticos, Flota, Conductores, Mantenimiento, Liquidaciones, Remuneraciones, Analítica y liberación limpia de unidades al eliminar o anular viajes activos.

### 2.1 Estado Real Verificado en Repositorio (Auditoría `v2.1` — commit `6aaa1d9`)

| Fase / Bloque | Estado Real | Evidencia Verificada en Código | Brecha / Pendiente Exacto |
| :--- | :---: | :--- | :--- |
| **Fase 0 (`V1.0.x`)** — Higiene Técnica, Modularización Cabina y OTA | **CERRADO** | Commit `3720a14`: `modogps_host` por tenant en `configuraciones_empresa` (`firestore.rules`), suite `flutter test` en verde (`b03b`–`b10b`), widgets extraídos de Cabina (`active_trip_card.dart`, `modogps_status_pill.dart`, `trip_more_actions_sheet.dart`), bloqueo `ocupadoPorUid` en ramplas, `.gitattributes` y `scripts/publicar_ota.js`. | Ninguno en código. |
| **Fase 1 (`V1.1`)** — Cobranza (CxC), Cuenta Corriente, SII, BCI, Factoring y Cierre | **CERRADO EN CÓDIGO** *(1 verificación operativa)* | Commits `4c0dba1`, `394dca6`, `ea0169f`, `a844c08`: `cuenta_corriente_model.dart`, `cuenta_corriente_repository.dart` (`.get()` acotados), `cuenta_corriente_service.dart`, `cuenta_corriente_mandante_view.dart`, `sii_dte_csv_parser.dart`, `bank_payroll_parser.dart` (BCI + compensación NC), `reliquidacion_viajes_service.dart` (`historialLiquidaciones`), `cierre_mensual_service.dart` y reglas `movimientos_cuenta_corriente` / `cierres_contables` (`delete: if false`, bloqueo `PERIODO_CERRADO`). | Revisar operativamente el folio `#667` en el período anterior del SII (ver Sección `8.1`). |
| **Consolidaciones Pre-Fase 2** — Formato 24h, CSP `pdf.js`, Branding Opción 1 y Push FCM CFv2 | **PARCIAL (90%)** | Commits `1ec4417` (`web/pdfjs/`), `2d955d5` (`alwaysUse24HourFormat: true` en `lib/main.dart`), `5feea13` (`assets/branding/heirlog_*`, `AppBranding`), `558619c`/`36e8caa`/`8e6a43b` (`functions/src/index.ts` Node 22 en `us-central1` + canal Android `heirlog_operacion` + guarda iOS en OTA). | Validar Push FCM con app cerrada en APK local, reemplazar activos finales / splash `"HT"` en `web/index.html` por Logo Opción 1 antes de liberar OTA y verificar métricas en consola Firebase/GCP (`8.1`). |
| **Fase 2 — Bloque 2A (`V1.2`)** — `RegistrarPagoModal` + Filtros y Totales Transversales | **PENDIENTE** | Solo existe base `V1.0` (`ViaticoModel` con `estado: 'pendiente' \| 'pagado'`, `montoTotal`, `fechaPago`, `diasPagados`, `tripIds`; pagos simples por módulo). | Crear `RegistrarPagoModal` reutilizable, campos aditivos (`estadoPago`, `metodoPago`, `bancoOrigen`, `numeroOperacion`, `pagadoPor`, `pagadoAt`, `observacionPago` + reserva R2 `comprobanteKey`), anti-duplicados por tenant, barra uniforme de filtros/totales y ampliar `keys().size() <= 20` de `viaticos` en `firestore.rules`. |
| **Fase 2 — Bloque 2B (`V1.2`)** — Viáticos Automáticos (Doble Candado) + Doble Conformidad Efectivo `VE-AAAA-NNNN` | **PENDIENTE** | Solo existe rendición manual por calendario en `viaticos_request_screen.dart` y `contadores` para `cotizaciones_` / `liquidaciones_`. | Añadir `modalidadViatico`, `modalidadViaticoPendiente`, `modalidadVigenteDesde` en `UserModel` (solo editable por `ADMIN`/`SUPER_ADMIN` con auditoría), consolidación determinista `auto_{idEmpresa}_{idChofer}_{ini}_{fin}`, Doble Candado UI + `firestore.rules`, correlativo `VE-AAAA-NNNN` y estados `ENTREGADO_POR_CONFIRMAR` / `CONFIRMADO_APK` / `CONFIRMADO_FISICO`. |
| **Fase 2 — Bloque 2C (`V1.2`)** — `RCV_COMPRAS` (CxP) y Flujo de Caja Real (CxC vs. CxP) | **PENDIENTE** | `KpiData.flujoCajaReal` (`admin_provider.dart`) calcula solo margen operativo mensual sobre `viajes` y `gastos` internos. | Implementar importador CSV `RCV_COMPRAS` del SII, libro espejo de Cuentas por Pagar (proveedores, combustible, talleres, leasing, nómina, viáticos) y vista de Flujo de Caja Real (CxC vs. CxP) + IVA Neto Estimado. |
| **Adenda `v2.1` (`8.2`–`8.5`)** — Habilitación Pre-Beta, Contención Firebase, Paridad Web y Cabina Híbrida | **PARCIAL / EN HOJA DE RUTA** | Base existente: caché Firestore 100 MB single-tab (`lib/main.dart`), `RouteLiveMonitorEngine` dual en vivo (`route_live_monitor.dart`), `RouteTariffBaselineService` en APK y `Editar Viaje`, PWA base en `web/manifest.json`. | Persistencia IndexedDB multi-pestaña + reducción de ~32 listeners + Idle Timeout (`8.3`), bloqueo duro `maxCamiones` + PWA iOS 180×180 + test Empresa B (`8.2`), fix bug decimal `kmEstimados` + peajes en `Editar Viaje` + sugerencia tarifa en Despacho Web + layout 3 quiebres (`8.4`), y GPS Híbrido con respaldo obligatorio en teléfono + Ficha de Faena (`8.5`). |

---

## 3. Estándares Obligatorios y Reglas Anti-Regresión

Todo desarrollo, refactorización o agente de IA (ver protocolo operativo en `AGENTS.md`) debe cumplir sin excepciones:

1. **Aislamiento multi-tenant:** Toda nueva colección o consulta filtra obligatoriamente por `idEmpresa`. Prohibido hardcodear empresas, clientes, patentes o colores fuera de `HeirlogColors`.
2. **Inmutabilidad operativa y contable (`delete` prohibido):** Ningún vehículo con historial, factura, nota de crédito, abono bancario, pago de viático o viaje ya liquidado puede eliminarse físicamente. Toda corrección se resuelve mediante estados de ciclo de vida, reversas o asientos compensatorios con huella en `auditoria`.
3. **Disciplina Spark y Batería:** Cero listeners globales innecesarios, cero consultas sin límite o rango, cero llamadas de red dentro de `build()`, y reutilización de streams existentes.
4. **Reglas bajo presupuesto:** Toda modificación a `firestore.rules` debe usar variables `let`, mantenerse bajo el tope de expresiones y aprobar la suite del emulador antes de desplegarse.
5. **Entorno Windows / Flutter:** Ejecutar comandos Flutter (`analyze`, `test`, `build`) estrictamente de forma secuencial (nunca en paralelo) para evitar bloqueos de *startup lock*.
6. **Diseño energético agnóstico (aditivo):** Toda evolución de gastos o telemetría de unidades contempla soporte aditivo para matriz energética `DIESEL` | `EV` | `GNL`.
7. **Radar de Hallazgos obligatorio:** Cada intervención técnica reporta hallazgos en 4 ejes (*Seguridad/Reglas*, *Spark/Batería*, *Deuda Técnica al Paso* y *Alineación con el Norte*) sin tocar código fuera del alcance aprobado.
8. **Principio de Operación Híbrida (Manual + Agentes IA — API-First):** Toda lógica de negocio, validaciones, cupos y mutaciones viven en servicios y repositorios puros, deterministas e idempotentes desacoplados de la UI Flutter, dejando la plataforma preparada para ser operada indistintamente por humanos o por agentes/sub-agentes autónomos (vía API, Cloud Functions o MCP).

---

## 4. Hoja de Ruta Reordenada (Fase 0 → Fase 6)

| Fase | Versión | Módulo Principal | Objetivo Estratégico |
| :--- | :---: | :--- | :--- |
| **Fase 0** | V1.0.x | **Higiene Técnica y Deuda del Radar** | Dejar tests 100% en verde, modularizar cabina y automatizar OTA antes de construir finanzas. |
| **Fase 1** | **V1.1** | **Núcleo Financiero-Tributario: Cobranza (CxC)** | Cuenta corriente por mandante, compensación de NC, parsers SII/BCI, re-liquidación, Factoring y cierre mensual. |
| **Fase 2** | **V1.2** | **Egresos Transversales, Viáticos Automáticos y CxP** | `RegistrarPagoModal`, Viáticos Automáticos con doble candado, Doble Conformidad en efectivo y Flujo de Caja Real (CxC vs. CxP). *(Hito Beta Comercial)* |
| **Fase 3** | **V1.3** | **Tercerizados y Subcontratación** | Flotas externas conectadas nativamente a CxP y `RegistrarPagoModal` sin duplicar lógica de pagos. |
| **Fase 4** | **V1.4** | **Rescate Navegador Cabina + Reloj Contenedor** | Map-Matching, memoria física de corredores, hitos automáticos por geocerca y control de Demurrage/Detention. |
| **Fase 5** | **V1.5** | **Cloudflare R2 + Control Documental + Ciclo de Vida de Flota** | Enchufe único de R2 comprimido (comprobantes/vales/documentos), OCR de vencimientos y Protocolo de Baja Segura de Unidades. |
| **Fase 6** | **V1.6+** | **Soporte, Escalabilidad Blaze y Expansión Comercial** | Mesa de soporte, Cloud Functions selectivas bajo demanda, nuevos adaptadores bancarios y BI ejecutivo. |

---

## 5. Especificación Detallada por Fase

### Fase 0 (V1.0.x) — Higiene Técnica y Deuda del Radar *(1 sesión corta)*

**Propósito:** Sanear los hallazgos técnicos acumulados para construir el núcleo financiero sobre una base limpia y con menor consumo de contexto en desarrollo.

1. **ModoGPS 100% por tenant:** Guardar también `modogps_host` (cuando difiera del estándar) en `configuraciones_empresa/{idEmpresa}` para eliminar incluso el intento residual cada 2 horas contra `secrets/modogps`, validando en onboarding que ninguna empresa activa dependa de `secrets/*`.
2. **Suite `flutter test` 100% en verde:**
   * Sincronizar las 5 suites heredadas (`b03b`, `b05a`, `b07a`, `b08a`, `b08b`) con el límite vigente de campos en `firestore.rules` (desfasado del literal antiguo `<= 85`).
   * Actualizar los 2 checks estáticos de higiene (`b09a`, `b10b`) para auditar archivos rastreados vía `git ls-files` (o soportar `HEIRLOG_KEY_PROPERTIES_PATH`), eliminando falsos positivos locales por `android/key.properties` gitignored.
3. **Modularización de `driver_dashboard_screen.dart` (~5.400 líneas):** Extraer `_buildActiveTripCard`, `_buildModoGpsStatusPill` y `_showMoreTripActionsSheet` a widgets dedicados en `lib/features/driver/presentation/widgets/`.
4. **Bloqueo cross-chofer en cambio de rampla:** En `TripRepository.addTrip` / `endTrip`, registrar y liberar `ocupadoPorUid` en el semirremolque cuando el viaje manual utilice una rampla distinta a la del inicio de jornada.
5. **Hardening de DevOps y micro-pulido Cabina:**
   * Automatizar pre-check/refresco OAuth (`firebase projects:list`) y agregar banderas `--firestore-only` / `--skip-build` en `scripts/publicar_ota.js`.
   * Agregar `.gitattributes` para eliminar ruido CRLF en `macos/Flutter/GeneratedPluginRegistrant.swift`.
   * Acortar etiqueta central del stepper en Cabina de `Faena / Carga` a `Faena` (o `Planta`) para evitar truncamiento en 360dp.

---

### Fase 1 (V1.1) — Núcleo Financiero-Tributario: Cobranza (CxC), Cuenta Corriente y Parsers SII/Bancos

**Propósito:** Convertir el módulo Ziyu/Proformas y Cobranza en un **Libro Auxiliar de Cuentas por Cobrar (Sub-Ledger Comercial)** capaz de absorber Notas de Crédito sobre facturas ya pagadas, compensaciones bancarias automáticas, folios reclamados en SII, cesión a Factoring y re-liquidaciones de viajes sin descuadres.

#### 1.1 Cuenta Corriente por Mandante (Neto vs. Bruto)
Cada mandante opera con un libro auxiliar auditable (`movimientos_cuenta_corriente/{id}`, aislado por `idEmpresa` y `clienteId`) que separa explícitamente los montos **Netos** (liquidaciones Ziyu/OT) de los **Brutos con IVA 19%** (DTE SII y abonos bancarios).

* **Tipos de movimiento:**
  * `FACTURA_EMITIDA (+)` — folio DTE, fecha emisión, neto, IVA, total, referencia `LIQ`/`OT`, fecha vencimiento pactada.
  * `NOTA_DEBITO (+)` — recargos, estadías o ajustes tributarios a favor de la empresa.
  * `NOTA_CREDITO (-)` — anulación total o parcial con referencia obligatoria al folio afectado.
  * `ABONO_BANCARIO (-)` — dinero ingresado en banco (folio nómina / N° operación / fecha abono).
  * `COMPENSACION_NC` — asiento de cruce que aplica un saldo a favor del mandante contra una factura posterior.
  * `DESCUENTO_COMERCIAL (-)` — rebajas o multas aplicadas por mandante en nómina (motivo obligatorio).
  * `CESION_FACTORING` — registra cesión bajo Ley 19.983 (anticipo recibido, comisión financiera, excedente pendiente y separación del pago final del mandante al cesionario para evitar falsos morosos).

#### 1.2 Detección Automática de "Saldo a Favor del Mandante" (NC sobre Factura Pagada)
* Si se emite una **Nota de Crédito** contra una factura en estado `PAGADA`, el sistema genera automáticamente un **Crédito Abierto a Favor del Mandante** por el total bruto de la NC.
* **Alerta preventiva en Dashboard:** Advierte explícitamente al administrador antes de la siguiente nómina (*"Mandante [X] tiene un saldo a favor de $X.XXX.XXX por NC sobre Factura #NNN; se espera descuento automático en el próximo pago"*), evitando reclamos innecesarios a tesorería.

#### 1.3 Conciliación Bancaria Multi-Factura con Imputación Mixta
* **Parser de Nóminas Bancarias (v1: Banco BCI `pagos@bci.cl`; arquitectura de adaptadores extensible a Santander, Banco de Chile y BancoEstado):** Ingiere el bloque tabular (`Folio | Banco Destino | Número de Documento | Forma de Pago | Monto`) y concilia múltiples facturas en una sola pasada.
* **Resolución automática de pagos parciales:** Cuando una factura recibe un abono inferior a su total bruto, el motor calcula la diferencia y verifica si calza contra un crédito abierto por NC del mismo mandante:
  * **Si calza exacto:** propone cerrar la factura como `PAGADA_CON_COMPENSACION_NC`, vincula la NC y extingue el crédito abierto.
  * **Si no calza:** marca la factura como `PAGO_PARCIAL_EN_DISPUTA` y genera en 1 clic un **Borrador de Reclamo Formal** con la tabla de diferencias y respaldo documental.

#### 1.4 Trazabilidad y Re-liquidación de Viajes (`Viaje ↔ Liquidación ↔ DTE`)
* Si una liquidación se reversa mediante Nota de Crédito, el sistema permite desvincular el viaje/contenedor afectado y re-asignarlo a una nueva liquidación/DTE sin perder historial.
* Cada viaje conserva `historialLiquidaciones[]` (`liquidacionId`, `folioDte`, `estado`: `ACTIVA` | `REVERSADA_NC`, `fecha`), calculando automáticamente el saldo pendiente por refacturar y bloqueando cualquier doble facturación accidental.

#### 1.5 Importador y Validador del CSV del SII (`DTE_EMITIDOS`)
* **Parser oficial SII (`DTE_EMITIDOS_*.csv`, separado por `;`, 15 columnas):** Cruza `Folio`, `RUT Receptor`, `Monto Neto`, `Monto IVA`, `Monto Total` y `Evento` (`Acuse Recibo` vs. `Reclamado`).
* **Alertas tributarias preventivas:**
  * Marca en rojo todo folio `Reclamado` (o duplicado por monto/fecha) indicando el **IVA en Riesgo** hasta vincular su Nota de Crédito anuladora antes del cierre del F29.
  * **Semáforo de 8 días corridos (Ley 19.983):** Monitorea facturas emitidas sin acuse de recibo hasta cumplir la aceptación tácita legal.

#### 1.6 Antigüedad de Saldos (Aging), Rentabilidad Real y Cierre Mensual Inmutable
* **Antigüedad de cartera:** Semáforo por plazo de pago pactado del mandante (`Por vencer`, `Vencida 1–15d`, `16–30d`, `+30d`).
* **Rentabilidad real por patente y cliente:** Cruce neto de ingresos facturados (descontando NC y descuentos comerciales) contra costos operativos directos (diésel, peajes, viáticos, comisiones y mantenimiento).
* **Cierre Mensual (`PERIODO_CERRADO`):** Congela períodos validados (bloqueo de edición retroactiva en UI y `firestore.rules`) y exporta un **Paquete Mensual para Contador** consolidado.

---

### Fase 2 (V1.2) — Egresos Transversales, Viáticos Automáticos, Doble Conformidad y CxP

**Propósito:** Blindar el control de salidas de dinero (trabajadores y proveedores), preparar las bandejas de pago para escalar a decenas de choferes, sumar Cuentas por Pagar (`RCV_COMPRAS`) para proyectar **Flujo de Caja Real**, y habilitar el **Hito de Preparación Comercial (Piloto Beta)**.

*Nota de despliegue por etapas:* Esta fase implementa la **Etapa 1 (100% Firestore/Spark)** dejando reservados los campos de adjunto que se activarán automáticamente al enchufar Cloudflare R2 en **Fase 5 (V1.5)**.

#### 2.1 Componente Transversal Único (`RegistrarPagoModal`)
Todo egreso desde Web (**Viáticos, Remuneraciones, Liquidaciones, Tercerizados, Mantenimiento y Gastos**) utiliza un único modal reutilizable con bloque aditivo estándar:

* **Campos estructurados en Firestore:** `estadoPago` (`PENDIENTE` | `PAGADO` | `ANULADO`), `fechaPago`, `metodoPago` (`TRANSFERENCIA` | `EFECTIVO` | `CAJA_CHICA` | `CHEQUE`), `bancoOrigen`, `numeroOperacion` (normalizado), `pagadoPor`, `pagadoAt`, `observacionPago`.
* **Campos reservados para Etapa 2 (V1.5 / R2):** `comprobanteKey`, `comprobanteMime`, `comprobanteSizeKb`, `comprobanteSubidoAt`.
* **Control anti-duplicados:** Antes de guardar, valida dentro del tenant (`idEmpresa`) si `bancoOrigen + numeroOperacion` ya existe en otro egreso y levanta alerta explícita.
* **Autogestión del beneficiario:** El conductor (en APK) o tercerizado (en V1.3) visualiza fecha de pago, `N° de operación` y descarga su comprobante sin consultar por WhatsApp.

#### 2.2 Estándar de Filtros y Totales en Bandejas de Pago
Todas las bandejas de egresos adoptan una barra uniforme sobre consultas acotadas por empresa y período:
* Pestañas con contador: `Pendientes` | `Pagados` | `Todos`.
* Filtros combinables: selector de **Conductor / Proveedor**, **Mes / Rango de fechas** y buscador rápido por nombre o **`N° de operación`**.
* **Cinta de totales en vivo:** `Total por pagar ($)` y `Total pagado en el filtro ($)`.
* **Resumen por fila:** Junto a `Pagado ✓`, línea secundaria compacta (`Transf. · Op. #XXXXXX · DD/MM`) + acceso directo al comprobante o indicador sutil `Sin comprobante adjunto`.

#### 2.3 Modalidades Automáticas de Viáticos con Doble Candado de Seguridad
Cada conductor configura su régimen en `usuarios/{uid}` (aditivo; default `MANUAL`):

* **Modalidades:** `MANUAL` | `SEMANAL` | `QUINCENAL` | `MENSUAL`.
* **Gobierno exclusivo `ADMIN` / `SUPER_ADMIN`:** Solo un administrador desde Web habilita o modifica la modalidad (escritura bloqueada para `CHOFER` en UI y `firestore.rules`). Todo cambio registra evento inmutable en `auditoria` (`adminUid`, modalidad anterior/nueva, fecha vigencia, timestamp).
* **Vigencia desde el ciclo siguiente:** El cambio se programa en `modalidadViaticoPendiente` + `modalidadVigenteDesde` para no dejar días huérfanos ni traslapes.
* **Consolidación determinista Spark-Ready (sin Cloud Functions):** Al vencer el corte configurado por la empresa, el primer acceso posterior (Web o APK) consolida el período cerrado con ID determinista `auto_{idEmpresa}_{idChofer}_{YYYYMMDD_inicio}_{YYYYMMDD_fin}` (idempotente ante accesos simultáneos). Si el saldo devengado del ciclo es `$0`, no genera solicitud.
* **Doble Candado (bloqueo absoluto de selección manual cuando `modalidadViatico != 'MANUAL'`):**
  1. **Capa UI (APK):** Se desmonta completamente el calendario y el botón de envío manual; la vista pasa a ser un **Panel de Consulta en Tiempo Real** (modalidad activa, acumulado del período, próxima fecha de corte e historial con respaldos).
  2. **Capa Backend (`firestore.rules`):** Respetando las 1.000 expresiones mediante `let`, `viaticos.create` para `CHOFER` rechaza (`403`) cualquier rendición manual si `u.modalidadViatico != 'MANUAL'`, permitiendo únicamente la consolidación determinista `auto_` del ciclo vencido propio.

#### 2.4 Emisión Correlativa y Doble Conformidad para Pagos en Efectivo
* **Folio correlativo irrepetible:** Transacción atómica sobre `contadores` asigna `VE-AAAA-NNNN` (ej. `VE-2026-0042`) con monto, desglose de días, RUT/nombre de pagador y receptor y código de verificación (*hash*). Estado inicial: `ENTREGADO_POR_CONFIRMAR`.
* **Vía primaria — Confirmación Digital en APK:** Notificación inmediata al chofer; al presionar **Confirmar Recepción** desde su sesión autenticada pasa a `CONFIRMADO_APK`, registra huella inmutable en `auditoria` y habilita PDF con sello digital.
* **Vía de contingencia — Confirmación Física:** Para teléfono extraviado, averiado o finiquito presencial: (1) impresión del **Vale de Caja** con el mismo folio `VE-AAAA-NNNN` y espacio de firma/RUT, (2) selección obligatoria de **motivo de contingencia**, y (3) cierre en `CONFIRMADO_FISICO` con huella en `auditoria` del administrador (en V1.5 se adjunta además foto comprimida del vale firmado en R2).

#### 2.5 Espejo de Cuentas por Pagar (`RCV_COMPRAS`) y Flujo de Caja Real
* Importación del Registro de Compras del SII (`RCV_COMPRAS` CSV) para consolidar obligaciones de combustible, talleres, neumáticos y servicios junto a cuotas de leasing, viáticos y remuneraciones.
* Vista de **Flujo de Caja Real (CxC vs. CxP)** e **IVA Neto Estimado (Débito − Crédito)** para anticipar necesidades de liquidez semanal (cifras tributarias referenciales a validar con contador).

#### 2.6 Bloque 2D — Mantenimiento 2.0 y Flota Pesada *(Ola 3, tras `2A` / `2C`)*
* Evoluciona el mantenimiento hacia **Hoja de Vida (Bitácora)** sobre `mantenimientos` (preventiva/correctiva/inspección, taller externo vs. propio, repuestos, costo, odómetro y puente nativo a `RegistrarPagoModal` y CxP), **multi-contadores diferenciados** Tracto vs. Rampla en el mapa resumen `planPreventivo` del documento de vehículo (`.get()` bajo demanda en `AdminSessionStore`), **ciclo cerrado `Reporte de Chofer → Orden de Trabajo`** con alerta/bloqueo opcional en Despacho, y **control liviano de neumáticos por eje + KPIs `$/km` y % Preventivo vs. Correctivo**. Especificación completa y despliegue por Olas en la **Sección 8.6 (F)**.

---

### Fase 3 (V1.3) — Tercerizados y Subcontratación

**Propósito:** Gestionar camiones y fleteros externos bajo el mismo estándar operativo y financiero que la flota propia, conectados desde el día uno al libro CxP y a `RegistrarPagoModal`.

* Registro de empresas/fleteros tercerizados aislados por `idEmpresa`, con sus tractos, ramplas y conductores asociados.
* Asignación de viajes en Despacho Central con **tarifa de venta (mandante)** y **tarifa de compra (tercerizado)** para calcular margen neto en tiempo real.
* Pre-liquidaciones y liquidaciones de tercerizados con control de anticipos, combustible por cuenta, descuentos por estadías/daños y facturación recibida.
* Pago trazable mediante `RegistrarPagoModal` (transferencia con `N° operación` o efectivo con Doble Conformidad) y consulta de respaldos.

---

### Fase 4 (V1.4) — Rescate del Navegador de Cabina, Automatización de Hitos y Reloj Contenedor

**Propósito:** Reducir al mínimo la fricción manual del chofer en cabina y proteger a la flota contra multas portuarias.

* **Navegador de Cabina y Memoria Física de Corredores:** Map-Matching, almacenamiento de corredores frecuentes y guiado optimizado para transporte pesado.
* **Línea de Tiempo Inmutable y Hitos Automáticos:** Detección automática de arribo/salida en puertos, depósitos y plantas mediante geocercas y telemetría ModoGPS, consolidando el control manual de hitos como mero respaldo.
* **Reloj de Contenedor (Demurrage / Detention):** Cuenta regresiva por contenedor ISO (días libres de naviera, fecha límite de devolución de vacío, alertas escalonadas a Despacho y Cabina) para evitar cobros por sobrestadía.
* **Jerarquía operativa de 3 capas con herencia:** (1) *Mandante* (facturación, cuenta corriente, `plazoPagoDias`) → (2) *Recinto / Planta / Puerto* (EPP obligatorio, estándar de unidad/neumáticos, acreditaciones y tiempos históricos de espera) → (3) *Tramo / Tarifa* (modalidad `CONTENEDOR` | `CARGA_SUELTA` | `PALLETIZADO` | `GRANEL`, equipo exigido `4x2`/`6x2`/tipo de rampla, y **3 relojes independientes de espera libre**: `horasLibresRetiroPuerto`, `horasLibresPlanta`, `horasLibresEntregaPuerto`).
* **Red Nacional de Geocercas en 2 capas:** Capa pública compartida (puertos, depósitos, parques industriales vía OSM con promedios anónimos de espera) + Capa privada aislada por `idEmpresa` (clientes propios y recolección silenciosa de tiempos históricos).

---

### Fase 5 (V1.5) — Cloudflare R2, Control Documental y Ciclo de Vida de Flota

**Propósito:** Centralizar en una sola integración todo el almacenamiento de archivos en la nube con compresión inteligente, activar respaldos visuales en todo el sistema y blindar el ciclo de vida completo de cada unidad (Alta → Acreditación → Vigencia → Baja Segura).

#### 5.1 Integración Única de Cloudflare R2 y Política de Compresión
Todo archivo se optimiza obligatoriamente en cliente (Web/APK) **antes** de subir a **Cloudflare R2** (10 GB gratuitos / `$0` egress):
* **Imágenes (comprobantes bancarios, fotos de vales firmados, TAG, documentos):** Redimensión automática a máximo `1200 px` en su lado mayor + compresión **WebP / JPEG (calidad 65–70%)**, bajando de ~2–4 MB a **60–120 KB** con texto 100% legible.
* **PDFs bancarios / oficiales originales:** Preservados en formato vectorial con validación estricta de MIME (`application/pdf`) y límite máximo de **500 KB**.
* **Capacidad estimada:** A ~100 KB promedio, los 10 GB gratuitos cubren ~**100.000 respaldos** antes de generar costo.
* **Activación transversal inmediata:** Enchufar R2 al `RegistrarPagoModal` activa de una sola vez comprobantes en Viáticos, Remuneraciones, Liquidaciones, Tercerizados, Mantenimiento y Gastos (con soporte de carga diferida), habilitando además **fotos de fallas y facturas/comprobantes de taller** en Órdenes de Trabajo (OTs) y Hoja de Vida de `mantenimientos` (**0 Firebase Storage**).

#### 5.2 Control Documental, Vencimientos y Acreditaciones Portuarias
* Ficha documental por vehículo y conductor: Permiso de Circulación, Revisión Técnica, SOAP, pólizas de seguro (daños propios, RC, carga), licencias profesionales y acreditaciones vigentes en puertos y mandantes.
* Semáforo preventivo de vencimientos (30 / 15 / 7 días) con bloqueo opcional en Despacho para unidades o choferes con documentación crítica vencida, extracción asistida por OCR de fechas y folios, y **desacoplamiento definitivo de la documentación desde el modal de mantenimiento** hacia este motor unificado (ver Sección 8.6).

#### 5.3 Protocolo de Baja, Venta y Retiro Seguro de Unidades (Ciclo de Vida de Flota)
Ningún vehículo con historial se elimina físicamente; transita por 3 estados auditables (`estadoCicloVida` en `vehiculos/{id}`, default `ACTIVO`):

1. `ACTIVO` → disponible para operación normal.
2. `EN_PROCESO_DE_BAJA` → bloquea de inmediato la asignación en Despacho y Cabina, desvincula conductor/rampla acoplada y abre el panel administrativo **"Bajas en curso"** (`bajas_flota/{bajaId}` por `idEmpresa`).
3. `ARCHIVADO` → solo lectura histórica/SII con **Dossier PDF Consolidado de Baja** almacenado en R2, incluyendo la exportación íntegra de la **Hoja de Vida de Mantenimiento** de la unidad (intervenciones, OTs cerradas, repuestos, costos y trazabilidad de neumáticos).

* **Checklist Obligatorio de Cierre (12 puntos — Realidad Chilena):** Cada ítem registra `PENDIENTE` | `COMPLETADO` | `NO_APLICA`, responsable, timestamp, notas y evidencia comprimida en R2.
  * **A. Peajes y Combustible `[CRÍTICO]`:** (1) Retiro físico de **TAG / Televía** (foto en mano) + comprobante de término de contrato; (2) Bloqueo de **Tarjetas de Combustible** (TCT Copec, Shell Card, Petrobras Flota) y baja de patente en portal; (3) Baja de convenios de telepeaje interurbano.
  * **B. Telemetría, GPS y Sistemas `[CRÍTICO]`:** (4) Desinstalación física de **GPS / ModoGPS** (corte de mensualidad o traspaso a unidad nueva); (5) Retiro/desvinculación de cámaras ADAS/MDVR, sensores de combustible o corta-corriente.
  * **C. Puertos, Mandantes e Imagen `[CRÍTICO]`:** (6) Desvinculación de patente en **acreditaciones portuarias y mandantes** (evita responsabilidad solidaria); (7) Retiro verificado de **gráfica corporativa**, logos y número interno.
  * **D. Legal, Seguros y Contabilidad `[CRÍTICO]`:** (8) **Endoso de exclusión en seguros** (recuperación de prima no consumida); (9) Comprobante de **transferencia de dominio** (Registro Civil / Notaría — blindaje contra multas empadronadas); (10) **Factura de venta SII** y certificado de multas al día; (11) **Acta de entrega** con fecha, hora exacta, foto de odómetro y firma del comprador.
  * **E. Equipamiento de Cabina `[OPERATIVO]`:** (12) Inventario recuperado (radio VHF/base, cadenas, eslingas/trincas, gata, extintores, rueda de repuesto extra, inversor, Genset y copia de llaves).
* **Automatización y alertas:** Precarga automática de seguros, puertos y GPS vigentes desde la ficha V1.5; **alerta roja fija en Dashboard** si pasan `>= 72 horas` desde la `fechaEntrega` con cualquier ítem `[CRÍTICO]` pendiente (requiere cierre o justificación firmada por `ADMIN`).
* **Extensión del mismo motor:** Reutilizable en versión reducida para **Baja de Conductor** (revocación inmediata de acceso APK, devolución TCT, baja portuaria, finiquito y cumplimiento ARSOP Ley 21.719) y **Baja de Tercerizado**.

---

### Fase 6 (V1.6+) — Soporte, Escalabilidad Blaze y Expansión Comercial

* Módulo de tickets / soporte multi-tenant y onboarding guiado para nuevas empresas de transporte.
* Migración selectiva y justificada a Cloud Functions (plan Blaze) únicamente cuando la cantidad de tenants activos amerite tareas programadas del lado servidor (notificaciones push exactas al cierre de viáticos, sincronizaciones automáticas y alertas masivas).
* Nuevos adaptadores de conciliación bancaria (Santander, Banco de Chile, BancoEstado) y analítica ejecutiva comparativa.
* **Rol intermedio `JEFE_FLOTA` (Bloque `9A` — sin app ni UI separada):** Reutiliza exactamente los mismos módulos operativos del Drawer ya construidos en Ola 2 (`4E`: Despachar Servicio, Torre de Control rápida y Avisos Masivos), restringiendo el acceso a módulos sensibles de administración financiera (F29, sueldos y caja) y enchufando sobre ellos **GPS Híbrido (`7A`)** y el **Recomendador de Asignación (`9B`)**.
* **Motor Determinista de Recomendación de Asignación:** Sugiere el camión óptimo (carga suelta o contenedor) combinando hora estimada real de liberación según historial de planta, antigüedad en cola portuaria/sobreestadía, saldo de jornada/descanso, compatibilidad física y km en vacío.
* **Ingesta Asistida de Solicitudes ("Bandeja de Borradores"):** Nivel 1 (*Pegar y Despachar* desde WhatsApp/correo/PDF en Web y APK) y Nivel 2 (casilla en la nube 24/7 vía Cloudflare Email Workers / WhatsApp Business API hacia bandeja de aprobación, sin PC encendido ni automatismo ciego), acompañado de plantillas base + onboarding asistido.

---

## 6. Criterio de Aceptación por Fase (Definition of Done)

Ninguna fase se considera cerrada sin cumplir estos 6 puntos en orden:
1. `flutter analyze --no-pub` en **0 issues**.
2. Suite `flutter test` relevante (y tests de emulador si hubo cambios en `firestore.rules`) **100% en verde**.
3. Verificación explícita de cero regresiones en consumo Spark, batería móvil y aislamiento por `idEmpresa`.
4. Commit limpio y sincronizado en `origin/main`.
5. Despliegue validado en producción (`hosting`, `firestore:rules` solo si aplica, y/o `scripts/publicar_ota.js` tras prueba controlada).
6. Reporte final con **Radar de Hallazgos** en los 4 ejes documentado para retroalimentar el backlog.

---

## 7. Reglas Permanentes de Consolidación (Pre-Fase 2)

- **Disciplina Spark sobre Blaze (\$0 CLP/mes):** Aunque el proyecto opera en plan Blaze, toda la arquitectura sigue estrictamente bajo disciplina Spark (cero listeners globales, consultas acotadas bajo demanda). Toda Cloud Function v2 usa región Tier 1 (`us-central1`), `maxInstances: 2`, `memory: "256MiB"`, `timeoutSeconds: 30`, triggers solo lectura (prohibido re-escribir en la misma colección para evitar bucles infinitos) y política de borrado automático en `Artifact Registry` (`<= 2` días) para no exceder 500 MB gratis.
- **Formato 24 horas obligatorio:** Cero AM/PM en toda la plataforma (Web, APK, iOS, PDFs y pickers).
- **Identidad visual oficial:** Logo Opción 1 (Monograma `H` con doble carril blanco `#FFFFFF` y flecha de ruta ámbar `#F97316` sobre fondo carbón `#181A1F`).
- **Arquitectura Push FCM:** Cloud Functions v2 (en reemplazo de Cloudflare Worker), disparadas únicamente por eventos reales (sin jobs programados / Cloud Scheduler).
- **Checklist base iOS (pruebas nativas en Mac/iPhone/iPad):** `cl.heirlog.tms`, `GoogleService-Info.plist`, permisos en `ios/Runner/Info.plist`, guarda `Platform.isAndroid` en descargador OTA y futura llave APNs `.p8`.

---

## 8. Adenda Estratégica y Operativa v2.1 (Pre-Beta Comercial, Contención Firebase, Paridad Web y Cabina Híbrida)

Esta adenda consolida los requisitos verificados tras el cierre de Fase 1 (`6aaa1d9`) para habilitar la operación comercial multi-empresa a costo controlado, corregir brechas detectadas en auditoría de código y articular las mejoras operativas de Web y Cabina con las Fases 2 a 6 sin alterar los compromisos de `v2.0`.

### 8.1 (A) Pendientes Inmediatos de Cierre (Verificación Operativa y Consola)

Antes de incrementar versión y publicar una nueva release OTA sobre `v1.1.27+38`:
1. **Validación Push FCM con app cerrada:** Verificar en dispositivo físico Android con la APK local (`v1.1.27+38` + commits `558619c`/`36e8caa`/`8e6a43b`) la recepción sonora y apertura de notificaciones en frío (`onViajeAsignadoPush`, `onAvisoMasivoPush` y `onOtaAndroidReleasePush` sobre canal `heirlog_operacion`).
2. **Revisión tributaria puntual SII:** Auditar y conciliar el folio `#667` correspondiente al período anterior del SII en el módulo de Cuenta Corriente / Validador `DTE_EMITIDOS`.
3. **Activos definitivos del Logo Opción 1 pre-OTA:** Reemplazar y verificar todos los activos finales por el **Logo Opción 1** oficial (monograma `H` doble carril blanco `#FFFFFF`, flecha de ruta ámbar `#F97316` sobre fondo carbón `#181A1F`), incluyendo la actualización del splash HTML inicial en `web/index.html` (que aún conserva el monograma temporal `"HT"` en `#F59E0B` sobre `#090A0D`), íconos Web/PWA y launcher Android antes de subir `version` y liberar OTA.
4. **Verificaciones en Consola Firebase / Google Cloud (fuera de código):**
   * Confirmar la reducción efectiva de almacenamiento en **Firebase Hosting** desde `2,89 GB` hacia `~61,26 MB` tras aplicar la política de retención de máximo 5 versiones.
   * Confirmar ubicación regional de **Cloud Firestore** en `us-central1` (coincidente con Cloud Functions v2 Tier 1 para `$0` egress inter-región).
   * Activar alerta temprana de presupuesto en **Google Cloud Billing** para monitoreo preventivo bajo disciplina Spark sobre Blaze.

---

### 8.2 (B) Habilitación Comercial para Terceros (Pre-Beta)

Requisitos obligatorios antes de entregar credenciales productivas a flotas externas:

1. **Bloqueo duro de cupo contratado (`maxCamiones`) y Blindaje Antifraude Operativo y Comercial (Bloque 3B):**
   * **Taxonomía y cupos por tenant (`CompanyModel` + `FleetQuotaService` + `firestore.rules`):**
     * **Motorizados (`maxCamiones`):** Toda unidad con motor (tractocamión, camión rígido, camión 3/4, furgón motorizado, camioneta) descuenta `1` cupo atómico en `camionesActivosCount`.
     * **Semirremolques (`maxSemirremolques`):** No consumen `maxCamiones`, pero quedan acotados a `maxCamiones * 3` por defecto (override opcional exclusivo `SUPER_ADMIN`, contador atómico `semirremolquesActivosCount`).
     * **Conductores (`maxChoferes`):** Tope elástico por defecto `(maxCamiones * 2) + 1` (override opcional exclusivo `SUPER_ADMIN`), validado al emitir invitaciones, crear choferes pasivos o reactivar cuentas.
   * **7 candados duros antifraude (`AntiFraudGuardService` API-First + Repositorios + `firestore.rules`):** (1) inutilidad operativa de semirremolques como unidad motriz, jornada, gastos propios o telemetría GPS propia (salvo combustible auxiliar en equipo frío/Genset declarado); (2) exclusividad física 1 a 1 por unidad motorizada (máx. `1` jornada activa y `1` viaje `En Ruta` simultáneo, permitiendo turnos consecutivos); (3) anti back-office fantasma en Despacho Web, Ziyu/Proformas, Liquidaciones/CxC e importadores (rechazo explícito de patentes no registradas/inactivas); (4) bloqueo de borrado con historial operativo (`tieneHistorialOperativo: true`) y sello mensual de cupo (`cupoBloqueadoHasta` al 1° del mes siguiente) que impide rotación "cambio de camiseta" por `ADMIN` (override solo `SUPER_ADMIN`); (5) inmutabilidad de `patente` y `tipoUnidad` tras historial o 24 h; (6) normalización automática, unicidad por `idEmpresa` y validación de formato chileno de 6 caracteres (excepción controlada solo con `patenteExtranjera: true`); y (7) no-solapamiento horario en Despacho Web por unidad motorizada.
   * **Filtro ModoGPS y Radar Antifraude Silencioso (`SUPER_ADMIN`):** Torre de Control filtra estrictamente patentes motorizadas activas en `vehiculos`, y emite señales silenciosas estructuradas hacia la colección dedicada `antifraud_signals/{docId}` (`0` listeners extra, invisible a `ADMIN` incluso en `list`, lectura/gestión exclusiva de `SUPER_ADMIN`) ante sobre-cupo GPS en movimiento, `> 1.300 km/24 h`, rechazos repetidos de patentes no registradas o `>= 2` bajas/fuera de servicio en el trimestre.
   * **Puerta Cerrada Comercial (Opción 1), Control de Suscripción y Cierre Red-Team (Bloque 3C):**
     * **Alta exclusiva por `SUPER_ADMIN`:** `empresas.create` queda restringido exclusivamente a `isSuperAdmin()` en `firestore.rules` (exigiendo `maxCamiones >= 1` y contadores iniciales en `0`: `camionesActivosCount`, `semirremolquesActivosCount`, `choferesActivosCount`, `adminsActivosCount`). El registro público libre de empresas queda deshabilitado en UI; el acceso inicial se realiza mediante **Iniciar Sesión** o **Canjear Invitación** de 1 uso (`rol: 'ADMIN'` emitido por `SUPER_ADMIN`, o `rol: 'CHOFER'` emitido por el tenant).
     * **Gobernanza SaaS API-First (`SuperAdminTenantService`):** Servicio puro desacoplado de la UI que encapsula aprovisionamiento atómico de tenant + configuración base + invitación `ADMIN`, emisión de invitaciones `ADMIN` acotadas a `maxAdmins` (default `2`), ajuste de cupos, gestión de suscripción y liberación manual de cupos mensuales bloqueados por venta/siniestro (listo para conectar al panel `/super-admin`).
     * **Control de Suscripción y Modo Solo Lectura:** Campos aditivos `estadoSuscripcion` (`'activa'` | `'pendiente'` | `'suspendida'`, retrocompatible asumiendo `'activa'` si es `null`) y `suscripcionVenceEn` (`Timestamp?`), editables exclusivamente por `SUPER_ADMIN`. Si un tenant entra en estado `pendiente`/`suspendida` o vence `suscripcionVenceEn`, `firestore.rules` y servicios bloquean escrituras operativas en `vehiculos`, `viajes`, `jornadas`, `gastos`, `invitaciones` y `usuarios`, preservando acceso de solo lectura para consultar historial y descargas.
     * **Cierre de brechas Red-Team:** (a) inmutabilidad financiera real en `viajes.update`/`viajes.delete` para estados `Liquidada`, `Facturada` y `Pagada` (borrado y edición sobre `Pagada` exclusivos de `SUPER_ADMIN`); (b) contadores atómicos `choferesActivosCount` y `adminsActivosCount`, bloqueo de borrado físico en `usuarios.delete` para `ADMIN` (baja lógica obligatoria `activo: false`, `estadoLaboral: 'desvinculado'`); (c) expiración estricta de invitaciones por `Timestamp` nativo (`expiresAt > request.time`); (d) validación cross-tenant y de cuenta activa en Cloud Functions FCM (`onViajeAsignadoPush`, `onAvisoMasivoPush`); (e) reliquidación CxC transaccional (`runTransaction`) con validación de `cierres_contables`, traza en `auditoria` y soporte/validación opcional de `liquidacionId` en `movimientos_cuenta_corriente`; (f) aislamiento total de señales en `antifraud_signals/{docId}`; (g) `storage.rules` con escritura `CHOFER` inmutable acotada a `empresas/{empresaId}/usuarios/{uid}/**`; y (h) validación anti-reloj `cupoBloqueadoHasta >= request.time`.
     * **Ventana transitoria post-OTA (`VEH-*`):** Para preservar compatibilidad 100% con la APK actual en ruta (`v1.1.27+38`), `firestore.rules` mantiene temporalmente abierta la ventana transitoria de `vehicleDocId` / documentos legacy `VEH-*`. **Paso obligatorio post-OTA:** una vez migrada la flota activa a APK posterior a `v1.1.27+38` y normalizados los documentos legacy `VEH-*` a `${idEmpresa}_${PATENTE}`, activar `requireStrict = true` en `isAllowedOperationalVehicle` dentro de `firestore.rules`.
2. **PWA lista para iPhone / iPad (`$0` vs. Apple Developer Program):**
   * Completar en `web/index.html` y `web/manifest.json`: meta tags explícitos para Safari iOS (`apple-mobile-web-app-capable`, `viewport-fit=cover`, barra de estado acorde a `#181A1F`), ícono `apple-touch-icon` **opaco de `180×180` px** con el Logo Opción 1, orientación adaptable en iPad (evitar bloqueo forzado `portrait-primary` en tablets), arranque sin pantallazo blanco sincronizado con el tema y soporte **Web Push** mediante Service Worker local compatible con la `Content-Security-Policy` estricta de `firebase.json`.
3. **Prueba formal de aislamiento multi-empresa:**
   * Ejecutar validación E2E completa creando una **Empresa B ficticia** (onboarding atómico, choferes, invitaciones, vehículos, viajes, gastos, liquidaciones, Cuenta Corriente y Push FCM) verificando `0` filtraciones cruzadas de datos, catálogos, sugerencias o notificaciones respecto del tenant principal antes de entregar accesos externos.
4. **Alcance congelado en este ciclo:**
   * **CONGELADO (no implementar en este ciclo):** Sistema de *Feature flags* granulares por empresa.
5. **Borrador comercial de referencia (abierto, no vinculante):**
   * Tramos orientativos para validación de mercado: **Plan Lite** (`<= 2` camiones, `~0,75 UF/mes`), **Plan Flota** (`<= 5` camiones, `1,5 UF/mes`), **Plan Empresas** (`<= 10` camiones, `2,5 UF/mes`), **Camión adicional** (`~0,25 UF/mes`), contemplando esquema de marcha blanca controlada y condición preferencial de *Flota Fundadora*.

---

### 8.3 (C) Arquitectura de Contención Firebase (Escala 20–30 empresas / ~90 PCs + 150 APKs)

* **Principio rector:** Optimizar lecturas, escrituras, *egress* y conexiones concurrentes empleando capacidades nativas de Firebase/Firestore **sin comprometer fluidez operativa, usabilidad ni aislamiento multi-tenant (`idEmpresa`)**.
* **Diagnóstico base auditado en `v2.1`:** El repositorio registra 31 puntos `.snapshots()`; en Web, `lib/main.dart` activa caché de 100 MB sin sincronización multi-pestaña y la navegación entre módulos del panel lateral acumula 8 streams permanentes más suscripciones solapadas sobre `viajes`, `gastos` y `viaticos` (pico observado en consola: ~32 listeners y 4 conexiones activas).

Medidas arquitectónicas obligatorias de contención:
1. **Persistencia local multi-pestaña en Web (IndexedDB):** Habilitar sincronización multi-pestaña nativa en la inicialización Web de Firestore para reutilizar caché local entre pestañas abiertas del mismo navegador y evitar lecturas completas por recarga o segunda pestaña.
2. **Memoria de sesión compartida en el Panel Web:** Mantener en memoria Riverpod por sesión de tenant (`idEmpresa`) los conjuntos ya resueltos al cambiar entre vistas del menú lateral, eliminando re-suscripciones repetidas (`monthlyTripsProvider` vs. `allTripsProvider` vs. `dispatchTripsProvider`, o triples streams de `gastos`).
3. **Tiempo real estrictamente selectivo:**
   * **Con `.snapshots()` en vivo:** Reservado únicamente para la operación activa del día (`Despacho Central`, `Torre de Control` y el viaje/jornada activa del propio conductor en Cabina).
   * **Con `.get()` bajo demanda:** Todas las vistas históricas, analíticas y contables (`Analítica`, `Matriz Eficiencia`, `Informes Mensuales`, `Liquidaciones`, `Remuneraciones`, `Rendimiento & Diésel`, `Cuenta Corriente`) deben operar con lecturas `.get()` acotadas por rango de fechas, cacheadas en sesión y con sincronización incremental basada en `updatedAt`.
4. **Pausa automática por inactividad en Web (*Idle Timeout*):** Detectar visibilidad de pestaña (`document.visibilityState == 'hidden'`) e inactividad prolongada (~15 minutos) para pausar/desconectar listeners activos en segundo plano, re-sincronizando incrementalmente al retomar foco.
5. **Empaquetado de catálogos y resúmenes mensuales pre-calculados:**
   * Consolidar catálogos maestros de lectura frecuente del tenant en un documento compacto por empresa (`empresas/{idEmpresa}/meta/catalogos`), reduciendo `N` lecturas de inicialización a `1` lectura cacheable.
   * Materializar agregados mensuales en documentos de resumen (`resumenes/YYYY-MM` / `cierres_mensuales`) para que tableros y comparativos lean `1` documento por mes cerrado en lugar de re-escanear cientos de viajes y gastos históricos.
6. **Blindaje estricto en APK:** Cada cabina se suscribe exclusivamente a su jornada abierta y sus viajes propios activos; las escrituras a Firestore ocurren únicamente en hitos operativos reales (inicio, tramos/llegadas, gastos/peajes, cierre), manteniendo **cero pings GPS continuos a Firestore**.

#### 8.3.1 Backlog Técnico Registrado tras Bloque 2

* Exigir `idEmpresa` explícito en firmas de `deleteVehicle`, `deleteViatico` y `softDeleteCotizacion` (reemplazar `AdminCacheSyncBus.notify(idEmpresa: '*')`).
* Implementar `empresas/{idEmpresa}/meta/catalogos` y resúmenes `resumenes/YYYY-MM` (Sección 8.3.5) + reconciliación de eliminaciones >600 docs al escalar.
* Auditar y limpiar los métodos `watch*` sin consumidores activos en Web en `admin_repository.dart` (verificando previamente que la APK no los utilice).

---

### 8.4 (D) Paridad Web, Peajes, Tarifario y Diseño Responsivo

1. **Sugerencia histórica de precio en `Despacho Central` Web:**
   * Paridad funcional con APK (`RouteTariffBaselineService` en `trip_form_screen.dart`) cuando el despachador opera en modo **`Ingreso manual`** sin tramo contratado seleccionado.
   * Mostrar chip interactivo aplicable en **1 clic** junto a `Tarifa Flete ($)` que complete el monto sugerido y recalcule **`Rentabilidad Proyectada`** al instante, resolviendo desde el baseline ya cargado en memoria (o con *debounce* local, **cero lecturas a Firestore por tecla**).
2. **Peajes completos en modal `Editar Viaje` (Web — `kpi_dashboard_view.dart`):**
   * *Nota de arquitectura:* Hoy los peajes viven en la colección `gastos` (`type == 'Peaje'`, vinculados por `tripId` y `peajeFingerprint`), ya cargada en memoria por `monthlyExpensesProvider` dentro del mismo modal (**`0` lecturas extra**), complementada con el cruce geométrico local sobre `GpsHistoricalTrip` cuando hay traza GPS.
   * Incorporar: (a) cuarta tarjeta **`Costo Peajes`** en la cabecera `TELEMETRÍA E HITOS DE RUTA` con `0` lecturas adicionales, (b) **desglose auditable de plazas de peaje** detectadas/registradas debajo de `Permanencia en Geocercas GPS`, y (c) **campo editable de ajuste manual de peajes** en la columna comercial izquierda sincronizado con los costos del viaje.
3. **Sobre-estadías, Falso Posicionamiento y Falso Flete (Global vs. Tramo — alineado con Jerarquía de 3 Capas de Fase 4):**
   * **Herencia limpia sin doble cobro:** Configuración **Nivel Global** en la Ficha de Cliente (`ClientTariffModel`, para contratos directos) y **override opcional desplegable** en `Editar Tramo Contratado` (`ContractedRouteTariff`, para mandantes intermedios como Medlog). Si un tramo define valores propios, **reemplaza por completo** la regla global del cliente (**jamás se suman**).
   * **Estructura de campos:** `Horas libres` para sobre-estadía + interruptor único mutuamente excluyente **`% del flete inicial`** o **`$ CLP`** aplicable a los tres conceptos (*Sobre-estadía*, *Falso Posicionamiento* y *Falso Flete*).
   * **Reglas anti doble `%` y leyenda obligatoria en UI:** *Falso Posicionamiento* y *Falso Flete* **reemplazan** la tarifa flete normal del viaje (no se agregan encima de ella), y todo cálculo porcentual (`%`) se aplica **una sola vez sobre la Tarifa Flete base** (excluyendo peajes y cualquier otro recargo), exhibiendo esta regla como leyenda explícita en la interfaz.
   * **Corrección de `KM Estimados (Total)` en Tarifario:** Corregir en `clientes_tarifario_view.dart` el parseo actual `replaceAll('.', '')` (que transforma `274.2` en `2742`) adoptando `NumberUtils.parseClDecimal` y preservando 1 decimal en visualización y edición cuando exista fracción (`274,2 km`) en lugar de truncar con `toStringAsFixed(0)`.
4. **Capturador de tramos desde historial (bajo demanda):**
   * Botón bajo demanda en `Clientes & Tarifario` que agrupa viajes históricos ya cargados/acotados por la clave compuesta `Mandante + Operación + Origen + Planta/Cliente + Destino` y despliega una **bandeja de aprobación anti-duplicados** proponiendo la tarifa más reciente junto al promedio real de KM y peajes.
   * Casilla discreta **`"Guardar como tramo en Tarifario"`** dentro del flujo `Ingreso manual` de Despacho Central para catalogar rutas nuevas al despachar sin salir de la pantalla.
5. **Selector de `Tramo Contratado` mejorado en Despacho Central:**
   * Ampliar a ancho completo o *popover* buscable renderizando cada opción en **2 líneas** al desplegarse (Línea 1: título del tramo + precio fijo alineado a la derecha; Línea 2: subtítulo autogenerado `origen → planta → destino`), colapsando nuevamente a **1 línea compacta** al seleccionarse y cerrarse.
6. **Diseño Responsivo Web + Conmutador Operativo en Cabina (`Bloque 4E` — `LayoutBuilder` en 3 quiebres explícitos + `SafeArea`):**
   * **Escritorio (`>= 1360 px`):** Mover el panel `Flota y Conductores` desde su columna fija izquierda hacia un **botón/panel desplegable superior**, dejando **3 columnas limpias** con amplitud real para formulario, mapa y cronograma.
   * **Notebook (`900 – 1359 px`):** Barra de navegación lateral colapsable a **tira compacta de íconos** (`NavigationRail`) + área de trabajo en **2 columnas** (*Formulario* / *Mapa y Cronograma*).
   * **Teléfono y Tablet vertical (`< 900 px` + `SafeArea`):** Menú principal en **Drawer hamburguesa**, formularios en **1 columna** limpia y `Despacho Central` organizado en **3 pestañas superiores** (`Asignar` · `Mapa` · `Cronograma`).
   * **Conmutador bidireccional `Cabina ↔ Administración` (exclusivo `ADMIN` / `SUPER_ADMIN`):** Visible únicamente para perfiles `ADMIN` y `SUPER_ADMIN` (nunca renderizado ni accesible para `CHOFER`), habilitando salto directo entre el panel administrativo y la vista de Cabina.
   * **Módulos operativos en Drawer de Cabina para `ADMIN` / `SUPER_ADMIN`:** **Despachar Servicio**, **Torre de Control rápida** y **Avisos Masivos**, con carga estrictamente bajo demanda vía `.get()` al abrir cada módulo (**0 listeners globales** y **0 lecturas extra en Cabina para choferes**).
   * **Cierre de Ola 2 con OTA consolidada (`v1.1.29+40`):** Al cerrar `4E`, compilar y publicar una única OTA Android (`v1.1.29+40`) empaquetando el responsivo móvil + Drawer operativo `ADMIN`/`SUPER_ADMIN` junto al alineamiento de `expense_form_screen.dart` (`vehicleId` patente + `vehicleDocId` canónico).
7. **Ajuste ligero en Mantenimiento Web (`mantenimiento_admin_view.dart` — Ola 2):**
   * Diferenciar visualmente **Semirremolques / Ramplas** de **Tractocamiones / Unidades Motorizadas** reutilizando los documentos ya cargados en `AdminSessionStore` (**0 lecturas extra** y **0 índices nuevos**).
   * En semirremolques/ramplas: ocultar odómetro propio y alertas de *"cambio de aceite"*, mostrando en su lugar **alertas de inspección por días transcurridos / km heredados** desde viajes acoplados y **vencimientos documentales** vigentes (ver evolución completa en **Sección 8.6 (F)**).

#### 8.4.1 Cierre del Bloque 4 — Paridad Web en Despacho Central (Entregado en código)

Implementado en modo API-First (`0` listeners `.snapshots()` nuevos, `firestore.indexes.json` intacto en 24 índices, `0` lecturas en `build()` y `0` impacto en batería móvil):
* **Selector completo de tramos (`DispatchRouteTariffSelector`):** Reemplaza el dropdown acotado en `Despacho Central` por un selector enriquecido y buscable (filtro sin tildes + filtro de modalidad) con label flotante siempre visible (sin colisión sobre placeholder) que despliega sin cortes nombre, modalidad (`Importación` / `Exportación` / `Carga General`), ruta completa (`Origen / Retiro → Cliente / Planta → Paradas` + `Depósito Devolución`), `KM` con decimales reales (`274,2 km`), `Peajes Est.` y `Tarifa Pactada ($)` en CLP. Soporte aditivo retrocompatible para `paradasIntermedias` en `ContractedRouteTariff`. Al seleccionar autocompleta todos los campos y actualiza al instante `Monitoreo y Corredor de Ruta` y `Rentabilidad Proyectada`.
* **Paridad Web de Peajes, Corredor y Rentabilidad en Vivo (`DispatchTollEstimatorService`):** Reutiliza los documentos de `infraestructura_vial` ya cargados por `getDispatchRouteSources` (`0` lecturas extra) para detectar plazas de peaje sobre la polilínea vial real (`rutas_oficiales` / OSRM), diferenciando `camion_2_ejes` vs. `camion_mas_2_ejes`, soportando ida y vuelta (`×2`) y desempate *Nearest Gate*, con resumen compacto de plazas en `Monitoreo y Corredor de Ruta` y edición manual libre sin romper el cálculo. Se corrige el truncamiento entero de `KM Estimados` en OSRM, cascada y panel corredor (soporte decimal real `,` y `.`). `Tarifa Flete ($)` permanece limpio (ingreso manual o autocompletado desde `Tramo Contratado`) y `Rentabilidad Proyectada` calcula en vivo sobre la tarifa real ingresada, diésel, peajes, comisión del conductor y desgaste de flota.
* **Alineación Operativa Bloque 3B (`Unidad Motorizada *`):** Etiqueta actualizada a `Unidad Motorizada *` mostrando el subtipo real (`Tracto`, `Rígido`, `3/4`, `Furgón`, `Camioneta`, `Pasajeros`) en selector, tarjetas de flota y diálogos de edición/relevo, con filtrado estricto por `isUnidadMotorizadaActiva` en `DispatchAvailabilityService.evaluateFleet` (excluyendo semirremolques y unidades dadas de baja / fuera de servicio).
* **Cobertura de pruebas:** `test/bloque_4_despacho_paridad_web_test.dart` (7 pruebas unitarias y de widget) + `test/bloque_0a_limpieza_ios_pwa_test.dart` (5 pruebas unitarias y de widget cerrando Bloque 0A: supresión de aviso naranja `.apk` en iOS/iPadOS Web/PWA mediante `WebPlatformApkPolicy` / `DriverPlatformInfoCard`, verificación de ícono opaco `180×180`, PWA Safari y limpieza de `Despacho Central`).

---

### 8.5 (E) Identidad Operativa, Cabina y GPS Híbrido (Integrado en Fases 4–6)

Estas definiciones precisan y aterrizan la ejecución de **Fase 4 (`V1.4`)**, **Fase 5 (`V1.5`)** y **Fase 6 (`V1.6+`)**:

1. **GPS Híbrido con respaldo obligatorio en teléfono (extiende Fase 4 — Automatización de Hitos y Peajes):**
   * **Jerarquía automática de fuentes:** Si el camión cuenta con API GPS satelital activa (ModoGPS/Wialon), esta se utiliza como fuente primaria para métricas de motor, odómetro de hardware y ralentí. Si la unidad **no tiene API GPS configurada o pierde señal**, el **GPS del teléfono toma el relevo automáticamente** tanto en ruta (`RouteLiveMonitorEngine` y `SilentNavigatorService`) como al cierre del viaje (`EndTripDialog`), evaluando geocercas (peajes, romanas, plantas y puertos) de manera **100% local en el dispositivo sin enviar pings GPS continuos a Firestore**.
   * **Control de integridad y transparencia en Cabina:** Bloquear el inicio de viaje si el camión carece de telemetría API activa **y** el GPS del teléfono está apagado o sin permisos, mostrando permanentemente en la tarjeta activa un indicador claro de fuente vigente (**`GPS Camión`** vs. **`GPS Teléfono`**).
2. **Motor de protocolo en Cabina — cero "pensamiento mágico" (extiende Fase 4):**
   * Flujo operativo guiado paso a paso para el conductor según tipo de operación: detección/sugerencia automática de peajes, transición estructurada de tramos `Vacío` / `Cargado`, y exigencia contextual de N° de Contenedor validado (ISO 6346) y N° de Guía antes de permitir el cierre operativo.
3. **WhatsApp como aliado operativo a `$0` (`share_plus` nativo + OCR local Google ML Kit — articula con Fase 5 R2):**
   * Separación inteligente de peso documental: los datos estructurados del viaje y la imagen comprimida de la **Guía de Despacho / EIR (`~150 KB`)** con extracción asistida por **OCR local en dispositivo (Google ML Kit, `$0` API)** viven auditables en HEIRLOG; las ráfagas de **fotos operativas pesadas** (sellos, contenedor vacío, estiba, daños) se empaquetan mediante compartir nativo (`share_plus`) directo al grupo de WhatsApp de la flota etiquetadas automáticamente con un código único trazable **`#HL-XXXX`**.
4. **Enlace único auditable por viaje para mandantes (extiende Fases 4–6):**
   * Vista web pública de **solo lectura** acotada por token/código único de servicio (sin exigir creación de cuentas ni integraciones IT a los mandantes), exhibiendo estado actual de la misión, unidad asignada e historial de reemplazos/relevos, respaldos fotográficos ordenados por etapa y tiempos reales auditables de llegada, carga/descarga y espera.
5. **Ficha de Faena / Reglamento de Recinto (integrada en Capa 2 — *Recinto / Planta / Puerto* de Fase 4):**
   * Administrada y poblada progresivamente desde el panel Web (con instructivos formales del cliente o levantamiento en visitas a terreno) y **consultable en modo solo lectura desde la Cabina** mientras el conductor tiene un viaje asignado o activo hacia dicho recinto.
   * **Contenido estructurado:** (a) georreferencia exacta del **portón de ingreso de camiones**, (b) **checklist de EPP exigido** (casco, chaleco reflectante, antiparras, cubre lentes, calzado de seguridad, etc.), (c) **requisitos de recepción/portería** (cédula de identidad, licencia profesional vigente, carpeta/documentos del camión), (d) **servicios disponibles para el conductor** (baños habilitados, duchas, zona de descanso), y (e) **restricciones internas de seguridad** (limpieza de unidad/rampla, prohibición de descender en patio, velocidad interna), contemplando opción futura para que el chofer reporte novedades desde terreno sujetas a validación administrativa en Web.
6. **Foco estratégico y poda (PTT / Canal de Voz):**
   * Congelar el módulo **PTT (Push-to-Talk)** dejándolo operativo **únicamente como respaldo silencioso de contingencia**, sin destinarle nuevas horas de desarrollo ni presupuesto adicional de lecturas/escrituras en Firestore.

---

### 8.6 (F) Adenda de Evolución — Mantenimiento y Flota Pesada (Olas 2, 3, 5A y 6 · Disciplina Spark `$0`)

Para alinear el mantenimiento de transporte pesado (tractocamiones + semirremolques) con el árbol oficial de Olas sin duplicar esfuerzo ni abrir lecturas continuas, el módulo evoluciona en **4 hitos incrementales y estrictamente aditivos**:

| Ola / Bloque | Alcance del Módulo Mantenimiento y Flota Pesada | Resguardo Spark (`$0`) |
| :--- | :--- | :--- |
| **Ola 2** *(Paridad Web — ajuste ligero)* | Diferenciar visualmente **Semirremolques / Ramplas** de **Tractocamiones** en `mantenimiento_admin_view.dart`: ocultar odómetro propio y *"cambio de aceite"* en ramplas; mostrar alertas de inspección por días / km heredados y vencimientos documentales. | **0 lecturas extra** y **0 índices nuevos** (reutiliza `adminVehiclesProvider` y viajes ya cacheados en `AdminSessionStore`). |
| **Ola 3 — Bloque `2D`** *(tras `2A` y `2C` — Mantenimiento 2.0)* | Hoja de Vida (Bitácora) en `mantenimientos`, multi-contadores Tracto vs. Rampla en mapa resumen `planPreventivo`, ciclo cerrado `Reporte de Chofer → Orden de Trabajo` con alerta/bloqueo en Despacho, control liviano de neumáticos por eje y KPIs `$/km` + % Preventivo vs. Correctivo. | Mapa `planPreventivo` embebido en `vehiculos/{id}` (**0 lecturas por componente** en listados) + historial `mantenimientos` acotado por `idEmpresa` vía `.get()` bajo demanda en `AdminSessionStore` (**0 `.snapshots()` globales**). |
| **Ola 5A — Bloque `8A`** *(Cloudflare R2)* | Adjuntar **fotos de fallas** y **facturas / comprobantes de taller** en Órdenes de Trabajo (OTs) y registros de Hoja de Vida mediante compresión obligatoria en cliente (`<= 1200 px` WebP/JPEG 60–120 KB; PDFs `<= 500 KB`). | **0 Firebase Storage**; 100% sobre la integración única Cloudflare R2 (10 GB gratis / `$0` egress). |
| **Ola 6 — Bloques `8B` y `8C`** *(Documental y Baja Segura)* | Desacoplar la gestión documental del modal de mantenimiento hacia el **motor unificado de vencimientos 30 / 15 / 7 días** (`8B`) y exportar la **Hoja de Vida completa** (intervenciones, OTs y neumáticos) dentro del **Dossier PDF de Baja Segura** (`8C`). | Reutiliza el motor transversal documental y el Dossier R2 sin duplicar pantallas ni colecciones. |

#### Especificación del Bloque `2D` — Mantenimiento 2.0 (Ola 3, tras `2A` / `2C`)

1. **Separación Plan Preventivo vs. Hoja de Vida (Bitácora) en `mantenimientos`:**
   * Cada intervención queda registrada como documento auditable aislado por `idEmpresa` en `mantenimientos/{docId}` con campos aditivos: `vehicleId` (patente), `vehicleDocId` (`${idEmpresa}_${PATENTE}`), `tipoIntervencion` (`PREVENTIVA` | `CORRECTIVA` | `INSPECCION`), `modalidadTaller` (`PROPIO` | `EXTERNO`), `proveedorTaller`, `repuestos` (lista compacta ítem/cantidad/subtotal), `costoNeto` / `costoTotal`, `odometroRegistro` (o km heredados acumulados en rampla), `fechaIntervencion` y vínculo directo al flujo financiero transversal (**`RegistrarPagoModal` (`2A`)** y **espejo CxP (`2C`)**).
2. **Multi-contadores diferenciados por tipo de unidad (`planPreventivo` en `vehiculos/{id}`):**
   * Almacenados como **mapa resumen compacto aditivo** dentro del documento existente de `vehiculos/{id}` (respetando tope `keys().size() <= 65` y margen `>= 5` en `firestore.rules`), actualizados al cerrar una intervención o lectura sin consultar subcolecciones al renderizar la tabla de flota:
     * **Tractocamiones / Motorizados:** `aceiteMotor`, `filtrosDiesel`, `cajaDiferencial`, `secadorAire`, `frenos` (umbrales configurables por km y/o días).
     * **Semirremolques / Ramplas:** `engrase`, `twistlocks`, `balatas`, `rodamientos`, `lucesAbs` (umbrales por días calendario y/o km heredados desde viajes acoplados).
   * Consulta del historial detallado de intervenciones estrictamente bajo demanda (`.get()` acotado por `idEmpresa` + unidad/período con caché en `AdminSessionStore`).
3. **Ciclo cerrado `Reporte de Chofer → Orden de Trabajo (OT)`:**
   * Una falla reportada por conductor en `incidencias` puede promoverse en 1 clic a **Orden de Trabajo** con ciclo de vida explícito **`PENDIENTE` → `EN_TALLER` → `CERRADA`**, vinculando origen, diagnóstico, taller, costo final y cierre en Hoja de Vida.
   * Mientras una unidad tenga OT `EN_TALLER` (o `estadoOperativo == 'taller'`), **`Despacho Central`** exhibe alerta visible y aplica **bloqueo opcional configurable** para evitar asignar unidades inmovilizadas.
4. **Control liviano de neumáticos por eje y KPIs de confiabilidad:**
   * Registro estructurado y liviano por posición de eje (ej. `E1-I`, `E1-D`, tracción, ejes de rampla): `posicion`, `marcaMedida`, `fechaPostura`, `kmPostura`, `estadoCiclo` (`NUEVO` | `RECAUCHADO` | `ROTA` | `BAJA`), `recauchajesCount` y motivo de baja.
   * **KPIs calculados en memoria** sobre intervenciones y km del período ya cargados (**0 lecturas extra**): **Costo de mantenimiento `$/km`** (por unidad y promedio flota) y **ratio `% Preventivo vs. % Correctivo`** para medir madurez operativa antes de escalar flota.

---

## 9. Arquitectura de Gobernanza SaaS — HEIRLOG Console (Back-Office SUPER_ADMIN)

### 9.1 Decisión Arquitectónica (Separación Operación vs. Negocio SaaS)
HEIRLOG opera como empresa SaaS independiente de cualquier flota cliente (siendo la operación propia simplemente el Tenant #1). Para evitar contaminar la app operativa con finanzas, soporte y CRM SaaS —y garantizar reacción inmediata desde teléfono o cualquier PC—, se adopta una arquitectura de **Backend Único + Frontends Desacoplados**:

| Capa | Decisión | Justificación |
| :--- | :--- | :--- |
| **Backend / Base de Datos** | **1 solo proyecto Firebase (`bitacora-tms`)** | Gobernanza directa sobre `empresas`, `invitaciones`, `usuarios` y `antifraud_signals` bajo el mismo `Firebase Auth` y `firestore.rules`, sin sincronizaciones duplicadas ni costo extra. |
| **App 1 — HEIRLOG TMS** | **Repo actual (Flutter Web + APK Cabina)** | 100% enfocado en operación de flotas multi-tenant. Sin código de administración SaaS ni peso extra en la APK. |
| **App 2 — HEIRLOG Console** | **Repo independiente en Next.js (exportación estática) + Tailwind CSS + shadcn/ui (PWA *mobile-first*)** | Carga instantánea (~150–300 KB) en datos móviles/señal débil, UX nativa en teléfono, botón de 1 toque para compartir invitaciones por WhatsApp y acceso desde cualquier PC sin instalación. |
| **Hosting** | **Segundo sitio en Firebase Hosting (mismo proyecto)** | Costo `$0` adicional en infraestructura (ej. `console.heirlog.cl` separado de `bitacora-tms.web.app`). |

### 9.2 Frontera de Datos en Firestore (`firestore.rules`)
- **Zona Operativa (Multi-tenant):** `empresas`, `vehiculos`, `viajes`, `jornadas`, `gastos`, `invitaciones`, `liquidaciones`, etc. Acceso aislado estrictamente por `idEmpresa`.
- **Zona SaaS (Exclusiva `SUPER_ADMIN`):** colecciones completamente invisibles (`read/write` bloqueado para `ADMIN` y `CHOFER`):
  - `antifraud_signals`: bandeja de alertas del Radar Antifraude Silencioso.
  - `saas_planes`: catálogo de planes y precios por unidad motorizada.
  - `saas_pagos`: registro de pagos mensuales, MRR, historial de cobros y vencimientos.
  - `saas_tickets`: bitácora de soporte, liberaciones excepcionales y correcciones.

### 9.3 Alcance MVP de HEIRLOG Console (Diseño *Mobile-First*)
1. **Gestión de Clientes (Tenants):** listado con buscador, semáforo de `estadoSuscripcion` (`activa` / `pendiente` / `suspendida`), cupos en uso (`maxCamiones`, `maxSemirremolques`, `maxChoferes`, `maxAdmins`) y ajuste rápido de plan o `suscripcionVenceEn`.
2. **Alta en 1 Paso (Puerta Cerrada — Opción 1):** crear empresa con cupo inicial + emitir invitación `ADMIN` de 1 uso + acción directa **"Compartir por WhatsApp"** (`navigator.share` / portapapeles).
3. **Soporte y Emergencias en Ruta:** liberar manualmente `cupoBloqueadoHasta` (venta/siniestro), corregir patentes bloqueadas tras historial y suspender/reactivar cuentas (modo solo lectura inmediato por mora).
4. **Caja SaaS y Radar Antifraude:** panel de ingresos mensuales (MRR), próximos vencimientos y revisión/resolución de alertas en `antifraud_signals`.

### 9.4 Secuencia de Ejecución Acordada Post-3C
1. **Despliegue de Seguridad (3B + 3C):** `git commit/push` + `firebase deploy --only firestore:rules,functions,hosting` + limpieza de rampla de prueba (`GDS12`) y carga de contadores iniciales en el tenant productivo.
2. **Bloque 4 (HEIRLOG TMS) — CERRADO EN CÓDIGO:** Paridad Web en Despacho Central (selector enriquecido de tramos, peajes por corredor desde `infraestructura_vial`, KM decimales y alineación `Unidad Motorizada *` Bloque 3B). Pendiente commit/push y deploy Web junto con el siguiente corte.
3. **Cierre Móvil (Post-OTA):** Compilar y publicar nueva APK/OTA (Branding Opción 1 + `vehicleDocId`), migrar vehículos legacy `VEH-*` a `${idEmpresa}_${PATENTE}` y activar `requireStrict = true` en `firestore.rules`.
4. **Construcción de HEIRLOG Console:** Inicializar el proyecto independiente en Next.js estático + Tailwind + shadcn/ui conectado al proyecto Firebase `bitacora-tms`.
