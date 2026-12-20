# HEIRLOG TMS — MASTER BLUEPRINT (v2.0)
**Arquitectura, Estándares Anti-Regresión y Hoja de Ruta Estratégica (V1.0 → V1.6)**  
**Última actualización:** 20 de diciembre de 2026  
**Línea base en producción:** Web (`bitacora-tms.web.app`, commit `ebb13f3`) · Cabina Android (`cl.heirlog.tms`, OTA `v1.1.27+38`, commit `17475eb`)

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
* **Activación transversal inmediata:** Enchufar R2 al `RegistrarPagoModal` activa de una sola vez comprobantes en Viáticos, Remuneraciones, Liquidaciones, Tercerizados, Mantenimiento y Gastos (con soporte de carga diferida).

#### 5.2 Control Documental, Vencimientos y Acreditaciones Portuarias
* Ficha documental por vehículo y conductor: Permiso de Circulación, Revisión Técnica, SOAP, pólizas de seguro (daños propios, RC, carga), licencias profesionales y acreditaciones vigentes en puertos y mandantes.
* Semáforo preventivo de vencimientos (30 / 15 / 7 días) con bloqueo opcional en Despacho para unidades o choferes con documentación crítica vencida, más extracción asistida por OCR de fechas y folios.

#### 5.3 Protocolo de Baja, Venta y Retiro Seguro de Unidades (Ciclo de Vida de Flota)
Ningún vehículo con historial se elimina físicamente; transita por 3 estados auditables (`estadoCicloVida` en `vehiculos/{id}`, default `ACTIVO`):

1. `ACTIVO` → disponible para operación normal.
2. `EN_PROCESO_DE_BAJA` → bloquea de inmediato la asignación en Despacho y Cabina, desvincula conductor/rampla acoplada y abre el panel administrativo **"Bajas en curso"** (`bajas_flota/{bajaId}` por `idEmpresa`).
3. `ARCHIVADO` → solo lectura histórica/SII con **Dossier PDF Consolidado de Baja** almacenado en R2.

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
* **Modo Jefe de Flota en la misma APK (`cl.heirlog.tms`):** Conmutador exclusivo `ADMIN` (invisible para `CHOFER`) para dueños-operadores en terreno (1–10 camiones): despacho exprés en 1 minuto, torre liviana bajo demanda, bandeja rápida de viáticos/pagos con comprobante desde galería, incidencias y pulso financiero solo lectura.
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