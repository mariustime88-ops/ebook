# Ebook Pro — application de lecture

Prototype Flutter d'une plateforme de lecture de livres numériques.

## Lancer l'application dans Chrome

1. Ouvrir le dossier du projet dans Visual Studio Code.
2. Ouvrir un terminal dans Visual Studio Code.
3. Redémarrer Visual Studio Code après l'installation de Flutter, puis exécuter :

```powershell
flutter doctor
flutter run -d chrome --web-port=5013 --dart-define=API_BASE_URL=http://localhost:3000/api
```

Au premier lancement, l'inscription s'affiche. Après création d'un compte
lecteur, l'accueil s'ouvre ; un auteur doit d'abord être validé par un
administrateur. Un compte existant peut choisir « J'ai déjà un compte ».

## API et configuration locale

Un backend Node.js / Express est disponible dans [`backend/`](./backend).
L'application Flutter commence par l'inscription ou la connexion ; la page
d'accueil n'est accessible qu'après connexion. Elle peut ensuite charger le
catalogue serveur, déposer des livres PDF/DOCX et gérer la modération. Les tables
`platform_` ont été créées dans la base `ebook`, qui était vide. Consultez
[`backend/README.md`](./backend/README.md) pour le démarrage du serveur et la
création sécurisée du premier administrateur.
Le catalogue permet également de filtrer par catégorie, format et prix, puis de
trier par nouveautés ou meilleures ventes. Les auteurs choisissent une catégorie
au dépôt ; l’administrateur peut ajouter, renommer et désactiver les catégories.
Avant d’utiliser ces filtres, appliquez la nouvelle migration avec
`npm --prefix backend run db:migrate` après avoir sauvegardé la base.

Les achats passent par SasPay. Pour tester sans débit réel, configurez une clé
`sk_test_` d’un compte sandbox SasPay dans `backend/.env` et redémarrez l’API.
Le backend vérifie la session, la transaction, son montant et sa devise avant
de confirmer l’achat et d’autoriser l’accès au livre. Le mode live nécessite
une clé `sk_live_` et un choix explicite de l’environnement; il débite
réellement les clients.

Les paiements passent uniquement par SasPay. Les commissions sont calculées,
mais les versements aux auteurs restent manuels ; sans taux configuré, la
commission est de 0 %. Les webhooks, les virements automatiques et un DRM
inviolable ne sont pas inclus. Après confirmation d'un achat, les lecteurs
peuvent ouvrir les livres PDF et DOCX dans le lecteur intégré. Sur Android, la
première ouverture en ligne enregistre une copie chiffrée dans l'espace privé de
l'application pour la lecture hors connexion avec le même compte. Il n'y a pas
d'action d'export ou de partage. Pour les essais actuels, Android autorise les
captures et enregistrements d'écran afin de faciliter le support. La lecture
hors connexion n'est pas disponible dans le navigateur. Révoquez toute clé
affichée dans une capture et configurez la nouvelle depuis le script de saisie
masquée. Voir
[`backend/README.md`](./backend/README.md) pour configurer le mode sandbox.

Le lecteur propose aussi la lecture audio des PDF et DOCX contenant du texte,
la reprise à la dernière position et des surlignages en six couleurs. Dans les
réglages audio, le lecteur permet de choisir une voix femme ou homme et de
régler son volume ; la voix disponible et sa qualité dépendent du moteur vocal
installé sur l'appareil. La narration suit la page ou le paragraphe affiché.
Les annotations sont conservées sur l'appareil. Un PDF composé uniquement
d'images ne peut pas être lu ni surligné sans reconnaissance de texte (OCR).

Pour pointer Flutter vers une autre adresse d'API, utilisez
`--dart-define=API_BASE_URL=https://votre-serveur/api`. La valeur par défaut est
`http://localhost:3000/api`, pratique sur le navigateur de développement local.
Pour compiler l'APK Android de test connectee a Render, utilisez :

```powershell
flutter build apk --release --dart-define=API_BASE_URL=https://application-livre-api-mariustime88.onrender.com/api
```

Le fichier se trouve dans `build\app\outputs\flutter-apk\app-release.apk`.
Cette version de test utilise la cle de signature debug locale et n'est pas
destinee au Play Store.

## Vérifier le code

```powershell
flutter analyze
flutter test
```

Les lecteurs et auteurs peuvent aussi enregistrer des favoris, et les lecteurs
ayant achete un livre peuvent publier ou modifier un avis. Les notifications
signalent les achats, les avis et l'activation d'un compte auteur. Les tableaux
de bord affichent les statistiques de vente de l'administrateur et de chaque
auteur. La position de lecture PDF/DOCX est synchronisee avec le compte pour
reprendre sur un autre appareil. Pour activer ces fonctionnalites, sauvegardez
la base puis appliquez la migration `006-reader-engagement.sql` avec
`npm --prefix backend run db:migrate`. Les annotations restent locales.

## Lancer sur Android

Android Studio et le SDK Android ne sont pas encore installés. Il faudra les
installer et accepter les licences Android avant de pouvoir lancer l'application
sur un téléphone ou un émulateur.

Les images d'origine et le cahier des charges sont conservés à la racine du projet.
