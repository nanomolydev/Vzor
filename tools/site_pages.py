#!/usr/bin/env python3
"""Writes the site's inner pages (docs/<slug>/index.html) from one template.

Each page answers one thing people search for: Vzor on Android, on iPhone, on a computer,
watching together, and common questions. Run it after editing the text here:
    python3 tools/site_pages.py
then add the pages to docs/sitemap.xml if a new one appeared.
"""
import html
import json
import os

ROOT = "https://nanomolydev.github.io/Vzor/"
REL = "https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/"
TG = "https://t.me/vzor_app"
GH = "https://github.com/nanomolydev/Vzor"
SOURCE = "https://raw.githubusercontent.com/nanomolydev/vzor/main/apps-flutter.json"

LOGO = ('<svg aria-hidden="true" viewBox="272 174 612 676"><defs><linearGradient id="lg" gradientUnits="userSpaceOnUse" '
        'x1="272" y1="174" x2="884" y2="850"><stop offset="0" stop-color="#FF9A3D"/><stop offset="1" stop-color="#FF4A1C"/>'
        '</linearGradient></defs><path d="M328,230 L449,298 L449,602 L718,450 L828,512 L328,794 Z" fill="url(#lg)" '
        'stroke="url(#lg)" stroke-width="56" stroke-linejoin="round"/></svg>')

PAGES = [
    ("android", "Android", "Для Android"),
    ("iphone", "iPhone", "Для iPhone и iPad"),
    ("computer", "Компьютер", "Для Mac, Windows и Linux"),
    ("together", "Вместе", "Смотреть с друзьями"),
    ("faq", "Вопросы", "Частые вопросы"),
]

MORE = {
    "android": "APK-файл, установка и обновления",
    "iphone": "Через LiveContainer или своим сертификатом",
    "computer": "DMG, ZIP или AppImage",
    "together": "Комната по ссылке, общая пауза, голосовой чат",
    "faq": "Бесплатно ли, откуда видео, есть ли реклама",
}


def page(slug, title, description, h1, lead, body, extra_ld=None):
    on = ' class="on"'
    nav = "".join(
        f'<a href="../{s}/"{on if s == slug else ""}>{html.escape(n)}</a>' for s, n, _ in PAGES)
    more = "".join(
        f'<a href="../{s}/">{html.escape(t)}<span>{html.escape(MORE[s])}</span></a>' for s, _, t in PAGES if s != slug)
    url = ROOT + slug + "/"
    crumb_name = next(t for s, _, t in PAGES if s == slug)
    ld = [{
        "@context": "https://schema.org", "@type": "BreadcrumbList",
        "itemListElement": [
            {"@type": "ListItem", "position": 1, "name": "Vzor", "item": ROOT},
            {"@type": "ListItem", "position": 2, "name": crumb_name, "item": url},
        ]}]
    if extra_ld:
        ld.append(extra_ld)
    ld_html = "".join(
        '<script type="application/ld+json">' + json.dumps(x, ensure_ascii=False) + "</script>\n" for x in ld)
    t = html.escape(title, quote=True)
    d = html.escape(description, quote=True)
    return f"""<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{t}</title>
<meta name="description" content="{d}">
<meta name="robots" content="index, follow">
<meta name="theme-color" content="#0D0D0F">
<link rel="canonical" href="{url}">
<link rel="icon" type="image/svg+xml" href="../icon.svg">
<link rel="icon" type="image/png" sizes="192x192" href="../icon-192.png">
<link rel="icon" type="image/png" sizes="48x48" href="../icon-48.png">
<link rel="apple-touch-icon" href="../icon.png">
<meta property="og:type" content="article">
<meta property="og:locale" content="ru_RU">
<meta property="og:site_name" content="Vzor">
<meta property="og:title" content="{t}">
<meta property="og:description" content="{d}">
<meta property="og:url" content="{url}">
<meta property="og:image" content="{ROOT}og.png">
<meta name="twitter:card" content="summary_large_image">
<link rel="stylesheet" href="../page.css">
{ld_html}</head>
<body>
<header class="top">
  <a class="logo" href="../">{LOGO}Vzor</a>
  <nav>{nav}<a href="../#download" class="keep">Скачать</a></nav>
</header>
<main>
<div class="wrap">
  <div class="crumbs"><a href="../">Vzor</a> / {html.escape(crumb_name)}</div>
  <h1>{h1}</h1>
  <p class="lead">{lead}</p>
{body}
  <h2>Ещё о Vzor</h2>
  <div class="more">{more}</div>
</div>
</main>
<footer>
  <div class="row">
    <a class="logo" href="../">{LOGO}Vzor</a>
    <span>Открытый проект под GPL-3.0, бесплатно.</span>
    <nav><a href="{TG}">Telegram</a><a href="{GH}">GitHub</a><a href="{GH}/issues">Сообщить о проблеме</a></nav>
  </div>
</footer>
</body>
</html>
"""


SHOTS = """  <div class="shots">
    <img src="../shots/home.jpg" width="554" height="1200" alt="Главная Vzor: подборки и «Продолжить просмотр»" loading="lazy">
    <img src="../shots/series.jpg" width="554" height="1200" alt="Страница сериала в Vzor: сезоны, рейтинги, загрузка" loading="lazy">
    <img src="../shots/search.jpg" width="554" height="1200" alt="Поиск и подборки в Vzor" loading="lazy">
  </div>
"""

ANDROID = f"""  <div class="btns">
    <a class="btn primary" href="{REL}Vzor-android-arm64.apk">Скачать APK</a>
    <a class="btn" href="{TG}">Новости в Telegram</a>
  </div>
  <p class="muted">Нужен Android 7.0 или новее. Для телевизора и приставки есть <a href="https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-android-tv.apk">облегчённый файл</a> (без голосовой связи в комнатах), для старых телефонов <a href="https://github.com/nanomolydev/Vzor/releases/download/flutter-latest/Vzor-android-armv7.apk">armv7</a>.</p>
{SHOTS}
  <h2>Как установить Vzor на Android</h2>
  <ol>
    <li>Нажми «Скачать APK» на телефоне. Файл весит около 60 МБ.</li>
    <li>Открой скачанный файл из уведомления или из папки «Загрузки».</li>
    <li>Если телефон спросит, разреши браузеру или файловому менеджеру устанавливать приложения. Это обычный запрос для любого APK не из Google Play.</li>
    <li>Нажми «Установить» и открой Vzor.</li>
  </ol>
  <p>Регистрация не нужна: каталог, поиск и плеер работают сразу. Вход по почте нужен только чтобы списки и прогресс были одинаковыми на всех твоих устройствах.</p>

  <h2>Обновления</h2>
  <p>Небольшие исправления Vzor скачивает сам в фоне, они включаются при следующем запуске. О новой версии приложение скажет и поставит её, вручную ничего искать не нужно.</p>

  <h2>Что умеет</h2>
  <ul>
    <li>Фильмы, сериалы, мультфильмы и аниме в своём плеере до 1080p, с выбором озвучки и пропуском заставки.</li>
    <li>Без рекламы сайта и плееров. Реклама, вшитая в само видео, остаётся.</li>
    <li><a href="../together/">Совместный просмотр</a>: комната по ссылке, общая пауза, голосовой чат.</li>
    <li>Загрузки фильмов и целых сезонов для просмотра без интернета.</li>
    <li>Передача скачанного по Wi-Fi на другое своё устройство.</li>
  </ul>
  <p>Обсуждение на 4PDA: <a href="https://4pda.to/forum/index.php?showtopic=1131582">тема Vzor</a>.</p>
"""

IPHONE = f"""  <div class="btns">
    <a class="btn primary" href="{REL}Vzor-ios-unsigned.ipa">Скачать .ipa</a>
    <a class="btn" href="{TG}">Новости в Telegram</a>
  </div>
  <p class="muted">Vzor нет в App Store, поэтому на iPhone и iPad он ставится как .ipa-файл. Проще всего через LiveContainer.</p>
{SHOTS}
  <h2>Через LiveContainer (обновляется сам)</h2>
  <ol>
    <li>Поставь <a href="https://github.com/khanhduytran0/LiveContainer">LiveContainer</a> по инструкции на его странице (обычно через SideStore или AltStore).</li>
    <li>В LiveContainer открой Sources, нажми «+» и вставь адрес источника:<br><code>{SOURCE}</code></li>
    <li>Найди Vzor в списке и установи. Новые версии будут приходить из этого же источника.</li>
  </ol>

  <h2>Своим сертификатом</h2>
  <p>Если у тебя есть свой сертификат, скачай <code>Vzor-ios-unsigned.ipa</code> и открой его в ESign, Feather, Scarlet или Sideloadly: они подпишут и поставят его сами.</p>

  <h2>Что умеет</h2>
  <ul>
    <li>Фильмы, сериалы, мультфильмы и аниме в своём плеере до 1080p, с выбором озвучки и пропуском заставки.</li>
    <li>Без рекламы сайта и плееров. Реклама, вшитая в само видео, остаётся.</li>
    <li><a href="../together/">Совместный просмотр</a> с друзьями на любых устройствах: iPhone, Android, компьютер.</li>
    <li>Загрузки для просмотра без интернета, например в самолёте.</li>
    <li>«Моё»: списки и прогресс, одинаковые на iPhone и других устройствах.</li>
  </ul>
"""

COMPUTER = f"""  <p class="muted">На компьютере Vzor работает в своём окне, с картинкой в картинке поверх всех окон.</p>
  <div class="shots"><img class="wide" src="../shots/player.jpg" width="1200" height="554" alt="Плеер Vzor: сериал, серия, источник и качество" loading="lazy"></div>

  <h2>Mac</h2>
  <div class="btns"><a class="btn primary" href="{REL}Vzor-macos.dmg">Скачать .dmg</a><a class="btn" href="{REL}Vzor-macos.pkg">Установщик .pkg</a></div>
  <ol>
    <li>DMG: открой и перетащи Vzor в «Программы». PKG: установщик сам положит Vzor в «Программы».</li>
    <li>Сборка без подписи Apple, поэтому первый запуск через правый клик по Vzor и «Открыть».</li>
    <li>Если macOS всё равно не пускает: Системные настройки, «Конфиденциальность и безопасность», внизу «Всё равно открыть».</li>
  </ol>

  <h2>Windows</h2>
  <div class="btns"><a class="btn primary" href="{REL}Vzor-windows.zip">Скачать .zip</a></div>
  <ol>
    <li>Распакуй архив в любую папку.</li>
    <li>Запусти <code>vzor.exe</code>. Если Windows покажет «Windows защитила ваш компьютер», нажми «Подробнее» и «Выполнить в любом случае».</li>
  </ol>

  <h2>Linux</h2>
  <div class="btns"><a class="btn primary" href="{REL}Vzor-linux-x86_64.AppImage">Скачать AppImage</a><a class="btn" href="{REL}Vzor-linux-x64.tar.gz">Архив .tar.gz</a></div>
  <p>AppImage это один файл, mpv уже внутри:</p>
  <p><code>chmod +x Vzor-linux-x86_64.AppImage</code>, затем запусти его.</p>
  <p>Архив: распакуй и запусти <code>bundle/vzor</code>, mpv тоже внутри.</p>

  <h2>Обновления</h2>
  <p>Небольшие исправления приходят сами в фоне и включаются при следующем запуске. О новой версии Vzor скажет и поставит её.</p>
"""

TOGETHER = f"""  <p>Каждый смотрит у себя: на телефоне, планшете или компьютере. Vzor держит у всех одну и ту же минуту, а говорить можно прямо в приложении.</p>
  <div class="shots"><img class="wide" src="../shots/player.jpg" width="1200" height="554" alt="Плеер Vzor, справа сверху кнопка совместного просмотра" loading="lazy"></div>

  <h2>Как создать комнату</h2>
  <ol>
    <li>Открой фильм или серию и включи его.</li>
    <li>В плеере справа сверху нажми значок с двумя людьми, затем «Создать комнату».</li>
    <li>Нажми «Пригласить» и отправь ссылку другу в любом мессенджере.</li>
  </ol>
  <h2>Как войти по приглашению</h2>
  <ol>
    <li>Поставь Vzor: <a href="../android/">Android</a>, <a href="../iphone/">iPhone</a>, <a href="../computer/">Mac, Windows или Linux</a>.</li>
    <li>Открой ссылку от друга. Или в Vzor открой «Профиль», «Смотреть вместе» и введи код комнаты.</li>
  </ol>

  <h2>Что происходит в комнате</h2>
  <ul>
    <li><b>Общая пауза и перемотка.</b> Кто-то нажал паузу или перемотал, у всех то же самое. Следующая серия тоже включается у всех.</li>
    <li><b>Чат и голос.</b> Пока кто-то говорит, фильм становится тише, при долгом разговоре встаёт на паузу.</li>
    <li><b>Разные устройства.</b> iPhone, Android и компьютеры смотрят вместе в одной комнате.</li>
    <li><b>Разные плееры.</b> Если у друзей видео из разных источников (другая озвучка или частота кадров), Vzor сравнивает звук и подгоняет, чтобы у всех была одна и та же сцена.</li>
  </ul>
  <p class="muted">Между друзьями идут только состояние плеера, чат и голос. Видео каждый получает сам, поэтому качество у каждого своё.</p>
"""

FAQ_ITEMS = [
    ("Vzor бесплатный?",
     "Да, полностью. Ни подписок, ни платных функций. Код открыт под лицензией GPL-3.0."),
    ("В Vzor есть реклама?",
     "Рекламы сайта и плееров нет: ни баннеров, ни роликов перед серией, ни переходов на чужие сайты. "
     "Но реклама, вшитая в само видео (например, спонсорские вставки от студий озвучки), остаётся: её Vzor пока не вырезает."),
    ("Откуда в Vzor фильмы и сериалы?",
     "Каталог и видео загружаются с сайта kinogo-films.vip и встроенных в него плееров (CCDN, KINOGO, ACDN) прямо на твоё устройство, "
     "как в браузере. Сам Vzor видео не хранит и не раздаёт. Vzor неофициальный и с этим сайтом не связан."),
    ("Нужна регистрация?",
     "Нет. Всё работает сразу. Вход по почте нужен только для синхронизации: тогда списки, история и прогресс одинаковые на всех твоих устройствах."),
    ("Что Vzor отправляет на сервер?",
     "Только твои списки и прогресс просмотра, если ты вошёл по почте. В совместном просмотре между друзьями идут состояние плеера, чат и голос. "
     "Видео на сервер не попадает. Можно подключить свой бесплатный проект Supabase вместо общего."),
    ("На каких устройствах работает?",
     "iPhone и iPad, Android (7.0 и новее), Mac, Windows и Linux. Инструкции: Android, iPhone, компьютер."),
    ("Почему Vzor нет в App Store и Google Play?",
     "Vzor распространяется через GitHub и этот сайт. На Android это обычный APK-файл, на iPhone .ipa через LiveContainer или свой сертификат."),
    ("Безопасно ли ставить APK?",
     "Код Vzor открыт на GitHub: любой может посмотреть, что делает приложение. Файлы для скачивания лежат в релизах этого же репозитория."),
    ("Какое качество видео?",
     "До 1080p, если источник его отдаёт. Озвучку и качество можно выбрать в плеере."),
    ("Можно смотреть без интернета?",
     "Да. Скачай фильм или целый сезон в «Загрузки», там же видно прогресс и докачка после обрыва. Скачанное можно передать по Wi-Fi на другое своё устройство."),
    ("Видео не грузится, что делать?",
     "Vzor сам переключается на другой источник, если один не отвечает. VPN иногда мешает источникам: если видео не идёт, попробуй без VPN. "
     "Если не помогло, в «Профиле» нажми «Сообщить о проблеме»: вместе с сообщением можно отправить журнал приложения, по нему проще найти причину."),
    ("Как смотреть вместе с другом?",
     "Включи фильм, в плеере нажми значок с двумя людьми, «Создать комнату» и «Пригласить». Подробно на странице про совместный просмотр."),
    ("Где новости и обновления?",
     "В Telegram-канале @vzor_app и в релизах на GitHub. Обновления Vzor ставит сам."),
]
FAQ_LINKS = {
    "Android, iPhone, компьютер.": '<a href="../android/">Android</a>, <a href="../iphone/">iPhone</a>, <a href="../computer/">компьютер</a>.',
    "на странице про совместный просмотр.": 'на <a href="../together/">странице про совместный просмотр</a>.',
    "@vzor_app": f'<a href="{TG}">@vzor_app</a>',
    "в релизах на GitHub": f'в <a href="{GH}/releases">релизах на GitHub</a>',
    "свой бесплатный проект Supabase": f'<a href="{GH}/blob/main/supabase/README.md">свой бесплатный проект Supabase</a>',
}


def faq_body():
    out = []
    for i, (q, a) in enumerate(FAQ_ITEMS):
        ah = html.escape(a)
        for k, v in FAQ_LINKS.items():
            ah = ah.replace(html.escape(k), v)
        out.append(f'  <details{" open" if i < 3 else ""}><summary>{html.escape(q)}</summary><p>{ah}</p></details>')
    return "\n".join(out) + "\n"


FAQ_LD = {
    "@context": "https://schema.org", "@type": "FAQPage",
    "mainEntity": [{"@type": "Question", "name": q, "acceptedAnswer": {"@type": "Answer", "text": a}} for q, a in FAQ_ITEMS],
}

CONTENT = {
    "android": ("Vzor для Android: скачать APK, установка и обновления",
                "Скачать Vzor для Android: бесплатное приложение для фильмов, сериалов и аниме без рекламы сайта, с совместным просмотром и загрузками. Android 7.0 и новее.",
                'Vzor для <span class="g">Android</span>',
                "Фильмы, сериалы и аниме в своём плеере, без рекламы сайта, бесплатно. Один APK-файл, обновляется сам.",
                ANDROID, None),
    "iphone": ("Vzor для iPhone и iPad: установка через LiveContainer",
               "Как установить Vzor на iPhone и iPad: через LiveContainer с автообновлением или своим сертификатом. Фильмы, сериалы и аниме без рекламы сайта.",
               'Vzor для <span class="g">iPhone</span> и iPad',
               "Фильмы, сериалы и аниме в своём плеере, совместный просмотр и загрузки. Ставится через LiveContainer и обновляется сам.",
               IPHONE, None),
    "computer": ("Vzor для Mac, Windows и Linux: скачать и установить",
                 "Скачать Vzor для компьютера: Mac (DMG, PKG), Windows (ZIP) и Linux (AppImage). Фильмы, сериалы и аниме без рекламы сайта, картинка в картинке, совместный просмотр.",
                 'Vzor для <span class="g">Mac, Windows</span> и Linux',
                 "Тот же Vzor, что на телефоне: каталог, свой плеер, загрузки и совместный просмотр. «Моё» общее со всеми твоими устройствами.",
                 COMPUTER, None),
    "together": ("Совместный просмотр фильмов с другом онлайн: комнаты в Vzor",
                 "Смотреть фильмы и сериалы вместе с другом на расстоянии: комната по ссылке, общая пауза и перемотка, голосовой чат. iPhone, Android и компьютеры в одной комнате.",
                 'Смотреть фильмы <span class="g">вместе с другом</span>',
                 "Комната по ссылке: общая пауза, перемотка и следующая серия, текстовый и голосовой чат. Бесплатно в Vzor на любых устройствах.",
                 TOGETHER, None),
    "faq": ("Vzor: частые вопросы о приложении",
            "Ответы о Vzor: бесплатно ли, есть ли реклама, откуда видео, нужна ли регистрация, как установить на Android и iPhone, как смотреть вместе.",
            'Частые <span class="g">вопросы</span> о Vzor',
            "Коротко о том, как устроен Vzor и что он умеет.",
            None, FAQ_LD),
}


def main():
    docs = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs")
    for slug, _, _ in PAGES:
        title, desc, h1, lead, body, ld = CONTENT[slug]
        if slug == "faq":
            body = faq_body()
        os.makedirs(os.path.join(docs, slug), exist_ok=True)
        with open(os.path.join(docs, slug, "index.html"), "w", encoding="utf-8") as f:
            f.write(page(slug, title, desc, h1, lead, body, ld))
        print("docs/%s/index.html" % slug)


if __name__ == "__main__":
    main()
