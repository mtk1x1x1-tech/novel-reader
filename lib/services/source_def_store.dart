import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/source_def.dart';

/// 已匯入的「書源設定檔」儲存（SharedPreferences）
class SourceDefStore extends ChangeNotifier {
  static const _key = 'source_defs_v1';

  final List<SourceDef> defs = [];

  Future<void> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_key);
      if (raw != null) {
        final list = jsonDecode(raw);
        defs.clear();
        if (list is List) {
          for (final e in list) {
            if (e is Map) {
              defs.add(SourceDef.fromJson(Map<String, Object?>.from(e)));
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
      await sp.setString(_key, jsonEncode(defs.map((d) => d.toJson()).toList()));
    } catch (_) {}
    notifyListeners();
  }

  SourceDef? byId(String id) {
    for (final d in defs) {
      if (d.id == id) return d;
    }
    return null;
  }

  Future<void> upsert(SourceDef def) async {
    final i = defs.indexWhere((d) => d.id == def.id);
    if (i >= 0) {
      defs[i] = def;
    } else {
      defs.add(def);
    }
    await _save();
  }

  Future<void> remove(String id) async {
    defs.removeWhere((d) => d.id == id);
    await _save();
  }
}
