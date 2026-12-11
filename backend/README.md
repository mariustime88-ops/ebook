# API Application Livre

API Node.js / Express pour les comptes, le catalogue et les achats. Elle utilise
des tables dédiées préfixées `platform_` dans
MySQL et ne remplace ni ne supprime les tables déjà présentes dans `ebook`.

## Préparer MySQL

1. Copier `.env.example` vers `.env`, puis renseigner l’utilisateur et le mot
   de passe MySQL. Ne partagez et ne commitez jamais `.env`.
2. Créer une clé JWT forte. Dans PowerShell :

   ```powershell
   node -e "console.log(require('node:crypto').randomBytes(48).toString('base64url'))"
   ```

3. Vérifier la base choisie (`MYSQL_DATABASE=ebook`) et lire
   `src/db/migrations/001-platform-schema.sql`.
4. Appliquer les migrations après sauvegarde de la base :

   ```powershell
   npm install
   npm run db:migrate
   ```

   Les migrations SQL ne sont pas transactionnelles dans MySQL : une erreur
   peut laisser des tables déjà créées, sans supprimer les données. La migration
   La migration historique `003-fedapay-only.sql` retire les anciennes
   destinations de versement MTN MoMo ; les paiements utilisent maintenant SasPay.
5. Pour créer le premier administrateur, définir temporairement
   `ADMIN_INITIAL_EMAIL`, `ADMIN_INITIAL_DISPLAY_NAME` et un
   `ADMIN_INITIAL_PASSWORD` d’au moins 8 caractères dans `.env`, puis lancer :

   ```powershell
   npm run admin:create
   ```

   Retirer ensuite le mot de passe initial du fichier `.env`.
6. Démarrer l’API :

   ```powershell
   npm run dev
   ```

7. Lancer Flutter avec la même URL que celle autorisée par `CORS_ORIGINS` :

   ```powershell
   flutter run -d chrome --web-port=5013 --dart-define=API_BASE_URL=http://localhost:3000/api
   ```

   L’inscription est le premier écran. Un compte auteur peut déposer son fichier
   et une image de couverture depuis **Mes livres** ; le livre est publié
   immédiatement. La validation du compte auteur par un administrateur reste
   nécessaire avant tout dépôt. Les lecteurs peuvent voir le catalogue en ligne.
   Pour activer les catégories, filtres et tris du catalogue, appliquez aussi la
   migration `005-book-categories.sql` avec `npm run db:migrate` après une
   sauvegarde. Elle ajoute les dix catégories initiales et laisse les livres
   déjà présents sans catégorie jusqu’à leur modification.

   Sur un émulateur Android, remplacez `localhost` par `10.0.2.2`.
   L’autorisation HTTP sans TLS est limitée au manifeste Android de debug ;
   utilisez exclusivement HTTPS pour une version distribuée.

Pour créer un administrateur directement dans la base TiDB déjà déployée,
depuis PowerShell à la racine du dépôt, exécutez :

```powershell
.\backend\scripts\create-cloud-admin.ps1
```

Le script utilise l’hôte TiDB et la base `test` de ce déploiement. Il demande
l’utilisateur et le mot de passe TiDB, puis l’adresse e-mail, le nom affiché et
le mot de passe du nouvel administrateur. Les mots de passe sont saisis sans
être affichés et ne sont pas ajoutés à `.env`. TiDB doit autoriser l’adresse IP
publique actuelle de l’ordinateur. Ce script crée un compte administrateur
dans la base en ligne ; il ne copie pas les autres comptes ni les livres locaux.

## Hébergement gratuit pour tester l’application

Render ne propose pas de base MySQL gratuite. Son PostgreSQL gratuit expire au
bout de 30 jours et nécessiterait de réécrire les requêtes MySQL du backend.
Pour conserver ce backend, le Blueprint `render.yaml` déploie l’API sur Render
Free et utilise TiDB Cloud Starter en mode MySQL-compatible pour la base.
L’offre TiDB Starter inclut une enveloppe gratuite soumise à des quotas ; voir
les [limites Render Free](https://render.com/docs/free) et les
[quotas TiDB Starter](https://docs.pingcap.com/tidbcloud/select-cluster-tier/).

1. Créez une instance TiDB Cloud Starter **MySQL-compatible**, activez son
   endpoint public et notez son hôte, son port, sa base et son utilisateur.
   Dans la liste d’accès réseau de TiDB, autorisez les plages IP sortantes
   affichées dans **Connect > Outbound** sur le service Render ; n’ouvrez pas
   la base à toutes les adresses IP. TiDB impose TLS.
2. Depuis le dépôt GitHub lié à Render, créez un Blueprint et sélectionnez
   `render.yaml`. Dans les variables `MYSQL_HOST`, `MYSQL_DATABASE`,
   `MYSQL_USER` et `MYSQL_PASSWORD` du service, entrez les valeurs TiDB.
   Laissez `MYSQL_PORT=4000` et `MYSQL_SSL=true`. Render génère le `JWT_SECRET`.
   Définissez `SASPAY_SECRET_KEY` et `SASPAY_ENVIRONMENT=sandbox` pour tester
   les paiements SasPay sans débit réel.
3. Après le premier déploiement, exécutez depuis la racine du dépôt :

   ```powershell
   .\backend\scripts\copy-local-data.ps1
   ```

   Le script lit la base locale configurée dans `backend/.env`, demande les
   identifiants TiDB en saisie masquée et copie les comptes, livres, paramètres,
   commandes et fichiers sans afficher leur contenu. Les fichiers sont découpés
   en morceaux et conservés dans TiDB, pas sur le disque éphémère Render. Il
   refuse de remplacer des données déjà présentes dans la base cloud.
   Sauvegardez vos données avant cette opération. Le fichier
   `platform_users.sql` est une sauvegarde contenant des données personnelles
   et des empreintes de mots de passe : gardez-le local et ne le poussez pas sur
   GitHub.
4. Copiez l’URL publique HTTPS du service Render et générez l’APK en remplaçant
   l’adresse par exemple ci-dessous :

   ```powershell
   flutter build apk --release --dart-define=API_BASE_URL=https://VOTRE-API.onrender.com/api
   ```

   L’APK se trouvera dans `build\app\outputs\flutter-apk\app-release.apk`.

Render Free met le service en veille après une période d’inactivité ; le premier
réveil peut prendre environ une minute. Le client mobile patiente jusqu’à 90
secondes. Les documents et couvertures sont stockés en morceaux dans TiDB pour
survivre aux redémarrages de Render.

## Récupération du mot de passe

L’envoi du lien de réinitialisation utilise l’API e-mail Brevo. Pour l’activer,
créez une clé API Brevo et vérifiez une adresse d’expéditeur dans Brevo, puis
ajoutez `MAIL_API_KEY` et `MAIL_FROM_EMAIL` dans les variables du service Render.
Ne partagez pas la clé et ne l’ajoutez jamais au dépôt. `MAIL_FROM_NAME` peut
rester `Application Livre` ; Render fournit automatiquement l’URL publique de
l’API. Sans ces réglages, l’application indique que la récupération n’est pas
encore configurée. Le lien expire après 30 minutes et ne peut servir qu’une fois.

## Paiements SasPay

Les paiements de livres utilisent le checkout hébergé SasPay. Pour tester sans
débit réel, utilisez un compte sandbox SasPay (distinct du compte live), une
clé `sk_test_` et `SASPAY_ENVIRONMENT=sandbox`. Pour configurer la clé sans
l’afficher dans le terminal, exécutez depuis le dossier `backend` :

Référence : [documentation officielle SasPay](https://docs.saspay.me), notamment
le [mode sandbox](https://docs.saspay.me/sandbox.md) et le
[checkout hébergé](https://docs.saspay.me/api-reference/payments/checkout-create.md).

```powershell
.\scripts\configure-saspay.ps1
```

Le script demande l’environnement puis la clé en saisie masquée et vérifie que
leurs préfixes correspondent (`sk_test_` pour le sandbox, `sk_live_` pour le
live). Le sandbox est le défaut. Le mode live doit être choisi explicitement
et entraîne de vrais débits. N’enregistrez jamais la clé dans Flutter, Git ou
un message. Révoquez immédiatement toute clé qui a été partagée ou affichée
dans une capture, puis saisissez une nouvelle clé. Sans clé, l’API démarre
normalement mais le checkout indique que SasPay n’est pas configuré.

Le compte marchand SasPay reçoit les encaissements. Les montants, la devise,
la commission configurée et la référence de session sont conservés dans
`platform_orders`. L’achat n’est marqué payé qu’après une vérification serveur
auprès de SasPay : la session doit être payée, puis la transaction doit être
confirmée `SUCCESS`, entrante, et correspondre au montant et à la devise de la
commande. Le fichier privé n’est lisible qu’après cette confirmation. Le
sandbox ne débite pas d’argent réel. Si l’administrateur n’a pas défini de
commission, le taux appliqué est 0 %.

Après un paiement réussi, SasPay redirige vers `GET /api/payments/return`, qui
renvoie l’application Android vers `ebookpro://payment-return?orderId=...`.
L’application vérifie alors la commande auprès de l’API ; le retour navigateur
seul ne confirme jamais un paiement. Configurez l’URL publique HTTPS de l’API
dans `PUBLIC_API_URL` (ou laissez Render fournir `RENDER_EXTERNAL_URL`) pour
activer le retour vers l’application.

La part auteur est calculée, mais les reversements restent manuels : aucun
transfert automatique vers les auteurs n’est déclenché. Les webhooks, la production
automatique vers les auteurs et un DRM inviolable ne sont pas inclus dans cette première intégration.
Après confirmation de l’achat, l’application lit les fichiers PDF et DOCX dans
son lecteur intégré ; sur Android, elle peut conserver une copie chiffrée dans
son espace privé pour la lecture hors connexion. Cette mesure n’empêche pas
l’extraction depuis un appareil compromis. Avant d’activer la production, configurer et tester
le compte marchand, déployer l’API sous HTTPS et vérifier les exigences
SasPay pour les paiements et reversements.

## Fonctionnalites lecteur et auteur

Apres une sauvegarde de la base, appliquez la migration
`006-reader-engagement.sql` avec `npm run db:migrate` pour activer les favoris,
les avis, les notifications et la synchronisation de la progression de lecture.
Les avis sont reserves aux lecteurs ayant achete le livre. La progression
synchronisee concerne la position PDF/DOCX ; les annotations restent locales.

Routes ajoutees :

- `GET /api/favorites`, `POST /api/favorites/:id` et
  `DELETE /api/favorites/:id`
- `GET` et `POST /api/books/:id/reviews`
- `GET /api/notifications`, `PATCH /api/notifications/:id/read` et
  `PATCH /api/notifications/read-all`
- `GET` et `PUT /api/reader/progress/:bookId`
- `GET /api/author/dashboard` et `GET /api/admin/dashboard`

## Routes disponibles

- `GET /api/health/live` et `GET /api/health/ready`
- `POST /api/auth/register` — comptes lecteur et auteur ; les auteurs attendent
  l’activation d’un administrateur
- `POST /api/auth/login` et `GET /api/auth/me`
- `PATCH /api/auth/profile` — changement d’e-mail et/ou de mot de passe
- `POST /api/auth/forgot-password` — envoi du lien de récupération
- `GET /api/auth/reset-password` — formulaire sécurisé de nouveau mot de passe
- `GET /api/books` — catalogue approuvé ; accepte `categoryId`, `fileType`
  (`pdf` ou `docx`), `minPrice`, `maxPrice` et `sort` (`newest` ou
  `best_sellers`)
- `GET /api/categories` — catégories actives pour le catalogue et les auteurs
- `GET /api/books/:id/cover` — couverture publique
- `POST /api/payments/checkout` — création ou reprise d’un checkout SasPay
- `GET /api/payments/return` — retour SasPay vers l’application Android
- `GET /api/payments/orders/:id` — vérification serveur de la transaction
- `GET /api/purchases` et `GET /api/purchases/:bookId/file` — bibliothèque et
  téléchargement après achat confirmé
- `GET /api/author/books` et `POST /api/author/books` — soumission PDF/DOCX
- `GET /api/admin/users`, `PATCH /api/admin/users/:id/status`
- `GET /api/admin/books` — livres publiés
- `GET`, `POST /api/admin/categories` et
  `PATCH /api/admin/categories/:id` — gérer les catégories
- `GET /api/admin/books/:id/file` — téléchargement pour imprimer
- `DELETE /api/admin/books/:id` — retrait du catalogue
- `GET /api/admin/dashboard`
- `GET /api/admin/settings/commission` et
  `PUT /api/admin/settings/commission`
- `GET /api/admin/settings/payment-provider` — statut de configuration SasPay

Les documents et couvertures sont conservés dans TiDB, hors des dossiers servis
publiquement. L’API vérifie les signatures PDF, la structure DOCX et les formats
JPG/PNG/WebP des couvertures ; les documents sont limités à 25 Mo et les
couvertures à 5 Mo.

Au premier lancement, l'application affiche l'inscription ; un compte lecteur
est activé immédiatement et donne accès à l'accueil. Les comptes auteurs restent
en attente de validation et ne peuvent pas déposer de livres avant leur
activation par un administrateur. Les livres déposés par un auteur validé
apparaissent directement dans le catalogue ; l’administrateur peut les retirer.

Il n’existe plus d’écran ou de route de paiement MTN MoMo. Le statut de paiement
est confirmé par SasPay côté serveur ; le retour navigateur seul ne suffit pas.

## Tests

```powershell
npm test
```
