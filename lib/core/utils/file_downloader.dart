import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:printing/printing.dart';

/// Garantiza que todo contenido CSV exportado comience con BOM UTF-8 (`\uFEFF`)
/// para abrir sin caracteres corruptos en Microsoft Excel `es_CL` (`CNT-011`).
String ensureCsvUtf8Bom(String content) {
  return content.startsWith('\uFEFF') ? content : '\uFEFF$content';
}

/// Codifica un CSV en bytes UTF-8 garantizando el prefijo BOM (`EF BB BF`).
Uint8List encodeCsvWithBom(String content) {
  return Uint8List.fromList(utf8.encode(ensureCsvUtf8Bom(content)));
}

void downloadCsvFile(String filename, String content) {
  final bytes = encodeCsvWithBom(content);
  if (kIsWeb) {
    // En Web, Printing.sharePdf comparte los bytes y activa la descarga del navegador nativamente
    Printing.sharePdf(
      bytes: bytes,
      filename: filename,
    );
  } else {
    Printing.sharePdf(
      bytes: bytes,
      filename: filename,
    );
  }
}

