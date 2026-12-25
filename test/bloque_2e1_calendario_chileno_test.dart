import 'dart:convert';
import 'dart:io';

import 'package:bitacora/core/theme/app_theme.dart';
import 'package:bitacora/core/utils/chilean_holidays.dart';
import 'package:bitacora/core/widgets/heirlog_date_picker.dart';
import 'package:bitacora/features/driver/presentation/widgets/viaticos_calendar_picker_modal.dart';
import 'package:bitacora/features/trips/domain/models/viatico_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

Widget _wrapApp({
  required Widget home,
  ThemeData? theme,
  double textScale = 1.0,
}) {
  return MaterialApp(
    locale: const Locale('es', 'CL'),
    supportedLocales: const [Locale('es', 'CL'), Locale('es')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: theme ?? AppTheme.darkTheme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        alwaysUse24HourFormat: true,
        textScaler: TextScaler.linear(textScale),
      ),
      child: child ?? const SizedBox.shrink(),
    ),
    home: home,
  );
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('es_CL', null);
  });

  group('Bloque 2E-1 — ChileanHolidays nombres oficiales y calendario mensual', () {
    test('Resuelve nombres legales e irrenunciabilidad para feriados clave de Chile', () {
      final sep18 = ChileanHolidays.getFeriadoInfo(DateTime(2026, 9, 18));
      final sep19 = ChileanHolidays.getFeriadoInfo(DateTime(2026, 9, 19));
      final dic25 = ChileanHolidays.getFeriadoInfo(DateTime(2026, 12, 25));
      final ene01 = ChileanHolidays.getFeriadoInfo(DateTime(2026, 1, 1));
      final normal = ChileanHolidays.getFeriadoInfo(DateTime(2026, 9, 15));

      expect(sep18, isNotNull);
      expect(sep18!.name, 'Independencia Nacional');
      expect(sep18.irrenunciable, isTrue);

      expect(sep19, isNotNull);
      expect(sep19!.name, 'Día de las Glorias del Ejército');
      expect(sep19.irrenunciable, isTrue);

      expect(dic25, isNotNull);
      expect(dic25!.name, 'Navidad');
      expect(dic25.irrenunciable, isTrue);

      expect(ene01, isNotNull);
      expect(ene01!.name, 'Año Nuevo');
      expect(ene01.irrenunciable, isTrue);

      expect(normal, isNull);

      final sepList = ChileanHolidays.getFeriadosInMonth(2026, 9);
      expect(sepList.map((h) => h.date.day).toList(), [18, 19]);

      // Paridad 100% entre getFeriadosForYear y getFeriadosMapForYear
      expect(
        ChileanHolidays.getFeriadosForYear(2026).length,
        ChileanHolidays.getFeriadosMapForYear(2026).length,
      );
    });
  });

  group('Bloque 2E-1 — showHeirlogDatePicker (Lunes→Domingo, es_CL y Feriados seleccionables)', () {
    testWidgets('Orden semanal estricto Lunes→Domingo en español (0 textos en inglés) y alineación geométrica', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _wrapApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    showHeirlogDatePicker(
                      context: context,
                      initialDate: DateTime(2026, 9, 10),
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2035),
                      currentDate: DateTime(2026, 9, 10),
                    );
                  },
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      // Cabeceras L M M J V S D en orden estricto de izquierda a derecha
      final headers = <String>[];
      final headerXs = <double>[];
      for (int i = 0; i < 7; i++) {
        final finder = find.byKey(Key('heirlog_weekday_$i'));
        expect(finder, findsOneWidget);
        headers.add(tester.widget<Text>(finder).data!);
        headerXs.add(tester.getCenter(finder).dx);
      }
      expect(headers, const ['L', 'M', 'M', 'J', 'V', 'S', 'D']);
      for (int i = 0; i < 6; i++) {
        expect(headerXs[i], lessThan(headerXs[i + 1]));
      }

      // En Septiembre 2026: Lunes 7 está en columna 0 (L), Martes 1 en col 1 (M), Domingo 6 en col 6 (D)
      final monX = tester.getCenter(find.byKey(const Key('heirlog_day_2026-09-07'))).dx;
      final tueX = tester.getCenter(find.byKey(const Key('heirlog_day_2026-09-01'))).dx;
      final sunX = tester.getCenter(find.byKey(const Key('heirlog_day_2026-09-06'))).dx;
      expect((monX - headerXs[0]).abs(), lessThan(2.0));
      expect((tueX - headerXs[1]).abs(), lessThan(2.0));
      expect((sunX - headerXs[6]).abs(), lessThan(2.0));

      // Textos 100% en español chileno (DD/MM/YYYY), sin textos en inglés
      expect(find.text('Septiembre 2026'), findsOneWidget);
      expect(find.text('Jue 10/09/2026'), findsOneWidget);
      expect(find.text('Cancelar'), findsOneWidget);
      expect(find.text('Aceptar'), findsOneWidget);
      expect(find.textContaining('Select date'), findsNothing);
      expect(find.text('Cancel'), findsNothing);
      expect(find.text('OK'), findsNothing);
    });

    testWidgets('Destaca 18 de septiembre y 25 de diciembre con nombre legal y permite seleccionarlos para ruta', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      DateTime? pickedSep;
      DateTime? pickedDec;

      await tester.pumpWidget(
        _wrapApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  ElevatedButton(
                    key: const Key('open_sep'),
                    onPressed: () async {
                      pickedSep = await showHeirlogDatePicker(
                        context: context,
                        initialDate: DateTime(2026, 9, 10),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2035),
                        currentDate: DateTime(2026, 9, 10),
                      );
                    },
                    child: const Text('Abrir Septiembre'),
                  ),
                  ElevatedButton(
                    key: const Key('open_dec'),
                    onPressed: () async {
                      pickedDec = await showHeirlogDatePicker(
                        context: context,
                        initialDate: DateTime(2026, 12, 10),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2035),
                        currentDate: DateTime(2026, 12, 10),
                      );
                    },
                    child: const Text('Abrir Diciembre'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1) 18 de septiembre (Fiestas Patrias)
      await tester.tap(find.byKey(const Key('open_sep')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('heirlog_holiday_dot_2026-09-18')), findsOneWidget);
      expect(find.byKey(const Key('heirlog_holiday_dot_2026-09-19')), findsOneWidget);

      await tester.tap(find.byKey(const Key('heirlog_day_2026-09-18')));
      await tester.pumpAndSettle();

      final bannerSep = find.byKey(const Key('heirlog_holiday_banner'));
      expect(bannerSep, findsOneWidget);
      expect(
        find.descendant(of: bannerSep, matching: find.textContaining('Independencia Nacional')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bannerSep, matching: find.text('IRRENUNCIABLE')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('heirlog_picker_confirm')));
      await tester.pumpAndSettle();
      expect(pickedSep, DateTime(2026, 9, 18));

      // 2) 25 de diciembre (Navidad)
      await tester.tap(find.byKey(const Key('open_dec')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('heirlog_holiday_dot_2026-12-25')), findsOneWidget);
      await tester.tap(find.byKey(const Key('heirlog_day_2026-12-25')));
      await tester.pumpAndSettle();

      final bannerDec = find.byKey(const Key('heirlog_holiday_banner'));
      expect(bannerDec, findsOneWidget);
      expect(
        find.descendant(of: bannerDec, matching: find.textContaining('Navidad')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('heirlog_picker_confirm')));
      await tester.pumpAndSettle();
      expect(pickedDec, DateTime(2026, 12, 25));
    });

    testWidgets('showHeirlogDateRangePicker permite seleccionar rango con feriados chilenos y los informa en banner', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      DateTimeRange? pickedRange;

      await tester.pumpWidget(
        _wrapApp(
          theme: AppTheme.lightTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  pickedRange = await showHeirlogDateRangePicker(
                    context: context,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2035),
                    initialDateRange: DateTimeRange(
                      start: DateTime(2026, 9, 10),
                      end: DateTime(2026, 9, 12),
                    ),
                    currentDate: DateTime(2026, 9, 10),
                  );
                },
                child: const Text('Rango'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Rango'));
      await tester.pumpAndSettle();

      // Seleccionar rango nuevo del 17/09 al 20/09 (atraviesa 18 y 19 de septiembre)
      await tester.tap(find.byKey(const Key('heirlog_day_2026-09-17')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('heirlog_day_2026-09-20')));
      await tester.pumpAndSettle();

      final banner = find.byKey(const Key('heirlog_holiday_banner'));
      expect(banner, findsOneWidget);
      expect(
        find.descendant(of: banner, matching: find.textContaining('Feriado(s) en rango (2)')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('heirlog_picker_confirm')));
      await tester.pumpAndSettle();

      expect(pickedRange, isNotNull);
      expect(pickedRange!.start, DateTime(2026, 9, 17));
      expect(pickedRange!.end, DateTime(2026, 9, 20));
    });

    testWidgets('Renderizado limpio en móvil 390×844 (Modo Oscuro y Claro, textScaler 1.25) sin RenderFlex overflow', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final theme in [AppTheme.darkTheme, AppTheme.lightTheme]) {
        await tester.pumpWidget(
          _wrapApp(
            theme: theme,
            textScale: 1.25,
            home: Scaffold(
              body: Center(
                child: HeirlogDatePickerDialog(
                  initialDate: DateTime(2026, 9, 18),
                  firstDate: DateTime(2020),
                  lastDate: DateTime(2035),
                  currentDate: DateTime(2026, 9, 10),
                  helpText: 'Fecha programada de despacho en ruta',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('heirlog_holiday_banner')), findsOneWidget);

        // Abrir selector de año y volver a cerrar sin overflow
        await tester.tap(find.byKey(const Key('heirlog_picker_month_year')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('heirlog_picker_year_grid')), findsOneWidget);

        await tester.tap(find.byKey(const Key('heirlog_picker_month_year')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('ViaticosCalendarPickerModal muestra punto sutil en feriados sin alterar colores Pagado/Pendiente/Disponible ni generar overflow', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final existing = <ViaticoModel>[
        ViaticoModel(
          id: 'v_pag',
          idChofer: 'drv_1',
          idEmpresa: 'emp_1',
          fechaInicio: DateTime(2026, 9, 1),
          fechaFin: DateTime(2026, 9, 3),
          estado: 'pagado',
          creadoEn: DateTime(2026, 9, 4),
        ),
        ViaticoModel(
          id: 'v_pen',
          idChofer: 'drv_1',
          idEmpresa: 'emp_1',
          fechaInicio: DateTime(2026, 9, 7),
          fechaFin: DateTime(2026, 9, 8),
          estado: 'pendiente',
          creadoEn: DateTime(2026, 9, 9),
        ),
      ];

      await tester.pumpWidget(
        _wrapApp(
          home: Scaffold(
            body: ViaticosCalendarPickerModal(
              existingViaticos: existing,
              initialMonth: DateTime(2026, 9, 1),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Feriado'), findsOneWidget);
      expect(find.byKey(const Key('viaticos_holiday_dot_2026-09-18')), findsOneWidget);
      expect(find.byKey(const Key('viaticos_holiday_dot_2026-09-19')), findsOneWidget);
      expect(find.byKey(const Key('viaticos_holiday_dot_2026-09-15')), findsNothing);
    });
  });

  group('Bloque 2E-1 — Guardas estáticas (0 pickers nativos sueltos, es_CL y 24 índices)', () {
    test('No quedan llamadas sueltas a showDatePicker ni showDateRangePicker en lib/', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final nativePickerRegex = RegExp(
        r'\b(showDatePicker|showDateRangePicker|CalendarDatePicker|DatePickerDialog)\s*\(',
      );
      final offenders = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final normalized = entity.path.replaceAll('\\', '/');
        if (normalized.endsWith('lib/core/widgets/heirlog_date_picker.dart')) {
          continue;
        }
        final content = entity.readAsStringSync();
        if (nativePickerRegex.hasMatch(content)) {
          offenders.add(normalized);
        }
      }

      expect(
        offenders,
        isEmpty,
        reason: 'Todos los selectores de fecha deben usar showHeirlogDatePicker / showHeirlogDateRangePicker',
      );
    });

    test('main.dart activa Locale(es, CL) + delegates, pubspec incluye flutter_localizations y 24 índices intactos', () {
      final mainSrc = File('lib/main.dart').readAsStringSync();
      expect(mainSrc, contains("const Locale('es', 'CL')"));
      expect(mainSrc, contains('GlobalMaterialLocalizations.delegate'));
      expect(mainSrc, contains('GlobalWidgetsLocalizations.delegate'));
      expect(mainSrc, contains('GlobalCupertinoLocalizations.delegate'));
      expect(mainSrc, contains('alwaysUse24HourFormat: true'));

      final pubspecSrc = File('pubspec.yaml').readAsStringSync();
      expect(pubspecSrc, contains('flutter_localizations:'));

      final pickerSrc = File('lib/core/widgets/heirlog_date_picker.dart').readAsStringSync();
      expect(pickerSrc, isNot(contains('cloud_firestore')));
      expect(pickerSrc, isNot(contains('firebase_storage')));
      expect(pickerSrc, isNot(contains('.snapshots(')));

      final indexesJson =
          jsonDecode(File('firestore.indexes.json').readAsStringSync()) as Map<String, dynamic>;
      final indexes = indexesJson['indexes'] as List<dynamic>;
      expect(indexes.length, 24);
    });
  });
}

