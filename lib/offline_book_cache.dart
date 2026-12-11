import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

abstract interface class BookCache {
  bool get isSupported;

  Future<void> cacheBook({
    required int userId,
    required int bookId,
    required Map<String, Object?> metadata,
    required Uint8List contents,
  });

  Future<Uint8List?> readBook({required int userId, required int bookId});

  Future<List<Map<String, dynamic>>> cachedBooks(int userId);

  Future<Map<String, dynamic>?> readProfile();

  Future<void> saveProfile(Map<String, dynamic> profile);

  Future<Map<String, dynamic>?> readReaderState({
    required int userId,
    required int bookId,
  });

  Future<void> saveReaderState({
    required int userId,
    required int bookId,
    required Map<String, Object?> state,
  });
}

class OfflineBookCache implements BookCache {
  OfflineBookCache({FlutterSecureStorage? storage, AesGcm? cipher})
    : _storage = storage ?? const FlutterSecureStorage(),
      _cipher = cipher ?? AesGcm.with256bits();

  final FlutterSecureStorage _storage;
  final AesGcm _cipher;

  @override
  bool get isSupported => !kIsWeb;

  @override
  Future<void> cacheBook({
    required int userId,
    required int bookId,
    required Map<String, Object?> metadata,
    required Uint8List contents,
  }) async {
    _validateIds(userId, bookId);
    if (!isSupported) return;

    final key = await _keyFor(userId);
    final secretBox = await _cipher.encrypt(contents, secretKey: key);
    final envelope = Uint8List.fromList([
      ...secretBox.nonce,
      ...secretBox.mac.bytes,
      ...secretBox.cipherText,
    ]);

    final directory = await _userDirectory(userId);
    final target = File('${directory.path}/book_$bookId.enc');
    final temporary = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );

    try {
      await temporary.writeAsBytes(envelope, flush: true);
      if (await target.exists()) await target.delete();
      await temporary.rename(target.path);
      await _updateIndex(userId, bookId, metadata);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  @override
  Future<Uint8List?> readBook({
    required int userId,
    required int bookId,
  }) async {
    _validateIds(userId, bookId);
    if (!isSupported) return null;

    final target = File(
      '${(await _userDirectory(userId)).path}/book_$bookId.enc',
    );
    if (!await target.exists()) return null;

    final envelope = await target.readAsBytes();
    if (envelope.length < 28) {
      throw const FormatException('Le cache chiffré du livre est invalide.');
    }
    final secretBox = SecretBox(
      envelope.sublist(28),
      nonce: envelope.sublist(0, 12),
      mac: Mac(envelope.sublist(12, 28)),
    );
    final clearBytes = await _cipher.decrypt(
      secretBox,
      secretKey: await _keyFor(userId),
    );
    return Uint8List.fromList(clearBytes);
  }

  @override
  Future<List<Map<String, dynamic>>> cachedBooks(int userId) async {
    if (!isSupported) return [];
    if (userId <= 0) throw ArgumentError.value(userId, 'userId');

    final encoded = await _storage.read(key: _indexKey(userId));
    if (encoded == null) return [];
    final decoded = jsonDecode(encoded);
    if (decoded is! List) {
      throw const FormatException(
        'La liste des livres hors ligne est invalide.',
      );
    }

    final directory = await _userDirectory(userId);
    final result = <Map<String, dynamic>>[];
    for (final item in decoded.whereType<Map>()) {
      final metadata = Map<String, dynamic>.from(item);
      final bookId = metadata['id'];
      if (bookId is! num || bookId <= 0) continue;
      final file = File('${directory.path}/book_${bookId.toInt()}.enc');
      if (await file.exists()) result.add(metadata);
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>?> readProfile() async {
    final encoded = await _storage.read(key: 'ebookpro_offline_profile_v1');
    if (encoded == null) return null;
    final decoded = jsonDecode(encoded);
    if (decoded is! Map || decoded['id'] is! num) {
      throw const FormatException(
        'Le profil hors ligne enregistré est invalide.',
      );
    }
    return Map<String, dynamic>.from(decoded);
  }

  @override
  Future<void> saveProfile(Map<String, dynamic> profile) async {
    if (profile['id'] is! num) {
      throw ArgumentError.value(profile['id'], 'profile.id');
    }
    await _storage.write(
      key: 'ebookpro_offline_profile_v1',
      value: jsonEncode(profile),
    );
  }

  @override
  Future<Map<String, dynamic>?> readReaderState({
    required int userId,
    required int bookId,
  }) async {
    _validateIds(userId, bookId);
    final encoded = await _storage.read(key: _readerStateKey(userId, bookId));
    if (encoded == null) return null;
    final decoded = jsonDecode(encoded);
    if (decoded is! Map) {
      throw const FormatException(
        'Les repères de lecture enregistrés sont invalides.',
      );
    }
    return Map<String, dynamic>.from(decoded);
  }

  @override
  Future<void> saveReaderState({
    required int userId,
    required int bookId,
    required Map<String, Object?> state,
  }) async {
    _validateIds(userId, bookId);
    await _storage.write(
      key: _readerStateKey(userId, bookId),
      value: jsonEncode(state),
    );
  }

  Future<SecretKey> _keyFor(int userId) async {
    final keyName = 'ebookpro_book_key_$userId';
    final encodedKey = await _storage.read(key: keyName);
    if (encodedKey != null) {
      final bytes = base64Decode(encodedKey);
      if (bytes.length != 32) {
        throw const FormatException('La clé du cache hors ligne est invalide.');
      }
      return SecretKey(bytes);
    }

    final key = await _cipher.newSecretKey();
    await _storage.write(
      key: keyName,
      value: base64Encode(await key.extractBytes()),
    );
    return key;
  }

  Future<Directory> _userDirectory(int userId) async {
    final root = await getApplicationSupportDirectory();
    final directory = Directory('${root.path}/ebookpro_reader/user_$userId');
    await directory.create(recursive: true);
    return directory;
  }

  Future<void> _updateIndex(
    int userId,
    int bookId,
    Map<String, Object?> metadata,
  ) async {
    final encoded = await _storage.read(key: _indexKey(userId));
    final decoded = encoded == null ? <Object?>[] : jsonDecode(encoded);
    if (decoded is! List) {
      throw const FormatException(
        'La liste des livres hors ligne est invalide.',
      );
    }
    final books = decoded.whereType<Map>().map(
      (item) => Map<String, dynamic>.from(item),
    );
    final index = <int, Map<String, dynamic>>{
      for (final book in books)
        if (book['id'] is num) (book['id'] as num).toInt(): book,
      bookId: Map<String, dynamic>.from(metadata),
    };
    await _storage.write(
      key: _indexKey(userId),
      value: jsonEncode(index.values.toList()),
    );
  }

  String _indexKey(int userId) => 'ebookpro_offline_books_$userId';

  String _readerStateKey(int userId, int bookId) =>
      'ebookpro_reader_state_v1_${userId}_$bookId';

  void _validateIds(int userId, int bookId) {
    if (userId <= 0) throw ArgumentError.value(userId, 'userId');
    if (bookId <= 0) throw ArgumentError.value(bookId, 'bookId');
  }
}
