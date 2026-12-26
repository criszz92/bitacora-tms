import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/utils/tms_backbone.dart';
import '../../../auth/domain/models/user_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import 'client_tariff_model.dart';
import 'company_config_model.dart';

/// Documento compacto empaquetado de catálogos por tenant (`empresas/{idEmpresa}/meta/catalogos`),
/// diseñado en Blueprint Sección `8.3` / Bloque `6A` (Escala 20–30 empresas).
///
/// Consolida en **1 sola lectura Firestore cacheable** los catálogos maestros de lectura frecuente
/// (`vehiculos`, `usuarios`, `clientes`, `config`), reduciendo ~60–170 lecturas de inicialización
/// de sesión a `1` lectura, con degradación/fallback transparente si el documento aún no existe
/// o si el tamaño supera el límite seguro de 850 KB (margen amplio bajo el tope de 1 MB de Firestore).
class TenantCatalogBundle {
  static const int currentSchemaVersion = 1;
  static const String metaCollectionName = 'meta';
  static const String docId = 'catalogos';

  /// Límite conservador en bytes para mantener el documento lejos del tope físico de 1 MiB.
  static const int maxSafeBytes = 850 * 1024;

  final int schemaVersion;
  final String idEmpresa;
  final DateTime updatedAt;
  final String? updatedBy;
  final List<VehicleModel> vehiculos;
  final List<UserModel> usuarios;
  final List<ClientTariffModel> clientes;
  final CompanyConfigModel? config;
  final bool clientesPacked;

  const TenantCatalogBundle({
    this.schemaVersion = currentSchemaVersion,
    required this.idEmpresa,
    required this.updatedAt,
    this.updatedBy,
    this.vehiculos = const [],
    this.usuarios = const [],
    this.clientes = const [],
    this.config,
    this.clientesPacked = true,
  });

  /// Convierte recursivamente valores Firestore (`Timestamp`) a tipos JSON-serializables
  /// únicamente para estimar con precisión el tamaño en bytes del payload antes de escribir.
  static dynamic _toSizeEncodable(dynamic value) {
    if (value is Timestamp) {
      return value.toDate().toUtc().toIso8601String();
    }
    if (value is DateTime) {
      return value.toUtc().toIso8601String();
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), _toSizeEncodable(v)));
    }
    if (value is List) {
      return value.map(_toSizeEncodable).toList();
    }
    return value;
  }

  /// Estima el tamaño serializado en bytes UTF-8 del mapa listo para Firestore.
  static int estimatePayloadBytes(Map<String, dynamic> payload) {
    final encoded = jsonEncode(_toSizeEncodable(payload));
    return utf8.encode(encoded).length;
  }

  /// Construye el payload listo para `empresas/{idEmpresa}/meta/catalogos` aplicando
  /// el candado de tamaño seguro (`<= 850 KB`). Si incluir `clientes` excede el umbral,
  /// degrada limpiamente a `clientesPacked: false` (lista vacía) para que `AdminSessionStore`
  /// haga fallback selectivo solo en clientes manteniendo el ahorro en flota, choferes y config.
  /// Retorna `null` si incluso sin `clientes` superara `maxSafeBytes`.
  Map<String, dynamic>? toSafeFirestoreMap({int? maxBytesOverride}) {
    final limit = maxBytesOverride ?? maxSafeBytes;
    final full = _buildFirestoreMap(includeClients: clientesPacked);
    if (estimatePayloadBytes(full) <= limit) {
      return full;
    }
    if (clientesPacked) {
      final compact = _buildFirestoreMap(includeClients: false);
      if (estimatePayloadBytes(compact) <= limit) {
        return compact;
      }
    }
    return null;
  }

  Map<String, dynamic> _buildFirestoreMap({required bool includeClients}) {
    final packedVehicles = vehiculos
        .where((v) => v.idEmpresa.trim() == idEmpresa.trim())
        .map((v) => <String, dynamic>{...v.toMap(), 'id': v.id})
        .toList();
    final packedUsers = usuarios
        .where((u) => u.idEmpresa.trim() == idEmpresa.trim())
        .map((u) => <String, dynamic>{...u.toMap(), 'id': u.uid, 'uid': u.uid})
        .toList();
    final packedClients = includeClients
        ? clientes
            .where((c) => c.idEmpresa.trim() == idEmpresa.trim())
            .map((c) => <String, dynamic>{...c.toMap(), 'id': c.id})
            .toList()
        : const <Map<String, dynamic>>[];

    return <String, dynamic>{
      'schemaVersion': schemaVersion,
      'idEmpresa': idEmpresa.trim(),
      'updatedAt': Timestamp.fromDate(updatedAt),
      if (updatedBy != null && updatedBy!.trim().isNotEmpty)
        'updatedBy': updatedBy!.trim(),
      'vehiculos': packedVehicles,
      'usuarios': packedUsers,
      'clientes': packedClients,
      'clientesPacked': includeClients,
      if (config != null) 'config': config!.toMap(),
      'vehiculosCount': packedVehicles.length,
      'usuariosCount': packedUsers.length,
      'clientesCount': packedClients.length,
    };
  }

  /// Deserializa el documento `empresas/{idEmpresa}/meta/catalogos` validando aislamiento
  /// estricto contra [expectedIdEmpresa]. Retorna `null` si el documento es incompatible o corrupto.
  static TenantCatalogBundle? tryFromMap(
    Map<String, dynamic>? map, {
    required String expectedIdEmpresa,
  }) {
    if (map == null) return null;
    final cleanExpected = expectedIdEmpresa.trim();
    if (cleanExpected.isEmpty) return null;

    final docEmp = (map['idEmpresa'] ?? '').toString().trim();
    if (docEmp != cleanExpected) return null;

    final schema = (map['schemaVersion'] as num?)?.toInt() ?? 0;
    if (schema < 1) return null;

    final rawVeh = map['vehiculos'];
    final rawUsr = map['usuarios'];
    final rawCli = map['clientes'];
    if (rawVeh is! List || rawUsr is! List || rawCli is! List) return null;

    final parsedVehicles = <VehicleModel>[];
    for (final item in rawVeh) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final id = (m['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      final v = VehicleModel.fromMap(m, id);
      if (v.idEmpresa.trim() == cleanExpected) {
        parsedVehicles.add(v);
      }
    }

    final parsedUsers = <UserModel>[];
    for (final item in rawUsr) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final uid = (m['uid'] ?? m['id'] ?? '').toString().trim();
      if (uid.isEmpty) continue;
      final u = UserModel.fromMap(m, uid);
      if (u.idEmpresa.trim() == cleanExpected) {
        parsedUsers.add(u);
      }
    }

    final clientesPacked = map['clientesPacked'] != false;
    final parsedClients = <ClientTariffModel>[];
    if (clientesPacked) {
      for (final item in rawCli) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        final id = (m['id'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final c = ClientTariffModel.fromMap(m, id);
        if (c.idEmpresa.trim() == cleanExpected) {
          parsedClients.add(c);
        }
      }
    }

    CompanyConfigModel? parsedConfig;
    final rawCfg = map['config'];
    if (rawCfg is Map) {
      final cfgMap = Map<String, dynamic>.from(rawCfg);
      parsedConfig = CompanyConfigModel.fromMap(cfgMap, cleanExpected);
    }

    return TenantCatalogBundle(
      schemaVersion: schema,
      idEmpresa: cleanExpected,
      updatedAt: TmsBackbone.parseNullableDate(map['updatedAt']) ?? DateTime.now(),
      updatedBy: map['updatedBy']?.toString(),
      vehiculos: List<VehicleModel>.unmodifiable(parsedVehicles),
      usuarios: List<UserModel>.unmodifiable(parsedUsers),
      clientes: List<ClientTariffModel>.unmodifiable(parsedClients),
      config: parsedConfig,
      clientesPacked: clientesPacked,
    );
  }
}

