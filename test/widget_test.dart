import 'dart:async';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:application_livre/main.dart';
import 'package:application_livre/api_client.dart';
import 'package:application_livre/offline_book_cache.dart';

Uint8List _testDocxBytes() {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        'word/document.xml',
        '<w:document xmlns:w="urn:test"><w:body>'
            '<w:p><w:r><w:t>Texte hors ligne du livre.</w:t></w:r></w:p>'
            '</w:body></w:document>',
      ),
    );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

class _MemoryBookCache implements BookCache {
  final Map<String, Uint8List> _documents = {};
  final Map<int, Map<int, Map<String, dynamic>>> _books = {};
  Map<String, dynamic>? _profile;
  final Map<String, Map<String, dynamic>> _readerStates = {};

  @override
  bool get isSupported => true;

  String _key(int userId, int bookId) => '$userId:$bookId';

  @override
  Future<void> cacheBook({
    required int userId,
    required int bookId,
    required Map<String, Object?> metadata,
    required Uint8List contents,
  }) async {
    _documents[_key(userId, bookId)] = contents;
    _books.putIfAbsent(userId, () => {})[bookId] = Map<String, dynamic>.from(
      metadata,
    );
  }

  @override
  Future<Uint8List?> readBook({
    required int userId,
    required int bookId,
  }) async => _documents[_key(userId, bookId)];

  @override
  Future<List<Map<String, dynamic>>> cachedBooks(int userId) async =>
      _books[userId]?.values.toList() ?? [];

  @override
  Future<Map<String, dynamic>?> readProfile() async => _profile;

  @override
  Future<void> saveProfile(Map<String, dynamic> profile) async {
    _profile = Map<String, dynamic>.from(profile);
  }

  @override
  Future<Map<String, dynamic>?> readReaderState({
    required int userId,
    required int bookId,
  }) async => _readerStates['$userId:$bookId'];

  @override
  Future<void> saveReaderState({
    required int userId,
    required int bookId,
    required Map<String, Object?> state,
  }) async {
    _readerStates['$userId:$bookId'] = Map<String, dynamic>.from(state);
  }
}

class _FakeApiClient extends ApiClient {
  _FakeApiClient() : super();

  bool registered = false;
  bool hasExistingSession = true;
  bool catalogueUnavailable = false;
  bool networkUnavailable = false;
  bool paymentAlreadyPaid = false;
  bool paymentConfirmed = false;
  bool canReviewBook = false;
  bool isFavorite = false;
  int unreadNotificationCount = 0;
  int? submittedReviewRating;
  int purchasedFileRequests = 0;
  bool resetRequested = false;
  String updatedEmail = 'reader@example.test';
  String accountType = 'reader';
  int? requestedCategoryId;
  String? requestedFileType;
  int? requestedMinPrice;
  int? requestedMaxPrice;
  String requestedSort = 'newest';

  @override
  Future<String?> readToken() async => hasExistingSession ? 'test-token' : null;

  @override
  Future<Map<String, dynamic>> currentUser() async {
    if (networkUnavailable) {
      throw const ApiException('Connexion au serveur impossible.');
    }
    return {
      'user': {
        'id': 1,
        'email': 'reader@example.test',
        'displayName': 'Lecteur test',
        'role': accountType,
        'status': 'active',
      },
    };
  }

  @override
  Future<Map<String, dynamic>> paymentProvider() async => {
    'provider': 'SasPay',
    'environment': 'sandbox',
    'currency': 'XOF',
    'configured': false,
    'automaticPayouts': false,
  };

  @override
  Future<Map<String, dynamic>> register({
    required String email,
    required String displayName,
    required String password,
    required String accountType,
  }) async {
    registered = true;
    this.accountType = accountType;
    return {
      'message': accountType == 'author'
          ? 'Votre demande de compte auteur est en attente de validation.'
          : 'Votre compte lecteur est créé.',
    };
  }

  @override
  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
  }) async {
    return {
      'token': 'test-token',
      'user': {
        'id': 1,
        'email': email,
        'displayName': 'Lecteur test',
        'role': accountType,
        'status': 'active',
      },
    };
  }

  @override
  Future<List<Map<String, dynamic>>> books({
    String search = '',
    int? categoryId,
    String? fileType,
    int? minPrice,
    int? maxPrice,
    String sort = 'newest',
  }) async {
    requestedCategoryId = categoryId;
    requestedFileType = fileType;
    requestedMinPrice = minPrice;
    requestedMaxPrice = maxPrice;
    requestedSort = sort;
    if (catalogueUnavailable) {
      throw const ApiException('Catalogue indisponible.');
    }
    return [
      {
        'id': 4,
        'title': 'Livre publié',
        'description': 'Description du livre publié.',
        'price_amount': '5.00',
        'currency': 'XOF',
        'file_type': 'docx',
        'author_name': 'Auteur test',
      },
    ];
  }

  @override
  Future<List<Map<String, dynamic>>> categories() async => [
    {'id': 1, 'name': 'Romans et nouvelles'},
    {'id': 2, 'name': 'Jeunesse'},
  ];

  @override
  Future<List<Map<String, dynamic>>> favorites() async => isFavorite
      ? [
          {
            'id': 4,
            'title': 'Livre publié',
            'description': 'Description du livre publié.',
            'price_amount': '5.00',
            'currency': 'XOF',
            'file_type': 'docx',
            'author_name': 'Auteur test',
          },
        ]
      : [];

  @override
  Future<Map<String, dynamic>> addFavorite(int bookId) async {
    isFavorite = true;
    return {'isFavorite': true};
  }

  @override
  Future<Map<String, dynamic>> removeFavorite(int bookId) async {
    isFavorite = false;
    return {'isFavorite': false};
  }

  @override
  Future<Map<String, dynamic>> bookReviews(int bookId) async => {
    'reviews': [],
    'canReview': canReviewBook,
    'myReview': null,
  };

  @override
  Future<Map<String, dynamic>> submitBookReview({
    required int bookId,
    required int rating,
    required String reviewText,
  }) async {
    submittedReviewRating = rating;
    return {
      'review': {'rating': rating, 'reviewText': reviewText},
    };
  }

  @override
  Future<Map<String, dynamic>> notifications() async => {
    'notifications': unreadNotificationCount > 0
        ? [
            {
              'id': 1,
              'title': 'Achat confirmé',
              'message': 'Votre achat est confirmé.',
              'notification_type': 'purchase',
              'read_at': null,
            },
          ]
        : [],
    'unreadCount': unreadNotificationCount,
  };

  @override
  Future<Map<String, dynamic>> markNotificationRead(int notificationId) async {
    unreadNotificationCount = 0;
    return {'message': 'Notification marquée comme lue.'};
  }

  @override
  Future<Map<String, dynamic>> markAllNotificationsRead() async {
    unreadNotificationCount = 0;
    return {'message': 'Notifications marquées comme lues.'};
  }

  @override
  Future<Map<String, dynamic>?> readerProgress(int bookId) async => null;

  @override
  Future<Map<String, dynamic>> saveReaderProgress({
    required int bookId,
    required int pdfPage,
    required double docxOffset,
    required int docxParagraph,
  }) async => {'message': 'Progression enregistrée.'};

  @override
  Future<Map<String, dynamic>> createPaymentCheckout(int bookId) async {
    if (paymentAlreadyPaid) {
      return {'orderId': 19, 'alreadyPaid': true};
    }
    throw const ApiException(
      'Le paiement SasPay n’est pas encore configuré sur le serveur.',
      statusCode: 503,
    );
  }

  @override
  Future<List<Map<String, dynamic>>> authorBooks() async => [];

  @override
  Future<Map<String, dynamic>> authorDashboard() async => {
    'books': [],
    'salesByCurrency': [],
    'topBooks': [],
  };

  @override
  Future<Map<String, dynamic>> dashboard() async => {
    'users': [],
    'books': [],
    'salesByCurrency': [],
    'popularBooks': [],
  };

  @override
  Future<Map<String, dynamic>> verifyPayment(int orderId) async => {
    'orderId': orderId,
    'bookId': 4,
    'paid': paymentConfirmed,
  };

  @override
  Future<List<Map<String, dynamic>>> purchasedBooks() async => paymentConfirmed
      ? [
          {
            'id': 4,
            'title': 'Livre publié',
            'price_amount': '5.00',
            'currency': 'XOF',
            'file_type': 'docx',
            'author_name': 'Auteur test',
          },
        ]
      : [];

  @override
  Future<http.Response> readPurchasedFile(int bookId) async {
    purchasedFileRequests++;
    if (networkUnavailable) {
      throw const ApiException('Connexion au serveur impossible.');
    }
    return http.Response.bytes(_testDocxBytes(), 200);
  }

  @override
  Future<Map<String, dynamic>> requestPasswordReset(String email) async {
    resetRequested = true;
    return {
      'message': 'Si cette adresse possède un compte, un lien a été envoyé.',
    };
  }

  @override
  Future<Map<String, dynamic>> updateProfile({
    required String currentPassword,
    String? email,
    String? newPassword,
  }) async {
    updatedEmail = email ?? updatedEmail;
    return {
      'user': {
        'id': 1,
        'email': updatedEmail,
        'displayName': 'Lecteur test',
        'role': accountType,
        'status': 'active',
      },
    };
  }

  @override
  Future<List<Map<String, dynamic>>> adminBooks({
    String status = 'approved',
  }) async => [];

  @override
  Future<List<Map<String, dynamic>>> adminUsers({
    String? status,
    String? role,
  }) async => [];

  @override
  Future<List<Map<String, dynamic>>> adminCategories() async => [
    {'id': 1, 'name': 'Romans et nouvelles', 'is_active': 1},
    {'id': 2, 'name': 'Jeunesse', 'is_active': 1},
  ];

  @override
  Future<Map<String, dynamic>> createCategory(String name) async => {
    'category': {'id': 3, 'name': name, 'is_active': 1},
  };

  @override
  Future<Map<String, dynamic>> updateCategory({
    required int categoryId,
    String? name,
    bool? isActive,
  }) async => {
    'category': {
      'id': categoryId,
      'name': name ?? 'Romans et nouvelles',
      'is_active': isActive == false ? 0 : 1,
    },
  };

  @override
  Future<Map<String, dynamic>> commission() async => {'percent': 20};
}

ApplicationLivre _app([
  ApiClient? apiClient,
  Stream<Uri>? paymentLinkStream,
  BookCache? bookCache,
]) => ApplicationLivre(
  apiClient: apiClient ?? _FakeApiClient(),
  paymentLinkStream: paymentLinkStream ?? const Stream<Uri>.empty(),
  bookCache: bookCache ?? _MemoryBookCache(),
);

Finder _assetImage(String assetName) => find.byWidgetPredicate(
  (widget) =>
      widget is Image &&
      widget.image is AssetImage &&
      (widget.image as AssetImage).assetName == assetName,
);

void main() {
  testWidgets('restores a signed-in reader to the discovery page', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(find.text('Votre prochaine lecture vous attend.'), findsOneWidget);
    expect(find.text('Catalogue chargé depuis le serveur.'), findsOneWidget);
    expect(find.text('Livre publié'), findsWidgets);
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).brightness,
      Brightness.light,
    );
    expect(_assetImage('4.jpg'), findsNothing);
  });

  testWidgets('opens and removes a saved favorite', (tester) async {
    final api = _FakeApiClient()..isFavorite = true;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Mes favoris'));
    await tester.pumpAndSettle();
    expect(find.text('Mes favoris'), findsOneWidget);
    expect(find.text('Livre publié'), findsWidgets);

    await tester.tap(find.byTooltip('Retirer des favoris'));
    await tester.pumpAndSettle();
    expect(
      find.text('Vous n’avez pas encore de livre favori.'),
      findsOneWidget,
    );
    expect(api.isFavorite, isFalse);
  });

  testWidgets('opens notifications and marks an item as read', (tester) async {
    final api = _FakeApiClient()..unreadNotificationCount = 1;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Notifications'));
    await tester.pumpAndSettle();
    expect(find.text('Achat confirmé'), findsOneWidget);

    await tester.tap(find.text('Achat confirmé'));
    await tester.pumpAndSettle();
    expect(api.unreadNotificationCount, 0);
  });

  testWidgets('allows a verified purchaser to submit a book review', (
    tester,
  ) async {
    final api = _FakeApiClient()..canReviewBook = true;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Livre publié').first);
    await tester.tap(find.text('Livre publié').first);
    await tester.pumpAndSettle();

    expect(find.text('Votre note'), findsOneWidget);
    await tester.ensureVisible(find.text('Enregistrer mon avis'));
    await tester.tap(find.text('Enregistrer mon avis'));
    await tester.pumpAndSettle();
    expect(api.submittedReviewRating, 5);
  });

  testWidgets('a restored online book opens the active SasPay checkout', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Livre publié').first);
    await tester.tap(find.text('Livre publié').first);
    await tester.pumpAndSettle();

    expect(find.text('Payer avec SasPay'), findsOneWidget);
    expect(find.text('Paiement bientôt disponible'), findsNothing);

    await tester.ensureVisible(find.text('Payer avec SasPay'));
    await tester.tap(find.text('Payer avec SasPay'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Le paiement SasPay n’est pas encore configuré sur le serveur.',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'payment success returns home and opens the purchased book on OK',
    (tester) async {
      final api = _FakeApiClient()..paymentAlreadyPaid = true;
      final cache = _MemoryBookCache();
      await tester.pumpWidget(_app(api, null, cache));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Livre publié').first);
      await tester.tap(find.text('Livre publié').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Payer avec SasPay'));
      await tester.pumpAndSettle();

      expect(find.text('Paiement réussi'), findsOneWidget);
      expect(find.text('Votre prochaine lecture vous attend.'), findsOneWidget);

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(find.text('Paiement réussi'), findsNothing);
      expect(find.text('Livre publié'), findsWidgets);
      expect(find.text('Texte hors ligne du livre.'), findsOneWidget);
      expect(find.byTooltip('Diminuer la taille'), findsOneWidget);
      expect(find.byTooltip('Augmenter la taille'), findsOneWidget);
      expect(find.text('Télécharger le livre'), findsNothing);
      expect(await cache.cachedBooks(1), hasLength(1));
    },
  );

  testWidgets('a successful payment return verifies the order before access', (
    tester,
  ) async {
    final api = _FakeApiClient()..paymentConfirmed = true;
    final paymentLinks = StreamController<Uri>();
    await tester.pumpWidget(_app(api, paymentLinks.stream, _MemoryBookCache()));
    await tester.pumpAndSettle();

    paymentLinks.add(Uri.parse('ebookpro://payment-return?orderId=19'));
    await tester.pumpAndSettle();

    expect(find.text('Paiement réussi'), findsOneWidget);
    expect(find.textContaining('Livre publié'), findsWidgets);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(find.text('Texte hors ligne du livre.'), findsOneWidget);
    expect(find.text('Télécharger le livre'), findsNothing);
    await paymentLinks.close();
  });

  testWidgets('opens a cached purchased book without a network connection', (
    tester,
  ) async {
    final cache = _MemoryBookCache();
    await cache.saveProfile({
      'id': 1,
      'email': 'reader@example.test',
      'displayName': 'Lecteur test',
      'role': 'reader',
      'status': 'active',
    });
    await cache.cacheBook(
      userId: 1,
      bookId: 4,
      metadata: {
        'id': 4,
        'title': 'Livre publié',
        'author_name': 'Auteur test',
        'file_type': 'docx',
      },
      contents: _testDocxBytes(),
    );
    final api = _FakeApiClient()..networkUnavailable = true;

    await tester.pumpWidget(_app(api, null, cache));
    await tester.pumpAndSettle();

    expect(find.textContaining('Mode hors connexion'), findsOneWidget);
    await tester.ensureVisible(find.text('Livre publié').first);
    await tester.tap(find.text('Livre publié').first);
    await tester.pumpAndSettle();

    expect(find.text('Texte hors ligne du livre.'), findsOneWidget);
    expect(api.purchasedFileRequests, 0);
    expect(find.text('Télécharger le livre'), findsNothing);
  });

  testWidgets('reader exposes voice and volume settings', (tester) async {
    final cache = _MemoryBookCache();
    await cache.saveProfile({
      'id': 1,
      'email': 'reader@example.test',
      'displayName': 'Lecteur test',
      'role': 'reader',
      'status': 'active',
    });
    await cache.cacheBook(
      userId: 1,
      bookId: 4,
      metadata: {
        'id': 4,
        'title': 'Livre publié',
        'author_name': 'Auteur test',
        'file_type': 'docx',
      },
      contents: _testDocxBytes(),
    );
    final api = _FakeApiClient()..networkUnavailable = true;

    await tester.pumpWidget(_app(api, null, cache));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Livre publié').first);
    await tester.tap(find.text('Livre publié').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Réglages de la voix'));
    await tester.pumpAndSettle();

    expect(find.text('Réglages de la lecture audio'), findsOneWidget);
    expect(find.text('Femme'), findsOneWidget);
    expect(find.text('Homme'), findsOneWidget);
    expect(find.text('Volume'), findsOneWidget);
    expect(find.text('100 %'), findsOneWidget);

    await tester.tap(find.text('Homme'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Slider).last, const Offset(-80, 0));
    await tester.pumpAndSettle();

    final readerState = await cache.readReaderState(userId: 1, bookId: 4);
    expect(readerState?['speechGender'], 'male');
    expect(readerState?['speechVolume'], lessThan(1));
  });

  testWidgets('opens the administration page for a signed-in administrator', (
    tester,
  ) async {
    final api = _FakeApiClient()..accountType = 'admin';
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    expect(find.text('Administration'), findsWidgets);
    expect(find.text('Comptes auteurs à valider (0)'), findsOneWidget);
    expect(find.text('Livres publiés (0)'), findsOneWidget);
    expect(find.text('Chiffres clés'), findsNothing);
    expect(find.textContaining('Ventes par devise'), findsNothing);
    expect(
      find.text(
        'Les paiements, versements et le chiffrement ne sont pas encore activés.',
      ),
      findsNothing,
    );
    expect(find.text('Paiement des livres'), findsOneWidget);
    expect(find.text('SasPay · sandbox · XOF'), findsOneWidget);
    expect(find.text('Votre prochaine lecture vous attend.'), findsNothing);
  });

  testWidgets(
    'author page shows earnings without promising automatic payouts',
    (tester) async {
      final api = _FakeApiClient()..accountType = 'author';
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mes livres').last);
      await tester.pumpAndSettle();

      expect(find.textContaining('poser'), findsOneWidget);
      expect(find.textContaining('MTN'), findsNothing);
      expect(find.textContaining('Part auteur calculée'), findsOneWidget);
      expect(find.textContaining('reversements sont manuels'), findsOneWidget);
    },
  );

  testWidgets('opens the empty library and returns to discovery', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ma bibliothèque'));
    await tester.pumpAndSettle();

    expect(find.text('Votre bibliothèque'), findsOneWidget);
    expect(find.textContaining('achetés apparaîtront'), findsOneWidget);

    await tester.tap(find.text('Découvrir les livres'));
    await tester.pumpAndSettle();

    expect(find.text('Votre prochaine lecture vous attend.'), findsOneWidget);
  });

  testWidgets('does not show sample books when the catalogue is unavailable', (
    tester,
  ) async {
    final api = _FakeApiClient()..catalogueUnavailable = true;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    expect(find.text('Livre publié'), findsNothing);
    expect(find.text('Le secret des pages'), findsNothing);
    expect(find.text('Les chemins du matin'), findsNothing);
    expect(find.text('La maison des mots'), findsNothing);
    expect(find.text('Catalogue indisponible.'), findsOneWidget);
  });

  testWidgets('filters books returned by the online catalogue', (tester) async {
    final api = _FakeApiClient();
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'secret');
    await tester.pumpAndSettle();

    expect(find.text('Livre publié'), findsNothing);
  });

  testWidgets('registers a reader and loads the server catalogue', (
    tester,
  ) async {
    final api = _FakeApiClient();
    api.hasExistingSession = false;
    await tester.pumpWidget(_app(api));

    await tester.pumpAndSettle();
    expect(find.text('Créer un compte'), findsOneWidget);
    expect(find.text('Votre prochaine lecture vous attend.'), findsNothing);
    expect(find.text('Créer un compte lecteur ou auteur'), findsNothing);

    await tester.enterText(find.byType(TextFormField).at(0), 'Lecteur test');
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'reader@example.test',
    );
    await tester.enterText(find.byType(TextFormField).at(2), 'abc12345');
    await tester.ensureVisible(find.text('Créer mon compte'));
    await tester.tap(find.text('Créer mon compte'));
    await tester.pumpAndSettle();

    expect(api.registered, isTrue);
    expect(find.text('Votre prochaine lecture vous attend.'), findsOneWidget);
    expect(find.text('Livre publié'), findsWidgets);
    expect(
      find.textContaining('Catalogue chargé depuis le serveur.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'shows registration before the home page when no account exists',
    (tester) async {
      final api = _FakeApiClient()..hasExistingSession = false;
      await tester.pumpWidget(_app(api));
      await tester.pumpAndSettle();

      expect(find.text('Créer un compte'), findsOneWidget);
      expect(find.text('Nom affiché'), findsOneWidget);
      expect(find.text('Type de compte'), findsOneWidget);
      expect(find.text('Votre prochaine lecture vous attend.'), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
    },
  );

  testWidgets('uses a light image-free authentication screen', (tester) async {
    final api = _FakeApiClient()..hasExistingSession = false;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    expect(
      Theme.of(tester.element(find.byType(Scaffold))).brightness,
      Brightness.light,
    );
    expect(_assetImage('3.jpg'), findsNothing);
    await tester.ensureVisible(find.text('Se connecter'));
    await tester.tap(find.text('Se connecter'));
    await tester.pumpAndSettle();

    expect(find.text('Connexion'), findsOneWidget);
    expect(_assetImage('3.jpg'), findsNothing);
  });

  testWidgets('requests a password reset from the login screen', (
    tester,
  ) async {
    final api = _FakeApiClient()..hasExistingSession = false;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Se connecter'));
    await tester.tap(find.text('Se connecter'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Mot de passe oublié ?'));
    await tester.tap(find.text('Mot de passe oublié ?'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'reader@example.test');
    await tester.tap(find.text('Envoyer le lien'));
    await tester.pumpAndSettle();

    expect(api.resetRequested, isTrue);
    expect(find.textContaining('un lien a été envoyé'), findsOneWidget);
  });

  testWidgets('updates the profile email after confirming current password', (
    tester,
  ) async {
    final api = _FakeApiClient();
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profil'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modifier mon e-mail ou mon mot de passe'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'new-reader@example.test',
    );
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'current-password',
    );
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();

    expect(api.updatedEmail, 'new-reader@example.test');
    expect(find.text('new-reader@example.test'), findsOneWidget);
  });

  testWidgets('requires at least eight characters at registration', (
    tester,
  ) async {
    final api = _FakeApiClient()..hasExistingSession = false;
    await tester.pumpWidget(_app(api));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField).at(0), 'Lecteur test');
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'reader@example.test',
    );
    await tester.enterText(find.byType(TextFormField).at(2), 'abc1234');
    await tester.ensureVisible(find.text('Créer mon compte'));
    await tester.tap(find.text('Créer mon compte'));
    await tester.pumpAndSettle();

    expect(find.text('Utilisez au moins 8 caractères.'), findsOneWidget);
    expect(api.registered, isFalse);
    expect(find.text('Votre prochaine lecture vous attend.'), findsNothing);
  });
}
