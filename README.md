# KDesk

**English** · [Français](README.fr.md)

Your Windows PC on your phone or tablet, with AnyDesk-style controls.
KDesk is a personal fork of Moonlight ([iOS](https://github.com/moonlight-stream/moonlight-ios), [Android](https://github.com/moonlight-stream/moonlight-android)).

## You need

- A PC running [Sunshine](https://github.com/LizardByte/Sunshine)
- **iPhone or iPad**: iOS 15 or later, [SideStore](https://sidestore.io), and a free GitHub account to download the app
- **Android**: 5.0 or later (the Android version is new and little tested)

## Install

First, install Sunshine on the PC and create its login.

### Android

1. On this page, open [**Releases**](../../releases) and download `KDesk.apk`.
2. Open it on the phone and allow the installation.

### iPhone and iPad

1. On this page, open **Actions**, the **IPA** workflow, then its latest successful run on the `anydesk` branch.
2. Download the **KDesk** file at the bottom and unzip it: you get `KDesk.ipa`.
3. Open `KDesk.ipa` with SideStore.

## Connect

1. Open KDesk on the same network as the PC.
2. Tap your PC. KDesk shows a PIN.
3. Type the PIN in Sunshine (`https://localhost:47990`, **PIN** tab).
4. Tap **Desktop** or any app. Tapping what is already running resumes it; press and hold to quit it.

## In a session

| Do this | To |
|---|---|
| Swipe from the **left or right** edge, keep your finger down, slide to a bubble, release | Use the menu |
| Choose the last bubble, **Close session** | Disconnect |
| Pinch | Zoom |
| Tap with three fingers | Middle click |
| Tap, touch again and slide (trackpad mode) | Drag a window |

The phone can be held upright or sideways.
If you switch apps, you come back to the same PC screen (iOS keeps the session open for about 30 seconds, then restarts it; Android reconnects).

The menu has:

- **Remote monitor**: screen 1, 2 or 3 of the PC
- **Keyboard and gamepad**: keyboard, on-screen gamepad, paste the phone's text on the PC
- **Free mouse (for games)**: on Desktop, the pointer otherwise stays on the screen you see
- **Actions**: Task Manager, Alt+Tab, Start menu, File Explorer, show desktop, lock, close window
- **Session settings**: statistics
- **Close session**

The menu labels are in French.

## Build

GitHub Actions builds both apps, no Mac needed: [iOS](.github/workflows/ci.yml) (unsigned IPA) and [Android](.github/workflows/android.yml) (APK, code in [`android/`](android)).

## License

[GPLv3](LICENSE.txt), like Moonlight. All the streaming work is [Moonlight's](https://github.com/moonlight-stream).
KDesk is not affiliated with Moonlight or AnyDesk.
