# HEIRLOG TMS — Biblia Maestra de Estrategia, Arquitectura y Roadmap (`V1.0` – `V2.0`)

> **Propósito de este documento:** Ser la fuente de verdad estratégica, técnica y operativa de **HEIRLOG TMS**. Plasma el norte de largo plazo del proyecto, las decisiones de arquitectura inquebrantables, el diseño de cada motor del roadmap y las lecciones críticas aprendidas en producción.
>
> **Cómo usarlo:** Este documento se consulta **por sección** al diseñar o abrir un nuevo módulo. Para las reglas operativas diarias de cada intervención de código, remitirse siempre a `AGENTS.md`.

---

## 1. Identidad del Proyecto y Estado Base en Producción

* **Nombre:** HEIRLOG TMS (Transportation Management System especializado en carga pesada y contenedores).
* **Infraestructura actual:** Multi-tenant sobre Firebase (`bitacora-tms`, plan Spark optimizado), Flutter Web (`https://bitacora-tms.web.app`) y APK Android nativo firmado y ofuscado (`cl.heirlog.tms`).
* **Ventaja competitiva de origen:** Construido desde la operación real de carga pesada y contenedores en Chile (Biobío / puertos), integrando en un mismo flujo física legal (**MOP D.S. 158**, configuración de ejes, tara, incompatibilidad Reefer/Genset), economía en tiempo real (margen proyectado *antes* de despachar, rango histórico de tarifas) y operación en cabina.
* **Estado actual:** Operativo en ruta real con aislamiento multi-empresa endurecido en `firestore.rules`, respaldos de keystore (`heirlog-tms-release.jks`) resguardados fuera del repositorio y pruebas automatizadas en emulador oficial de Firestore.

---

## 2. Visión Estratégica (`V1.0`): El Futuro del Transporte de Carga en Chile (2027–2036+)

Digitalizar planillas y mostrar camiones en un mapa ya es un *commodity*. El valor en el transporte de carga se está desplazando desde "tener fierros rodando" hacia **controlar los datos físicos, energéticos, financieros y legales de cada movimiento**. HEIRLOG TMS se diseña hoy para posicionarse como una **plataforma de inteligencia operativa y energética**.

### 2.1 Horizonte de Evolución del Mercado Chileno

1. **Corto plazo (2027–2028) — Filtro regulatorio e IA administrativa:**
   * **Ley N° 21.719 (entrada en vigencia: 15 de octubre de 2027):** Exigirá evidencia operativa real (logs auditables, inventario de datos, aviso de brechas en 72 horas, derechos ARSOP). Eliminará del mercado a plataformas informales o desprolijas.
   * **IA en la oficina (no en el volante):** Automatización de lectura de guías/proformas, cruce contra portales de mandantes, detección de fugas de margen y evaluación de terceros.
2. **Mediano plazo (2029–2031) — Transición energética, carbono e intermodalidad:**
   * **Electromovilidad pesada en corredores fijos:** Meta nacional 2035 (livianos/medianos) y 2045 (100% carga pesada cero emisiones). Los primeros tractos eléctricos y a GNL entrarán primero en circuitos repetitivos puerto ↔ planta ↔ centro de distribución.
   * **Huella de carbono por contenedor (Alcance 3):** Exportadores forestales, acuícolas y frutícolas exigirán certificados auditables de kg de $CO_2$ por flete basados en datos reales de ruta y consumo.
   * **Intermodalidad y telemetría unificada:** Mayor presión sobre ventanas portuarias, tiempos muertos, sensores ADAS y lectura de bus CAN/J1939.
3. **Largo plazo (2032–2036+) — Automatización por capas:**
   * **Oleada 1:** Patios, puertos y minería cerrados (*yard trucks* y grúas automatizadas) exigiendo sincronización al segundo.
   * **Oleada 2:** Despacho y negociación autónomos (IA ↔ IA) evaluando margen real, disponibilidad legal, autonomía energética y congestión portuaria.
   * **Oleada 3:** Conducción autónoma *hub-to-hub* en autopistas concesionadas, donde el activo más valioso será el **mapa físico-energético real de cada corredor del país**.

### 2.2 Posicionamiento de HEIRLOG TMS
* **Dónde NO competir:** Burocracia de ERPs corporativos gigantes ni apps genéricas de última milla urbana.
* **Dónde ganar:** Inteligencia física, legal y financiera de carga pesada y contenedores. Construir un dataset propietario de tiempos reales de puerto/planta, costos por tramo y perfiles energéticos de rutas que ni los mapas públicos ni los ERP genéricos poseen.

---

## 3. Los 5 Pilares de Arquitectura (Reglas de Diseño para Todo lo Nuevo)

Todo módulo nuevo —y cada módulo existente cuando toque intervenirlo— debe converger hacia estos cinco pilares:

1. **Modelo Energético Agnóstico (no atado solo a Diésel):**
   * Toda unidad declara su `tipoEnergia` (`DIESEL`, `ELECTRIC`, `GNL`, `HYBRID`) y un auxiliar opcional (`GENSET`).
   * Los consumos se registran en su unidad energética (`L`, `kWh`, `kg`) junto con un campo derivado `co2KgEstimado`.
   * *Compatibilidad hacia atrás:* Si un documento histórico no posee `tipoEnergia`, el sistema asume `'DIESEL'` por defecto.
2. **Viajes como Línea de Tiempo Inmutable (*Event Log*):**
   * Cada hito relevante (despacho, confirmación de cambio, entrada a geocerca, inicio de carga, desvío, incidente, cierre) se registra como evento fechado con origen (`CHOFER`, `GPS`, `ADMIN`, `API`) y coordenadas.
   * Un solo historial alimenta: pruebas legales de sobre-estadías (`V1.3`), cumplimiento Ley 21.719 (`V1.1`/`V1.4`), analítica de tiempos muertos y futura coordinación automatizada.
3. **Cerebro de Datos desacoplado de la UI (*API-First*):**
   * La lógica de negocio (cálculo MOP D.S. 158, márgenes, scoring de terceros, validación documental) debe vivir en servicios/casos de uso puros separados de las pantallas Flutter, usando contratos JSON limpios.
   * Permite operar barato en Spark hoy y conectar APIs de mandantes, telemetría CAN o agentes de IA mañana sin reescribir la interfaz.
4. **Memoria Física de Corredores (Cimiento de `V1.6`):**
   * Normalizar y acumular datos reales por tramo: corredor, segmentos, desnivel/altimetría, peso bruto transportado, velocidad media real, gasto energético real, peajes y tiempo de espera histórico en destino.
5. **Confianza Criptográfica y Gobernanza por Diseño:**
   * Aislamiento multi-tenant estricto (`idEmpresa`), auditoría inmutable, Firebase App Check, 2FA para administradores, soporte *Just-in-Time* autorizado por el cliente, anonimización antes de consultar IA y validación documental estricta en dos capas.

---

## 4. Metodología de Evolución Continua

Para evolucionar hacia el norte de `V1.0` sin romper la operación diaria en producción:

1. **Un frente cerrado a la vez:** Atacar un bloque concreto, validar en emulador/pruebas, probar en un turno real arriba del camión, dejar `main` estable y recién abrir el siguiente frente.
2. **Modernización oportunista:** No reescribir módulos antiguos que funcionan bien solo por estética; alinearlos al norte `V1.0` únicamente cuando corresponda abrirlos por una mejora, corrección o integración.
3. **Cambios estrictamente aditivos:** Nunca renombrar ni eliminar campos en uso en Firestore. Todo campo nuevo debe ser opcional con valor por defecto seguro para mantener 100% de compatibilidad con registros históricos.

---

## 5. Roadmap de Motores (`V1.1` – `V1.6` y Etapa Final)

### `V1.1` — Blindaje, Estabilidad y Rescate del Navegador de Cabina *(Prioridad Inmediata)*
* **Ciberseguridad y defensa "anti-IA":**
  * Activar **Firebase App Check** (Play Integrity en APK + reCAPTCHA Enterprise en Web) para bloquear peticiones fuera de los binarios oficiales.
  * Implementar **2FA obligatorio** para cuentas `ADMIN` y `SUPER_ADMIN`.
  * Anonimización automática de RUTs, nombres y clientes antes de enviar contexto a IAs externas + sanitización contra *prompt injection*.
  * Respaldos automáticos versionados y suite de regresión de `firestore.rules`.
* **Rescate del Navegador de Cabina:**
  * Implementar **Map-Matching** (proyección del puntero sobre la polilínea cuando el GPS está dentro de 25–35 m) para eliminar el ícono "flotando" fuera de la vía.
  * Seguimiento fluido con cámara **Heading-Up** (rotación según rumbo) e interpolación suave entre lecturas GPS.
  * Recálculo automático *off-route* y enfoque en **corredores oficiales de carga pesada** (evitando pasajes residenciales de ruteo de automóvil), manteniendo el botón rápido hacia navegación externa para maniobra urbana fina.
  * Grabación limpia de trazas GPS acotada a jornada activa (optimizando batería y alimentando `V1.3` y `V1.6`).

### `V1.2` — Motor de Tercerizados y Despacho Equitativo Auditable
* Gestión integral de flota mixta (propia + fleteros externos) cruzando en tiempo real:
  * Tarifa mandante vs. tarifa pactada con fletero (margen de intermediación limpio por OS).
  * Descuento automático de anticipos y vales de combustible en el estado de pago.
  * Bloqueo de liquidación si falta evidencia (guía firmada, contenedor o documentación vencida).
  * Ranking de cumplimiento, puntualidad y facturación alimentando un **Despacho Equitativo Auditable** (recomendación transparente con decisión humana final y registro de cambios).

### `V1.3` — Reloj de Contenedores y Sobre-estadías por GPS
* Integración de geocercas en puertos/plantas + relojes de tiempo libre de retiro/devolución.
* Alertas escalonadas preventivas a Despacho (ej. al 70% del tiempo libre consumido).
* Generación automática de **dossier probatorio** (horas exactas de ingreso/salida GPS, coordenadas y línea de tiempo) listo para respaldar cobros de sobre-estadía ante mandantes.

### `V1.4` — Motor de Soporte `SUPER_ADMIN` y Cumplimiento Ley 21.719
* **Acceso *Just-in-Time*:** El cliente habilita una ventana temporal de soporte (ej. 2 horas); por defecto el acceso es bloqueado o solo lectura técnica, dejando registro auditable visible para el dueño de la flota.
* Consola de diagnóstico de salud por tenant (errores de cabina, estado de telemetría, consumo de cuotas) sin exponer tarifas ni sueldos salvo autorización explícita.
* Cumplimiento Ley 21.719: TTL automático para audios PTT, flujo ARSOP (exportación y anonimización de exconductores sin romper registros tributarios SII) y registro de aceptación de Términos/Privacidad/DPA.

### `V1.5` — Motor de Control Documental Cloud + OCR Estricto
* **Almacenamiento escalable (no carpetas locales como fuente Web):** Uso de almacenamiento en nube (preferentemente **Cloudflare R2** —10 GB gratis y $0 de *egress*— o **Supabase Storage**) para generar paquetes de documentación por unidad y compartirlos con clientes mediante **enlaces temporales firmados** desde la Web.
* **Validación OCR estricta en 2 capas:**
  1. *Extracción:* OCR/Visión (Google ML Kit en móvil o visión multimodal) para leer permisos, revisiones técnicas, seguros y licencias.
  2. *Validador determinista estricto:* Exige coincidencia exacta con patente/RUT (validando dígito verificador), legibilidad mínima, fecha de vencimiento futura y coherencia de tipo de documento. Si falla cualquier regla o la confianza es baja, **rechaza el guardado automático**.
* Acreditación portuaria almacenando solo estados de aptitud y fechas (sin diagnósticos médicos sensibles).

### `V1.6` — Motor de Comparativa y Telemetría Energética de Rutas
* Evolución del módulo actual en Torre de Control hacia un **motor de decisión física y energética** independiente del tipo de motor (diésel, GNL, eléctrico) o tipo de conducción (humana o autónoma).
* Cruza trazas reales acumuladas desde `V1.1` (GPS + perfil altimétrico + peso MOP + tiempo real + combustible/energía + peajes) para comparar alternativas de corredor con **datos propios del terreno** y no solo estimaciones teóricas.
* **Extensión de hardware prevista:** Integración futura con lectura pasiva del bus **CAN / J1939** del camión (vía adaptador Bluetooth/telemetría o GPS conectado a CAN) para capturar consumo instantáneo (L/h), carga de motor, RPM y pendiente real metro a metro.

### Etapa de Cierre y Escalado Comercial (`V2.0` / Futuro)
* **Caja Real y Cruce SII (RCV):** Flujo de caja efectivo integrado con Registro de Compras y Ventas.
* **Escalado a Plan Blaze (`V2.0`):** Portal externo de clientes, emisión de DTE, soporte multi-GPS y automatizaciones API.
* **Empresa Demo y Video Showcase *(congelado hasta cerrar los motores)*:** Tenant ficticio aislado (`demo_...`) poblado por script (`seed_demo_company.js`), rol `DEMO` en solo lectura en `firestore.rules`, botón directo en login, cortafuegos para APIs externas y video comercial de ~2:30 min grabado en Modo Oscuro.

### V1.5.2 — Protocolo de Baja, Venta y Retiro Seguro de Unidades (Ciclo de Vida de Flota)

**Propósito:** Eliminar fugas financieras, cobros fantasma y responsabilidad solidaria tras la venta, pérdida total o retiro definitivo de un tracto o rampla. En HEIRLOG **ningún vehículo con historial operativo se elimina físicamente** (`delete` prohibido); las unidades transitan por un ciclo de vida controlado y auditable que preserva el histórico financiero, estadístico y del SII.

#### 1. Estados del Ciclo de Vida de la Unidad
* `ACTIVO`: Disponible para Despacho Central, Cabina y telemetría.
* `EN_PROCESO_DE_BAJA`: Se activa al iniciar venta, entrega o retiro definitivo.
  * Bloqueo inmediato de asignación en Despacho Central y Cabina.
  * Desvinculación automática de conductor y rampla/tracto acoplado.
  * Visible únicamente en el panel administrativo de **"Bajas en curso"** hasta completar el checklist.
* `ARCHIVADO` (Dado de baja): Registro de solo lectura para consultas históricas, auditoría y contabilidad, con **Dossier PDF Consolidado de Baja** generado y almacenado en nube.

#### 2. Checklist Obligatorio de Cierre (Realidad Operativa Chilena)
Cada ítem registra estado (`PENDIENTE` | `COMPLETADO` | `NO_APLICA`), usuario responsable, fecha/hora exacta, notas y evidencia adjunta (foto o PDF en Cloudflare R2 / Storage).

**A. Peajes y Combustible `[CRÍTICO]`**
1. **TAG / Televía:** Retiro físico del dispositivo (foto en mano) + comprobante de término de contrato/devolución en concesionaria para bloquear cobros de pórticos al RUT de la empresa.
2. **Tarjetas de Combustible (TCT Copec, Shell Card, Petrobras Flota):** Bloqueo de tarjeta física y eliminación de la patente en el portal del proveedor.
3. **Telepeajes / Convenios Interurbanos:** Baja de la patente en cuentas de rutas concesionadas.

**B. Telemetría, GPS y Sistemas `[CRÍTICO]`**
4. **GPS / ModoGPS:** Confirmación de desinstalación física del dispositivo, corte de mensualidad o registro de traspaso a una unidad nueva.
5. **Sensores y Cámaras:** Retiro o desvinculación de cámaras ADAS/MDVR, sensores de combustible o corta-corriente.

**C. Puertos, Mandantes e Imagen Corporativa `[CRÍTICO]`**
6. **Acreditaciones Portuarias y Mandantes:** Solicitud y respaldo de desvinculación de la patente en terminales portuarios, plantas y sistemas de control de acceso (evita responsabilidad solidaria si el nuevo dueño ingresa a faena).
7. **Gráfica Corporativa:** Confirmación visual de retiro de logos, stickers y número interno de flota antes de la entrega física.

**D. Legal, Seguros y Contabilidad `[CRÍTICO]`**
8. **Endoso de Exclusión de Seguros:** Baja de la unidad en pólizas de daños propios, responsabilidad civil y carga (habilita recuperación de prima no consumida).
9. **Transferencia de Dominio:** Comprobante de solicitud de transferencia en Registro Civil / Notaría (blindaje ante multas empadronadas posteriores).
10. **Factura de Venta (SII) y Certificado de Multas:** Archivo de factura de activo fijo y estado de multas a la fecha de entrega.
11. **Acta de Entrega:** Documento con fecha, hora exacta, foto del odómetro y firma del comprador fijando el minuto de traspaso de responsabilidad.

**E. Inventario y Equipamiento de Cabina `[OPERATIVO]`**
12. **Activos Recuperados:** Verificación de retiro de radio VHF/base, cadenas, eslingas/trincas, gata hidráulica, extintores certificados, rueda de repuesto extra, inversor, equipo auxiliar (Genset) y segunda copia de llaves.

#### 3. Alertas, Automatización y Modelo de Datos (Aditivo)
* **Cruce automático con V1.5 Documental:** Al iniciar una baja, HEIRLOG precarga automáticamente las pólizas, acreditaciones portuarias y GPS que figuran activos en la ficha de esa patente para no omitir ningún proveedor.
* **Alerta persistente en Dashboard:** Si transcurren **>= 72 horas** desde la `fechaEntrega` registrada y persiste cualquier ítem `[CRÍTICO]` en estado `PENDIENTE`, el Dashboard administrativo mantiene una alerta roja fija hasta su cierre o justificación firmada por un `ADMIN`.
* **Extensión futura (mismo motor):** Reutilizable en formato reducido para **Baja de Conductor** (revocación inmediata de acceso APK, devolución de TCT, desvinculación portuaria, finiquito y flujo ARSOP Ley 21.719) y **Baja de Tercerizado**.
* **Estructura aditiva sugerida en Firestore:**
  * Campo en `vehiculos/{id}`: `estadoCicloVida` (`ACTIVO` | `EN_PROCESO_DE_BAJA` | `ARCHIVADO`, default `ACTIVO` para compatibilidad con documentos existentes) y `bajaId` (referencia opcional).
  * Subcolección / colección `bajas_flota/{bajaId}` aislada por `idEmpresa`: almacena `vehiculoId`, `patente`, `motivo` (`VENTA` | `PERDIDA_TOTAL` | `RETIRO`), `fechaEntrega`, `odometroEntrega`, `checklist[]`, `dossierPdfUrl` y `cerradoPor`/`cerradoAt`.

---



## 6. Lecciones Críticas de Producción (Memoria Técnica Inamovible)

1. **Límite de 1.000 expresiones en `firestore.rules`:** Evaluar `userData()` o `request.resource.data.diff(resource.data).affectedKeys()` múltiples veces sobre documentos grandes (46+ claves en `viajes`) aborta con `PERMISSION_DENIED`. **Regla:** Usar siempre variables `let` (Rules v2) para calcular `userData()` y `diff().affectedKeys()` una sola vez por evaluación.
2. **Lecturas de existencia (`BatchGetDocuments` con `resource == null`):** Si el cliente ejecuta `.doc(id).get()` sobre un ID nuevo que aún no existe, evaluar `resource.data.idEmpresa` devuelve `403`. **Regla:** Separar `allow get` (permitiendo `resource == null` para usuarios activos) de `allow list` (manteniendo filtro estricto por empresa).
3. **Firebase Storage en Spark:** El proyecto `bitacora-tms` no tiene bucket de Firebase Storage inicializado. Desplegar reglas siempre con `firebase deploy --only firestore:rules` (no incluir `,storage` salvo que se active explícitamente).
4. **Compilación Android Release (R8):** Mantener `-dontwarn com.google.android.play.core.**` en `proguard-rules.pro`.
5. **Seguridad de credenciales:** `heirlog-tms-release.jks`, `clave_keystore_PRIVADO.txt`, `android/key.properties` y `serviceAccountKey.json` jamás deben entrar a Git.
6. **Presupuesto Spark y Batería:** Todo stream o consulta debe estar acotado por `idEmpresa`, paginado/limitado y sin reintentos en bucle. El GPS en cabina debe ejecutarse estrictamente durante jornada activa.


### Estándar Transversal (Cruce V1.2 / V1.5) — Respaldo de Pagos, Comprobantes Comprimidos y Filtros de Bandejas

**Propósito:** Preparar las bandejas de pago (**Viáticos, Remuneraciones, Liquidaciones, Tercerizados, Mantenimiento y Gastos**) para operar con decenas de trabajadores y proveedores simultáneos, garantizando trazabilidad financiera, prevención de pagos duplicados y respaldo bancario auditable sin disparar costos de almacenamiento ni lecturas en Firestore.

#### 1. Componente Transversal Único (`RegistrarPagoModal`)
En lugar de duplicar formularios por módulo, todo egreso registrado desde la Web utiliza un único modal reutilizable que guarda un bloque aditivo estándar de respaldo:

* **Campos estructurados en Firestore (compatibles con Spark):**
  * `estadoPago`: `PENDIENTE` | `PAGADO` | `ANULADO`
  * `fechaPago` (Timestamp del abono efectivo)
  * `metodoPago`: `TRANSFERENCIA` | `EFECTIVO` | `CAJA_CHICA` | `CHEQUE`
  * `bancoOrigen` (opcional en efectivo)
  * `numeroOperacion` (string normalizado, sin espacios sobrantes)
  * `pagadoPor` (`uid` / nombre) y `pagadoAt` (Timestamp de registro)
  * `observacionPago` (texto breve opcional)
  * **Campos de adjunto (habilitados en Etapa 2 / V1.5):** `comprobanteKey` (ruta en Cloudflare R2), `comprobanteMime`, `comprobanteSizeKb` y `comprobanteSubidoAt`.
* **Control anti-duplicados:** Antes de confirmar el pago, el sistema valida dentro del tenant (`idEmpresa`) si la combinación `bancoOrigen + numeroOperacion` ya fue registrada en otro egreso y levanta una alerta explícita para evitar dobles imputaciones o pagos repetidos.
* **Autogestión del beneficiario:** Una vez marcado como `PAGADO`, el conductor (en APK) o el tercerizado (en V1.2) puede ver el `numeroOperacion`, fecha de abono y descargar su comprobante (vía enlace temporal firmado en V1.5), eliminando consultas administrativas repetitivas.

#### 2. Política de Compresión y Almacenamiento en Cloudflare R2 (Etapa V1.5)
Todo comprobante pasa por optimización obligatoria en cliente (Web/APK) **antes** de subir a la nube:

* **Imágenes (pantallazos o fotos de transferencia):** Redimensión automática a un máximo de `1200 px` en su lado mayor + compresión a **WebP / JPEG (calidad 65–70%)**, reduciendo archivos de ~2–4 MB a **60–120 KB** con RUT, monto y número de operación 100% nítidos.
* **PDFs bancarios originales:** Se preservan en formato vectorial sin recodificar, exigiendo validación estricta de tipo MIME (`application/pdf`) y límite máximo de **500 KB**.
* **Proyección de capacidad:** A un promedio de ~100 KB por comprobante, el nivel gratuito de **Cloudflare R2 (10 GB / $0 egress)** cubre aproximadamente **100.000 comprobantes de pago** antes de generar costo.
* **Carga diferida permitida:** Si el administrador marca el pago en el momento para agilizar caja, la fila queda marcada con un indicador sutil (`Sin comprobante adjunto`) permitiendo subir el archivo al cierre del día.

#### 3. Estándar de Filtros y Totales en Bandejas de Pago
Todas las bandejas de egresos (comenzando por **Bandeja de Viáticos** y extendiéndose a **Liquidaciones** y **Tercerizados**) adoptan la misma barra de control:

* **Pestañas con contador:** `Pendientes` | `Pagados` | `Todos`.
* **Filtros combinables (sobre consulta acotada por empresa y rango para cuidar Spark):**
  * Selector de **Conductor / Proveedor**.
  * Selector de **Mes o Rango de fechas**.
  * Buscador rápido por nombre o **`N° de operación`**.
* **Cinta de totales en vivo:** Dos indicadores claros sobre el listado mostrando **Total por pagar ($)** y **Total pagado en el filtro ($)**.
* **Resumen de respaldo en cada fila:** Junto al chip `Pagado ✓`, línea secundaria compacta (`Transf. · Op. #XXXXXX · DD/MM`) + acceso a 1 clic al visor emergente del comprobante (o botón rápido de adjuntar).

#### 4. Despliegue Gradual en 2 Etapas (100% Aditivo)
* **Etapa 1 (V1.2 o bloque Web corto previo):** Se implementan filtros, cinta de totales y `RegistrarPagoModal` con los datos estructurados en Firestore (`metodoPago`, `bancoOrigen`, `fechaPago`, `numeroOperacion` + alerta anti-duplicados). Costo cero en Spark y sin depender de Storage.
* **Etapa 2 (V1.5 — Control Documental + Cloudflare R2):** Se enchufa el cargador con compresión automática al mismo `RegistrarPagoModal`, activando simultáneamente los comprobantes bancarios en Viáticos, Remuneraciones, Liquidaciones, Tercerizados y Mantenimiento.
#### 5. Modalidades Automáticas de Viáticos y Doble Conformidad en Efectivo

##### 5.1 Configuración de Modalidad (Exclusiva de Administrador)
Cada conductor define su régimen de cobro en `usuarios/{uid}` (campos 100% aditivos; default `MANUAL` para compatibilidad con usuarios existentes):

* **Modalidades permitidas:** `MANUAL` (selección libre por días en APK) | `SEMANAL` | `QUINCENAL` | `MENSUAL`.
* **Gobierno exclusivo `ADMIN` / `SUPER_ADMIN`:** Solo un administrador desde la Web puede activar o cambiar la modalidad de un conductor. El rol `CHOFER` tiene bloqueada la escritura de estos campos tanto en UI como en `firestore.rules`.
* **Vigencia desde el siguiente ciclo:** Todo cambio se agenda en `modalidadViaticoPendiente` + `modalidadVigenteDesde` (inicio del próximo período). El ciclo en curso termina con la regla anterior para evitar días huérfanos o traslapes.
* **Auditoría obligatoria:** Cada habilitación o cambio registra un evento inmutable en `auditoria` con `idUsuario` (admin que ejecutó el cambio), modalidad anterior, modalidad nueva, fecha de vigencia y timestamp exacto.

##### 5.2 Generación Automática sin Costo de Servidor (Spark-Ready)
* Al cerrarse la fecha de corte configurada por la empresa (ej. domingo 23:59 para semanal, día 15 y fin de mes para quincenal, último día del mes para mensual), el primer acceso posterior —ya sea desde la Web del administrador o desde la APK del chofer— consolida automáticamente el período cerrado en estado `PENDIENTE_PAGO`.
* **Idempotencia anti-duplicados:** El documento se crea con ID determinista (`auto_{idEmpresa}_{idChofer}_{YYYYMMDD_inicio}_{YYYYMMDD_fin}`), imposibilitando generar dos cobros por el mismo período incluso ante accesos simultáneos.
* **Filtro de períodos sin movimiento:** Si el saldo devengado del ciclo es `$0` (licencia, vacaciones o sin ruta), no se genera solicitud para mantener limpia la Bandeja de Viáticos.

##### 5.3 Doble Candado de Seguridad (Bloqueo Total de Selección Manual)
Cuando `modalidadViatico != 'MANUAL'`:
1. **Capa UI (APK Conductor):** Se oculta y desmonta completamente el selector/calendario de fechas y el botón de envío manual. La vista se transforma en un **Panel de Consulta en Tiempo Real** que muestra:
   * Modalidad activa (`Automático Semanal / Quincenal / Mensual`),
   * Monto acumulado del período actual y días computados,
   * Fecha exacta del próximo corte automático,
   * Historial de pagos con `N° de operación` y acceso al comprobante.
2. **Capa Backend (`firestore.rules`):** Respetando el límite de 1.000 expresiones mediante variables `let`, la regla `viaticos.create` para `CHOFER` exige:
   * Si es rendición manual: `u.modalidadViatico == 'MANUAL'` (rechazo `403` automático si está en modalidad programada).
   * Si es consolidación automática de ciclo cerrado: solo permite creación con prefijo determinista `auto_` del período vencido correspondiente al propio `uid`, impidiendo rangos arbitrarios.

##### 5.4 Emisión Correlativa y Doble Conformidad para Pagos en Efectivo
Todo pago realizado en `EFECTIVO` exige respaldo auditable de entrega real:

* **Folio correlativo único por empresa:** Al registrar un pago en efectivo en `RegistrarPagoModal`, una transacción atómica sobre `contadores` asigna un número correlativo irrepetible (ej. `VE-2026-0042`) con fecha/hora, monto, período/días liquidados, RUT/nombre de pagador y receptor, y código de verificación (*hash*). El estado inicial queda en `ENTREGADO_POR_CONFIRMAR`.
* **Vía primaria — Confirmación Digital en APK:** El conductor recibe notificación inmediata en la app (*"Confirma recepción de $XX.XXX en efectivo — Folio VE-2026-0042"*). Al presionar **Confirmar Recepción** desde su sesión autenticada, el pago pasa a `CONFIRMADO_APK`, registra log inmutable en `auditoria` (`uid`, timestamp) y habilita el PDF con sello de confirmación digital.
* **Vía de contingencia — Confirmación Física (teléfono extraviado, sin batería o sin acceso):** El administrador puede cerrar el comprobante por vía física cumpliendo tres requisitos obligatorios:
  1. Emisión e impresión del **Vale de Caja** con el mismo folio correlativo (`VE-AAAA-NNNN`) y espacio para firma y RUT del receptor.
  2. Selección obligatoria de **motivo de contingencia** (ej. *Teléfono extraviado*, *Equipo sin acceso/averiado*, *Finiquito presencial*).
  3. Registro en estado `CONFIRMADO_FISICO` con huella en `auditoria` del administrador responsable y custodia del vale firmado (en **Etapa 2 / V1.5**, se adjunta además la foto comprimida del vale firmado en Cloudflare R2 sobre el mismo folio).