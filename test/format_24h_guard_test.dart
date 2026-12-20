import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Guardia de formato horario 24h obligatorio (cero AM/PM)', () {
    test('lib/main.dart fuerza alwaysUse24HourFormat: true en MediaQuery global', () {
      final mainFile = File('lib/main.dart');
      expect(mainFile.existsSync(), isTrue);
      final content = mainFile.readAsStringSync();
      expect(
        content.contains('alwaysUse24HourFormat: true'),
        isTrue,
        reason:
            'El MaterialApp global debe forzar alwaysUse24HourFormat: true para evitar AM/PM en pickers y relojes.',
      );
    });

    test('lib/ no contiene DateFormat con tokens de 12 horas (jm, hh:, h:, a)', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final dateFormat12hRegex = RegExp(
        r"""DateFormat\(\s*['"]([^'"]*(?:\bjm\b|hh:|h:|\sa\b|\ba\s)[^'"]*)['"]""",
      );
      final jmConstructorRegex = RegExp(r'DateFormat\.jm\s*\(');
      final false24hRegex = RegExp(r'alwaysUse24HourFormat\s*:\s*false');

      final violations = <String>[];
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final lines = entity.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (dateFormat12hRegex.hasMatch(line) ||
              jmConstructorRegex.hasMatch(line) ||
              false24hRegex.hasMatch(line)) {
            violations.add('${entity.path}:${i + 1}: ${line.trim()}');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Se encontraron formatos horarios de 12h o alwaysUse24HourFormat: false:\n${violations.join('\n')}',
      );
    });
  });
}

