import 'dart:typed_data';

import 'package:spreadsheet_decoder/spreadsheet_decoder.dart';

import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/rut_validator.dart';
import '../../../../core/utils/security_utils.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../../trips/domain/models/vehicle_spec_catalog.dart';
import '../../data/repositories/admin_repository.dart';
import '../models/client_tariff_model.dart';
import '../models/company_config_model.dart';
import '../models/recurring_expense_model.dart';
import 'antifraud_guard_service.dart';

/// Error de validación por fila en la importación Excel de carga inicial (`B09B`).
class ExcelImportError {
  final String hoja;
  final int fila;
  final String motivo;

  const ExcelImportError({
    required this.hoja,
    required this.fila,
    required this.motivo,
  });

  @override
  String toString() => '[$hoja · Fila $fila] $motivo';
}

/// Patch opcional extraído de la hoja `1_EMPRESA` (solo campos válidos no vacíos).
class CompanyBootstrapPatch {
  final String? razonSocial;
  final String? nombreFantasia;
  final String? rut;
  final String? giro;
  final String? direccion;
  final String? correoAdmin;
  final String? telefono;
  final String? tipoOperacion;
  final double? porcentajeRecuperacionIepd;
  final double? viaticoDiaHabil;
  final double? viaticoFestivo;
  final double? tasaPpm;

  const CompanyBootstrapPatch({
    this.razonSocial,
    this.nombreFantasia,
    this.rut,
    this.giro,
    this.direccion,
    this.correoAdmin,
    this.telefono,
    this.tipoOperacion,
    this.porcentajeRecuperacionIepd,
    this.viaticoDiaHabil,
    this.viaticoFestivo,
    this.tasaPpm,
  });

  int get populatedFieldsCount {
    int c = 0;
    if (razonSocial != null) c++;
    if (nombreFantasia != null) c++;
    if (rut != null) c++;
    if (giro != null) c++;
    if (direccion != null) c++;
    if (correoAdmin != null) c++;
    if (telefono != null) c++;
    if (tipoOperacion != null) c++;
    if (porcentajeRecuperacionIepd != null) c++;
    if (viaticoDiaHabil != null) c++;
    if (viaticoFestivo != null) c++;
    if (tasaPpm != null) c++;
    return c;
  }

  bool get isEmpty => populatedFieldsCount == 0;

  bool get hasFiscalChanges =>
      porcentajeRecuperacionIepd != null || tasaPpm != null;
}

/// Conductor en modo `APP MÓVIL` detectado en `3_CONDUCTORES`:
/// no se crean cuentas Firebase Auth falsas; se informa al Admin para enviarle invitación.
class DriverInvitationCandidate {
  final int fila;
  final String nombre;
  final String rut;
  final String email;
  final String? telefono;
  final String? tipoContrato;
  final String? patenteHabitual;
  final double? sueldoBase;
  final double? porcentajeComision;

  const DriverInvitationCandidate({
    required this.fila,
    required this.nombre,
    required this.rut,
    required this.email,
    this.telefono,
    this.tipoContrato,
    this.patenteHabitual,
    this.sueldoBase,
    this.porcentajeComision,
  });
}

/// Conductor `SOLO WEB` validado y listo para persistirse como Chofer Pasivo.
class ImportedPassiveDriver {
  final int fila;
  final UserModel user;
  final String? telefono;
  final double? colacion;
  final double? movilizacion;
  final String? afpLabel;
  final String? saludLabel;

  const ImportedPassiveDriver({
    required this.fila,
    required this.user,
    this.telefono,
    this.colacion,
    this.movilizacion,
    this.afpLabel,
    this.saludLabel,
  });
}

/// Gasto fijo mensual validado desde `5_GASTOS_FIJOS`, normalizado a bruto cuando es afecto.
class ImportedRecurringExpense {
  final int fila;
  final RecurringExpenseModel expense;
  final String tipoDocumento;
  final bool montoIngresadoNeto;
  final int? diaVencimiento;
  final String? patenteOriginal;

  const ImportedRecurringExpense({
    required this.fila,
    required this.expense,
    required this.tipoDocumento,
    required this.montoIngresadoNeto,
    this.diaVencimiento,
    this.patenteOriginal,
  });
}

/// Plan completo, validado e inmutable generado por [TenantExcelImporterService].
class TenantExcelImportPlan {
  final String idEmpresa;
  final CompanyBootstrapPatch? empresaPatch;
  final List<VehicleModel> vehicles;
  final List<ImportedPassiveDriver> passiveDrivers;
  final List<DriverInvitationCandidate> requierenInvitacion;
  final List<ClientTariffModel> clients;
  final List<ImportedRecurringExpense> recurringExpenses;
  final List<ExcelImportError> errors;
  final int totalRowsScanned;
  final List<String> detectedSheets;
  final List<String> ignoredSheets;
  final String? fatalError;

  const TenantExcelImportPlan({
    required this.idEmpresa,
    this.empresaPatch,
    this.vehicles = const [],
    this.passiveDrivers = const [],
    this.requierenInvitacion = const [],
    this.clients = const [],
    this.recurringExpenses = const [],
    this.errors = const [],
    this.totalRowsScanned = 0,
    this.detectedSheets = const [],
    this.ignoredSheets = const [],
    this.fatalError,
  });

  bool get hasFatalError => fatalError != null && fatalError!.trim().isNotEmpty;

  bool get hasCompanyPatch => empresaPatch != null && !empresaPatch!.isEmpty;

  int get ownVehiclesCount =>
      vehicles.where((v) => v.especificacionesTecnicas['esTercerizado'] != true).length;

  int get thirdPartyVehiclesCount =>
      vehicles.where((v) => v.especificacionesTecnicas['esTercerizado'] == true).length;

  int get totalTariffRoutes =>
      clients.fold<int>(0, (acc, c) => acc + c.tramosContratados.length);

  int get totalValidRecords =>
      (hasCompanyPatch ? 1 : 0) +
      vehicles.length +
      passiveDrivers.length +
      clients.length +
      recurringExpenses.length;

  bool get hasImportableRecords => !hasFatalError && totalValidRecords > 0;

  bool get hasFiscalConfigChanges =>
      (empresaPatch?.hasFiscalChanges ?? false) || recurringExpenses.isNotEmpty;

  List<ExcelImportError> errorsForSheet(String sheetName) =>
      errors.where((e) => e.hoja == sheetName).toList(growable: false);

  /// Estima el total de escrituras Firestore que requiere este plan (para chunking <= 450).
  int estimateWriteOperations() {
    if (!hasImportableRecords) return 0;
    int ops = 0;
    if (hasCompanyPatch) ops++; // empresas/{id}
    if (hasCompanyPatch || recurringExpenses.isNotEmpty) ops++; // configuraciones_empresa/{id}
    ops += vehicles.length;
    ops += passiveDrivers.length;
    ops += clients.length;
    ops += 1; // auditoria resumen único
    return ops;
  }

  /// Divide cualquier lista en chunks seguros de tamaño <= [TenantExcelImporterService.maxBatchOps].
  static List<List<T>> chunkList<T>(
    List<T> items, {
    int chunkSize = TenantExcelImporterService.maxBatchOps,
  }) {
    if (items.isEmpty) return const [];
    final safeChunk = chunkSize.clamp(1, TenantExcelImporterService.maxBatchOps);
    final chunks = <List<T>>[];
    for (int i = 0; i < items.length; i += safeChunk) {
      final end = (i + safeChunk < items.length) ? i + safeChunk : items.length;
      chunks.add(items.sublist(i, end));
    }
    return chunks;
  }
}

/// Servicio puro y testeable de parseo y validación de la plantilla Excel
/// `HEIRLOG_TMS_Plantilla_Carga_Inicial_v1.xlsx` por tenant (`B09B` / `SEC-028`).
class TenantExcelImporterService {
  static const int maxFileBytes = 2 * 1024 * 1024; // 2 MB (SEC-028)
  static const int maxTotalRows = 500; // 500 filas totales entre hojas (SEC-028)
  static const int maxBatchOps = 450; // Máximo operaciones por WriteBatch

  static const String sheetEmpresa = '1_EMPRESA';
  static const String sheetFlota = '2_FLOTA';
  static const String sheetConductores = '3_CONDUCTORES';
  static const String sheetClientes = '4_CLIENTES_TARIFARIO';
  static const String sheetGastosFijos = '5_GASTOS_FIJOS';

  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
  static final RegExp _percentInTextRegex = RegExp(r'(\d+(?:[.,]\d+)?)\s*%');
  static final RegExp _nonAlnumRegex = RegExp(r'[^a-zA-Z0-9]+');
  static final RegExp _multiUnderscoreRegex = RegExp(r'_+');
  static final RegExp _spacesRegex = RegExp(r'\s+');

  /// Tasas AFP referenciales de Chile (cotización obligatoria 10% + comisión AFP).
  /// [VERIFICAR CON CONTADOR / PREVIRED]
  static const Map<String, double> _afpReferenceRates = {
    'uno': 10.49,
    'modelo': 10.58,
    'planvital': 11.16,
    'habitat': 11.27,
    'capital': 11.44,
    'cuprum': 11.44,
    'provida': 11.45,
  };

  static const List<double> _validLey19764Tiers = [0.0, 31.0, 52.5, 70.0, 80.0];

  /// Genera un ID determinístico para vehículos compatible con `FlotaAdminView` (`${idEmpresa}_${PATENTE}`).
  static String buildVehicleDocId(String idEmpresa, String normalizedPlate) {
    final safeEmp = _safeIdSegment(idEmpresa, maxLen: 48);
    final safePlate = normalizedPlate.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    return '${safeEmp}_$safePlate';
  }

  /// Genera un ID determinístico para clientes/tarifario aislado por tenant.
  static String buildClientDocId(String idEmpresa, String clientKey) {
    final safeEmp = _safeIdSegment(idEmpresa, maxLen: 28);
    final safeKey = _safeIdSegment(clientKey, maxLen: 40);
    return 'cli_${safeEmp}_$safeKey';
  }

  /// Genera un ID determinístico para un gasto fijo recurrente (idempotente al re-importar).
  static String buildRecurringExpenseId({
    required String concepto,
    required String categoria,
    String? normalizedPlate,
  }) {
    final cSlug = _safeIdSegment(concepto, maxLen: 32);
    final tSlug = _safeIdSegment(categoria, maxLen: 16);
    final pSlug = (normalizedPlate != null && normalizedPlate.isNotEmpty)
        ? normalizedPlate.toLowerCase()
        : 'general';
    return 'gf_${cSlug}_${tSlug}_$pSlug';
  }

  /// Normaliza una patente chilena a mayúsculas sin espacios ni guiones.
  static String normalizePlate(String raw) {
    return AntiFraudGuardService.normalizePlate(raw);
  }

  /// Parsea los bytes de un libro `.xlsx` completo y valida límites `SEC-028` (`<= 2 MB`, `<= 500` filas).
  static TenantExcelImportPlan parseWorkbook(
    Uint8List bytes, {
    required String idEmpresa,
  }) {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.length < 3 || cleanEmpresa.length > 80) {
      return TenantExcelImportPlan(
        idEmpresa: cleanEmpresa,
        fatalError: 'El identificador de empresa no es válido para importar datos.',
      );
    }
    if (bytes.isEmpty) {
      return TenantExcelImportPlan(
        idEmpresa: cleanEmpresa,
        fatalError: 'El archivo Excel seleccionado está vacío.',
      );
    }
    if (bytes.length > maxFileBytes) {
      final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(2);
      return TenantExcelImportPlan(
        idEmpresa: cleanEmpresa,
        fatalError:
            'El archivo pesa $mb MB y supera el límite máximo permitido de 2 MB (SEC-028).',
      );
    }

    final SpreadsheetDecoder decoder;
    try {
      decoder = SpreadsheetDecoder.decodeBytes(bytes, update: false);
    } catch (_) {
      return TenantExcelImportPlan(
        idEmpresa: cleanEmpresa,
        fatalError:
            'No se pudo leer el archivo .xlsx. Asegúrate de subir una plantilla Excel (.xlsx) válida y sin contraseña.',
      );
    }

    final tables = <String, List<List<dynamic>>>{};
    decoder.tables.forEach((name, table) {
      tables[name] = table.rows;
    });
    return parseTables(tables, idEmpresa: cleanEmpresa);
  }

  /// Parsea directamente el mapa `nombreHoja -> filas` (útil para tests unitarios y composición).
  static TenantExcelImportPlan parseTables(
    Map<String, List<List<dynamic>>> tables, {
    required String idEmpresa,
  }) {
    final cleanEmpresa = idEmpresa.trim();
    if (cleanEmpresa.length < 3 || cleanEmpresa.length > 80) {
      return TenantExcelImportPlan(
        idEmpresa: cleanEmpresa,
        fatalError: 'El identificador de empresa no es válido para importar datos.',
      );
    }

    final detectedSheets = <String>[];
    final ignoredSheets = <String>[];
    final mappedTables = <String, List<List<dynamic>>>{};

    tables.forEach((rawName, rows) {
      final canonical = _classifySheetName(rawName);
      if (canonical == null) {
        ignoredSheets.add(rawName);
      } else {
        detectedSheets.add(canonical);
        mappedTables[canonical] = rows;
      }
    });

    if (mappedTables.isEmpty) {
      return TenantExcelImportPlan(
        idEmpresa: cleanEmpresa,
        ignoredSheets: ignoredSheets,
        fatalError:
            'No se detectaron hojas de la plantilla HEIRLOG TMS (1_EMPRESA, 2_FLOTA, 3_CONDUCTORES, 4_CLIENTES_TARIFARIO, 5_GASTOS_FIJOS).',
      );
    }

    // Pre-conteo SEC-028: máximo 500 filas reales de datos acumuladas entre todas las hojas
    int totalRowsScanned = 0;
    if (mappedTables.containsKey(sheetEmpresa)) {
      totalRowsScanned += _countEmpresaDataRows(mappedTables[sheetEmpresa]!);
    }
    for (final s in const [sheetFlota, sheetConductores, sheetClientes, sheetGastosFijos]) {
      if (mappedTables.containsKey(s)) {
        totalRowsScanned += _countTabularDataRows(mappedTables[s]!);
      }
    }
    if (totalRowsScanned > maxTotalRows) {
      return TenantExcelImportPlan(
        idEmpresa: cleanEmpresa,
        totalRowsScanned: totalRowsScanned,
        detectedSheets: detectedSheets,
        ignoredSheets: ignoredSheets,
        fatalError:
            'El archivo contiene $totalRowsScanned filas de datos y supera el límite máximo permitido de $maxTotalRows filas totales (SEC-028). Divide la carga en archivos más pequeños.',
      );
    }

    final errors = <ExcelImportError>[];

    CompanyBootstrapPatch? empresaPatch;
    if (mappedTables.containsKey(sheetEmpresa)) {
      empresaPatch = _parseEmpresaSheet(mappedTables[sheetEmpresa]!, errors);
    }

    final vehicles = mappedTables.containsKey(sheetFlota)
        ? _parseFlotaSheet(mappedTables[sheetFlota]!, cleanEmpresa, errors)
        : const <VehicleModel>[];

    final passiveDrivers = <ImportedPassiveDriver>[];
    final requierenInvitacion = <DriverInvitationCandidate>[];
    if (mappedTables.containsKey(sheetConductores)) {
      _parseConductoresSheet(
        mappedTables[sheetConductores]!,
        cleanEmpresa,
        passiveDrivers,
        requierenInvitacion,
        errors,
      );
    }

    final clients = mappedTables.containsKey(sheetClientes)
        ? _parseClientesSheet(mappedTables[sheetClientes]!, cleanEmpresa, errors)
        : const <ClientTariffModel>[];

    final recurringExpenses = mappedTables.containsKey(sheetGastosFijos)
        ? _parseGastosFijosSheet(mappedTables[sheetGastosFijos]!, cleanEmpresa, errors)
        : const <ImportedRecurringExpense>[];

    return TenantExcelImportPlan(
      idEmpresa: cleanEmpresa,
      empresaPatch: empresaPatch,
      vehicles: vehicles,
      passiveDrivers: passiveDrivers,
      requierenInvitacion: requierenInvitacion,
      clients: clients,
      recurringExpenses: recurringExpenses,
      errors: errors,
      totalRowsScanned: totalRowsScanned,
      detectedSheets: detectedSheets,
      ignoredSheets: ignoredSheets,
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // CLASIFICACIÓN DE HOJAS Y CONTEO DE FILAS
  // ───────────────────────────────────────────────────────────────────────────

  static String? _classifySheetName(String rawName) {
    final norm = _normalizeToken(rawName).toUpperCase().replaceAll(' ', '_');
    if (norm.contains('PORTADA') || norm.contains('CATALOGO') || norm.contains('INSTRUCCION')) {
      return null;
    }
    if (norm == sheetEmpresa || norm.startsWith('1_EMPRESA')) return sheetEmpresa;
    if (norm == sheetFlota || norm.startsWith('2_FLOTA')) return sheetFlota;
    if (norm == sheetConductores || norm.startsWith('3_CONDUCTOR')) return sheetConductores;
    if (norm == sheetClientes || norm.startsWith('4_CLIENTE')) return sheetClientes;
    if (norm == sheetGastosFijos || norm.startsWith('5_GASTO')) return sheetGastosFijos;
    return null;
  }

  static int _countEmpresaDataRows(List<List<dynamic>> rows) {
    int count = 0;
    for (int i = 3; i <= 14 && i < rows.length; i++) {
      final val = _cellString(rows[i], 1);
      if (val.isNotEmpty && !_startsWithExamplePrefix(val)) {
        count++;
      }
    }
    return count;
  }

  static int _countTabularDataRows(List<List<dynamic>> rows) {
    int count = 0;
    // Fila 4 (index == 3) siempre se omite (fila azul de ejemplo de la plantilla)
    for (int i = 4; i < rows.length; i++) {
      final row = rows[i];
      if (_isEmptyRow(row) || _isExampleTabularRow(row)) continue;
      count++;
    }
    return count;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // HOJA 1: 1_EMPRESA (columna B, filas 4..15 → índices 3..14)
  // ───────────────────────────────────────────────────────────────────────────

  static CompanyBootstrapPatch? _parseEmpresaSheet(
    List<List<dynamic>> rows,
    List<ExcelImportError> errors,
  ) {
    String? readOptText(int rowIndex) {
      if (rowIndex >= rows.length) return null;
      final raw = _cellString(rows[rowIndex], 1);
      if (raw.isEmpty || _startsWithExamplePrefix(raw)) return null;
      final clean = SecurityUtils.sanitizeText(raw);
      return clean.isNotEmpty ? clean : null;
    }

    dynamic readRaw(int rowIndex) {
      if (rowIndex >= rows.length) return null;
      final row = rows[rowIndex];
      if (row.length <= 1) return null;
      final cell = row[1];
      if (cell == null) return null;
      final asStr = cell.toString().trim();
      if (asStr.isEmpty || _startsWithExamplePrefix(asStr)) return null;
      return cell;
    }

    final razonSocial = readOptText(3); // Fila 4
    final nombreFantasia = readOptText(4); // Fila 5

    // Fila 6: RUT
    String? formattedRut;
    final rawRut = readOptText(5);
    if (rawRut != null) {
      final rutErr = RutValidator.validateField(rawRut, required: true);
      if (rutErr != null) {
        errors.add(ExcelImportError(
          hoja: sheetEmpresa,
          fila: 6,
          motivo: 'RUT de empresa inválido ("$rawRut"): $rutErr',
        ));
      } else {
        formattedRut = RutValidator.format(rawRut);
      }
    }

    final giro = readOptText(6); // Fila 7
    final direccion = readOptText(7); // Fila 8

    // Fila 9: Correo Admin
    String? correoAdmin;
    final rawEmail = readOptText(8);
    if (rawEmail != null) {
      if (!_emailRegex.hasMatch(rawEmail)) {
        errors.add(ExcelImportError(
          hoja: sheetEmpresa,
          fila: 9,
          motivo: 'Correo de administrador inválido: "$rawEmail".',
        ));
      } else {
        correoAdmin = rawEmail.toLowerCase();
      }
    }

    final telefono = readOptText(9); // Fila 10
    final tipoOperacion = readOptText(10); // Fila 11

    // Fila 12: Tramo IEPD (80% / 70% / 52.5% / 31% / 0%)
    double? iepdPct;
    final rawIepd = readRaw(11);
    if (rawIepd != null) {
      final parsed = _parseIepdTier(rawIepd);
      if (parsed == null) {
        errors.add(ExcelImportError(
          hoja: sheetEmpresa,
          fila: 12,
          motivo:
              'Tramo IEPD Ley 19.764 inválido ("$rawIepd"). Valores válidos: 80%, 70%, 52.5%, 31% o 0%.',
        ));
      } else {
        iepdPct = parsed;
      }
    }

    // Fila 13: Viático Día Hábil
    double? viaticoHabil;
    final rawVHab = readRaw(12);
    if (rawVHab != null) {
      final v = _parseMoney(rawVHab);
      if (v == null || v < 0) {
        errors.add(ExcelImportError(
          hoja: sheetEmpresa,
          fila: 13,
          motivo: 'Viático Día Hábil inválido ("$rawVHab"): debe ser un monto >= 0.',
        ));
      } else {
        viaticoHabil = v;
      }
    }

    // Fila 14: Viático Festivo
    double? viaticoFestivo;
    final rawVFest = readRaw(13);
    if (rawVFest != null) {
      final v = _parseMoney(rawVFest);
      if (v == null || v < 0) {
        errors.add(ExcelImportError(
          hoja: sheetEmpresa,
          fila: 14,
          motivo: 'Viático Festivo inválido ("$rawVFest"): debe ser un monto >= 0.',
        ));
      } else {
        viaticoFestivo = v;
      }
    }

    // Fila 15: Tasa PPM
    double? tasaPpm;
    final rawPpm = readRaw(14);
    if (rawPpm != null) {
      final p = _parsePercentage(rawPpm, decimalFractionThreshold: 0.25);
      if (p == null || p < 0 || p > 30) {
        errors.add(ExcelImportError(
          hoja: sheetEmpresa,
          fila: 15,
          motivo: 'Tasa PPM inválida ("$rawPpm"): debe estar entre 0% y 30%.',
        ));
      } else {
        tasaPpm = p;
      }
    }

    final patch = CompanyBootstrapPatch(
      razonSocial: razonSocial,
      nombreFantasia: nombreFantasia,
      rut: formattedRut,
      giro: giro,
      direccion: direccion,
      correoAdmin: correoAdmin,
      telefono: telefono,
      tipoOperacion: tipoOperacion,
      porcentajeRecuperacionIepd: iepdPct,
      viaticoDiaHabil: viaticoHabil,
      viaticoFestivo: viaticoFestivo,
      tasaPpm: tasaPpm,
    );
    return patch.isEmpty ? null : patch;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // HOJA 2: 2_FLOTA (desde fila 5 = índice 4, cols A..R = 0..17)
  // ───────────────────────────────────────────────────────────────────────────

  static List<VehicleModel> _parseFlotaSheet(
    List<List<dynamic>> rows,
    String idEmpresa,
    List<ExcelImportError> errors,
  ) {
    final cols = _resolveFlotaColumns(rows);
    final vehicles = <VehicleModel>[];
    final seenPlates = <String>{};

    // Saltar filas 1..3 (títulos/cabeceras) y SIEMPRE fila 4 (index == 3, ejemplo azul)
    for (int i = 4; i < rows.length; i++) {
      final row = rows[i];
      final excelRow = i + 1;
      if (_isEmptyRow(row) || _isExampleTabularRow(row)) continue;

      final rawPlate = _cellString(row, cols['patente']!);
      final plateValidation = AntiFraudGuardService.validatePlate(rawPlate);
      final plate = plateValidation.normalizedPlate;
      if (!plateValidation.isValid) {
        errors.add(ExcelImportError(
          hoja: sheetFlota,
          fila: excelRow,
          motivo: plateValidation.errorMessage ??
              'Patente inválida ("$rawPlate"): usa formato chileno estándar de 6 caracteres alfanuméricos.',
        ));
        continue;
      }
      if (!seenPlates.add(plate)) {
        errors.add(ExcelImportError(
          hoja: sheetFlota,
          fila: excelRow,
          motivo: 'Patente duplicada en la planilla: $plate.',
        ));
        continue;
      }

      final rawPropiedad = _cellString(row, cols['propiedad']!);
      final propNorm = _normalizeToken(rawPropiedad);
      final bool isTercerizado = propNorm.contains('tercer') ||
          propNorm.contains('fleter') ||
          propNorm.contains('extern');

      final rawTipoUnidad = _cellString(row, cols['tipoUnidad']!);
      final tipoNorm = _normalizeToken(rawTipoUnidad);
      final bool isSemirremolque = _isTrailerUnitType(tipoNorm);

      final marca = _sanitizeOptional(_cellString(row, cols['marca']!));
      final modelo = _sanitizeOptional(_cellString(row, cols['modelo']!));

      int? anio;
      final rawAnio = _cellRaw(row, cols['anio']!);
      if (!_isEmptyOrNa(rawAnio)) {
        final parsedAnio = _parseInt(rawAnio);
        if (parsedAnio == null || parsedAnio < 1970 || parsedAnio > 2035) {
          errors.add(ExcelImportError(
            hoja: sheetFlota,
            fila: excelRow,
            motivo: 'Año inválido ("$rawAnio") para patente $plate (esperado 1970..2035).',
          ));
          continue;
        }
        anio = parsedAnio;
      }

      // Tracción MOP (4x2 / 6x2 / 6x4 / 8x4 / N/A)
      String? traccionMop;
      final rawTraccion = _cellString(row, cols['traccion']!);
      if (!_isEmptyOrNa(rawTraccion)) {
        final tClean = rawTraccion.trim().toLowerCase().replaceAll(' ', '');
        if (const ['4x2', '6x2', '6x4', '8x4'].contains(tClean)) {
          traccionMop = tClean;
        } else {
          errors.add(ExcelImportError(
            hoja: sheetFlota,
            fila: excelRow,
            motivo:
                'Tracción MOP inválida ("$rawTraccion") para $plate. Usa 4x2, 6x2, 6x4, 8x4 o N/A.',
          ));
          continue;
        }
      }

      // Config. Ejes MOP (ramplas / combinaciones)
      String? configEjesMop;
      final rawEjesMop = _cellString(row, cols['configEjes']!);
      if (!_isEmptyOrNa(rawEjesMop)) {
        final token = rawEjesMop.trim().split(RegExp(r'[\s(]')).first;
        final normalizedMop = VehicleSpecCatalog.normalizeMopTrailerCode(token);
        if (VehicleSpecCatalog.configuracionesEjesMop.containsKey(normalizedMop) ||
            normalizedMop == 'RS') {
          configEjesMop = normalizedMop;
        } else {
          errors.add(ExcelImportError(
            hoja: sheetFlota,
            fila: excelRow,
            motivo: 'Configuración de ejes MOP no reconocida ("$rawEjesMop") para $plate.',
          ));
          continue;
        }
      }

      // Sep. >2,4m?
      final bool? sepMayor240m = _parseOptionalBool(_cellRaw(row, cols['sep240']!));

      // Tara Real kg (> 0 obligatorio)
      final rawTara = _cellRaw(row, cols['taraKg']!);
      final taraKg = _parseDecimal(rawTara);
      if (taraKg == null || taraKg <= 0 || taraKg > 45000) {
        errors.add(ExcelImportError(
          hoja: sheetFlota,
          fila: excelRow,
          motivo: 'Tara Real (kg) inválida ("${rawTara ?? ''}") para $plate: debe ser mayor a 0.',
        ));
        continue;
      }

      // PBV Máx kg (opcional)
      double? pbvMaxKg;
      final rawPbv = _cellRaw(row, cols['pbvKg']!);
      if (!_isEmptyOrNa(rawPbv)) {
        pbvMaxKg = _parseDecimal(rawPbv);
        if (pbvMaxKg == null || pbvMaxKg <= 0) {
          errors.add(ExcelImportError(
            hoja: sheetFlota,
            fila: excelRow,
            motivo: 'PBV Máx (kg) inválido ("$rawPbv") para $plate: debe ser > 0.',
          ));
          continue;
        }
      }

      // Config. Contenedores
      final rawContenedores = _cellString(row, cols['contenedores']!);
      final containerConfigs = _isEmptyOrNa(rawContenedores)
          ? const <String>[]
          : rawContenedores
              .split(RegExp(r'[,;/|]+'))
              .map((s) => SecurityUtils.sanitizeText(s.trim()))
              .where((s) => s.isNotEmpty)
              .toList();

      // Estanque Tracto L
      double capacidadEstanque = (isSemirremolque || isTercerizado) ? 0.0 : 600.0;
      final rawEstanque = _cellRaw(row, cols['estanqueTracto']!);
      if (!_isEmptyOrNa(rawEstanque)) {
        final parsedTank = _parseDecimal(rawEstanque);
        if (parsedTank == null || parsedTank < 0) {
          errors.add(ExcelImportError(
            hoja: sheetFlota,
            fila: excelRow,
            motivo: 'Estanque Tracto (L) inválido ("$rawEstanque") para $plate.',
          ));
          continue;
        }
        if (!isTercerizado) {
          capacidadEstanque = parsedTank;
        }
      }

      // ¿Tiene Genset/Aux? y Estanque Aux L
      final bool tieneAux = _parseOptionalBool(_cellRaw(row, cols['tieneGenset']!)) ?? false;
      double? capacidadEstanqueAux;
      final rawEstanqueAux = _cellRaw(row, cols['estanqueAux']!);
      if (!_isEmptyOrNa(rawEstanqueAux)) {
        final parsedAux = _parseDecimal(rawEstanqueAux);
        if (parsedAux == null || parsedAux < 0) {
          errors.add(ExcelImportError(
            hoja: sheetFlota,
            fila: excelRow,
            motivo: 'Estanque Auxiliar (L) inválido ("$rawEstanqueAux") para $plate.',
          ));
          continue;
        }
        if (parsedAux > 0 && !isTercerizado) {
          capacidadEstanqueAux = parsedAux;
        }
      }

      // Categoría Peaje
      final rawPeaje = _normalizeToken(_cellString(row, cols['categoriaPeaje']!));
      final categoriaPeaje = (rawPeaje.contains('2') &&
              !rawPeaje.contains('mas') &&
              !rawPeaje.contains('>') &&
              !rawPeaje.contains('3'))
          ? 'camion_2_ejes'
          : 'camion_mas_2_ejes';

      // Odómetro Actual km
      double odometer = 0.0;
      final rawOdo = _cellRaw(row, cols['odometro']!);
      if (!_isEmptyOrNa(rawOdo)) {
        final parsedOdo = _parseDecimal(rawOdo);
        if (parsedOdo == null || parsedOdo < 0) {
          errors.add(ExcelImportError(
            hoja: sheetFlota,
            fila: excelRow,
            motivo: 'Odómetro actual inválido ("$rawOdo") para $plate: debe ser >= 0.',
          ));
          continue;
        }
        odometer = parsedOdo;
      }

      final nombreFletero = _sanitizeOptional(_cellString(row, cols['fletero']!));

      final specs = <String, dynamic>{
        'propiedad': isTercerizado ? 'Tercerizado / Fletero' : 'Propia',
        'esTercerizado': isTercerizado,
        'configuracionEjesMop': ?configEjesMop,
        'separacionEjesMayor240m': ?sepMayor240m,
        'pbvMaxKg': ?pbvMaxKg,
        if (containerConfigs.isNotEmpty) 'configuracionesContenedor': containerConfigs,
        if (tieneAux && isSemirremolque) 'soporteReeferGenset': true,
        'nombreFletero': ?nombreFletero,
      };

      final double? capacidadCargaTon = (pbvMaxKg != null && pbvMaxKg > taraKg)
          ? double.parse(((pbvMaxKg - taraKg) / 1000.0).toStringAsFixed(2))
          : null;

      final int? cantidadEjes = isSemirremolque
          ? VehicleSpecCatalog.axlesForMopTrailer(configEjesMop)
          : VehicleSpecCatalog.axlesForTraction(traccionMop);

      final String subtipoVehiculo = isSemirremolque
          ? 'Semirremolque'
          : _resolveMotorizadoSubtype(tipoNorm);

      vehicles.add(
        VehicleModel(
          id: buildVehicleDocId(idEmpresa, plate),
          idEmpresa: idEmpresa,
          patente: plate,
          marca: marca,
          modelo: modelo,
          anio: anio,
          currentOdometer: odometer,
          categoriaPeaje: categoriaPeaje,
          capacidadEstanqueLitros: capacidadEstanque,
          tanqueCalibrado: false,
          tieneEquipoAuxiliar: tieneAux || (capacidadEstanqueAux != null && capacidadEstanqueAux > 0),
          tipoEquipoAuxiliar: (tieneAux || (capacidadEstanqueAux != null && capacidadEstanqueAux > 0))
              ? 'Genset'
              : null,
          capacidadEstanqueAuxiliar: capacidadEstanqueAux,
          tanqueAuxiliarCalibrado: false,
          tipoUnidad: isSemirremolque ? 'semirremolque' : 'tractocamion',
          subtipoRampla: isSemirremolque ? VehicleSpecCatalog.normalizeRamplaSubtype(rawTipoUnidad) : null,
          estadoOperativo: 'disponible',
          subtipoVehiculo: subtipoVehiculo,
          cantidadEjes: cantidadEjes,
          configuracionTraccion: isSemirremolque ? null : traccionMop,
          taraKg: taraKg,
          capacidadCargaTon: capacidadCargaTon,
          especificacionesTecnicas: specs,
        ),
      );
    }

    return vehicles;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // HOJA 3: 3_CONDUCTORES (desde fila 5 = índice 4, cols A..N = 0..13)
  // ───────────────────────────────────────────────────────────────────────────

  static void _parseConductoresSheet(
    List<List<dynamic>> rows,
    String idEmpresa,
    List<ImportedPassiveDriver> passiveDrivers,
    List<DriverInvitationCandidate> requierenInvitacion,
    List<ExcelImportError> errors,
  ) {
    final cols = _resolveConductoresColumns(rows);
    final seenRuts = <String>{};

    for (int i = 4; i < rows.length; i++) {
      final row = rows[i];
      final excelRow = i + 1;
      if (_isEmptyRow(row) || _isExampleTabularRow(row)) continue;

      final nombre = SecurityUtils.sanitizeText(_cellString(row, cols['nombre']!));
      if (nombre.length < 2) {
        errors.add(ExcelImportError(
          hoja: sheetConductores,
          fila: excelRow,
          motivo: 'Nombre del conductor obligatorio (mínimo 2 caracteres).',
        ));
        continue;
      }

      // RUT obligatorio y validado Módulo 11 + deduplicado
      final rawRut = _cellString(row, cols['rut']!);
      final rutErr = RutValidator.validateField(rawRut, required: true);
      if (rutErr != null) {
        errors.add(ExcelImportError(
          hoja: sheetConductores,
          fila: excelRow,
          motivo: 'RUT inválido ("$rawRut") para $nombre: $rutErr',
        ));
        continue;
      }
      final canonicalRut = RutValidator.canonical(rawRut);
      final formattedRut = RutValidator.format(rawRut);
      if (!seenRuts.add(canonicalRut)) {
        errors.add(ExcelImportError(
          hoja: sheetConductores,
          fila: excelRow,
          motivo: 'RUT duplicado en la planilla: $formattedRut ($nombre).',
        ));
        continue;
      }

      // Modo Operación: APP MÓVIL vs SOLO WEB
      final rawModo = _normalizeToken(_cellString(row, cols['modo']!));
      final bool isAppMovil = rawModo.contains('app') ||
          rawModo.contains('movil') ||
          rawModo.contains('apk') ||
          rawModo == 'activo_apk';
      final bool isSoloWeb = rawModo.isEmpty ||
          rawModo.contains('web') ||
          rawModo.contains('pasivo') ||
          rawModo.contains('oficina');
      if (!isAppMovil && !isSoloWeb) {
        errors.add(ExcelImportError(
          hoja: sheetConductores,
          fila: excelRow,
          motivo:
              'Modo de operación inválido ("${_cellString(row, cols['modo']!)}"). Usa "SOLO WEB" o "APP MÓVIL".',
        ));
        continue;
      }

      // Correo
      final rawEmail = _cellString(row, cols['correo']!).trim().toLowerCase();
      if (isAppMovil) {
        if (rawEmail.isEmpty || !_emailRegex.hasMatch(rawEmail)) {
          errors.add(ExcelImportError(
            hoja: sheetConductores,
            fila: excelRow,
            motivo:
                'Correo electrónico válido obligatorio para conductor en modo APP MÓVIL ($nombre).',
          ));
          continue;
        }
      } else if (rawEmail.isNotEmpty && !_emailRegex.hasMatch(rawEmail)) {
        errors.add(ExcelImportError(
          hoja: sheetConductores,
          fila: excelRow,
          motivo: 'Correo electrónico inválido ("$rawEmail") para $nombre.',
        ));
        continue;
      }

      final telefono = _sanitizeOptional(_cellString(row, cols['telefono']!));

      final rawContrato = _normalizeToken(_cellString(row, cols['contrato']!));
      final String tipoContrato =
          rawContrato.contains('plazo') ? 'Plazo Fijo' : 'Indefinido';

      final rawEstado = _normalizeToken(_cellString(row, cols['estado']!));
      final String estadoLaboral = _normalizeEstadoLaboral(rawEstado);

      // Sueldo Base
      double? sueldoBase;
      final rawSueldo = _cellRaw(row, cols['sueldo']!);
      if (!_isEmptyOrNa(rawSueldo)) {
        final s = _parseMoney(rawSueldo);
        if (s == null || s < 0) {
          errors.add(ExcelImportError(
            hoja: sheetConductores,
            fila: excelRow,
            motivo: 'Sueldo Base inválido ("$rawSueldo") para $nombre.',
          ));
          continue;
        }
        sueldoBase = s;
      }

      // % Comisión
      double? pctComision;
      String tipoComision = 'empresa';
      final rawComision = _cellRaw(row, cols['comision']!);
      if (!_isEmptyOrNa(rawComision)) {
        final c = _parsePercentage(rawComision, decimalFractionThreshold: 1.0);
        if (c == null || c < 0 || c > 100) {
          errors.add(ExcelImportError(
            hoja: sheetConductores,
            fila: excelRow,
            motivo: '% Comisión inválida ("$rawComision") para $nombre (esperado 0..100).',
          ));
          continue;
        }
        pctComision = c;
        tipoComision = c == 0 ? 'sin_comision' : 'porcentaje_personalizado';
      }

      // Colación & Movilización
      double? colacion;
      final rawCol = _cellRaw(row, cols['colacion']!);
      if (!_isEmptyOrNa(rawCol)) {
        colacion = _parseMoney(rawCol);
        if (colacion == null || colacion < 0) {
          errors.add(ExcelImportError(
            hoja: sheetConductores,
            fila: excelRow,
            motivo: 'Monto de Colación inválido ("$rawCol") para $nombre.',
          ));
          continue;
        }
      }

      double? movilizacion;
      final rawMov = _cellRaw(row, cols['movilizacion']!);
      if (!_isEmptyOrNa(rawMov)) {
        movilizacion = _parseMoney(rawMov);
        if (movilizacion == null || movilizacion < 0) {
          errors.add(ExcelImportError(
            hoja: sheetConductores,
            fila: excelRow,
            motivo: 'Monto de Movilización inválido ("$rawMov") para $nombre.',
          ));
          continue;
        }
      }

      // AFP & Salud
      final rawAfp = _cellString(row, cols['afp']!);
      final double tasaAfp = _resolveAfpRate(rawAfp);
      final rawSalud = _cellString(row, cols['salud']!);
      final double tasaSalud = _resolveSaludRate(rawSalud);

      // Patente Habitual
      String? patenteHabitual;
      final rawPat = _cellString(row, cols['patente']!);
      if (!_isEmptyOrNa(rawPat)) {
        final patValidation = AntiFraudGuardService.validatePlate(rawPat);
        if (!patValidation.isValid) {
          errors.add(ExcelImportError(
            hoja: sheetConductores,
            fila: excelRow,
            motivo: 'Patente habitual inválida ("$rawPat") para $nombre.',
          ));
          continue;
        }
        patenteHabitual = patValidation.normalizedPlate;
      }

      if (isAppMovil) {
        requierenInvitacion.add(
          DriverInvitationCandidate(
            fila: excelRow,
            nombre: nombre,
            rut: formattedRut,
            email: rawEmail,
            telefono: telefono,
            tipoContrato: tipoContrato,
            patenteHabitual: patenteHabitual,
            sueldoBase: sueldoBase,
            porcentajeComision: pctComision,
          ),
        );
        continue;
      }

      final docId = AdminRepository.buildPassiveDriverDocId(
        idEmpresa,
        randomSuffix: canonicalRut,
      );
      final driverUser = UserModel(
        uid: docId,
        idEmpresa: idEmpresa,
        email: rawEmail,
        nombre: nombre,
        rol: 'CHOFER',
        rut: formattedRut,
        sueldoBase: sueldoBase,
        tipoContrato: tipoContrato,
        tasaAFP: tasaAfp,
        tasaSalud: tasaSalud,
        baseImponible: CompanyConfigModel.baseImponibleLegal,
        empresaAsumeLeyes: false,
        configuracionPagos: const {
          'Gratificación': true,
          'Seguro Cesantía': true,
          'SIS': true,
          'Mutual': true,
          'AFP': true,
          'Salud': true,
        },
        patenteAsignada: patenteHabitual,
        estadoLaboral: estadoLaboral,
        tipoComision: tipoComision,
        porcentajeComisionPersonalizado:
            tipoComision == 'porcentaje_personalizado' ? pctComision : null,
        activo: estadoLaboral != 'desvinculado',
        isSuperAdminFlag: false,
        modoOperacion: UserModel.modoPasivoWeb,
        authUid: null,
      );

      passiveDrivers.add(
        ImportedPassiveDriver(
          fila: excelRow,
          user: driverUser,
          telefono: telefono,
          colacion: colacion,
          movilizacion: movilizacion,
          afpLabel: rawAfp.isNotEmpty ? rawAfp : null,
          saludLabel: rawSalud.isNotEmpty ? rawSalud : null,
        ),
      );
    }
  }

  // ───────────────────────────────────────────────────────────────────────────
  // HOJA 4: 4_CLIENTES_TARIFARIO (desde fila 5 = índice 4, cols A..P)
  // ───────────────────────────────────────────────────────────────────────────

  static List<ClientTariffModel> _parseClientesSheet(
    List<List<dynamic>> rows,
    String idEmpresa,
    List<ExcelImportError> errors,
  ) {
    final cols = _resolveClientesColumns(rows);
    final builders = <String, _ClientAccumulator>{};

    for (int i = 4; i < rows.length; i++) {
      final row = rows[i];
      final excelRow = i + 1;
      if (_isEmptyRow(row) || _isExampleTabularRow(row)) continue;

      final clientName = SecurityUtils.sanitizeText(_cellString(row, cols['cliente']!));
      if (clientName.length < 2) {
        errors.add(ExcelImportError(
          hoja: sheetClientes,
          fila: excelRow,
          motivo: 'Nombre del cliente obligatorio.',
        ));
        continue;
      }

      // RUT Cliente (opcional; si viene informado validar Módulo 11)
      String formattedRut = '';
      final rawRut = _cellString(row, cols['rut']!);
      if (!_isEmptyOrNa(rawRut)) {
        final rutErr = RutValidator.validateField(rawRut, required: true);
        if (rutErr != null) {
          errors.add(ExcelImportError(
            hoja: sheetClientes,
            fila: excelRow,
            motivo: 'RUT de cliente inválido ("$rawRut") para $clientName: $rutErr',
          ));
          continue;
        }
        formattedRut = RutValidator.format(rawRut);
      }

      final rawTipoServ = _normalizeToken(_cellString(row, cols['tipoServicio']!));
      final String tipoOperacion = rawTipoServ.contains('impo')
          ? 'importacion'
          : (rawTipoServ.contains('expo') ? 'exportacion' : 'carga_general');

      final rawEquipo = _cellString(row, cols['equipo']!);
      final String? capacidadContenedor =
          _isEmptyOrNa(rawEquipo) ? null : SecurityUtils.sanitizeText(rawEquipo);

      final origen = SecurityUtils.sanitizeText(_cellString(row, cols['origen']!));
      final destino = SecurityUtils.sanitizeText(_cellString(row, cols['destino']!));
      if (origen.isEmpty || destino.isEmpty) {
        errors.add(ExcelImportError(
          hoja: sheetClientes,
          fila: excelRow,
          motivo: 'Origen y Destino son obligatorios para el tarifario de $clientName.',
        ));
        continue;
      }

      // Distancia km (opcional >= 0)
      double? kmEstimados;
      final rawKm = _cellRaw(row, cols['distanciaKm']!);
      if (!_isEmptyOrNa(rawKm)) {
        kmEstimados = _parseDecimal(rawKm);
        if (kmEstimados == null || kmEstimados < 0) {
          errors.add(ExcelImportError(
            hoja: sheetClientes,
            fila: excelRow,
            motivo: 'Distancia km inválida ("$rawKm") para $clientName.',
          ));
          continue;
        }
      }

      // Tarifa Cliente NETA (> 0 obligatorio)
      final rawTarifa = _cellRaw(row, cols['tarifaNeta']!);
      final tarifaNeta = _parseMoney(rawTarifa);
      if (tarifaNeta == null || tarifaNeta <= 0) {
        errors.add(ExcelImportError(
          hoja: sheetClientes,
          fila: excelRow,
          motivo:
              'Tarifa Cliente NETA inválida ("${rawTarifa ?? ''}") para $clientName: debe ser mayor a 0.',
        ));
        continue;
      }

      // Costo Tercero NETO (opcional >= 0)
      final rawCostoTercero = _cellRaw(row, cols['costoTercero']!);
      if (!_isEmptyOrNa(rawCostoTercero)) {
        final ct = _parseMoney(rawCostoTercero);
        if (ct == null || ct < 0) {
          errors.add(ExcelImportError(
            hoja: sheetClientes,
            fila: excelRow,
            motivo: 'Costo Tercero NETO inválido ("$rawCostoTercero") para $clientName.',
          ));
          continue;
        }
      }

      // Hrs Libres Estadía (opcional >= 0)
      double? hrsLibres;
      final rawHrsLibres = _cellRaw(row, cols['hrsLibres']!);
      if (!_isEmptyOrNa(rawHrsLibres)) {
        hrsLibres = _parseDecimal(rawHrsLibres);
        if (hrsLibres == null || hrsLibres < 0) {
          errors.add(ExcelImportError(
            hoja: sheetClientes,
            fila: excelRow,
            motivo: 'Horas libres de estadía inválidas ("$rawHrsLibres") para $clientName.',
          ));
          continue;
        }
      }

      // Valor Hr Sobre-estadía (opcional >= 0)
      double? valorHrEstadia;
      final rawValorHr = _cellRaw(row, cols['valorHrEstadia']!);
      if (!_isEmptyOrNa(rawValorHr)) {
        valorHrEstadia = _parseMoney(rawValorHr);
        if (valorHrEstadia == null || valorHrEstadia < 0) {
          errors.add(ExcelImportError(
            hoja: sheetClientes,
            fila: excelRow,
            motivo: 'Valor hora sobre-estadía inválido ("$rawValorHr") para $clientName.',
          ));
          continue;
        }
      }

      // Peajes Est. (opcional >= 0)
      double peajesEst = 0.0;
      final rawPeajes = _cellRaw(row, cols['peajesEst']!);
      if (!_isEmptyOrNa(rawPeajes)) {
        final p = _parseMoney(rawPeajes);
        if (p == null || p < 0) {
          errors.add(ExcelImportError(
            hoja: sheetClientes,
            fila: excelRow,
            motivo: 'Peajes estimados inválidos ("$rawPeajes") para $clientName.',
          ));
          continue;
        }
        peajesEst = p;
      }

      final clientGroupKey = _normalizeToken(clientName);
      final acc = builders.putIfAbsent(
        clientGroupKey,
        () => _ClientAccumulator(
          id: buildClientDocId(idEmpresa, clientGroupKey),
          idEmpresa: idEmpresa,
          razonSocial: clientName,
        ),
      );
      if (formattedRut.isNotEmpty && acc.rut.isEmpty) {
        acc.rut = formattedRut;
      }
      if (hrsLibres != null) {
        acc.horasLibresSobreestadia = hrsLibres;
      }
      if (valorHrEstadia != null && valorHrEstadia > 0) {
        acc.aplicaSobreestadia = true;
        acc.valorHoraSobreestadia = valorHrEstadia;
      }

      if (acc.tramos.length >= 200) {
        errors.add(ExcelImportError(
          hoja: sheetClientes,
          fila: excelRow,
          motivo:
              'El cliente $clientName excede el límite máximo de 200 tramos contratados por cliente.',
        ));
        continue;
      }

      final tramoId =
          'tr_${_safeIdSegment(origen, maxLen: 20)}_${_safeIdSegment(destino, maxLen: 20)}_${acc.tramos.length + 1}';
      acc.tramos.add(
        ContractedRouteTariff(
          id: tramoId,
          nombreTramo: '$origen → $destino',
          origen: origen,
          clientePlanta: clientName,
          destino: destino,
          tipoOperacion: tipoOperacion,
          tarifaFlete: tarifaNeta,
          peajesEstimados: peajesEst,
          kmEstimados: kmEstimados,
          capacidadContenedorRequerida: capacidadContenedor,
        ),
      );
    }

    return builders.values.map((b) => b.build()).toList()
      ..sort((a, b) => a.razonSocial.toLowerCase().compareTo(b.razonSocial.toLowerCase()));
  }

  // ───────────────────────────────────────────────────────────────────────────
  // HOJA 5: 5_GASTOS_FIJOS (desde fila 5 = índice 4, cols A..I)
  // ───────────────────────────────────────────────────────────────────────────

  static List<ImportedRecurringExpense> _parseGastosFijosSheet(
    List<List<dynamic>> rows,
    String idEmpresa,
    List<ExcelImportError> errors,
  ) {
    final cols = _resolveGastosFijosColumns(rows);
    final expenses = <ImportedRecurringExpense>[];

    for (int i = 4; i < rows.length; i++) {
      final row = rows[i];
      final excelRow = i + 1;
      if (_isEmptyRow(row) || _isExampleTabularRow(row)) continue;

      final concepto = SecurityUtils.sanitizeText(_cellString(row, cols['concepto']!));
      if (concepto.length < 2) {
        errors.add(ExcelImportError(
          hoja: sheetGastosFijos,
          fila: excelRow,
          motivo: 'Concepto del gasto fijo obligatorio.',
        ));
        continue;
      }

      final categoria = _normalizeExpenseCategory(_cellString(row, cols['categoria']!));
      final tipoDoc = _normalizeExpenseDocType(_cellString(row, cols['tipoDoc']!), categoria);

      final rawMonto = _cellRaw(row, cols['monto']!);
      final montoIngresado = _parseMoney(rawMonto);
      if (montoIngresado == null || montoIngresado <= 0) {
        errors.add(ExcelImportError(
          hoja: sheetGastosFijos,
          fila: excelRow,
          motivo:
              'Monto mensual inválido ("${rawMonto ?? ''}") para "$concepto": debe ser mayor a 0.',
        ));
        continue;
      }

      final rawBrutoNeto = _normalizeToken(_cellString(row, cols['brutoNeto']!));
      final bool ingresadoNeto = rawBrutoNeto.contains('neto');

      // Determinar exención IVA conforme a CNT-003 (solo FACTURA_AFECTA fuera de Peaje/Sueldo genera crédito)
      final bool isExento = tipoDoc != ExpenseModel.docFacturaAfecta ||
          categoria.toLowerCase() == 'peaje' ||
          ExpenseModel.isSueldoCategory(categoria);

      // RecurringExpenseModel almacena monto bruto (con IVA 19% cuando es afecto)
      final double montoNormalizado = (!isExento && ingresadoNeto)
          ? (montoIngresado * 1.19).roundToDouble()
          : montoIngresado.roundToDouble();

      // Día Venc. (1..31)
      int? diaVencimiento;
      final rawDia = _cellRaw(row, cols['diaVenc']!);
      if (!_isEmptyOrNa(rawDia)) {
        final d = _parseInt(rawDia);
        if (d == null || d < 1 || d > 31) {
          errors.add(ExcelImportError(
            hoja: sheetGastosFijos,
            fila: excelRow,
            motivo:
                'Día de vencimiento inválido ("$rawDia") para "$concepto": debe estar entre 1 y 31.',
          ));
          continue;
        }
        diaVencimiento = d;
      }

      // Patente Opcional
      String? vehicleId;
      String? normalizedPlate;
      final rawPat = _cellString(row, cols['patente']!);
      final patToken = _normalizeToken(rawPat);
      if (!_isEmptyOrNa(rawPat) &&
          patToken != 'general' &&
          patToken != 'empresa' &&
          patToken != 'todas' &&
          patToken != 'flota') {
        final plateCheck = AntiFraudGuardService.validatePlate(rawPat);
        if (!plateCheck.isValid) {
          errors.add(ExcelImportError(
            hoja: sheetGastosFijos,
            fila: excelRow,
            motivo: 'Patente opcional inválida ("$rawPat") en gasto fijo "$concepto".',
          ));
          continue;
        }
        normalizedPlate = plateCheck.normalizedPlate;
        vehicleId = buildVehicleDocId(idEmpresa, plateCheck.normalizedPlate);
      }

      final model = RecurringExpenseModel(
        id: buildRecurringExpenseId(
          concepto: concepto,
          categoria: categoria,
          normalizedPlate: normalizedPlate,
        ),
        nombre: concepto,
        tipo: categoria,
        monto: montoNormalizado,
        vehicleId: vehicleId,
        activo: true,
        isExento: isExento,
      );

      expenses.add(
        ImportedRecurringExpense(
          fila: excelRow,
          expense: model,
          tipoDocumento: tipoDoc,
          montoIngresadoNeto: ingresadoNeto,
          diaVencimiento: diaVencimiento,
          patenteOriginal: normalizedPlate,
        ),
      );
    }

    return expenses;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // MAPEO DE COLUMNAS (HEADER-AWARE CON FALLBACK POSICIONAL EXACTO)
  // ───────────────────────────────────────────────────────────────────────────

  static Map<String, int> _resolveFlotaColumns(List<List<dynamic>> rows) {
    final defaults = <String, int>{
      'patente': 0,
      'propiedad': 1,
      'tipoUnidad': 2,
      'marca': 3,
      'modelo': 4,
      'anio': 5,
      'traccion': 6,
      'configEjes': 7,
      'sep240': 8,
      'taraKg': 9,
      'pbvKg': 10,
      'contenedores': 11,
      'estanqueTracto': 12,
      'tieneGenset': 13,
      'estanqueAux': 14,
      'categoriaPeaje': 15,
      'odometro': 16,
      'fletero': 17,
    };
    final headers = _findHeaderRow(rows, const ['patente', 'tara']);
    if (headers == null) return defaults;

    final map = Map<String, int>.from(defaults);
    for (int c = 0; c < headers.length; c++) {
      final h = _normalizeToken(headers[c]?.toString() ?? '');
      if (h.isEmpty) continue;
      if (h.contains('patente')) {
        map['patente'] = c;
      } else if (h.contains('propiedad')) {
        map['propiedad'] = c;
      } else if (h.contains('tipo') && h.contains('unidad')) {
        map['tipoUnidad'] = c;
      } else if (h == 'marca' || h.startsWith('marca ')) {
        map['marca'] = c;
      } else if (h == 'modelo' || h.startsWith('modelo ')) {
        map['modelo'] = c;
      } else if (h == 'ano' || h.startsWith('ano ')) {
        map['anio'] = c;
      } else if (h.contains('traccion')) {
        map['traccion'] = c;
      } else if (h.contains('ejes')) {
        map['configEjes'] = c;
      } else if (h.contains('sep') || h.contains('2,4') || h.contains('2.4')) {
        map['sep240'] = c;
      } else if (h.contains('tara')) {
        map['taraKg'] = c;
      } else if (h.contains('pbv')) {
        map['pbvKg'] = c;
      } else if (h.contains('contenedor')) {
        map['contenedores'] = c;
      } else if (h.contains('estanque') && (h.contains('aux') || h.contains('genset'))) {
        map['estanqueAux'] = c;
      } else if (h.contains('estanque')) {
        map['estanqueTracto'] = c;
      } else if (h.contains('genset') || h.contains('aux')) {
        map['tieneGenset'] = c;
      } else if (h.contains('peaje')) {
        map['categoriaPeaje'] = c;
      } else if (h.contains('odometro')) {
        map['odometro'] = c;
      } else if (h.contains('fletero') || h.contains('tercero')) {
        map['fletero'] = c;
      }
    }
    return map;
  }

  static Map<String, int> _resolveConductoresColumns(List<List<dynamic>> rows) {
    final defaults = <String, int>{
      'nombre': 0,
      'rut': 1,
      'modo': 2,
      'correo': 3,
      'telefono': 4,
      'contrato': 5,
      'estado': 6,
      'sueldo': 7,
      'comision': 8,
      'colacion': 9,
      'movilizacion': 10,
      'afp': 11,
      'salud': 12,
      'patente': 13,
    };
    final headers = _findHeaderRow(rows, const ['nombre', 'rut']);
    if (headers == null) return defaults;

    final map = Map<String, int>.from(defaults);
    for (int c = 0; c < headers.length; c++) {
      final h = _normalizeToken(headers[c]?.toString() ?? '');
      if (h.isEmpty) continue;
      if (h.contains('nombre')) {
        map['nombre'] = c;
      } else if (h == 'rut' || h.startsWith('rut ')) {
        map['rut'] = c;
      } else if (h.contains('modo')) {
        map['modo'] = c;
      } else if (h.contains('correo') || h.contains('email')) {
        map['correo'] = c;
      } else if (h.contains('telefono') || h.contains('celular') || h.contains('fono')) {
        map['telefono'] = c;
      } else if (h.contains('contrato')) {
        map['contrato'] = c;
      } else if (h.contains('estado')) {
        map['estado'] = c;
      } else if (h.contains('sueldo')) {
        map['sueldo'] = c;
      } else if (h.contains('comision')) {
        map['comision'] = c;
      } else if (h.contains('colacion')) {
        map['colacion'] = c;
      } else if (h.contains('movilizacion')) {
        map['movilizacion'] = c;
      } else if (h.contains('afp')) {
        map['afp'] = c;
      } else if (h.contains('salud') || h.contains('fonasa') || h.contains('isapre')) {
        map['salud'] = c;
      } else if (h.contains('patente')) {
        map['patente'] = c;
      }
    }
    return map;
  }

  static Map<String, int> _resolveClientesColumns(List<List<dynamic>> rows) {
    final defaults = <String, int>{
      'cliente': 0,
      'rut': 1,
      'tipoServicio': 2,
      'equipo': 3,
      'origen': 4,
      'destino': 5,
      'distanciaKm': 6,
      'tarifaNeta': 7,
      'modalidad': 8,
      'costoTercero': 9,
      'hrsLibres': 10,
      'valorHrEstadia': 11,
      'peajesEst': 12,
      'notas': 13,
    };
    final headers = _findHeaderRow(rows, const ['cliente', 'origen', 'destino']);
    if (headers == null) return defaults;

    final map = Map<String, int>.from(defaults);
    for (int c = 0; c < headers.length; c++) {
      final h = _normalizeToken(headers[c]?.toString() ?? '');
      if (h.isEmpty) continue;
      if (h.contains('rut')) {
        map['rut'] = c;
      } else if ((h.contains('cliente') || h.contains('razon social')) && !h.contains('tarifa')) {
        map['cliente'] = c;
      } else if (h.contains('tipo') && (h.contains('servicio') || h.contains('operacion'))) {
        map['tipoServicio'] = c;
      } else if (h.contains('contenedor') || h.contains('equipo')) {
        map['equipo'] = c;
      } else if (h.contains('origen')) {
        map['origen'] = c;
      } else if (h.contains('destino')) {
        map['destino'] = c;
      } else if (h.contains('distancia') || h.contains('km')) {
        map['distanciaKm'] = c;
      } else if (h.contains('tarifa') || h.contains('flete')) {
        map['tarifaNeta'] = c;
      } else if (h.contains('modalidad') || h.contains('fact')) {
        map['modalidad'] = c;
      } else if (h.contains('costo') && (h.contains('tercero') || h.contains('fletero'))) {
        map['costoTercero'] = c;
      } else if (h.contains('libre')) {
        map['hrsLibres'] = c;
      } else if (h.contains('sobre') || (h.contains('estadia') && !h.contains('libre'))) {
        map['valorHrEstadia'] = c;
      } else if (h.contains('peaje')) {
        map['peajesEst'] = c;
      } else if (h.contains('vigencia') || h.contains('nota') || h.contains('observ')) {
        map['notas'] = c;
      }
    }
    return map;
  }

  static Map<String, int> _resolveGastosFijosColumns(List<List<dynamic>> rows) {
    final defaults = <String, int>{
      'concepto': 0,
      'categoria': 1,
      'tipoDoc': 2,
      'monto': 3,
      'brutoNeto': 4,
      'diaVenc': 5,
      'patente': 6,
    };
    final headers = _findHeaderRow(rows, const ['concepto', 'monto']);
    if (headers == null) return defaults;

    final map = Map<String, int>.from(defaults);
    for (int c = 0; c < headers.length; c++) {
      final h = _normalizeToken(headers[c]?.toString() ?? '');
      if (h.isEmpty) continue;
      if (h.contains('concepto') || h.contains('nombre')) {
        map['concepto'] = c;
      } else if (h.contains('categoria') || h == 'tipo') {
        map['categoria'] = c;
      } else if (h.contains('doc') || h.contains('tributario')) {
        map['tipoDoc'] = c;
      } else if (h.contains('monto') || h.contains('valor')) {
        map['monto'] = c;
      } else if (h.contains('bruto') || h.contains('neto')) {
        map['brutoNeto'] = c;
      } else if (h.contains('dia') || h.contains('venc')) {
        map['diaVenc'] = c;
      } else if (h.contains('patente') || h.contains('vehiculo') || h.contains('unidad')) {
        map['patente'] = c;
      }
    }
    return map;
  }

  static List<dynamic>? _findHeaderRow(
    List<List<dynamic>> rows,
    List<String> requiredKeywords,
  ) {
    final maxScan = rows.length < 4 ? rows.length : 4;
    for (int r = 0; r < maxScan; r++) {
      final joined = rows[r].map((c) => _normalizeToken(c?.toString() ?? '')).join(' | ');
      if (requiredKeywords.every((kw) => joined.contains(kw))) {
        return rows[r];
      }
    }
    return null;
  }

  // ───────────────────────────────────────────────────────────────────────────
  // HELPERS PUROS DE PARSEO Y NORMALIZACIÓN
  // ───────────────────────────────────────────────────────────────────────────

  static bool _isEmptyRow(List<dynamic> row) {
    return row.every((c) => c == null || c.toString().trim().isEmpty);
  }

  static bool _startsWithExamplePrefix(String text) {
    final trimmed = text.trim().toUpperCase();
    return trimmed.startsWith('EJ:') || trimmed.startsWith('EJ ');
  }

  static bool _isExampleTabularRow(List<dynamic> row) {
    for (final cell in row) {
      if (cell == null) continue;
      final s = cell.toString().trim();
      if (s.isEmpty) continue;
      return _startsWithExamplePrefix(s);
    }
    return false;
  }

  static dynamic _cellRaw(List<dynamic> row, int colIndex) {
    if (colIndex < 0 || colIndex >= row.length) return null;
    return row[colIndex];
  }

  static String _cellString(List<dynamic> row, int colIndex) {
    final raw = _cellRaw(row, colIndex);
    if (raw == null) return '';
    return raw.toString().trim();
  }

  static bool _isEmptyOrNa(dynamic raw) {
    if (raw == null) return true;
    final s = raw.toString().trim().toLowerCase();
    return s.isEmpty || s == 'n/a' || s == 'na' || s == '-' || s == 'no aplica';
  }

  static String? _sanitizeOptional(String raw) {
    if (_isEmptyOrNa(raw)) return null;
    final clean = SecurityUtils.sanitizeText(raw);
    return clean.isNotEmpty ? clean : null;
  }

  static bool? _parseOptionalBool(dynamic raw) {
    if (_isEmptyOrNa(raw)) return null;
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final s = _normalizeToken(raw.toString());
    if (const ['si', 'yes', 'true', '1', 'x'].contains(s)) return true;
    if (const ['no', 'false', '0'].contains(s)) return false;
    return null;
  }

  static double? _parseMoney(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) {
      final d = raw.toDouble();
      return d.isFinite ? d : null;
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    return NumberUtils.parseClDecimal(text, allowNegative: true);
  }

  static double? _parseDecimal(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) {
      final d = raw.toDouble();
      return d.isFinite ? d : null;
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    return NumberUtils.parseClDecimal(text, allowNegative: true);
  }

  static int? _parseInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) {
      if (!raw.isFinite) return null;
      return raw.round();
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    return NumberUtils.parseClpInt(text);
  }

  static double? _parsePercentage(
    dynamic raw, {
    required double decimalFractionThreshold,
  }) {
    if (raw == null) return null;
    if (raw is num) {
      final d = raw.toDouble();
      if (!d.isFinite) return null;
      if (d > 0 && d < decimalFractionThreshold) {
        return double.parse((d * 100.0).toStringAsFixed(4));
      }
      return d;
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    final match = _percentInTextRegex.firstMatch(text);
    if (match != null) {
      return NumberUtils.parseClDecimal(match.group(1)!);
    }
    final parsed = NumberUtils.parseClDecimal(text.replaceAll('%', ''));
    if (parsed == null) return null;
    if (!text.contains('%') && parsed > 0 && parsed < decimalFractionThreshold) {
      return double.parse((parsed * 100.0).toStringAsFixed(4));
    }
    return parsed;
  }

  static double? _parseIepdTier(dynamic raw) {
    final pct = _parsePercentage(raw, decimalFractionThreshold: 1.0);
    if (pct == null) return null;
    for (final tier in _validLey19764Tiers) {
      if ((pct - tier).abs() <= 0.05) return tier;
    }
    return null;
  }

  static bool _isTrailerUnitType(String tipoNorm) {
    if (tipoNorm.isEmpty) return false;
    if (tipoNorm.contains('tracto') ||
        tipoNorm.contains('camion') ||
        tipoNorm.contains('rigido') ||
        tipoNorm.contains('furgon / van') ||
        tipoNorm.contains('camioneta')) {
      return false;
    }
    return tipoNorm.contains('rampla') ||
        tipoNorm.contains('remolque') ||
        tipoNorm.contains('porta') ||
        tipoNorm.contains('batea') ||
        tipoNorm.contains('tolva') ||
        tipoNorm.contains('cama baja') ||
        tipoNorm.contains('lowboy') ||
        tipoNorm.contains('plana') ||
        tipoNorm.contains('estanque') ||
        tipoNorm.contains('cisterna') ||
        tipoNorm.contains('atrilera') ||
        tipoNorm.contains('carro');
  }

  static String _resolveMotorizadoSubtype(String tipoNorm) {
    if (tipoNorm.contains('rigido')) return 'Camión Rígido';
    if (tipoNorm.contains('van') || tipoNorm.contains('furgon')) return 'Furgón / Van Carga';
    if (tipoNorm.contains('camioneta') || tipoNorm.contains('escolta')) return 'Camioneta / Escolta';
    if (tipoNorm.contains('pasajero') || tipoNorm.contains('bus')) return 'Transporte de Pasajeros';
    return 'Tractocamión';
  }

  static String _normalizeEstadoLaboral(String rawNorm) {
    if (rawNorm.contains('vacacion')) return 'vacaciones';
    if (rawNorm.contains('licencia')) return 'licencia_medica';
    if (rawNorm.contains('permiso')) return 'permiso';
    if (rawNorm.contains('desvincul') || rawNorm.contains('baja') || rawNorm.contains('inactivo')) {
      return 'desvinculado';
    }
    return 'activo';
  }

  static double _resolveAfpRate(String rawAfp) {
    if (_isEmptyOrNa(rawAfp)) return 10.58;
    final parsed = _parsePercentage(rawAfp, decimalFractionThreshold: 1.0);
    if (parsed != null && parsed >= 5.0 && parsed <= 25.0) {
      return parsed;
    }
    final norm = _normalizeToken(rawAfp);
    for (final entry in _afpReferenceRates.entries) {
      if (norm.contains(entry.key)) return entry.value;
    }
    return 10.58;
  }

  static double _resolveSaludRate(String rawSalud) {
    if (_isEmptyOrNa(rawSalud)) return 7.0;
    final parsed = _parsePercentage(rawSalud, decimalFractionThreshold: 1.0);
    if (parsed != null && parsed >= 1.0 && parsed <= 25.0) {
      return parsed;
    }
    return 7.0;
  }

  static String _normalizeExpenseCategory(String raw) {
    final norm = _normalizeToken(raw);
    if (norm.contains('seguro')) return 'Seguro';
    if (norm.contains('gps') || norm.contains('telemetr')) return 'GPS';
    if (norm.contains('arriendo') || norm.contains('patio') || norm.contains('oficina')) {
      return 'Arriendo';
    }
    if (norm.contains('leasing') || norm.contains('cuota')) return 'Leasing';
    if (norm.contains('combust') || norm.contains('diesel')) return 'Combustible';
    if (norm.contains('peaje') || norm.contains('tag')) return 'Peaje';
    if (norm.contains('mantenc') || norm.contains('taller')) return 'Mantención';
    if (norm.contains('sueldo') || norm.contains('remuner') || norm.contains('nomina')) {
      return 'Sueldo';
    }
    final clean = SecurityUtils.sanitizeText(raw);
    return clean.isNotEmpty ? clean : 'Otros';
  }

  static String _normalizeExpenseDocType(String rawDoc, String categoria) {
    final catLower = categoria.trim().toLowerCase();
    if (catLower == 'peaje') return ExpenseModel.docComprobantePeaje;
    if (ExpenseModel.isSueldoCategory(categoria)) return ExpenseModel.docSinDoc;

    final norm = _normalizeToken(rawDoc).toUpperCase().replaceAll(' ', '_');
    if (norm.contains('EXENT')) return ExpenseModel.docFacturaExenta;
    if (norm.contains('BOLETA')) return ExpenseModel.docBoleta;
    if (norm.contains('SIN_DOC') || norm.contains('SIN_DOCUMENTO') || norm.contains('RECIBO')) {
      return ExpenseModel.docSinDoc;
    }
    if (norm.contains('PEAJE')) return ExpenseModel.docComprobantePeaje;
    if (norm.contains('AFECT') || norm.contains('FACTURA')) {
      return ExpenseModel.docFacturaAfecta;
    }
    return RecurringExpenseModel.defaultIsExentoForType(categoria)
        ? ExpenseModel.docFacturaExenta
        : ExpenseModel.docFacturaAfecta;
  }

  static String _normalizeToken(String input) {
    var s = input.trim().toLowerCase();
    const diacritics = {
      'á': 'a',
      'à': 'a',
      'ä': 'a',
      'é': 'e',
      'è': 'e',
      'ë': 'e',
      'í': 'i',
      'ì': 'i',
      'ï': 'i',
      'ó': 'o',
      'ò': 'o',
      'ö': 'o',
      'ú': 'u',
      'ù': 'u',
      'ü': 'u',
      'ñ': 'n',
    };
    diacritics.forEach((k, v) => s = s.replaceAll(k, v));
    return s.replaceAll(_spacesRegex, ' ').trim();
  }

  static String _safeIdSegment(String raw, {required int maxLen}) {
    final norm = _normalizeToken(raw)
        .replaceAll(_nonAlnumRegex, '_')
        .replaceAll(_multiUnderscoreRegex, '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    if (norm.isEmpty) return 'item';
    return norm.length > maxLen ? norm.substring(0, maxLen) : norm;
  }
}

class _ClientAccumulator {
  final String id;
  final String idEmpresa;
  final String razonSocial;
  String rut = '';
  bool aplicaSobreestadia = false;
  double horasLibresSobreestadia = 2.0;
  double valorHoraSobreestadia = 0.0;
  final List<ContractedRouteTariff> tramos = [];

  _ClientAccumulator({
    required this.id,
    required this.idEmpresa,
    required this.razonSocial,
  });

  ClientTariffModel build() {
    return ClientTariffModel(
      id: id,
      idEmpresa: idEmpresa,
      razonSocial: razonSocial,
      rut: rut,
      aplicaSobreestadia: aplicaSobreestadia,
      horasLibresSobreestadia: horasLibresSobreestadia,
      valorHoraSobreestadia: valorHoraSobreestadia,
      tramosContratados: List<ContractedRouteTariff>.unmodifiable(tramos),
    );
  }
}

