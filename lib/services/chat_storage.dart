import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/chat_message.dart';

/// Offline SQLite store for chat messages and dropped GPS pins.
/// Falls back to in-memory storage if native SQLite is unavailable (e.g., tests).
class ChatStorageService {
  Database? _db;
  bool _inMemoryFallback = false;
  final List<ChatMessage> _memory = [];

  Future<void> init() async {
    if (_db != null || _inMemoryFallback) return;
    try {
      final dbDir = await getDatabasesPath();
      final dbPath = p.join(dbDir, 'locallink_chat.db');
      _db = await openDatabase(
        dbPath,
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE messages (
              id TEXT PRIMARY KEY,
              room_id TEXT NOT NULL,
              sender_id TEXT NOT NULL,
              sender_name TEXT NOT NULL,
              text TEXT NOT NULL,
              timestamp_ms INTEGER NOT NULL,
              status TEXT NOT NULL,
              pin_json TEXT
            )
          ''');
          await db.execute(
            'CREATE INDEX idx_messages_time ON messages(timestamp_ms)',
          );
        },
      );
    } catch (_) {
      _inMemoryFallback = true;
    }
  }

  Future<List<ChatMessage>> loadMessages({int limit = 200}) async {
    await init();
    if (_inMemoryFallback || _db == null) {
      return List<ChatMessage>.from(_memory);
    }
    final rows = await _db!.query(
      'messages',
      orderBy: 'timestamp_ms ASC',
      limit: limit,
    );
    return rows.map(ChatMessage.fromDbMap).toList();
  }

  Future<void> saveMessage(ChatMessage msg) async {
    await init();
    if (_inMemoryFallback || _db == null) {
      _memory.removeWhere((m) => m.id == msg.id);
      _memory.add(msg);
      return;
    }
    await _db!.insert(
      'messages',
      msg.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> markDelivered(String messageId) async {
    await init();
    if (_inMemoryFallback || _db == null) {
      final idx = _memory.indexWhere((m) => m.id == messageId);
      if (idx != -1) {
        _memory[idx] = _memory[idx].copyWith(
          status: MessageDeliveryStatus.delivered,
        );
      }
      return;
    }
    await _db!.update(
      'messages',
      {'status': MessageDeliveryStatus.delivered.name},
      where: 'id = ?',
      whereArgs: [messageId],
    );
  }

  Future<void> clearAll() async {
    await init();
    if (_inMemoryFallback || _db == null) {
      _memory.clear();
      return;
    }
    await _db!.delete('messages');
  }

  Future<void> dispose() async {
    await _db?.close();
    _db = null;
  }
}
