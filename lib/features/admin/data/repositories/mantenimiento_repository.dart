import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/models/audit_log_model.dart';
import '../../../../core/models/payment_record.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import '../../domain/models/cuenta_por_pagar_model.dart';
import '../../domain/models/mantenimiento_model.dart';
import '../../domain/services/flujo_caja_real_service.dart';
import '../../domain/services/mantenimiento_engine_service.dart';
import '../../domain/services/sii_dte_csv_parser.dart';
import '../../presentation/providers/admin_provider.dart';
import 'admin_repository.dart';
import 'cuenta_por_pagar_repository.dart';

final mantenimientoRepositoryProvider = Provider<MantenimientoRepository>((ref) {
  return MantenimientoRepository(db: ref.watch(adminFirestoreProvider));
});

/// Repositorio Firestore para Mantenimiento 2.0 (`mantenimientos` + `vehiculos.planPreventivo`, Bloque 2D).
///
/// Disciplina Spark estricta:
/// - Consultas solo por igualdad (`idEmpresa`, opcional `vehicleDocId`) → **0 índices compuestos nuevos**.
/// - Cero listeners en tiempo real; toda lectura es `.get()` bajo demanda cacheada en [AdminSessionStore].
/// - Puente nativo a `RegistrarPagoModal` (2A), `VE-AAAA-NNNN` (2B) y `cuentas_por_pagar` (2C).
class MantenimientoRepository {
  static const String collectionName = 'mantenimientos';

  final FirebaseFirestore _db;

  MantenimientoRepository({FirebaseFirestore? db})
      : _db = db ?? FirebaseFirestore.instance;

  /// Consulta acotada bajo demanda de la Hoja de Vida / OTs de la empresa (o de una unidad/año específicos).
  /// Usa únicamente cláusulas de igualdad (`idEmpresa`, opcional `vehicleDocId`, opcional `anioIntervencion`)
  /// → **0 índices compuestos requeridos** (Bloque 6A: soporta flotas con > 300 OTs históricas).
  Future<List<MantenimientoModel>> fetchMantenimientos({
    required String idEmpresa,
    String? vehicleDocId,
    int? year,
    int limit = 300,
  }) async {
    final emp = idEmpresa.trim();
    if (emp.isEmpty) return const [];

    Query<Map<String, dynamic>> query =
        _db.collection(collectionName).where('idEmpresa', isEqualTo: emp);

    final vDoc = vehicleDocId?.trim() ?? '';
    if (vDoc.isNotEmpty) {
      query = query.where('vehicleDocId', isEqualTo: vDoc);
    }
    if (year != null) {
      query = query.where('anioIntervencion', isEqualTo: year);
    }

    final snap = await query.limit(limit).get();
    final list = snap.docs
        .map((d) => MantenimientoModel.fromMap(d.data(), d.id))
        .where((m) => year == null || m.fechaIntervencion.year == year)
        .toList()
      ..sort((a, b) => b.fechaIntervencion.compareTo(a.fechaIntervencion));
    return list;
  }

  /// Crea una Orden de Trabajo (o registra una intervención directa en Hoja de Vida).
  /// - Si `ot.estadoOt == 'EN_TALLER'`, marca atómicamente `vehiculos/{vehicle.id}.estadoOperativo = 'en_taller'`.
  /// - Si `ot.estadoOt == 'CERRADA'`, actualiza `vehiculos/{vehicle.id}.planPreventivo` en el mismo batch.
  /// - Si proviene de un reporte de chofer ([origenIncidenciaId]), sincroniza `incidencias/{id}`.
  Future<MantenimientoModel> crearOrdenTrabajo({
    required MantenimientoModel ot,
    required VehicleModel vehicle,
    required String adminUid,
    String? adminNombre,
    String? origenIncidenciaId,
    bool enviarACxp = false,
  }) async {
    final emp = vehicle.idEmpresa.trim();
    final actorUid = adminUid.trim();
    if (emp.isEmpty || actorUid.isEmpty) {
      throw ArgumentError('idEmpresa y adminUid son obligatorios.');
    }
    if (ot.idEmpresa.trim() != emp) {
      throw StateError('Aislamiento multi-tenant: OT pertenece a otra empresa.');
    }
    if (ot.descripcion.trim().isEmpty) {
      throw ArgumentError('La descripción de la intervención es obligatoria.');
    }

    final now = DateTime.now();
    final docId = ot.id.trim().isNotEmpty
        ? ot.id.trim()
        : 'OT-${now.millisecondsSinceEpoch}-${const Uuid().v4().substring(0, 6)}';
    final cleanIncId = (origenIncidenciaId ?? ot.origenIncidenciaId)?.trim();
    final hasInc = cleanIncId != null && cleanIncId.isNotEmpty;

    String? createdCxpId;
    CuentaPorPagarModel? linkedCxp;
    if (enviarACxp && ot.isCerrada && ot.costoTotal > 0) {
      createdCxpId = 'cxp_ot_$docId';
      final neto = ot.costoNeto > 0 ? ot.costoNeto : (ot.costoTotal / 1.19).roundToDouble();
      final iva = (ot.costoTotal - neto).clamp(0.0, ot.costoTotal);
      linkedCxp = CuentaPorPagarModel(
        id: createdCxpId,
        idEmpresa: emp,
        origen: CuentaPorPagarModel.origenManual,
        tipoDte: ot.folioFacturaTaller != null && ot.folioFacturaTaller!.trim().isNotEmpty
            ? TipoDteCompra.facturaElectronica
            : TipoDteCompra.cuotaManualSinDte,
        rutEmisor: SiiDteCsvParser.normalizarRut(ot.rutProveedorTaller ?? 'SIN-RUT'),
        razonSocialEmisor: (ot.proveedorTaller?.trim().isNotEmpty == true)
            ? ot.proveedorTaller!.trim()
            : 'Taller Mantenimiento (${vehicle.patente})',
        folio: (ot.folioFacturaTaller?.trim().isNotEmpty == true)
            ? ot.folioFacturaTaller!.trim()
            : docId,
        fechaDocumento: ot.fechaCierre ?? ot.fechaIntervencion,
        fechaVencimiento: (ot.fechaCierre ?? ot.fechaIntervencion).add(const Duration(days: 30)),
        periodoContable: FlujoCajaRealService.formatPeriodo(ot.fechaCierre ?? ot.fechaIntervencion),
        categoria: CategoriaCompraCxp.tallerMantenimiento,
        montoNeto: neto,
        montoIvaRecuperable: iva,
        montoTotal: ot.costoTotal,
        estado: EstadoCuentaPorPagar.pendiente,
        creadoPor: actorUid,
        creadoAt: now,
        notas: 'Generado desde OT $docId · ${vehicle.patente}',
      );
    }

    final built = ot.copyWith(
      id: docId,
      idEmpresa: emp,
      vehicleId: vehicle.patente,
      vehicleDocId: vehicle.id,
      esSemirremolque: vehicle.isSemirremolque,
      fechaIngresoTaller: ot.isEnTaller ? (ot.fechaIngresoTaller ?? now) : ot.fechaIngresoTaller,
      fechaCierre: ot.isCerrada ? (ot.fechaCierre ?? now) : ot.fechaCierre,
      origenIncidenciaId: hasInc ? cleanIncId : null,
      cxpDocId: createdCxpId ?? ot.cxpDocId,
      creadoPor: actorUid,
      creadoAt: now,
    );

    final batch = _db.batch();
    batch.set(
      _db.collection(collectionName).doc(docId),
      built.toMap(useFirestoreTimestamps: true),
    );

    final vehiclePatch = <String, dynamic>{};
    if (built.isEnTaller) {
      vehiclePatch['estadoOperativo'] = 'en_taller';
    } else if (built.isCerrada && built.componentesAtendidos.isNotEmpty) {
      final nextPlan = MantenimientoEngineService.applyClosedWorkOrderToPlan(
        vehicle: vehicle,
        componentesAtendidos: built.componentesAtendidos,
        fechaCierre: built.fechaCierre ?? now,
        odometroCierre: built.odometroRegistro,
        otId: docId,
      );
      vehiclePatch['planPreventivo'] = nextPlan;
      if (!vehicle.isSemirremolque &&
          built.componentesAtendidos.contains('aceiteMotor') &&
          built.odometroRegistro != null &&
          built.odometroRegistro! > 0) {
        final interval = (nextPlan['aceiteMotor']?['intervaloKm'] as num?)?.toDouble() ?? 15000.0;
        vehiclePatch['lastServiceOdometer'] = built.odometroRegistro!;
        vehiclePatch['nextOilChangeKm'] = built.odometroRegistro! + interval;
      }
    }
    if (vehiclePatch.isNotEmpty) {
      batch.update(_db.collection('vehiculos').doc(vehicle.id), vehiclePatch);
    }

    if (hasInc) {
      batch.update(_db.collection('incidencias').doc(cleanIncId), {
        'estado': built.isCerrada
            ? 'Solucionado'
            : (built.isEnTaller ? 'En Taller' : 'Pendiente'),
        if (built.isEnTaller || built.isCerrada)
          'fechaIngresoTaller': (built.fechaIngresoTaller ?? now).toIso8601String(),
        if (built.isCerrada) 'fechaResolucion': (built.fechaCierre ?? now).toIso8601String(),
        if (built.costoTotal > 0) 'costoReparacion': built.costoTotal,
        if (built.proveedorTaller != null) 'tallerProveedor': built.proveedorTaller,
      });
    }

    if (linkedCxp != null && createdCxpId != null) {
      batch.set(
        _db.collection(CuentaPorPagarRepository.collectionName).doc(createdCxpId),
        linkedCxp.toMap(useFirestoreTimestamps: true),
      );
    }

    final auditId = const Uuid().v4();
    final audit = AuditLogModel(
      id: auditId,
      idUsuario: actorUid,
      nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
      idEmpresa: emp,
      accion: 'CREACION_OT_MANTENIMIENTO_2D',
      coleccion: collectionName,
      documentoId: docId,
      detalles: {
        'vehicleId': vehicle.patente,
        'vehicleDocId': vehicle.id,
        'tipoIntervencion': built.tipoIntervencion,
        'estadoOt': built.estadoOt,
        'costoTotal': built.costoTotal,
        if (hasInc) 'origenIncidenciaId': cleanIncId,
        'cxpDocId': ?createdCxpId,
      },
      fecha: now,
    );
    final auditMap = audit.toMap();
    auditMap['fecha'] = FieldValue.serverTimestamp();
    batch.set(_db.collection('auditoria').doc(auditId), auditMap);

    await batch.commit();

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: {
        AdminCacheTopic.mantenimientos,
        if (vehiclePatch.isNotEmpty) AdminCacheTopic.vehiculos,
        if (hasInc) AdminCacheTopic.incidencias,
        if (linkedCxp != null) AdminCacheTopic.cuentasPorPagar,
      },
    );
    return built;
  }

  /// Transiciona una Orden de Trabajo (`PENDIENTE -> EN_TALLER -> CERRADA`):
  /// - `EN_TALLER`: inmoviliza `vehiculos/{id}.estadoOperativo = 'en_taller'` (alerta/bloqueo en Despacho).
  /// - `CERRADA`: libera `vehiculos/{id}.estadoOperativo = 'disponible'`, actualiza `planPreventivo`
  ///   (reseteando los contadores atendidos), cierra la incidencia de origen si existe y crea CxP si [enviarACxp] == true.
  Future<MantenimientoModel> transicionarEstadoOt({
    required MantenimientoModel ot,
    required VehicleModel vehicle,
    required String nuevoEstado,
    required String adminUid,
    String? adminNombre,
    double? odometroCierre,
    String? diagnosticoFinal,
    double? costoFinalNeto,
    double? costoFinalTotal,
    List<RepuestoMantenimientoItem>? repuestosFinales,
    List<String>? componentesAtendidos,
    bool enviarACxp = false,
  }) async {
    final emp = vehicle.idEmpresa.trim();
    final actorUid = adminUid.trim();
    final targetEstado = nuevoEstado.trim().toUpperCase();
    if (!EstadoOrdenTrabajo.all.contains(targetEstado)) {
      throw ArgumentError('Estado de OT inválido: $nuevoEstado.');
    }
    if (ot.idEmpresa.trim() != emp) {
      throw StateError('Aislamiento multi-tenant: OT pertenece a otra empresa.');
    }

    final now = DateTime.now();
    final finalRepuestos = repuestosFinales ?? ot.repuestos;
    final finalCostoRepuestos = finalRepuestos.fold<double>(0.0, (s, r) => s + r.subtotal);
    final finalTotal = costoFinalTotal ?? ot.costoTotal;
    final finalNeto = costoFinalNeto ??
        (ot.costoNeto > 0 ? ot.costoNeto : (finalTotal / 1.19).roundToDouble());
    final finalComps = componentesAtendidos ?? ot.componentesAtendidos;
    final finalOdo = odometroCierre ?? ot.odometroRegistro;

    String? createdCxpId;
    CuentaPorPagarModel? linkedCxp;
    if (enviarACxp &&
        targetEstado == EstadoOrdenTrabajo.cerrada &&
        ot.cxpDocId == null &&
        finalTotal > 0) {
      createdCxpId = 'cxp_ot_${ot.id}';
      final iva = (finalTotal - finalNeto).clamp(0.0, finalTotal);
      linkedCxp = CuentaPorPagarModel(
        id: createdCxpId,
        idEmpresa: emp,
        origen: CuentaPorPagarModel.origenManual,
        tipoDte: ot.folioFacturaTaller != null && ot.folioFacturaTaller!.trim().isNotEmpty
            ? TipoDteCompra.facturaElectronica
            : TipoDteCompra.cuotaManualSinDte,
        rutEmisor: SiiDteCsvParser.normalizarRut(ot.rutProveedorTaller ?? 'SIN-RUT'),
        razonSocialEmisor: (ot.proveedorTaller?.trim().isNotEmpty == true)
            ? ot.proveedorTaller!.trim()
            : 'Taller Mantenimiento (${vehicle.patente})',
        folio: (ot.folioFacturaTaller?.trim().isNotEmpty == true)
            ? ot.folioFacturaTaller!.trim()
            : ot.id,
        fechaDocumento: now,
        fechaVencimiento: now.add(const Duration(days: 30)),
        periodoContable: FlujoCajaRealService.formatPeriodo(now),
        categoria: CategoriaCompraCxp.tallerMantenimiento,
        montoNeto: finalNeto,
        montoIvaRecuperable: iva,
        montoTotal: finalTotal,
        estado: EstadoCuentaPorPagar.pendiente,
        creadoPor: actorUid,
        creadoAt: now,
        notas: 'Generado al cerrar OT ${ot.id} · ${vehicle.patente}',
      );
    }

    final updatedOt = ot.copyWith(
      estadoOt: targetEstado,
      diagnostico: (diagnosticoFinal?.trim().isNotEmpty == true)
          ? diagnosticoFinal!.trim()
          : ot.diagnostico,
      repuestos: finalRepuestos,
      costoRepuestos: finalCostoRepuestos,
      costoNeto: finalNeto,
      costoTotal: finalTotal,
      componentesAtendidos: finalComps,
      odometroRegistro: finalOdo,
      fechaIngresoTaller: targetEstado == EstadoOrdenTrabajo.enTaller
          ? (ot.fechaIngresoTaller ?? now)
          : ot.fechaIngresoTaller,
      fechaCierre: targetEstado == EstadoOrdenTrabajo.cerrada ? now : ot.fechaCierre,
      cxpDocId: createdCxpId ?? ot.cxpDocId,
      updatedBy: actorUid,
      updatedAt: now,
    );

    final batch = _db.batch();
    final otUpdate = <String, dynamic>{
      'estadoOt': updatedOt.estadoOt,
      'costoRepuestos': updatedOt.costoRepuestos,
      'costoNeto': updatedOt.costoNeto,
      'costoTotal': updatedOt.costoTotal,
      'updatedBy': actorUid,
      'updatedAt': FieldValue.serverTimestamp(),
      if (updatedOt.diagnostico != null) 'diagnostico': updatedOt.diagnostico,
      if (updatedOt.repuestos.isNotEmpty)
        'repuestos': updatedOt.repuestos.map((r) => r.toMap()).toList(),
      if (updatedOt.componentesAtendidos.isNotEmpty)
        'componentesAtendidos': updatedOt.componentesAtendidos,
      if (updatedOt.odometroRegistro != null) 'odometroRegistro': updatedOt.odometroRegistro,
      if (updatedOt.fechaIngresoTaller != null)
        'fechaIngresoTaller': updatedOt.fechaIngresoTaller!.toIso8601String(),
      if (updatedOt.fechaCierre != null) 'fechaCierre': updatedOt.fechaCierre!.toIso8601String(),
      if (updatedOt.cxpDocId != null) 'cxpDocId': updatedOt.cxpDocId,
    };
    batch.update(_db.collection(collectionName).doc(ot.id), otUpdate);

    final vehiclePatch = <String, dynamic>{};
    if (targetEstado == EstadoOrdenTrabajo.enTaller) {
      vehiclePatch['estadoOperativo'] = 'en_taller';
    } else if (targetEstado == EstadoOrdenTrabajo.cerrada) {
      if (vehicle.estadoOperativo.trim().toLowerCase() == 'en_taller') {
        vehiclePatch['estadoOperativo'] = 'disponible';
      }
      if (finalComps.isNotEmpty) {
        final nextPlan = MantenimientoEngineService.applyClosedWorkOrderToPlan(
          vehicle: vehicle,
          componentesAtendidos: finalComps,
          fechaCierre: now,
          odometroCierre: finalOdo,
          otId: ot.id,
        );
        vehiclePatch['planPreventivo'] = nextPlan;
        if (!vehicle.isSemirremolque &&
            finalComps.contains('aceiteMotor') &&
            finalOdo != null &&
            finalOdo > 0) {
          final interval = (nextPlan['aceiteMotor']?['intervaloKm'] as num?)?.toDouble() ?? 15000.0;
          vehiclePatch['lastServiceOdometer'] = finalOdo;
          vehiclePatch['nextOilChangeKm'] = finalOdo + interval;
        }
      }
    }
    if (vehiclePatch.isNotEmpty) {
      batch.update(_db.collection('vehiculos').doc(vehicle.id), vehiclePatch);
    }

    if (ot.origenIncidenciaId != null && ot.origenIncidenciaId!.trim().isNotEmpty) {
      batch.update(_db.collection('incidencias').doc(ot.origenIncidenciaId!.trim()), {
        'estado': targetEstado == EstadoOrdenTrabajo.cerrada
            ? 'Solucionado'
            : (targetEstado == EstadoOrdenTrabajo.enTaller ? 'En Taller' : 'Pendiente'),
        if (targetEstado == EstadoOrdenTrabajo.enTaller)
          'fechaIngresoTaller': now.toIso8601String(),
        if (targetEstado == EstadoOrdenTrabajo.cerrada)
          'fechaResolucion': now.toIso8601String(),
        if (finalTotal > 0) 'costoReparacion': finalTotal,
      });
    }

    if (linkedCxp != null && createdCxpId != null) {
      batch.set(
        _db.collection(CuentaPorPagarRepository.collectionName).doc(createdCxpId),
        linkedCxp.toMap(useFirestoreTimestamps: true),
      );
    }

    final auditId = const Uuid().v4();
    final audit = AuditLogModel(
      id: auditId,
      idUsuario: actorUid,
      nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
      idEmpresa: emp,
      accion: targetEstado == EstadoOrdenTrabajo.cerrada
          ? 'CIERRE_OT_MANTENIMIENTO_2D'
          : 'CAMBIO_ESTADO_OT_2D',
      coleccion: collectionName,
      documentoId: ot.id,
      detalles: {
        'vehicleId': vehicle.patente,
        'estadoAnterior': ot.estadoOt,
        'estadoNuevo': targetEstado,
        'costoTotal': finalTotal,
        'cxpDocId': ?createdCxpId,
      },
      fecha: now,
    );
    final auditMap = audit.toMap();
    auditMap['fecha'] = FieldValue.serverTimestamp();
    batch.set(_db.collection('auditoria').doc(auditId), auditMap);

    await batch.commit();

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: {
        AdminCacheTopic.mantenimientos,
        if (vehiclePatch.isNotEmpty) AdminCacheTopic.vehiculos,
        if (ot.origenIncidenciaId != null) AdminCacheTopic.incidencias,
        if (linkedCxp != null) AdminCacheTopic.cuentasPorPagar,
      },
    );
    return updatedOt;
  }

  /// Registra el pago de una intervención de mantenimiento desde `RegistrarPagoModal` (2A)
  /// emitiendo correlativo `VE-AAAA-NNNN` en pagos en `EFECTIVO` (2B) + auditoría inmutable.
  Future<PaymentRecord> registrarPagoMantenimiento({
    required MantenimientoModel ot,
    required PaymentRecord payment,
    required String adminUid,
    String? adminNombre,
  }) async {
    final emp = ot.idEmpresa.trim();
    final actorUid = adminUid.trim();
    if (emp.isEmpty || actorUid.isEmpty) {
      throw ArgumentError('idEmpresa y adminUid son obligatorios.');
    }
    if (ot.costoTotal <= 0) {
      throw ArgumentError('La intervención debe tener costoTotal > \$0 para registrar pago.');
    }

    final now = DateTime.now();
    final payDate = payment.fechaPago ?? now;
    final paidBase = payment.copyWith(
      estadoPago: PaymentRecord.estadoPagado,
      fechaPago: payDate,
      pagadoPor: payment.pagadoPor ?? actorUid,
      pagadoAt: payment.pagadoAt ?? now,
    );
    final docRef = _db.collection(collectionName).doc(ot.id);
    final auditId = const Uuid().v4();
    late PaymentRecord savedPayment;

    if (paidBase.isCashPayment) {
      final year = payDate.year;
      final counterRef = _db.collection('contadores').doc('vales_efectivo_${emp}_$year');
      savedPayment = await _db.runTransaction<PaymentRecord>((tx) async {
        final otSnap = await tx.get(docRef);
        final counterSnap = await tx.get(counterRef);
        if (!otSnap.exists || otSnap.data() == null) {
          throw StateError('La orden de trabajo ${ot.id} no existe.');
        }
        if ((otSnap.data()!['idEmpresa'] ?? '').toString().trim() != emp) {
          throw StateError('Acceso denegado: OT pertenece a otra empresa.');
        }

        final nextSeq = ((counterSnap.data()?['seq'] as num?)?.toInt() ?? 0) + 1;
        final folio = PaymentRecord.formatCashVoucherFolio(year, nextSeq);
        final hash = PaymentRecord.computeVerificationHash(
          folioEfectivo: folio,
          idEmpresa: emp,
          receptorUid: ot.proveedorTaller ?? ot.vehicleId,
          monto: ot.costoTotal,
          fechaPago: payDate,
        );
        final enriched = paidBase.copyWith(
          folioEfectivo: folio,
          estadoConformidad: PaymentRecord.conformidadEntregadoPorConfirmar,
          hashVerificacion: hash,
        );

        final counterPayload = <String, dynamic>{
          'idEmpresa': emp,
          'tipo': 'vales_efectivo',
          'anio': year,
          'seq': nextSeq,
          'updatedAt': FieldValue.serverTimestamp(),
        };
        if (counterSnap.exists) {
          tx.update(counterRef, counterPayload);
        } else {
          tx.set(counterRef, counterPayload);
        }

        tx.update(docRef, {
          'updatedBy': actorUid,
          'updatedAt': FieldValue.serverTimestamp(),
          ...enriched.toFlatMap(useFirestoreTimestamps: true),
        });

        final audit = AuditLogModel(
          id: auditId,
          idUsuario: actorUid,
          nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
          idEmpresa: emp,
          accion: 'PAGO_MANTENIMIENTO_2D',
          coleccion: collectionName,
          documentoId: ot.id,
          detalles: {
            'vehicleId': ot.vehicleId,
            'costoTotal': ot.costoTotal,
            'metodoPago': enriched.metodoPago,
            'folioEfectivo': enriched.folioEfectivo,
          },
          fecha: now,
        );
        final auditMap = audit.toMap();
        auditMap['fecha'] = FieldValue.serverTimestamp();
        tx.set(_db.collection('auditoria').doc(auditId), auditMap);
        return enriched;
      });
    } else {
      savedPayment = paidBase;
      final audit = AuditLogModel(
        id: auditId,
        idUsuario: actorUid,
        nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
        idEmpresa: emp,
        accion: 'PAGO_MANTENIMIENTO_2D',
        coleccion: collectionName,
        documentoId: ot.id,
        detalles: {
          'vehicleId': ot.vehicleId,
          'costoTotal': ot.costoTotal,
          'metodoPago': paidBase.metodoPago,
          'bancoOrigen': paidBase.bancoOrigen,
          'numeroOperacion': paidBase.numeroOperacion,
        },
        fecha: now,
      );
      final auditMap = audit.toMap();
      auditMap['fecha'] = FieldValue.serverTimestamp();

      final batch = _db.batch();
      batch.update(docRef, {
        'updatedBy': actorUid,
        'updatedAt': FieldValue.serverTimestamp(),
        ...paidBase.toFlatMap(useFirestoreTimestamps: true),
      });
      batch.set(_db.collection('auditoria').doc(auditId), auditMap);
      await batch.commit();
    }

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.mantenimientos},
    );
    return savedPayment;
  }

  /// Actualiza el mapa resumen `planPreventivo` (multi-contadores y neumáticos por eje) en `vehiculos/{id}`
  /// usando 1 sola clave top-level y dejando trazabilidad en `auditoria`.
  Future<void> actualizarPlanPreventivoYNeumaticos({
    required VehicleModel vehicle,
    required Map<String, dynamic> planPreventivo,
    required String adminUid,
    String? adminNombre,
  }) async {
    final emp = vehicle.idEmpresa.trim();
    final actorUid = adminUid.trim();
    if (emp.isEmpty || actorUid.isEmpty) {
      throw ArgumentError('idEmpresa y adminUid son obligatorios.');
    }

    final auditId = const Uuid().v4();
    final audit = AuditLogModel(
      id: auditId,
      idUsuario: actorUid,
      nombreUsuario: (adminNombre?.trim().isNotEmpty == true) ? adminNombre!.trim() : 'Administrador',
      idEmpresa: emp,
      accion: 'ACTUALIZACION_PLAN_PREVENTIVO_2D',
      coleccion: 'vehiculos',
      documentoId: vehicle.id,
      detalles: {
        'patente': vehicle.patente,
        'clavesPlan': planPreventivo.keys.toList(),
      },
      fecha: DateTime.now(),
    );
    final auditMap = audit.toMap();
    auditMap['fecha'] = FieldValue.serverTimestamp();

    final batch = _db.batch();
    batch.update(_db.collection('vehiculos').doc(vehicle.id), {
      'planPreventivo': planPreventivo,
    });
    batch.set(_db.collection('auditoria').doc(auditId), auditMap);
    await batch.commit();

    AdminCacheSyncBus.notify(
      idEmpresa: emp,
      topics: const {AdminCacheTopic.vehiculos},
    );
  }
}
