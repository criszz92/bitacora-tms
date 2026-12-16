import '../../../trips/domain/models/expense_model.dart';

/// Modelo para gastos fijos recurrentes (plantillas).
/// Se almacenan en la configuración de la empresa y se aplican mensualmente.
class RecurringExpenseModel {
  final String id;           // UUID generado al crear
  final String nombre;       // Ej: "GPS ModoGPS", "Seguro de Carga"
  final String tipo;         // Tipo de gasto: Seguro, GPS, Arriendo, Leasing, etc.
  final double monto;        // Monto fijo mensual (bruto con IVA si afecto)
  final String? vehicleId;   // null = gasto general, con ID = asignado a vehículo
  final bool activo;         // Para desactivar sin eliminar
  final bool isExento;       // CNT-003: explícito para evitar IVA crédito ilegal en Sueldo/Arriendo/Peaje

  RecurringExpenseModel({
    required this.id,
    required this.nombre,
    required this.tipo,
    required this.monto,
    this.vehicleId,
    this.activo = true,
    bool? isExento,
  }) : isExento = _resolveIsExento(tipo, isExento);

  /// Default tributario chileno por tipo de gasto recurrente (`CNT-003`):
  /// - `'Peaje'`, `'Arriendo'`, `'Sueldo'` → `isExento: true` (sin crédito fiscal IVA)
  /// - `'Seguro'`, `'GPS'`, `'Leasing'`, `'Mantención'`, `'Combustible'`, `'Otros'` → `isExento: false` (afecto a IVA 19%)
  static bool defaultIsExentoForType(String tipo) {
    final lower = tipo.trim().toLowerCase();
    return lower == 'peaje' ||
        lower.contains('arriendo') ||
        ExpenseModel.isSueldoCategory(tipo);
  }

  static bool _resolveIsExento(String tipo, bool? explicit) {
    final lower = tipo.trim().toLowerCase();
    if (lower == 'peaje' || ExpenseModel.isSueldoCategory(tipo)) {
      return true;
    }
    return explicit ?? defaultIsExentoForType(tipo);
  }

  /// Tipo de documento tributario que se inyectará al materializar este gasto recurrente.
  String get effectiveTipoDocumento {
    final lower = tipo.trim().toLowerCase();
    if (lower == 'peaje') return ExpenseModel.docComprobantePeaje;
    return isExento ? ExpenseModel.docFacturaExenta : ExpenseModel.docFacturaAfecta;
  }

  factory RecurringExpenseModel.fromMap(Map<String, dynamic> map) {
    final tipo = (map['tipo'] ?? 'Otros').toString();
    return RecurringExpenseModel(
      id: map['id'] ?? '',
      nombre: map['nombre'] ?? '',
      tipo: tipo,
      monto: (map['monto'] as num?)?.toDouble() ?? 0.0,
      vehicleId: map['vehicleId'],
      activo: map['activo'] ?? true,
      isExento: map['isExento'] as bool?,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'nombre': nombre,
      'tipo': tipo,
      'monto': monto,
      'vehicleId': vehicleId,
      'activo': activo,
      'isExento': isExento,
    };
  }

  RecurringExpenseModel copyWith({
    String? id,
    String? nombre,
    String? tipo,
    double? monto,
    String? vehicleId,
    bool? activo,
    bool? isExento,
    bool clearVehicle = false,
  }) {
    final nextTipo = tipo ?? this.tipo;
    return RecurringExpenseModel(
      id: id ?? this.id,
      nombre: nombre ?? this.nombre,
      tipo: nextTipo,
      monto: monto ?? this.monto,
      vehicleId: clearVehicle ? null : (vehicleId ?? this.vehicleId),
      activo: activo ?? this.activo,
      isExento: isExento ?? this.isExento,
    );
  }
}
