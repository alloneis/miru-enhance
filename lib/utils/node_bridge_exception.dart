/// Exception thrown when the Node.js sidecar reports a JSON-RPC error or the
/// loopback transport itself fails.
class NodeBridgeException implements Exception {
  NodeBridgeException(
    this.code,
    this.message, {
    this.data,
    this.method,
  });

  /// JSON-RPC 2.0 error code, or a transport-level code when the failure did
  /// not originate from the bridge process.
  final int code;

  /// Human-readable error message.
  final String message;

  /// Optional structured error payload returned by the bridge.
  final dynamic data;

  /// The JSON-RPC method that failed, when available.
  final String? method;

  @override
  String toString() {
    final suffix = method == null ? '' : ' while calling "$method"';
    return 'NodeBridgeException($code$suffix): $message';
  }
}

/// Thrown when Node.js cannot be located or the sidecar process cannot be
/// launched at all. The app must keep running without the bridge in this case.
class NodeBridgeUnavailableException extends NodeBridgeException {
  NodeBridgeUnavailableException(String message)
      : super(-32603, message);
}
