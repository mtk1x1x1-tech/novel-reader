import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/custom_rule.dart';

/// 自訂書源規則的儲存（SharedPreferences，量小、開機載入）
class CustomSourceStore extends ChangeNotifier {
  static const _key = 'custom_rules_v1';

  final List<CustomRule> rules = [];

  Future<void> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_key);
      if (raw != null) {
        final list = jsonDecode(raw);
        rules.clear();
        if (list is List) {
          for (final e in list) {
            if (e is Map) {
              rules.add(CustomRule.fromJson(Map<String, Object?>.from(e)));
            }
          }
        }
      }
    } catch (_) {
      // 資料損毀就從空的開始
    }
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
          _key, jsonEncode(rules.map((r) => r.toJson()).toList()));
    } catch (_) {}
    notifyListeners();
  }

  CustomRule? byId(String id) {
    for (final r in rules) {
      if (r.id == id) return r;
    }
    return null;
  }

  Future<void> upsert(CustomRule rule) async {
    final i = rules.indexWhere((r) => r.id == rule.id);
    if (i >= 0) {
      rules[i] = rule;
    } else {
      rules.add(rule);
    }
    await _save();
  }

  Future<void> remove(String id) async {
    rules.removeWhere((r) => r.id == id);
    await _save();
  }
}
