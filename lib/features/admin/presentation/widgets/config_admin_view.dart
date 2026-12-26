import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/admin_provider.dart';
import '../../domain/models/company_config_model.dart';
import '../../domain/models/recurring_expense_model.dart';
import '../../domain/services/cierre_mensual_service.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../trips/domain/models/expense_model.dart';
import '../../../trips/domain/models/vehicle_model.dart';
import 'csv_importer_dialog.dart';
import 'commission_rule_banner.dart';
import 'tenant_excel_importer_dialog.dart';
import '../../../../core/models/fiscal_parameters_model.dart';
import '../../../../core/utils/number_utils.dart';
import '../../../../core/utils/rut_validator.dart';
import 'package:bitacora/core/theme/app_theme.dart';

class ConfigAdminView extends ConsumerStatefulWidget {
  static const int maxLogoFileBytes = 2 * 1024 * 1024; // 2 MB (SEC-028)

  const ConfigAdminView({super.key});

  @override
  ConsumerState<ConfigAdminView> createState() => _ConfigAdminViewState();
}

class _ConfigAdminViewState extends ConsumerState<ConfigAdminView> {
  final _sueldoMinimoCtrl = TextEditingController();
  final _umbralKmCtrl = TextEditingController();
  final _tasaSISCtrl = TextEditingController();
  final _tasaMutualCtrl = TextEditingController();
  final _comisionCtrl = TextEditingController();
  final _utmCtrl = TextEditingController();
  final _dieselNetoCtrl = TextEditingController();
  final _diasLaboralesCtrl = TextEditingController();
  final _margenObjetivoCtrl = TextEditingController();
  final _ppmCtrl = TextEditingController();
  final _remanenteCtrl = TextEditingController();
  final _periodoInicioRemanenteCtrl = TextEditingController();
  final _recuperacionIepdCtrl = TextEditingController();

  // Emisor
  final _razonSocialCtrl = TextEditingController();
  final _rutCtrl = TextEditingController();
  final _giroCtrl = TextEditingController();
  final _direccionCtrl = TextEditingController();
  final _telefonoCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  String _logoBase64 = '';
  Uint8List? _logoPreviewBytes;
  bool _isUploadingLogo = false;
  
  String _tipoViatico = 'POR_JORNADA';
  bool _exigirArt25BisEstricto = false;
  bool _bloquearDespachoEnTaller = true;
  bool _usaGpsSatelital = false;
  bool _integracionZiyuHabilitada = false;
  bool _modogpsHabilitado = false;
  bool _iaHabilitada = false;
  bool _onboardingCompletado = false;
  double _viaticoDiaHabilBase = 0.0;
  double _viaticoFestivoBase = 0.0;

  @override
  void dispose() {
    _sueldoMinimoCtrl.dispose();
    _umbralKmCtrl.dispose();
    _tasaSISCtrl.dispose();
    _tasaMutualCtrl.dispose();
    _comisionCtrl.dispose();
    _utmCtrl.dispose();
    _dieselNetoCtrl.dispose();
    _diasLaboralesCtrl.dispose();
    _margenObjetivoCtrl.dispose();
    _ppmCtrl.dispose();
    _remanenteCtrl.dispose();
    _periodoInicioRemanenteCtrl.dispose();
    _recuperacionIepdCtrl.dispose();
    _razonSocialCtrl.dispose();
    _rutCtrl.dispose();
    _giroCtrl.dispose();
    _direccionCtrl.dispose();
    _telefonoCtrl.dispose();
    _emailCtrl.dispose();
    super.dispose();
  }
  bool _isSaving = false;

  List<Map<String, dynamic>> _maintenanceRules = [];
  List<RecurringExpenseModel> _recurringExpenses = [];
  FiscalParametersCatalog _fiscalCatalog = FiscalParametersCatalog.defaultSeed();
  String? _selectedLey19764TramoId;
  bool _ley19764TramoConfigurado = false;

  String? _loadedConfigId;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      final config = ref.read(companyConfigProvider).value;
      if (config != null) _loadConfig(config);
    });
  }

  void _loadConfig(CompanyConfigModel config) {
    _loadedConfigId = config.idEmpresa;
    _sueldoMinimoCtrl.text = config.sueldoMinimo.toStringAsFixed(0);
    _umbralKmCtrl.text = config.umbralKilometrosViatico.toStringAsFixed(0);
    _tasaSISCtrl.text = config.tasaSIS.toString();
    _tasaMutualCtrl.text = config.tasaMutual.toString();
    _comisionCtrl.text = config.porcentajeComision.toString();
    _utmCtrl.text = config.valorUTM.toStringAsFixed(0);
    _dieselNetoCtrl.text = config.precioDieselNeto.toStringAsFixed(0);
    _diasLaboralesCtrl.text = config.diasLaboralesMes.toString();
    _margenObjetivoCtrl.text = config.margenObjetivoCotizacion.toStringAsFixed(1);
    _ppmCtrl.text = config.tasaPPM.toStringAsFixed(1);
    _remanenteCtrl.text = config.remanenteCreditoFiscalAcumulado.toStringAsFixed(0);
    _periodoInicioRemanenteCtrl.text = config.periodoInicioRemanente ?? '';
    _fiscalCatalog = config.effectiveFiscalCatalog;
    _ley19764TramoConfigurado = config.ley19764TramoConfigurado;
    final nowDate = DateTime.now();
    _selectedLey19764TramoId = config.parametrosFiscales?.selectedLey19764TramoId ??
        (config.ley19764TramoConfigurado
            ? _fiscalCatalog.findBracketIdByPercentage(config.porcentajeRecuperacionIepd, nowDate)
            : null);
    _recuperacionIepdCtrl.text = config.ley19764TramoConfigurado
        ? config.resolveLey19764Percentage(nowDate).toString()
        : '';
    _razonSocialCtrl.text = config.emisorRazonSocial;
    _rutCtrl.text = config.emisorRut;
    _giroCtrl.text = config.emisorGiro;
    _direccionCtrl.text = config.emisorDireccion;
    _telefonoCtrl.text = config.emisorTelefono;
    _emailCtrl.text = config.emisorEmail;
    _tipoViatico = config.tipoViatico;
    _exigirArt25BisEstricto = config.extras['exigirArt25BisEstricto'] as bool? ?? false;
    _bloquearDespachoEnTaller = config.bloquearDespachoEnTaller;
    _usaGpsSatelital = config.usaGpsSatelital;
    _integracionZiyuHabilitada = config.integracionZiyuHabilitada;
    _modogpsHabilitado = config.modogpsHabilitado;
    _iaHabilitada = config.iaHabilitada;
    _onboardingCompletado = config.onboardingCompletado;
    _viaticoDiaHabilBase = config.viaticoDiaHabilBase;
    _viaticoFestivoBase = config.viaticoFestivoBase;
    _logoBase64 = config.emisorLogoBase64;
    _logoPreviewBytes = config.emisorLogoBase64.isNotEmpty
        ? base64Decode(config.emisorLogoBase64)
        : null;
    _maintenanceRules = List<Map<String, dynamic>>.from(config.maintenanceRules.map((e) => Map<String, dynamic>.from(e)));
    _recurringExpenses = List<RecurringExpenseModel>.from(config.gastosRecurrentes);
  }

  Future<void> _pickLogo() async {
    setState(() => _isUploadingLogo = true);
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final bytes = result.files.first.bytes;
      if (bytes == null) return;

      // SEC-028: rechazar archivos > 2 MB antes de decodificar la imagen en memoria
      if (bytes.length > ConfigAdminView.maxLogoFileBytes) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('La imagen supera el límite máximo permitido de 2 MB. Comprímela antes de subirla.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      // Decodificar la imagen (soporta PNG, JPEG, BMP, GIF, etc.)
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No se pudo leer la imagen. Intenta con PNG o JPEG.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      // Redimensionar a máx 300px de ancho manteniendo proporción
      final resized = decoded.width > 300
          ? img.copyResize(decoded, width: 300)
          : decoded;

      // Re-codificar como PNG (preserva transparencia para logos)
      final compressedBytes = Uint8List.fromList(img.encodePng(resized));

      final b64 = base64Encode(compressedBytes);
      setState(() {
        _logoBase64 = b64;
        _logoPreviewBytes = compressedBytes;
      });

      if (mounted) {
        final sizeKB = (compressedBytes.lengthInBytes / 1024).toStringAsFixed(1);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✓ Logo procesado: ${resized.width}x${resized.height}px · $sizeKB KB'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al procesar logo: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploadingLogo = false);
    }
  }

  Future<void> _saveConfig() async {
    setState(() => _isSaving = true);
    try {
      final user = ref.read(currentUserProfileProvider).value;
      if (user == null) return;

      final currentConfig = ref.read(companyConfigProvider).value;

      final rawAnchor = _periodoInicioRemanenteCtrl.text.trim();
      if (rawAnchor.isNotEmpty && !CierreMensualService.isValidMonthKey(rawAnchor)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Mes-Ancla Remanente inválido. Usa el formato YYYY-MM (ej: 2026-10) o déjalo vacío.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      // CNT-031: Validar RUT Módulo 11 antes de persistir
      final rutError = RutValidator.validateField(_rutCtrl.text, required: false);
      if (rutError != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('RUT Empresa: $rutError'), backgroundColor: Colors.red),
          );
        }
        return;
      }
      final formattedRut = _rutCtrl.text.trim().isEmpty
          ? ''
          : RutValidator.format(_rutCtrl.text);
      _rutCtrl.text = formattedRut;

      final rawComision = _comisionCtrl.text.trim();
      final double parsedComision;
      if (rawComision.isEmpty) {
        parsedComision = 0.0;
      } else {
        final comVal = NumberUtils.parseClDecimal(rawComision);
        if (comVal == null || comVal < 0 || comVal > 100) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Comisión por Facturación inválida. Ingresa un porcentaje entre 0 y 100 (ej: 8,5).'),
                backgroundColor: Colors.red,
              ),
            );
          }
          return;
        }
        parsedComision = comVal;
      }

      final updatedCatalog = _fiscalCatalog.copyWith(
        selectedLey19764TramoId: _selectedLey19764TramoId,
        clearSelectedLey19764TramoId: _selectedLey19764TramoId == null,
      );
      final selectedBracket = updatedCatalog.resolveSelectedBracket(DateTime.now());
      final double? resolvedIepdPct = selectedBracket != null
          ? selectedBracket.porcentajeRecuperacion
          : (_ley19764TramoConfigurado
              ? NumberUtils.parseClDecimal(_recuperacionIepdCtrl.text)
              : null);

      final newConfig = CompanyConfigModel(
        idEmpresa: user.idEmpresa,
        sueldoMinimo: NumberUtils.parseClpInt(_sueldoMinimoCtrl.text)?.toDouble() ??
            (currentConfig?.sueldoMinimo ?? CompanyConfigModel.defaultSeedSueldoMinimo),
        umbralKilometrosViatico: NumberUtils.parseClDecimal(_umbralKmCtrl.text) ??
            (currentConfig?.umbralKilometrosViatico ?? 100),
        tasaSIS: NumberUtils.parseClDecimal(_tasaSISCtrl.text) ??
            (currentConfig?.tasaSIS ?? CompanyConfigModel.defaultSeedTasaSis),
        tasaMutual: NumberUtils.parseClDecimal(_tasaMutualCtrl.text) ??
            (currentConfig?.tasaMutual ?? CompanyConfigModel.defaultSeedTasaMutual),
        porcentajeComision: parsedComision,
        tipoViatico: _tipoViatico,
        valorUTM: NumberUtils.parseClpInt(_utmCtrl.text)?.toDouble() ??
            (currentConfig?.valorUTM ?? CompanyConfigModel.defaultSeedValorUtm),
        precioDieselNeto: NumberUtils.parseClDecimal(_dieselNetoCtrl.text) ??
            (currentConfig?.precioDieselNeto ?? CompanyConfigModel.defaultSeedPrecioDieselNeto),
        diasLaboralesMes: NumberUtils.parseClpInt(_diasLaboralesCtrl.text) ??
            (currentConfig?.diasLaboralesMes ?? 22),
        margenObjetivoCotizacion: NumberUtils.parseClDecimal(_margenObjetivoCtrl.text) ??
            (currentConfig?.margenObjetivoCotizacion ?? 25.0),
        tasaPPM: NumberUtils.parseClDecimal(_ppmCtrl.text) ??
            (currentConfig?.tasaPPM ?? 1.5),
        remanenteCreditoFiscalAcumulado:
            NumberUtils.parseClpInt(_remanenteCtrl.text)?.toDouble() ?? 0.0,
        // CNT-007: permitir borrar periodoInicioRemanente al dejar vacío el campo
        periodoInicioRemanente: rawAnchor.isNotEmpty ? rawAnchor : null,
        cierresMigrados: currentConfig?.cierresMigrados ?? false,
        porcentajeRecuperacionIepd: resolvedIepdPct,
        ley19764TramoConfigurado: selectedBracket != null || resolvedIepdPct != null,
        parametrosFiscales: updatedCatalog,
        maintenanceRules: _maintenanceRules,
        gastosRecurrentes: _recurringExpenses,
        mesesGastosFijosAplicados: currentConfig?.mesesGastosFijosAplicados ?? [],
        utmHistory: currentConfig?.utmHistory ?? {},
        dieselHistory: currentConfig?.dieselHistory ?? {},
        extras: {
          ...(currentConfig?.extras ?? {}),
          'exigirArt25BisEstricto': _exigirArt25BisEstricto,
          'bloquearDespachoEnTaller': _bloquearDespachoEnTaller,
        },
        emisorRazonSocial: _razonSocialCtrl.text.trim(),
        emisorRut: formattedRut,
        emisorGiro: _giroCtrl.text.trim(),
        emisorDireccion: _direccionCtrl.text.trim(),
        emisorTelefono: _telefonoCtrl.text.trim(),
        emisorEmail: _emailCtrl.text.trim(),
        emisorLogoBase64: _logoBase64,
        usaGpsSatelital: _usaGpsSatelital,
        integracionZiyuHabilitada: _integracionZiyuHabilitada,
        modogpsHabilitado: _modogpsHabilitado,
        iaHabilitada: _iaHabilitada,
        onboardingCompletado: _onboardingCompletado,
        viaticoDiaHabilBase: _viaticoDiaHabilBase,
        viaticoFestivoBase: _viaticoFestivoBase,
      );

      await ref.read(adminRepositoryProvider).updateCompanyConfig(newConfig);

      // CNT-008: Si cambiaron parámetros tributarios/laborales, encolar recálculo de meses abiertos
      // (meses bloqueados con `locked: true` jamás son sobrescritos).
      final bool fiscalOrPayrollChanged = currentConfig != null &&
          (currentConfig.sueldoMinimo != newConfig.sueldoMinimo ||
              currentConfig.tasaSIS != newConfig.tasaSIS ||
              currentConfig.tasaMutual != newConfig.tasaMutual ||
              currentConfig.porcentajeComision != newConfig.porcentajeComision ||
              currentConfig.tasaPPM != newConfig.tasaPPM ||
              currentConfig.porcentajeRecuperacionIepd != newConfig.porcentajeRecuperacionIepd ||
              currentConfig.valorUTM != newConfig.valorUTM ||
              currentConfig.remanenteCreditoFiscalAcumulado != newConfig.remanenteCreditoFiscalAcumulado ||
              currentConfig.periodoInicioRemanente != newConfig.periodoInicioRemanente ||
              currentConfig.parametrosFiscales != newConfig.parametrosFiscales);
      if (fiscalOrPayrollChanged) {
        final recalcFrom = CierreMensualService.isValidMonthKey(newConfig.periodoInicioRemanente)
            ? CierreMensualService.parseMonthKey(newConfig.periodoInicioRemanente!)
            : DateTime(DateTime.now().year, DateTime.now().month - 1, 1);
        await ref.read(cierreMensualServiceProvider).queueRecalculation(
              user.idEmpresa,
              recalcFrom,
            );
      }
      
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('✓ Configuración actualizada correctamente')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error al guardar: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _addMaintenanceRule() {
    final nameCtrl = TextEditingController();
    final costCtrl = TextEditingController();
    final kmCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurfaceElevated,
        title: Text('Nueva Regla de Mantenimiento', style: TextStyle(color: context.palette.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildTextField(nameCtrl, 'Nombre (Ej: Neumáticos)', ''),
            const SizedBox(height: 12),
            _buildTextField(costCtrl, 'Costo Total (\$)', 'Ej: 1000000'),
            const SizedBox(height: 12),
            _buildTextField(kmCtrl, 'Duración en Kilómetros', 'Ej: 100000'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
            onPressed: () {
              final name = nameCtrl.text;
              final cost = NumberUtils.parseClpInt(costCtrl.text)?.toDouble() ?? 0.0;
              final km = NumberUtils.parseClDecimal(kmCtrl.text) ?? 0.0;
              
              if (name.isNotEmpty && km > 0) {
                setState(() {
                  _maintenanceRules.add({
                    'name': name,
                    'cost': cost,
                    'km': km,
                  });
                });
                Navigator.pop(ctx);
              }
            },
            child: const Text('Agregar'),
          ),
        ],
      ),
    ).whenComplete(() {
      nameCtrl.dispose();
      costCtrl.dispose();
      kmCtrl.dispose();
    });
  }

  void _addRecurringExpense(List<VehicleModel> vehicles) {
    final nameCtrl = TextEditingController();
    final montoCtrl = TextEditingController();
    String tipo = 'Seguro';
    // CNT-003: 'Seguro' es afecto a IVA 19% por defecto; Peaje/Arriendo/Sueldo son exentos.
    bool isExento = RecurringExpenseModel.defaultIsExentoForType(tipo);
    String? selectedVehicle;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          final bool lockedExento =
              tipo.toLowerCase() == 'peaje' || ExpenseModel.isSueldoCategory(tipo);
          return AlertDialog(
            backgroundColor: context.palette.bgSurfaceElevated,
            title: Text('Nuevo Gasto Fijo Mensual', style: TextStyle(color: context.palette.textPrimary)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildTextField(nameCtrl, 'Nombre descriptivo', 'Ej: GPS ModoGPS, Seguro Carga'),
                  const SizedBox(height: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Tipo de Gasto', style: TextStyle(color: Colors.grey, fontSize: 12)),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(8)),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: tipo,
                            isExpanded: true,
                            dropdownColor: const Color(0xFF2A2A2A),
                            style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
                            items: ['Seguro', 'GPS', 'Arriendo', 'Leasing', 'Combustible', 'Peaje', 'Mantención', 'Sueldo', 'Otros']
                                .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                                .toList(),
                            onChanged: (val) => setDialogState(() {
                              tipo = val!;
                              isExento = RecurringExpenseModel.defaultIsExentoForType(tipo);
                            }),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      isExento ? 'Exento de IVA (0% crédito fiscal)' : 'Afecto a IVA 19% (Factura Afecta)',
                      style: TextStyle(
                        color: isExento ? Colors.amber : Colors.greenAccent,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(
                      lockedExento
                          ? 'Por normativa SII, Peajes y Sueldos jamás generan crédito fiscal IVA.'
                          : (isExento
                              ? 'Se registrará como FACTURA_EXENTA (ej. arriendo sin amoblar).'
                              : 'Se registrará como FACTURA_AFECTA (ej. seguros de flota/carga, GPS, leasing).'),
                      style: TextStyle(color: context.palette.textMuted, fontSize: 11),
                    ),
                    value: isExento,
                    onChanged: lockedExento ? null : (val) => setDialogState(() => isExento = val),
                  ),
                  const SizedBox(height: 12),
                  _buildTextField(montoCtrl, 'Monto Mensual (\$)', 'Ej: 150000'),
                  const SizedBox(height: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Vehículo (opcional)', style: TextStyle(color: Colors.grey, fontSize: 12)),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(8)),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String?>(
                            value: selectedVehicle,
                            isExpanded: true,
                            dropdownColor: const Color(0xFF2A2A2A),
                            style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
                            hint: Text('General (toda la empresa)', style: TextStyle(color: context.palette.textMuted)),
                            items: [
                              DropdownMenuItem(value: null, child: Text('General (toda la empresa)', style: TextStyle(color: context.palette.textSecondary))),
                              ...vehicles.map((v) => DropdownMenuItem(value: v.id, child: Text(v.patente))),
                            ],
                            onChanged: (val) => setDialogState(() => selectedVehicle = val),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, foregroundColor: Colors.black),
                onPressed: () {
                  final name = nameCtrl.text.trim();
                  final monto = NumberUtils.parseClpInt(montoCtrl.text)?.toDouble() ?? 0.0;
                  
                  if (name.isNotEmpty && monto > 0) {
                    setState(() {
                      _recurringExpenses.add(RecurringExpenseModel(
                        id: DateTime.now().millisecondsSinceEpoch.toString(),
                        nombre: name,
                        tipo: tipo,
                        monto: monto,
                        vehicleId: selectedVehicle,
                        activo: true,
                        isExento: lockedExento ? true : isExento,
                      ));
                    });
                    Navigator.pop(ctx);
                  }
                },
                child: const Text('Agregar', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    ).whenComplete(() {
      nameCtrl.dispose();
      montoCtrl.dispose();
    });
  }

  void _editFiscalParameterSet(int index) {
    final existing = _fiscalCatalog.vigencias[index];
    final ivaCtrl = TextEditingController(text: (existing.ivaRate * 100).toStringAsFixed(1));
    final ppmCtrl = TextEditingController(text: existing.ppmDefaultRate.toStringAsFixed(2));
    final iepdBaseCtrl = TextEditingController(text: existing.iepdBaseUtmPorM3.toStringAsFixed(2));
    final immCtrl = TextEditingController(text: existing.immClp.toStringAsFixed(0));
    final gratCtrl = TextEditingController(text: existing.gratificacionTopeMeses.toStringAsFixed(2));
    final sisCtrl = TextEditingController(text: existing.sisRate.toStringAsFixed(2));
    final mutualCtrl = TextEditingController(text: existing.mutualBaseRate.toStringAsFixed(2));
    final notaCtrl = TextEditingController(text: existing.notaVerificacion);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.bgSurfaceElevated,
        title: Text(
          'Editar Vigencia ${existing.vigenciaDesdeKey}',
          style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold),
        ),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildFiscalVerificationBanner(),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: _buildTextField(ivaCtrl, 'Tasa IVA (%)', '19.0')),
                    const SizedBox(width: 10),
                    Expanded(child: _buildTextField(ppmCtrl, 'PPM Base (%)', '1.5')),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _buildTextField(iepdBaseCtrl, 'IEPD Base (UTM/m³)', '1.5')),
                    const SizedBox(width: 10),
                    Expanded(child: _buildTextField(immCtrl, 'IMM (CLP)', '553553')),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _buildTextField(gratCtrl, 'Tope Grat. (IMM)', '4.75')),
                    const SizedBox(width: 10),
                    Expanded(child: _buildTextField(sisCtrl, 'Tasa SIS / Reforma (%)', '3.5')),
                    const SizedBox(width: 10),
                    Expanded(child: _buildTextField(mutualCtrl, 'Tasa Mutual (%)', '3.48')),
                  ],
                ),
                const SizedBox(height: 10),
                _buildTextField(notaCtrl, 'Nota / Respaldo Normativo', kFiscalVerificationTag),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar', style: TextStyle(color: Colors.grey))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, foregroundColor: Colors.black),
            onPressed: () {
              final nextIvaPct = NumberUtils.parseClDecimal(ivaCtrl.text) ?? (existing.ivaRate * 100);
              final nextVigencias = List<FiscalParameterSet>.from(_fiscalCatalog.vigencias);
              nextVigencias[index] = existing.copyWith(
                ivaRate: (nextIvaPct / 100.0).clamp(0.0, 1.0),
                ppmDefaultRate: NumberUtils.parseClDecimal(ppmCtrl.text) ?? existing.ppmDefaultRate,
                iepdBaseUtmPorM3: NumberUtils.parseClDecimal(iepdBaseCtrl.text) ?? existing.iepdBaseUtmPorM3,
                immClp: NumberUtils.parseClpInt(immCtrl.text)?.toDouble() ?? existing.immClp,
                gratificacionTopeMeses: NumberUtils.parseClDecimal(gratCtrl.text) ?? existing.gratificacionTopeMeses,
                sisRate: NumberUtils.parseClDecimal(sisCtrl.text) ?? existing.sisRate,
                mutualBaseRate: NumberUtils.parseClDecimal(mutualCtrl.text) ?? existing.mutualBaseRate,
                notaVerificacion: notaCtrl.text.trim().isNotEmpty ? notaCtrl.text.trim() : kFiscalVerificationTag,
              );
              setState(() {
                _fiscalCatalog = _fiscalCatalog.copyWith(vigencias: nextVigencias);
              });
              Navigator.pop(ctx);
            },
            child: const Text('Aplicar', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    ).whenComplete(() {
      ivaCtrl.dispose();
      ppmCtrl.dispose();
      iepdBaseCtrl.dispose();
      immCtrl.dispose();
      gratCtrl.dispose();
      sisCtrl.dispose();
      mutualCtrl.dispose();
      notaCtrl.dispose();
    });
  }

  Widget _buildFiscalVerificationBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 18),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Valores semilla referenciales — $kFiscalVerificationTag',
              style: TextStyle(color: Colors.amber, fontSize: 12, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final configAsync = ref.watch(companyConfigProvider);
    final vehiclesAsync = ref.watch(adminVehiclesProvider);
    final isSuperAdmin =
        ref.watch(currentUserProfileProvider).value?.isSuperAdmin ?? false;
    final vehicles = (vehiclesAsync.value ?? []).where((v) => v.isTractocamion).toList();

    return configAsync.when(
      loading: () => Center(child: CircularProgressIndicator(color: context.palette.textPrimary)),
      error: (e, s) => Center(child: Text('Error: $e')),
      data: (config) {
        final userProfile = ref.read(currentUserProfileProvider).value;
        final effectiveConfig = config ??
            ((userProfile != null && userProfile.idEmpresa.isNotEmpty)
                ? CompanyConfigModel.initialDefaults(idEmpresa: userProfile.idEmpresa)
                : null);
        if (effectiveConfig != null && _loadedConfigId != effectiveConfig.idEmpresa) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _loadConfig(effectiveConfig));
          });
        }
        return SingleChildScrollView(
          padding: EdgeInsets.all(40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Configuración de Empresa',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: context.palette.textPrimary)),
              Text('Define las reglas de negocio y parámetros financieros globales.',
                  style: TextStyle(color: Colors.grey, fontSize: 14)),
              SizedBox(height: 40),
              
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // --- SECCIÓN POLÍTICA DE VIÁTICOS ---
                  Expanded(
                    flex: 1,
                    child: _buildSectionCard(
                      title: 'Política de Viáticos',
                      icon: Icons.payments_outlined,
                      children: [
                        Text('¿Cómo se deben calcular los viáticos de los conductores?',
                            style: TextStyle(color: context.palette.textSecondary, fontSize: 13)),
                        SizedBox(height: 20),
                        RadioGroup<String>(
                          groupValue: _tipoViatico,
                          onChanged: (val) => setState(() => _tipoViatico = val!),
                          child: Column(
                            children: [
                              _buildRadioOption(
                                title: 'Por Viaje Realizado',
                                subtitle: 'Se paga un viático por cada viaje que supere el umbral de KM.',
                                value: 'POR_VIAJE',
                              ),
                              SizedBox(height: 12),
                              _buildRadioOption(
                                title: 'Por Jornada Diaria',
                                subtitle: 'Se paga un solo viático por día trabajado (si algún viaje supera el umbral).',
                                value: 'POR_JORNADA',
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: 24),
                        _buildTextField(_umbralKmCtrl, 'Umbral de Kilómetros para Viático Largo', 'Ej: 100'),
                      ],
                    ),
                  ),
                  SizedBox(width: 24),
                  // --- SECCIÓN PARÁMETROS FINANCIEROS Y TRIBUTARIOS ---
                  Expanded(
                    flex: 1,
                    child: Column(
                      children: [
                        _buildSectionCard(
                          title: 'Parámetros Financieros',
                          icon: Icons.account_balance_outlined,
                          children: [
                            _buildTextField(_sueldoMinimoCtrl, 'Sueldo Mínimo Nacional (CLP)', 'Ej: 539000'),
                            SizedBox(height: 16),
                            _buildTextField(_comisionCtrl, 'Comisión por Facturación (%)', 'Ej: 10.0'),
                            const SizedBox(height: 10),
                            CommissionRuleBanner(
                              globalCompanyPercentage: _comisionCtrl.text.trim().isEmpty
                                  ? 0.0
                                  : NumberUtils.parseClDecimal(_comisionCtrl.text),
                            ),
                            SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(child: _buildTextField(_tasaSISCtrl, 'Tasa SIS (%)', 'Ej: 1.49')),
                                SizedBox(width: 16),
                                Expanded(child: _buildTextField(_tasaMutualCtrl, 'Tasa Mutual (%)', 'Ej: 0.90')),
                              ],
                            ),
                            SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(child: _buildTextField(_diasLaboralesCtrl, 'Días Laborales/Mes', 'Ej: 22')),
                                SizedBox(width: 16),
                                Expanded(child: _buildTextField(_margenObjetivoCtrl, 'Margen Cotizador (%)', 'Ej: 25.0')),
                              ],
                            ),
                          ],
                        ),
                        SizedBox(height: 24),
                        _buildSectionCard(
                          title: 'Parámetros Tributarios (F29)',
                          icon: Icons.request_quote_outlined,
                          children: [
                            Text('Valores para cálculo de recuperación Ley 19.764',
                                style: TextStyle(color: context.palette.textSecondary, fontSize: 13)),
                            SizedBox(height: 20),
                            Row(
                              children: [
                                Expanded(child: _buildTextField(_utmCtrl, 'Valor UTM del Mes', 'Ej: 65000')),
                                SizedBox(width: 16),
                                Expanded(child: _buildTextField(_dieselNetoCtrl, 'Diésel Neto (Referencia)', 'Ej: 800')),
                              ],
                            ),
                            SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(child: _buildTextField(_remanenteCtrl, '⭐ Remanente IVA Crédito Acumulado', 'Ej: 3991596 (Compra camión)')),
                                SizedBox(width: 16),
                                Expanded(child: _buildTextField(_periodoInicioRemanenteCtrl, 'Mes-Ancla Remanente (YYYY-MM)', 'Ej: 2026-10')),
                                SizedBox(width: 16),
                                Expanded(child: _buildTextField(_ppmCtrl, 'Tasa PPM Mensual (%)', 'Ej: 1.5')),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Builder(builder: (context) {
                              final activeSet = _fiscalCatalog.resolveForDate(DateTime.now());
                              final brackets = activeSet.tramosLey19764;
                              final validIds = brackets.map((b) => b.id).toSet();
                              final effectiveSelectedId =
                                  (_selectedLey19764TramoId != null && validIds.contains(_selectedLey19764TramoId))
                                      ? _selectedLey19764TramoId
                                      : null;
                              return DropdownButtonFormField<String?>(
                                key: ValueKey('ley19764_$effectiveSelectedId'),
                                initialValue: effectiveSelectedId,
                                isExpanded: true,
                                dropdownColor: context.palette.bgSurfaceElevated,
                                style: TextStyle(color: context.palette.textPrimary, fontSize: 13),
                                decoration: InputDecoration(
                                  labelText: 'Tramo Recuperación Diésel (Ley 19.764)',
                                  labelStyle: const TextStyle(color: Colors.grey, fontSize: 13),
                                  helperText: effectiveSelectedId == null
                                      ? 'Sin configurar → se aplica 0% conservador (jamás 80% automático). $kFiscalVerificationTag'
                                      : 'Tramos vigentes (${activeSet.vigenciaDesdeKey}): 0 / 31 / 52,5 / 70 / 80%. $kFiscalVerificationTag',
                                  helperMaxLines: 2,
                                  helperStyle: TextStyle(
                                    color: effectiveSelectedId == null ? Colors.amber : context.palette.textMuted,
                                    fontSize: 11,
                                  ),
                                  filled: true,
                                  fillColor: context.palette.bgSurface,
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                                ),
                                items: [
                                  const DropdownMenuItem<String?>(
                                    value: null,
                                    child: Text('Sin configurar (0% conservador — seleccionar tramo)'),
                                  ),
                                  ...brackets.map(
                                    (b) => DropdownMenuItem<String?>(
                                      value: b.id,
                                      child: Text(b.etiqueta, overflow: TextOverflow.ellipsis),
                                    ),
                                  ),
                                ],
                                onChanged: (val) {
                                  setState(() {
                                    _selectedLey19764TramoId = val;
                                    _ley19764TramoConfigurado = val != null;
                                    final matched = val == null
                                        ? null
                                        : brackets.where((b) => b.id == val).firstOrNull;
                                    _recuperacionIepdCtrl.text = matched != null
                                        ? matched.porcentajeRecuperacion.toString()
                                        : '';
                                  });
                                },
                              );
                            }),
                            const SizedBox(height: 6),
                            const Text(
                              'El Remanente Acumulado se convierte a UTM y se reajusta mes a mes (Art. 27 D.L. 825). Deja vacío el Mes-Ancla para limpiarlo.',
                              style: TextStyle(color: Colors.grey, fontSize: 11),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              SizedBox(height: 24),
              // --- SECCIÓN PARÁMETROS TRIBUTARIOS / LABORALES POR VIGENCIA (CNT-037) ---
              _buildSectionCard(
                title: 'Parámetros Tributarios y Laborales por Vigencia',
                icon: Icons.calendar_month_outlined,
                children: [
                  _buildFiscalVerificationBanner(),
                  const SizedBox(height: 16),
                  Text(
                    'El motor tributario selecciona automáticamente la vigencia más reciente anterior o igual a la fecha del período consultado.',
                    style: TextStyle(color: context.palette.textSecondary, fontSize: 12.5),
                  ),
                  const SizedBox(height: 14),
                  ..._fiscalCatalog.vigencias.asMap().entries.map((entry) {
                    final idx = entry.key;
                    final v = entry.value;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.black26,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: context.palette.borderSubtle),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Vigencia desde ${v.vigenciaDesdeKey}',
                                  style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'IVA ${(v.ivaRate * 100).toStringAsFixed(1)}% · PPM ${v.ppmDefaultRate.toStringAsFixed(1)}% · IEPD ${v.iepdBaseUtmPorM3} UTM/m³ · IMM \$${NumberUtils.formatCurrency(v.immClp)} · SIS ${v.sisRate}% · Mutual ${v.mutualBaseRate}%',
                                  style: TextStyle(color: context.palette.textPrimary, fontSize: 12),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  v.notaVerificacion,
                                  style: TextStyle(color: context.palette.textMuted, fontSize: 11),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            tooltip: 'Editar parámetros de esta vigencia',
                            icon: const Icon(Icons.edit_outlined, color: Colors.orangeAccent, size: 19),
                            onPressed: () => _editFiscalParameterSet(idx),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
              SizedBox(height: 24),
              // --- SECCIÓN CARGA INICIAL DE EMPRESA (EXCEL .XLSX POR TENANT — B09B) ---
              _buildSectionCard(
                title: 'Carga Inicial de Empresa (Excel .xlsx)',
                icon: Icons.table_view_rounded,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Importa en un solo paso los datos de Empresa, Flota, Conductores, Clientes/Tarifario y Gastos Fijos.',
                                  style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: _onboardingCompletado
                                        ? context.palette.successSoft
                                        : context.palette.accentSoft,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    _onboardingCompletado
                                        ? 'Onboarding completado'
                                        : 'Pendiente de carga inicial',
                                    style: TextStyle(
                                      color: _onboardingCompletado
                                          ? context.palette.successText
                                          : context.palette.accentText,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Compatible con HEIRLOG_TMS_Plantilla_Carga_Inicial_v1.xlsx (máx. 2 MB y 500 filas; re-subir actualiza sin duplicar).',
                              style: TextStyle(color: context.palette.textMuted, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      ElevatedButton.icon(
                        onPressed: () {
                          showDialog(
                            context: context,
                            barrierDismissible: false,
                            builder: (ctx) => const TenantExcelImporterDialog(),
                          );
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: context.palette.accent,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        icon: const Icon(Icons.upload_file_rounded, size: 18),
                        label: const Text(
                          'Importar Carga Inicial (Excel .xlsx)',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              SizedBox(height: 24),
              // --- SECCIÓN MÓDULOS E INTEGRACIONES DEL TENANT (ARQ-017 / B09B) ---
              _buildSectionCard(
                title: 'Módulos e Integraciones del Tenant',
                icon: Icons.tune_outlined,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Telemetría GPS Satelital activa (ModoGPS / Wialon)',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    subtitle: Text(
                      'Desactívalo mientras operas sin GPS satelital para usar la traza empaquetada de cabina.',
                      style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                    ),
                    value: _usaGpsSatelital,
                    activeThumbColor: context.palette.accent,
                    onChanged: (val) => setState(() {
                      _usaGpsSatelital = val;
                      _modogpsHabilitado = val;
                    }),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Integración de Conciliación Ziyu / Proformas',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    subtitle: Text(
                      'Habilita el cruce automático con archivos de liquidación de mandantes compatibles con Ziyu.',
                      style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                    ),
                    value: _integracionZiyuHabilitada,
                    activeThumbColor: context.palette.accent,
                    onChanged: (val) => setState(() => _integracionZiyuHabilitada = val),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Asistente Analítico IA Operativo',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    subtitle: Text(
                      'Activa resúmenes operativos asistidos cuando exista credencial configurada.',
                      style: TextStyle(color: context.palette.textSecondary, fontSize: 12),
                    ),
                    value: _iaHabilitada,
                    activeThumbColor: context.palette.accent,
                    onChanged: (val) => setState(() => _iaHabilitada = val),
                  ),
                ],
              ),
              SizedBox(height: 24),
              // --- SECCIÓN PARÁMETROS DE MANTENIMIENTO DE FLOTA ---
              _buildSectionCard(
                title: 'Parámetros de Mantenimiento de Flota',
                icon: Icons.build_circle_outlined,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Define reglas dinámicas para el cálculo del costo de desgaste por kilómetro.',
                          style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton.icon(
                        onPressed: _addMaintenanceRule,
                        icon: Icon(Icons.add, size: 16),
                        label: Text('Agregar Regla'),
                        style: ElevatedButton.styleFrom(backgroundColor: context.palette.borderSubtle, foregroundColor: Colors.white),
                      )
                    ],
                  ),
                  SizedBox(height: 20),
                  if (_maintenanceRules.isEmpty)
                    Container(
                      padding: EdgeInsets.all(16),
                      decoration: BoxDecoration(color: context.palette.borderSubtle.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(8)),
                      child: Center(child: Text('No hay reglas definidas. Agrega Neumáticos, Aceites, etc.', style: TextStyle(color: context.palette.textMuted, fontSize: 13))),
                    )
                  else
                    Column(
                      children: _maintenanceRules.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final rule = entry.value;
                        final costPerKm = (rule['cost'] as double) / (rule['km'] as double);
                        return Container(
                          margin: EdgeInsets.only(bottom: 8),
                          padding: EdgeInsets.all(16),
                          decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(8), border: Border.all(color: context.palette.borderSubtle)),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(rule['name'], style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
                                  const SizedBox(height: 4),
                                  Text('Costo Total: \$${(rule['cost'] as double).toStringAsFixed(0)} | Duración: ${(rule['km'] as double).toStringAsFixed(0)} km', style: TextStyle(color: context.palette.textSecondary, fontSize: 12)),
                                ],
                              ),
                              Row(
                                children: [
                                  Text('\$${costPerKm.toStringAsFixed(2)} / km', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 16)),
                                  const SizedBox(width: 16),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                                    onPressed: () => setState(() => _maintenanceRules.removeAt(idx)),
                                  )
                                ],
                              )
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.orange.withValues(alpha: 0.3))),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Costo Total Estimado de Mantenimiento', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
                        Text('\$${_maintenanceRules.fold(0.0, (total, rule) => total + ((rule['cost'] as double) / (rule['km'] as double))).toStringAsFixed(2)} / km', style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 18)),
                      ],
                    ),
                  )
                ],
              ),
              
              SizedBox(height: 24),
              // ─── SECCIÓN REGULACIÓN DE DESPACHO (ART. 25 BIS) ──────
              _buildSectionCard(
                title: 'Regulación de Despacho (Art. 25 bis)',
                icon: Icons.gavel_outlined,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Exigir cumplimiento estricto Art. 25 bis',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      'Bloquear asignación en Despacho Central si el conductor supera límites de descanso o jornada Art. 25 bis (por defecto solo muestra alerta informativa).',
                      style: TextStyle(color: context.palette.textSecondary, fontSize: 12.5),
                    ),
                    value: _exigirArt25BisEstricto,
                    activeThumbColor: context.palette.accent,
                    onChanged: (val) => setState(() => _exigirArt25BisEstricto = val),
                  ),
                  Divider(height: 20, color: context.palette.borderSubtle),
                  SwitchListTile(
                    key: const Key('switch_bloquear_despacho_taller'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Bloquear despacho de unidades EN TALLER',
                      style: TextStyle(
                        color: context.palette.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      'Impide asignar tractocamiones o ramplas en estado EN TALLER desde Despacho Central Web y Cabina Rápida. Si se desactiva, se muestra solo una advertencia visible.',
                      style: TextStyle(color: context.palette.textSecondary, fontSize: 12.5),
                    ),
                    value: _bloquearDespachoEnTaller,
                    activeThumbColor: context.palette.accent,
                    onChanged: (val) => setState(() => _bloquearDespachoEnTaller = val),
                  ),
                ],
              ),

              SizedBox(height: 24),
              // ─── SECCIÓN GASTOS FIJOS MENSUALES ────────────────────
              _buildSectionCard(
                title: 'Gastos Fijos Mensuales',
                icon: Icons.repeat_outlined,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text('Define gastos recurrentes que se aplican cada mes (GPS, Seguros, Arriendos, etc.). Estos se pueden aplicar al mes con un solo click desde el Dashboard.', style: TextStyle(color: context.palette.textSecondary, fontSize: 13)),
                      ),
                      SizedBox(width: 16),
                      ElevatedButton.icon(
                        onPressed: () => _addRecurringExpense(vehicles),
                        icon: Icon(Icons.add, size: 16),
                        label: Text('Agregar Gasto Fijo'),
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, foregroundColor: Colors.black),
                      )
                    ],
                  ),
                  SizedBox(height: 20),
                  if (_recurringExpenses.isEmpty)
                    Container(
                      padding: EdgeInsets.all(20),
                      decoration: BoxDecoration(color: context.palette.borderSubtle.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(8)),
                      child: Center(child: Text('No hay gastos fijos definidos. Agrega GPS, Seguros, Arriendos, etc.', style: TextStyle(color: context.palette.textMuted, fontSize: 13))),
                    )
                  else
                    Column(
                      children: _recurringExpenses.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final gasto = entry.value;
                        final vehicleName = gasto.vehicleId != null
                            ? vehicles.where((v) => v.id == gasto.vehicleId).firstOrNull?.patente ?? 'Vehículo'
                            : 'General';
                        return Container(
                          margin: EdgeInsets.only(bottom: 8),
                          padding: EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: gasto.activo ? Colors.black26 : Colors.black12,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: gasto.activo ? Colors.orange.withValues(alpha: 0.3) : context.palette.borderSubtle),
                          ),
                          child: Row(
                            children: [
                              // Toggle activo/inactivo
                              GestureDetector(
                                onTap: () => setState(() {
                                  _recurringExpenses[idx] = gasto.copyWith(activo: !gasto.activo);
                                }),
                                child: Container(
                                  width: 36, height: 36,
                                  decoration: BoxDecoration(
                                    color: gasto.activo ? Colors.orange.withValues(alpha: 0.2) : context.palette.borderSubtle.withValues(alpha: 0.45),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Icon(
                                    gasto.activo ? Icons.check_circle : Icons.pause_circle_outline,
                                    color: gasto.activo ? Colors.orange : context.palette.textMuted,
                                    size: 20,
                                  ),
                                ),
                              ),
                              SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      gasto.nombre,
                                      style: TextStyle(
                                        color: gasto.activo ? context.palette.textPrimary : context.palette.textMuted,
                                        fontWeight: FontWeight.bold,
                                        decoration: gasto.activo ? null : TextDecoration.lineThrough,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Row(
                                      children: [
                                        Container(
                                          padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(4)),
                                          child: Text(gasto.tipo, style: TextStyle(color: Colors.orange, fontSize: 10, fontWeight: FontWeight.bold)),
                                        ),
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: gasto.isExento
                                                ? Colors.amber.withValues(alpha: 0.15)
                                                : Colors.green.withValues(alpha: 0.15),
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            gasto.isExento ? 'Exento IVA' : 'Afecto IVA',
                                            style: TextStyle(
                                              color: gasto.isExento ? Colors.amber : Colors.greenAccent,
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                        SizedBox(width: 8),
                                        Icon(gasto.vehicleId != null ? Icons.local_shipping : Icons.business, size: 12, color: context.palette.textMuted),
                                        SizedBox(width: 4),
                                        Text(vehicleName, style: TextStyle(color: context.palette.textMuted, fontSize: 11)),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                '\$${gasto.monto.toStringAsFixed(0)}',
                                style: TextStyle(
                                  color: gasto.activo ? context.palette.textPrimary : context.palette.textMuted,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(width: 12),
                              IconButton(
                                icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 20),
                                onPressed: () => setState(() => _recurringExpenses.removeAt(idx)),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  if (_recurringExpenses.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.orange.withValues(alpha: 0.3))),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Total Gastos Fijos Mensuales', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
                              Text('${_recurringExpenses.where((g) => g.activo).length} gastos activos de ${_recurringExpenses.length} definidos', style: TextStyle(color: context.palette.textMuted, fontSize: 11)),
                            ],
                          ),
                          Text(
                            '\$${_recurringExpenses.where((g) => g.activo).fold<double>(0, (total, g) => total + g.monto).toStringAsFixed(0)} / mes',
                            style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 18),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              
              if (isSuperAdmin) ...[
                SizedBox(height: 24),
                // ─── SECCIÓN CENTRO DE IMPORTACIÓN MASIVA (CSV) (Solo SuperAdmin — SEC-028) ─────────
                _buildSectionCard(
                  title: 'Centro de Importación Masiva (CSV)',
                  icon: Icons.upload_file_outlined,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Importa catálogos completos de Peajes (con tarifas por ejes) y Clientes con sus geocercas.',
                                style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
                              ),
                              SizedBox(height: 4),
                              Text(
                                'El sistema valida duplicados automáticamente (máx. 500 filas y 2 MB por archivo).',
                                style: TextStyle(color: context.palette.textMuted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        ElevatedButton.icon(
                          onPressed: () {
                            showDialog(
                              context: context,
                              builder: (ctx) => const CsvImporterDialog(),
                            );
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blueAccent,
                            foregroundColor: Colors.white,
                            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          icon: Icon(Icons.file_upload, size: 18),
                          label: Text('Abrir Importador CSV', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ],
                ),
              ],

              SizedBox(height: 24),
              // ─── SECCIÓN DATOS DEL EMISOR (para cotizaciones PDF) ───
              _buildSectionCard(
                title: 'Datos del Emisor (Proformas / Cotizaciones)',
                icon: Icons.business_outlined,
                children: [
                  Text(
                    'Esta información aparece en el encabezado del PDF de cotizaciones.',
                    style: TextStyle(color: context.palette.textSecondary, fontSize: 13),
                  ),
                  SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(child: _buildTextField(_razonSocialCtrl, 'Razón Social', 'Ej: Transportes Inostroza SpA')),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('RUT Empresa', style: TextStyle(color: Colors.grey, fontSize: 12)),
                            const SizedBox(height: 8),
                            Focus(
                              onFocusChange: (hasFocus) {
                                if (!hasFocus &&
                                    _rutCtrl.text.trim().isNotEmpty &&
                                    RutValidator.isValid(_rutCtrl.text)) {
                                  _rutCtrl.text = RutValidator.format(_rutCtrl.text);
                                }
                              },
                              child: TextFormField(
                                controller: _rutCtrl,
                                autovalidateMode: AutovalidateMode.onUserInteraction,
                                validator: (v) => RutValidator.validateField(v, required: false),
                                style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
                                decoration: InputDecoration(
                                  hintText: 'Ej: 76.543.210-3',
                                  hintStyle: TextStyle(color: context.palette.textMuted),
                                  filled: true,
                                  fillColor: Colors.black26,
                                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 16),
                  _buildTextField(_giroCtrl, 'Giro Comercial', 'Ej: Transporte de Carga por Carretera'),
                  SizedBox(height: 16),
                  _buildTextField(_direccionCtrl, 'Dirección', 'Ej: Av. Principal 1234, Santiago'),
                  SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: _buildTextField(_telefonoCtrl, 'Teléfono', 'Ej: +56 9 1234 5678')),
                      SizedBox(width: 16),
                      Expanded(child: _buildTextField(_emailCtrl, 'Email de Contacto', 'Ej: contacto@empresa.cl')),
                    ],
                  ),
                  SizedBox(height: 24),
                  // Logo
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Preview
                      Container(
                        width: 120,
                        height: 80,
                        decoration: BoxDecoration(
                          color: context.palette.borderSubtle.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: context.palette.borderSubtle),
                        ),
                        child: _logoPreviewBytes != null
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: Image.memory(_logoPreviewBytes!, fit: BoxFit.contain),
                              )
                            : Center(
                                child: Icon(Icons.image_outlined, color: context.palette.textMuted, size: 32),
                              ),
                      ),
                      SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Logo de Empresa', style: TextStyle(color: Colors.grey, fontSize: 12)),
                            SizedBox(height: 8),
                            Text(
                              'Máx. 200 KB · PNG o JPEG · Recomendado: 300px de ancho',
                              style: TextStyle(color: context.palette.textMuted, fontSize: 11),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                ElevatedButton.icon(
                                  onPressed: _isUploadingLogo ? null : _pickLogo,
                                  icon: _isUploadingLogo
                                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                                      : const Icon(Icons.upload_outlined, size: 16),
                                  label: const Text('Subir Logo'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.orange,
                                    foregroundColor: Colors.black,
                                  ),
                                ),
                                if (_logoPreviewBytes != null) ...
                                  [
                                    const SizedBox(width: 12),
                                    TextButton.icon(
                                      onPressed: () => setState(() {
                                        _logoBase64 = '';
                                        _logoPreviewBytes = null;
                                      }),
                                      icon: Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                                      label: Text('Eliminar', style: TextStyle(color: Colors.redAccent)),
                                    ),
                                  ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),

              SizedBox(height: 40),
              Divider(color: context.palette.borderSubtle),
              const SizedBox(height: 20),
              
              SizedBox(
                width: 200,
                height: 50,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _isSaving ? null : _saveConfig,
                  icon: _isSaving 
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                    : const Icon(Icons.save_outlined),
                  label: const Text('GUARDAR CAMBIOS', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSectionCard({required String title, required IconData icon, required List<Widget> children}) {
    return Container(
      padding: EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: context.palette.bgSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.palette.borderSubtle.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.orange, size: 20),
              SizedBox(width: 12),
              Text(title, style: TextStyle(color: context.palette.textPrimary, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          const SizedBox(height: 24),
          ...children,
        ],
      ),
    );
  }

  Widget _buildRadioOption({required String title, required String subtitle, required String value}) {
    final isSelected = _tipoViatico == value;
    return InkWell(
      onTap: () => setState(() => _tipoViatico = value),
      child: Container(
        padding: EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isSelected ? Colors.orange.withValues(alpha: 0.05) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: isSelected ? Colors.orange : context.palette.borderSubtle),
        ),
        child: Row(
          children: [
            Radio<String>(
              value: value,
              activeColor: Colors.orange,
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: isSelected ? context.palette.accentText : context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 14)),
                  Text(subtitle, style: const TextStyle(color: Colors.grey, fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextField(TextEditingController ctrl, String label, String hint) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(color: Colors.grey, fontSize: 12)),
        SizedBox(height: 8),
        TextField(
          controller: ctrl,
          style: TextStyle(color: context.palette.textPrimary, fontSize: 14),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: context.palette.textMuted),
            filled: true,
            fillColor: Colors.black26,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          ),
        ),
      ],
    );
  }
}
