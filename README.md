<p align="center">
  <img src="brand/vzor-icon.png" width="128" height="128" alt="Vzor">
</p>

<h1 align="center">Vzor</h1>

<p align="center">
  <a href="https://t.me/vzor_app"><img src="https://img.shields.io/badge/Telegram-@vzor__app-26A5E4?logo=telegram&logoColor=white" alt="Telegram: @vzor_app"></a>
</p>

<p align="center">
  <b>Бесплатное приложение для фильмов, сериалов, мультфильмов и аниме.</b><br>
  iPhone, Android, телевизоры, Mac, Windows и Linux. Без рекламы и подписок, с открытым кодом.
</p>

<p align="center">
  <a href="#скачать"><b>Скачать</b></a> ·
  <a href="https://nanomolydev.github.io/Vzor/">Сайт</a> ·
  <a href="#как-выглядит">Как выглядит</a> ·
  <a href="#что-умеет">Что умеет</a> ·
  <a href="#частые-вопросы">Вопросы</a> ·
  <a href="#для-разработчиков">Для разработчиков</a> ·
  <a href="#важно">Важно</a>
</p>

---

## Скачать

Нажми на файл для своего устройства, скачается последняя версия.

| Устройство | Файл | Как поставить |
|---|---|---|
| **Android-телефон** | [**arm64.apk**](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-android-arm64.apk) | Открой файл и разреши установку. Не ставится на старый телефон: возьми [armv7.apk](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-android-armv7.apk) |
| **Телевизор или приставка** на Android | [**tv.apk**](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-android-tv.apk) | Перенеси файл на телевизор и открой. Он в три раза легче, в нём нет только голосовой связи в комнатах |
| **iPhone, iPad** | [**.ipa**](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-ios-unsigned.ipa) | Нужен LiveContainer или своя подпись, [шаги ниже](#iphone-и-ipad) |
| **Mac** | [**.dmg**](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-macos.dmg) или [.pkg](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-macos.pkg) | DMG: перетащи Vzor в «Программы». PKG: обычный установщик. Не открывается: [что делать](#mac-не-даёт-открыть) |
| **Windows** | [**setup.exe**](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-windows-setup.exe) | Запусти установщик, права администратора не нужны. Без установки: [.zip](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-windows.zip) |
| **Linux** | [**.AppImage**](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-linux-x86_64.AppImage) | Разреши запуск (`chmod +x`) и открой. Ещё есть [.deb](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-linux-amd64.deb), [.flatpak](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-linux-x86_64.flatpak) и [.tar.gz](https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-linux-x64.tar.gz) |

О новых версиях приложение сообщает само. Прошлые версии и списки изменений: [все релизы](https://github.com/nanomolydev/Vzor/releases).

### Одной командой

**Windows** (PowerShell):

```powershell
irm https://nanomolydev.github.io/Vzor/install.ps1 | iex
```

**Linux** (терминал):

```sh
curl -fsSL https://nanomolydev.github.io/Vzor/install.sh | sh
```

### iPhone и iPad

**Через [LiveContainer](https://github.com/khanhduytran0/LiveContainer):**

1. Открой вкладку Sources и нажми «+».
2. Вставь адрес: `https://raw.githubusercontent.com/nanomolydev/vzor/main/apps-flutter.json`
3. Выбери Vzor и установи. Новые версии появятся там же.

**Со своим сертификатом:** открой `.ipa` в ESign, Feather, Scarlet или Sideloadly, они подпишут его сами.

### Mac не даёт открыть

У сборки нет подписи Apple, поэтому в первый раз macOS её останавливает. Нажми на Vzor правой кнопкой и выбери «Открыть». Если не помогло: Системные настройки → «Конфиденциальность и безопасность» → внизу «Всё равно открыть».

## Как выглядит

<p align="center">
  <img src="docs/shots/tv-home.jpg" width="49%" alt="Главная на телевизоре">
  <img src="docs/shots/tv-title.jpg" width="49%" alt="Страница сериала на телевизоре: просмотр, список и своя оценка">
</p>
<p align="center">
  <img src="docs/shots/search.jpg" width="30%" alt="Поиск на телефоне">
  <img src="docs/shots/series.jpg" width="30%" alt="Страница сериала на телефоне">
</p>
<p align="center">Сверху телевизор, снизу телефон.</p>

## Что умеет

**Искать**
- Каталог с подборками, жанрами и годами. Поиск прощает опечатки и неправильную раскладку.
- ИИ-поиск: опиши фильм своими словами или попроси похожее на то, что понравилось.

**Смотреть**
- Выбор озвучки и качества, продолжение с того же места, следующая серия сама, кнопка «Пропустить заставку».
- Работает почти на любом интернете, даже на медленном: качество подстраивается под скорость.
- Картинка в картинке на телефоне и компьютере, управление пультом на телевизоре.
- Трансляция на телевизор в той же сети (DLNA и Chromecast). Это первая версия.

**Смотреть вместе**
- Комната по ссылке: видео у всех идёт одновременно, пауза общая.
- Чат и голосовая связь с шумоподавлением, можно без наушников.

**Вести свои списки**
- «Смотрю», «Буду смотреть», «Просмотрено», «Брошено», свои оценки, счётчик пересмотров, статистика и история.
- Вход по почте: списки и прогресс одинаковые на всех устройствах.
- Перенос списков, оценок и серий из AniNet по нику.

**Скачивать**
- Фильмы и целые сезоны для просмотра без интернета, с паузой и докачкой.
- Передача скачанного по Wi-Fi на другое своё устройство.

Ещё на странице фильма есть музыка из него и комментарии.

## Частые вопросы

**Это правда бесплатно?** Да, полностью. Ни подписок, ни платных функций.

**Нужна ли регистрация?** Нет. Вход по почте нужен, только чтобы списки были одинаковыми на разных устройствах.

**Видео не идёт. Что делать?** Выбери другой плеер в меню плеера. Не помогло: «Профиль» → «Сообщить о проблеме».

**Куда писать?** В [Telegram](https://t.me/vzor_app) или в [задачи на GitHub](https://github.com/nanomolydev/Vzor/issues/new).

## Для разработчиков

<details>
<summary><b>Как это работает</b></summary>

Vzor не хранит и не раздаёт видео. Он делает то же, что браузер на сайте с фильмами, только в удобной оболочке:

1. **Страницы сайта** загружаются во встроенном браузере. Если сайт просит проверку «я не робот», приложение показывает её как есть. На Linux встроенного браузера нет, и страницы запрашиваются напрямую.
2. **Видео** берётся из тех же плееров, что встроены на сайте (CCDN, KINOGO), и играет через [mpv](https://mpv.io) ([media_kit](https://github.com/media-kit/media-kit)).
3. **Торрент** работает на [libtorrent](https://www.libtorrent.org) прямо в приложении. Раздачи ищутся по названию и году фильма в открытых каталогах. Сначала скачиваются куски, нужные для текущего места в фильме, а встроенный сервер отдаёт их плееру как обычное видео.
4. **Синхронизация** хранит только твои списки и прогресс просмотра в [Supabase](https://supabase.com). Видео туда не попадает. Можно подключить свой бесплатный проект Supabase вместо общего: [инструкция](supabase/README.md).
5. **Передача по Wi-Fi** идёт напрямую между твоими устройствами в одной сети. Устройства находят друг друга через канал синхронизации аккаунта.
6. **Совместный просмотр** передаёт между друзьями только состояние плеера, чат и голос (голос через WebRTC). Если у друзей разные версии видео, приложение сравнивает громкость их звука и находит ту же сцену.

Стек: Flutter (Dart), `flutter_inappwebview`, `media_kit`, libtorrent (C++, своя обёртка в `app/native/torrent`), `flutter_webrtc` с RNNoise, Supabase (REST и Realtime), Shorebird для обновлений.

</details>

<details>
<summary><b>Структура проекта</b></summary>

```
app/                 приложение на Flutter
  lib/core/          сайт, плееры, синхронизация, загрузки, передача, комнаты, голос
  lib/ui/            экраны
  native/torrent/    торрент-движок: обёртка над libtorrent и сборка для каждой платформы
  test/              тесты
brand/               знак и логотипы (SVG)
docs/                сайт (GitHub Pages)
apps-flutter.json    источник LiveContainer для Vzor
```

</details>

<details>
<summary><b>Сборка</b></summary>

Нужен Flutter 3.47 или новее. Торрент-движок собирается отдельно скриптом под свою платформу (`app/native/torrent/build-*.sh`). Без него приложение работает, только без TORRENT.

```sh
cd app
flutter pub get
flutter run                      # на подключённом устройстве
flutter build apk --release      # Android
flutter build ios --no-codesign  # iPhone (нужен Mac)
flutter build macos | windows | linux
```

Все пять платформ собирает [GitHub Actions](.github/workflows/flutter.yml).

</details>

<details>
<summary><b>Телевизоры Samsung (Tizen)</b></summary>

Нужен телевизор 2021 года или новее (Tizen 6.0+), [flutter-tizen](https://github.com/flutter-tizen/flutter-tizen) 3.50.1, .NET SDK и Tizen SDK с пакетом `IOT-Headed-6.0-NativeAppDevelopment-CLI`. На телевизоре включи режим разработчика (Apps, набери 12345) и впиши адрес компьютера. Приложение подписывается сертификатом Samsung, созданным для этого телевизора (Certificate Manager).

```sh
cd app
flutter-tizen pub get
flutter-tizen build tpk --device-profile tv --release
sdb connect АДРЕС_ТЕЛЕВИЗОРА
flutter-tizen install
```

- Проверено на Samsung QE65QN70F (2025, Tizen 10). На других моделях ещё не пробовали.
- Пульт во время фильма: ◀ ▶ перемотка (несколько нажатий подряд складываются в один прыжок), ОК пауза, ▼ кнопки: плеер, озвучка, качество, субтитры. «Назад» сначала скрывает кнопки, потом закрывает фильм.
- Видео играет плеер самого телевизора (`lib/core/tizen_player.dart`), не mpv.
- Нет: ACDN, TORRENT, загрузок, передачи по Wi-Fi, голоса, сравнения и распознавания звука, сортировки разделов.
- Mac на Apple Silicon: сборка падает с `unable to load libxcrun`. В файлах `tools/smart-build-interface/plugins/*.xml` внутри Tizen SDK замени `/usr/bin/make` на `/Library/Developer/CommandLineTools/usr/bin/make`.

</details>

### Участвовать

Vzor открыт, свободен и развивается вместе. Вместо своего форка приходи с pull request'ом: одно приложение, в которое все вкладываются, лучше десятка копий, а всё принятое сразу доходит до пользователей на всех пяти платформах.

- **Куда идём:** [карта развития](ROADMAP.md). Дальше на очереди шумоподавление до конца, скрытие водяных знаков, пропуск вшитой рекламы и приглушение рекламного звука.
- **С чего начать:** задачи [good first issue](https://github.com/nanomolydev/vzor/labels/good%20first%20issue) и [help wanted](https://github.com/nanomolydev/vzor/labels/help%20wanted).
- **Как прислать изменения:** [CONTRIBUTING.md](CONTRIBUTING.md).
- **Нашёл ошибку или есть идея:** [открой задачу](https://github.com/nanomolydev/vzor/issues/new).
- **Нейросети:** Vzor пишется с нейросетью (Claude Code), и мы этого не скрываем. Pull request'ы, сделанные с ИИ, принимаются наравне с остальными, если ты сам их проверил.

## Важно

- **Vzor: неофициальный клиент.** Проект никак не связан с kinogo-films.vip, его владельцами или плеерами, которые встроены на сайт.
- **У Vzor нет своих серверов с видео.** Каталог, описания, постеры и видео загружаются с сайта и его плееров на устройство пользователя, так же как в браузере.
- **TORRENT работает как обычный торрент-клиент.** Пока смотришь или скачиваешь через него, приложение, как любой торрент-клиент, отдаёт уже полученные куски другим участникам раздачи. Учитывай законы своей страны. Если не хочешь участвовать в раздачах, выбирай другие плееры.
- **За содержимое сайта отвечают его владельцы.** Если ты правообладатель, обращайся к сайту. Если считаешь, что что-то в этом репозитории нарушает твои права, открой issue.
- **Загрузки предназначены для личного просмотра.**
- Все названия продуктов, логотипы и товарные знаки принадлежат их владельцам и используются только для обозначения.

Лицензия: [GPL-3.0](LICENSE). Любые изменённые версии тоже обязаны оставаться открытыми.
