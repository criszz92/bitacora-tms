# Auditoría Total v2 — Fase 2: Contabilidad Chilena, Finanzas y Normativa Operativa

- **Proyecto:** Bitácora TMS (`d:\bitacora`)
- **Rama / Commit auditado:** `main` · `f18617c`
- **Fecha de auditoría:** 10 de diciembre de 2026
- **Modalidad:** **Solo lectura estricta** (cero modificaciones a código fuente, tests, reglas o scripts).
- **Especialidades aplicadas:**
  1. **Contador Auditor y Especialista Laboral Chileno:** SII (D.L. 825 IVA 19%, F29, PPM, Art. 27 reajuste UTM, IEPD Ley 19.764 y Ley 18.502 / D.S. 311, Ley 21.133 honorarios) y Código del Trabajo (Art. 25 bis + Ley 21.561 de 40 h, IMM Ley 21.830, Art. 41 viáticos, Art. 45 semana corrida, Art. 50 gratificación, Art. 54 liquidación, Reforma Previsional Ley 21.735, Mutual Ley 16.744 / D.S. 110).
  2. **Auditor Operativo de Transporte Pesado y Portuario en Chile:** MOP D.S. N° 158/1980 (pesos por eje y PBV), ISO 6346 (contenedores), conciliación portuaria Ziyu y telemetría/estanque digital (tracto km/L y Genset L/h).
- **Cobertura verificada (`F2-Cont` en `00_censo_archivos.md`):**
  - `lib/`: **118 / 118 archivos (100%)** → `89 [x]` auditados con lógica contable/financiera/normativa + `29 [N/A]` confirmados sin lógica contable/normativa tras revisión.
  - `functions/index.js`: **1 / 1 archivo (100%)** → `1 [x]`.
  - `test/`: **12 / 12 archivos (100%)** → `8 [x]` + `4 [N/A]`.
  - **Total Fase 2:** **131 archivos** leídos línea por línea.

---

## Vector 1 — Tributación Chilena, IVA 19%, IEPD Diésel, Peajes, F29 y Parseo CLP

### CNT-001 · [CRÍTICO] · (BUG DE FÓRMULA)
**Desaparición silenciosa de viajes despachados en F29, KPIs y remuneraciones por mezcla `Timestamp` vs `String` en `startDate`**
- **Ubicación exacta:** `lib/features/trips/data/repositories/trip_repository.dart:174`, `lib/features/admin/data/repositories/admin_repository.dart:60-68,160-168`, `lib/features/admin/domain/services/cierre_mensual_service.dart:500-509`, `lib/features/trips/domain/models/trip_model.dart:181`.
- **Qué hace el código hoy:** `TripModel.toMap()` serializa `startDate` como texto ISO-8601 (`"2026-12-05T08:00:00.000"`). Todas las consultas mensuales de KPIs, Nómina, Resumen Chofer y Cierre F29 filtran `.where('startDate', isGreaterThanOrEqualTo: "2026-12-01T00:00:00.000")` usando `String`. Sin embargo, cuando el chofer inicia un viaje programado desde Despacho Central, `iniciarViajeProgramado()` (`trip_repository.dart:174`) sobrescribe `'startDate': FieldValue.serverTimestamp()` (tipo nativo `Timestamp` en Firestore).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** En Cloud Firestore el orden de tipos separa completamente `Timestamp` de `String`: una consulta por rango de `String` **jamás retorna documentos cuyo campo es `Timestamp`**. Todo servicio prestado en el mes debe integrar la base de IVA Débito (Art. 20 D.L. 825), PPM (Art. 84 LIR) y remuneraciones devengadas.
- **Ejemplo numérico real:** Si una flota ejecuta **30 viajes despachados** en diciembre 2026 a `$350.000` neto cada uno (`$10.500.000` neto), los 30 documentos quedan con `startDate: Timestamp`. Al cerrar el mes:
  - Ingreso real devengado: `$10.500.000` neto · IVA Débito: `$1.995.000` · PPM (1,5%): `$157.500` · Comisión choferes (10%): `$1.050.000`.
  - Lo que calcula el sistema en F29 y Remuneraciones: **`$0`** en los 4 conceptos (subdeclaración de `$2.152.500` al SII y `$1.050.000` impagos a choferes).
- **Impacto en la vida real:** **Le pagas mal al chofer, pierdes control de cobranza y te arriesgas a una multa grave del SII** por subdeclaración masiva de IVA Débito y PPM (Art. 97 N°11 Código Tributario: multa 10% a 30% + reajuste IPC + interés penal 1,5% mensual).
- **Corrección exacta recomendada:** Unificar el tipo de `startDate` en toda la colección `viajes` (preferiblemente `Timestamp` nativo con migración histórica, o `String` ISO-8601 UTC consistente en `iniciarViajeProgramado()` mientras se migra). Prohibir mezclar `FieldValue.serverTimestamp()` con queries de `String`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-002 · [CRÍTICO] · (BUG DE FÓRMULA)
**Viajes `Cancelado`, `Borrador`, `Programado` y `En Ruta` tributan IVA Débito 19%, PPM y generan comisiones/viáticos**
- **Ubicación exacta:** `lib/features/trips/domain/models/trip_model.dart:57`, `lib/core/utils/chilean_financial_calculator.dart:21,53,157,249,574`, `lib/core/utils/tms_backbone.dart:208-211,247,260`, `lib/features/admin/domain/services/cierre_mensual_service.dart:539-541`, `lib/features/admin/presentation/views/dispatch_central_view.dart:1324`.
- **Qué hace el código hoy:** `TripModel.isOperativo` está definido como `tipoMovimiento == 'operativo'` (`trip_model.dart:57`) sin verificar `status`. Todo despacho creado desde Despacho Central nace con `tipoMovimiento = 'operativo'` y `status = 'Programado'`; si se anula mediante `anularDespacho()`, cambia a `status = 'Cancelado'` pero conserva `tipoMovimiento == 'operativo'`. Tanto `calculateCompanySummary()`, `resolveTripCommission()`, `calculateTripsViaticos()` como `calculateRouteProfitability()` solo revisan `trip.isOperativo`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Un servicio anulado (`Cancelado`) o aún no prestado (`Borrador` / `Programado`) **no devenga ingreso ni hecho gravado con IVA** (Art. 9 letra a) D.L. 825), no genera base de PPM ni comisión/viático laboral.
- **Ejemplo numérico real:** Se anulan 4 despachos programados de `$450.000` neto cada uno (`$1.800.000` neto) y quedan 2 viajes `'Programado'` para enero por `$900.000` neto:
  - Total fantasma incluido en F29: `$2.700.000` neto → pagas **`$513.000` de IVA Débito** y **`$40.500` de PPM** inexistentes (`$553.500` regalados en caja fiscal).
  - Además pagas **`$270.000` en comisiones** (10%) y **`$60.000` en viáticos** por viajes que jamás se hicieron.
- **Impacto en la vida real:** **Pierdes plata pagando impuestos sobre ventas que nunca ocurrieron y pagándole comisiones/viáticos al chofer por viajes cancelados.**
- **Corrección exacta recomendada:** Crear un getter estricto `bool get isRealizadoOperativo => isOperativo && const {'Finalizado', 'Liquidada', 'Facturada', 'Pagada'}.contains(status);` y usarlo obligatoriamente en F29, P&L, comisiones, viáticos, reportes y rentabilidad de rutas.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-003 · [CRÍTICO] · (BRECHA LEGAL)
**Boletas de compraventa, Sueldos y Arriendos exentos generan 19% de IVA Crédito Fiscal ilegal; Seguros afectos a IVA se marcan exentos**
- **Ubicación exacta:** `lib/features/trips/presentation/screens/expense_form_screen.dart:96,411,444-455`, `lib/features/trips/domain/models/expense_model.dart:108-110`, `lib/features/admin/data/repositories/admin_repository.dart:261-262,510`, `lib/features/admin/domain/models/recurring_expense_model.dart:6-7`, `lib/features/admin/presentation/widgets/config_admin_view.dart:328`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:922,930,1547,1592`, `lib/features/admin/domain/models/incidencia_model.dart:18`.
- **Qué hace el código hoy:**
  1. En cabina (`expense_form_screen.dart:444-455`), el switch tributario dice literalmente `"Factura / Boleta Afecta a IVA (19%) — El sistema separará el neto y recuperará el IVA crédito"`.
  2. `convertIncidenciaToExpense` (`admin_repository.dart:510`) hardcodea `isExento: false` aunque `incidencia_model.dart:18` admite `"factura o boleta"`.
  3. En gastos fijos (`config_admin_view.dart:328`, `admin_repository.dart:261-262`) y edición (`kpi_dashboard_view.dart:922,1547`), `'Sueldo'` y `'Arriendo'` quedan con `isExento: false` → el sistema extrae `/ 1.19` y suma 19% de IVA Crédito Fiscal sobre remuneraciones y arriendos de patio/oficina sin amoblar (y duplica remuneraciones ya calculadas en `totalCostosPersonal`).
  4. En contraste, `'Seguro'` se fuerza a `isExento: true` por defecto (`expense_model.dart:109`, `expense_form_screen.dart:96`, `admin_repository.dart:262`, `kpi_dashboard_view.dart:930`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):**
  - **Art. 23 N°1 y Art. 25 D.L. 825:** Solo las **Facturas Electrónicas** con IVA recargado separadamente dan derecho a Crédito Fiscal. **Las Boletas NUNCA otorgan IVA Crédito ni recuperación IEPD.**
  - **Remuneraciones (`Sueldo`):** No son hecho gravado con IVA (0% crédito fiscal).
  - **Arriendo de inmuebles sin amoblar (`Arriendo`):** Exento de IVA (Art. 12 letra E N°11 D.L. 825).
  - **Seguros de flota, camiones y carga nacional (`Seguro`):** **Afectos a IVA 19%** (D.L. 825; solo seguros de vida/previsionales o transporte internacional son exentos).
- **Ejemplo numérico real:** En un mes una pyme registra:
  - `$400.000` en compras chicas con **boleta** + `$800.000` arriendo patio sin amoblar + `$1.200.000` de `'Sueldo'` en gasto fijo = `$2.400.000` → el sistema fabrica **`$383.193` de IVA Crédito Fiscal ILEGAL** (`2.400.000 - 2.400.000/1.19`).
  - Paralelamente paga `$1.190.000` bruto en póliza de **Seguro de camiones** (factura afecta: `$1.000.000` neto + `$190.000` IVA) → el sistema lo marca exento y **pierde `$190.000` de IVA Crédito legítimo** cada mes (`$2.280.000/año`).
- **Impacto en la vida real:** **Te arriesgas a una fiscalización y liquidación del SII con multa + intereses por rebajar IVA crédito con boletas, sueldos y arriendos**, y al mismo tiempo **pierdes plata todos los meses regalando el IVA de tus seguros de flota**.
- **Corrección exacta recomendada:** Agregar `tipoDocumento` obligatorio (`'FACTURA_AFECTA' | 'FACTURA_EXENTA' | 'BOLETA' | 'COMPROBANTE_PEAJE' | 'BOLETA_HONORARIOS' | 'SIN_DOC'`), bloquear `ivaCredito > 0` salvo `'FACTURA_AFECTA'`, agregar `isExento` explícito a `RecurringExpenseModel`, cambiar default de `'Seguro'` a afecto (si viene con factura) y prohibir registrar `'Sueldo'` como gasto afecto a IVA.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-004 · [CRÍTICO] · (BRECHA LEGAL)
**Tramos legales de recuperación IEPD Ley 19.764 mal parametrizados (`50%` en vez de `70%`, falta `52,5%`, tope `6.000 UF` erróneo e imposible fijar `0%`)**
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/config_admin_view.dart:524-543`, `lib/features/admin/domain/models/company_config_model.dart:23,57,130`, `lib/features/admin/presentation/providers/admin_provider.dart:512-514`, `lib/core/utils/chilean_financial_calculator.dart:287-289,434-436,687-691`.
- **Qué hace el código hoy:** `config_admin_view.dart:525-543` solo permite seleccionar tres valores: `80% (≤ 2.400 UF)`, **`50% (2.401 a 6.000 UF)`** y **`31% (> 6.000 UF)`**. Además, si `porcentajeRecuperacionIepd <= 0`, tanto `admin_provider.dart:512-514` como `chilean_financial_calculator.dart:287-289,689-691` lo sobreescriben silenciosamente con **`0.80` (80%)**, imposibilitando configurar `0%` (ej. flotas de furgones/camionetas con PBV < 3.860 kg). El comentario de `chilean_financial_calculator.dart:687` incluso confunde UF con *"ventas en UTM"*.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Conforme al **Art. 2° de la Ley N° 19.764** (y modificaciones Ley 20.658 / prórrogas vigentes), la escala por ingresos anuales del giro en **UF** del año calendario anterior tiene **4 tramos**:
  1. Ventas ≤ `2.400 UF`: **80%**
  2. Ventas > `2.400 UF` y ≤ `6.000 UF`: **70%** (no 50%)
  3. Ventas > `6.000 UF` y ≤ `15.000 UF` (ampliado transitoriamente hasta `20.000 UF` según prórroga legislativa): **52,5%**
  4. Ventas superiores al límite anterior: **31%**
  5. Vehículos PBV < `3.860 kg` o sin giro transporte carga: **0%**.
- **Ejemplo numérico real:** Una empresa mediana de 4 camiones que factura `10.000 UF/año` (~`$385 millones`) y consume `8.000 L/mes` de diésel (UTM = `$69.500`, IEPD base = `1,5 × 69.500 / 1.000 = $104,25/L` → IEPD mensual = `$834.000`):
  - En el sistema se ve forzada a elegir `31% (> 6.000 UF)` → recupera `$258.540/mes`.
  - Por Ley 19.764 le corresponde `52,5%` → debería recuperar **`$437.850/mes`**.
  - **Diferencia perdida:** `$179.310/mes` = **`$2.151.720` al año** subestimados en F29 y cotizaciones (y para una pyme en tramo `2.401–6.000 UF`, pierde 20 puntos porcentuales: `$166.800/mes` = `$2.001.600/año`). Al revés, una flota de furgones `< 3.860 kg` queda forzada al `80%` ilegal (`+$667.200/mes` de crédito improcedente!).
- **Impacto en la vida real:** **Pierdes más de `$2.000.000` al año en crédito fiscal que el Estado te permite rebajar (o declaras crédito ilegal si tienes furgones `< 3.860 kg`).**
- **Corrección exacta recomendada:** Corregir el catálogo de tramos a `[0.0, 31.0, 52.5, 70.0, 80.0]` con umbrales exactos en **UF** (sin fallback forzado a `0.80` cuando el usuario configura `0.0`).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-005 · [CRÍTICO] · (BRECHA LEGAL)
**Confusión tributaria entre diésel de tractocamión (Ley 19.764) y diésel de equipo auxiliar/Genset (Art. 7° Ley 18.502 / D.S. 311), sin validar PBV ≥ 3.860 kg ni componente variable MEPCO**
- **Ubicación exacta:** `lib/core/utils/tms_backbone.dart:389-420`, `lib/core/utils/chilean_financial_calculator.dart:325-328`, `lib/features/trips/presentation/screens/expense_form_screen.dart:193-216`, `lib/features/trips/domain/models/expense_model.dart:18,30`.
- **Qué hace el código hoy:** `calculateExpenseTaxBreakdown()` aplica la misma fórmula `iepdTotal = lts * (1.5 * utmValue / 1000.0)` y `pctRecupIepd` (Ley 19.764) a **todo** gasto con `type == 'combustible' && !isExento`, sin revisar:
  1. Si `expense.destinoCombustible == 'AUXILIAR'` (Genset / Thermo King).
  2. Si el vehículo asociado es un camión con **PBV ≥ 3.860 kg** (en `VehicleSpecCatalog` existen `'Camioneta / Escolta'` y `'Furgón / Van Carga'` que suelen ser `< 3.860 kg`, e incluso consumen bencina).
  3. El **componente variable MEPCO** semanal del impuesto específico (y `expense_form_screen.dart` nunca muestra un campo para capturar `customIva` ni el IEPD exacto impreso en la factura).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):**
  - **Tractocamión / Camión carga PBV ≥ 3.860 kg (Ley 19.764):** Recupera solo el % del tramo UF (80% / 70% / 52,5% / 31%) y se declara en línea/código de transportistas del F29, con registro auxiliar de kilometraje por patente.
  - **Genset / Generador estacionario / motor auxiliar refrigeración no traccional (Art. 7° Ley 18.502 y D.S. 311/1986):** Régimen tributario separado que permite recuperar hasta el **100%** del IEPD (componente base + variable MEPCO) como crédito fiscal IVA, acreditando consumo no vial (horómetro y factura electrónica) en su línea correspondiente del F29.
  - **Camionetas / vehículos `< 3.860 kg` o gasolina:** **0% recuperación IEPD.**
- **Ejemplo numérico real:** Una empresa en tramo `31%` carga `1.000 L/mes` de diésel para Gensets de contenedores Reefer (UTM `$69.500`, IEPD base `$104,25/L` → `$104.250`) y `400 L/mes` de diésel para una camioneta escolta (`PBV 3.100 kg`, IEPD `$41.700`):
  - Sobre el Genset, el sistema recupera solo `31%` (`$32.318`) en vez del `100%` (`$104.250`) bajo Art. 7° Ley 18.502 → **pierde `$71.932/mes` (`$863.184/año`)** y lo mezcla en el código equivocado del F29.
  - Sobre la camioneta escolta (`< 3.860 kg`), recupera `$12.927/mes` indebidamente → **reparo seguro en fiscalización SII**.
  - Además, si en una semana el componente variable MEPCO es `+$0,30 UTM/m³` (`+$20,85/L`), en `10.000 L/mes` el IEPD real difiere en **`$208.500/mes`** y el IVA Crédito queda sobreestimado en `$33.290/mes`.
- **Impacto en la vida real:** **Descuadras tu F29 frente al Registro de Compras del SII, pierdes crédito fiscal legal de tus Gensets y te arriesgas a rechazo de crédito en camionetas `< 3.860 kg`.**
- **Corrección exacta recomendada:** Separar explícitamente en `calculateExpenseTaxBreakdown()` el régimen por vehículo/destino (`CAMION_PBV_GE_3860` → Ley 19.764; `AUXILIAR_GENSET` → Art. 7° Ley 18.502 / D.S. 311; `MENOR_3860_O_BENCINA` → 0%) y permitir ingresar `iepdFactura` y `customIva` exactos desde la factura electrónica (o DTE XML).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-006 · [CRÍTICO] · (BUG DE FÓRMULA)
**Parseo monetario chileno roto: puntos de miles (`150.000` → `$150`, `1.200.000` → `$0`) y coma decimal (`10,58` → `null`) en formularios críticos**
- **Ubicación exacta:** `lib/core/utils/number_utils.dart:4-15,36-49`, `lib/features/trips/presentation/screens/expense_form_screen.dart:126,629`, `lib/features/admin/presentation/widgets/conductores_view.dart:942-947`, `lib/features/admin/presentation/screens/cotizador_screen.dart:80-87,1017,1034`, `lib/features/admin/presentation/widgets/config_admin_view.dart:195-206`, `lib/features/driver/presentation/widgets/end_trip_dialog.dart:420`, `lib/features/admin/presentation/widgets/viaticos_admin_view.dart:461,479`, `lib/features/admin/presentation/views/dispatch_central_view.dart:2645-2647`, `lib/features/admin/presentation/widgets/flota_admin_view.dart:1295,2286`, `lib/features/admin/presentation/widgets/mantenimiento_admin_view.dart:501,596,832`, `lib/features/admin/presentation/widgets/fuel_performance_view.dart:1180-1191`, `lib/features/admin/presentation/widgets/csv_importer_dialog.dart:479`.
- **Qué hace el código hoy:**
  1. `NumberUtils.tryParseDouble()` (`number_utils.dart:4-15`) elimina signos negativos (`[^0-9.,]`), cambia `,` por `.` y pasa el string directo a `double.tryParse`. Con `DecimalTextInputFormatter`, el usuario chileno escribe `"150.000"` → se guarda **`150.0` pesos** (error 1.000×); si escribe `"1.200.000"` → devuelve **`null` (`$0`)**; si ingresa `"-5000"` → lo convierte en **`+5000`**.
  2. En `conductores_view.dart:942-947` (`sueldoBase`, `viaticoLocal`, `viaticoLargo`, `tasaAFP`, `tasaSalud`), `end_trip_dialog.dart:420` (peaje manual), `flota_admin_view.dart:1295,2286` y `mantenimiento_admin_view.dart:501,596,832`, se usa `double.tryParse` crudo: `"600.000"` se guarda como **`$600`**, `"10,58"` (tasa AFP) devuelve `null` y borra la tasa.
  3. En `config_admin_view.dart:196-199`, usar coma decimal chilena (`"1,54"`, `"3,48"`, `"8,5"`) devuelve `null` y **resetea silenciosamente** la comisión global a **`10.0%`** (cuando el default del modelo es `0.0%`!).
  4. En sentido opuesto, `dispatch_central_view.dart:2645,2647` y `config_admin_view.dart:202` eliminan **todos** los `.` sobre campos que admiten decimales (`kmEst`, `dieselPrice`): `"120.5"` km se vuelve **`1.205` km** y `"950.5"` $/L se vuelve **`$9.505`/L**!
  5. En `viaticos_admin_view.dart:461,479`, `"1.200"` km se parsea como **`1.2` km**, degradando un viático largo (`$10.000`) a local (`$6.500`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** En Chile (`es_CL`), el separador de miles en montos CLP es el punto (`.`), el peso chileno no tiene centavos (entero) y el separador decimal en tasas/litros/km es la coma (`,`). Toda entrada monetaria CLP debe parsear enteros con separador de miles de forma unívoca, y los decimales deben validarse explícitamente sin silenciosos `?? 0.0` ni reseteos a defaults.
- **Ejemplo numérico real:** Un chofer carga diésel por `$185.000` y escribe `"185.000"` en `expense_form_screen.dart:629`:
  - Valor real pagado: `$185.000` bruto (IVA Crédito ~$26.250).
  - Valor guardado en Firestore: **`$185`** (error de **`$184.815`** en una sola carga!).
  - En `conductores_view.dart:942`, el admin edita sueldo a `"750.000"` → queda guardado **`$750`** mensuales.
- **Impacto en la vida real:** **Pierdes plata, descuadras tu F29, cotizas a pérdida y le pagas sueldos ridículos o nulos al chofer por escribir un punto de miles normal en Chile.**
- **Corrección exacta recomendada:** Crear dos utilitarios estrictos y testeados en `NumberUtils`: `parseClpInt(String)` (rechaza negativos salvo bandera explícita, soporta `$` y puntos de miles chilenos, jamás devuelve `150` por `"150.000"`) y `parseClDecimal(String)` (maneja `,` decimal y valida ambigüedad con miles). Reemplazar todos los `double.tryParse` directos del proyecto.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-007 · [ALTO] · (BRECHA LEGAL)
**Remanente de IVA Crédito Fiscal arrastrado en pesos nominales sin reajuste mensual por UTM (Art. 27 D.L. 825) y con 3 bugs de arrastre intermensual**
- **Ubicación exacta:** `lib/features/admin/domain/services/cierre_mensual_service.dart:533,560,585`, `lib/core/utils/chilean_financial_calculator.dart:348-360`, `lib/features/admin/presentation/providers/admin_provider.dart:298,313,318-326,397-401,596-604`, `lib/features/admin/domain/models/company_config_model.dart:165`, `lib/features/admin/presentation/widgets/config_admin_view.dart:207`.
- **Qué hace el código hoy:**
  1. `cierre_mensual_service.dart:585` arrastra `remanenteArrastre = nuevoRemanente` en pesos nominales planos sin convertir a UTM.
  2. `admin_provider.dart:318-320`: si se consulta un mes **anterior** a `periodoInicioRemanente`, devuelve igual `config.remanenteCreditoFiscalAcumulado` (aplica un crédito de compra de camión a meses previos a la compra).
  3. `admin_provider.dart:324-326` vs `:397-401`: `unclosedCarryoverProvider` retrocede hasta 6 meses, mientras `threeMonthsWindowProvider` no retrocede (F29 distinto entre Dashboard e Informes) y trunca créditos que tarden >6 meses en consumirse (muy común al comprar un tractocamión).
  4. `admin_provider.dart:596-604`: `trendProvider` no pasa `customRemanenteAnterior` en meses sin cierre, reaplicando el remanente inicial en cada mes del gráfico.
  5. `company_config_model.dart:165` + `config_admin_view.dart:207`: hace imposible borrar `periodoInicioRemanente` una vez configurado y no valida formato `YYYY-MM`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** **Art. 27 del D.L. 825 (F29 Código 504):** El remanente de crédito fiscal de un mes debe dividirse por la UTM del mes en que corresponde pagar el impuesto (mes siguiente al período tributario) para quedar expresado en UTM (con 2 decimales), y en el período siguiente se reconvierte a pesos multiplicándolo por la UTM del mes de declaración correspondiente.
- **Ejemplo numérico real:** Una empresa compra un tractocamión en octubre 2026 y genera un remanente de `$19.000.000` (con UTM nov-2026 = `$69.500` → `273,38 UTM`). Si en 6 meses la UTM sube 2,5% a `$71.238`:
  - Remanente reajustado legal SII: `273,38 × $71.238 = $19.475.044`.
  - Remanente nominal del sistema: `$19.000.000`.
  - **Diferencia de caja fiscal perdida y descuadre directo con F29 SII:** **`$475.044`**.
- **Impacto en la vida real:** **Tu borrador F29 nunca coincide exactamente con el del contador ni con la propuesta SII, y subestimas tu saldo a favor tras comprar camiones.**
- **Corrección exacta recomendada:** Almacenar `remanenteUtm` (2 decimales) en `CierreMensualModel`, reajustar por `utmMesDeclaracion / utmMesOrigen` en cada eslabón de la cascada, devolver `$0` si `monthKey < periodoInicioRemanente` y eliminar el tope arbitrario de 6 meses.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-008 · [ALTO] · (BUG DE FÓRMULA)
**Cierres mensuales no inmutables y contaminación retroactiva de nómina/tasas al recalcular meses pasados**
- **Ubicación exacta:** `lib/features/admin/domain/services/cierre_mensual_service.dart:486-589`, `lib/features/admin/data/repositories/admin_repository.dart:72-94,213-220,246-291,490-529`, `lib/features/trips/data/repositories/trip_repository.dart:581-816`, `lib/features/admin/presentation/widgets/config_admin_view.dart:228`.
- **Qué hace el código hoy:**
  1. No existe estado `cerrado/bloqueado` para períodos ya declarados al SII: cualquier edición histórica reescribe silenciosamente `cierres_mensuales/{idEmpresa}_{YYYY-MM}` (y la cola pendiente vive en `SharedPreferences` local, desincronizándose entre dispositivos).
  2. Al recalcular meses pasados (`cierre_mensual_service.dart:516-520,549-558`), consulta la lista **ACTUAL** de `usuarios` (sueldos y choferes vigentes hoy) y la `config` **ACTUAL** (`sueldoMinimo`, `tasaPPM`, `tasaSIS`, `tasaMutual`, `porcentajeRecuperacionIepd`).
  3. Múltiples mutaciones financieras históricas **NO disparan recálculo**: `convertIncidenciaToExpense` (`admin_repository.dart:490-529`), `editarDespachoEnVivo` (`trip_repository.dart:581-733`), `anularDespacho` (`:737-756`), `registrarRelevoViaje` (`:759-816`), cambios de mes al editar fecha en `saveTrip`/`saveExpense`/`updateTripMap` (solo recalculan el mes nuevo, dejan corrupto el mes antiguo), y cambios de tasas en `config_admin_view.dart:228`.
  4. `applyRecurringExpenses` (`admin_repository.dart:246-291`) no valida idempotencia en una transacción (doble clic duplica todos los gastos fijos del mes) y estampa el día `15` aunque el comentario dice primer día del mes.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Los períodos contables y tributarios cerrados (F29 declarado) deben ser **inmutables** (solo ajustables mediante reapertura auditada o nota de crédito/rectificatoria) y cada mes histórico debe preservar el snapshot de nómina y tasas vigentes en ese mes.
- **Ejemplo numérico real:** En diciembre 2026 contratas 2 choferes nuevos (`$950.000` costo empresa c/u = `$1.900.000/mes`). Al corregir un gasto de junio 2026, el recálculo en cascada corre sobre junio–noviembre cargando **`$1.900.000/mes`** de choferes que no existían entonces → distorsiona la utilidad histórica del semestre en **`-$11.400.000`**.
- **Impacto en la vida real:** **Tus balances e informes históricos se deforman solos cada vez que contratas un chofer o subes un sueldo, destruyendo la trazabilidad ante el contador o inversionistas.**
- **Corrección exacta recomendada:** Agregar bandera `locked: true` con `lockedAt`/`lockedBy` en `CierreMensualModel` que bloquee ediciones sobre meses declarados (salvo reapertura explícita con log), guardar snapshots mensuales de nómina/config y mover la cola de recálculo a Cloud Functions/Firestore transaccional.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-009 · [ALTO] · (BUG DE FÓRMULA)
**Doble criterio de costo neto del diésel: `_netPricePerLiter` divide total surtidor por `1.19` sin descontar IEPD, y el cotizador rebaja Ley 19.764 sobre un neto sin IEPD**
- **Ubicación exacta:** `lib/core/utils/tms_backbone.dart:177-188,389-420`, `lib/core/utils/chilean_financial_calculator.dart:655-657,692,703`.
- **Qué hace el código hoy:**
  1. `TmsBackbone.calculateExpenseTaxBreakdown()` (`tms_backbone.dart:391-405`) separa correctamente el IEPD antes de dividir por `1.19` (`baseBrutaAfecta = amount - iepdTotal; neto = baseBrutaAfecta / 1.19`).
  2. Sin embargo, `TmsBackbone._netPricePerLiter()` (`tms_backbone.dart:185`, usado para resolver el precio neto vigente del diésel en la app) hace `netAmount = e.amount / 1.19` **SIN restar el IEPD antes de dividir por `1.19`**.
  3. En el Cotizador (`chilean_financial_calculator.dart:655-657,692,703`), `combustibleNeto = litros * precioDieselNeto`, calcula `combustibleBruto = combustibleNeto * 1.19` (ignorando el IEPD en el precio surtidor) y luego calcula `costoEfectivoCombustible = combustibleNeto - recuperacionLey19764`, restando la recuperación de IEPD de un monto neto que nunca incluyó el IEPD completo!
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Conforme al **Art. 15 D.L. 825**, el Impuesto Específico al Petróleo Diésel (IEPD) **NO forma parte de la base imponible del IVA**. En surtidor: `Precio Bruto = Precio Base Neto × 1,19 + IEPD`. Por tanto, el costo operacional real por litro tras recuperación Ley 19.764 es `Precio Base Neto + IEPD × (1 - %Recuperación)`.
- **Ejemplo numérico real:** Carga de `500 L` a `$1.050/L` bruto (`$525.000` total; UTM `$69.500` → IEPD base `$104,25/L` = `$52.125`):
  - **Cálculo legal SII:** Base afecta bruta = `$525.000 - $52.125 = $472.875` → **Neto = `$397.374`** (`$794,75/L`), **IVA Crédito = `$75.501`**. Con recuperación 80% (`$41.700`), costo real = `$397.374 + $10.425 = $407.799` (`$815,60/L`).
  - **`_netPricePerLiter`:** `$525.000 / 1,19 / 500 = $882,35/L` (infla el neto en **`+$87,60/L`**, sobreestimando IVA en `$8.322` por carga).
  - **Cotizador con `$794,75/L` neto:** Resta `$41.700` directo al neto → calcula costo efectivo **`$355.674`** (`$711,35/L`, subestimando el costo real en **`-$52.125`**, o **`-$104,25/L`**!).
- **Impacto en la vida real:** **Cotizas viajes creyendo que el diésel te cuesta `$104/L` menos de lo real (`$52.125` menos en un estanque de 500 L), cobrando tarifas demasiado bajas al cliente.**
- **Corrección exacta recomendada:** Unificar `_netPricePerLiter` para delegar en `calculateExpenseTaxBreakdown()` (recibiendo `utmValue`), y corregir el cotizador para modelar explícitamente `Precio Base Neto + IEPD no recuperable` (o recibir Precio Bruto Surtidor y descomponerlo con la misma fórmula SII).
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada` *(urgente para pricing sano)*

---

### CNT-010 · [ALTO] · (BRECHA LEGAL)
**100% de los fletes gravados con 19% IVA sin soporte para transporte internacional exento (Art. 12 E N°2 D.L. 825), sin retención de honorarios (15,25%/16%) y sin desglose IVA en cargos accesorios TAG**
- **Ubicación exacta:** `lib/core/utils/chilean_financial_calculator.dart:259,660`, `lib/features/admin/domain/services/cotizacion_pdf_service.dart:44`, `lib/core/utils/tms_backbone.dart:378-387`, `lib/features/driver/presentation/widgets/end_trip_dialog.dart:988-1001`.
- **Qué hace el código hoy:**
  1. `ivaDebito = totalIngresosNetos * 0.19` (`chilean_financial_calculator.dart:259`) y `cotizacion_pdf_service.dart:44` asumen que el 100% de fletes, `extraCostos` y `sobreEstadia` son afectos a IVA 19%. No existe campo `isExentoIva` en `TripModel` ni en `CotizacionModel`.
  2. No existe soporte para **Boletas de Honorarios** ni su retención mensual obligatoria en F29 (Cód. 151 — 15,25% en 2026 / 16,0% en 2027 según Ley 21.133).
  3. En Peajes/TAG: `tms_backbone.dart:378` (`if (expense.isExento || typeLower == 'peaje')`) fuerza `ivaCredito = 0.0` (correcto para el tránsito puro de peaje/TAG en Chile, que no es hecho gravado con IVA según SII), pero ignora `customIva > 0` cuando la factura mensual de concesionaria incluye cargos accesorios afectos a IVA (arriendo de dispositivo TAG o cobranza); además `end_trip_dialog.dart:988-1001` crea gastos `'Peaje'` sin pasar `isExento: true` (quedan `isExento: false` en Firestore, contradiciendo al motor de cálculo).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** El transporte de carga nacional está afecto a 19% IVA, pero el **transporte internacional de carga (Art. 12 letra E N°2 D.L. 825)** está **exento de IVA** (y cuando coexisten ingresos afectos y exentos aplica proporcionalidad de IVA crédito, Art. 23 N°3 D.L. 825). Las retenciones de honorarios son obligación mensual del F29. En TAG, el tránsito es no gravado (0% IVA) y los servicios accesorios facturados con IVA sí otorgan crédito fiscal.
- **Ejemplo numérico real:** Una empresa que realiza 5 fletes internacionales a Argentina de `$2.500.000` c/u (`$12.500.000` exentos) y paga `$1.000.000` bruto en boleta de honorarios al contador/prevencionista (retención 2026 = 15,25%):
  - El sistema le cobra **`$2.375.000` de IVA Débito inexistente** sobre fletes exentos.
  - Omite declarar **`$152.500` de retención de honorarios** (o `$160.000` en 2027) en el borrador F29.
- **Impacto en la vida real:** **Cobras mal al cliente en cotizaciones internacionales y presentas un borrador F29 incompleto (falta retención de honorarios) con riesgo de multa SII por retención no enterada.**
- **Corrección exacta recomendada:** Agregar `afectoIva` (default `true`) a viajes y cotizaciones, añadir tipo de gasto `'Honorarios'` con retención parametrizable por año (`15.25%` 2026 / `16.0%` 2027) sumada al F29, fijar `isExento: true` al crear peajes en `end_trip_dialog.dart`, y respetar `customIva > 0` cuando una factura TAG tenga cargos afectos.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada` *(bloqueante si el cliente hace transporte internacional o contrata a honorarios)*

---

### CNT-011 · [MEDIO] · (BUG DE FÓRMULA)
**Truncamiento `.toInt()`, separador decimal de punto en CSV `es_CL`, formato `-$0` y ausencia de redondeo entero CLP por línea**
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/monthly_report_exporter.dart:327-365`, `lib/features/admin/presentation/screens/cotizador_screen.dart:1079-1087`, `lib/core/utils/file_downloader.dart:5-19`.
- **Qué hace el código hoy:**
  1. `monthly_report_exporter.dart:327-339` trunca los 13 totales del CSV usando `.toInt()` (ej. `19999.9` → `19999`), mientras el PDF usa `NumberFormat('#,##0', 'es_CL')` (redondeo `.round()` → `20000`).
  2. Las filas de rutas y viajes del CSV (`:346,354,363`) interpolan `double` con punto decimal (`150000.0`, `14.5`) dentro de un archivo delimitado por `;` pensado para Excel `es_CL` (sin BOM UTF-8 en `file_downloader.dart:5-19`, usando `Printing.sharePdf` para CSV y sin escape contra fórmulas `=`, `+`, `-`, `@`).
  3. `cotizador_screen.dart:1079-1087` evalúa `amount < 0` antes de redondear a 0 decimales, imprimiendo `-$0` para valores en `(-0.5, 0)`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** El SII y PreviRed operan en pesos chilenos enteros redondeados al peso más cercano (`.round()`); los totales del CSV y PDF deben coincidir al peso, y un CSV `es_CL` debe llevar BOM UTF-8 y coma decimal (o enteros CLP).
- **Ejemplo numérico real:** Si `ivaDebito = 1.999.999,6` y `ivaCredito = 999.999,7`, PDF muestra `$2.000.000` y `$1.000.000` (diferencia `$1.000.000`), mientras CSV trunca a `1999999` y `999999` (descuadre por truncamiento) y Excel `es_CL` convierte `"150000.0"` en texto no sumable por `=SUMA()`.
- **Impacto en la vida real:** **Descuadres de `$1–$100` entre PDF y Excel y planillas que el contador no puede sumar sin limpiar manualmente.**
- **Corrección exacta recomendada:** Usar `.round()` en todos los totales CLP, emitir enteros sin `.0` (y coma decimal para porcentajes/km) con BOM `\uFEFF`, escapar `;` y prefijos de fórmula (`=+-@`), y corregir `_fmt` evaluando el signo tras `round()`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 2 — Remuneraciones, Comisiones y Código del Trabajo (Chile)

### CNT-012 · [CRÍTICO] · (BRECHA LEGAL)
**Subdeclaración previsional habilitada en UI: `baseImponible == 'Sueldo Base'` excluye comisiones y gratificación, y toggles permiten apagar cotizaciones obligatorias**
- **Ubicación exacta:** `lib/core/utils/chilean_financial_calculator.dart:68-89,170-209`, `lib/features/admin/presentation/widgets/conductores_view.dart:565-572,853-893`, `lib/features/auth/domain/models/user_model.dart:21-25`.
- **Qué hace el código hoy:** La ficha del chofer permite elegir `'Imponer Sobre: Sueldo Base'` (`conductores_view.dart:853-860`), lo que en `chilean_financial_calculator.dart:68-70,170-172` excluye por completo **comisiones y gratificación legal** del cálculo de AFP, Salud, Seguro de Cesantía, SIS y Mutual. Además, los checkboxes `configuracionPagos` (`:885-893`) permiten desmarcar libremente AFP, Salud, AFC, SIS, Mutual y Gratificación sin causal legal.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Conforme a los **Art. 41 y 42 del Código del Trabajo** y **Art. 14 del D.L. 3.500**, el sueldo base, las comisiones y la gratificación legal son **siempre remuneración imponible** (hasta los topes imponibles en UF). Las cotizaciones obligatorias no son renunciables ni desactivables arbitrariamente (salvo excepciones tipificadas por ley, ej. trabajador pensionado exento de AFP/AFC). Subdeclarar genera nulidad del despido (**Ley Bustos**, Art. 162 CT).
- **Ejemplo numérico real:** Chofer con Sueldo Base `$553.553`, Comisiones `$450.000` y Gratificación `$219.115` (`Total Imponible = $1.222.668`):
  - Si se selecciona `'Sueldo Base'`, impone solo por `$553.553` → deja fuera **`$669.115`** de base imponible cada mes!
  - Cotizaciones subdeclaradas por chofer/mes: AFP (10,58%): `$70.792`, Salud (7%): `$46.838`, AFC (3% total): `$20.073`, SIS/Reforma (3,5%): `$23.419`, Mutual (3,48%): `$23.285` → **`$184.407/mes` de deuda previsional por chofer** (`$2.212.884/año` + multas DT 10 a 60 UTM + reajustes e intereses PreviRed).
- **Impacto en la vida real:** **Te expones a multas gravísimas de la Dirección del Trabajo, demandas laborales y nulidad de despido (Ley Bustos: seguir pagando sueldos aunque el chofer ya esté despedido).**
- **Corrección exacta recomendada:** Eliminar la opción `'Imponer Sobre: Sueldo Base'` (la base imponible legal siempre es `Total Imponible` con tope UF), retirar toggles libres de cotizaciones obligatorias y reemplazarlos por causales legales documentadas (ej. `esPensionadoVejez`, `exentoCotizacionAFP`).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-013 · [CRÍTICO] · (BUG DE FÓRMULA)
**Paridad rota Web ↔ APK en comisiones y relevos: Web paga 100% al Conductor B y `$0` al A; cierre sin snapshot deja `$0` a ambos; ediciones desincronizan comisión**
- **Ubicación exacta:** `lib/features/trips/data/repositories/trip_repository.dart:430-475,759-803`, `lib/core/utils/chilean_financial_calculator.dart:21-37,52-56,155-160,663`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:65-82,95,117-121,266-298,1101`, `lib/features/admin/presentation/views/dispatch_central_view.dart:2890-2931`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:1502-1511`, `lib/features/admin/presentation/widgets/remuneraciones_view.dart:86`.
- **Qué hace el código hoy:**
  1. **Relevo roto Web vs APK:** Al registrar un relevo, `trip_repository.dart:798` sobrescribe `idChofer = conductorBId`. En **Web**, `ChileanFinancialCalculator` (`:53,157`) solo filtra `trip.idChofer == driver.uid` y **nunca lee `tramosRelevo`** → Conductor B cobra **100%** y Conductor A cobra **`$0`**. En **APK**, `monthly_summary_screen.dart:271-292` sí lee `tramosRelevo` → chofer y admin ven montos distintos!
  2. **Relevo en `$0` para ambos:** Si el viaje no tenía `comisionMontoCalculado` estampado (todo viaje manual de `TripFormScreen`), `_commitTripClosure` (`trip_repository.dart:443,457,469`) calcula `comisionTotal = 0.0` y guarda `comisionProporcional: 0.0` en ambos tramos; luego la APK (`:282-284`) toma ese `0.0` como explícito y paga **`$0` a ambos choferes**.
  3. **Relevo > 100% y doble KM/viático:** Si `kmTramoA > totalKm`, `trip_repository.dart:455` divide `kmTramoA / totalKm > 1.0` (paga >100%); si `totalKm <= 0` (`:430`), el bloque no corre y el tramo B queda abierto. Además `monthly_summary_screen.dart:95,117-118` suma 100% de `totalKm` y 100% del viático a ambos choferes.
  4. **Cascada incompleta y ediciones desincronizadas:** Ni `monthly_summary_screen.dart:276,293` ni `chilean_financial_calculator.dart:54,158` pasan `tramoComisionFija` (si no hubo snapshot, la tarifa fija del tramo jamás aplica). En `dispatch_central_view.dart:2898-2931`, editar en vivo sobreescribe una comisión `'fijo_tramo'` con porcentaje; en `kpi_dashboard_view.dart:1502-1511`, editar `value`/`extraCostos`/`sobreEstadia` NO actualiza `comisionMontoCalculado` ni `tarifaFlete`; en `calculateTripQuote` (`:663`), el Cotizador ignora `sin_comision` y `porcentaje_personalizado`; en `monthly_summary_screen.dart:119-121`, `facturacionPorCliente` omite `extraCostos`/`sobreEstadia` y `:1101` imprime el `%` global en WhatsApp aunque el chofer tenga otro esquema.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Un único motor determinístico compartido entre Web y APK debe asignar exactamente el 100% de la comisión entre los conductores participantes (prorrateo exacto sumando `1.00`) y reflejar cualquier ajuste tarifario autorizado.
- **Ejemplo numérico real:** Flete de `$600.000` neto (comisión 10% = `$60.000`), recorrido de `400 km`: Chofer A hace `240 km` (60%) y Chofer B hace `160 km` (40%):
  - **Pago justo:** Chofer A = `$36.000`, Chofer B = `$24.000` (Total `$60.000`).
  - **Liquidación Web (`remuneraciones_view`):** Chofer A = **`$0`** (`-$36.000`), Chofer B = **`$60.000`** (`+$36.000`).
  - **APK sin snapshot:** Chofer A = **`$0`**, Chofer B = **`$0`**.
  - **Si `kmTramoA = 300` y cierre registra `totalKm = 250`:** Chofer A queda con `300/250 = 120%` → **`$72.000`**!
- **Impacto en la vida real:** **Le pagas mal a los dos choferes en cada relevo, generas reclamos directos al comparar la APK con la liquidación y pierdes plata por pagos sobre 100% o comisiones congeladas obsoletas.**
- **Corrección exacta recomendada:** Centralizar la distribución de comisiones y relevos en `ChileanFinancialCalculator.resolveDriverTripShare(trip, driver, config)` (usado idénticamente por Web, APK y Cierre Mensual), normalizar `proporcionKm` contra `sum(tramosKm)` (nunca > 1.0), calcular comisión antes de prorratear si falta snapshot y recalcular `comisionMontoCalculado` al editar tarifas/extras.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-014 · [CRÍTICO] · (BRECHA LEGAL)
**Brecha legal masiva en liquidación de sueldo: omite Semana Corrida (Art. 45 CT), Topes Imponibles UF, Impuesto Único 2ª Categoría (IUSC), Reforma Previsional Ley 21.735, Isapre UF, licencia médica y *gross-up* en Líquido Pactado**
- **Ubicación exacta:** `lib/core/utils/chilean_financial_calculator.dart:40-230`, `lib/features/admin/presentation/widgets/remuneraciones_view.dart:71-95`, `lib/core/utils/pdf_generator.dart:154-175`, `lib/features/admin/domain/models/company_config_model.dart:41-44`.
- **Qué hace el código hoy:** `calculateDriverPayslip()` y `calculateMonthlyEmployerCost()` solo calculan `Sueldo Base + Comisiones + Gratificación (25% tope 4,75 IMM/12)` menos `AFP + Salud (%) + AFC (0,6%)`. Omiten completamente:
  1. **Semana Corrida (Art. 45 CT):** Obligatoria cuando el chofer recibe sueldo base + comisiones variables diarias/por viaje.
  2. **Topes Imponibles en UF:** Aplica tasas sin techo (~89,9 UF para AFP/Salud/SIS/Mutual y ~135,1 UF para AFC en 2026); el sistema ni siquiera obtiene la UF.
  3. **Impuesto Único de Segunda Categoría (IUSC — Art. 43 N°1 LIR):** No retiene impuesto sobre rentas tributables `> 13,5 UTM` (~`$938.250`) ni lo lleva al F29 (Cód. 48).
  4. **Reforma Previsional Ley 21.735:** Omite la cotización adicional de cargo empleador (1% desde ago-2025 → **3,5%** desde ago-2026 absorbiendo SIS → escalonado 2027+).
  5. **Mutual subestimada 4×:** Default `tasaMutual = 0.90%` omite 0,03% Ley SANNA y 2,55% tasa adicional D.S. 110 de transporte de carga (tasa real estándar: **3,48%**).
  6. **Ausencias / Licencia médica (`estadoLaboral`):** `remuneraciones_view.dart:71-95` paga el 100% del sueldo base y leyes sociales a un chofer con 30 días de `licencia_medica` (que subsidia FONASA/ISAPRE).
  7. **Líquido Pactado (`empresaAsumeLeyes == true`) roto:** No ejecuta *gross-up* (Circular SII 53/1990 / DT); simplemente omite restar descuentos al trabajador, imprimiendo en el PDF (`pdf_generator.dart:154-175`) `Total Haberes` y `Total Descuentos > 0` pero `Líquido = Total Haberes` (contradicción matemática).
  8. **Faltan:** Horas extra (Art. 32 CT), tiempos de espera Art. 25 bis, planes Isapre en UF, Asignación Familiar, APV y días trabajados/finiquitos.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Una liquidación chilena válida (y su declaración PreviRed / LRE / F29) debe calcular semana corrida cuando aplica, respetar topes UF, retener IUSC según tabla mensual SII en UTM, enterar cotizaciones vigentes (Ley 21.735 + Mutual + SANNA) y prorratear días efectivamente trabajados.
- **Ejemplo numérico real:** Chofer indefinido con Sueldo Base `$553.553` + Comisiones `$800.000` + Gratificación `$219.115` (`Imponible = $1.572.668`, 22 días hábiles, 4 domingos + 1 feriado = 5 días):
  - **Semana Corrida omitida (Art. 45 CT):** `($800.000 / 22) × 5 = $181.818` de haber imponible no pagado al chofer (demanda laboral casi garantizada ante DT!).
  - **IUSC omitido (UTM `$69.500`):** Renta tributable `≈ $1.287.000` (> `13,5 UTM = $938.250`) → retención IUSC ≈ **`$13.950/mes`** no declarada en F29.
  - **Costo empleador subestimado (Mutual `0.90%` vs `3.48%` + Ley 21.735 `3.5%` vs SIS `1.49%`):** Diferencia de `4,59%` sobre `$1.572.668` = **`$72.185/mes` por chofer** (`$866.220/año` por chofer; `$8,66 millones/año` en una flota de 10 camiones!).
- **Impacto en la vida real:** **Subestimas en casi `$75.000/mes` el costo real de cada chofer, te expones a demandas millonarias por Semana Corrida y licencias mal liquidadas, y omites Impuesto Único en tu F29.**
- **Corrección exacta recomendada:** Si el módulo se mantiene como *estimador gerencial* antes de integrarlo con un motor de nómina chileno completo, etiquetarlo visiblemente como **`ESTIMACIÓN GERENCIAL — NO REEMPLAZA LIQUIDACIÓN PREVIRED/LRE`** y, para pasar a nómina oficial, implementar tabla IUSC en UTM, topes UF, Semana Corrida, Ley 21.735, tasa Mutual 3,48%, días trabajados/licencia y *gross-up* algebraico.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante` *(salvo que se reclasifique explícitamente como "Estimador de Costo Laboral" y se deshabilite la emisión de PDF con título de Liquidación Legal)*

---

### CNT-015 · [CRÍTICO] · (BUG DE FÓRMULA)
**Doble pago de viáticos por rango ±1 día en consultas y por sumarlos nuevamente al Sueldo Líquido cuando ya fueron pagados en el mes**
- **Ubicación exacta:** `lib/features/trips/data/repositories/trip_repository.dart:319-322`, `lib/features/admin/data/repositories/admin_repository.dart:330-333`, `lib/features/admin/presentation/widgets/remuneraciones_view.dart:77-91,185-188`, `lib/features/driver/presentation/screens/viaticos_request_screen.dart:60-83`, `lib/features/admin/presentation/widgets/viaticos_admin_view.dart:208-216,374-395`.
- **Qué hace el código hoy:**
  1. **Bug off-by-one (`±1 día`):** Tanto `TripRepository.getTripsByDateRange` (`:319-322`) como `AdminRepository.getTripsForViatico` (`:330-333`) filtran `t.startDate.isAfter(start.subtract(Duration(days: 1))) && t.startDate.isBefore(end.add(Duration(days: 1)))`. Como `start` viene en `00:00:00`, `start - 1 día` es `00:00:00` del día **anterior** → captura TODOS los viajes del día previo (de `00:00:01` a `23:59:59`)!
  2. **Doble pago en liquidación de sueldo:** `remuneraciones_view.dart:77-90` suma los viáticos cuyo estado es `'pagado'` (ya transferidos al chofer durante el mes vía `viaticos_admin_view.dart`) y los pasa como `viaticosYaPagados` a `calculateDriverPayslip`, el cual **los suma a `Total Haberes` y a `Sueldo Líquido` (`"A Pago"`, `:187`) SIN restar una línea `"Anticipo / Viáticos Ya Pagados"`**.
  3. **Pago silencioso en `$0` y sin snapshot:** `viaticos_request_screen.dart:74-83` guarda `ViaticoModel` con `montoTotal: null`. Luego, en `viaticos_admin_view.dart:374-395`, si falla la consulta de viajes o `config == null`, el `catch` solo hace `debugPrint` y **igualmente marca el viático como `'pagado'` con `$0`**!
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Cada día/viaje puede devengar viático (Art. 41 inc. 2° CT, no imponible) **una sola vez**. Si un viático ya fue pagado como adelanto/rendición semanal y se informa en la liquidación mensual para respaldo, debe aparecer simultáneamente como haber no imponible (`+$X`) y como descuento por anticipo ya transferido (`-$X`) para no volver a transferir el dinero.
- **Ejemplo numérico real:** Chofer rinde del `01/12` al `04/12` (incluye viaje largo del `04/12` por `$10.000`). Luego rinde del `05/12` al `10/12`:
  - La app no acusa traslape, pero `getTripsForViatico(05/12, 10/12)` usa `start - 1 día = 04/12 00:00:00` → **vuelve a incluir el `04/12` y paga `$10.000` por segunda vez**.
  - A fin de mes acumuló `$180.000` en viáticos ya pagados semanalmente. Al emitir su liquidación en `remuneraciones_view.dart`, el sistema suma esos `$180.000` al `Sueldo Líquido a Pago` → **le pagas `$180.000` por tercera/segunda vez**!
- **Impacto en la vida real:** **Pierdes plata pagando doble los viáticos en cada cambio de semana y volviéndolos a pagar enteros a fin de mes en la liquidación de sueldo.**
- **Corrección exacta recomendada:** Corregir el filtro de fechas a `!t.startDate.isBefore(DateUtils.dateOnly(start)) && t.startDate.isBefore(DateUtils.dateOnly(end).add(Duration(days: 1)))` (o `DateTime(end.year, end.month, end.day + 1)`), guardar el `montoTotal` congelado al rendir, abortar `markViaticoPaid` si hay excepción, y agregar la línea `(-) Viáticos ya pagados en el mes` en `calculateDriverPayslip`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-016 · [CRÍTICO] · (BRECHA LEGAL)
**Retro-viajes creados por el chofer entran inmediatamente en `'Finalizado'` a comisiones, viáticos e impuestos F29 sin aprobación, sin auditoría y sin alerta antifraude**
- **Ubicación exacta:** `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:98-121,331-346,563`, `lib/features/trips/data/repositories/trip_repository.dart:346-359`.
- **Qué hace el código hoy:** Cualquier chofer puede abrir `RetroTripFormScreen` y crear un viaje con fecha hasta 30 días atrás directamente con `status: 'Finalizado'`, `tipoMovimiento: 'operativo'`, `idJornada: 'RETROACTIVO'`, `value` digitado libremente por el chofer, sin exigir guía, sin exigir contenedor (`:563`), sin pasar por `RouteTariffBaselineService` (antifraude) y sin registrar log en `auditoria` (`trip_repository.dart:346-359`). Además, en `_buildVehicleSelector` (`:331-346`), si el chofer escribe la patente sin pulsar el menú desplegable, el viaje se guarda con `vehicleId: ""`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Todo documento retroactivo que genera ingreso tributable (F29), facturación y remuneración variable requiere segregación de funciones (flujo `Pendiente de Aprobación` por administrador antes de impactar contabilidad y sueldos) y bloqueo sobre meses cerrados.
- **Ejemplo numérico real:** Un chofer crea 2 retro-viajes ficticios o duplicados por `$500.000` c/u (`$1.000.000` neto) con fecha de hace 15 días:
  - Sin revisión de nadie, su comisión sube **`+$100.000`**, sus viáticos **`+$20.000`**, y el F29 de la empresa sube **`+$190.000` en IVA Débito + `$15.000` en PPM**.
- **Impacto en la vida real:** **Riesgo directo de fraude interno, sobrepago de sueldos e impuestos declarados sobre viajes no verificados.**
- **Corrección exacta recomendada:** Guardar retro-viajes con `status: 'Pendiente_Aprobacion'` (excluido de F29/comisiones/viáticos hasta que un `ADMIN` lo apruebe), registrar obligatoriamente en `auditoria`, bloquear fechas de meses cerrados y corregir el binding del `Autocomplete` de patente.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-017 · [ALTO] · (BRECHA LEGAL)
**Control incompleto de Art. 25 bis CT y Ley 21.561 (40 horas): omite tiempos de espera (88 h / 1,5 IMM), conducción continua 5 h / descanso 2 h, descanso diario 8 h/24 h y se rompe al superar 150 jornadas**
- **Ubicación exacta:** `lib/features/admin/domain/services/dispatch_availability_service.dart:151-274`, `lib/features/admin/presentation/views/dispatch_central_view.dart:1408-1417`, `lib/features/admin/presentation/widgets/config_admin_view.dart:52,760-783`.
- **Qué hace el código hoy:**
  1. `dispatch_availability_service.dart` suma la duración bruta de las jornadas (`endTime - startTime`) contra un tope de `180 h` mensuales y verifica días continuos, pero **NO separa tiempos de espera** (tope 88 h/mes y remuneración mínima proporcional a 1,5 IMM), **NO controla conducción continua máxima de 5 h** ni descanso posterior mínimo de **2 h** (o 24 min/hora conducida), **NO controla descanso ininterrumpido de 8 h dentro de cada 24 h**, **NO valida mínimo 2 domingos libres/mes (Art. 38 CT)** ni los **6 días de descanso anual adicional** exigidos por Ley 21.561 cuando se opta por jornada de 180 h mensuales.
  2. La consulta en `dispatch_central_view.dart:1408-1417` hace `.collection('jornadas').where('idEmpresa', ...).limit(150)` **SIN `.orderBy('startTime', descending: true)`** → apenas la empresa supera 150 jornadas acumuladas (~1 mes con 6 camiones), las jornadas actuales dejan de aparecer y el motor cree que todos los choferes tienen **`0 horas` trabajadas**!
  3. Un turno que cruza fin de mes (`:200-204`) imputa el 100% de sus horas al mes de inicio; un turno nocturno (`22:00 → 06:00`) se cuenta como **2 días consecutivos** (`:228-232`); un chofer con `estadoLaboral != 'activo'` pero sin fechas `ausenciaDesde/Hasta` **no es bloqueado** (`:166-168`); y el cumplimiento estricto viene desactivado por defecto (`exigirArt25BisEstricto = false`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** **Art. 25 bis Código del Trabajo (mod. Ley 21.561):** Jornada ordinaria promedio 40 h semanales o 180 h mensuales (+ 6 días descanso anual adicional, distribuida en ≥ 21 días/mes); tiempos de espera separados máx. 88 h/mes pagados mínimo a proporción de 1,5 IMM; máx. 5 h conducción continua + 2 h descanso; mín. 8 h descanso ininterrumpido cada 24 h.
- **Ejemplo numérico real:** Empresa con 8 choferes operando 3 meses (>500 jornadas en Firestore). Chofer lleva `178 h` en el mes y `6 h` conduciendo hoy sin pausa:
  - Por `.limit(150)` sin `orderBy`, `DispatchAvailabilityService` recibe jornadas antiguas → reporta **`0 / 180 h (Disponible)`** y despacha un viaje de 7 horas.
  - Multa Dirección del Trabajo por exceder jornada Art. 25 bis / conducción continua: **10 a 60 UTM por trabajador** (`$695.000` a `$4.170.000` por infracción) + responsabilidad civil/penal en caso de accidente por fatiga.
- **Impacto en la vida real:** **Te arriesgas a multas millonarias de la Inspección del Trabajo y a despachar choferes fatigados creyendo que el sistema controla el Art. 25 bis.**
- **Corrección exacta recomendada:** Agregar filtro por rango del mes + `orderBy('startTime', descending: true)` en la query de jornadas, modelar estados diferenciados (`CONDUCCION` / `ESPERA` / `DESCANSO`), validar 5 h continuas y 8 h/24 h, y bloquear siempre cuando `estadoLaboral != 'activo'`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante` *(si se comercializa como "Cumplimiento Art. 25 bis")*

---

### CNT-018 · [ALTO] · (BUG DE FÓRMULA)
**Bugs de cambio de hora en Chile (DST), turnos nocturnos, corte de mes, calendario de feriados incompleto (falta 19-sep-2027 y 2028+) y bucle infinito si `endDate < startDate`**
- **Ubicación exacta:** `lib/core/utils/chilean_holidays.dart:5-59`, `lib/features/driver/presentation/widgets/viaticos_calendar_picker_modal.dart:112-119`, `lib/features/driver/presentation/screens/viaticos_request_screen.dart:185`, `lib/core/utils/tms_backbone.dart:261`, `lib/core/utils/chilean_financial_calculator.dart:467-476,549-558`, `lib/features/admin/presentation/widgets/monthly_reports_view.dart:697-698,808-818`.
- **Qué hace el código hoy:**
  1. **Feriados (`chilean_holidays.dart:5-59`):** Lista estática que cubre solo `2025–2027` (**0 feriados en 2028+**), **omite `'2027-09-19'` (Día de las Glorias del Ejército — feriado legal irrenunciable!)**, omite feriados eleccionarios y no distingue feriados irrenunciables (Art. 2° Ley 19.973).
  2. **DST Chile (`America/Santiago`, día de 23 horas en septiembre):** `viaticos_calendar_picker_modal.dart:115` avanza `cur = cur.add(Duration(days: 1))` (+24 h exactas) pasando de `00:00` a `01:00`, haciendo que `!cur.isAfter(end)` aborte 1 día antes y **omita validar superposición en el último día**; `viaticos_request_screen.dart:185` trunca `duration.inDays` mostrando 1 día menos.
  3. **Turnos nocturnos y pernoctación:** `TmsBackbone.calculateTripsViaticos` (`:261`) agrupa por fecha calendario de `startDate` (no por `idJornada` ni `endDate`): un turno nocturno con viaje a las 22:30 y otro a las 02:00 paga **2 viáticos** en 1 sola jornada; a la inversa, un viaje largo que dura 3 días (pernoctación) paga **solo 1 viático**.
  4. **Corte de mes (cut-off):** Viajes se imputan al mes de `startDate` (devengado inicio), mientras `remuneraciones_view.dart:80-81` imputa viáticos por `fechaPago ?? creadoEn` (caja), `monthly_reports_view.dart:697-698` resta `1 segundo` capturando registros del mes previo, y `:808-818` atribuye todos los días de taller al mes de `i.fecha` (un camión detenido del 28/04 al 20/05 marca 0 días detenidos en mayo → 100% disponibilidad falsa).
  5. **Bucle infinito (`chilean_financial_calculator.dart:468-476,550-558`):** Si un viaje tiene `endDate < startDate`, `while (true)` suma días para siempre y congela la pestaña de Analytics / Informes / IA.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Toda aritmética de fechas calendario debe usar `DateTime(y, m, d + 1)` (inmune a DST), proteger `endDate < startDate`, calcular feriados fijos + Pascua (algoritmo computus) para cualquier año futuro e imputar ingresos/costos bajo un criterio consistente de corte mensual.
- **Ejemplo numérico real:**
  - En septiembre 2027, `ChileanHolidays.getDiasHabilesMes(2027, 9)` cuenta `19-sep` como día hábil y en 2028 cuenta `~15` feriados menos al año → distorsiona el KPI de disponibilidad de flota en `~5%`.
  - Un rango de viáticos `04/09/2026 → 06/09/2026` (cruce DST sábado 05/09, día de 23 h): `duration.inDays` da `1` (`"2 día(s)"` en vez de `3`) y el loop de superposición ignora el `06/09` permitiendo rendir ese día dos veces.
- **Impacto en la vida real:** **Errores silenciosos cada cambio de hora en Chile, viáticos mal devengados en turnos nocturnos/viajes multi-día, KPIs erróneos desde 2027–2028 y congelamiento de pantalla ante fechas invertidas.**
- **Corrección exacta recomendada:** Reemplazar `.add(Duration(days: 1))` por `DateTime(d.year, d.month, d.day + 1)`, calcular feriados dinámicamente (fijos + Viernes/Sábado Santo por algoritmo de Pascua + tabla de excepciones), agregar guarda `if (endD.isBefore(current)) break;`, e intersectar `[fechaIngresoTaller, fechaResolucion]` con `[mStart, mEnd]`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada` *(urgente antes de fin de 2027)*

---

### CNT-019 · [ALTO] · (FALTA DE ETIQUETA)
**Liquidación de sueldo PDF sin requisitos mínimos del Art. 54 CT (marca `'HEIRLOG-TMS'`, sin RUT empleador, AFC `0.6%` en Plazo Fijo, aritmética rota en Líquido Pactado) y ausente en APK**
- **Ubicación exacta:** `lib/core/utils/pdf_generator.dart:33-211`, `lib/features/trips/domain/services/pdf_service.dart:49,66-86`, `lib/features/driver/presentation/screens/monthly_summary_screen.dart:134-165`.
- **Qué hace el código hoy:**
  1. `pdf_generator.dart:33` hardcodea `'HEIRLOG-TMS'` como emisor y **omite Razón Social y RUT del empleador**, días trabajados, fecha de ingreso, nombre de AFP, institución de Salud y tasas aplicadas.
  2. `pdf_generator.dart:164` hardcodea el texto `'Seguro de Cesantía (0.6%)'` incluso cuando el contrato es `'Plazo Fijo'` (donde el trabajador paga `$0` / `0%`).
  3. Cuando `empresaAsumeLeyes == true`, el PDF muestra `Total Haberes = $1.200.000`, `Total Descuentos = $205.000` y al pie `LÍQUIDO A PAGAR = $1.200.000` sin explicar la diferencia aritmética.
  4. `pdf_service.dart:66-86` (Comprobante de Viáticos) imprime `Empresa ID: <uid_interno>` en vez de Razón Social/RUT, omite el RUT del chofer y no incluye línea de firma de recepción conforme.
  5. En la APK (`monthly_summary_screen.dart:134-165`), el chofer nunca ve su sueldo base, gratificación, descuentos ni líquido estimado.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** **Art. 54 inc. 3° Código del Trabajo:** El comprobante de remuneraciones debe indicar individualización completa del empleador (Razón Social y RUT) y trabajador (Nombre y RUT), período, días trabajados, detalle de haberes imponibles/no imponibles, detalle de descuentos legales con institución/tasa y alcance líquido aritméticamente consistente.
- **Ejemplo numérico real:** Un chofer a Plazo Fijo recibe un PDF emitido a nombre de `"HEIRLOG-TMS"` (no su empresa empleadora), sin RUT del empleador, listando `"Seguro de Cesantía (0.6%): $0"`, y si tiene líquido pactado ve `$1.200.000 - $205.000 = $1.200.000`.
- **Impacto en la vida real:** **No sirve como respaldo laboral ante la Inspección del Trabajo ni para vender el SaaS a terceros (sale con marca de otra empresa), y genera desconfianza en los choferes.**
- **Corrección exacta recomendada:** Leer Razón Social, RUT y logo desde `CompanyConfigModel`, incorporar los campos del Art. 54 CT (o estampar un banner claro `"BORRADOR / RESUMEN INTERNO — NO VÁLIDO COMO LIQUIDACIÓN LEGAL"` hasta completar motor previsional) y añadir firma/RUT al comprobante de viáticos.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-020 · [MEDIO] · (BUG DE FÓRMULA)
**Edición irrestricta de `totalKm` por el chofer en viajes ya liquidados/pagados, y viáticos `POR_VIAJE` mal etiquetados en APK y PDF**
- **Ubicación exacta:** `lib/features/driver/presentation/screens/monthly_summary_screen.dart:102-112,449-451,571-586,781-783,975-1069`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:3462-3570`, `lib/features/trips/domain/services/pdf_service.dart:131-172`.
- **Qué hace el código hoy:**
  1. El chofer puede editar `totalKm` de cualquier viaje desde `monthly_summary_screen.dart:975-1069` y `driver_dashboard_screen.dart:3462-3570` **aunque el viaje ya esté `'Liquidada'`, `'Facturada'`, `'Pagada'` o pertenezca a un mes cerrado**, sin ajustar `currentOdometer` ni `tramosRelevo`.
  2. En `monthly_summary_screen.dart:102-112,781-783`, cuando `config.tipoViatico == 'POR_VIAJE'`, las tarjetas visuales siguen aplicando la lógica de `POR_JORNADA` (solo el primer viaje del día muestra monto y los demás dicen `'En Jornada'`), contradiciendo el KPI total de arriba.
  3. En `pdf_service.dart:131,140-150,172` (modo `POR_JORNADA`), si el primer viaje del día es corto y el segundo es largo, la fila 1 imprime Tipo `'Local'` con el monto de viático `'Largo'` (`$10.000`) y la fila 2 imprime `'Largo'` con `'Incluido en Jornada'`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Los viajes liquidados/pagados o de períodos cerrados deben ser inmutables para el chofer; y el desglose fila a fila debe coincidir exactamente con el total mostrado.
- **Ejemplo numérico real:** Un chofer edita `totalKm` de un viaje ya cerrado de `88 km` a `105 km`: su viático pasa de `$6.500` a `$10.000` (`+$3.500`), cambia el mantenimiento teórico del camión (`+17 km × $49 = +$833`) y altera su Road Master Score, sin notificación ni aprobación admin.
- **Impacto en la vida real:** **Riesgo de manipulación posterior de kilómetros/viáticos y confusión constante al revisar comprobantes PDF con el chofer.**
- **Corrección exacta recomendada:** Bloquear edición de `totalKm` por chofer cuando `status != 'Finalizado'` o después de 24 h / viático rendido, y leer `perTrip` desde `TmsBackbone.calculateTripsViaticos` para renderizar tanto APK como PDF.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 3 — Consistencia de Rentabilidad entre los 8 Módulos

### CNT-021 · [CRÍTICO] · (BUG DE FÓRMULA)
**Contradicción aritmética en el Desglose Quirúrgico del Cotizador, fórmula circular de Tarifa Mínima Sugerida y campo `cpk` guardando ingreso por kilómetro**
- **Ubicación exacta:** `lib/features/admin/presentation/screens/cotizador_screen.dart:140,619,647-654`, `lib/core/utils/chilean_financial_calculator.dart:663,703-721`, `lib/features/admin/domain/models/cotizacion_model.dart:141,185`, `lib/features/admin/presentation/providers/cotizador_provider.dart:138,142,192-205`.
- **Qué hace el código hoy:**
  1. En `cotizador_screen.dart:647-654`, la tabla en pantalla imprime verticalmente:
     `= Resultado Operacional` / `(+) Crédito IVA combustible` / `(+) Recuperación Ley 19.764` / `(–) IVA Débito` / `---` / `= Margen Neto Real (al bolsillo)`.
     Sin embargo, `margenNetoReal` (`chilean_financial_calculator.dart:710`) **NO suma `creditoIvaCombustible` ni resta `ivaDebito`**: es solo `resultadoOperacional + recuperacionLey19764`. ¡La suma visual de las filas NO da el total impreso debajo de la línea!
  2. **Fórmula circular de `tarifaMinimaSugerida` (`:719-721`):** Calcula `costoTotalReal / (1 - margenObjetivo / 100)`. Pero `costoTotalReal` contiene `comision = tarifaPropuesta * pctComision`. Cuando `tarifaPropuesta` es `$0` (o distinta de la sugerida), la tarifa mínima sugerida **omite la comisión variable del chofer** (y tampoco incorpora la recuperación Ley 19.764 que sí usa `margenNetoReal`).
  3. **`cpk` invertido (`cotizador_screen.dart:140`, `cotizacion_model.dart:141,185`):** Guarda `r['tarifaPorKm']` (**ingreso/km**) dentro del campo llamado `cpk` (**costo/km**).
  4. `cotizador_provider.dart:192-205` nunca pasa `customUtmValue` (usa siempre `config.valorUTM = 65000` de 2024) y no limpia `precioDieselManual`/`margenManual` al vaciar el campo (`:138,142`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):**
  - El IVA es un impuesto de traslación (se recarga al cliente en la factura, no reduce el margen operacional neto); no debe mezclarse dentro del cuadro de resultado neto como si restara utilidad.
  - Con comisión variable `c` (ej. 10%) y margen objetivo sobre venta `m` (ej. 25%), la tarifa mínima exacta es: `Tarifa Mínima = Costos Sin Comisión / (1 - m - c)` (validando `m + c < 1`).
  - `CPK` debe almacenar estrictamente `costoOperativoEfectivo / kmTotal`.
- **Ejemplo numérico real:** Cotización con costos sin comisión = `$300.000`, comisión `10%`, margen objetivo `25%`, `tarifaPropuesta = $0`:
  - **Fórmula actual:** `comision = $0` → `tarifaMinimaSugerida = $300.000 / 0,75 = $400.000`. Si cobras `$400.000`, pagas `$40.000` de comisión → utilidad real = `$60.000` (**15% de margen**, 10 puntos por debajo del 25% prometido!).
  - **Fórmula matemática correcta:** `$300.000 / (1 - 0,25 - 0,10) = $300.000 / 0,65 = $461.538` (comisión `$46.154`, costo total `$346.154`, utilidad `$115.384` = **25,0% exacto**).
  - Además, en pantalla con `tarifa = $500.000`, `Resultado Operacional = $150.000`, `+Crédito IVA = $19.000`, `+Ley 19.764 = $8.000`, `-IVA Débito = -$95.000`: la suma de las filas da `$82.000`, pero debajo de la línea imprime **`= Margen Neto Real: $158.000`** (`$76.000` de descuadre visual frente al usuario!).
- **Impacto en la vida real:** **Cobras mal al cliente (10 puntos menos de margen real del que crees) y el cuadro financiero del cotizador no cuadra ni con una calculadora básica.**
- **Corrección exacta recomendada:** Separar visualmente `Flujo IVA (Informativo — Traslación)` fuera de la suma de `Margen Neto Real`, corregir `tarifaMinimaSugerida = costoEfectivoSinComision / (1 - margenObjetivo/100 - pctComisionEfectivo/100)` respetando `driver.tipoComision`, pasar la UTM vigente y guardar `costo/km` en `cpk`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-022 · [ALTO] · (BUG DE FÓRMULA)
**Filtrar por 1 vehículo en KPI Dashboard e Informes Mensuales carga el 100% de la nómina de toda la empresa y exporta toda la flota sin filtrar**
- **Ubicación exacta:** `lib/features/admin/presentation/providers/admin_provider.dart:480-489,499`, `lib/features/admin/presentation/widgets/monthly_reports_view.dart:208-244,285,744-755`.
- **Qué hace el código hoy:**
  1. Cuando el usuario selecciona 1 patente en `selectedVehicleProvider`, `financialSummaryProvider` (`admin_provider.dart:480-489`) y `_calculate3MonthsHistory` (`monthly_reports_view.dart:744-755`) filtran `monthlyTrips` y `directExpenses` por ese camión, pero pasan `allDrivers: choferes` (**TODOS los choferes de la empresa**) y `customRemanenteAnterior` completo de la empresa.
  2. Al exportar PDF o Excel desde `monthly_reports_view.dart:208-244` con filtro de camión activo, pasa `summary` filtrado pero entrega `monthlyTrips: trips`, `monthlyExpenses: expenses`, `vehicles: vehicles` e `incidencias: incidencias` **sin filtrar**.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Al evaluar rentabilidad por unidad de negocio (1 tractocamión), solo se debe imputar el costo laboral proporcional del/los choferes que operaron ese camión (por días o viajes), nunca la planilla completa de la empresa. Y un reporte filtrado debe filtrar todos sus anexos.
- **Ejemplo numérico real:** Flota de 5 camiones con 5 choferes (`$950.000` costo fijo c/u = `$4.750.000/mes`). El Camión `ABCD-12` facturó `$4.200.000` neto con `$1.800.000` en gastos netos:
  - **Rentabilidad real del camión:** `$4.200.000 - $1.800.000 - $950.000 = +$1.450.000` (`+34,5%`).
  - **Lo que muestra el Dashboard al filtrar `ABCD-12`:** `$4.200.000 - $1.800.000 - $4.750.000 = -$2.350.000` (**`-56,0%` de pérdida falsa!**).
- **Impacto en la vida real:** **Tomas decisiones equivocadas creyendo que todos tus camiones pierden plata cuando los miras uno por uno, y entregas PDFs inconsistentes.**
- **Corrección exacta recomendada:** Prorratear el costo fijo laboral por camión según los días/viajes efectivamente conducidos en esa unidad (o limitar `allDrivers` al chofer asignado + prorrateo) y aplicar el mismo filtro de vehículo a las listas pasadas al exportador PDF/CSV.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-023 · [ALTO] · (BUG DE FÓRMULA)
**Mezcla de Neto y Bruto en gráficos de tendencia, tablas históricas PDF y fondo de mantenimiento; `topClientsProvider` sobrescribe viajes sin cliente**
- **Ubicación exacta:** `lib/features/admin/presentation/providers/admin_provider.dart:535,584-586,608-610`, `lib/features/admin/presentation/widgets/monthly_report_exporter.dart:173-181`, `lib/core/utils/chilean_financial_calculator.dart:310,378`, `lib/features/admin/presentation/widgets/monthly_reports_view.dart:799,825`.
- **Qué hace el código hoy:**
  1. `trendProvider` (`admin_provider.dart:584-586,608-610`) y la tabla histórica del PDF (`monthly_report_exporter.dart:173-181`) grafican lado a lado `ingresosNetos` (**Neto**), `gastosBrutos` (**Bruto con IVA y sin personal**) y `resultadoOperacional` (**Neto con personal**). Así `Ingresos - Gastos ≠ Margen` en la misma vista.
  2. `calculateCompanySummary` (`chilean_financial_calculator.dart:310,378`) y `_calculateVehicleStats` (`monthly_reports_view.dart:799,825`) comparan `provisionMantenimientoTeorica` (calculada sobre reglas netas $/km) contra `totalGastosRealesMantenimiento += amount` (**BRUTO con 19% IVA**).
  3. `topClientsProvider` (`admin_provider.dart:535`) escribe `clientMap[t.client.isEmpty ? 'Sin cliente' : t.client] = (clientMap[t.client] ?? 0) + t.value`: cuando `t.client` está vacío, lee `clientMap['']` (`0`) y sobrescribe `'Sin cliente'` perdiendo los viajes previos; además no filtra `isOperativo`/vehículo y omite `extraCostos`/`sobreEstadia`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Todos los componentes de un Estado de Resultados, gráfico comparativo o fondo de mantenimiento deben expresarse en la **misma base tributaria** (Neto sin IVA para P&L económico; Bruto con IVA + F29 para Flujo de Caja).
- **Ejemplo numérico real:** Mes con `Ingresos Netos = $10.000.000`, `Gastos Netos = $5.000.000` (`Gastos Brutos = $5.950.000`), `Personal = $2.500.000`:
  - Gráfico muestra `Ingresos $10.000.000`, `Gastos $5.950.000` y `Margen $2.500.000` (el dueño resta `$10M - $5,95M = $4,05M` y no entiende dónde faltan `$1.550.000`).
  - Fondo de mantenimiento con provisión `$500.000` y taller `$595.000` bruto (`$500.000` neto + `$95.000` IVA): el sistema acusa déficit de **`-$95.000`** cuando en realidad está en equilibrio exacto (`$0`).
- **Impacto en la vida real:** **Descuadre constante entre gráficos y tablas que hace imposible confiar en el margen y en el fondo de mantenimiento.**
- **Corrección exacta recomendada:** Usar `gastosNetos + costosPersonal` en `TrendData.gastos` y tabla PDF (con etiqueta `'Costos Operacionales Netos'`), usar `tax.netoOperativo` para `totalGastosRealesMantenimiento`, y corregir la clave y filtros en `topClientsProvider`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### CNT-024 · [ALTO] · (BUG DE FÓRMULA)
**Crash garantizado al exportar PDF de Informes Mensuales por clave `'f29'` vs `'f29Empresa'` y desalineación de totales en CSV/PDF**
- **Ubicación exacta:** `lib/features/admin/presentation/widgets/monthly_report_exporter.dart:81,180,205,361-364`, `lib/features/admin/presentation/widgets/monthly_reports_view.dart:766`.
- **Qué hace el código hoy:**
  1. `monthly_reports_view.dart:766` construye cada fila de `history3Months` con la clave `'f29Empresa'`. Sin embargo, `monthly_report_exporter.dart:180` ejecuta `fmt.format(h['f29'])` → recibe `null` y lanza **`NoSuchMethodError` / crash en tiempo de ejecución** cada vez que se intenta generar el PDF mensual con historial!
  2. `monthly_report_exporter.dart:81` busca `summary['totalViajes']` (clave inexistente en `calculateCompanySummary`), cayendo siempre a `monthlyTrips.length` (incluyendo viajes no operativos/cancelados y sin filtro de camión).
  3. `monthly_report_exporter.dart:205` renderiza la Página 2 en un `pw.Page` único (no `pw.MultiPage`), fallando por desbordamiento apenas la flota tiene >6 camiones o >10 rutas/incidencias.
  4. `monthly_report_exporter.dart:361-364` exporta en el CSV todos los viajes sin filtrar `isOperativo` ni `status`, por lo que la suma de la columna de viajes del Excel no coincide con la `Facturación Neta Fletes` de la cabecera del mismo archivo.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Los exportables contables (PDF/Excel) deben funcionar sin crashes y garantizar cuadratura matemática exacta entre el resumen ejecutivo y el detalle analítico.
- **Ejemplo numérico real:** Mes con 25 viajes totales (20 finalizados operativos = `$7.000.000`, 3 retiros anticipados = `$0`, 2 cancelados = `$800.000`):
  - Al pulsar `"Exportar PDF"` → **crash inmediato** (`Null check / NoSuchMethodError` en `h['f29']`).
  - Al pulsar `"Exportar Excel/CSV"` → el detalle suma `$7.800.000` (25 filas) mientras los viajes realmente prestados son `$7.000.000` (20 filas).
- **Impacto en la vida real:** **El informe mensual PDF está literalmente roto en producción y el Excel no cuadra contra su propia carátula.**
- **Corrección exacta recomendada:** Corregir `h['f29Empresa'] ?? 0.0`, usar `pw.MultiPage` en el PDF, filtrar por `isRealizadoOperativo` y por vehículo activo tanto en el conteo de viajes como en el detalle CSV.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-025 · [MEDIO] · (FALTA DE ETIQUETA)
**Rentabilidades incompatibles entre Despacho Central, Analytics, KPI Dashboard y Asistente IA, sin advertir costos fijos excluidos ni fuente real**
- **Ubicación exacta:** `lib/features/admin/presentation/views/dispatch_central_view.dart:2645-2661`, `lib/features/admin/domain/services/ai_analytic_service.dart:103-110,148-154`, `lib/features/admin/presentation/widgets/analytics_view.dart:74-81`, `lib/features/admin/presentation/widgets/driver_efficiency_matrix_view.dart:31-38`, `lib/features/admin/presentation/widgets/kpi_dashboard_view.dart:1502-1511`.
- **Qué hace el código hoy:**
  1. `dispatch_central_view.dart:2651-2660` muestra un recuadro rotulado `"Margen Neto"` que **omite** viáticos, sueldo base + leyes sociales del chofer, gastos fijos de empresa, recuperación Ley 19.764 y PPM; además usa `rendimientoKmPorLitro` (ignorando `ultimoRendimientoReal`) y hardcodea `$49/km` de desgaste (ignorando `config.maintenanceRules`).
  2. `analytics_view.dart` y `ai_analytic_service.dart:103-110,148-154` consumen `RouteProfitability`, que a diferencia del P&L (`calculateCompanySummary`) **incluye provisión teórica de mantenimiento** (`tripKm * $/km`) pero **excluye gastos generales/administrativos de la empresa** (arriendo, seguros, GPS, contador) y usa `config.valorUTM` (en vez de `utmHistory[monthKey]`). El prompt enviado a Groq IA le presenta esos datos como si fueran la salud financiera completa de la flota, heredando viajes `Cancelado`/`Programado`.
  3. `monthly_reports_view.dart:542-543` etiqueta el margen de `RouteProfitability` como `'Margen Bruto'` / `'Costo Directo'` cuando en realidad ya incluye sueldo fijo del chofer y provisión de desgaste.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Cada indicador debe etiquetar con exactitud su alcance (`Margen de Contribución Directo`, `Margen Operacional de Ruta`, `Resultado Operacional Empresa`, `Flujo de Caja`) y compartir la misma base de costos netos.
- **Ejemplo numérico real:** Mismo viaje de `$400.000` neto (`300 km`):
  - **Despacho Central** muestra `"Margen Neto: $207.300 (51,8%)"` (omite `$43.000` de sueldo base prorrateado y `$10.000` viático).
  - **Cotizador** muestra `"Margen Neto Real: $162.300 (40,6%)"`.
  - **Analytics / IA** (con gastos prorrateados reales) muestra `"Margen Neto: $138.000 (34,5%)"`.
- **Impacto en la vida real:** **El dueño ve 3 márgenes distintos para el mismo viaje y la IA le da consejos estratégicos basados en cifras incompletas.**
- **Corrección exacta recomendada:** Renombrar el recuadro de Despacho Central a `"Margen de Contribución Estimado (sin sueldo fijo ni gastos grales.)"`, leer `TmsBackbone.resolveVehicleEfficiency` y `resolveMaintenanceCostPerKm`, unificar `utmHistory` en `calculateRouteProfitability` y advertir al prompt de IA qué costos están excluidos.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 4 — Liquidaciones, Correlativos, Conciliación Ziyu y Exportadores

### CNT-026 · [CRÍTICO] · (BUG DE FÓRMULA)
**Doble liquidación/facturación posible sobre viajes ya `'Facturada'`/`'Pagada'`, eliminación de liquidaciones facturadas sin Nota de Crédito y ausencia de correlativo atómico**
- **Ubicación exacta:** `lib/features/admin/data/repositories/admin_repository.dart:363-435`, `lib/features/admin/presentation/widgets/liquidaciones_admin_view.dart:484`, `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart:318`.
- **Qué hace el código hoy:**
  1. `createLiquidacion()` (`admin_repository.dart:363-391`) solo bloquea `if (data?['status'] == 'Liquidada')`. Si un viaje ya avanzó a **`'Facturada'`** o **`'Pagada'`** (o está `'Cancelado'`, `'En Ruta'`, `'Borrador'`), la transacción **lo vuelve a liquidar y sobreescribe su estado a `'Liquidada'`**! Tampoco valida `data?['idEmpresa'] == liq.idEmpresa` ni deduplica `tripIds`.
  2. `liquidaciones_admin_view.dart:484` permite eliminar cualquier liquidación con `liq.estado != 'pagada'`, lo que incluye liquidaciones ya **`'facturada'`** con folio SII (`nroFactura`), devolviendo los viajes a `'Finalizado'` (`admin_repository.dart:403`) sin exigir Nota de Crédito (DTE 61) y permitiendo **doble facturación** (y además disparando nuevamente `onTripFinished` en Cloud Functions!).
  3. A diferencia de Cotizaciones (que sí usa transacción sobre `contadores`), las Liquidaciones (`ziyu_conciliation_view.dart:318`) usan `DateTime.now().millisecondsSinceEpoch.toString()` como ID sin correlativo atómico (`LIQ-2026-001`): dos administradores en el mismo milisegundo se sobrescriben con `transaction.set()`.
  4. `markLiquidacionPaid` (`admin_repository.dart:433`) escribe `fechaPago` como `String` ISO mientras `LiquidacionModel.toMap()` escribe `Timestamp`; `linkFactura` no valida unicidad de `nroFactura`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Un viaje facturado o pagado jamás puede volver a liquidarse; anular una factura emitida exige Nota de Crédito Electrónica (DTE 61, Art. 57 D.L. 825) y jamás borrar el registro histórico; los folios internos deben ser correlativos atómicos sin colisiones ni huecos.
- **Ejemplo numérico real:** 10 viajes por `$3.500.000` neto ya tienen Factura N° `14137` (`status = 'Facturada'`). Alguien vuelve a conciliar el Excel Ziyu o elimina la liquidación facturada → se genera una segunda liquidación y se vuelve a facturar `$3.500.000` + `$665.000` IVA al mandante (o se paga `$665.000` IVA duplicado al SII).
- **Impacto en la vida real:** **Cobras doble al mandante (daño comercial grave con Medlog/clientes), pierdes trazabilidad de facturas SII y te descuadras con cobranza.**
- **Corrección exacta recomendada:** En `createLiquidacion`, exigir estrictamente `data?['status'] == 'Finalizado' && data?['liquidacionId'] == null && data?['idEmpresa'] == liq.idEmpresa`, asignar correlativo atómico en `contadores/liquidaciones_${idEmpresa}_$year` dentro de la misma transacción, y prohibir eliminar liquidaciones en estado `'facturada'` o `'pagada'` (requerir flujo `'anulada_con_nc'` con folio NC).
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-027 · [CRÍTICO] · (BUG DE FÓRMULA)
**Conciliación Ziyu rota: uploader oculto al inicio, `warningPlate` masivo por comparar patente vs `vehicleId`, columna `Valor Total` bruto sobreescribe `Neto`, ignora `Estado` Ziyu y vuelve positivas las notas de crédito**
- **Ubicación exacta:** `lib/features/admin/domain/services/ziyu_service.dart:127,302-327,360-366,409,413-478,520-527`, `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart:90,190,294-308,439,873,919-923`, `lib/features/admin/domain/models/ziyu_models.dart:48-62`.
- **Qué hace el código hoy:**
  1. **Uploader oculto al entrar (`ziyu_conciliation_view.dart:90` vs `:439`):** Al cargar pendientes, pasa `fileName: ''` (no `null`). El `build` pregunta `state.fileName == null && state.results != null`, que da `false` → **el botón para subir el archivo Ziyu desaparece** hasta pulsar "Nueva Conciliación".
  2. **`warningPlate` masivo y viajes descartados (`ziyu_service.dart:474-478,520-527`, `ziyu_conciliation_view.dart:190`):** Compara `ziyu.normalizedPlate` contra `trip.vehicleId` (que muchas veces guarda el ID de Firestore `'VEH-...'` en vez de la patente). Todo viaje con ID cae en `warningPlate`, `summarize()` ni siquiera cuenta `warningPlate`, y `_generarLiquidacion` (`:190`) **excluye `warningPlate`** sin UI para resolverlo.
  3. **Columna `Valor Total` (bruto) sobreescribe `Valor Neto` (`ziyu_service.dart:302-327`):** `_detectColumns()` itera columnas y sobrescribe `colMap['value']` con la **última** coincidencia (`valor`, `monto`, `neto`, `total`). Si el Excel Ziyu trae `Valor Neto` en col. J y `Valor Total (con IVA)` en col. L, toma la col. L (19% mayor), generando diferencias falsas en el 100% de las filas!
  4. **Ignora columna `Estado` de Ziyu y signos negativos (`ziyu_service.dart:360-366`):** No detecta ni filtra estados `'Rechazada'` o `'No aprobada'`, y al limpiar caracteres con `replaceAll(RegExp(r'[^0-9.,]'), '')` **borra el signo `-`**: un descuento o nota de crédito de `-$150.000` en Ziyu se suma como **`+$150.000`**!
  5. **Falsos positivos de emparejamiento (`ziyu_models.dart:48-62`, `ziyu_service.dart:409-465`):** No excluye viajes `Cancelado`/`Borrador`/`Programado`; `isSmartMatch` iguala solo por 5+ dígitos (`MSCU1234567 == HLXU1234567`), mutila la `'G'` inicial de contenedores reales (`GESU...` → `ESU...`), y hace match por substring (`12345` == `123456`). Cuando el mismo contenedor hace 2 viajes el mismo día, elige el de mayor valor sin cruzar fecha ni ruta. El regex PDF (`:127`) no detecta contenedores con guión (`MSMU383669-1`).
  6. **Liquidación ciega a `$0` y sin `extraCostos`/`sobreEstadia` (`ziyu_conciliation_view.dart:294-308`, `ziyu_service.dart:469-470`):** Si `ziyuRecord.value` vino `null`, liquida el viaje en **`$0`**; y `diferencia` compara contra `trip.value` ignorando `extraCostos` y `sobreEstadia`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** La conciliación mandante-transportista debe cruzar sobre base homogénea (Neto vs Neto), respetar estados aprobados, conservar signos negativos de notas de crédito, resolver patentes normalizadas vía catálogo de vehículos y exigir clave única (contenedor + fecha + ruta/OS) sin falsos positivos.
- **Ejemplo numérico real:** Archivo Ziyu con 20 viajes netos a `$300.000` (`$6.000.000`), 1 OS `'Rechazada'` de `$300.000` y 1 nota de crédito por multa de `-$120.000`, con columna `Total c/IVA`:
  - **Neto real a facturar:** `$6.000.000 - $120.000 = $5.880.000`.
  - **Con columna `Total` (1,19×), OS rechazada incluida y signo `-` borrado:** `($6.300.000 × 1,19) + $120.000 = $7.617.000` (**descuadre de `+$1.737.000`**!). O si los viajes tienen `vehicleId = 'VEH-001'`, los 20 viajes caen en `warningPlate` y liquida **`$0`**.
- **Impacto en la vida real:** **Te descuadras completamente con Ziyu/Medlog, facturas montos rechazados o brutos y conviertes descuentos en cobros a favor.**
- **Corrección exacta recomendada:** Corregir `fileName: null` en carga inicial, resolver patente real vía `TmsBackbone.findVehicle`, priorizar columna `Neto` sobre `Total`, parsear columna `Estado` (excluir `Rechazada`/`No aprobada`), preservar signo `-`, endurecer `isSmartMatch` (sin borrar `'G'` en contenedores ISO de 11 chars), sumar `extraCostos + sobreEstadia` en `bitacoraValue` y agregar conteo/resolución de `warningPlate`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-028 · [MEDIO] · (BUG DE FÓRMULA)
**Desincronización `value` vs `tarifaFlete`, signos invertidos en diferencias Ziyu y crashes UI en Liquidaciones**
- **Ubicación exacta:** `lib/features/trips/presentation/screens/trip_form_screen.dart:277`, `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:114`, `lib/features/admin/presentation/widgets/liquidaciones_admin_view.dart:213-224,236,348,417`, `lib/features/admin/presentation/widgets/ziyu_conciliation_view.dart:104,919-923`.
- **Qué hace el código hoy:**
  1. `trip_form_screen.dart:277` y `retro_trip_form_screen.dart:114` solo escriben `value` dejando `tarifaFlete: null`; mientras `ChileanFinancialCalculator` y `RouteTariffBaselineService` solo leen `value` (si un despacho guarda `tarifaFlete > 0` con `value == 0`, factura `$0`).
  2. Como `diferencia = bitacora - ziyu`, `diferencia > 0` significa que **Ziyu paga MENOS (pérdida para la empresa)**. Sin embargo, `liquidaciones_admin_view.dart:348` y `ziyu_conciliation_view.dart:919-923` pintan `diferencia > 0` en verde/blanco (y ocultan el signo con `.abs()`, usando texto blanco `#FFFFFF` invisible en tema claro) y `< 0` en rojo — exactamente al revés!
  3. `liquidaciones_admin_view.dart:213-224` solo pobla 6 meses en el dropdown (crash `AssertionError` si `selectedMonthProvider` tiene un mes >6 meses atrás); `:417` hace `liq.id.substring(0, 6)` sin validar longitud (`RangeError`); `ziyu_conciliation_view.dart:104` acepta archivos `.xls` aunque `spreadsheet_decoder` solo lee `.xlsx`/`.ods`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Un único campo maestro de tarifa neta sincronizado, convención de signos clara (`Ziyu - Bitácora`: negativo = Ziyu paga menos = alerta roja), y controles de UI que no colapsen al auditar meses de más de 6 meses de antigüedad (el SII exige 6 años de respaldo tributario, Art. 200 Código Tributario).
- **Ejemplo numérico real:** Bitácora tiene tarifa `$380.000` y Ziyu aprueba `$310.000` → `diferencia = +$70.000` (pierdes `$70.000`). La pantalla muestra `$70.000` en verde/blanco como si ganaras plata.
- **Impacto en la vida real:** **Apruebas liquidaciones donde el mandante te recortó la tarifa creyendo que está a tu favor, y no puedes consultar liquidaciones de hace más de 6 meses sin que la app se caiga.**
- **Corrección exacta recomendada:** Unificar `value`/`tarifaFlete`, invertir convención a `diferencia = ziyu - bitacora` con signo explícito (`+`/`-`) y colores accesibles, soportar cualquier mes histórico en `liquidaciones_admin_view`, proteger `substring` y restringir `FilePicker` a `['xlsx', 'csv', 'pdf']`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 5 — Normativa Vial MOP D.S. N° 158/1980, ISO 6346 y RUT Chileno

### CNT-029 · [CRÍTICO] · (BRECHA LEGAL)
**Carga útil legal MOP D.S. 158 omite la tara del contenedor vacío (2,2–4,8 t) y del combustible (~0,5–0,85 t), y aprueba sobrepeso silenciosamente si falta `taraKg`**
- **Ubicación exacta:** `lib/features/trips/domain/services/mop_compliance_service.dart:152-176`.
- **Qué hace el código hoy:**
  ```dart
  taraConjuntoTon = (tractoTara + (ramplaTara ?? 0.0)) / 1000.0;
  cargaUtilLegalTon = math.max(0.0, pbvMax - taraConjuntoTon);
  ...
  pbvEstimadoTon = taraConjuntoTon + pesoCargaTon;
  ```
  1. Solo descuenta `tracto.taraKg` y `rampla.taraKg`. **NO descuenta ni advierte la tara del contenedor vacío** (20' Dry ≈ `2,2–2,3 t`, 40' Dry ≈ `3,7–3,9 t`, 40' High Cube ≈ `3,9–4,0 t`, 40' Reefer ≈ `4,5–4,8 t` + Genset `~0,9 t`) ni el peso del combustible en estanque (`600–1.000 L × 0,835 kg/L ≈ 0,50–0,84 t`).
  2. Si `tracto.taraKg` o `rampla.taraKg` es `null` o `<= 0` (`:157`), `taraConjuntoTon` queda `null` y el `if` de la línea 166 **se salta por completo**: `tieneSobrepeso` retorna **`false` incluso si se despachan 60 toneladas de carga**!
  3. Solo controla PBV global (sin distribución de peso por eje ni bloqueo de despacho).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** **D.S. N° 158/1980 MOP (mod. D.S. 200/1993 y D.S. 1910/2003):** El Peso Bruto Vehicular (PBV máximo `45,0 t` en ruta) incluye **tracto + semirremolque + contenedor vacío + carga neta (VGM) + Genset + combustible + chofer**. En operación portuaria chilena, la guía de despacho suele indicar peso neto de la mercadería y no el VGM bruto del contenedor.
- **Ejemplo numérico real:** Tracto `6x4` (`tara 8.400 kg`) + Rampla Portacontenedor `3RD` (`tara 6.800 kg`) → `taraConjunto = 15,2 t`, `PBV máx = 45,0 t`. Despacho de contenedor `40' Reefer` (`tara 4,7 t` + `Genset 0,9 t` + `600 L diésel = 0,5 t`) con **`28,5 t` de fruta** (peso guía):
  - **Lo que calcula el sistema:** `15,2 + 28,5 = 43,7 t ≤ 45,0 t` → **APROBADO VERDE (`holgura +1,3 t`)**.
  - **PBV real en Plaza de Pesaje MOP:** `15,2 + 4,7 + 0,9 + 0,5 + 28,5 =` **`49,8 toneladas`** (**`+4,8 toneladas` de sobrepeso real**!).
  - **Sanción MOP / Carabineros (Ley 18.290 / D.F.L. 850):** Multa grave por sobrepeso de 4,8 t (~**8 a 50 UTM**, `$556.000` a `$3.475.000`), retención del camión en plaza de pesaje y obligación de trasvasije de carga refrigerada!
- **Impacto en la vida real:** **Apruebas despachos pasados en 4 a 6 toneladas sobre el tope MOP, arriesgando multas millonarias, retención del camión en romana y pérdida de cadena de frío.**
- **Corrección exacta recomendada:** Exigir explícitamente si el peso ingresado es `Peso Neto Mercadería` o `VGM (Peso Bruto Contenedor)`; si es peso neto, sumar tara estándar editable según tipo de contenedor (`20': 2,3 t`, `40' HC: 3,9 t`, `40' Reefer: 4,7 t`, `Genset: 0,9 t`) + margen combustible (`~0,5 t`), y emitir alerta bloqueante cuando falte `taraKg` del tracto o rampla.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-030 · [ALTO] · (BUG DE FÓRMULA)
**Camión `8x4` evaluado con `18 t` en vez de `32 t` (`-14 t`), fallbacks permisivos (`25 t` en rampla sin datos), ejes D.S. 158 faltantes, etiqueta ambigua `RSRDRD` y clave desactualizada `capacidadesContenedor`**
- **Ubicación exacta:** `lib/features/trips/domain/services/mop_compliance_service.dart:52-150,230,257-266`, `lib/features/trips/domain/models/vehicle_spec_catalog.dart:24,29-39,142-146`, `lib/features/trips/presentation/widgets/axle_schematic_widget.dart:31,73-79,221-257`.
- **Qué hace el código hoy:**
  1. **Camión `8x4` roto (`mop_compliance_service.dart:54-85,130-133`):** Aunque `vehicle_spec_catalog.dart:24` y `axle_schematic_widget.dart:73-79` soportan `'8x4'` (4 ejes), `MopComplianceService` solo tiene ramas para `6x2Simple`, `6x4Or6x2Doble` y `4x2`. Un `8x4` rígido cae al `else` y recibe **`pbvMax = 18.0 t` (`Motorizado 2E · RS/RD`)** en vez de **`32.0 t` (`2RS/2RD · 14 + 18 t`)** (`-14 t` de error!).
  2. **Fallbacks permisivos y contradictorios:** Un tracto sin `configuracionTraccion` ni `cantidadEjes` vale `18 t` solo (`:84`), pero al enganchar rampla recibe **`25 t` (3 ejes)** (`:131`); y `_resolveRamplaMopKey` (`:257-266`) asigna `'3RD'` (**`25 t`**, el máximo legal!) cuando la rampla no tiene ejes configurados, ocultando sobrepesos en ramplas de 2 ejes.
  3. **Configuraciones D.S. 158 ausentes y etiqueta confusa:** Faltan `2RS` (`14 t`), `3RS` (`19 t`) y `2RS+RD` (`21 t`); además `vehicle_spec_catalog.dart:31` rotula `'RSRDRD'` como `'3 ejes juntos 2+1 simple (23t)'` (ambiguo: en D.S. 158, 2 simples + 1 doble = **`21 t`**, mientras 1 simple + 2 dobles = **`23 t`**), y `'RD_2RD'` no exige confirmar separación `> 2,40 m` entre el eje separado y el tándem.
  4. **Clave desactualizada (`mop_compliance_service.dart:230`):** Lee solo `especificacionesTecnicas['capacidadesContenedor']`, ignorando `'configuracionesContenedor'` (usado por `VehicleSpecCatalog.getContainerConfigs`), generando falsos incumplimientos de equipo en ramplas planas con twist-locks.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** D.S. N° 158/1980 establece: `RS = 7 t`, `RD = 11 t`, `2RS = 14 t`, `RSRD = 16 t`, `2RD = 18 t`, `RD+RD (>2,4m) = 22 t`, `3RS = 19 t`, `2RS+RD = 21 t`, `RS+2RD = 23 t`, `3RD = 25 t`, `RD+2RD (>2,4m) = 29 t`, rígido `8x4 (2RS+2RD) = 32 t`, tope PBV absoluto = `45 t`. La ausencia de ficha técnica debe fallar cerrado (exigir ficha) y nunca otorgar el tope máximo legal.
- **Ejemplo numérico real:** Camión tolva/rígido `8x4` (`tara 12,5 t`, `PBV legal 32,0 t`, carga útil `19,5 t`) cargado con `18 t`:
  - El sistema lo evalúa como 2 ejes `18,0 t` → acusa **`+12,5 toneladas de sobrepeso falso`** (`30,5 t vs 18,0 t`).
  - Inversamente, una rampla tándem `2RD` (`18 t`) sin campo de ejes registrado recibe fallback `3RD (25 t)` → oculta **`+7,0 toneladas`** de exceso por eje!
- **Impacto en la vida real:** **Rechazas cargas legales en camiones `8x4` y apruebas ilegalmente sobrepeso en ramplas con ficha incompleta.**
- **Corrección exacta recomendada:** Agregar rama explícita `'8x4'` (`32.0 t`, `14 + 18 t`), completar catálogo `2RS`/`3RS`/`2RS+RD`, aclarar etiqueta `'RS+2RD (1 simple + 2 dobles · 23t)'`, exigir `> 2,40 m` en `RD_2RD`, reemplazar fallbacks permisivos por estado `'FICHA_INCOMPLETA'` y usar `VehicleSpecCatalog.getContainerConfigs()`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada` *(bloqueante para flotas con camiones `8x4` o tolvas)*

---

### CNT-031 · [ALTO] · (BRECHA LEGAL)
**Cero validación Módulo 11 y cero formateo estándar de RUT chileno en toda la plataforma (empresa, clientes, conductores y cotizaciones)**
- **Ubicación exacta:** `lib/features/auth/presentation/screens/register_profile_screen.dart:289-476`, `lib/features/auth/domain/models/company_model.dart:3-32`, `lib/features/auth/domain/models/user_model.dart:11,96,133`, `lib/features/admin/presentation/widgets/conductores_view.dart:510,596,940`, `lib/features/admin/presentation/widgets/clientes_tarifario_view.dart:105,846`, `lib/features/admin/presentation/widgets/config_admin_view.dart:220,985`, `lib/features/admin/presentation/screens/cotizador_screen.dart:78,327`, `lib/features/driver/presentation/screens/driver_profile_screen.dart:194`.
- **Qué hace el código hoy:** No existe ni una sola función de validación Módulo 11 ni formateo de RUT chileno en todo el repositorio. `CompanyModel` ni siquiera tiene campo `rut`, `register_profile_screen.dart` no solicita RUT al crear empresa o chofer, y todos los campos de RUT en Admin (`conductores_view`, `clientes_tarifario_view`, `config_admin_view`, `cotizador_screen`) aceptan cualquier texto libre (`"1234"`, `"asdf"`, `"12.345.678-9"` con dígito inválido o espacios sin `.trim()`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** En Chile, el **RUT** es la llave tributaria y laboral obligatoria ante SII (DTE/F29/Libro de Compras y Ventas), PreviRed y Dirección del Trabajo (LRE). Debe validarse mediante **algoritmo Módulo 11** (serie `2,3,4,5,6,7`, resto `11 - (suma % 11)`: `11 → '0'`, `10 → 'K'`) y normalizarse en formato único (`XX.XXX.XXX-Y` visual / `XXXXXXXX-Y` canónico).
- **Ejemplo numérico real:** Se crea un cliente con RUT mal tipeado `"76.543.210-1"` (el dígito verificador real de `76543210` es **`K`**, pues `0×2+1×3+2×4+3×5+4×6+5×7+6×2+7×3 = 118`, `118 % 11 = 8`, `11 - 8 = 3` → DV real = **`3`**, no `1`) o un chofer con `"15.123.456-0"` cuando su DV real es `7`: el sistema guarda ambos sin alerta, emite cotizaciones y liquidaciones con RUT inválido y rompe futuras integraciones DTE / PreviRed.
- **Impacto en la vida real:** **Emisión de documentos comerciales/laborales con RUT erróneo, clientes/choferes duplicados con distinto formato (`123456789` vs `12.345.678-9`) y rechazo en facturación electrónica / PreviRed.**
- **Corrección exacta recomendada:** Implementar `ChileanRutValidator` (Módulo 11 con casos `0` y `K`, normalizador `format()` y `canonical()`) en `lib/core/utils/rut_validator.dart`, incorporarlo como campo obligatorio en `CompanyModel` y validarlo en todos los formularios.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-032 · [MEDIO] · (BRECHA LEGAL)
**Validador ISO 6346 rechaza categorías portuarias válidas `J` (Genset), `Z` (chasis) y `R` (reefer), y Despacho Central / Cierre de Viaje saltan el dígito verificador**
- **Ubicación exacta:** `lib/features/trips/domain/services/container_validator.dart:8,37-40`, `lib/features/admin/presentation/views/dispatch_central_view.dart:512,1295`, `lib/features/driver/presentation/widgets/end_trip_dialog.dart:876-907`, `lib/features/trips/data/repositories/trip_repository.dart:520,702,893`.
- **Qué hace el código hoy:**
  1. La matemática del dígito verificador en `ContainerValidator` (`:9-14,66-80`) es **100% correcta** (salta múltiplos de 11: 11, 22, 33; potencias `2^0..2^9`; `resto == 10 → 0`). Sin embargo, la línea `38` exige `if (prefix[3] != 'U')`, rechazando códigos ISO 6346 válidos con categoría **`J`** (equipos desmontables como Gensets), **`Z`** (chasis/trailers) y **`R`** (reefer ISO 6346:2022). *(Además el comentario de la línea 8 afirma falsamente que I, O, T no existen en la tabla).*
  2. `dispatch_central_view.dart:512,1295` valida solo el regex `^[A-Z]{4}\d{7}$` **sin llamar a `ContainerValidator.validate()`**, permitiendo despachar contenedores con dígito verificador falso!
  3. `end_trip_dialog.dart:876-907` y `trip_repository.dart:520,702,893` tampoco invocan `ContainerValidator`, permitiendo cerrar exportaciones sin contenedor o con código inválido.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** **Norma ISO 6346:** El 4° carácter (identificador de categoría) admite `U`, `J`, `Z` (y `R` en contenedores refrigerados); el 11° carácter debe cumplir siempre el dígito verificador para evitar rechazos en gate portuario (SVTI, Coronel, Lirquén, San Antonio, Valparaíso) y fallos en conciliación Ziyu.
- **Ejemplo numérico real:**
  - Un Genset desmontable válido `MSCJ123456-X` es **rechazado** por `ContainerValidator` (impidiendo registrarlo).
  - En Despacho Central se tipea `MSMU3836699` (el dígito correcto de `MSMU383669` es **`1`**, no `9`): el regex lo aprueba, el viaje se ejecuta con número erróneo y luego **falla el cruce Ziyu (`onlyInBitacora` / `onlyInZiyu`)**, retrasando la facturación de `$350.000`.
- **Impacto en la vida real:** **Te descuadra con Ziyu por contenedores mal digitados en Despacho Central y te impide validar equipos portuarios `J`/`Z`/`R`.**
- **Corrección exacta recomendada:** Permitir `const {'U', 'J', 'Z', 'R'}.contains(prefix[3])` en `container_validator.dart:38` (corregir comentario L8) e invocar `ContainerValidator.validate()` en `dispatch_central_view.dart`, `end_trip_dialog.dart` y `trip_repository.dart`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 6 — Estanque Digital, Rendimiento Diésel y Combustible Auxiliar / Genset

### CNT-033 · [CRÍTICO] · (BUG DE FÓRMULA)
**Rendimiento Full Tank en cabina pierde cargas intermedias (`intermediateLiters = 0`), permite doble tap duplicando gastos, no calcula L/h en Genset y silencia fallos de escritura**
- **Ubicación exacta:** `lib/features/trips/presentation/screens/expense_form_screen.dart:111-274,593-600,645-816,852`.
- **Qué hace el código hoy:**
  1. **Cargas parciales intermedias siempre en `0.0` (`:165-177`):** Lee `ref.read(allExpensesProvider).value ?? ref.read(monthlyExpensesProvider).value ?? []` (providers del panel **Admin Web** que no están suscritos en la APK del chofer!). Resultado: `intermediateLiters` es siempre `0.0` → el `rendimientoTramo` de Full Tank se calcula solo contra los litros del llenado final!
  2. **Sin protección contra doble tap (`:111-274,852`):** No existe `_isLoading` deshabilitando el botón `'GUARDAR GASTO'`, permitiendo duplicar cargas de `$300.000` con dos toques rápidos en zonas con mala señal.
  3. **Auxiliar/Genset no calcula `L/h` (`:158-191,593-600`):** El bloque de rendimiento solo corre para `_destinoCombustible == 'CAMION'`, jamás calcula consumo real `litros / (horometroActual - horometroAnterior)` para Genset y muestra el texto de calibración del tracto (`matchedVehicle?.tanqueCalibrado`) en vez del auxiliar.
  4. **Validaciones ausentes y fallo silencioso (`:229-251,645-816`):** Permite `amount <= 0`, `litros <= 0` o `litros > capacidadEstanque`, permite `odometerAtFill` o `horometroAtFill` menor al previo (retrocediendo `currentOdometer`!), guarda siempre `tripId: null` (`:198`) y envuelve `adminRepositoryProvider.updateVehicle(...)` en `catch (_) {}` (si Firestore Rules bloquean al chofer escribir en `vehiculos`, el estanque jamás se actualiza y nadie se entera).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** El rendimiento real entre estanques llenos debe ser `kmTramo / (litrosFullTankFinal + sum(litrosParcialesIntermedios))`; en Genset debe ser `(litrosFinal + sum(litrosParcialesAux)) / deltaHorometro` (`L/h`); y toda carga debe ser idempotente y validar monotonía del odómetro/horómetro.
- **Ejemplo numérico real:** Tracto recorre `1.000 km` desde el último Full Tank: carga `200 L` parcial en ruta y luego llena a tope con `200 L` (`total real = 400 L`):
  - **Rendimiento real:** `1.000 km / 400 L =` **`2,50 km/L`**.
  - **Rendimiento calculado por la APK (`intermediateLiters = 0`):** `1.000 km / 200 L =` **`5,00 km/L`** (100% inflado!).
  - Ese `5,00 km/L` sobrescribe `ultimoRendimientoReal`, engañando al Cotizador (estima mitad de diésel), al Estanque Digital (muestra 50% de combustible cuando está seco) y al Road Master Score.
- **Impacto en la vida real:** **Cotizas viajes con la mitad del diésel real, el camión queda botado en ruta con estanque digital marcando 50%, y corres riesgo de duplicar gastos en F29 por doble tap.**
- **Corrección exacta recomendada:** Consultar las cargas parciales desde el último Full Tank directamente en Firestore (o vía Cloud Function `onExpenseCreated`), agregar guard `_isSubmitting` + ID idempotente, implementar cálculo `L/h` para `AUXILIAR` y validar `odometerAtFill >= ultimoLlenadoKm` y `0 < litros <= capacidadEstanque * 1.05`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-034 · [CRÍTICO] · (BUG DE FÓRMULA)
**Estanque digital de Auxiliar/Genset suma cargas históricas desde 2020 por falta de `ultimoLlenadoFechaAuxiliar`, y el resumen de flota distorsiona el % global con camiones sin calibrar**
- **Ubicación exacta:** `lib/features/admin/domain/services/fuel_performance_service.dart:129,136,253-255,303,311-325`, `lib/features/trips/domain/models/vehicle_model.dart:25`, `lib/features/trips/presentation/screens/expense_form_screen.dart:227,239`, `lib/features/admin/presentation/widgets/fuel_performance_view.dart:25`.
- **Qué hace el código hoy:**
  1. **Auxiliar/Genset sin fecha propia de último llenado (`fuel_performance_service.dart:129`, `vehicle_model.dart:25`):** `calculateAuxiliaryTankState` filtra cargas parciales usando `vehicle.ultimoLlenadoFecha ?? DateTime(2020)`. En semirremolques/ramplas (que no tienen estanque de tracción), `ultimoLlenadoFecha` es `null` (o en camiones rígidos frigoríficos se comparte y pisa con el estanque principal!). Así, suma **TODAS las cargas parciales desde el año 2020** eternamente, clavando el estanque auxiliar en **100% lleno** aunque el Genset esté a punto de apagarse!
  2. **Resumen de flota distorsionado (`fuel_performance_service.dart:311-325`):** `calculateFleetSummary` suma `v.capacidadEstanqueLitros` de camiones **no calibrados** a `totalCap`, mientras suma `0` a `totalCur`, desplomando artificialmente el `%` de combustible de la flota y sobreestimando los CLP necesarios para llenar.
  3. **Corte mensual y match de patente (`fuel_performance_service.dart:253-255,303`, `fuel_performance_view.dart:25`):** `fuel_performance_view.dart:25` alimenta el motor con `monthlyExpensesProvider` (rompiendo continuidad de cargas parciales si el último Full Tank fue el mes anterior); `:303` compara `e.vehicleId` sin `TmsBackbone.matchesVehicle`; y `:253` clampa tarde el estanque (`(cap + parciales) - consumido`), de modo que si el camión circuló más km de lo teórico antes de una recarga parcial, los km excedentes antiguos borran la recarga nueva.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** El estanque principal (tracto, `km/L`) y el estanque auxiliar (Genset/Thermo, `L/h`) deben tener estados de calibración completamente independientes (`ultimoLlenadoFechaAuxiliar`, `ultimoLlenadoHorometroAuxiliar`, `tanqueAuxiliarCalibrado`), sin corte artificial de mes y excluyendo unidades no calibradas del denominador de nivel de flota.
- **Ejemplo numérico real:** Semirremolque Reefer con Genset de `200 L` (`consumo 2,5 L/h`), ha consumido `180 L` (`72 h`), queda con solo `20 L` (10% — riesgo crítico de perder carga congelada):
  - Como `ultimoLlenadoFecha == null`, suma las `4` recargas parciales de meses previos (`+320 L`) → `(200 + 320) - 180 = 340 L` → clamped a **`200 L (100% LLENO)`**!
  - En una flota de 4 tractos de `600 L` (2 calibrados al 80% = `960 L`, 2 sin calibrar): `calculateFleetSummary` divide `960 / 2.400 =` **`40%`** (en vez de `80%` de flota calibrada) y dice que faltan `$1.152.000` para llenar cuando realmente faltan `$192.000` en las unidades calibradas.
- **Impacto en la vida real:** **Riesgo de pérdida total de carga refrigerada por Genset seco que el sistema marca al 100%, y alertas falsas de autonomía/compra de diésel.**
- **Corrección exacta recomendada:** Agregar `tanqueAuxiliarCalibrado`, `ultimoLlenadoFechaAuxiliar` y `ultimoLlenadoHorometroAuxiliar` a `VehicleModel`, consultar gastos desde `min(ultimoLlenadoFecha)` en vez de solo el mes actual, excluir unidades no calibradas de `totalCap` y aplicar `TmsBackbone.matchesVehicle`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante` *(para clientes con carga refrigerada/Genset)*

---

### CNT-035 · [ALTO] · (BUG DE FÓRMULA)
**Combustible Auxiliar/Genset contamina los litros del tractocamión, el Road Master Score y la Matriz de Eficiencia de Choferes**
- **Ubicación exacta:** `lib/core/utils/tms_backbone.dart:307-319`, `lib/features/admin/presentation/widgets/driver_efficiency_matrix_view.dart:33-35`, `lib/features/admin/presentation/widgets/monthly_reports_view.dart:796`, `lib/features/admin/presentation/widgets/fuel_performance_view.dart:917`.
- **Qué hace el código hoy:**
  1. `TmsBackbone.calculateRoadMasterScore` (`:307-319`) y `driver_efficiency_matrix_view.dart:33-35` filtran `e.type == 'combustible' && e.isFullTank` **sin excluir `e.destinoCombustible == 'AUXILIAR'`**. Si en un camión rígido frigorífico (o al corregir el cálculo `L/h`) existe `rendimientoTramo` en una carga auxiliar, penaliza `-3 pts` al chofer comparando `L/h` contra `0.85 * rendimientoKmPorLitro`!
  2. `monthly_reports_view.dart:796` suma `litros += e.litros` en las estadísticas de cada camión sin filtrar `destinoCombustible != 'AUXILIAR'`, mezclando diésel del generador con el del motor del camión y desplomando el `km/L` real reportado del tracto.
  3. `fuel_performance_view.dart:917` imprime siempre la unidad `'km/L'` incluso en filas de combustible `AUXILIAR` (donde corresponde `'L/h'`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** El combustible de tracción (`km/L`, sujeto a Ley 19.764 y evaluación de conducción del chofer) jamás puede mezclarse con el combustible del equipo de frío/Genset (`L/h`, sujeto a Art. 7° Ley 18.502 y determinado por temperatura ambiente/carga, no por estilo de manejo).
- **Ejemplo numérico real:** Camión frigorífico recorre `5.000 km` en el mes consumiendo `2.000 L` en motor (`2,50 km/L`) y `400 L` en el Thermo King (`2,5 L/h × 160 h`):
  - `monthly_reports_view.dart:796` suma `2.400 L` → reporta rendimiento **`2,08 km/L`** (`-17%` falso, acusando al chofer de mal manejo o robo de diésel!).
- **Impacto en la vida real:** **Acusas injustamente a choferes de bajo rendimiento o robo de combustible y sesgas bonos de eficiencia por culpa del consumo del equipo de frío.**
- **Corrección exacta recomendada:** Excluir explícitamente `e.destinoCombustible == 'AUXILIAR'` en `calculateRoadMasterScore`, `driver_efficiency_matrix_view` y el cálculo de `km/L` de `monthly_reports_view` (mostrando litros Genset y `L/h` en una métrica separada), y mostrar unidad `'L/h'` en `fuel_performance_view.dart:917` cuando el destino es auxiliar.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### CNT-036 · [MEDIO] · (BUG DE FÓRMULA)
**Cierre de jornada y viaje: cierre permitido con viajes `'En Ruta'`, motivo por defecto que anula penalización de Road Master Score, falsos duplicados en peajes ida/vuelta y ramplas sin bloqueo de ocupación**
- **Ubicación exacta:** `lib/features/driver/presentation/widgets/end_shift_dialog.dart:27,65-68,81-85,222,278-315,376`, `lib/features/driver/presentation/widgets/end_trip_dialog.dart:131-141,229,254,373`, `lib/features/driver/presentation/screens/driver_dashboard_screen.dart:1129-1133,1585-1665`, `lib/features/driver/presentation/widgets/smart_unit_selector.dart:92-116`, `lib/features/driver/presentation/screens/driver_profile_screen.dart:496-498`.
- **Qué hace el código hoy:**
  1. `driver_dashboard_screen.dart:1129-1133` permite cerrar la jornada aunque haya viajes `'En Ruta'` abiertos (simplemente los excluye de `tripsKm`), y `end_shift_dialog.dart:65-68` pre-llena el odómetro final con `startOdometer + gpsKm` (llevando `odometerVariationPercent` artificialmente a `0%`), usa `int.tryParse` (falla con puntos de miles) y clampa `unregisteredKm` a `0` si `deltaOdo < tripsKm` (ocultando inflación de KM).
  2. `end_shift_dialog.dart:27,222,376` preselecciona siempre `'Retorno a Base vacío'` cuando `unregisteredKm > 2.0`, volviendo **inalcanzable en producción** la penalización `-2 pts` de Road Master Score (`unregisteredKm > 50 && unregisteredReason.isEmpty` en `tms_backbone.dart:329-331`). Además, `end_shift_dialog` alerta rojo en `> 8%` mientras Road Master penaliza en `> 10%`, y `driver_profile_screen.dart:496-498` recalcula las barras omitiendo `driverIncidencias.isEmpty` y `totalKm >= 10000` (contradiciendo el puntaje total).
  3. `end_trip_dialog.dart:131-141,230,255` deduplica peajes solo por `desc.contains(peaje.nombre)`: en un viaje ida y vuelta por la misma plaza de peaje, marca la pasada de regreso como ya rendida impidiendo cobrarla; y siempre precarga `tarifaCamionPesado` sin revisar si el vehículo es 2 ejes simple.
  4. `smart_unit_selector.dart:92-116` bloquea tractos ocupados por otro chofer, pero **no bloquea semirremolques/ramplas ocupadas** (dos camiones pueden enganchar la misma rampla a la vez). Y `driver_dashboard_screen.dart:1585-1623` dispara `_setupAutoDocumentReportListener` desde `build()`, creando incidencias duplicadas en Firestore cuando un documento está a `<= 1` día de vencer.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Un cierre de jornada no puede dejar viajes abiertos ni ocultar km muertos sin justificación explícita; un viaje ida/vuelta debe registrar ambos sentidos de peaje (con ventana temporal/sentido); y un activo físico (rampla) no puede operar en dos tractos simultáneamente.
- **Ejemplo numérico real:** Viaje ida y vuelta por Peaje Agua Amarilla (`$14.800` cada sentido): la ida se rinde (`$14.800`), pero a la vuelta `end_trip_dialog` marca `isAlreadySaved = true` y omite `$14.800` de gasto real en caja (`$296.000/mes` en 20 vueltas!). Paralelamente, un chofer con `90 km` no declarados cierra con el default `'Retorno a Base vacío'` y evita la penalización `-2 pts`.
- **Impacto en la vida real:** **Pierdes rendiciones legítimas de peajes en viajes ida y vuelta, debilitas el control antifraude de kilómetros muertos y permites doble asignación de ramplas.**
- **Corrección exacta recomendada:** Bloquear cierre de jornada con viajes `'En Ruta'`, exigir selección manual (sin default) del motivo de km muertos cuando `> 50 km`, deduplicar peajes por `(peajeId + sentido + ventana 20 min)` y elegir tarifa por `vehicle.categoriaPeaje`, extender el bloqueo de ocupación a ramplas, y mover el listener de documentos fuera de `build()`.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Vector 7 — Constantes Económicas/Legales Hardcodeadas y `tax_indicator_service.dart`

### CNT-037 · [ALTO] · (BRECHA LEGAL)
**Valores tributarios y laborales de respaldo obsoletos para dic-2026 / transición 2027 (`valorUTM = 65000`, `sueldoMinimo = 539000`, `tasaMutual = 0.90%`, `tasaSIS = 1.49%`, sin UF ni IMM) y `tax_indicator_service.dart` falla en silencio sin timeout**
- **Ubicación exacta:** `lib/features/admin/domain/services/tax_indicator_service.dart:9-34`, `lib/features/admin/domain/models/company_config_model.dart:41-57,114-130`, `lib/features/admin/presentation/widgets/config_admin_view.dart:195-209`, `lib/core/utils/chilean_holidays.dart:5-59`.
- **Qué hace el código hoy:**
  1. `tax_indicator_service.dart:9-34` consulta `https://mindicador.cl/api/utm/$year` **sin `.timeout()`** (puede colgar la carga indefinidamente si `mindicador.cl` responde lento), traga cualquier error o cambio de esquema JSON devolviendo `{}` en silencio sin notificar al usuario, y **SOLO consulta UTM** — jamás obtiene **UF** (necesaria para topes imponibles AFP/Salud/AFC, planes Isapre y tramos Ley 19.764) ni **IMM**.
  2. Todos los fallbacks hardcodeados en `CompanyConfigModel` están desfasados respecto a diciembre 2026 y la transición a enero 2027:
     - `sueldoMinimo = 539000` (era ene-2026; desde **1 mayo 2026 es `$553.553`** por Ley 21.830 y reajusta por IPC el **1 enero 2027**).
     - `valorUTM = 65000` (valor de inicios de 2024; a fines de 2026 ronda `$69.500–$70.000`, subiendo >`$71.000` en 2027).
     - `tasaSIS = 1.49%` (2023–2024; Reforma Previsional Ley 21.735 elevó aporte empleador a **3,5%** desde ago-2026 absorbiendo SIS, y sigue subiendo en 2027).
     - `tasaMutual = 0.90%` (omite `0,03%` Ley SANNA y `2,55%` adicional D.S. 110 transporte carga → estándar **`3,48%`**).
     - `precioDieselNeto = 800` (muy por debajo del diésel neto real 2026–2027).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Los indicadores económicos oficiales (UTM, UF, IMM) y tasas previsionales cambian por ley/IPC cada mes o año (especialmente el 1 de enero y 1 de agosto). Si una API externa falla, el sistema debe informar con alerta visible `"Indicador desactualizado — verificar antes de declarar F29"` en lugar de operar silenciosamente con cifras de 2024.
- **Ejemplo numérico real:** Si `mindicador.cl` cae en enero 2027 y una empresa nueva parte con los defaults:
  - Tope mensual de gratificación legal (`4,75 IMM / 12`) calculado con `$539.000` = `$213.354`, vs con IMM vigente `$553.553` = `$219.115` (`-$5.761/mes` subpagados por chofer, creciendo aún más el 1-ene-2027!).
  - IEPD por litro con UTM `$65.000` = `$97,50/L` vs con UTM `$70.000` = `$105,00/L` (`-$7,50/L` → en `10.000 L/mes` son `$75.000/mes` de error en F29).
- **Impacto en la vida real:** **Empresas nuevas arrancan con parámetros de hace 2 años, subestimando costos laborales y generando descuadres inmediatos con SII y DT al cruzar a 2027.**
- **Corrección exacta recomendada:** Agregar timeout (`Duration(seconds: 6)`), caché en Firestore por empresa/global, consulta de **UF + UTM** con respaldo secundario (Banco Central / API alternativa) y banner de advertencia cuando falte el indicador del mes en curso; actualizar todos los defaults a normativa vigente 2026–2027.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-038 · [BAJO] · (FALTA DE ETIQUETA)
**Constantes operativas y comerciales acopladas a un solo tenant/región (`'HEIRLOG-TMS'`, `'MEDLOG TRUCK'`, 12 terminales Biobío, `DistanceService` sin alias DP World Lirquén / SVTI)**
- **Ubicación exacta:** `lib/core/utils/pdf_generator.dart:33`, `lib/features/trips/domain/services/pdf_service.dart:49,183`, `lib/features/admin/presentation/widgets/monthly_report_exporter.dart:50`, `lib/features/trips/presentation/screens/trip_form_screen.dart:142,233,861-878,932`, `lib/features/trips/presentation/screens/retro_trip_form_screen.dart:404`, `lib/features/trips/domain/services/distance_service.dart:15-32,65-75`, `lib/features/trips/domain/services/route_mission_service.dart:112-245`, `lib/features/auth/presentation/screens/register_profile_screen.dart:219`.
- **Qué hace el código hoy:**
  1. Tres generadores PDF imprimen `'HEIRLOG-TMS'` fijo, el formulario de viaje/retro-viaje fija `'MEDLOG TRUCK'` como mandante pineado, `register_profile_screen.dart:219` menciona `"conciliación Ziyu"` en onboarding general, y `route_mission_service.dart:112-245` tiene 12 terminales y 9 clientes (FORSAC, MASISA, PROMASA, etc.) hardcodeados para Biobío/Ñuble.
  2. `distance_service.dart:15-32` no incluye `'DP WORLD LIRQUÉN'` ni `'PUERTO SVTI (SAN VICENTE)'` (los nombres exactos que sí usa `RouteMissionService.deliveryCatalog`!) en `_portAliases`: cuando no encuentra alias, devuelve `kmMinimo` (el puerto más cercano al cliente), sugiriendo distancias equivocadas al cerrar viaje.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Un producto SaaS multi-tenant comercializable debe desacoplar marca, mandantes, geocercas y terminales por `idEmpresa`, y mantener consistencia exacta de nombres entre catálogos internos.
- **Ejemplo numérico real:** Un cliente en Chillán despacha a `'DP WORLD LIRQUÉN'` (`108 km`), pero al no existir en `_portAliases`, `DistanceService` devuelve `kmMinimo` (`87,2 km`, diferencia `-20,8 km`): si el viaje cae bajo el umbral de `100 km`, **degrada el viático de `$10.000` a `$6.500` (`-$3.500`)**!
- **Impacto en la vida real:** **Mala experiencia comercial al vender a transportistas de Valparaíso/San Antonio/Antofagasta (ven nombres de otra empresa y región) y errores de KM sugeridos que afectan viáticos.**
- **Corrección exacta recomendada:** Leer nombre comercial/logo/mandantes desde Firestore por `idEmpresa`, agregar los alias exactos de `deliveryCatalog` en `DistanceService._portAliases` y devolver `null` en vez de `kmMinimo` cuando el destino no coincide con ningún puerto conocido.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada` *(sí bloquea branding comercial en PDFs si no se quita `'HEIRLOG-TMS'`)*

---

## Vector 8 — Veracidad de Tests Existentes y Triggers en `functions/index.js`

### CNT-039 · [CRÍTICO] · (BUG DE FÓRMULA)
**Doble suma de odómetro al finalizar viaje (`trip_repository.dart:481` + `functions/index.js:185-227`), re-disparo al anular liquidación, fuga multi-tenant y triggers con bugs de zona horaria/monto `$0`**
- **Ubicación exacta:** `functions/index.js:185-227,231-247,251-296,323-347`, `lib/features/trips/data/repositories/trip_repository.dart:480-482`, `lib/features/admin/data/repositories/admin_repository.dart:403`.
- **Qué hace el código hoy:**
  1. **Doble incremento de odómetro (`2 × totalKm`):** Al cerrar un viaje, `_commitTripClosure` (`trip_repository.dart:481`) ejecuta `FieldValue.increment(totalKm)` en `vehiculos`, **Y** simultáneamente el trigger `onTripFinished` (`functions/index.js:185-227`) detecta `after.status === "Finalizado"` y vuelve a sumar `currentOdometer + totalKm` (usando lectura-escritura no atómica!).
  2. **Triple incremento al anular liquidación:** `admin_repository.dart:403` revierte viajes de `'Liquidada'` → `'Finalizado'`, lo cual satisface `before.status !== after.status && after.status === "Finalizado"` en `functions/index.js:194` y **vuelve a sumar `totalKm` una tercera vez**!
  3. **Fuga multi-tenant y relevo mal imputado:** `functions/index.js:204` consulta `vehiculos` por `patente` **sin filtrar `idEmpresa`** (puede alterar el odómetro de otro cliente SaaS con la misma patente), y en viajes con relevo `trip_repository.dart:481` suma el 100% de `totalKm` (Tramo A + B) únicamente al Tracto B.
  4. **Otros bugs en triggers:**
     - `dailyDocumentCheck` (`functions/index.js:251-296`): carece de `.timeZone("America/Santiago")` (corre en TZ default del scheduler mientras `new Date()` corre en UTC) y `new Date(dateString)` devuelve `Invalid Date` si el vencimiento está en `Timestamp`.
     - `onViaticoUpdated` (`:330`): lee `after.montoTotal ?? after.monto ?? 0`, notificando **`$0`** porque la APK guarda `montoTotal: null`.
     - `onIncidenceCreated` (`:235`): lee `data.vehiculoId` en vez de `vehicleId`/`vehiclePatente` (siempre notifica `"Vehículo Desconocido"`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Cada kilómetro recorrido debe sumarse al odómetro exactamente una vez, de forma idempotente y estrictamente aislada por `idEmpresa`, respetando el tramo de cada camión en un relevo.
- **Ejemplo numérico real:** Camión parte el día con `150.000 km`, hace 1 viaje de `350 km` (y luego se anula una liquidación en borrador):
  - Odómetro real esperado: `150.350 km`.
  - Tras cierre de viaje (cliente + Cloud Function): **`150.700 km`** (`+350 km` fantasma → el Estanque Digital descuenta `140 L` extra de diésel!).
  - Tras anular liquidación: **`151.050 km`** (`+700 km` fantasma → dispara alerta falsa de cambio de aceite y corrompe el historial de mantenimiento).
- **Impacto en la vida real:** **Duplicas (o triplicas) el kilometraje de tus camiones, rompes el estanque digital, disparas alertas de aceite falsas y en modo SaaS puedes alterar camiones de otra empresa.**
- **Corrección exacta recomendada:** Dejar una **única** fuente atómica de actualización de odómetro (idealmente solo en Cloud Function con `idEmpresa`, guardia idempotente `odometerApplied: true` y soporte de `tramosRelevo`), agregar `.timeZone("America/Santiago")` en `dailyDocumentCheck` y corregir los nombres de campo en `onIncidenceCreated`/`onViaticoUpdated`.
- **¿Bloquea vender a clientes externos?** `SÍ — Bloqueante`

---

### CNT-040 · [ALTO] · (BUG DE FÓRMULA)
**Tests unitarios aprueban fórmulas tributarias y viales incompletas (remanente IVA sin UTM, carga útil MOP sin contenedor, penalización Road Master inalcanzable) y dejan 0% cobertura en nómina, comisiones, relevos, viáticos y RUT**
- **Ubicación exacta:** `test/cierre_mensual_service_test.dart:74-256`, `test/mop_compliance_service_test.dart:28-80`, `test/road_master_score_test.dart:180`, `test/widget_test.dart:46-48`, `test/bloque_4a_test.dart:10-70`.
- **Qué hace el código hoy:**
  1. `test/cierre_mensual_service_test.dart:74-256` **aprueba explícitamente** el arrastre nominal del remanente IVA sin reajuste UTM (violando Art. 27 D.L. 825), utiliza una prueba tautológica (`:193-256`) que deriva los inputs invirtiendo la misma fórmula del código, y jamás prueba viajes `Cancelado`/`Programado`, peajes, boletas ni Gensets.
  2. `test/mop_compliance_service_test.dart:28-35,60-80` **aprueba** `cargaUtilLegalTon = 29,8 t` sin considerar tara de contenedor ni combustible, no valida la separación `> 2,40 m` en Tipo 510 y no prueba camiones `8x4` ni `taraKg == null`.
  3. `test/road_master_score_test.dart:180` valida la penalización `-2 pts` por `unregisteredKm > 50` sin motivo (escenario inalcanzable en producción por el default de `end_shift_dialog.dart:27`) y no prueba combustible auxiliar ni viajes cancelados.
  4. `test/widget_test.dart:46-48` aprueba que un destino no-puerto (`'Bodega Central'`) reciba el `kmMinimo` del puerto más cercano (`87,2 km`).
  5. **0% de tests** en: `calculateDriverPayslip`, `calculateMonthlyEmployerCost`, `resolveTripCommission`, relevos (`tramosRelevo`), `calculateTripsViaticos`, `getTripsByDateRange`, DST Chile, `ChileanHolidays`, `DispatchAvailabilityService` (Art. 25 bis), `ZiyuService`, `NumberUtils`, `EndTripDialog`, `EndShiftDialog` y `functions/index.js`.
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Los tests de negocio deben validar contra **casos de referencia externos oficiales** (ejemplos numéricos del SII, DT y MOP), jamás contra la fórmula invertida del propio código, y cubrir el 100% de las reglas financieras críticas.
- **Ejemplo numérico real:** Los `12` archivos de `test/` pueden pasar 100% en verde hoy mientras en producción el sistema desaparece viajes despachados (`CNT-001`), paga doble viáticos (`CNT-015`), duplica el odómetro (`CNT-039`), permite liquidar viajes ya facturados (`CNT-026`) y parsea `"150.000"` como `$150` (`CNT-006`).
- **Impacto en la vida real:** **Falsa sensación de seguridad: los tests verdes esconden los errores contables y normativos más caros del sistema.**
- **Corrección exacta recomendada:** Corregir los tests existentes para validar reajuste UTM Art. 27, tara de contenedor MOP y `8x4`, y crear una suite obligatoria de pruebas unitarias chilenas cubriendo F29, IEPD (4 tramos + Genset), remuneraciones, relevos, viáticos/DST, Ziyu, `NumberUtils` y RUT Módulo 11.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

### CNT-041 · [INFORMATIVO] · (FALTA DE ETIQUETA)
**Aciertos arquitectónicos y normativos verificados que deben preservarse como base sólida**
- **Ubicación exacta:** `lib/features/trips/domain/services/container_validator.dart:9-14,66-80`, `lib/features/admin/data/repositories/admin_repository.dart:636-668`, `lib/core/utils/tms_backbone.dart:378,391-419`, `lib/features/trips/presentation/screens/expense_form_screen.dart:28-62`, `lib/features/trips/domain/services/mop_compliance_service.dart:44,86-127`, `lib/features/admin/presentation/providers/dispatch_draft_provider.dart:232-233`.
- **Qué hace el código hoy:** Durante la revisión línea por línea se comprobaron varios bloques bien construidos que sirven de cimiento para la remediación:
  1. **Matemática ISO 6346 (`container_validator.dart:9-14,66-80`):** Tabla de letras saltando exactamente 11, 22 y 33, potencias `2^0..2^9`, `% 11` y borde `10 → 0` implementados sin error matemático.
  2. **Separación IEPD previa al IVA (`tms_backbone.dart:391-419`):** `calculateExpenseTaxBreakdown` resta correctamente el IEPD antes de dividir por `1.19`, respetando el Art. 15 D.L. 825 (y trata correctamente el tránsito puro de peajes como 0% IVA).
  3. **Correlativo atómico de cotizaciones (`admin_repository.dart:636-668`):** Usa `runTransaction` en `contadores/cotizaciones_${idEmpresa}_$year` generando `COT-YYYY-NNN` sin duplicados concurrentes.
  4. **Topes MOP para configuraciones principales (`mop_compliance_service.dart:44,86-127`):** Los límites legales de `45 t` PBV máximo y de configuraciones `690`, `692`, `510`, `630`, `590`, `520` y `420` coinciden con el D.S. N° 158/1980.
  5. **Resolución de unidad auxiliar en cabina (`expense_form_screen.dart:28-62`):** Prioriza rampla del viaje activo → rampla vinculada al tracto → rígido/van frigorífico, evitando asignar Genset a un tractocamión puro.
  6. **Aislamiento de borrador de despacho (`dispatch_draft_provider.dart:232-233`):** Separa `SharedPreferences` por `idEmpresa` y `uid` (a replicar en `trip_draft_provider.dart`).
- **Qué exige la contabilidad/normativa chilena (o la lógica matemática):** Preservar estos aciertos intactos y replicar sus patrones (transacción de correlativos, fórmula IEPD antes de IVA, aislamiento multi-tenant) en el resto de los módulos defectuosos.
- **Ejemplo numérico real:** Para el contenedor real `MSMU383669-1`: suma ponderada = `24×1 + 30×2 + 24×4 + 32×8 + 3×16 + 8×32 + 3×64 + 6×128 + 6×256 + 9×512 = 7.844`; `7.844 % 11 = 1` → coincide 100% con el dígito verificador `1`.
- **Impacto en la vida real:** **Reduce el tiempo de remediación: no hace falta reescribir la app desde cero, sino corregir las fórmulas rotas, unificar el motor financiero y sellar las brechas legales.**
- **Corrección exacta recomendada:** Mantener estos módulos como referencia, agregándoles cobertura de regresión al corregir los hallazgos P0–P2.
- **¿Bloquea vender a clientes externos?** `NO — Mejora recomendada`

---

## Sección 9 — Semáforo General Contable y Normativo

| Pilar Auditado | Nota (1–10) | Estado | Veredicto Honesto |
|---|---:|:---:|---|
| 1. Tributación Chilena (IVA 19%, IEPD, F29, Parseo CLP) | **3.0 / 10** | 🔴 ROJO | Viajes despachados desaparecen de F29 (`Timestamp` vs `String`), cancelados tributan IVA, boletas/sueldos fabrican IVA crédito, tramos Ley 19.764 están equivocados y `150.000` se parsea como `$150`. **No apto para declarar F29 sin revisión contable manual.** |
| 2. Remuneraciones, Comisiones y Código del Trabajo | **2.5 / 10** | 🔴 ROJO | Habilita subdeclaración ilegal (`baseImponible: Sueldo Base`), paga doble viáticos, rompe relevos entre Web y APK, omite Semana Corrida/IUSC/UF/Ley 21.735 y Art. 25 bis falla tras 150 jornadas. **Alto riesgo ante DT/PreviRed.** |
| 3. Consistencia de Rentabilidad (8 Módulos) | **4.0 / 10** | 🔴 ROJO | El Cotizador no cuadra su propia suma en pantalla ni su tarifa mínima, filtrar 1 camión carga toda la nómina, PDF mensual hace crash (`h['f29']`) y conviven 3 definiciones distintas de margen. |
| 4. Liquidaciones, Correlativos y Conciliación Ziyu | **3.5 / 10** | 🔴 ROJO | Permite re-liquidar viajes ya facturados/pagados, eliminar facturas sin NC, oculta el uploader Ziyu, compara patente vs `vehicleId`, sobrescribe Neto con Total Bruto y vuelve positivas las notas de crédito. |
| 5. Normativa Vial MOP D.S. 158, ISO 6346 y RUT | **5.0 / 10** | 🟡 ÁMBAR | Topes principales MOP y matemática ISO 6346 están bien, pero omitir tara de contenedor (+2,2 a +5,8 t) y combustible expone a multas en romana, `8x4` da `-14 t` y no existe validación RUT Módulo 11. |
| 6. Estanque Digital, km/L y Auxiliar/Genset | **3.5 / 10** | 🔴 ROJO | Cabina pierde cargas parciales (infla `km/L` 2×), Genset suma cargas desde 2020 clavado en 100%, combustible auxiliar contamina eficiencia y `onTripFinished` duplica el odómetro (`2 × totalKm`). |
| 7. Constantes Hardcodeadas y Transición 2027 | **3.0 / 10** | 🔴 ROJO | Fallbacks de 2024/ene-2026 (`UTM 65000`, `IMM 539000`, `Mutual 0.90%`, `SIS 1.49%`), sin UF ni honorarios, feriados sin 19-sep-2027 ni 2028+, API sin timeout ni aviso de fallo. |
| 8. Tests de Negocio y Cloud Functions | **3.0 / 10** | 🔴 ROJO | `onTripFinished` duplica/triplica odómetros y filtra sin `idEmpresa`; los tests verdes aprueban remanente sin UTM y MOP sin contenedor, con 0% cobertura en sueldos, comisiones y Ziyu. |

### Veredicto Global Fase 2: **3.4 / 10 — 🔴 NO APTO PARA VENDER A CLIENTES EXTERNOS EN SU ESTADO ACTUAL**
Bitácora TMS tiene una visión operativa excelente y aciertos técnicos reales (`CNT-041`), pero **no puede comercializarse como SaaS contable/tributario/laboral en Chile mientras existan los 18 hallazgos `[CRÍTICO]`**. Un cliente externo que confíe en el F29, las liquidaciones de sueldo, la conciliación Ziyu, el cotizador o el control de peso MOP sufriría descuadres inmediatos de caja, reclamos de choferes y riesgo serio de multas del SII, Dirección del Trabajo y MOP. La buena noticia es que la arquitectura es rescatable: una fase de remediación disciplinada sobre los ítems **P0** (≈ 2–3 semanas de ingeniería + validación de contador auditor) lleva el producto a un nivel comercialmente defendible.

---

## Sección 10 — Tabla de Verificación Exacta de Conteo

Verificación 1 a 1 contra todas las fichas `### CNT-XXX` documentadas arriba (`CNT-001` a `CNT-041`):

| Severidad | Cantidad | IDs Exactos | Bloqueantes SaaS (`SÍ`) | No Bloqueantes (`NO`) |
|---|---:|---|---:|---:|
| **`[CRÍTICO]`** | **18** | `CNT-001`, `CNT-002`, `CNT-003`, `CNT-004`, `CNT-005`, `CNT-006`, `CNT-012`, `CNT-013`, `CNT-014`, `CNT-015`, `CNT-016`, `CNT-021`, `CNT-026`, `CNT-027`, `CNT-029`, `CNT-033`, `CNT-034`, `CNT-039` | 18 | 0 |
| **`[ALTO]`** | **15** | `CNT-007`, `CNT-008`, `CNT-009`, `CNT-010`, `CNT-017`, `CNT-018`, `CNT-019`, `CNT-022`, `CNT-023`, `CNT-024`, `CNT-030`, `CNT-031`, `CNT-035`, `CNT-037`, `CNT-040` | 8 | 7 |
| **`[MEDIO]`** | **6** | `CNT-011`, `CNT-020`, `CNT-025`, `CNT-028`, `CNT-032`, `CNT-036` | 0 | 6 |
| **`[BAJO]`** | **1** | `CNT-038` | 0 | 1 |
| **`[INFORMATIVO]`** | **1** | `CNT-041` | 0 | 1 |
| **TOTAL** | **41** | **`CNT-001` .. `CNT-041`** | **26** | **15** |

**Desglose por clasificación obligatoria:**
- **`BUG DE FÓRMULA`:** **24** (`CNT-001`, `CNT-002`, `CNT-006`, `CNT-008`, `CNT-009`, `CNT-011`, `CNT-013`, `CNT-015`, `CNT-018`, `CNT-020`, `CNT-021`, `CNT-022`, `CNT-023`, `CNT-024`, `CNT-026`, `CNT-027`, `CNT-028`, `CNT-030`, `CNT-033`, `CNT-034`, `CNT-035`, `CNT-036`, `CNT-039`, `CNT-040`).
- **`BRECHA LEGAL`:** **13** (`CNT-003`, `CNT-004`, `CNT-005`, `CNT-007`, `CNT-010`, `CNT-012`, `CNT-014`, `CNT-016`, `CNT-017`, `CNT-029`, `CNT-031`, `CNT-032`, `CNT-037`).
- **`FALTA DE ETIQUETA`:** **4** (`CNT-019`, `CNT-025`, `CNT-038`, `CNT-041`).
- **Suma:** `24 + 13 + 4 = 41` (**100% cuadratura exacta**).

---

## Sección 11 — Matriz Comparativa de Rentabilidad (Los 8 Módulos Lado a Lado)

| # | Módulo (`archivo`) | Fuente de Ingreso | ¿Excluye Cancelado / Borrador / Prog.? | Base (Neto vs Bruto) | Diésel | Peajes | Comisión Chofer | Desgaste / Mantención | Gastos Fijos y Sueldo Base | Fórmula de Utilidad y Margen % |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | **Cotizador** (`cotizador_screen.dart`, `cotizador_provider.dart` → `calculateTripQuote`) | `tarifaPropuesta` (manual) | N/A (cotización) | **Mixto confuso:** Ingreso neto, pero UI muestra IVA Débito/Crédito sobre total que no los suma | `litros × precioDieselNeto - recupLey19764` (**doble rebaja IEPD**, UTM fija `65000`) | `peajes × (idaVuelta ? 2 : 1)` (100% costo) | Solo `% Global` (**ignora** regla individual chofer y fijo tramo) | `kmTotal × ($/km camión o reglas)` | Solo sueldo fijo diario chofer (`mensual / 22 × días`); **omite gastos fijos empresa y PPM** | `margenNetoReal / tarifaPropuesta × 100` (sobre venta; `tarifaMinimaSugerida` circular) |
| 2 | **Despacho Central** (`dispatch_central_view.dart:2645-2661`) | `tarifa` del form (`tarifaFlete`) | N/A (pre-despacho) | **Neto estimado** (sin IVA ni Ley 19.764) | `(kmEst / rendimientoTeórico) × dieselRef` (ignora `ultimoRendimientoReal`) + Genset `horas × L/h` | `peajesEst` manual | Cascada 3 niveles (preview) | `kmEst × ($/km camión o $49 fijo)` (ignora `maintenanceRules`) | **NO incluye** sueldo base, leyes sociales, viáticos ni gastos fijos | `(tarifa - diesel - aux - peajes - comision - desgaste) / tarifa × 100` (etiquetado `"Margen Neto"`) |
| 3 | **KPI Dashboard** (`kpi_dashboard_view.dart` → `financialSummaryProvider`) | `sum(value + extra + sobreEstadia)` donde `isOperativo` | **NO** (incluye Cancelado, Borrador, Prog., En Ruta; pierde `Timestamp`) | **P&L Neto** / **Caja Bruta** (fondo mantención mezcla provisión neta vs taller **bruto**) | Real `gastos` vía `TmsBackbone` (IEPD fijo `1,5 UTM`, sin MEPCO/Genset) | Real `gastos` (`ivaCredito = 0`) | `calculateMonthlyEmployerCost` (ignora relevos, usa `idChofer` actual) | En P&L usa gastos reales neto; aparte calcula provisión teórica $/km | Incluye `gastos` reales (todos) + **100% nómina empresa** (incluso al filtrar 1 camión!) | Op: `(IngNeto - GastosNeto - Personal) / IngNeto × 100`; Caja: `FlujoReal / IngBruto × 100` |
| 4 | **Analytics** (`analytics_view.dart` → `trendProvider`, `routeProfitabilityProvider`, `topClientsProvider`) | `RouteProfitability`: `value + extra + sobreEstadia`; `TopClients`: solo `value` | **NO** (ni en tendencias ni en rutas ni en top clientes) | **ROTO en tendencia:** `ingresosNetos` (Neto) vs `gastosBrutos` (Bruto s/personal) vs `resultadoOp` (Neto c/personal) | Prorrateo por km del `netoOperativo` real de cada camión (usa `config.valorUTM`, no `utmHistory`) | Directos por `tripId` + prorrateo por km del camión (`iva = 0`) | `resolveTripCommission` (sin relevos ni `tramoComisionFija`) | **Provisión teórica** `tripKm × $/km` (en vez de taller real!) | Prorrateo sueldo fijo chofer por días con viaje (**bucle infinito si `end < start`**); **omite gastos fijos grales.** | `(Ing - Fuel - Tolls - Viaticos - Personal - MantTeórica) / Ing × 100` (sobre venta) |
| 5 | **Matriz Eficiencia Choferes** (`driver_efficiency_matrix_view.dart`) | No calcula rentabilidad `$`; evalúa `RoadMasterScore` y desempeño | **NO** (`t.status != 'En Ruta'` incluye Cancelado/Programado) | N/A (puntaje `0–100` + `km/L`) | Full Tank `rendimientoTramo` (**NO excluye `AUXILIAR`**!) | No evalúa | No evalúa | Penaliza `-5` por incidencia mecánica/neumática | No evalúa | Puntaje `0–100` (`base 100 - penalizaciones + 5 bono`); diverge de `driver_profile_screen.dart` |
| 6 | **Informes Mensuales** (`monthly_reports_view.dart` + `monthly_report_exporter.dart`) | `financialSummaryProvider` + `routeProfitability` + `vehicleStats` | **NO** (ni en P&L ni en CSV detalle viajes) | P&L Neto; **tabla PDF histórica mezcla Neto con `gastosBrutos`**; `vehicleStats` resta taller **bruto** | Real vía `TmsBackbone`; en `vehicleStats` **suma litros Auxiliar al camión** | Real `gastos` (`iva = 0`) | `calculateMonthlyEmployerCost` (100% empresa al filtrar 1 camión; diverge de `remuneraciones_view` en viáticos) | Provisión teórica vs taller **bruto** (`saldoMantenimiento`) | 100% nómina empresa + gastos fijos en `gastos` (PDF **hace crash en `h['f29']`**; export ignora filtro camión) | Op: `resultadoOp / IngNeto × 100`; Rutas: `netMargin / totalIncome × 100` (etiquetado `"Margen Bruto"`) |
| 7 | **Cierre Mensual F29** (`cierre_mensual_service.dart` → `calculateCompanySummary`) | `sum(value + extra + sobreEstadia)` donde `isOperativo` | **NO** (incluye Cancelado/Prog.; pierde `Timestamp` de viajes iniciados) | **P&L Neto + F29 + Caja Bruta** (remanente IVA nominal sin reajuste UTM) | Real `gastos` con `utmHistory[mKey]` (sin MEPCO, sin separar Genset Ley 18.502) | Real `gastos` (`iva = 0`) | Recalcula con **choferes y sueldos ACTUALES** al recalcular meses pasados! | En P&L usa gastos reales neto | Gastos reales + nómina actual retroactiva (meses cerrados **no son inmutables**) | Mismo `calculateCompanySummary` (sin retención honorarios ni IUSC en F29) |
| 8 | **Asistente IA** (`ai_analytic_service.dart:103-110,148-154`) | Recibe `RouteProfitability.totalIncome` | **NO** (hereda bugs de `RouteProfitability`) | **Neto de ruta** (con mantenimiento teórico, **sin gastos grales. empresa**) | Incluido en `netMargin` y `cpk` (`RouteProfitability`) | Incluido en `netMargin` y `cpk` | Incluido en `totalPersonal` (sin relevos) | Provisión teórica `$/km` (no taller real) | Solo sueldo fijo prorrateado chofer; **omite gastos generales/fijos empresa y F29** | Envía `margen`, `porcentaje` y `cpk = totalCostosRuta / totalKm` a Groq Llama 3 como "salud financiera de la flota" |

---

## Sección 12 — Tabla Maestra de Constantes Económicas y Legales Hardcodeadas

| # | Archivo:Línea | Constante / Parámetro | Valor Actual | ¿Configurable por Usuario? | Riesgo 2027 / Normativo Chile |
|---:|---|---|---:|:---:|---|
| 1 | `company_config_model.dart:41,114`; `conductores_view.dart:556`; `config_admin_view.dart:195` | `sueldoMinimo` (IMM) | `539.000` CLP | Sí (manual) | **CRÍTICO (YA OBSOLETO):** Desde 1-may-2026 es **`$553.553`** (Ley 21.830) y vuelve a reajustar por IPC el **1-ene-2027**. Afecta tope gratificación (`4,75 IMM/12`) y base legal. |
| 2 | `company_config_model.dart:47,120`; `config_admin_view.dart:201` | `valorUTM` fallback | `65.000` CLP | Sí (+ API sin timeout; ignorado en cotizador) | **CRÍTICO:** Valor de inicio 2024 (~`$69.500–$70.000` dic-2026; >`$71.500` en 2027). Subestima IEPD Ley 19.764 y rompe reajuste Art. 27 si falla API. |
| 3 | `company_config_model.dart:44,117`; `config_admin_view.dart:197` | `tasaSIS` | `1.49%` | Sí (manual) | **CRÍTICO:** Tasa 2023–2024. Ley 21.735 (Reforma Previsional) llevó el aporte empleador a **3,5%** desde ago-2026 (absorbiendo SIS) y vuelve a subir en **ago-2027**. |
| 4 | `company_config_model.dart:43,116`; `config_admin_view.dart:198` | `tasaMutual` | `0.90%` | Sí (manual) | **ALTO:** Omite `0,03%` Ley SANNA (base mínima `0,93%`) y tasa adicional D.S. 110 transporte carga (`+2,55%` → estándar **`3,48%`**). |
| 5 | `company_config_model.dart:57,130`; `config_admin_view.dart:525,539-543`; `admin_provider.dart:514`; `chilean_financial_calculator.dart:289,691` | `porcentajeRecuperacionIepd` (Ley 19.764) | `80.0%` (`[80, 50, 31]`; fallback `0.80`) | Parcial (sin `70%`, `52.5%` ni `0%`) | **CRÍTICO:** Tramos ilegales (`50%` no existe; faltan `70%`, `52,5%` y `0%`); sujeto además a prórrogas presupuestarias 2027. |
| 6 | `tms_backbone.dart:391`; `chilean_financial_calculator.dart:692` | Tasa base IEPD Diésel | `1.5 UTM / 1.000 L` | **NO** | **ALTO:** Solo modela componente base; ignora componente variable semanal **MEPCO** (Ley 20.765). |
| 7 | `chilean_financial_calculator.dart:259,368,656,660`; `tms_backbone.dart:185,367,404,428`; `cotizador_screen.dart:692`; `cotizacion_pdf_service.dart:44` | Tasa IVA | `19%` (`0.19` / `1.19`) | **NO** | **MEDIO:** Correcta para carga nacional (D.L. 825), pero impide facturar/cotizar transporte internacional exento (0%). |
| 8 | `chilean_financial_calculator.dart:61,165` | Factor tope Gratificación Art. 50 CT | `25%`, tope `4.75 × IMM / 12` | **NO** | **BAJO:** Fórmula legal permanente Art. 50 CT, pero depende de tener `IMM` 2026/2027 actualizado. |
| 9 | `chilean_financial_calculator.dart:87,133,205`; `pdf_generator.dart:164` | Seguro Cesantía (AFC) | `3.0%` PF / `2.4%` Ind. empleador; `0.6%` trabajador | **NO** | **ALTO:** Falta tope imponible UF (~135,1 UF) y contrato obra/faena; PDF imprime `0.6%` incluso en Plazo Fijo. |
| 10 | `chilean_financial_calculator.dart:124,194`; `conductores_view.dart:563` | `tasaAFP` fallback | `10.58%` | Sí (por chofer) | **MEDIO:** Corresponde solo a AFP Modelo; comisiones cambian por licitación de cartera 2025–2027 y falta tope UF (~89,9 UF). |
| 11 | `chilean_financial_calculator.dart:128,199`; `conductores_view.dart:564` | `tasaSalud` fallback | `7.0%` | Sí (por chofer) | **MEDIO:** Solo soporta porcentaje (FONASA); no soporta planes Isapre en **UF** ni tope imponible UF. |
| 12 | `company_config_model.dart:56,129`; `config_admin_view.dart:205` | `tasaPPM` | `1.5%` | Sí (manual) | **MEDIO:** En Pro PyME 14 D N°3 la tasa legal parte en `0,25%`–`0,5%`; cambia cada abril tras Operación Renta F22. |
| 13 | `company_config_model.dart:49,122`; `tms_backbone.dart:174`; `cotizador_screen.dart:121,210`; `config_admin_view.dart:202`; `dispatch_central_view.dart:2648` | `precioDieselNeto` fallback | `800` CLP/L | Sí (manual/historial) | **ALTO:** Muy inferior al valor real 2026–2027; sesga cotizaciones si falta carga de precios. |
| 14 | `company_config_model.dart:45,118` vs `config_admin_view.dart:199` | `porcentajeComision` default | `0.0%` vs **`10.0%`** | Sí (manual) | **ALTO (BUG):** Discrepancia entre modelo (`0.0`) y guardado en pantalla (`10.0` si queda vacío o con coma decimal). |
| 15 | `chilean_financial_calculator.dart:99-100,114-115`; `tms_backbone.dart:241-242`; `conductores_view.dart:557-558`; `monthly_summary_screen.dart:451,783` | Viático Local / Largo fallback | `6.500` / `10.000` CLP | Sí (por chofer) | **MEDIO:** Sin reajuste IPC anual ni configuración global de empresa. |
| 16 | `company_config_model.dart:42,115`; `config_admin_view.dart:196` | `umbralKilometrosViatico` | `100` km | Sí (manual) | **BAJO:** Parámetro interno configurable. |
| 17 | `company_config_model.dart:52,125`; `config_admin_view.dart:203` | `diasLaboralesMes` | `22` días | Sí (manual) | **MEDIO:** Transporte interurbano (Art. 25 bis) suele operar 24–26 días/mes (incluyendo sábados). |
| 18 | `vehicle_model.dart:82,180`; `tms_backbone.dart:203`; `fuel_performance_service.dart:166`; `dispatch_central_view.dart:2651` | `rendimientoKmPorLitro` default | `2.5` km/L | Sí (por vehículo) | **BAJO:** Razonable para tracto cargado; requiere calibración por flota. |
| 19 | `dispatch_central_view.dart:2657` | Desgaste fallback `maintPerKm` | `49.0` CLP/km | **NO** (ignora `maintenanceRules`) | **MEDIO:** Costo por km desactualizado frente a neumáticos/repuestos 2026–2027; diverge de `TmsBackbone.resolveMaintenanceCostPerKm`. |
| 20 | `vehicle_model.dart:84,88,93,96,97` | Estanque / Reserva / Auxiliar / Ralentí | `600 L` / `120 L` / `2.5 L/h` / `2.0 L/h` / `20 min` | Parcial (por vehículo) | **BAJO:** Adecuados como default si se validan `> 0`. |
| 21 | `mop_compliance_service.dart:44,72-142,168` | Topes MOP D.S. 158 (PBV y ejes) | `45.0 t` PBV; `7/11/16/18/22/23/25/29 t`; tol. `0.01 t` | **NO** (norma legal) | **ALTO:** Falta `8x4 (32 t)`, `2RS (14 t)`, `3RS (19 t)`, `2RS+RD (21 t)` y taras de contenedor/combustible. |
| 22 | `chilean_holidays.dart:5-59` | Calendario Feriados Chile | Años `2025–2027` (falta `2027-09-19`) | **NO** | **ALTO:** Desde **1-ene-2028 devuelve 0 feriados** y ya omite el 19 de septiembre de 2027. |
| 23 | `dispatch_availability_service.dart:151-274` | Tope horas Art. 25 bis | `180 h/mes` | Toggle estricto (`false`) | **ALTO:** Omite `88 h` espera, `5 h` conducción continua, `2 h` pausa y `8 h/24 h` (Ley 21.561). |
| 24 | `cotizador_screen.dart:512-515,796-797`; `company_config_model.dart:53` | Semáforo margen / objetivo | `25%` verde / `10%` amarillo | Parcial (semáforo fijo) | **BAJO:** El semáforo visual ignora `config.margenObjetivoCotizacion`. |
| 25 | `admin_provider.dart:325`; `remuneraciones_view.dart:118`; `liquidaciones_admin_view.dart:216` | Ventana histórica meses | `6` meses | **NO** | **ALTO:** Trunca remanentes IVA >6 meses y bloquea consultas anuales (SII exige 6 años). |
| 26 | **Ausentes en todo el sistema** | **UF, Topes Imponibles UF, Tabla IUSC (UTM), Honorarios (`15.25%` 2026 / `16.0%` 2027), Ley 21.735** | *No implementados* | **NO** | **CRÍTICO EN 2026–2027:** Impide cuadrar F29 completo, PreviRed, LRE e Isapres UF. |

---

## Sección 13 — Tabla Priorizada de Remediación (P0 a P3 — Solo Plan, Sin Modificar Código)

| Prioridad | Horizonte | Hallazgos Incluidos | Acción Técnica Exacta | Criterio de Salida (Verificación) |
|---|---|---|---|---|
| **P0 — Bloqueantes de Datos, SII y Caja** | Semana 1 (antes de cualquier cliente) | `CNT-001`, `CNT-002`, `CNT-006`, `CNT-015`, `CNT-026`, `CNT-027`, `CNT-039` | 1. Unificar tipo `startDate` (eliminar `serverTimestamp()` mixto) y migrar docs existentes.<br>2. Crear `isRealizadoOperativo` y aplicarlo en F29, P&L, comisiones, viáticos y Ziyu.<br>3. Reescribir `NumberUtils.parseClpInt` / `parseClDecimal` y erradicar `double.tryParse` crudo.<br>4. Corregir filtro `±1 día` en viáticos y descontar viáticos ya pagados del sueldo líquido.<br>5. Endurecer `createLiquidacion` (solo `'Finalizado'`, correlativo atómico, bloquear borrado de facturadas).<br>6. Reparar `ZiyuService` y `ZiyuConciliationView` (`fileName: null`, resolver patente por vehículo, Neto vs Total, Estado, signos negativos).<br>7. Eliminar doble incremento de odómetro (dejar una sola fuente idempotente con `idEmpresa`). | 100% viajes despachados aparecen en F29; 0 viajes cancelados tributan; `"150.000"` guarda `150000`; 0 doble pago viáticos; 0 doble facturación; odómetro suma `1 × totalKm`. |
| **P1 — Brechas Legales SII, DT, MOP y Consistencia Financiera** | Semanas 2–3 (pre-comercialización SaaS) | `CNT-003`, `CNT-004`, `CNT-005`, `CNT-007`, `CNT-008`, `CNT-012`, `CNT-013`, `CNT-014`, `CNT-016`, `CNT-017`, `CNT-019`, `CNT-021`, `CNT-022`, `CNT-024`, `CNT-029`, `CNT-031`, `CNT-033`, `CNT-034`, `CNT-037` | 1. Agregar `tipoDocumento` (bloquear IVA crédito en Boletas/Sueldos/Arriendos exentos; habilitar IVA en Seguros).<br>2. Corregir tramos Ley 19.764 (`0 / 31 / 52,5 / 70 / 80%`) y separar diésel Auxiliar/Genset (Ley 18.502 / D.S. 311) + PBV ≥ 3.860 kg.<br>3. Implementar reajuste UTM Art. 27 del remanente IVA y bloqueo inmutable de meses cerrados con snapshots.<br>4. Eliminar opción ilegal `'Imponer sobre Sueldo Base'` y toggles libres; etiquetar/completar nómina (Semana Corrida, IUSC, topes UF, Ley 21.735, Mutual 3,48%, Art. 54 CT) y unificar relevos Web ↔ APK.<br>5. Poner retro-viajes en estado `'Pendiente_Aprobacion'`.<br>6. Corregir query jornadas Art. 25 bis (quitar `.limit(150)` sin orden) y separar espera/conducción.<br>7. Corregir desglose y `tarifaMinimaSugerida` del Cotizador, prorrateo de nómina al filtrar 1 camión y crash PDF `h['f29Empresa']`.<br>8. Sumar tara de contenedor + combustible en MOP D.S. 158; implementar `ChileanRutValidator` Módulo 11.<br>9. Corregir Full Tank cabina (cargas intermedias + doble tap + `L/h`) y `ultimoLlenadoFechaAuxiliar`.<br>10. Agregar timeout + UF + alerta de indicadores en `TaxIndicatorService` y actualizar defaults 2026–2027. | Cuadratura exacta contra F29 SII de prueba, liquidación PreviRed de prueba, pesaje MOP con contenedor Reefer, relevo 60/40 idéntico Web↔APK y PDF mensual sin crash. |
| **P2 — Exactitud Analítica, Fechas, MOP Avanzado y Tests** | Semanas 4–5 | `CNT-009`, `CNT-010`, `CNT-011`, `CNT-018`, `CNT-020`, `CNT-023`, `CNT-025`, `CNT-028`, `CNT-030`, `CNT-032`, `CNT-035`, `CNT-036`, `CNT-040` | 1. Unificar `_netPricePerLiter` y fórmula diésel del cotizador con IEPD.<br>2. Agregar fletes exentos internacionales, retención honorarios (`15,25%`/`16%`) y `customIva` en cargos TAG.<br>3. Corregir DST (`DateTime(y,m,d+1)`), feriados dinámicos (incluir 19-sep-2027 y 2028+) y bucle infinito `endDate < startDate`.<br>4. Corregir `8x4 (32 t)`, ejes `2RS`/`3RS`/`2RS+RD`, categorías ISO `J/Z/R` y validación ISO en Despacho/Cierre.<br>5. Separar `AUXILIAR` de `km/L` y Road Master Score; corregir cierre de jornada/peajes ida-vuelta y bloqueo de ramplas.<br>6. Unificar Neto vs Bruto en gráficos/PDF/mantenimiento, corregir CSV `es_CL` + BOM + `.round()`.<br>7. Construir suite de tests de regresión contable/laboral/vial chilena con casos oficiales SII/DT/MOP. | Suite unitaria de >80 casos contables/laborales/MOP en verde, 0 diferencias >`$1` entre PDF/CSV/pantalla y 0 contaminación Genset→Tracto. |
| **P3 — Desacoplamiento SaaS Multi-Tenant** | Semana 6 | `CNT-038`, `CNT-041` | 1. Parametrizar marca, logo, mandantes y geocercas por `idEmpresa` (eliminar `'HEIRLOG-TMS'`, `'MEDLOG TRUCK'` y terminales Biobío hardcodeados).<br>2. Alinear alias de `DistanceService` con `RouteMissionService.deliveryCatalog` y quitar fallback `kmMinimo` para destinos desconocidos. | Onboarding limpio para una empresa nueva en Valparaíso/Antofagasta sin referencias a otro tenant. |
