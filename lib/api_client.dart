import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

const apiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://localhost:3000/api',
);

class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({http.Client? client, FlutterSecureStorage? storage})
    : _client = client ?? http.Client(),
      _storage = storage ?? const FlutterSecureStorage();

  final http.Client _client;
  final FlutterSecureStorage _storage;

  Future<String?> readToken() => _storage.read(key: 'accessToken');

  Future<void> logout() => _storage.delete(key: 'accessToken');

  Future<Map<String, dynamic>> register({
    required String email,
    required String displayName,
    required String password,
    required String accountType,
  }) {
    return _jsonRequest(
      'POST',
      '/auth/register',
      body: {
        'email': email,
        'displayName': displayName,
        'password': password,
        'accountType': accountType,
      },
    );
  }

  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
  }) async {
    final response = await _jsonRequest(
      'POST',
      '/auth/login',
      body: {'email': email, 'password': password},
    );
    final token = response['token'];
    if (token is! String || token.isEmpty) {
      throw const ApiException('Le serveur n’a pas fourni de session valide.');
    }
    await _storage.write(key: 'accessToken', value: token);
    return response;
  }

  Future<Map<String, dynamic>> currentUser() {
    return _jsonRequest('GET', '/auth/me', authenticated: true);
  }

  Future<Map<String, dynamic>> updateProfile({
    required String currentPassword,
    String? email,
    String? newPassword,
  }) {
    return _jsonRequest(
      'PATCH',
      '/auth/profile',
      authenticated: true,
      body: {
        'currentPassword': currentPassword,
        'email': ?email,
        'newPassword': ?newPassword,
      },
    );
  }

  Future<Map<String, dynamic>> requestPasswordReset(String email) {
    return _jsonRequest(
      'POST',
      '/auth/forgot-password',
      body: {'email': email},
    );
  }

  Future<List<Map<String, dynamic>>> books({
    String search = '',
    int? categoryId,
    String? fileType,
    int? minPrice,
    int? maxPrice,
    String sort = 'newest',
  }) async {
    final query = <String, String>{'search': search, 'sort': sort};
    if (categoryId != null) query['categoryId'] = '$categoryId';
    if (fileType != null) query['fileType'] = fileType;
    if (minPrice != null) query['minPrice'] = '$minPrice';
    if (maxPrice != null) query['maxPrice'] = '$maxPrice';
    final result = await _jsonRequest(
      'GET',
      '/books?${Uri(queryParameters: query).query}',
    );
    return _mapList(result['books']);
  }

  Future<List<Map<String, dynamic>>> categories() async {
    final result = await _jsonRequest('GET', '/categories');
    return _mapList(result['categories']);
  }

  Future<List<Map<String, dynamic>>> favorites() async {
    final result = await _jsonRequest('GET', '/favorites', authenticated: true);
    return _mapList(result['books']);
  }

  Future<Map<String, dynamic>> addFavorite(int bookId) {
    return _jsonRequest(
      'POST',
      '/favorites/$bookId',
      authenticated: true,
      body: const {},
    );
  }

  Future<Map<String, dynamic>> removeFavorite(int bookId) {
    return _jsonRequest('DELETE', '/favorites/$bookId', authenticated: true);
  }

  Future<Map<String, dynamic>> bookReviews(int bookId) {
    return _jsonRequest('GET', '/books/$bookId/reviews', authenticated: true);
  }

  Future<Map<String, dynamic>> submitBookReview({
    required int bookId,
    required int rating,
    required String reviewText,
  }) {
    return _jsonRequest(
      'PUT',
      '/books/$bookId/reviews',
      authenticated: true,
      body: {'rating': rating, 'reviewText': reviewText},
    );
  }

  Future<Map<String, dynamic>> notifications() {
    return _jsonRequest('GET', '/notifications', authenticated: true);
  }

  Future<Map<String, dynamic>> markNotificationRead(int notificationId) {
    return _jsonRequest(
      'PATCH',
      '/notifications/$notificationId/read',
      authenticated: true,
      body: const {},
    );
  }

  Future<Map<String, dynamic>> markAllNotificationsRead() {
    return _jsonRequest(
      'PATCH',
      '/notifications/read-all',
      authenticated: true,
      body: const {},
    );
  }

  Future<Map<String, dynamic>?> readerProgress(int bookId) async {
    final result = await _jsonRequest(
      'GET',
      '/reader/progress/$bookId',
      authenticated: true,
    );
    final progress = result['progress'];
    if (progress == null) return null;
    if (progress is! Map) {
      throw const ApiException('La progression reçue est invalide.');
    }
    return Map<String, dynamic>.from(progress);
  }

  Future<Map<String, dynamic>> saveReaderProgress({
    required int bookId,
    required int pdfPage,
    required double docxOffset,
    required int docxParagraph,
  }) {
    return _jsonRequest(
      'PUT',
      '/reader/progress/$bookId',
      authenticated: true,
      body: {
        'pdfPage': pdfPage,
        'docxOffset': docxOffset,
        'docxParagraph': docxParagraph,
      },
    );
  }

  Future<List<Map<String, dynamic>>> authorBooks() async {
    final result = await _jsonRequest(
      'GET',
      '/author/books',
      authenticated: true,
    );
    return _mapList(result['books']);
  }

  Future<Map<String, dynamic>> uploadBook({
    required String title,
    required String description,
    required String price,
    required String currency,
    required int categoryId,
    required PlatformFile file,
    PlatformFile? coverImage,
  }) async {
    final uri = Uri.parse('$apiBaseUrl/author/books');
    final request = http.MultipartRequest('POST', uri)
      ..headers['Authorization'] = await _authorizationHeader()
      ..fields.addAll({
        'title': title,
        'description': description,
        'price': price,
        'currency': currency,
        'categoryId': '$categoryId',
      });

    if (file.path case final path?) {
      request.files.add(
        await http.MultipartFile.fromPath('file', path, filename: file.name),
      );

      if (coverImage case final cover?) {
        if (cover.path case final path?) {
          request.files.add(
            await http.MultipartFile.fromPath(
              'cover',
              path,
              filename: cover.name,
            ),
          );
        } else {
          request.files.add(
            http.MultipartFile.fromBytes(
              'cover',
              await cover.readAsBytes(),
              filename: cover.name,
            ),
          );
        }
      }
    } else {
      request.files.add(
        http.MultipartFile.fromBytes(
          'file',
          await file.readAsBytes(),
          filename: file.name,
        ),
      );
    }

    final streamedResponse = await _send(request.send);
    final response = await http.Response.fromStream(streamedResponse);
    return _decodeResponse(response);
  }

  Future<List<Map<String, dynamic>>> adminBooks({
    String status = 'approved',
  }) async {
    final result = await _jsonRequest(
      'GET',
      '/admin/books?status=${Uri.encodeQueryComponent(status)}',
      authenticated: true,
    );
    return _mapList(result['books']);
  }

  Future<List<Map<String, dynamic>>> adminCategories() async {
    final result = await _jsonRequest(
      'GET',
      '/admin/categories',
      authenticated: true,
    );
    return _mapList(result['categories']);
  }

  Future<Map<String, dynamic>> createCategory(String name) {
    return _jsonRequest(
      'POST',
      '/admin/categories',
      authenticated: true,
      body: {'name': name},
    );
  }

  Future<Map<String, dynamic>> updateCategory({
    required int categoryId,
    String? name,
    bool? isActive,
  }) {
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name;
    if (isActive != null) body['isActive'] = isActive;
    return _jsonRequest(
      'PATCH',
      '/admin/categories/$categoryId',
      authenticated: true,
      body: body,
    );
  }

  Future<Map<String, dynamic>> removeAdminBook(int bookId) {
    return _jsonRequest('DELETE', '/admin/books/$bookId', authenticated: true);
  }

  Future<List<Map<String, dynamic>>> purchasedBooks() async {
    final result = await _jsonRequest('GET', '/purchases', authenticated: true);
    return _mapList(result['books']);
  }

  Future<List<Map<String, dynamic>>> adminUsers({
    String? status,
    String? role,
  }) async {
    final query = <String, String>{};
    if (status != null) query['status'] = status;
    if (role != null) query['role'] = role;
    final suffix = query.isEmpty ? '' : '?${Uri(queryParameters: query).query}';
    final result = await _jsonRequest(
      'GET',
      '/admin/users$suffix',
      authenticated: true,
    );
    return _mapList(result['users']);
  }

  Future<http.Response> downloadAdminFile(int bookId) async {
    final uri = Uri.parse('$apiBaseUrl/admin/books/$bookId/file');
    final headers = {
      'Authorization': await _authorizationHeader(),
      'Accept': 'application/pdf, application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    };
    final response = await _send(() => _client.get(uri, headers: headers));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final decoded = _decodeResponse(response);
      throw ApiException(
        decoded['message'] as String? ?? 'Téléchargement impossible.',
        statusCode: response.statusCode,
      );
    }
    return response;
  }

  Future<Map<String, dynamic>> createPaymentCheckout(int bookId) {
    return _jsonRequest(
      'POST',
      '/payments/checkout',
      authenticated: true,
      body: {'bookId': bookId},
    );
  }

  Future<Map<String, dynamic>> verifyPayment(int orderId) {
    return _jsonRequest(
      'GET',
      '/payments/orders/$orderId',
      authenticated: true,
    );
  }

  Future<http.Response> readPurchasedFile(int bookId) async {
    final uri = Uri.parse('$apiBaseUrl/purchases/$bookId/file');
    final headers = {
      'Authorization': await _authorizationHeader(),
      'Accept': 'application/pdf, application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    };
    final response = await _send(() => _client.get(uri, headers: headers));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final decoded = _decodeResponse(response);
      throw ApiException(
        decoded['message'] as String? ?? 'Ouverture du livre impossible.',
        statusCode: response.statusCode,
      );
    }
    return response;
  }

  Future<Map<String, dynamic>> reviewBook({
    required int bookId,
    required String status,
    String reviewNote = '',
  }) {
    return _jsonRequest(
      'PATCH',
      '/admin/books/$bookId/review',
      authenticated: true,
      body: {'status': status, 'reviewNote': reviewNote},
    );
  }

  Future<Map<String, dynamic>> setUserStatus({
    required int userId,
    required String status,
  }) {
    return _jsonRequest(
      'PATCH',
      '/admin/users/$userId/status',
      authenticated: true,
      body: {'status': status},
    );
  }

  Future<Map<String, dynamic>> commission() {
    return _jsonRequest(
      'GET',
      '/admin/settings/commission',
      authenticated: true,
    );
  }

  Future<Map<String, dynamic>> setCommission(double percent) {
    return _jsonRequest(
      'PUT',
      '/admin/settings/commission',
      authenticated: true,
      body: {'percent': percent},
    );
  }

  Future<Map<String, dynamic>> paymentProvider() {
    return _jsonRequest(
      'GET',
      '/admin/settings/payment-provider',
      authenticated: true,
    );
  }

  Future<Map<String, dynamic>> dashboard() {
    return _jsonRequest('GET', '/admin/dashboard', authenticated: true);
  }

  Future<Map<String, dynamic>> authorDashboard() {
    return _jsonRequest('GET', '/author/dashboard', authenticated: true);
  }

  Future<Map<String, dynamic>> _jsonRequest(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool authenticated = false,
  }) async {
    final uri = Uri.parse('$apiBaseUrl$path');
    final headers = <String, String>{'Accept': 'application/json'};
    if (body != null) headers['Content-Type'] = 'application/json';
    if (authenticated) headers['Authorization'] = await _authorizationHeader();

    final response = await _send(() {
      switch (method) {
        case 'GET':
          return _client.get(uri, headers: headers);
        case 'POST':
          return _client.post(uri, headers: headers, body: jsonEncode(body));
        case 'PATCH':
          return _client.patch(uri, headers: headers, body: jsonEncode(body));
        case 'PUT':
          return _client.put(uri, headers: headers, body: jsonEncode(body));
        case 'DELETE':
          return _client.delete(uri, headers: headers);
        default:
          throw ArgumentError.value(method, 'method', 'Méthode HTTP inconnue.');
      }
    });
    return _decodeResponse(response);
  }

  Future<String> _authorizationHeader() async {
    final token = await readToken();
    if (token == null || token.isEmpty) {
      throw const ApiException(
        'Connectez-vous pour continuer.',
        statusCode: 401,
      );
    }
    return 'Bearer $token';
  }

  Future<T> _send<T>(Future<T> Function() send) async {
    try {
      return await send().timeout(const Duration(seconds: 90));
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException(
        'Le serveur met trop de temps à répondre. Réessayez dans quelques instants.',
      );
    } catch (error) {
      throw ApiException(
        'Connexion au serveur impossible. Vérifiez la connexion Internet de votre téléphone puis réessayez.',
      );
    }
  }

  Map<String, dynamic> _decodeResponse(http.Response response) {
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw ApiException(
        'Le serveur a renvoyé une réponse illisible.',
        statusCode: response.statusCode,
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw ApiException(
        'Le serveur a renvoyé un format de réponse invalide.',
        statusCode: response.statusCode,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = decoded['message'];
      throw ApiException(
        message is String ? message : 'La requête a échoué.',
        statusCode: response.statusCode,
      );
    }
    return decoded;
  }

  List<Map<String, dynamic>> _mapList(Object? value) {
    if (value is! List) {
      throw const ApiException('Le serveur a renvoyé une liste invalide.');
    }
    return value.whereType<Map>().map((item) {
      return Map<String, dynamic>.from(item);
    }).toList();
  }

  void close() => _client.close();
}
