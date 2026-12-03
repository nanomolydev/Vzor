<p align="center">
  <img src="brand/vzor-icon.png" width="128" height="128" alt="Vzor">
</p>

<h1 align="center">Vzor</h1>

<p align="center">
  An unofficial client for <b>kinogo-films.vip</b> on iPhone, Android, Mac, Windows and Linux.<br>
  Catalog, search, player, a synced watchlist, downloads, and watching together with voice chat.
</p>

<p align="center">
  <a href="https://github.com/nanomolydev/vzor/releases/tag/flutter-latest"><b>Download · Скачать</b></a> ·
  <a href="https://nanomolydev.github.io/vzor/">Website · Сайт</a>
</p>

<details open>
<summary><b>English</b></summary>

### Features

- **Catalog and search.** Home page collections, genres, years and studios. Search forgives typos and the wrong keyboard layout.
- **mpv-based player.** Picks a working source (CCDN, KINOGO or ACDN), switches to another one when a source fails and reconnects after network drops. Dubs, quality up to 1080p, resume where you stopped, auto-play of the next episode, a "Skip intro" button.
- **Watchlist.** "Watching", "Plan to watch", "Completed" and "Dropped", with filters, sorting, stats, history and watched-episode marks.
- **Sync.** Sign in with email, and the watchlist and history stay the same on every device, updated within seconds.
- **Downloads.** Films and whole seasons for offline viewing, with pause and resume. An episode can be watched while it is still downloading.
- **Wi-Fi transfer.** Send a downloaded video to another of your devices; it shows up in its Downloads right away.
- **Watch together.** Rooms keep playback in sync for everyone, even when friends use different players. Voice chat with neural noise suppression; the film gets quieter while someone speaks and pauses on long talks.
- **Picture in picture** on computers: the window becomes a small video above all others.
- **Updates.** The app tells you about a new version and installs it.

### Installation

All builds are in the [`flutter-latest` release](https://github.com/nanomolydev/vzor/releases/tag/flutter-latest), updated with every release.

| Platform | File | How to install |
|---|---|---|
| iPhone, iPad | `Vzor-ios-unsigned.ipa` | With [LiveContainer](https://github.com/khanhduytran0/LiveContainer): Sources → "+" → `https://raw.githubusercontent.com/nanomolydev/vzor/main/apps-flutter.json` |
| Android | `Vzor-android-arm64.apk` | Open the file on the phone and allow the install. Older 32-bit phones: `armv7` |
| Mac | `Vzor-macos.dmg` | Drag to Applications. The build is unsigned, so open it the first time with right-click → Open |
| Windows | `Vzor-windows.zip` | Unpack and run `vzor.exe` |
| Linux | `Vzor-linux-x64.tar.gz` | Unpack and run `bundle/vzor`. Video needs mpv: `sudo apt install libmpv2` |

### How it works

Vzor does not host or distribute any video. It does what a browser does on kinogo-films.vip, in a more convenient shell:

1. **Site pages** load in a hidden built-in browser to pass Cloudflare protection. If the site asks for an "I'm not a robot" check, the app shows it as is. Linux has no built-in browser, so pages are requested directly.
2. **Video** comes from the same players that are embedded on the site (CCDN, KINOGO, ACDN) and plays through [mpv](https://mpv.io) ([media_kit](https://github.com/media-kit/media-kit)).
3. **Sync** stores only your lists and watch progress in [Supabase](https://supabase.com); no video goes there. You can use your own free Supabase project instead of the shared one: [guide](supabase/README.md).
4. **Wi-Fi transfer** goes directly between your devices on the same network. Devices find each other through the account's sync channel.
5. **Watch together** sends only playback state, chat and voice between friends (voice over WebRTC). When friends play different versions of a video, the app compares the loudness of their sound to find the same scene.

Stack: Flutter (Dart), `flutter_inappwebview`, `media_kit`, `flutter_webrtc` with RNNoise, Supabase (REST and Realtime), Shorebird for updates.

#### Layout

```
app/                 the Flutter app
  lib/core/          site, players, sync, downloads, transfer, rooms, voice
  lib/ui/            screens
  test/              tests
brand/               logo and marks (SVG)
docs/                the website (GitHub Pages)
apps-flutter.json    LiveContainer source for Vzor
KinoGo/, project.yml the first iOS version in Swift (no longer developed)
apps.json            LiveContainer source for the old version
```

#### Building

Requires Flutter 3.47 or newer.

```sh
cd app
flutter pub get
flutter run                      # on a connected device
flutter build apk --release      # Android
flutter build ios --no-codesign  # iPhone (needs a Mac)
flutter build macos | windows | linux
```

[GitHub Actions](.github/workflows/flutter.yml) builds all five platforms.

### Disclaimer

- **Vzor is an unofficial client.** The project is not affiliated with kinogo-films.vip, its owners, or the players embedded on the site.
- **The app does not store, upload or distribute films or series.** The catalog, descriptions, posters and video are loaded from the site and its players onto the user's device, just as in a browser.
- **The site's owners are responsible for its content.** If you are a rights holder, contact the site. If you believe something in this repository infringes your rights, open an issue.
- **Downloads are for personal viewing only.**
- All product names, logos and trademarks are the property of their respective owners and are used for identification only.

</details>

<details>
<summary><b>Русский</b></summary>

<p>Неофициальный клиент сайта <b>kinogo-films.vip</b> для iPhone, Android, Mac, Windows и Linux.<br>
  Каталог, поиск, плеер, «Моё» с синхронизацией, загрузки и совместный просмотр с голосовым чатом.</p>

### Что умеет

- **Каталог и поиск.** Главная с подборками, жанры, годы, студии. Поиск прощает опечатки и неправильную раскладку.
- **Плеер на mpv.** Сам выбирает рабочий источник (CCDN, KINOGO или ACDN), переключается на другой, если один не отвечает, и переподключается при обрывах связи. Озвучка, качество до 1080p, продолжение с места, где остановился, автоматическая следующая серия, кнопка «Пропустить заставку».
- **«Моё».** Статусы «Смотрю», «Буду смотреть», «Просмотрено», «Брошено», фильтры, сортировка, статистика, история, отметки просмотренных серий.
- **Синхронизация.** Вход по почте, «Моё» и история одинаковые на всех устройствах и обновляются за секунды.
- **Загрузки.** Фильмы и целые сезоны для просмотра без интернета, с паузой и докачкой. Серию можно смотреть, пока она ещё скачивается.
- **Передача по Wi-Fi.** Скачанное видео отправляется на другое своё устройство и сразу появляется в «Загрузках».
- **Совместный просмотр.** Комнаты держат видео синхронным у всех, даже если у друзей разные плееры. Голосовой чат с шумоподавлением на нейросети: фильм становится тише, пока кто-то говорит, и встаёт на паузу при долгом разговоре.
- **Картинка в картинке** на компьютерах: окно становится маленьким видео поверх всех окон.
- **Обновления.** Приложение само сообщает о новой версии и ставит её.

### Установка

Все сборки лежат в [релизе `flutter-latest`](https://github.com/nanomolydev/vzor/releases/tag/flutter-latest), он обновляется с каждым выпуском.

| Платформа | Файл | Как поставить |
|---|---|---|
| iPhone, iPad | `Vzor-ios-unsigned.ipa` | Через [LiveContainer](https://github.com/khanhduytran0/LiveContainer): Sources → «+» → `https://raw.githubusercontent.com/nanomolydev/vzor/main/apps-flutter.json` |
| Android | `Vzor-android-arm64.apk` | Открыть файл на телефоне и разрешить установку. Для старых 32-битных телефонов есть `armv7` |
| Mac | `Vzor-macos.dmg` | Перетащить в «Программы». Сборка без подписи, поэтому первый запуск через правый клик → «Открыть» |
| Windows | `Vzor-windows.zip` | Распаковать и запустить `vzor.exe` |
| Linux | `Vzor-linux-x64.tar.gz` | Распаковать и запустить `bundle/vzor`. Для видео нужен mpv: `sudo apt install libmpv2` |

### Как это работает

Vzor не хранит и не раздаёт видео. Он делает то же, что браузер на kinogo-films.vip, только в удобной оболочке:

1. **Страницы сайта** загружаются в скрытом встроенном браузере, чтобы пройти защиту Cloudflare. Если сайт просит проверку «я не робот», приложение показывает её как есть. На Linux встроенного браузера нет, и страницы запрашиваются напрямую.
2. **Видео** берётся из тех же плееров, что встроены на сайте (CCDN, KINOGO, ACDN), и играет через [mpv](https://mpv.io) ([media_kit](https://github.com/media-kit/media-kit)).
3. **Синхронизация** хранит только твои списки и прогресс просмотра в [Supabase](https://supabase.com). Видео туда не попадает. Можно подключить свой бесплатный проект Supabase вместо общего: [инструкция](supabase/README.md).
4. **Передача по Wi-Fi** идёт напрямую между твоими устройствами в одной сети. Устройства находят друг друга через канал синхронизации аккаунта.
5. **Совместный просмотр** передаёт между друзьями только состояние плеера, чат и голос (голос через WebRTC). Если у друзей разные версии видео, приложение сравнивает громкость их звука и находит ту же сцену.

Стек: Flutter (Dart), `flutter_inappwebview`, `media_kit`, `flutter_webrtc` с RNNoise, Supabase (REST и Realtime), Shorebird для обновлений.

#### Структура

```
app/                 приложение на Flutter
  lib/core/          сайт, плееры, синхронизация, загрузки, передача, комнаты, голос
  lib/ui/            экраны
  test/              тесты
brand/               знак и логотипы (SVG)
docs/                сайт (GitHub Pages)
apps-flutter.json    источник LiveContainer для Vzor
KinoGo/, project.yml первая версия для iOS на Swift (больше не развивается)
apps.json            источник LiveContainer для старой версии
```

#### Сборка

Нужен Flutter 3.47 или новее.

```sh
cd app
flutter pub get
flutter run                      # на подключённом устройстве
flutter build apk --release      # Android
flutter build ios --no-codesign  # iPhone (нужен Mac)
flutter build macos | windows | linux
```

Все пять платформ собирает [GitHub Actions](.github/workflows/flutter.yml).

### Важно

- **Vzor: неофициальный клиент.** Проект никак не связан с kinogo-films.vip, его владельцами или плеерами, которые встроены на сайт.
- **Приложение не хранит, не загружает на свои серверы и не раздаёт фильмы и сериалы.** Каталог, описания, постеры и видео загружаются с сайта и его плееров на устройство пользователя, так же как в браузере.
- **За содержимое сайта отвечают его владельцы.** Если ты правообладатель, обращайся к сайту. Если считаешь, что что-то в этом репозитории нарушает твои права, открой issue.
- **Загрузки предназначены для личного просмотра.**
- Все названия продуктов, логотипы и товарные знаки принадлежат их владельцам и используются только для обозначения.

</details>
