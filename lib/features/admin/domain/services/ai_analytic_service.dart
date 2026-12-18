import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/utils/app_logger.dart';
import '../models/analytics_models.dart';

class _AiConfig {
  final String apiKey;
  final String? model;

  const _AiConfig({required this.apiKey, this.model});
}

class _AiUserException implements Exception {
  final String userMessage;
  const _AiUserException(this.userMessage);
}

class AIAnalyticService {
  static const Duration requestTimeout = Duration(seconds: 12);
  static const int maxTokens = 800;
  static const int maxHistoryMessages = 16;

  final FirebaseFirestore? _firestoreOverride;
  final http.Client _client;
  final bool _ownsClient;
  bool _isDisposed = false;

  AIAnalyticService({
    FirebaseFirestore? firestore,
    http.Client? client,
  })  : _firestoreOverride = firestore,
        _client = client ?? http.Client(),
        _ownsClient = client == null;

  FirebaseFirestore get _firestore => _firestoreOverride ?? FirebaseFirestore.instance;

  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<_AiConfig> _getAiConfig() async {
    try {
      final doc = await _firestore.collection('secrets').doc('ai_config').get();
      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        final apiKey = (data['apiKey'] as String?)?.trim();
        if (apiKey != null && apiKey.isNotEmpty) {
          final model = (data['model'] as String?)?.trim();
          return _AiConfig(apiKey: apiKey, model: model);
        }
      }
      throw const _AiUserException(
        'El asistente de IA no está configurado para esta cuenta. Solicita al administrador habilitar la clave de IA.',
      );
    } on _AiUserException {
      rethrow;
    } catch (e) {
      AppLogger.e('[AI] Error leyendo configuración del asistente IA', e);
      throw const _AiUserException(
        'No fue posible verificar la configuración del asistente de IA en este momento. Intenta nuevamente más tarde.',
      );
    }
  }

  Future<String> _callGroqChat({
    required String apiKey,
    required List<Map<String, dynamic>> messages,
    required double temperature,
    String? preferredModel,
  }) async {
    const baseUrl = 'https://api.groq.com/openai/v1';

    // Modelos candidatos en orden de prioridad.
    // llama-3.1-8b-instant está disponible en todas las cuentas (incluyendo Free/Developer).
    final candidateModels = <String>{
      if (preferredModel != null && preferredModel.trim().isNotEmpty) preferredModel.trim(),
      'llama-3.1-8b-instant',
      'llama-3.3-70b-versatile',
      'openai/gpt-oss-120b',
    }.toList();

    String lastError = '';

    for (final model in candidateModels) {
      try {
        final response = await _client
            .post(
              Uri.parse('$baseUrl/chat/completions'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $apiKey',
              },
              body: jsonEncode({
                'model': model,
                'messages': messages,
                'temperature': temperature,
                'max_tokens': maxTokens,
              }),
            )
            .timeout(requestTimeout);

        if (response.statusCode == 200) {
          try {
            final jsonResponse = jsonDecode(utf8.decode(response.bodyBytes));
            Object? content;
            if (jsonResponse is Map) {
              final choices = jsonResponse['choices'];
              if (choices is List && choices.isNotEmpty) {
                final first = choices.first;
                if (first is Map) {
                  final message = first['message'];
                  if (message is Map) {
                    content = message['content'];
                  }
                }
              }
            }
            if (content is String && content.trim().isNotEmpty) {
              return content;
            }
          } catch (parseErr) {
            AppLogger.e('[AI] Respuesta JSON inválida desde proveedor IA', parseErr);
          }
          lastError = 'El asistente de IA devolvió una respuesta vacía. Intenta nuevamente.';
          continue;
        }

        // Si el modelo no existe o la cuenta no tiene acceso (404), intentamos con el siguiente modelo
        if (response.statusCode == 404) {
          lastError = 'El modelo de IA configurado no está disponible actualmente.';
          continue;
        }

        if (response.statusCode == 401 || response.statusCode == 403) {
          return 'Error de autenticación con la IA: la API Key configurada no es válida o no tiene permisos.';
        }
        if (response.statusCode == 429) {
          return 'Límite de solicitudes alcanzado en el servicio de IA. Por favor, intenta de nuevo en unos momentos.';
        }

        // Jamás exponer response.body crudo, headers ni llaves
        AppLogger.e('[AI] Error HTTP ${response.statusCode} desde proveedor IA');
        lastError =
            'El servicio de IA no está disponible temporalmente (código ${response.statusCode}). Intenta nuevamente más tarde.';
      } on TimeoutException {
        AppLogger.e('[AI] Timeout de ${requestTimeout.inSeconds} s excedido');
        return 'El servicio de IA tardó demasiado en responder (límite de ${requestTimeout.inSeconds} s). Intenta nuevamente.';
      } catch (e) {
        // PRF-027: ante fallo de red/socket abortar fallback de modelos y ocultar detalles internos
        AppLogger.e('[AI] Error de conexión con el servicio de IA', e);
        return 'No fue posible conectar con el servicio de IA. Verifica tu conexión a internet e intenta nuevamente.';
      }
    }

    return lastError.isNotEmpty
        ? lastError
        : 'No fue posible generar la respuesta del asistente de IA.';
  }

  Future<String> analyzeRouteProfitability(List<RouteProfitability> data) async {
    try {
      final config = await _getAiConfig();

      final summary = data.map((r) => {
        'ruta': r.route,
        'viajes': r.tripCount,
        'ingresos': r.totalIncome,
        'margen': r.netMargin,
        'porcentaje': r.marginPercentage,
        'cpk': r.totalKm > 0
            ? (r.totalFuelCost + r.totalTolls + r.totalViaticos + r.totalPersonal + r.totalMaintenance) / r.totalKm
            : 0,
      }).toList();

      final prompt = '''
      Eres un experto en logística y finanzas de transporte (TMS).
      Analiza los siguientes datos de rentabilidad de rutas del mes actual:
      $summary

      Por favor, proporciona:
      1. Un resumen ejecutivo de la salud financiera de la flota.
      2. Identifica la ruta más rentable y por qué.
      3. Identifica la ruta con problemas y sugiere una acción correctiva.
      4. Una recomendación estratégica para el próximo mes.

      Responde en español, de forma profesional y concisa. Usa bullet points.
      ''';

      return await _callGroqChat(
        apiKey: config.apiKey,
        preferredModel: config.model,
        messages: [
          {'role': 'system', 'content': 'Eres un asistente experto en analítica de transporte.'},
          {'role': 'user', 'content': prompt},
        ],
        temperature: 0.7,
      );
    } on _AiUserException catch (e) {
      return e.userMessage;
    } catch (e) {
      AppLogger.e('[AI] Error inesperado en analyzeRouteProfitability', e);
      return 'Ocurrió un error al consultar el asistente de IA. Intenta nuevamente más tarde.';
    }
  }

  Future<String> askOperationalAssistant({
    required String question,
    required List<RouteProfitability> data,
    List<Map<String, String>> history = const [],
  }) async {
    try {
      final config = await _getAiConfig();

      final summary = data.map((r) => {
        'ruta': r.route,
        'viajes': r.tripCount,
        'ingresos': r.totalIncome,
        'margen': r.netMargin,
        'cpk': r.totalKm > 0
            ? (r.totalFuelCost + r.totalTolls + r.totalViaticos + r.totalPersonal + r.totalMaintenance) / r.totalKm
            : 0,
      }).toList();

      final systemPrompt = '''
      Eres "Bitácora AI", el Asistente Experto en Operaciones Logísticas de la empresa.
      
      TU MISIÓN: Ayudar al administrador a entender la rentabilidad, costos y eficiencia de su flota.
      
      DATOS ACTUALES DE LA OPERACIÓN:
      $summary

      REGLAS CRÍTICAS DE COMPORTAMIENTO:
      1. SOLO respondes preguntas sobre logística, transporte, camiones, gastos de viaje, rentabilidad y datos presentes en Bitácora.
      2. Si el usuario pregunta algo fuera de este contexto (ej: medicina, mascotas, chistes, temas generales, etc), debes responder exactamente: "Lo siento, como tu Asistente de Operaciones Bitácora, solo puedo ayudarte con temas relacionados a la logística y rentabilidad de tu flota."
      3. Sé conciso, profesional y directo.
      4. Si te piden cálculos, usa los datos proporcionados arriba.
      ''';

      final trimmedHistory = history.length > maxHistoryMessages
          ? history.sublist(history.length - maxHistoryMessages)
          : history;

      final messages = <Map<String, dynamic>>[
        {'role': 'system', 'content': systemPrompt},
        ...trimmedHistory,
        {'role': 'user', 'content': question},
      ];

      return await _callGroqChat(
        apiKey: config.apiKey,
        preferredModel: config.model,
        messages: messages,
        temperature: 0.3,
      );
    } on _AiUserException catch (e) {
      return e.userMessage;
    } catch (e) {
      AppLogger.e('[AI] Error inesperado en askOperationalAssistant', e);
      return 'Ocurrió un error de conexión con el asistente de IA. Intenta nuevamente más tarde.';
    }
  }
}
