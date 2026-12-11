import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:app_links/app_links.dart';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:xml/xml.dart';

import 'api_client.dart';
import 'offline_book_cache.dart';

const _appBackground = Color(0xFFFAF8F3);
const _appSurface = Colors.white;
const _appSurfaceRaised = Colors.white;
const _appOutline = Color(0xFFE8E5DD);
const _appText = Color(0xFF28372D);
const _appMutedText = Color(0xFF647660);
const _appAccent = Color(0xFF304436);
const _bookCoverColor = Color(0xFF62745B);
const _brandLogoAsset = 'assets/brand/ebook-pro-logo.png';

void main() {
  runApp(const ApplicationLivre());
}

class ApplicationLivre extends StatelessWidget {
  const ApplicationLivre({
    super.key,
    this.apiClient,
    this.paymentLinkStream,
    this.bookCache,
  });

  final ApiClient? apiClient;
  final Stream<Uri>? paymentLinkStream;
  final BookCache? bookCache;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ebook Pro',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF9A5A1A),
          surface: _appBackground,
        ).copyWith(onSurface: _appText),
        scaffoldBackgroundColor: _appBackground,
        cardColor: _appSurface,
        dividerColor: _appOutline,
        appBarTheme: const AppBarTheme(
          backgroundColor: _appBackground,
          foregroundColor: _appText,
          elevation: 0,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: _appSurfaceRaised,
          hintStyle: const TextStyle(color: _appMutedText),
          labelStyle: const TextStyle(color: _appMutedText),
          prefixIconColor: _appMutedText,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: _appOutline),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: _appOutline),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: _appAccent, width: 1.4),
          ),
        ),
        useMaterial3: true,
        fontFamily: 'Roboto',
      ),
      home: HomePage(
        apiClient: apiClient,
        paymentLinkStream: paymentLinkStream,
        bookCache: bookCache,
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.apiClient,
    this.paymentLinkStream,
    this.bookCache,
  });

  final ApiClient? apiClient;
  final Stream<Uri>? paymentLinkStream;
  final BookCache? bookCache;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _searchController = TextEditingController();
  late final ApiClient _api;
  late final BookCache _bookCache;
  bool _ownsApi = false;
  String _searchText = '';
  List<Map<String, dynamic>> _catalogueCategories = [];
  int? _selectedCategoryId;
  String? _selectedFileType;
  int? _minimumPrice;
  int? _maximumPrice;
  String _catalogueSort = 'newest';
  int _selectedTab = 0;
  List<Book> _libraryBooks = [];
  bool _isLoadingLibrary = false;
  String? _libraryError;
  Map<String, dynamic>? _currentUser;
  bool _isRestoringSession = true;
  bool _isOfflineMode = false;
  List<Book>? _catalogueBooks;
  bool _isLoadingCatalogue = false;
  String? _catalogueError;
  String? _sessionError;
  StreamSubscription<Uri>? _paymentLinkSubscription;
  int? _pendingPaymentReturnOrderId;
  int _unreadNotificationCount = 0;
  bool _isHandlingPaymentReturn = false;
  bool _isBookPreviewOpen = false;
  AppLinks? _appLinks;
  final Set<int> _handledPaymentReturnOrderIds = {};
  final Set<int> _activePaymentSuccessBookIds = {};

  @override
  void initState() {
    super.initState();
    _api = widget.apiClient ?? ApiClient();
    _bookCache = widget.bookCache ?? OfflineBookCache();
    _ownsApi = widget.apiClient == null;
    final paymentLinks = widget.paymentLinkStream;
    if (paymentLinks == null) {
      _appLinks = AppLinks();
      _paymentLinkSubscription = _appLinks!.uriLinkStream.listen(
        _handlePaymentReturnLink,
        onError: (Object error, StackTrace stackTrace) {
          debugPrint('Impossible de recevoir le retour de paiement : $error');
        },
      );
      unawaited(_loadInitialPaymentReturnLink());
    } else {
      _paymentLinkSubscription = paymentLinks.listen(_handlePaymentReturnLink);
    }
    _restoreSession();
  }

  @override
  void dispose() {
    _paymentLinkSubscription?.cancel();
    _searchController.dispose();
    if (_ownsApi) _api.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isRestoringSession) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_currentUser == null) {
      return _AuthenticationPage(
        api: _api,
        initialRegister: true,
        onAuthenticated: _acceptAuthenticatedUser,
      );
    }

    final isAdmin = _currentUser?['role'] == 'admin';
    final isAuthor = _currentUser?['role'] == 'author';
    return Scaffold(
      backgroundColor: _appBackground,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: _selectedTab == 0
                ? _buildDiscoverPage()
                : _selectedTab == 1
                ? isAdmin
                      ? _buildAdminEntryPage()
                      : isAuthor
                      ? _buildAuthorEntryPage()
                      : _buildLibraryPage()
                : _buildProfilePage(),
          ),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        backgroundColor: _appSurface,
        indicatorColor: const Color(0xFFFFE6BF),
        selectedIndex: _selectedTab,
        onDestinationSelected: (index) => setState(() => _selectedTab = index),
        destinations: [
          NavigationDestination(
            icon: Icon(Icons.explore_outlined),
            selectedIcon: Icon(Icons.explore),
            label: 'Découvrir',
          ),
          NavigationDestination(
            icon: Icon(
              isAdmin
                  ? Icons.admin_panel_settings_outlined
                  : isAuthor
                  ? Icons.upload_file_outlined
                  : Icons.menu_book_outlined,
            ),
            selectedIcon: Icon(
              isAdmin
                  ? Icons.admin_panel_settings
                  : isAuthor
                  ? Icons.upload_file
                  : Icons.menu_book,
            ),
            label: isAdmin
                ? 'Administration'
                : isAuthor
                ? 'Mes livres'
                : 'Ma bibliothèque',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Profil',
          ),
        ],
      ),
    );
  }

  Widget _buildDiscoverPage() {
    final books = (_catalogueBooks ?? <Book>[])
        .where(
          (book) =>
              book.title.toLowerCase().contains(_searchText.toLowerCase()) ||
              book.author.toLowerCase().contains(_searchText.toLowerCase()),
        )
        .toList();
    final activeFilterCount =
        (_selectedCategoryId == null ? 0 : 1) +
        (_selectedFileType == null ? 0 : 1) +
        (_minimumPrice == null ? 0 : 1) +
        (_maximumPrice == null ? 0 : 1) +
        (_catalogueSort == 'newest' ? 0 : 1);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(),
          const SizedBox(height: 22),
          const Text(
            'Votre prochaine lecture vous attend.',
            style: TextStyle(
              fontSize: 26,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: _appText,
            ),
          ),
          const SizedBox(height: 18),
          _buildSearchField(),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _showCatalogueFilters,
                icon: const Icon(Icons.filter_list),
                label: Text(
                  activeFilterCount == 0
                      ? 'Filtres'
                      : 'Filtres ($activeFilterCount)',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _isLoadingCatalogue ? null : _loadCatalogue,
                icon: _isLoadingCatalogue
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_download_outlined),
                label: Text(
                  _catalogueBooks == null
                      ? 'Charger le catalogue en ligne'
                      : 'Actualiser le catalogue en ligne',
                ),
              ),
            ],
          ),
          if (_catalogueError != null) ...[
            const SizedBox(height: 8),
            Text(_catalogueError!, style: const TextStyle(color: Colors.red)),
          ],
          if (_catalogueBooks != null) ...[
            const SizedBox(height: 8),
            const Text(
              'Catalogue chargé depuis le serveur.',
              style: TextStyle(color: _appMutedText, fontSize: 13),
            ),
          ],
          const SizedBox(height: 20),
          _buildLibraryBanner(),
          const SizedBox(height: 28),
          _buildSectionTitle('Livres disponibles', 'En ligne'),
          const SizedBox(height: 14),
          if (_isLoadingCatalogue && _catalogueBooks == null)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ),
            )
          else if (books.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Text('Aucun livre en ligne ne correspond à la recherche.'),
            )
          else
            SizedBox(
              height: 245,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: books.length,
                separatorBuilder: (context, index) => const SizedBox(width: 14),
                itemBuilder: (context, index) => _BookCard(
                  book: books[index],
                  onTap: () => _showBookPreview(books[index]),
                ),
              ),
            ),
          const SizedBox(height: 22),
          const Text(
            'Après confirmation du paiement, le fichier original est disponible dans votre bibliothèque.',
            style: TextStyle(color: _appMutedText, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.asset(_brandLogoAsset, fit: BoxFit.cover),
        ),
        const SizedBox(width: 11),
        const Text(
          'Ebook Pro',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: _appText,
          ),
        ),
        const Spacer(),
        if (_currentUser == null)
          TextButton(
            onPressed: _openAuthentication,
            child: const Text('Connexion'),
          )
        else
          IconButton(
            tooltip: _currentUser?['displayName'] as String? ?? 'Mon compte',
            onPressed: () => setState(() => _selectedTab = 2),
            icon: const Icon(Icons.account_circle_outlined),
          ),
        if (_currentUser != null && _currentUser?['role'] != 'admin')
          IconButton(
            tooltip: 'Mes favoris',
            onPressed: _showFavorites,
            icon: const Icon(Icons.favorite_border),
          ),
        if (_currentUser != null)
          IconButton(
            tooltip: 'Notifications',
            onPressed: _showNotifications,
            icon: Badge(
              isLabelVisible: _unreadNotificationCount > 0,
              label: Text(
                _unreadNotificationCount > 99
                    ? '99+'
                    : '$_unreadNotificationCount',
              ),
              child: const Icon(Icons.notifications_none),
            ),
          ),
      ],
    );
  }

  Widget _buildSearchField() {
    return TextField(
      controller: _searchController,
      onChanged: (value) => setState(() => _searchText = value),
      onSubmitted: (_) => _loadCatalogue(),
      decoration: InputDecoration(
        hintText: 'Rechercher un livre ou un auteur',
        prefixIcon: const Icon(Icons.search),
        filled: true,
        fillColor: const Color(0xFFF5F8FC),
        contentPadding: const EdgeInsets.symmetric(vertical: 15),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: _appOutline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: _appOutline),
        ),
      ),
    );
  }

  Widget _buildLibraryBanner() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: Container(
        height: 192,
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF304436), Color(0xFF435A49), Color(0xFF5B6E5B)],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              right: 12,
              bottom: -24,
              child: Icon(
                Icons.auto_stories_outlined,
                size: 172,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text(
                    'La lecture vous accompagne.',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 21,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Retrouvez vos livres au même endroit.',
                    style: TextStyle(color: Color(0xFFE1E5DD), fontSize: 14),
                  ),
                  const SizedBox(height: 12),
                  TextButton.icon(
                    onPressed: () => setState(() => _selectedTab = 1),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      padding: EdgeInsets.zero,
                    ),
                    icon: const Icon(Icons.arrow_forward, size: 18),
                    label: const Text('Voir ma bibliothèque'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title, String action) {
    return Row(
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: _appText,
          ),
        ),
        const Spacer(),
        Text(
          action,
          style: const TextStyle(
            color: _appMutedText,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _buildLibraryPage() {
    if (_isLoadingLibrary) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_libraryError != null) {
      return _EmptyPage(
        icon: Icons.error_outline,
        title: 'Bibliothèque indisponible',
        message: _libraryError!,
        buttonLabel: 'Réessayer',
        onPressed: _loadLibrary,
      );
    }

    if (_libraryBooks.isNotEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 28),
        children: [
          const Text(
            'Votre bibliothèque',
            style: TextStyle(
              fontSize: 25,
              fontWeight: FontWeight.w700,
              color: _appText,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Retrouvez ici les livres que vous avez achetés.',
            style: TextStyle(color: _appMutedText, height: 1.4),
          ),
          if (_isOfflineMode) ...[
            const SizedBox(height: 8),
            const Text(
              'Mode hors connexion : seuls les livres déjà ouverts sur cet '
              'appareil sont disponibles.',
              style: TextStyle(color: _appMutedText, height: 1.4),
            ),
          ],
          const SizedBox(height: 18),
          for (final book in _libraryBooks) ...[
            Card(
              color: _appSurface,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                leading: _BookCover(book: book, width: 44, height: 58),
                title: Text(
                  book.title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(book.author),
                onTap: () => _openBookReader(book),
                trailing: const Icon(Icons.menu_book_outlined),
              ),
            ),
          ],
        ],
      );
    }

    return _EmptyPage(
      icon: Icons.menu_book_outlined,
      title: 'Votre bibliothèque',
      message: 'Les livres achetés apparaîtront ici.',
      buttonLabel: 'Découvrir les livres',
      onPressed: () => setState(() => _selectedTab = 0),
    );
  }

  Widget _buildProfilePage() {
    final user = _currentUser;
    if (user == null) {
      return _EmptyPage(
        icon: Icons.person_outline,
        title: 'Votre profil',
        message:
            _sessionError ??
            'Connectez-vous pour accéder à votre compte, déposer des livres '
                'ou gérer votre espace.',
        buttonLabel: 'Créer un compte ou se connecter',
        onPressed: _openAuthentication,
      );
    }

    final role = user['role'] as String? ?? 'reader';
    final actions = <Widget>[];
    if (role == 'author') {
      actions.add(
        ListTile(
          leading: const Icon(Icons.upload_file),
          title: const Text('Mes livres et dépôts'),
          onTap: () => setState(() => _selectedTab = 1),
        ),
      );
    }
    if (role == 'admin') {
      actions.add(
        ListTile(
          leading: const Icon(Icons.admin_panel_settings),
          title: const Text('Administration et modération'),
          onTap: () => setState(() => _selectedTab = 1),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Icon(Icons.account_circle_outlined, size: 60),
        const SizedBox(height: 12),
        Text(
          user['displayName'] as String? ?? 'Mon profil',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
        ),
        Text(user['email'] as String? ?? '', textAlign: TextAlign.center),
        const SizedBox(height: 8),
        Center(child: Chip(label: Text(_roleLabel(role)))),
        ListTile(
          leading: const Icon(Icons.manage_accounts_outlined),
          title: const Text('Modifier mon e-mail ou mon mot de passe'),
          onTap: _editProfile,
        ),
        if (_sessionError != null)
          ListTile(
            leading: const Icon(Icons.warning_amber, color: Colors.orange),
            title: Text(_sessionError!),
          ),
        ...actions,
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _logout,
          icon: const Icon(Icons.logout),
          label: const Text('Se déconnecter'),
        ),
      ],
    );
  }

  Widget _buildAuthorEntryPage() {
    return _AuthorPage(api: _api);
  }

  Widget _buildAdminEntryPage() {
    return _AdminPage(api: _api);
  }

  Future<void> _restoreSession() async {
    try {
      if (await _api.readToken() == null) {
        if (mounted) setState(() => _isRestoringSession = false);
        await _loadCatalogue();
        return;
      }
      final result = await _api.currentUser();
      if (!mounted) return;
      final user = Map<String, dynamic>.from(result['user'] as Map);
      await _saveOfflineProfile(user);
      setState(() {
        _currentUser = user;
        _selectedTab = user['role'] == 'admin' ? 1 : 0;
        _sessionError = null;
        _isOfflineMode = false;
        _isRestoringSession = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.statusCode == 401) await _api.logout();
      if (error.statusCode != 401 &&
          await _restoreOfflineSession(error.message)) {
        return;
      }
      setState(() {
        _sessionError = error.message;
        _isRestoringSession = false;
      });
      await _loadCatalogue();
      return;
    } catch (error) {
      if (!mounted) return;
      if (await _restoreOfflineSession(error.toString())) return;
      setState(() {
        _sessionError = 'Session indisponible : $error';
        _isRestoringSession = false;
      });
      await _loadCatalogue();
      return;
    }
    await _loadCatalogue();
    if (_currentUser?['role'] != 'admin') await _loadLibrary();
    unawaited(_refreshNotificationCount());
    unawaited(_processPaymentReturn());
  }

  Future<void> _acceptAuthenticatedUser(Map<String, dynamic> user) async {
    if (!mounted) return;
    await _saveOfflineProfile(user);
    final isAdmin = user['role'] == 'admin';
    setState(() {
      _currentUser = user;
      _sessionError = null;
      _isOfflineMode = false;
      _selectedTab = isAdmin ? 1 : 0;
    });
    await _loadCatalogue();
    if (!isAdmin) await _loadLibrary();
    unawaited(_refreshNotificationCount());
    unawaited(_processPaymentReturn());
  }

  Future<void> _saveOfflineProfile(Map<String, dynamic> user) async {
    try {
      await _bookCache.saveProfile(user);
    } catch (error) {
      debugPrint('Impossible d’enregistrer le profil hors ligne : $error');
    }
  }

  Future<bool> _restoreOfflineSession(String reason) async {
    try {
      final user = await _bookCache.readProfile();
      final userId = _userIdOf(user);
      if (user == null || userId == null) return false;
      final books = await _bookCache.cachedBooks(userId);
      if (!mounted) return false;
      setState(() {
        _currentUser = user;
        _libraryBooks = books.map(Book.fromApi).toList();
        _libraryError = null;
        _sessionError = reason;
        _isOfflineMode = true;
        _selectedTab = 1;
        _isRestoringSession = false;
      });
      return true;
    } catch (error) {
      debugPrint('Impossible de restaurer la bibliothèque hors ligne : $error');
      return false;
    }
  }

  int? get _currentUserId => _userIdOf(_currentUser);

  int? _userIdOf(Map<String, dynamic>? user) {
    final id = user?['id'];
    if (id is num && id > 0) return id.toInt();
    return int.tryParse(id?.toString() ?? '');
  }

  Future<void> _loadInitialPaymentReturnLink() async {
    final link = await _appLinks!.getInitialLink();
    if (link != null) _handlePaymentReturnLink(link);
  }

  void _handlePaymentReturnLink(Uri link) {
    if (link.scheme != 'ebookpro' || link.host != 'payment-return') return;
    final orderId = int.tryParse(link.queryParameters['orderId'] ?? '');
    if (orderId == null || orderId <= 0) return;
    if (_handledPaymentReturnOrderIds.contains(orderId)) return;
    _pendingPaymentReturnOrderId = orderId;
    unawaited(_processPaymentReturn());
  }

  Future<void> _processPaymentReturn() async {
    final orderId = _pendingPaymentReturnOrderId;
    if (_isRestoringSession ||
        _currentUser == null ||
        orderId == null ||
        _isHandlingPaymentReturn ||
        _handledPaymentReturnOrderIds.contains(orderId)) {
      return;
    }

    _isHandlingPaymentReturn = true;
    _pendingPaymentReturnOrderId = null;
    _handledPaymentReturnOrderIds.add(orderId);
    try {
      var paid = false;
      Map<String, dynamic>? verification;
      for (var attempt = 0; attempt < 12; attempt++) {
        verification = await _api.verifyPayment(orderId);
        if (verification['paid'] == true) {
          paid = true;
          break;
        }
        if (verification['paid'] != false) {
          throw const ApiException(
            'Le serveur n’a pas retourné un statut de paiement valide.',
          );
        }
        if (attempt < 11) {
          await Future<void>.delayed(const Duration(seconds: 4));
        }
      }

      if (!mounted) return;
      if (!paid) {
        if (_isBookPreviewOpen) return;
        _handledPaymentReturnOrderIds.remove(orderId);
        _pendingPaymentReturnOrderId = orderId;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Le paiement n’est pas encore confirmé. Aucun livre ne sera '
              'débloqué avant sa confirmation.',
            ),
            action: SnackBarAction(
              label: 'Réessayer',
              onPressed: () => unawaited(_processPaymentReturn()),
            ),
          ),
        );
        return;
      }

      final bookId = verification?['bookId'];
      if (bookId is! num || bookId <= 0) {
        throw const ApiException(
          'Paiement confirmé, mais le livre associé est introuvable.',
        );
      }
      final purchases = await _api.purchasedBooks();
      final books = purchases.map(Book.fromApi).toList();
      if (!mounted) return;
      setState(() {
        _libraryBooks = books;
        _libraryError = null;
        _selectedTab = 0;
      });
      Book? purchasedBook;
      for (final book in books) {
        if (book.id == bookId.toInt()) {
          purchasedBook = book;
          break;
        }
      }
      if (purchasedBook == null) {
        throw const ApiException(
          'Le paiement est confirmé, mais le livre n’apparaît pas encore '
          'dans votre bibliothèque. Réessayez dans quelques instants.',
        );
      }
      if (_isBookPreviewOpen) {
        Navigator.of(context).pop();
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await _showPaymentSuccess(purchasedBook);
    } on ApiException catch (error) {
      if (mounted) {
        _handledPaymentReturnOrderIds.remove(orderId);
        _pendingPaymentReturnOrderId = orderId;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.message),
            action: SnackBarAction(
              label: 'Réessayer',
              onPressed: () => unawaited(_processPaymentReturn()),
            ),
          ),
        );
      }
    } finally {
      _isHandlingPaymentReturn = false;
    }
  }

  Future<void> _openAuthentication() async {
    final user = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (context) =>
            _AuthenticationPage(api: _api, initialRegister: false),
      ),
    );
    if (!mounted || user == null) return;
    await _acceptAuthenticatedUser(user);
  }

  Future<void> _logout() async {
    await _api.logout();
    if (!mounted) return;
    setState(() {
      _currentUser = null;
      _catalogueBooks = null;
      _libraryBooks = [];
      _unreadNotificationCount = 0;
      _isOfflineMode = false;
      _selectedTab = 0;
    });
  }

  Future<void> _refreshNotificationCount() async {
    if (_currentUser == null || _isOfflineMode) return;
    try {
      final result = await _api.notifications();
      final count = result['unreadCount'];
      if (count is! num || count < 0) {
        throw const ApiException('Le nombre de notifications est invalide.');
      }
      if (mounted) setState(() => _unreadNotificationCount = count.toInt());
    } on ApiException catch (error) {
      debugPrint('Impossible de charger les notifications : ${error.message}');
    }
  }

  Future<void> _showNotifications() async {
    try {
      final result = await _api.notifications();
      final rawNotifications = result['notifications'];
      if (rawNotifications is! List) {
        throw const ApiException('La liste de notifications est invalide.');
      }
      final notifications = rawNotifications
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      final count = result['unreadCount'];
      if (count is! num || count < 0) {
        throw const ApiException('Le nombre de notifications est invalide.');
      }
      if (!mounted) return;
      setState(() => _unreadNotificationCount = count.toInt());
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => _NotificationsSheet(
          api: _api,
          notifications: notifications,
          onMarkedRead: () {
            if (mounted && _unreadNotificationCount > 0) {
              setState(() => _unreadNotificationCount--);
            }
          },
          onMarkedAllRead: () {
            if (mounted) setState(() => _unreadNotificationCount = 0);
          },
        ),
      );
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Future<void> _showFavorites() async {
    try {
      final books = (await _api.favorites()).map(Book.fromApi).toList();
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => _FavoritesSheet(
          api: _api,
          books: books,
          onOpen: (book) {
            Navigator.of(context).pop();
            Future<void>.delayed(const Duration(milliseconds: 150), () {
              if (mounted) _showBookPreview(book);
            });
          },
        ),
      );
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  String _roleLabel(String role) => switch (role) {
    'author' => 'Auteur',
    'admin' => 'Administrateur',
    _ => 'Lecteur',
  };

  Future<void> _loadCatalogue() async {
    setState(() {
      _isLoadingCatalogue = true;
      _catalogueError = null;
    });
    try {
      final results = await Future.wait([
        _api.books(
          search: _searchController.text.trim(),
          categoryId: _selectedCategoryId,
          fileType: _selectedFileType,
          minPrice: _minimumPrice,
          maxPrice: _maximumPrice,
          sort: _catalogueSort,
        ),
        _api.categories(),
      ]);
      if (!mounted) return;
      setState(() {
        _catalogueBooks = results[0].map(Book.fromApi).toList();
        _catalogueCategories = results[1];
        _isLoadingCatalogue = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _catalogueError = error.message;
        _isLoadingCatalogue = false;
      });
    }
  }

  Future<void> _showCatalogueFilters() async {
    if (_catalogueCategories.isEmpty) {
      try {
        final categories = await _api.categories();
        if (!mounted) return;
        setState(() {
          _catalogueCategories = categories;
          _catalogueError = null;
        });
      } on ApiException catch (error) {
        if (!mounted) return;
        setState(() => _catalogueError = error.message);
        return;
      }
    }
    final filters = await showModalBottomSheet<_CatalogueFilters>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _CatalogueFiltersSheet(
        categories: _catalogueCategories,
        categoryId: _selectedCategoryId,
        fileType: _selectedFileType,
        minimumPrice: _minimumPrice,
        maximumPrice: _maximumPrice,
        sort: _catalogueSort,
      ),
    );
    if (filters == null || !mounted) return;
    setState(() {
      _selectedCategoryId = filters.categoryId;
      _selectedFileType = filters.fileType;
      _minimumPrice = filters.minimumPrice;
      _maximumPrice = filters.maximumPrice;
      _catalogueSort = filters.sort;
    });
    await _loadCatalogue();
  }

  Future<void> _showPaymentSuccess(Book book) async {
    if (!mounted) return;
    final bookId = book.id;
    if (bookId != null && !_activePaymentSuccessBookIds.add(bookId)) return;
    try {
      setState(() => _selectedTab = 0);
      await _loadLibrary();
      if (!mounted) return;

      final openBook = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Paiement réussi'),
          content: Text(
            'Votre achat de « ${book.title} » est confirmé. '
            'Appuyez sur OK pour accéder à votre livre.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('OK'),
            ),
          ],
        ),
      );

      if (mounted && openBook == true) {
        await _openBookReader(book);
      }
    } finally {
      if (bookId != null) _activePaymentSuccessBookIds.remove(bookId);
    }
  }

  void _showBookPreview(Book book) {
    _isBookPreviewOpen = true;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => SingleChildScrollView(
          child: _BookPreviewSheet(
            api: _api,
            book: book,
            onPaymentSucceeded: _showPaymentSuccess,
          ),
        ),
      ).whenComplete(() => _isBookPreviewOpen = false),
    );
  }

  Future<void> _openBookReader(Book book) async {
    final userId = _currentUserId;
    if (book.id == null || userId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Impossible d’identifier votre compte ou ce livre.'),
        ),
      );
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => _BookReaderPage(
          api: _api,
          bookCache: _bookCache,
          book: book,
          userId: userId,
        ),
      ),
    );
  }

  Future<void> _loadLibrary() async {
    if (_currentUser == null || _currentUser?['role'] == 'admin') {
      if (mounted) {
        setState(() {
          _libraryBooks = [];
          _isLoadingLibrary = false;
          _libraryError = null;
        });
      }
      return;
    }
    setState(() {
      _isLoadingLibrary = true;
      _libraryError = null;
    });

    try {
      final result = await _api.purchasedBooks();
      if (!mounted) return;
      setState(() {
        _libraryBooks = result.map(Book.fromApi).toList();
        _isLoadingLibrary = false;
        _isOfflineMode = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      final userId = _currentUserId;
      var cachedBooks = <Map<String, dynamic>>[];
      String? cacheError;
      try {
        if (userId != null) cachedBooks = await _bookCache.cachedBooks(userId);
      } catch (error) {
        cacheError = error.toString();
        debugPrint('Impossible de lire la bibliothèque hors ligne : $error');
      }
      if (!mounted) return;
      setState(() {
        _libraryBooks = cachedBooks.map(Book.fromApi).toList();
        _libraryError = cachedBooks.isEmpty
            ? cacheError == null
                  ? error.message
                  : '${error.message} Cache local : $cacheError'
            : null;
        _isLoadingLibrary = false;
        _isOfflineMode = cachedBooks.isNotEmpty;
      });
    }
  }

  Future<void> _editProfile() async {
    final user = _currentUser;
    if (user == null) return;
    final updatedUser = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) =>
          _EditProfileSheet(api: _api, email: user['email'] as String? ?? ''),
    );
    if (!mounted || updatedUser == null) return;
    await _saveOfflineProfile(updatedUser);
    if (!mounted) return;
    setState(() => _currentUser = updatedUser);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Votre profil a été mis à jour.')),
    );
  }
}

class _BookPreviewSheet extends StatefulWidget {
  const _BookPreviewSheet({
    required this.api,
    required this.book,
    required this.onPaymentSucceeded,
  });

  final ApiClient api;
  final Book book;
  final Future<void> Function(Book book) onPaymentSucceeded;

  @override
  State<_BookPreviewSheet> createState() => _BookPreviewSheetState();
}

class _BookPreviewSheetState extends State<_BookPreviewSheet>
    with WidgetsBindingObserver {
  final _reviewTextController = TextEditingController();
  List<Map<String, dynamic>> _reviews = [];
  bool _isLoadingReviews = true;
  bool _canReview = false;
  bool _isSavingReview = false;
  bool _isFavorite = false;
  bool _isLoadingFavorite = true;
  bool _isTogglingFavorite = false;
  int _selectedRating = 5;
  String? _reviewError;
  String? _favoriteError;
  int? _orderId;
  String? _paymentUrl;
  String? _paymentEnvironment;
  String? _error;
  bool _isBusy = false;
  bool _isCheckingPayment = false;
  bool _paymentSuccessHandled = false;
  Timer? _paymentPollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadReviews());
    unawaited(_loadFavoriteState());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _paymentPollTimer?.cancel();
    _reviewTextController.dispose();
    super.dispose();
  }

  Future<void> _loadReviews() async {
    final bookId = widget.book.id;
    if (bookId == null) return;
    try {
      final result = await widget.api.bookReviews(bookId);
      final rawReviews = result['reviews'];
      if (rawReviews is! List) {
        throw const ApiException('La liste des avis est invalide.');
      }
      final reviews = rawReviews
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      final myReview = result['myReview'];
      if (myReview != null && myReview is! Map) {
        throw const ApiException('Votre avis reçu est invalide.');
      }
      if (!mounted) return;
      setState(() {
        _reviews = reviews;
        _canReview = result['canReview'] == true;
        if (myReview is Map) {
          final rating = myReview['rating'];
          if (rating is num && rating >= 1 && rating <= 5) {
            _selectedRating = rating.toInt();
          }
          _reviewTextController.text = myReview['review_text'] as String? ?? '';
        }
        _isLoadingReviews = false;
        _reviewError = null;
      });
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _reviewError = error.message;
          _isLoadingReviews = false;
        });
      }
    }
  }

  Future<void> _loadFavoriteState() async {
    final bookId = widget.book.id;
    if (bookId == null) return;
    try {
      final favorites = await widget.api.favorites();
      if (!mounted) return;
      setState(() {
        _isFavorite = favorites.any(
          (favorite) => (favorite['id'] as num?)?.toInt() == bookId,
        );
        _isLoadingFavorite = false;
        _favoriteError = null;
      });
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _favoriteError = error.message;
          _isLoadingFavorite = false;
        });
      }
    }
  }

  Future<void> _toggleFavorite() async {
    final bookId = widget.book.id;
    if (bookId == null || _isTogglingFavorite) return;
    setState(() {
      _isTogglingFavorite = true;
      _favoriteError = null;
    });
    try {
      if (_isFavorite) {
        await widget.api.removeFavorite(bookId);
      } else {
        await widget.api.addFavorite(bookId);
      }
      if (!mounted) return;
      setState(() {
        _isFavorite = !_isFavorite;
        _isTogglingFavorite = false;
      });
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _favoriteError = error.message;
          _isTogglingFavorite = false;
        });
      }
    }
  }

  Future<void> _submitReview() async {
    final bookId = widget.book.id;
    if (bookId == null || !_canReview || _isSavingReview) return;
    setState(() {
      _isSavingReview = true;
      _reviewError = null;
    });
    try {
      await widget.api.submitBookReview(
        bookId: bookId,
        rating: _selectedRating,
        reviewText: _reviewTextController.text.trim(),
      );
      await _loadReviews();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Votre avis a été enregistré.')),
        );
      }
    } on ApiException catch (error) {
      if (mounted) setState(() => _reviewError = error.message);
    } finally {
      if (mounted) setState(() => _isSavingReview = false);
    }
  }

  Widget _buildReviews() {
    final averageRating = _reviews.isEmpty
        ? 0.0
        : _reviews
                  .map((review) => (review['rating'] as num?)?.toDouble() ?? 0)
                  .reduce((first, second) => first + second) /
              _reviews.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(Icons.star, color: Color(0xFFE6A23C)),
            const SizedBox(width: 6),
            Text(
              _reviews.isEmpty
                  ? 'Aucun avis'
                  : '${averageRating.toStringAsFixed(1)} / 5 · '
                        '${_reviews.length} avis',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        if (_isLoadingReviews)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: LinearProgressIndicator(),
          )
        else ...[
          for (final review in _reviews)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.account_circle_outlined),
              title: Text(
                '${review['reviewer_name'] ?? 'Lecteur'} · '
                '${review['rating'] ?? 0}/5',
              ),
              subtitle: Text(review['review_text'] as String? ?? ''),
            ),
          if (_canReview) ...[
            const SizedBox(height: 8),
            DropdownButtonFormField<int>(
              initialValue: _selectedRating,
              decoration: const InputDecoration(labelText: 'Votre note'),
              items: [
                for (var rating = 5; rating >= 1; rating--)
                  DropdownMenuItem(value: rating, child: Text('$rating / 5')),
              ],
              onChanged: _isSavingReview
                  ? null
                  : (value) {
                      if (value != null) {
                        setState(() => _selectedRating = value);
                      }
                    },
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _reviewTextController,
              maxLength: 1000,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Votre commentaire (facultatif)',
                border: OutlineInputBorder(),
              ),
            ),
            FilledButton(
              onPressed: _isSavingReview ? null : _submitReview,
              child: Text(
                _isSavingReview ? 'Enregistrement...' : 'Enregistrer mon avis',
              ),
            ),
          ] else
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Seuls les lecteurs ayant acheté ce livre peuvent laisser un avis.',
                style: TextStyle(color: _appMutedText, fontSize: 13),
              ),
            ),
        ],
        if (_reviewError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _reviewError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _orderId != null) {
      unawaited(_verifyPayment());
    }
  }

  Future<void> _payOrVerify() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      if (_orderId != null) {
        final paid = await _verifyPayment();
        if (!paid && mounted && _error == null) {
          setState(() {
            _error =
                'Paiement non confirmé. Terminez le paiement, puis réessayez.';
          });
        }
      } else {
        final result = await widget.api.createPaymentCheckout(widget.book.id!);
        if (result['alreadyPaid'] == true) {
          await _completePayment();
        } else {
          final orderId = result['orderId'];
          final paymentUrl = result['paymentUrl'];
          if (orderId is! num || paymentUrl is! String) {
            throw const ApiException(
              'Le serveur n’a pas fourni le lien de paiement.',
            );
          }
          final uri = Uri.tryParse(paymentUrl);
          if (uri == null || uri.scheme != 'https') {
            throw const ApiException(
              'Le lien de paiement SasPay est invalide.',
            );
          }
          setState(() {
            _orderId = orderId.toInt();
            _paymentUrl = paymentUrl;
            _paymentEnvironment = result['environment'] as String?;
          });
          final launched = await launchUrl(
            uri,
            mode: LaunchMode.externalApplication,
          );
          if (!launched) {
            setState(() {
              _error = 'Impossible d’ouvrir la page de paiement. Réessayez.';
            });
          } else {
            _startPaymentPolling();
          }
        }
      }
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) setState(() => _error = 'Opération impossible : $error');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<bool> _verifyPayment() async {
    final orderId = _orderId;
    if (orderId == null || _isCheckingPayment || _paymentSuccessHandled) {
      return false;
    }

    _isCheckingPayment = true;
    try {
      final result = await widget.api.verifyPayment(orderId);
      if (result['paid'] == true) {
        await _completePayment();
        return true;
      }
      if (result['paid'] != false) {
        throw const ApiException(
          'Le serveur n’a pas retourné un statut de paiement valide.',
        );
      }
      return false;
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
      return false;
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Vérification du paiement impossible : $error');
      }
      return false;
    } finally {
      _isCheckingPayment = false;
    }
  }

  void _startPaymentPolling() {
    _paymentPollTimer?.cancel();
    final expiresAt = DateTime.now().add(const Duration(minutes: 2));
    _paymentPollTimer = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (!mounted || DateTime.now().isAfter(expiresAt)) {
        timer.cancel();
        if (mounted && !_paymentSuccessHandled) {
          setState(() {
            _error =
                'Le paiement est toujours en attente. Revenez ici et '
                'appuyez sur « Vérifier mon paiement ».';
          });
        }
        return;
      }
      unawaited(_verifyPayment());
    });
  }

  Future<void> _completePayment() async {
    if (_paymentSuccessHandled || !mounted) return;
    _paymentSuccessHandled = true;
    _paymentPollTimer?.cancel();
    Navigator.of(context).pop();
    await widget.onPaymentSucceeded(widget.book);
  }

  Future<void> _reopenPayment() async {
    final paymentUrl = _paymentUrl;
    if (paymentUrl == null) return;
    final launched = await launchUrl(
      Uri.parse(paymentUrl),
      mode: LaunchMode.externalApplication,
    );
    if (!launched && mounted) {
      setState(() => _error = 'Impossible d’ouvrir la page de paiement.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  book.title,
                  style: const TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: _isFavorite
                    ? 'Retirer des favoris'
                    : 'Ajouter aux favoris',
                onPressed: _isLoadingFavorite || _isTogglingFavorite
                    ? null
                    : _toggleFavorite,
                icon: _isTogglingFavorite
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        _isFavorite ? Icons.favorite : Icons.favorite_border,
                        color: _isFavorite ? Colors.redAccent : null,
                      ),
              ),
            ],
          ),
          if (_favoriteError != null)
            Text(
              _favoriteError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 6),
          Text('Par ${book.author}'),
          const SizedBox(height: 18),
          const Text(
            'Après confirmation du paiement, le livre sera lisible dans '
            'l’application. Une copie chiffrée pourra être conservée sur cet appareil.',
          ),
          if (book.id != null) ...[
            const SizedBox(height: 12),
            Text(
              'Prix : ${book.price} ${book.currency}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              _paymentEnvironment == 'live'
                  ? 'SasPay en production : ce paiement débitera de l’argent réel.'
                  : _paymentEnvironment == 'sandbox'
                  ? 'SasPay sandbox : aucun débit réel.'
                  : 'Le paiement est confirmé par le serveur avant l’accès au livre.',
              style: TextStyle(
                color: _paymentEnvironment == 'live'
                    ? Colors.deepOrange
                    : _appMutedText,
                fontSize: 12,
              ),
            ),
          ],
          const SizedBox(height: 16),
          const Text(
            'Avis des lecteurs',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          _buildReviews(),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _isBusy ? null : _payOrVerify,
              icon: _isBusy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.payment),
              label: Text(
                _isBusy
                    ? 'Vérification...'
                    : _orderId == null
                    ? 'Payer avec SasPay'
                    : 'Vérifier mon paiement',
              ),
            ),
          ),
          if (_orderId != null) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: _reopenPayment,
                child: const Text('Rouvrir la page de paiement'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BookReaderPage extends StatefulWidget {
  const _BookReaderPage({
    required this.api,
    required this.bookCache,
    required this.book,
    required this.userId,
  });

  final ApiClient api;
  final BookCache bookCache;
  final Book book;
  final int userId;

  @override
  State<_BookReaderPage> createState() => _BookReaderPageState();
}

class _BookReaderPageState extends State<_BookReaderPage> {
  final PdfViewerController _pdfController = PdfViewerController();
  final FlutterTts _speech = FlutterTts();
  final ScrollController _docxScrollController = ScrollController();
  Future<void> _stateSaveTail = Future<void>.value();
  Future<void> _progressSyncTail = Future<void>.value();
  Timer? _progressSyncTimer;
  Uint8List? _documentBytes;
  List<String> _paragraphs = [];
  List<Map<String, dynamic>> _highlights = [];
  bool _isLoading = true;
  bool _isCached = false;
  bool _isSpeaking = false;
  String? _error;
  String? _cacheWarning;
  String? _progressSyncWarning;
  double _fontSize = 18;
  double _brightness = 0;
  double _speechVolume = 1;
  double _savedDocxOffset = 0;
  int _savedDocxParagraph = 0;
  int _savedPdfPage = 1;
  int _speechGeneration = 0;
  int _speechPosition = 0;
  String _speechGender = 'female';
  List<Map<String, dynamic>> _frenchVoices = [];
  bool _frenchVoicesLoaded = false;
  String? _speechVoiceNotice;
  _DocxSelection? _docxSelection;
  bool _hasPdfSelection = false;

  bool get _isDocx =>
      widget.book.fileType?.toLowerCase().contains('docx') ?? false;

  static const _highlightColors = <(String, int)>[
    ('Rouge', 0xFFE53935),
    ('Jaune', 0xFFFDD835),
    ('Violet', 0xFF8E44AD),
    ('Vert', 0xFF43A047),
    ('Marron', 0xFF795548),
    ('Bleu', 0xFF1E88E5),
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_loadDocument());
  }

  @override
  void dispose() {
    _speechGeneration++;
    _progressSyncTimer?.cancel();
    if (_documentBytes != null) unawaited(_syncReaderProgress());
    if (_isSpeaking) unawaited(_speech.stop());
    _docxScrollController.dispose();
    super.dispose();
  }

  Future<void> _loadDocument() async {
    setState(() {
      _isLoading = true;
      _error = null;
      _cacheWarning = null;
      _progressSyncWarning = null;
    });
    try {
      Map<String, dynamic>? readerState;
      try {
        readerState = await widget.bookCache.readReaderState(
          userId: widget.userId,
          bookId: widget.book.id!,
        );
      } catch (error) {
        debugPrint('Impossible de lire les repères du livre : $error');
        _cacheWarning =
            'Les repères de lecture n’ont pas pu être restaurés : $error';
      }
      try {
        final cloudProgress = await widget.api.readerProgress(widget.book.id!);
        readerState = _mergeReaderProgress(readerState, cloudProgress);
      } on ApiException catch (error) {
        debugPrint(
          'Impossible de synchroniser la progression : ${error.message}',
        );
        _progressSyncWarning = 'Progression en ligne indisponible ; la position locale est conservée.';
      }
      _restoreReaderState(readerState);
      var bytes = await widget.bookCache.readBook(
        userId: widget.userId,
        bookId: widget.book.id!,
      );
      var isAvailableOffline = bytes != null;
      if (bytes == null) {
        final response = await widget.api.readPurchasedFile(widget.book.id!);
        bytes = response.bodyBytes;
        if (bytes.isEmpty) {
          throw const ApiException('Le serveur a fourni un livre vide.');
        }
        if (widget.bookCache.isSupported) {
          try {
            await widget.bookCache.cacheBook(
              userId: widget.userId,
              bookId: widget.book.id!,
              metadata: widget.book.toCacheMap(),
              contents: bytes,
            );
            isAvailableOffline = true;
          } catch (error) {
            _cacheWarning =
                'Le livre est ouvert, mais sa copie hors connexion n’a pas '
                'pu être protégée sur cet appareil : $error';
          }
        } else {
          _cacheWarning = 'La lecture hors connexion n’est pas disponible dans ce navigateur.';
        }
      }

      final paragraphs = _isDocx ? _extractDocxParagraphs(bytes) : <String>[];
      if (!mounted) return;
      setState(() {
        _documentBytes = bytes;
        _paragraphs = paragraphs;
        _isCached = isAvailableOffline;
        _isLoading = false;
      });
      if (_isDocx && _savedDocxOffset > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_docxScrollController.hasClients) return;
          final position = _docxScrollController.position;
          _docxScrollController.jumpTo(
            _savedDocxOffset.clamp(0, position.maxScrollExtent),
          );
        });
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Impossible d’ouvrir ce livre : $error';
        _isLoading = false;
      });
    }
  }

  List<String> _extractDocxParagraphs(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final documentFile = archive.findFile('word/document.xml');
    if (documentFile == null) {
      throw const FormatException('Le document DOCX ne contient pas de texte.');
    }
    final document = XmlDocument.parse(utf8.decode(documentFile.content));
    final paragraphs = document.descendants
        .whereType<XmlElement>()
        .where((element) => element.name.local == 'p')
        .map(
          (paragraph) => paragraph.descendants
              .whereType<XmlElement>()
              .where((element) => element.name.local == 't')
              .map((element) => element.innerText)
              .join(),
        )
        .where((text) => text.trim().isNotEmpty)
        .toList();
    if (paragraphs.isEmpty) {
      throw const FormatException('Ce document DOCX ne contient aucun texte.');
    }
    return paragraphs;
  }

  void _restoreReaderState(Map<String, dynamic>? state) {
    if (state == null) return;
    final marks = state['highlights'];
    if (marks is List) {
      _highlights = marks
          .whereType<Map>()
          .map((mark) => Map<String, dynamic>.from(mark))
          .where((mark) => mark['format'] == 'docx' || mark['format'] == 'pdf')
          .toList();
    }
    _savedPdfPage = (state['pdfPage'] as num?)?.toInt() ?? 1;
    _savedDocxOffset = (state['docxOffset'] as num?)?.toDouble() ?? 0;
    _savedDocxParagraph = (state['docxParagraph'] as num?)?.toInt() ?? 0;
    _speechPosition = (state['speechPosition'] as num?)?.toInt() ?? 0;
    final savedGender = state['speechGender'];
    if (savedGender == 'male' || savedGender == 'female') {
      _speechGender = savedGender as String;
    }
    _speechVolume = ((state['speechVolume'] as num?)?.toDouble() ?? 1)
        .clamp(0, 1)
        .toDouble();
  }

  Map<String, dynamic>? _mergeReaderProgress(
    Map<String, dynamic>? localState,
    Map<String, dynamic>? cloudProgress,
  ) {
    if (cloudProgress == null) return localState;
    final localUpdatedAt = DateTime.tryParse(
      localState?['progressUpdatedAt']?.toString() ?? '',
    );
    final cloudUpdatedAt = DateTime.tryParse(
      cloudProgress['updated_at']?.toString() ?? '',
    );
    if (localUpdatedAt != null &&
        cloudUpdatedAt != null &&
        localUpdatedAt.isAfter(cloudUpdatedAt)) {
      return localState;
    }
    return {
      ...?localState,
      'pdfPage': _numericValue(cloudProgress['pdf_page']).toInt(),
      'docxOffset': _numericValue(cloudProgress['docx_offset']).toDouble(),
      'docxParagraph': _numericValue(cloudProgress['docx_paragraph']).toInt(),
      if (cloudUpdatedAt != null)
        'progressUpdatedAt': cloudUpdatedAt.toUtc().toIso8601String(),
    };
  }

  Future<void> _persistReaderState() {
    final snapshot = <String, Object?>{
      'highlights': _highlights,
      'pdfPage': _savedPdfPage,
      'docxOffset': _savedDocxOffset,
      'docxParagraph': _savedDocxParagraph,
      'progressUpdatedAt': DateTime.now().toUtc().toIso8601String(),
      'speechPosition': _speechPosition,
      'speechGender': _speechGender,
      'speechVolume': _speechVolume,
    };
    final nextSave = _stateSaveTail
        .catchError((_) {})
        .then(
          (_) => widget.bookCache.saveReaderState(
            userId: widget.userId,
            bookId: widget.book.id!,
            state: snapshot,
          ),
        );
    _stateSaveTail = nextSave;
    _scheduleProgressSync();
    return nextSave.catchError((Object error, StackTrace stackTrace) {
      debugPrint('Impossible d’enregistrer les repères de lecture : $error');
      if (mounted) {
        setState(() {
          _cacheWarning =
              'Les repères de lecture n’ont pas pu être enregistrés : $error';
        });
      }
    });
  }

  void _scheduleProgressSync() {
    _progressSyncTimer?.cancel();
    _progressSyncTimer = Timer(const Duration(milliseconds: 700), () {
      final nextSync = _progressSyncTail
          .catchError((_) {})
          .then((_) => _syncReaderProgress());
      _progressSyncTail = nextSync;
    });
  }

  Future<void> _syncReaderProgress() async {
    final bookId = widget.book.id;
    if (bookId == null) return;
    try {
      await widget.api.saveReaderProgress(
        bookId: bookId,
        pdfPage: _savedPdfPage,
        docxOffset: _savedDocxOffset,
        docxParagraph: _savedDocxParagraph,
      );
      if (mounted && _progressSyncWarning != null) {
        setState(() => _progressSyncWarning = null);
      }
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _progressSyncWarning =
              'Progression conservée sur cet appareil, mais non synchronisée : '
              '${error.message}';
        });
      } else {
        debugPrint(
          'Impossible de synchroniser la progression : ${error.message}',
        );
      }
    }
  }

  void _onDocxSelectionChanged(int paragraphIndex, TextSelection selection) {
    if (!selection.isValid || selection.isCollapsed) {
      setState(() => _docxSelection = null);
      return;
    }
    setState(() {
      _docxSelection = _DocxSelection(
        paragraphIndex,
        selection.start,
        selection.end,
      );
    });
  }

  void _onPdfSelectionChanged(PdfTextSelection selection) {
    if (!mounted) return;
    setState(() => _hasPdfSelection = selection.hasSelectedText);
  }

  Future<void> _chooseHighlightColor() async {
    if ((_isDocx && _docxSelection == null) ||
        (!_isDocx && !_hasPdfSelection)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Sélectionnez d’abord un passage du livre.'),
        ),
      );
      return;
    }
    final colorValue = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final (name, value) in _highlightColors)
                ActionChip(
                  avatar: CircleAvatar(
                    backgroundColor: Color(value),
                    radius: 11,
                  ),
                  label: Text(name),
                  onPressed: () => Navigator.pop(context, value),
                ),
            ],
          ),
        ),
      ),
    );
    if (colorValue == null || !mounted) return;
    if (_isDocx) {
      final selection = _docxSelection;
      if (selection == null) return;
      final paragraph = _paragraphs[selection.paragraphIndex];
      final start = selection.start < selection.end
          ? selection.start
          : selection.end;
      final end = selection.start < selection.end
          ? selection.end
          : selection.start;
      if (start < 0 || end > paragraph.length || start == end) return;
      _highlights.add({
        'format': 'docx',
        'page': selection.paragraphIndex + 1,
        'start': start,
        'end': end,
        'text': paragraph.substring(start, end),
        'color': colorValue,
      });
      setState(() => _docxSelection = null);
    } else {
      final controller = _pdfController;
      if (!controller.isReady) return;
      final ranges = await controller.textSelectionDelegate
          .getSelectedTextRanges();
      for (final range in ranges) {
        final page = controller.pages[range.pageNumber - 1];
        final rects = _pdfHighlightRects(range, page);
        if (rects.isEmpty) continue;
        _highlights.add({
          'format': 'pdf',
          'page': range.pageNumber,
          'start': range.start,
          'end': range.end,
          'text': range.text,
          'color': colorValue,
          'rects': rects,
        });
      }
      await controller.textSelectionDelegate.clearTextSelection();
      setState(() => _hasPdfSelection = false);
    }
    await _persistReaderState();
  }

  List<Map<String, double>> _pdfHighlightRects(
    PdfPageTextRange range,
    PdfPage page,
  ) {
    final characters =
        range.pageText.charRects
            .sublist(range.start, range.end)
            .where((rect) => rect.isNotEmpty)
            .map((rect) => rect.rotate(page.rotation.index, page))
            .toList()
          ..sort((a, b) {
            final verticalOrder = b.center.y.compareTo(a.center.y);
            return verticalOrder == 0
                ? a.left.compareTo(b.left)
                : verticalOrder;
          });
    final lines = <List<PdfRect>>[];
    for (final character in characters) {
      final line = lines.isEmpty ? null : lines.last;
      final lineCenter = line == null
          ? 0.0
          : line.map((rect) => rect.center.y).reduce((a, b) => a + b) /
                line.length;
      final averageHeight = line == null
          ? 0.0
          : line.map((rect) => rect.height).reduce((a, b) => a + b) /
                line.length;
      if (line == null ||
          (lineCenter - character.center.y).abs() >
              (averageHeight + character.height) * 0.4) {
        lines.add([character]);
      } else {
        line.add(character);
      }
    }
    return lines.map((line) {
      final rect = line.reduce((a, b) => a.merge(b));
      return {
        'left': rect.left,
        'top': rect.top,
        'right': rect.right,
        'bottom': rect.bottom,
      };
    }).toList();
  }

  Future<void> _showHighlights() async {
    if (_highlights.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Aucun passage enregistré pour ce livre.'),
        ),
      );
      return;
    }
    final removeIndex = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('Mes passages repérés'),
              subtitle: Text('Touchez un passage pour le retrouver.'),
            ),
            for (var index = 0; index < _highlights.length; index++)
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: Color(
                    (_highlights[index]['color'] as num?)?.toInt() ??
                        _highlightColors.first.$2,
                  ),
                  radius: 12,
                ),
                title: Text(
                  (_highlights[index]['text'] as String?) ?? 'Passage',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  _isDocx
                      ? 'Paragraphe ${_highlights[index]['page']}'
                      : 'Page ${_highlights[index]['page']}',
                ),
                trailing: IconButton(
                  tooltip: 'Supprimer ce repère',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => Navigator.pop(context, index),
                ),
                onTap: () => Navigator.pop(context, -index - 1),
              ),
          ],
        ),
      ),
    );
    if (!mounted || removeIndex == null) return;
    if (removeIndex >= 0) {
      _highlights.removeAt(removeIndex);
      setState(() {});
      await _persistReaderState();
      return;
    }
    final index = -removeIndex - 1;
    final mark = _highlights[index];
    final page = (mark['page'] as num?)?.toInt() ?? 1;
    if (_isDocx) {
      if (page > 0 && page <= _paragraphs.length) {
        final itemContext = _docxParagraphKeys[page - 1].currentContext;
        if (itemContext != null && itemContext.mounted) {
          await Scrollable.ensureVisible(itemContext, alignment: 0.15);
        }
      }
    } else if (_pdfController.isReady) {
      await _pdfController.goToPage(pageNumber: page);
    }
  }

  Future<void> _toggleSpeech() async {
    if (_isSpeaking) {
      _speechGeneration++;
      await _speech.stop();
      if (mounted) setState(() => _isSpeaking = false);
      return;
    }
    final generation = ++_speechGeneration;
    setState(() {
      _isSpeaking = true;
      _cacheWarning = null;
    });
    try {
      await _speech.setLanguage('fr-FR');
      await _speech.setSpeechRate(0.48);
      await _loadFrenchVoices();
      await _applySpeechPreferences();
      await _speech.awaitSpeakCompletion(true);
      final utterances = await _speechUtterances();
      if (utterances.isEmpty ||
          utterances.every((text) => text.trim().isEmpty)) {
        throw const FormatException(
          'Aucun texte sélectionnable n’a été trouvé. Les PDF scannés en image '
          'nécessitent une reconnaissance de texte (OCR).',
        );
      }
      var position = _speechPosition;
      if (position >= utterances.length) position = 0;
      for (var index = position; index < utterances.length; index++) {
        if (generation != _speechGeneration || !mounted) return;
        final text = utterances[index].trim();
        if (text.isEmpty) continue;
        if (_isDocx) {
          _savedDocxParagraph = index;
          final itemContext = _docxParagraphKeys[index].currentContext;
          if (itemContext != null && itemContext.mounted) {
            await Scrollable.ensureVisible(itemContext, alignment: 0.15);
          }
        } else {
          _savedPdfPage = index + 1;
          if (_pdfController.isReady) {
            await _pdfController.goToPage(pageNumber: index + 1);
          }
        }
        _speechPosition = index;
        await _persistReaderState();
        await _speech.speak(text);
        if (generation != _speechGeneration) return;
        _speechPosition = index + 1;
        await _persistReaderState();
      }
    } catch (error) {
      debugPrint('La lecture audio a échoué : $error');
      if (mounted) {
        setState(() {
          _cacheWarning = 'La lecture audio est indisponible : $error';
        });
      }
    } finally {
      if (mounted && generation == _speechGeneration) {
        setState(() => _isSpeaking = false);
      }
    }
  }

  Future<List<String>> _speechUtterances() async {
    if (_isDocx) return _paragraphs;
    if (!_pdfController.isReady) {
      throw const ApiException(
        'Le document PDF n’est pas encore prêt pour la lecture audio.',
      );
    }
    final pages = await _pdfController.useDocument((document) async {
      final texts = <String>[];
      for (final page in document.pages) {
        final text = await page.loadStructuredText(ensureLoaded: true);
        texts.add(text.fullText);
      }
      return texts;
    });
    return pages ?? const [];
  }

  Future<void> _loadFrenchVoices() async {
    if (_frenchVoicesLoaded) return;
    _frenchVoicesLoaded = true;
    try {
      final voices = await _speech.getVoices;
      if (voices is List) {
        _frenchVoices =
            voices
                .whereType<Map>()
                .map((voice) => Map<String, dynamic>.from(voice))
                .where((voice) {
                  final locale = (voice['locale'] ?? voice['language'] ?? '')
                      .toString()
                      .replaceAll('_', '-')
                      .toLowerCase();
                  return locale == 'fr' || locale.startsWith('fr-');
                })
                .toList()
              ..sort(
                (first, second) =>
                    _voiceQuality(second).compareTo(_voiceQuality(first)),
              );
      }
    } catch (error) {
      debugPrint('Impossible de charger les voix françaises : $error');
      _speechVoiceNotice =
          'Les voix disponibles n’ont pas pu être détectées. '
          'La voix par défaut du téléphone sera utilisée.';
    }
    if (_frenchVoices.isEmpty && _speechVoiceNotice == null) {
      _speechVoiceNotice =
          'Aucune voix française supplémentaire n’a été détectée. '
          'Vérifiez les voix installées dans les réglages de votre appareil.';
    }
  }

  int _voiceQuality(Map<String, dynamic> voice) {
    final quality = (voice['quality'] ?? '').toString().toLowerCase();
    if (quality.contains('premium') || quality.contains('very high')) return 5;
    if (quality.contains('enhanced') || quality.contains('high')) return 4;
    if (quality.contains('normal')) return 3;
    if (quality.contains('low')) return 1;
    return 0;
  }

  Map<String, dynamic>? get _selectedFrenchVoice {
    for (final voice in _frenchVoices) {
      if ((voice['gender'] ?? '').toString().toLowerCase() == _speechGender) {
        return voice;
      }
    }
    return _frenchVoices.isEmpty ? null : _frenchVoices.first;
  }

  Future<void> _applySpeechPreferences() async {
    await _speech.setVolume(_speechVolume);
    final hasGenderedVoice = _frenchVoices.any(
      (voice) =>
          (voice['gender'] ?? '').toString().toLowerCase() == _speechGender,
    );
    await _speech.setPitch(
      hasGenderedVoice ? 1 : (_speechGender == 'female' ? 1.12 : 0.88),
    );
    final voice = _selectedFrenchVoice;
    final name = voice?['name']?.toString();
    final locale = (voice?['locale'] ?? voice?['language'])?.toString();
    if (name != null && locale != null) {
      await _speech.setVoice({'name': name, 'locale': locale});
    }
  }

  Future<void> _changeSpeechGender(String gender) async {
    setState(() => _speechGender = gender);
    unawaited(_persistReaderState());
    try {
      await _applySpeechPreferences();
    } catch (error) {
      debugPrint('Impossible de régler la voix : $error');
      if (mounted) {
        setState(() {
          _speechVoiceNotice = 'Impossible de régler la voix : $error';
        });
      }
    }
  }

  Future<void> _changeSpeechVolume(double volume) async {
    setState(() => _speechVolume = volume);
    try {
      await _speech.setVolume(volume);
    } catch (error) {
      debugPrint('Impossible de régler le volume de la voix : $error');
      if (mounted) {
        setState(() {
          _speechVoiceNotice = 'Impossible de régler le volume : $error';
        });
      }
    }
  }

  Future<void> _showSpeechSettings() async {
    await _loadFrenchVoices();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Réglages de la lecture audio',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 16),
                const Text('Choisir une voix'),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'female',
                      label: Text('Femme'),
                      icon: Icon(Icons.record_voice_over),
                    ),
                    ButtonSegment(
                      value: 'male',
                      label: Text('Homme'),
                      icon: Icon(Icons.person_outline),
                    ),
                  ],
                  selected: {_speechGender},
                  onSelectionChanged: (selection) {
                    final gender = selection.first;
                    setSheetState(() {});
                    unawaited(_changeSpeechGender(gender));
                  },
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Icon(Icons.volume_down_outlined),
                    const SizedBox(width: 8),
                    const Text('Volume'),
                    const Spacer(),
                    Text('${(_speechVolume * 100).round()} %'),
                  ],
                ),
                Slider(
                  value: _speechVolume,
                  min: 0,
                  max: 1,
                  divisions: 20,
                  onChanged: (value) {
                    setSheetState(() {});
                    unawaited(_changeSpeechVolume(value));
                  },
                  onChangeEnd: (_) => unawaited(_persistReaderState()),
                  semanticFormatterCallback: (value) =>
                      'Volume de la voix ${(value * 100).round()} %',
                ),
                Text(
                  _speechVoiceNotice ??
                      'La qualité dépend des voix françaises installées sur '
                          'votre appareil.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _changeSize(bool increase) {
    if (_isDocx) {
      setState(() {
        _fontSize = (_fontSize + (increase ? 2 : -2)).clamp(12, 32).toDouble();
      });
    } else if (_pdfController.isReady) {
      final zoom = (_pdfController.currentZoom * (increase ? 1.2 : 1 / 1.2))
          .clamp(0.5, 5.0)
          .toDouble();
      unawaited(
        _pdfController.setZoom(
          Offset(
            _pdfController.viewSize.width / 2,
            _pdfController.viewSize.height / 2,
          ),
          zoom,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _appBackground,
      appBar: AppBar(
        title: Text(
          widget.book.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: 'Réglages de la voix',
            onPressed: _showSpeechSettings,
            icon: const Icon(Icons.record_voice_over_outlined),
          ),
          IconButton(
            tooltip: 'Mes passages repérés',
            onPressed: _showHighlights,
            icon: const Icon(Icons.bookmarks_outlined),
          ),
          if (_isCached)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Tooltip(
                message: 'Disponible hors connexion sur cet appareil',
                child: Icon(Icons.offline_pin_outlined),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          _buildReaderControls(),
          if (_cacheWarning != null)
            Container(
              width: double.infinity,
              color: const Color(0xFFFFF1D6),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(
                _cacheWarning!,
                style: const TextStyle(color: Color(0xFF282820)),
              ),
            ),
          if (_progressSyncWarning != null)
            Container(
              width: double.infinity,
              color: const Color(0xFFE9F1F4),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(
                _progressSyncWarning!,
                style: const TextStyle(color: Color(0xFF282820)),
              ),
            ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _buildDocument(),
                if (_brightness > 0)
                  IgnorePointer(
                    child: ColoredBox(
                      color: Color.fromRGBO(0, 0, 0, _brightness),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReaderControls() {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Row(
        children: [
          IconButton(
            tooltip: _isSpeaking ? 'Arrêter la lecture audio' : 'Lire le livre',
            onPressed: _toggleSpeech,
            icon: Icon(_isSpeaking ? Icons.stop_circle : Icons.volume_up),
          ),
          IconButton(
            tooltip: 'Surligner le passage sélectionné',
            onPressed: _chooseHighlightColor,
            icon: const Icon(Icons.highlight_outlined),
          ),
          IconButton(
            tooltip: 'Diminuer la taille',
            onPressed: () => _changeSize(false),
            icon: const Icon(Icons.remove),
          ),
          IconButton(
            tooltip: 'Augmenter la taille',
            onPressed: () => _changeSize(true),
            icon: const Icon(Icons.add),
          ),
          const Icon(Icons.brightness_6_outlined, size: 20),
          Expanded(
            child: Slider(
              value: _brightness,
              min: 0,
              max: 0.6,
              onChanged: (value) => setState(() => _brightness = value),
              semanticFormatterCallback: (value) =>
                  'Luminosité ${(100 * (1 - value)).round()} %',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDocument() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: _loadDocument,
                child: const Text('Réessayer'),
              ),
            ],
          ),
        ),
      );
    }

    if (_isDocx) {
      return ColoredBox(
        color: const Color(0xFFF4F0E7),
        child: NotificationListener<ScrollEndNotification>(
          onNotification: (notification) {
            _savedDocxOffset = notification.metrics.pixels;
            unawaited(_persistReaderState());
            return false;
          },
          child: ListView.separated(
            controller: _docxScrollController,
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 40),
            itemCount: _paragraphs.length,
            separatorBuilder: (context, index) => const SizedBox(height: 14),
            itemBuilder: (context, index) => KeyedSubtree(
              key: _docxParagraphKeys[index],
              child: SelectableText.rich(
                TextSpan(
                  children: _docxParagraphSpans(index),
                  style: TextStyle(
                    fontFamily: 'Georgia',
                    fontSize: _fontSize,
                    height: 1.65,
                    color: const Color(0xFF282820),
                  ),
                ),
                onSelectionChanged: (selection, _) =>
                    _onDocxSelectionChanged(index, selection),
              ),
            ),
          ),
        ),
      );
    }

    return PdfViewer.data(
      _documentBytes!,
      sourceName: 'book-${widget.book.id}.pdf',
      controller: _pdfController,
      initialPageNumber: _savedPdfPage,
      params: PdfViewerParams(
        onPageChanged: (pageNumber) {
          if (pageNumber == null || pageNumber == _savedPdfPage) return;
          _savedPdfPage = pageNumber;
          unawaited(_persistReaderState());
        },
        textSelectionParams: PdfTextSelectionParams(
          onTextSelectionChange: _onPdfSelectionChanged,
        ),
        pageOverlaysBuilder: _buildPdfHighlightOverlays,
      ),
    );
  }

  List<GlobalKey> get _docxParagraphKeys {
    while (_paragraphKeys.length < _paragraphs.length) {
      _paragraphKeys.add(GlobalKey());
    }
    return _paragraphKeys;
  }

  final List<GlobalKey> _paragraphKeys = [];

  List<InlineSpan> _docxParagraphSpans(int paragraphIndex) {
    final text = _paragraphs[paragraphIndex];
    final marks = _highlights.where(
      (mark) =>
          mark['format'] == 'docx' &&
          (mark['page'] as num?)?.toInt() == paragraphIndex + 1,
    );
    final boundaries = <int>{0, text.length};
    for (final mark in marks) {
      final start = (mark['start'] as num?)?.toInt() ?? 0;
      final end = (mark['end'] as num?)?.toInt() ?? 0;
      if (start >= 0 && end <= text.length && start < end) {
        boundaries
          ..add(start)
          ..add(end);
      }
    }
    final sorted = boundaries.toList()..sort();
    return [
      for (var index = 0; index < sorted.length - 1; index++)
        if (sorted[index] < sorted[index + 1])
          TextSpan(
            text: text.substring(sorted[index], sorted[index + 1]),
            style: _docxHighlightStyle(
              paragraphIndex,
              sorted[index],
              sorted[index + 1],
            ),
          ),
    ];
  }

  TextStyle? _docxHighlightStyle(int paragraphIndex, int start, int end) {
    for (final mark in _highlights.reversed) {
      if (mark['format'] != 'docx' ||
          (mark['page'] as num?)?.toInt() != paragraphIndex + 1) {
        continue;
      }
      final markStart = (mark['start'] as num?)?.toInt() ?? 0;
      final markEnd = (mark['end'] as num?)?.toInt() ?? 0;
      if (start >= markStart && end <= markEnd) {
        final value =
            (mark['color'] as num?)?.toInt() ?? _highlightColors.first.$2;
        return TextStyle(backgroundColor: Color(value).withValues(alpha: 0.42));
      }
    }
    return null;
  }

  List<Widget> _buildPdfHighlightOverlays(
    BuildContext context,
    Rect pageRect,
    PdfPage page,
  ) {
    final overlays = <Widget>[];
    for (final mark in _highlights) {
      if (mark['format'] != 'pdf' ||
          (mark['page'] as num?)?.toInt() != page.pageNumber) {
        continue;
      }
      final rects = mark['rects'];
      if (rects is! List) continue;
      final colorValue =
          (mark['color'] as num?)?.toInt() ?? _highlightColors.first.$2;
      for (final value in rects.whereType<Map>()) {
        final left = (value['left'] as num?)?.toDouble();
        final top = (value['top'] as num?)?.toDouble();
        final right = (value['right'] as num?)?.toDouble();
        final bottom = (value['bottom'] as num?)?.toDouble();
        if (left == null || top == null || right == null || bottom == null) {
          continue;
        }
        final rect = Rect.fromLTRB(
          left / page.width * pageRect.width,
          (page.height - top) / page.height * pageRect.height,
          right / page.width * pageRect.width,
          (page.height - bottom) / page.height * pageRect.height,
        );
        overlays.add(
          Positioned.fromRect(
            rect: rect,
            child: IgnorePointer(
              child: ColoredBox(
                color: Color(colorValue).withValues(alpha: 0.35),
              ),
            ),
          ),
        );
      }
    }
    return overlays;
  }
}

class _DocxSelection {
  const _DocxSelection(this.paragraphIndex, this.start, this.end);

  final int paragraphIndex;
  final int start;
  final int end;
}

class _AuthenticationPage extends StatefulWidget {
  const _AuthenticationPage({
    required this.api,
    required this.initialRegister,
    this.onAuthenticated,
  });

  final ApiClient api;
  final bool initialRegister;
  final ValueChanged<Map<String, dynamic>>? onAuthenticated;

  @override
  State<_AuthenticationPage> createState() => _AuthenticationPageState();
}

class _AuthenticationPageState extends State<_AuthenticationPage> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _name = TextEditingController();
  final _password = TextEditingController();
  bool _isRegistering = false;
  bool _isAuthor = false;
  bool _isSubmitting = false;
  bool _showPassword = false;
  String? _error;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _isRegistering = widget.initialRegister;
  }

  @override
  void dispose() {
    _email.dispose();
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSubmitting = true;
      _error = null;
      _notice = null;
    });

    try {
      if (_isRegistering) {
        final registration = await widget.api.register(
          email: _email.text.trim(),
          displayName: _name.text.trim(),
          password: _password.text,
          accountType: _isAuthor ? 'author' : 'reader',
        );
        if (_isAuthor) {
          if (!mounted) return;
          setState(() {
            _isSubmitting = false;
            _error =
                registration['message'] as String? ??
                'Votre demande attend la validation de l’administrateur.';
            _isRegistering = false;
          });
          return;
        }
      }

      final result = await widget.api.login(
        email: _email.text.trim(),
        password: _password.text,
      );
      if (!mounted) return;
      final user = Map<String, dynamic>.from(result['user'] as Map);
      if (widget.onAuthenticated case final onAuthenticated?) {
        onAuthenticated(user);
      } else {
        Navigator.of(context).pop(user);
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _notice = null;
        _isSubmitting = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Une erreur est survenue : $error';
        _notice = null;
        _isSubmitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    const accent = _appAccent;
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        scaffoldBackgroundColor: _appBackground,
        colorScheme: theme.colorScheme.copyWith(
          primary: accent,
          onPrimary: Colors.white,
          surface: _appSurface,
          onSurface: _appText,
        ),
        textTheme: theme.textTheme.apply(fontFamily: 'Roboto'),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: _appSurfaceRaised,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 17,
          ),
          hintStyle: const TextStyle(color: Color(0xFF778397)),
          labelStyle: const TextStyle(color: Color(0xFF778397)),
          prefixIconColor: const Color(0xFF8793A7),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: accent, width: 1.4),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: theme.colorScheme.error.withValues(alpha: 0.6),
            ),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: theme.colorScheme.error),
          ),
        ),
      ),
      child: Scaffold(
        backgroundColor: _appBackground,
        body: Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: _appBackground)),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) => Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 28,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(26, 30, 26, 24),
                        decoration: BoxDecoration(
                          color: _appSurface,
                          borderRadius: BorderRadius.circular(26),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF233B68)
                                  .withValues(alpha: 0.08),
                              blurRadius: 32,
                              offset: const Offset(0, 14),
                            ),
                          ],
                        ),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(18),
                                      child: Image.asset(
                                        _brandLogoAsset,
                                        width: 56,
                                        height: 56,
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    const Text(
                                      'Ebook Pro',
                                      style: TextStyle(
                                        color: accent,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                _isRegistering
                                    ? 'Créer un compte'
                                    : 'Connexion',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: accent,
                                  fontSize: 26,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.5,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _isRegistering
                                    ? 'Rejoignez Ebook Pro et découvrez votre prochain livre.'
                                    : 'Connectez-vous pour retrouver votre bibliothèque.',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Color(0xFF778397),
                                  fontSize: 13,
                                  height: 1.5,
                                ),
                              ),
                              const SizedBox(height: 26),
                              if (_isRegistering) ...[
                                TextFormField(
                                  controller: _name,
                                  textInputAction: TextInputAction.next,
                                  decoration: const InputDecoration(
                                    labelText: 'Nom affiché',
                                    prefixIcon: Icon(
                                      Icons.person_outline_rounded,
                                    ),
                                  ),
                                  validator: (value) =>
                                      (value?.trim().length ?? 0) < 2
                                      ? 'Entrez au moins deux caractères.'
                                      : null,
                                ),
                                const SizedBox(height: 12),
                                DropdownButtonFormField<bool>(
                                  initialValue: _isAuthor,
                                  decoration: const InputDecoration(
                                    labelText: 'Type de compte',
                                    prefixIcon: Icon(Icons.badge_outlined),
                                  ),
                                  items: const [
                                    DropdownMenuItem(
                                      value: false,
                                      child: Text('Lecteur'),
                                    ),
                                    DropdownMenuItem(
                                      value: true,
                                      child: Text('Auteur'),
                                    ),
                                  ],
                                  onChanged: _isSubmitting
                                      ? null
                                      : (value) => setState(
                                          () => _isAuthor = value ?? false,
                                        ),
                                ),
                                const SizedBox(height: 12),
                              ],
                              TextFormField(
                                controller: _email,
                                keyboardType: TextInputType.emailAddress,
                                textInputAction: TextInputAction.next,
                                autofillHints: const [AutofillHints.email],
                                decoration: const InputDecoration(
                                  labelText: 'Adresse e-mail',
                                  prefixIcon: Icon(Icons.mail_outline_rounded),
                                ),
                                validator: (value) {
                                  final email = value?.trim() ?? '';
                                  return email.contains('@')
                                      ? null
                                      : 'Adresse e-mail invalide.';
                                },
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _password,
                                obscureText: !_showPassword,
                                autofillHints: [
                                  _isRegistering
                                      ? AutofillHints.newPassword
                                      : AutofillHints.password,
                                ],
                                decoration: InputDecoration(
                                  labelText: 'Mot de passe',
                                  helperText: _isRegistering
                                      ? '8 caractères minimum.'
                                      : null,
                                  prefixIcon: const Icon(
                                    Icons.lock_outline_rounded,
                                  ),
                                  suffixIcon: IconButton(
                                    tooltip: _showPassword
                                        ? 'Masquer le mot de passe'
                                        : 'Afficher le mot de passe',
                                    onPressed: () => setState(
                                      () => _showPassword = !_showPassword,
                                    ),
                                    icon: Icon(
                                      _showPassword
                                          ? Icons.visibility_off_outlined
                                          : Icons.visibility_outlined,
                                    ),
                                  ),
                                ),
                                validator: (value) {
                                  if (!_isRegistering &&
                                      (value?.isEmpty ?? true)) {
                                    return 'Entrez votre mot de passe.';
                                  }
                                  if (_isRegistering &&
                                      (value?.length ?? 0) < 8) {
                                    return 'Utilisez au moins 8 caractères.';
                                  }
                                  return null;
                                },
                              ),
                              if (!_isRegistering)
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: TextButton(
                                    onPressed: _isSubmitting
                                        ? null
                                        : _requestPasswordReset,
                                    child: const Text('Mot de passe oublié ?'),
                                  ),
                                ),
                              if (_notice != null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  _notice!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.green.shade800,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                              if (_error != null) ...[
                                const SizedBox(height: 14),
                                Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: _isAuthor && !_isRegistering
                                        ? Colors.green.shade800
                                        : Theme.of(context).colorScheme.error,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 20),
                              SizedBox(
                                height: 52,
                                child: FilledButton(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: accent,
                                    foregroundColor: Colors.white,
                                    elevation: 0,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(13),
                                    ),
                                  ),
                                  onPressed: _isSubmitting ? null : _submit,
                                  child: _isSubmitting
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : Text(
                                          _isRegistering
                                              ? 'Créer mon compte'
                                              : 'Se connecter',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 15,
                                          ),
                                        ),
                                ),
                              ),
                              const SizedBox(height: 14),
                              Wrap(
                                alignment: WrapAlignment.center,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    _isRegistering
                                        ? 'Vous avez déjà un compte ? '
                                        : 'Pas encore de compte ? ',
                                    style: const TextStyle(
                                      color: Color(0xFF69758A),
                                      fontSize: 13,
                                    ),
                                  ),
                                  TextButton(
                                    style: TextButton.styleFrom(
                                      foregroundColor: accent,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 2,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    onPressed: _isSubmitting
                                        ? null
                                        : () => setState(() {
                                            _isRegistering = !_isRegistering;
                                            _error = null;
                                          }),
                                    child: Text(
                                      _isRegistering
                                          ? 'Se connecter'
                                          : 'S’inscrire',
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _requestPasswordReset() async {
    var emailValue = _email.text.trim();
    final email = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Réinitialiser le mot de passe'),
        content: TextFormField(
          initialValue: emailValue,
          keyboardType: TextInputType.emailAddress,
          onChanged: (value) => emailValue = value.trim(),
          decoration: const InputDecoration(labelText: 'Adresse e-mail'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, emailValue),
            child: const Text('Envoyer le lien'),
          ),
        ],
      ),
    );
    if (email == null || email.isEmpty || !mounted) return;

    setState(() {
      _isSubmitting = true;
      _error = null;
      _notice = null;
    });
    try {
      final result = await widget.api.requestPasswordReset(email);
      if (!mounted) return;
      setState(() {
        _email.text = email;
        _notice =
            result['message'] as String? ??
            'Si cette adresse possède un compte, un lien a été envoyé.';
        _isSubmitting = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _isSubmitting = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Envoi impossible : $error';
        _isSubmitting = false;
      });
    }
  }
}

class _EditProfileSheet extends StatefulWidget {
  const _EditProfileSheet({required this.api, required this.email});

  final ApiClient api;
  final String email;

  @override
  State<_EditProfileSheet> createState() => _EditProfileSheetState();
}

class _EditProfileSheetState extends State<_EditProfileSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _email;
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _isSaving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _email = TextEditingController(text: widget.email);
  }

  @override
  void dispose() {
    _email.dispose();
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final email = _email.text.trim();
    final newPassword = _newPassword.text;
    if (email == widget.email && newPassword.isEmpty) {
      setState(() => _error = 'Modifiez l’e-mail ou le mot de passe.');
      return;
    }
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      final result = await widget.api.updateProfile(
        currentPassword: _currentPassword.text,
        email: email == widget.email ? null : email,
        newPassword: newPassword.isEmpty ? null : newPassword,
      );
      if (mounted) {
        Navigator.of(context)
            .pop(Map<String, dynamic>.from(result['user'] as Map));
      }
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _isSaving = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Modification impossible : $error';
          _isSaving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 8, 24, 24 + bottomInset),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Modifier mon profil',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              TextFormField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Nouvel e-mail'),
                validator: (value) => (value ?? '').contains('@')
                    ? null
                    : 'Adresse e-mail invalide.',
              ),
              TextFormField(
                controller: _currentPassword,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Mot de passe actuel (obligatoire)',
                ),
                validator: (value) => (value?.isEmpty ?? true)
                    ? 'Saisissez votre mot de passe actuel.'
                    : null,
              ),
              TextFormField(
                controller: _newPassword,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Nouveau mot de passe (facultatif)',
                ),
                validator: (value) =>
                    value != null && value.isNotEmpty && value.length < 8
                    ? 'Utilisez au moins 8 caractères.'
                    : null,
              ),
              TextFormField(
                controller: _confirmPassword,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Confirmer le nouveau mot de passe',
                ),
                validator: (value) =>
                    _newPassword.text.isNotEmpty && value != _newPassword.text
                    ? 'Les mots de passe ne correspondent pas.'
                    : null,
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _isSaving ? null : _save,
                child: _isSaving
                    ? const CircularProgressIndicator()
                    : const Text('Enregistrer'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

List<Map<String, dynamic>> _mapRows(Object? value) {
  if (value is! List) return const [];
  return value
      .whereType<Map>()
      .map((row) => Map<String, dynamic>.from(row))
      .toList();
}

num _numericValue(Object? value) {
  if (value is num) return value;
  return num.tryParse(value?.toString() ?? '') ?? 0;
}

String _formatAmount(num value) => value.toStringAsFixed(0);

class _AuthorPage extends StatefulWidget {
  const _AuthorPage({required this.api});

  final ApiClient api;

  @override
  State<_AuthorPage> createState() => _AuthorPageState();
}

class _AuthorPageState extends State<_AuthorPage> {
  List<Map<String, dynamic>> _books = [];
  Map<String, dynamic>? _dashboard;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final books = await widget.api.authorBooks();
      final dashboard = await widget.api.authorDashboard();
      if (!mounted) return;
      setState(() {
        _books = books;
        _dashboard = dashboard;
        _isLoading = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _isLoading = false;
      });
    }
  }

  Future<void> _openUpload() async {
    final uploaded = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _UploadBookSheet(api: widget.api),
    );
    if (uploaded == true && mounted) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final sales = _mapRows(_dashboard?['salesByCurrency']);
    final topBooks = _mapRows(_dashboard?['topBooks']);
    final paidOrders = sales.fold<num>(
      0,
      (total, row) => total + _numericValue(row['paid_orders']),
    );
    final earnings = sales.fold<num>(
      0,
      (total, row) => total + _numericValue(row['author_earnings']),
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Mes livres',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                ),
              ),
              FilledButton.icon(
                onPressed: _openUpload,
                icon: const Icon(Icons.upload_file),
                label: const Text('Déposer'),
              ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 20),
          child: Text(
            'PDF ou DOCX, 25 Mo maximum. Le livre est publié dès son dépôt.',
          ),
        ),
        if (_dashboard != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _MetricCard(
                  label: 'Livres déposés',
                  value: '${_books.length}',
                  icon: Icons.menu_book_outlined,
                ),
                _MetricCard(
                  label: 'Ventes confirmées',
                  value: '${paidOrders.toInt()}',
                  icon: Icons.shopping_bag_outlined,
                ),
                _MetricCard(
                  label: 'Part auteur calculée',
                  value: '${_formatAmount(earnings)} XOF',
                  icon: Icons.account_balance_wallet_outlined,
                ),
              ],
            ),
          ),
        if (_dashboard != null)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 2, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Les reversements sont manuels ; ce montant n’est pas un paiement automatique.',
                style: TextStyle(color: _appMutedText, fontSize: 12),
              ),
            ),
          ),
        if (topBooks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Meilleures ventes : ${topBooks.take(3).map((book) => book['title']).join(', ')}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _appMutedText, fontSize: 13),
              ),
            ),
          ),
        if (_error != null)
          ListTile(
            leading: const Icon(Icons.error_outline, color: Colors.red),
            title: Text(_error!),
            trailing: IconButton(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh),
            ),
          ),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _books.isEmpty
              ? const Center(
                  child: Text('Vous n’avez pas encore déposé de livre.'),
                )
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: _books.length,
                    itemBuilder: (context, index) {
                      final book = _books[index];
                      return Card(
                        child: ListTile(
                          leading: const Icon(Icons.menu_book),
                          title: Text(book['title'] as String? ?? 'Livre'),
                          subtitle: Text(
                            '${book['price_amount'] ?? ''} ${book['currency'] ?? ''}'
                            ' · ${book['file_type'] ?? ''}'
                            ' · ${book['category_name'] ?? 'Sans catégorie'}',
                          ),
                          trailing: Chip(
                            label: Text(
                              _statusLabel(book['status'] as String?),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  String _statusLabel(String? status) => switch (status) {
    'approved' => 'Publié',
    'rejected' => 'Refusé',
    _ => 'En attente',
  };
}

class _UploadBookSheet extends StatefulWidget {
  const _UploadBookSheet({required this.api});

  final ApiClient api;

  @override
  State<_UploadBookSheet> createState() => _UploadBookSheetState();
}

class _UploadBookSheetState extends State<_UploadBookSheet> {
  final _formKey = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _description = TextEditingController();
  final _price = TextEditingController();
  List<Map<String, dynamic>> _categories = [];
  int? _categoryId;
  bool _isLoadingCategories = true;
  PlatformFile? _file;
  PlatformFile? _coverImage;
  bool _isSubmitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCategories());
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    try {
      final categories = await widget.api.categories();
      if (!mounted) return;
      setState(() {
        _categories = categories;
        _isLoadingCategories = false;
        if (categories.isEmpty) {
          _error = 'Aucune catégorie active. Contactez l’administrateur.';
        }
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _isLoadingCategories = false;
      });
    }
  }

  Future<void> _chooseFile() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'docx'],
    );
    if (!mounted || result.isEmpty) return;
    setState(() {
      _file = result.single;
      _error = null;
    });
  }

  Future<void> _chooseCover() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    if (!mounted || result.isEmpty) return;
    setState(() {
      _coverImage = result.single;
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (_file == null) {
      setState(() => _error = 'Sélectionnez un fichier PDF ou DOCX.');
      return;
    }
    setState(() {
      _isSubmitting = true;
      _error = null;
    });
    try {
      await widget.api.uploadBook(
        title: _title.text.trim(),
        description: _description.text.trim(),
        price: _price.text.trim().replaceAll(',', '.'),
        currency: 'XOF',
        categoryId: _categoryId!,
        file: _file!,
        coverImage: _coverImage,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _isSubmitting = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Envoi impossible : $error';
        _isSubmitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 8, 24, 24 + bottomInset),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Déposer un livre',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _title,
                decoration: const InputDecoration(labelText: 'Titre'),
                validator: (value) => (value?.trim().length ?? 0) < 2
                    ? 'Saisissez un titre.'
                    : null,
              ),
              TextFormField(
                controller: _description,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Description'),
                validator: (value) => (value?.trim().length ?? 0) < 10
                    ? 'La description doit contenir au moins 10 caractères.'
                    : null,
              ),
              if (_isLoadingCategories)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: LinearProgressIndicator(),
                )
              else
                DropdownButtonFormField<int>(
                  initialValue: _categoryId,
                  decoration: const InputDecoration(labelText: 'Catégorie'),
                  items: [
                    for (final category in _categories)
                      DropdownMenuItem(
                        value: (category['id'] as num).toInt(),
                        child: Text(category['name'] as String? ?? 'Catégorie'),
                      ),
                  ],
                  onChanged: _isSubmitting
                      ? null
                      : (value) => setState(() => _categoryId = value),
                  validator: (value) =>
                      value == null ? 'Choisissez une catégorie.' : null,
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _price,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Prix en XOF',
                      ),
                      validator: (value) {
                        final amount = double.tryParse(
                          (value ?? '').replaceAll(',', '.'),
                        );
                        return amount == null ||
                                amount < 1 ||
                                amount != amount.roundToDouble()
                            ? 'Saisissez un prix entier en XOF (minimum 1).'
                            : null;
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: Text(
                      'XOF',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _isSubmitting ? null : _chooseFile,
                icon: const Icon(Icons.attach_file),
                label: Text(_file?.name ?? 'Choisir un fichier PDF ou DOCX'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _isSubmitting ? null : _chooseCover,
                icon: const Icon(Icons.image_outlined),
                label: Text(
                  _coverImage?.name ?? 'Choisir une couverture (facultatif)',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _isSubmitting ? null : _submit,
                child: _isSubmitting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Publier mon livre'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AdminPage extends StatefulWidget {
  const _AdminPage({required this.api});

  final ApiClient api;

  @override
  State<_AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<_AdminPage> {
  List<Map<String, dynamic>> _books = [];
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _categories = [];
  Map<String, dynamic>? _dashboard;
  Map<String, dynamic>? _commission;
  Map<String, dynamic>? _paymentProvider;
  final _commissionController = TextEditingController();
  bool _isLoading = true;
  bool _isSavingCommission = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _commissionController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final books = await widget.api.adminBooks();
      final users = await widget.api.adminUsers(status: 'pending');
      final categories = await widget.api.adminCategories();
      final commission = await widget.api.commission();
      final paymentProvider = await widget.api.paymentProvider();
      final dashboard = await widget.api.dashboard();
      if (!mounted) return;
      setState(() {
        _books = books;
        _users = users;
        _categories = categories;
        _dashboard = dashboard;
        _commission = commission;
        _commissionController.text = commission['percent']?.toString() ?? '';
        _paymentProvider = paymentProvider;
        _isLoading = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _isLoading = false;
      });
    }
  }

  Future<void> _removeBook(Map<String, dynamic> book) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Retirer ce livre ?'),
        content: Text(
          '« ${book['title'] ?? 'Livre'} » ne sera plus visible dans le catalogue.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Retirer'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.api.removeAdminBook((book['id'] as num).toInt());
      if (mounted) await _refresh();
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _activateUser(Map<String, dynamic> user) async {
    try {
      await widget.api.setUserStatus(
        userId: (user['id'] as num).toInt(),
        status: 'active',
      );
      if (mounted) await _refresh();
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _editCategory([Map<String, dynamic>? category]) async {
    final controller = TextEditingController(
      text: category?['name'] as String? ?? '',
    );
    try {
      final name = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(category == null ? 'Ajouter une catégorie' : 'Renommer'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 100,
            decoration: const InputDecoration(labelText: 'Nom'),
            onSubmitted: (value) => Navigator.of(context).pop(value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(controller.text),
              child: const Text('Enregistrer'),
            ),
          ],
        ),
      );
      if (name == null) return;
      if (name.trim().length < 2) {
        if (mounted) {
          setState(
            () => _error = 'Le nom doit contenir au moins 2 caractères.',
          );
        }
        return;
      }
      if (category == null) {
        await widget.api.createCategory(name.trim());
      } else {
        await widget.api.updateCategory(
          categoryId: (category['id'] as num).toInt(),
          name: name.trim(),
        );
      }
      if (mounted) await _refresh();
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      controller.dispose();
    }
  }

  Future<void> _toggleCategory(Map<String, dynamic> category) async {
    final active = category['is_active'] == true || category['is_active'] == 1;
    try {
      await widget.api.updateCategory(
        categoryId: (category['id'] as num).toInt(),
        isActive: !active,
      );
      if (mounted) await _refresh();
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _downloadBook(Map<String, dynamic> book) async {
    try {
      final response = await widget.api.downloadAdminFile(
        (book['id'] as num).toInt(),
      );
      final fileName = (book['original_file_name'] as String? ?? 'livre')
          .replaceAll(RegExp(r'["\\/\r\n]'), '_');
      await FilePicker.saveFile(
        fileName: fileName,
        bytes: response.bodyBytes,
        mimeType: book['file_type'] == 'pdf' ? 'application/pdf' : 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        dialogTitle: 'Enregistrer le document pour le vérifier',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Document prêt à être examiné.')),
        );
      }
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Téléchargement impossible : $error');
      }
    }
  }

  Future<void> _saveCommission() async {
    final percent = double.tryParse(_commissionController.text.trim());
    if (percent == null || percent < 0 || percent > 100) {
      setState(() => _error = 'Le taux doit être compris entre 0 et 100 %.');
      return;
    }
    setState(() {
      _isSavingCommission = true;
      _error = null;
    });
    try {
      final result = await widget.api.setCommission(percent);
      if (!mounted) return;
      setState(() {
        _commission = result;
        _isSavingCommission = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Commission enregistrée.')));
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _isSavingCommission = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _commission == null) {
      return _EmptyPage(
        icon: Icons.error_outline,
        title: 'Administration indisponible',
        message: _error!,
        buttonLabel: 'Réessayer',
        onPressed: _refresh,
      );
    }

    final userStats = _mapRows(_dashboard?['users']);
    final bookStats = _mapRows(_dashboard?['books']);
    final sales = _mapRows(_dashboard?['salesByCurrency']);
    final userCount = userStats.fold<num>(
      0,
      (total, row) => total + _numericValue(row['count']),
    );
    final approvedBookCount = bookStats
        .where((row) => row['status'] == 'approved')
        .fold<num>(0, (total, row) => total + _numericValue(row['count']));
    final grossSales = sales.fold<num>(
      0,
      (total, row) => total + _numericValue(row['gross_sales']),
    );
    final platformRevenue = sales.fold<num>(
      0,
      (total, row) => total + _numericValue(row['platform_revenue']),
    );
    final popularBooks = _mapRows(_dashboard?['popularBooks']);

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'Administration',
            style: TextStyle(fontSize: 25, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _MetricCard(
                label: 'Comptes',
                value: '${userCount.toInt()}',
                icon: Icons.people_outline,
              ),
              _MetricCard(
                label: 'Livres publiés',
                value: '${approvedBookCount.toInt()}',
                icon: Icons.menu_book_outlined,
              ),
              _MetricCard(
                label: 'Ventes brutes',
                value: '${_formatAmount(grossSales)} XOF',
                icon: Icons.shopping_bag_outlined,
              ),
              _MetricCard(
                label: 'Revenus plateforme',
                value: '${_formatAmount(platformRevenue)} XOF',
                icon: Icons.account_balance_wallet_outlined,
              ),
            ],
          ),
          if (popularBooks.isNotEmpty) ...[
            _sectionHeader('Meilleures ventes', popularBooks.length),
            for (final book in popularBooks.take(5))
              ListTile(
                dense: true,
                leading: const Icon(Icons.trending_up),
                title: Text(book['title'] as String? ?? 'Livre'),
                trailing: Text(
                  '${_numericValue(book['sales_count']).toInt()} ventes',
                ),
              ),
          ],
          if (_error != null)
            ListTile(
              leading: const Icon(Icons.error_outline, color: Colors.red),
              title: Text(_error!),
            ),
          _sectionHeader('Comptes auteurs à valider', _users.length),
          if (_users.isEmpty)
            const ListTile(title: Text('Aucune demande en attente.')),
          for (final user in _users)
            Card(
              child: ListTile(
                title: Text(user['displayName'] as String? ?? 'Auteur'),
                subtitle: Text(user['email'] as String? ?? ''),
                trailing: IconButton(
                  tooltip: 'Valider le compte',
                  onPressed: () => _activateUser(user),
                  icon: const Icon(Icons.check_circle_outline),
                ),
              ),
            ),
          _sectionHeader('Catégories du catalogue', _categories.length),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _editCategory(),
              icon: const Icon(Icons.add),
              label: const Text('Ajouter une catégorie'),
            ),
          ),
          if (_categories.isEmpty)
            const ListTile(title: Text('Aucune catégorie configurée.')),
          for (final category in _categories)
            Card(
              child: ListTile(
                title: Text(category['name'] as String? ?? 'Catégorie'),
                subtitle: Text(
                  category['is_active'] == true || category['is_active'] == 1
                      ? 'Visible dans le catalogue'
                      : 'Désactivée',
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: 'Gérer la catégorie',
                  onSelected: (action) {
                    if (action == 'rename') {
                      unawaited(_editCategory(category));
                    } else {
                      unawaited(_toggleCategory(category));
                    }
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'rename',
                      child: Text('Renommer'),
                    ),
                    PopupMenuItem(
                      value: 'toggle',
                      child: Text(
                        category['is_active'] == true ||
                                category['is_active'] == 1
                            ? 'Désactiver'
                            : 'Activer',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          _sectionHeader('Livres publiés', _books.length),
          if (_books.isEmpty)
            const ListTile(title: Text('Aucun livre publié.')),
          for (final book in _books)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book['title'] as String? ?? 'Livre',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      'Auteur : ${book['author_name'] ?? ''} · '
                      '${book['original_file_name'] ?? ''}',
                    ),
                    Text(
                      '${book['price_amount'] ?? ''} ${book['currency'] ?? ''} · '
                      '${book['file_type'] ?? ''} · '
                      '${book['category_name'] ?? 'Sans catégorie'} · '
                      '${book['file_size_bytes'] ?? ''} octets',
                    ),
                    Text(book['description'] as String? ?? ''),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _downloadBook(book),
                            child: const Text('Télécharger pour imprimer'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _removeBook(book),
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('Retirer du catalogue'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          _sectionHeader('Paiement des livres', null),
          Text(
            '${_paymentProvider?['provider'] ?? 'SasPay'} · '
            '${_paymentProvider?['environment'] ?? 'sandbox'} · '
            '${_paymentProvider?['currency'] ?? 'XOF'}',
          ),
          const SizedBox(height: 6),
          Text(
            _paymentProvider?['configured'] == true
                ? 'La clé SasPay est configurée sur le serveur. Les encaissements sont traités par votre compte marchand SasPay.'
                : 'Configurez SASPAY_SECRET_KEY dans backend/.env puis redémarrez l’API.',
            style: TextStyle(
              color: _paymentProvider?['configured'] == true
                  ? const Color(0xFF647660)
                  : Colors.deepOrange,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Les commissions sont calculées à chaque vente. Les versements aux auteurs restent manuels.',
            style: TextStyle(color: _appMutedText, fontSize: 12),
          ),
          _sectionHeader('Commission', null),
          TextField(
            controller: _commissionController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Part de la plateforme (%)',
              helperText: _commission?['configured'] == true
                  ? 'Taux actuellement configuré.'
                  : '0 % sera appliqué tant qu’aucun taux n’est configuré.',
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _isSavingCommission ? null : _saveCommission,
            child: const Text('Enregistrer le taux'),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title, int? count) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 8),
      child: Text(
        count == null ? title : '$title ($count)',
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
    );
  }
}

class _EmptyPage extends StatelessWidget {
  const _EmptyPage({
    required this.icon,
    required this.title,
    required this.message,
    this.buttonLabel,
    this.onPressed,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? buttonLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 52, color: _appAccent),
          const SizedBox(height: 18),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: _appText,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: _appMutedText, height: 1.5),
          ),
          if (buttonLabel != null) ...[
            const SizedBox(height: 20),
            FilledButton(onPressed: onPressed, child: Text(buttonLabel!)),
          ],
        ],
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 150,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: _appAccent),
              const SizedBox(height: 8),
              Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _appMutedText, fontSize: 12),
              ),
              const SizedBox(height: 4),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _appText,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FavoritesSheet extends StatefulWidget {
  const _FavoritesSheet({
    required this.api,
    required this.books,
    required this.onOpen,
  });

  final ApiClient api;
  final List<Book> books;
  final ValueChanged<Book> onOpen;

  @override
  State<_FavoritesSheet> createState() => _FavoritesSheetState();
}

class _FavoritesSheetState extends State<_FavoritesSheet> {
  late final List<Book> _books = List<Book>.of(widget.books);
  String? _error;

  Future<void> _remove(Book book) async {
    final id = book.id;
    if (id == null) return;
    try {
      await widget.api.removeFavorite(id);
      if (!mounted) return;
      setState(() {
        _books.removeWhere((item) => item.id == id);
        _error = null;
      });
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Mes favoris',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text('${_books.length}'),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: _books.isEmpty
                  ? const Center(
                      child: Text('Vous n’avez pas encore de livre favori.'),
                    )
                  : ListView.builder(
                      itemCount: _books.length,
                      itemBuilder: (context, index) {
                        final book = _books[index];
                        return ListTile(
                          leading: _BookCover(
                            book: book,
                            width: 48,
                            height: 64,
                          ),
                          title: Text(book.title),
                          subtitle: Text('Par ${book.author}'),
                          onTap: () => widget.onOpen(book),
                          trailing: IconButton(
                            tooltip: 'Retirer des favoris',
                            onPressed: () => _remove(book),
                            icon: const Icon(Icons.favorite, color: _appAccent),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NotificationsSheet extends StatefulWidget {
  const _NotificationsSheet({
    required this.api,
    required this.notifications,
    required this.onMarkedRead,
    required this.onMarkedAllRead,
  });

  final ApiClient api;
  final List<Map<String, dynamic>> notifications;
  final VoidCallback onMarkedRead;
  final VoidCallback onMarkedAllRead;

  @override
  State<_NotificationsSheet> createState() => _NotificationsSheetState();
}

class _NotificationsSheetState extends State<_NotificationsSheet> {
  late final List<Map<String, dynamic>> _notifications = widget.notifications
      .map((item) => Map<String, dynamic>.of(item))
      .toList();
  String? _error;
  bool _isMarkingAll = false;

  Future<void> _markRead(int index) async {
    final notification = _notifications[index];
    if (notification['read_at'] != null) return;
    final id = notification['id'];
    if (id is! num) return;
    try {
      await widget.api.markNotificationRead(id.toInt());
      if (!mounted) return;
      setState(() {
        notification['read_at'] = DateTime.now().toUtc().toIso8601String();
        _error = null;
      });
      widget.onMarkedRead();
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _markAllRead() async {
    if (_isMarkingAll) return;
    setState(() {
      _isMarkingAll = true;
      _error = null;
    });
    try {
      await widget.api.markAllNotificationsRead();
      if (!mounted) return;
      setState(() {
        for (final notification in _notifications) {
          notification['read_at'] ??= DateTime.now().toUtc().toIso8601String();
        }
        _isMarkingAll = false;
      });
      widget.onMarkedAllRead();
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _isMarkingAll = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Notifications',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _isMarkingAll ? null : _markAllRead,
                    child: const Text('Tout marquer lu'),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: _notifications.isEmpty
                  ? const Center(
                      child: Text('Aucune notification pour le moment.'),
                    )
                  : ListView.builder(
                      itemCount: _notifications.length,
                      itemBuilder: (context, index) {
                        final notification = _notifications[index];
                        final isUnread = notification['read_at'] == null;
                        return ListTile(
                          leading: Icon(
                            isUnread
                                ? Icons.notifications_active_outlined
                                : Icons.notifications_none,
                            color: isUnread ? _appAccent : _appMutedText,
                          ),
                          title: Text(
                            notification['title'] as String? ?? 'Notification',
                            style: TextStyle(
                              fontWeight: isUnread
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                            ),
                          ),
                          subtitle: Text(
                            notification['message'] as String? ?? '',
                          ),
                          onTap: () => _markRead(index),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CatalogueFilters {
  const _CatalogueFilters({
    this.categoryId,
    this.fileType,
    this.minimumPrice,
    this.maximumPrice,
    this.sort = 'newest',
  });

  final int? categoryId;
  final String? fileType;
  final int? minimumPrice;
  final int? maximumPrice;
  final String sort;
}

class _CatalogueFiltersSheet extends StatefulWidget {
  const _CatalogueFiltersSheet({
    required this.categories,
    required this.categoryId,
    required this.fileType,
    required this.minimumPrice,
    required this.maximumPrice,
    required this.sort,
  });

  final List<Map<String, dynamic>> categories;
  final int? categoryId;
  final String? fileType;
  final int? minimumPrice;
  final int? maximumPrice;
  final String sort;

  @override
  State<_CatalogueFiltersSheet> createState() => _CatalogueFiltersSheetState();
}

class _CatalogueFiltersSheetState extends State<_CatalogueFiltersSheet> {
  late final TextEditingController _minimumPriceController;
  late final TextEditingController _maximumPriceController;
  String? _error;

  @override
  void initState() {
    super.initState();
    _minimumPriceController = TextEditingController(
      text: widget.minimumPrice?.toString() ?? '',
    );
    _maximumPriceController = TextEditingController(
      text: widget.maximumPrice?.toString() ?? '',
    );
  }

  @override
  void dispose() {
    _minimumPriceController.dispose();
    _maximumPriceController.dispose();
    super.dispose();
  }

  void _applyFilters() {
    final minimumText = _minimumPriceController.text.trim();
    final maximumText = _maximumPriceController.text.trim();
    final minimumPrice = minimumText.isEmpty ? null : int.tryParse(minimumText);
    final maximumPrice = maximumText.isEmpty ? null : int.tryParse(maximumText);
    if ((minimumText.isNotEmpty &&
            (minimumPrice == null || minimumPrice < 0)) ||
        (maximumText.isNotEmpty &&
            (maximumPrice == null || maximumPrice < 0))) {
      setState(() => _error = 'Saisissez un prix entier en XOF.');
      return;
    }
    if (minimumPrice != null &&
        maximumPrice != null &&
        minimumPrice > maximumPrice) {
      setState(() {
        _error = 'Le prix minimum ne peut pas dépasser le prix maximum.';
      });
      return;
    }
    Navigator.of(context).pop(
      _CatalogueFilters(
        categoryId: _categoryId,
        fileType: _fileType,
        minimumPrice: minimumPrice,
        maximumPrice: maximumPrice,
        sort: _sort,
      ),
    );
  }

  late int? _categoryId = widget.categoryId;
  late String? _fileType = widget.fileType;
  late String _sort = widget.sort;

  void _clearFilters() {
    Navigator.of(context).pop(const _CatalogueFilters());
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Filtres du catalogue',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<int>(
              initialValue: _categoryId ?? -1,
              decoration: const InputDecoration(labelText: 'Catégorie'),
              items: [
                const DropdownMenuItem<int>(
                  value: -1,
                  child: Text('Toutes les catégories'),
                ),
                for (final category in widget.categories)
                  DropdownMenuItem<int>(
                    value: (category['id'] as num).toInt(),
                    child: Text(category['name'] as String? ?? 'Catégorie'),
                  ),
              ],
              onChanged: (value) =>
                  setState(() => _categoryId = value == -1 ? null : value),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _fileType ?? '',
              decoration: const InputDecoration(labelText: 'Format'),
              items: const [
                DropdownMenuItem<String>(
                  value: '',
                  child: Text('Tous les formats'),
                ),
                DropdownMenuItem<String>(value: 'pdf', child: Text('PDF')),
                DropdownMenuItem<String>(value: 'docx', child: Text('DOCX')),
              ],
              onChanged: (value) =>
                  setState(() => _fileType = value == '' ? null : value),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _minimumPriceController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Prix minimum',
                      suffixText: 'XOF',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _maximumPriceController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Prix maximum',
                      suffixText: 'XOF',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _sort,
              decoration: const InputDecoration(labelText: 'Trier par'),
              items: const [
                DropdownMenuItem(value: 'newest', child: Text('Nouveautés')),
                DropdownMenuItem(
                  value: 'best_sellers',
                  child: Text('Meilleures ventes'),
                ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _sort = value);
              },
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              children: [
                TextButton(
                  onPressed: _clearFilters,
                  child: const Text('Effacer'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: _applyFilters,
                  child: const Text('Afficher les livres'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({required this.book, required this.onTap});

  final Book book;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 142,
      child: Material(
        color: _appSurface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _BookCover(book: book, width: 126)),
                const SizedBox(height: 8),
                Text(
                  book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  book.author,
                  style: const TextStyle(color: _appMutedText, fontSize: 13),
                ),
                if (book.reviewCount > 0)
                  Row(
                    children: [
                      const Icon(
                        Icons.star,
                        color: Color(0xFFE6A23C),
                        size: 15,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${book.averageRating.toStringAsFixed(1)}'
                        ' (${book.reviewCount})',
                        style: const TextStyle(
                          color: _appMutedText,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                if (book.id != null)
                  Text(
                    '${book.price} ${book.currency}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF647660),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BookCover extends StatelessWidget {
  const _BookCover({required this.book, required this.width, this.height});

  final Book book;
  final double width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final coverUrl = book.coverUrl;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: width,
        height: height,
        child: coverUrl == null
            ? ColoredBox(
                color: book.color,
                child: width < 80
                    ? const Center(
                        child: Icon(Icons.auto_stories, color: Colors.white),
                      )
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.auto_stories,
                                color: Colors.white,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                book.title,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              )
            : Image.network(
                coverUrl,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) => ColoredBox(
                  color: book.color,
                  child: const Center(
                    child: Icon(Icons.image_not_supported, color: Colors.white),
                  ),
                ),
              ),
      ),
    );
  }
}

class Book {
  const Book({
    required this.title,
    required this.author,
    required this.color,
    this.id,
    this.price,
    this.currency,
    this.fileType,
    this.coverUrl,
    this.averageRating = 0,
    this.reviewCount = 0,
  });

  factory Book.fromApi(Map<String, dynamic> data) {
    final id = data['id'];
    final price = data['price_amount'];
    final averageRating = data['average_rating'];
    final reviewCount = data['review_count'];
    return Book(
      id: id is num ? id.toInt() : null,
      title: data['title'] as String? ?? 'Livre sans titre',
      author: data['author_name'] as String? ?? 'Auteur',
      color: _bookCoverColor,
      price: price?.toString(),
      currency: data['currency'] as String? ?? '',
      fileType: data['file_type'] as String?,
      coverUrl: id is num && data['cover_mime_type'] is String
          ? '$apiBaseUrl/books/${id.toInt()}/cover'
          : null,
      averageRating: averageRating is num
          ? averageRating.toDouble()
          : double.tryParse(averageRating?.toString() ?? '') ?? 0,
      reviewCount: reviewCount is num
          ? reviewCount.toInt()
          : int.tryParse(reviewCount?.toString() ?? '') ?? 0,
    );
  }

  Map<String, Object?> toCacheMap() => {
    'id': id,
    'title': title,
    'author_name': author,
    'price_amount': price,
    'currency': currency,
    'file_type': fileType,
  };

  final int? id;
  final String title;
  final String author;
  final Color color;
  final String? price;
  final String? currency;
  final String? fileType;
  final String? coverUrl;
  final double averageRating;
  final int reviewCount;
}
