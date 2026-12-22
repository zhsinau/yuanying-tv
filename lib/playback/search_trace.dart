import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';

String searchShareKey(String shareId) => sha256.convert(utf8.encode(shareId)).toString().substring(0, 10);

/// Only public keywords, endpoint host/path, counts, timings and error kinds.
/// Never log share URLs, tokens, cookies, request headers or signed downloads.
void searchTrace(String stage, Map<String, Object?> values) {
  debugPrint('LtvSearch ${jsonEncode({'stage': stage, 'epochMs':DateTime.now().millisecondsSinceEpoch, ...values})}');
}
