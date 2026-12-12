# KDesk

[English](README.md) · **Français**

Votre PC Windows sur votre téléphone ou tablette, avec des commandes façon AnyDesk.
KDesk est une variante personnelle de Moonlight ([iOS](https://github.com/moonlight-stream/moonlight-ios), [Android](https://github.com/moonlight-stream/moonlight-android)).

## Il faut

- Un PC avec [Sunshine](https://github.com/LizardByte/Sunshine)
- **iPhone ou iPad** : iOS 15 ou plus récent, [SideStore](https://sidestore.io), et un compte GitHub gratuit pour télécharger l'application
- **Android** : 5.0 ou plus récent (la version Android est neuve et peu essayée)

## Installer

D'abord, installez Sunshine sur le PC et créez son identifiant.

### Android

1. Sur cette page, ouvrez [**Releases**](../../releases) et téléchargez `KDesk.apk`.
2. Ouvrez-le sur le téléphone et autorisez l'installation.

### iPhone et iPad

1. Sur cette page, ouvrez **Actions**, le workflow **IPA**, puis sa dernière exécution réussie sur la branche `anydesk`.
2. Téléchargez le fichier **KDesk** en bas de page et décompressez-le : vous obtenez `KDesk.ipa`.
3. Ouvrez `KDesk.ipa` avec SideStore.

## Se connecter

1. Ouvrez KDesk sur le même réseau que le PC.
2. Touchez votre PC. KDesk affiche un code PIN.
3. Saisissez ce code dans Sunshine (`https://localhost:47990`, onglet **PIN**).
4. Touchez **Desktop** ou une application. Toucher ce qui tourne déjà reprend la session ; un appui long permet de quitter.

## Pendant une session

| Geste | Effet |
|---|---|
| Glisser depuis le bord **gauche ou droit**, garder le doigt, aller sur une bulle, relâcher | Utiliser le menu |
| Choisir la dernière bulle, **Fermer la session** | Se déconnecter |
| Pincer | Zoomer |
| Toucher avec trois doigts | Clic du milieu |
| Toucher, reposer le doigt et glisser (mode pavé tactile) | Déplacer une fenêtre |

Le téléphone peut être tenu droit ou couché.
Si vous changez d'application, vous revenez sur le même écran du PC (iOS garde la session ouverte environ 30 secondes puis la relance ; Android se reconnecte).

Le menu contient :

- **Moniteur distant** : écran 1, 2 ou 3 du PC
- **Clavier et manette** : clavier, manette à l'écran, coller sur le PC le texte du téléphone
- **Souris libre (pour les jeux)** : sur le Bureau, sinon le pointeur reste sur l'écran affiché
- **Actions** : gestionnaire des tâches, Alt+Tab, menu Démarrer, explorateur de fichiers, bureau, verrouillage, fermer la fenêtre
- **Paramètres de session** : statistiques
- **Fermer la session**

## Compiler

GitHub Actions fabrique les deux applications, sans Mac : [iOS](.github/workflows/ci.yml) (IPA non signé) et [Android](.github/workflows/android.yml) (APK, code dans [`android/`](android)).

## Licence

[GPLv3](LICENSE.txt), comme Moonlight. Tout le travail de streaming vient de [Moonlight](https://github.com/moonlight-stream).
KDesk n'est affilié ni à Moonlight ni à AnyDesk.
