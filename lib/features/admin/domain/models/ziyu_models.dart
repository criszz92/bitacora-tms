/// Representa una fila del Excel exportado desde el sistema Ziyu (Medlog).
/// El motor de conciliación intenta detectar las columnas automáticamente.
class ZiyuRecord {
  final int rowIndex;           // Número de fila original (para debug)
  final String? osNumber;       // Número de OS (Orden de Servicio)
  final String? containerNumber;// Número de contenedor
  final String? guideNumber;    // Número de guía/BL
  final String? origin;
  final String? destination;
  final String? client;
  final double? value;
  final DateTime? date;
  final String? vehiclePlate;   // Patente del vehículo reportada en Ziyu
  final String rawData;         // Fila completa como texto (para mostrar en UI)

  ZiyuRecord({
    required this.rowIndex,
    this.osNumber,
    this.containerNumber,
    this.guideNumber,
    this.origin,
    this.destination,
    this.client,
    this.value,
    this.date,
    this.vehiclePlate,
    required this.rawData,
  });

  /// Clave de búsqueda normalizada: elimina guiones, espacios y pone mayúsculas.
  /// Se usa para el cruce difuso con los viajes de Bitácora.
  String get normalizedContainer => normalize(containerNumber ?? '');
  String get normalizedOs => normalize(osNumber ?? '');
  String get normalizedGuide => normalize(guideNumber ?? '');
  String get normalizedPlate => normalize(vehiclePlate ?? '');

  static final RegExp _nonAlnumRegex = RegExp(r'[^A-Z0-9]');
  static final RegExp _isoContainerExactRegex = RegExp(r'^[A-Z]{4}\d{7}$');
  static final RegExp _guidePrefixRegex =
      RegExp(r'^(GUIA|GUI|VIAJE|OS|OT|REF|BL|DOC|NRO|NO|G(?=\d))');

  static String normalize(String s) =>
      s.toUpperCase().replaceAll(_nonAlnumRegex, '');

  /// Normaliza una llave de guía/OS eliminando prefijos frecuentes (`GUIA`, `OS`, `G` seguido de dígitos),
  /// preservando intactos los contenedores ISO 6346 de 11 caracteres (jamás mutila `'G'` en `GESU...` — `CNT-027`).
  static String normalizeGuideOrOsKey(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    final clean = normalize(raw);
    if (clean.isEmpty) return '';
    if (_isoContainerExactRegex.hasMatch(clean)) return clean;
    final stripped = clean.replaceFirst(_guidePrefixRegex, '');
    return stripped.isNotEmpty ? stripped : clean;
  }

  /// Comparación estricta anti falsos positivos (`CNT-027`, `B07A`):
  /// - Si cualquiera de las llaves es un contenedor ISO 6346 (`^[A-Z]{4}\d{7}$`), exige coincidencia exacta
  ///   de los 11 caracteres (`MSCU1234567 != HLXU1234567`, y preserva `GESU...`).
  /// - Para guías/OS, exige igualdad exacta tras quitar prefijo (`GUIA`/`OS`/`G`+dígito), sin substring arbitrario
  ///   ni comparación solo por dígitos.
  static bool isStrictSmartMatch(String a, String b) {
    final ca = normalize(a);
    final cb = normalize(b);
    if (ca.isEmpty || cb.isEmpty) return false;
    if (ca == cb) return true;

    final aIsIso = _isoContainerExactRegex.hasMatch(ca);
    final bIsIso = _isoContainerExactRegex.hasMatch(cb);
    if (aIsIso || bIsIso) {
      return false;
    }

    final ra = normalizeGuideOrOsKey(ca);
    final rb = normalizeGuideOrOsKey(cb);
    return ra.length >= 3 && ra == rb;
  }

  /// Alias retrocompatible delegado estrictamente a [isStrictSmartMatch] (`B07A`).
  /// Retira la heurística legacy por dígitos/strip `'G'`/substring que provocaba falsos positivos.
  static bool isSmartMatch(String a, String b) => isStrictSmartMatch(a, b);
}

/// Resultado del cruce de un registro Ziyu contra los viajes de Bitácora.
enum ReconciliationStatus {
  matched,             // ✅ Encontrado en ambos lados
  warningPlate,        // 🚛 Contenedor coincide pero la PATENTE (ambas registradas) es distinta
  onlyInZiyu,          // ⚠️ En Ziyu pero el conductor no lo registró
  onlyInBitacora,      // ❓ En Bitácora (tipo OS) pero no aparece en Ziyu
  unregisteredVehicle, // 🚫 Patente no registrada como motorizada activa en vehiculos del tenant (Bloque 3B)
}

class ReconciliationResult {
  final ReconciliationStatus status;
  final ZiyuRecord? ziyuRecord;
  final dynamic tripModel;      // TripModel (dinámico para evitar dependencia circular)
  final String matchKey;        // Clave usada para el match (contenedor, guía u OS)
  final double? diferencia;     // Diferencia de valor si hay discrepancia
  final String? blockReason;    // Motivo explícito de rechazo antifraude (ej. patente no registrada)

  ReconciliationResult({
    required this.status,
    this.ziyuRecord,
    this.tripModel,
    required this.matchKey,
    this.diferencia,
    this.blockReason,
  });

  String get statusLabel => switch (status) {
    ReconciliationStatus.matched             => 'Conciliado',
    ReconciliationStatus.warningPlate        => 'Error de Patente',
    ReconciliationStatus.onlyInZiyu          => 'Solo en Ziyu',
    ReconciliationStatus.onlyInBitacora      => 'Solo en Bitácora',
    ReconciliationStatus.unregisteredVehicle => 'Patente No Registrada',
  };

  String get statusIcon => switch (status) {
    ReconciliationStatus.matched             => '✅',
    ReconciliationStatus.warningPlate        => '🚛⚠️',
    ReconciliationStatus.onlyInZiyu          => '⚠️',
    ReconciliationStatus.onlyInBitacora      => '❓',
    ReconciliationStatus.unregisteredVehicle => '🚫',
  };
}
