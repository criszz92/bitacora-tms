import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:flutter/material.dart';
import 'admin_responsive_header.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:intl/intl.dart';

import '../../domain/models/incidencia_model.dart';

import '../../../trips/domain/models/expense_model.dart';

import '../../../trips/domain/models/vehicle_model.dart';

import '../../../../core/utils/chilean_holidays.dart';

import '../../../auth/presentation/providers/auth_provider.dart';

import 'package:bitacora/core/theme/app_theme.dart';



/// Diálogo para registrar una nueva incidencia / ingreso a taller por parte del Administrador o Encargado.

void showCreateIncidenciaDialog(BuildContext context, WidgetRef ref, List<VehicleModel> vehicles) {
  if (vehicles.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('No hay vehículos registrados para reportar incidencia.')),
    );
    return;
  }

  final descCtrl = TextEditingController();
  final tallerCtrl = TextEditingController();
  final facturaCtrl = TextEditingController();
  final costoCtrl = TextEditingController();

  String tipo = 'Mecánica';
  String estado = 'En Taller';
  String? selectedVehicleId = vehicles.first.id;
  DateTime fechaIngreso = DateTime.now();
  DateTime? fechaSalida;



  showDialog(

    context: context,

    builder: (ctx) => StatefulBuilder(

      builder: (context, setDialogState) {

        final veh = vehicles.firstWhere(

          (v) => v.id == selectedVehicleId,

          orElse: () => vehicles.first,

        );



        final diasCalculados = ChileanHolidays.getDiasDetenidosHabiles(fechaIngreso, fechaSalida);



        return Dialog(

          backgroundColor: context.palette.bgSurface,

          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),

          child: Container(

            width: adminResponsiveDialogWidth(context, 500),

            constraints: const BoxConstraints(maxHeight: 750),

            padding: EdgeInsets.all(24),

            child: SingleChildScrollView(

              child: Column(

                mainAxisSize: MainAxisSize.min,

                crossAxisAlignment: CrossAxisAlignment.start,

                children: [

                  Row(

                    mainAxisAlignment: MainAxisAlignment.spaceBetween,

                    children: [

                      Text('Ingresar Mantención / Taller',

                          style: TextStyle(color: context.palette.textPrimary, fontSize: 18, fontWeight: FontWeight.bold)),

                      IconButton(

                        icon: Icon(Icons.close, color: Colors.grey),

                        onPressed: () => Navigator.pop(ctx),

                      ),

                    ],

                  ),

                  SizedBox(height: 16),



                  // Selector de Vehículo

                  DropdownButtonFormField<String>(

                    initialValue: selectedVehicleId,

                    dropdownColor: context.palette.bgSurface,

                    style: TextStyle(color: context.palette.textPrimary),

                    decoration: InputDecoration(

                      labelText: 'Camión / Patente',

                      labelStyle: TextStyle(color: Colors.grey),

                      filled: true,

                      fillColor: context.palette.bgSurfaceElevated,

                    ),

                    items: vehicles

                        .map((v) => DropdownMenuItem(value: v.id, child: Text('${v.patente} (${v.marca ?? "Camión"})')))

                        .toList(),

                    onChanged: (val) => setDialogState(() => selectedVehicleId = val),

                  ),

                  SizedBox(height: 12),



                  // Tipo de Falla

                  DropdownButtonFormField<String>(

                    initialValue: tipo,

                    dropdownColor: context.palette.bgSurface,

                    style: TextStyle(color: context.palette.textPrimary),

                    decoration: InputDecoration(

                      labelText: 'Tipo de Mantención',

                      labelStyle: TextStyle(color: Colors.grey),

                      filled: true,

                      fillColor: context.palette.bgSurfaceElevated,

                    ),

                    items: ['Mecánica', 'Neumáticos', 'Preventivo', 'Eléctrica', 'Carrocería', 'Documentos', 'Otros']

                        .map((t) => DropdownMenuItem(value: t, child: Text(t)))

                        .toList(),

                    onChanged: (val) => setDialogState(() => tipo = val!),

                  ),

                  SizedBox(height: 12),



                  // Estado Inicial

                  DropdownButtonFormField<String>(

                    initialValue: estado,

                    dropdownColor: context.palette.bgSurface,

                    style: TextStyle(color: context.palette.textPrimary),

                    decoration: InputDecoration(

                      labelText: 'Estado Actual',

                      labelStyle: TextStyle(color: Colors.grey),

                      filled: true,

                      fillColor: context.palette.bgSurfaceElevated,

                    ),

                    items: const [

                      DropdownMenuItem(value: 'En Taller', child: Text('En Taller (Detenido)')),

                      DropdownMenuItem(value: 'Pendiente', child: Text('Pendiente de Ingreso')),

                      DropdownMenuItem(value: 'Solucionado', child: Text('Solucionado (Ya Entregado)')),

                    ],

                    onChanged: (val) => setDialogState(() {

                      estado = val!;

                      if (estado == 'Solucionado' && fechaSalida == null) {

                        fechaSalida = DateTime.now();

                      }

                    }),

                  ),

                  const SizedBox(height: 16),



                  // Fechas de Taller

                  Row(

                    children: [

                      Expanded(

                        child: InkWell(

                          onTap: () async {

                            final d = await showDatePicker(

                              context: context,

                              initialDate: fechaIngreso,

                              firstDate: DateTime(2023),

                              lastDate: DateTime(2030),

                            );

                            if (!ctx.mounted) return;
                            if (d != null) setDialogState(() => fechaIngreso = d);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: ctx.palette.bgSurface,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: ctx.palette.borderSubtle),
                            ),

                            child: Column(

                              crossAxisAlignment: CrossAxisAlignment.start,

                              children: [

                                Text('Ingreso a Taller', style: TextStyle(color: Colors.grey, fontSize: 10)),

                                SizedBox(height: 4),

                                Text(DateFormat('dd/MM/yyyy').format(fechaIngreso),

                                    style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),

                              ],

                            ),

                          ),

                        ),

                      ),

                      const SizedBox(width: 12),

                      Expanded(

                        child: InkWell(

                          onTap: () async {

                            final d = await showDatePicker(

                              context: context,

                              initialDate: fechaSalida ?? fechaIngreso,

                              firstDate: fechaIngreso,

                              lastDate: DateTime(2030),

                            );

                            if (!ctx.mounted) return;
                            if (d != null) {
                              setDialogState(() {
                                fechaSalida = d;
                                estado = 'Solucionado';
                              });
                            }

                          },

                          child: Container(

                            padding: EdgeInsets.all(12),

                            decoration: BoxDecoration(

                              color: Colors.black26,

                              borderRadius: BorderRadius.circular(8),

                              border: Border.all(color: context.palette.borderSubtle),

                            ),

                            child: Column(

                              crossAxisAlignment: CrossAxisAlignment.start,

                              children: [

                                Text('Salida de Taller (Opcional)', style: TextStyle(color: Colors.grey, fontSize: 10)),

                                SizedBox(height: 4),

                                Text(

                                  fechaSalida != null ? DateFormat('dd/MM/yyyy').format(fechaSalida!) : 'Aún en taller',

                                  style: TextStyle(

                                    color: fechaSalida != null ? context.palette.successText : Colors.orangeAccent,

                                    fontWeight: FontWeight.bold,

                                    fontSize: 13,

                                  ),

                                ),

                              ],

                            ),

                          ),

                        ),

                      ),

                    ],

                  ),

                  SizedBox(height: 8),



                  // Pill de Días Detenidos calculados con Lunes a Sábado sin feriados

                  Container(

                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),

                    decoration: BoxDecoration(

                      color: Colors.orangeAccent.withValues(alpha: 0.1),

                      borderRadius: BorderRadius.circular(8),

                    ),

                    child: Row(

                      children: [

                        Icon(Icons.timer_outlined, color: Colors.orangeAccent, size: 16),

                        SizedBox(width: 8),

                        Text(

                          'Días detenidos calculados: $diasCalculados hábiles (Lun-Sáb, sin feriados)',

                          style: TextStyle(color: Colors.orangeAccent, fontSize: 11, fontWeight: FontWeight.bold),

                        ),

                      ],

                    ),

                  ),

                  SizedBox(height: 16),



                  TextField(

                    controller: descCtrl,

                    maxLines: 2,

                    style: TextStyle(color: context.palette.textPrimary),

                    decoration: InputDecoration(

                      labelText: 'Descripción del trabajo o falla',

                      labelStyle: TextStyle(color: Colors.grey),

                      filled: true,

                      fillColor: context.palette.bgSurfaceElevated,

                    ),

                  ),

                  SizedBox(height: 12),



                  TextField(

                    controller: tallerCtrl,

                    style: TextStyle(color: context.palette.textPrimary),

                    decoration: InputDecoration(

                      labelText: 'Taller / Proveedor (Ej: Taller Central, Copec)',

                      labelStyle: TextStyle(color: Colors.grey),

                      filled: true,

                      fillColor: context.palette.bgSurfaceElevated,

                    ),

                  ),

                  SizedBox(height: 12),



                  Row(

                    children: [

                      Expanded(

                        child: TextField(

                          controller: costoCtrl,

                          keyboardType: TextInputType.number,

                          style: TextStyle(color: context.palette.textPrimary),

                          decoration: InputDecoration(

                            labelText: 'Costo (\$)',

                            labelStyle: TextStyle(color: Colors.grey),

                            filled: true,

                            fillColor: context.palette.bgSurfaceElevated,

                          ),

                        ),

                      ),

                      SizedBox(width: 12),

                      Expanded(

                        child: TextField(

                          controller: facturaCtrl,

                          style: TextStyle(color: context.palette.textPrimary),

                          decoration: InputDecoration(

                            labelText: 'Nº Factura',

                            labelStyle: TextStyle(color: Colors.grey),

                            filled: true,

                            fillColor: context.palette.bgSurfaceElevated,

                          ),

                        ),

                      ),

                    ],

                  ),

                  const SizedBox(height: 24),



                  Row(

                    mainAxisAlignment: MainAxisAlignment.end,

                    children: [

                      TextButton(

                        onPressed: () => Navigator.pop(ctx),

                        child: const Text('Cancelar', style: TextStyle(color: Colors.grey)),

                      ),

                      const SizedBox(width: 12),

                      ElevatedButton(

                        style: ElevatedButton.styleFrom(

                          backgroundColor: Colors.orange,

                          foregroundColor: Colors.black,

                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),

                        ),

                        onPressed: () async {

                          final user = ref.read(currentUserProfileProvider).value;
                          final idEmpresa = (user?.idEmpresa ?? '').trim();
                          if (idEmpresa.isEmpty) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('No se pudo identificar tu empresa. Recarga la sesión e intenta nuevamente.'),
                                  backgroundColor: Colors.redAccent,
                                ),
                              );
                            }
                            return;
                          }

                          final cleanCost = costoCtrl.text.replaceAll('.', '').replaceAll(',', '.').trim();

                          final costo = cleanCost.isNotEmpty ? double.tryParse(cleanCost) : null;



                          final docRef = FirebaseFirestore.instance.collection('incidencias').doc();

                          final incidencia = IncidenciaModel(

                            id: docRef.id,

                            idEmpresa: idEmpresa,

                            vehicleId: veh.id,

                            vehiclePatente: veh.patente,

                            idChofer: user?.uid ?? 'ADMIN',

                            choferNombre: user?.nombre ?? 'Administrador',

                            tipo: tipo,

                            descripcion: descCtrl.text.isEmpty ? 'Mantención en taller' : descCtrl.text,

                            fecha: fechaIngreso,

                            fechaIngresoTaller: fechaIngreso,

                            fechaResolucion: fechaSalida,

                            estado: estado,

                            costoReparacion: costo,

                            tallerProveedor: tallerCtrl.text.isNotEmpty ? tallerCtrl.text : null,

                            numeroFactura: facturaCtrl.text.isNotEmpty ? facturaCtrl.text : null,

                          );



                          // Si tiene costo y está solucionado, guardamos incidencia y gasto atómicamente en un WriteBatch

                          if (costo != null && costo > 0 && estado == 'Solucionado') {

                            final gastoRef = FirebaseFirestore.instance.collection('gastos').doc();

                            final expense = ExpenseModel(

                              id: gastoRef.id,

                              idEmpresa: incidencia.idEmpresa,

                              idChofer: incidencia.idChofer,

                              idJornada: 'ReporteAdmin',

                              amount: costo,

                              type: 'Mantención',

                              date: fechaSalida ?? DateTime.now(),

                              description: '[Taller: ${tallerCtrl.text.isNotEmpty ? tallerCtrl.text : "General"}] ${incidencia.descripcion}',

                              status: 'Pagado',

                              vehicleId: veh.id,

                              isExento: false,

                            );

                            final batch = FirebaseFirestore.instance.batch();

                            batch.set(docRef, incidencia.toMap());

                            batch.set(gastoRef, expense.toMap());

                            await batch.commit();

                          } else {

                            await docRef.set(incidencia.toMap());

                          }



                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Incidencia y mantención guardada exitosamente'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        },
                        child: const Text('Guardar Registro', style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  ).whenComplete(() {
    descCtrl.dispose();
    tallerCtrl.dispose();
    facturaCtrl.dispose();
    costoCtrl.dispose();
  });
}

