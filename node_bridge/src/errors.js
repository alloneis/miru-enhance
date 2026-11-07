'use strict';

/// Structured error types shared between the RPC dispatcher and the service
/// modules. `code` carries the JSON-RPC 2.0 error code back to the Dart client.
class BridgeError extends Error {
  constructor(code, message, data) {
    super(message);
    this.name = 'BridgeError';
    this.code = code;
    this.data = data;
  }
}

class InvalidParamsError extends BridgeError {
  constructor(message) {
    super(-32602, message || 'Invalid params');
    this.name = 'InvalidParamsError';
  }
}

class MethodNotFoundError extends BridgeError {
  constructor(method) {
    super(-32601, `Method not found: ${method}`, { method });
    this.name = 'MethodNotFoundError';
  }
}

class BridgeTimeoutError extends BridgeError {
  constructor(message, data) {
    super(-32001, message || 'Operation timed out', data);
    this.name = 'BridgeTimeoutError';
  }
}

module.exports = {
  BridgeError,
  InvalidParamsError,
  MethodNotFoundError,
  BridgeTimeoutError,
};
