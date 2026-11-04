import 'package:dio/dio.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/request.dart';

class NetworkTestResult {
  final bool success;
  final int? statusCode;
  final int latencyMs;
  final String? errorMessage;
  final String url;

  NetworkTestResult({
    required this.success,
    this.statusCode,
    required this.latencyMs,
    this.errorMessage,
    required this.url,
  });
}

class NetworkTestService {
  static Future<NetworkTestResult> testUrl(
    String url, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      await MiruRequest.ensureInitialized();
      final cookie = await MiruRequest.getCookie(url);
      final response = await dio.get(
        url,
        options: Options(
          validateStatus: (status) => true,
          sendTimeout: timeout,
          receiveTimeout: timeout,
          headers: {
            'User-Agent': MiruStorage.getUASetting(),
            if (cookie.isNotEmpty) 'Cookie': cookie,
          },
        ),
      );
      stopwatch.stop();
      final latency = stopwatch.elapsedMilliseconds;
      final success = response.statusCode != null &&
          response.statusCode! >= 200 &&
          response.statusCode! < 400;
      return NetworkTestResult(
        success: success,
        statusCode: response.statusCode,
        latencyMs: latency,
        url: url,
      );
    } catch (e) {
      stopwatch.stop();
      return NetworkTestResult(
        success: false,
        statusCode: e is DioException ? e.response?.statusCode : null,
        latencyMs: stopwatch.elapsedMilliseconds,
        errorMessage: e.toString(),
        url: url,
      );
    }
  }
}
