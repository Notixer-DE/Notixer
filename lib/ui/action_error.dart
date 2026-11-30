import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

String actionErrorMessage(Object error) => switch (error) {
  FormatException(:final message) => message,
  StateError(:final message) => message,
  PathNotFoundException() => 'The file is no longer available.',
  FileSystemException() => 'Check available storage and file permissions.',
  SocketException() => 'Check your network connection and try again.',
  TimeoutException() => 'The request timed out. Try again.',
  PlatformException(:final message)
      when message != null && message.isNotEmpty =>
    message,
  _ => 'An unexpected error occurred. Try again.',
};
