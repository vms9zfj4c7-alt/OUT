# OUT (Boîte à outils fichiers & transfert iOS)

Application iPhone / iPad (**iOS 16+**, **SwiftUI**, **Network**, **QuickLook**, **PhotosUI**, architecture modulaire **MVVM**) conçue pour regrouper vos utilitaires de transfert, récupération et gestion de fichiers, et accueillir de nouveaux outils au fur et à mesure.

---

## Outils disponibles

### 1. Client FTP (`Tools/FTP/`)
- Connexion directe par **adresse IP / hôte**, **port** (`21` par défaut), **identifiant**, **mot de passe** et dossier initial.
- Gestion des **serveurs favoris** enregistrés localement pour se reconnecter en un appui.
- Mode passif (`PASV` / `EPSV`) avec option **Forcer l'IP hôte en mode passif (NAT)** pour les serveurs derrière routeur/box.
- Navigation par dossiers (`CWD`, `Parent`, fil d'Ariane cliquable), tri (`Nom`, `Taille`, `Date`), création de dossier (`MKD`), renommage (`RNFR`/`RNTO`) et suppression (`DELE`/`RMD`).
- **Barre de recherche intégrée** : filtrage instantané dans le dossier courant ou recherche récursive dans les sous-dossiers.
- **Envoi & Récupération en streaming** (`64 Ko` par bloc) :
  - Récupérer n'importe quel fichier distant vers le **Coffre Local OUT** (avec barre de progression, annulation et aperçu immédiat).
  - Envoyer un fichier depuis **Fichiers iPhone**, **Photothèque** ou le **Coffre Local OUT**.
- **Journal protocole FTP** consultable à tout moment (`CMD` / `RSP`, mot de passe masqué).

### 2. Coffre Local OUT (`Tools/LocalFiles/`)
- Stockage dans `Documents/` visible directement dans l'application **Fichiers** d'Apple (`Sur mon iPhone > OUT`).
- Barre de recherche, tri, sous-dossiers, import multiple depuis Fichiers iPhone / Photothèque, aperçu natif **QuickLook** (`PDF`, images, vidéos, texte, archives), **Partage iOS** et envoi direct vers le serveur FTP connecté.

### 3. Testeur IP & Port (`Tools/NetworkProbe/`)
- Affiche en temps réel l'adresse IP Wi-Fi de l'iPhone et détecte la présence d'un VPN actif.
- Teste la joignabilité TCP directe sur n'importe quelle paire `IP:Port` (ex. `21`, `1337`, `22`, `80`, `8888`) avec mesure de latence en millisecondes et diagnostic précis (`Réseau local iOS bloqué`, `Port refusé`, `Hôte introuvable`).

### 4. Architecture modulaire (`Tools/Registry/ToolRegistry.swift`)
Chaque futur outil (serveur Wi-Fi HTTP, SFTP, scanner réseau, etc.) peut être ajouté comme module autonome dans `OUT_App/Tools/` et enregistré dans `ToolRegistry`.

---

## Compilation IPA via GitHub Actions (sans Mac)

1. Poussez le contenu de ce dossier (`OUT`) dans un dépôt GitHub sur la branche `main`.
2. Le workflow `.github/workflows/build-ipa.yml` génère `OUT.xcodeproj` via `xcodegen generate`, compile l'application en `Release` pour iOS 16.0+, produit l'artefact **`OUT-unsigned-ipa`** et publie `OUT-unsigned.ipa` dans la Release `latest`.
3. Installez `OUT-unsigned.ipa` sur votre iPhone avec **Sideloadly**, **AltStore** ou **SideStore**.
