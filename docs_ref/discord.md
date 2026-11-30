# Discord: почему не работал и что сделано

## Симптомы

- Приложение висит на заставке «Starting…» и не доходит до списка серверов.
- Если доходит — соединение с шлюзом рвётся каждые 30–55 секунд с кодом `1006`,
  в логе `renderer_js.log` это `[GatewaySocket] [WS CLOSED] (false, 1006, )`.
- В `%APPDATA%\discord\module_data\crashlogs\*-events.log`:
  `webContents.did-fail-load web2: -101 ERR_CONNECTION_RESET`.
- В браузере Discord открывается нормально, Telegram работает.

## Что оказалось на самом деле

Провайдер душит не «Дискорд целиком», а конкретные пары **адрес Cloudflare + домен Discord**.
Проверено замерами:

| Запрос | Результат |
|---|---|
| `discord.com` (файл 13 МБ) | обрыв на 12–18 КБ |
| `registry.npmjs.org` **через тот же IP** | 217 КБ за 0.2 с — то есть сам адрес живой |
| `discord.com` через `162.159.134.234` | 13 МБ за 1.4 с — этот адрес не в списке |
| `discord.com` через `162.159.137.232` | 17.7 КБ и тишина |

Вывод: блокировка идёт по имени в TLS-хэндшейке, но включается не на всех адресах
Cloudflare. Адреса Discord выбирает случайно из пула, и в большинстве случаев
попадает на задушенный — отсюда «висит заставка» и «вылетает каждые три минуты».

Важно: это **не** обычная SNI-блокировка. Обход DPI (zapret) её не снимает — после
хэндшейка трафик всё равно режется по счётчику. Поэтому перебор стратегий не помогал
(проверено 7 вариантов: fake, multisplit с разными `seqovl`, multidisorder — все
упираются в те же 17 КБ).

## Что исправлено

1. **Профиль Discord больше не наследует «ю-тубовский» агрессивный desync.**
   Раньше `Discord_TLS` получал тот же набор, что и YouTube
   (`fake` с 6 повторами + `multidisorder:pos=1,midsld`). Cloudflare от такой
   комбинации рвёт соединение после первых килобайт.
   Теперь для Discord используется отдельный набор, он хранится в
   `config\discord-tls-desync.txt`:

   ```
   fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2
   multisplit:pos=host,midsld:seqovl=1
   ```

   Файл читает `lib\config.ps1` (`New-StrategyConfig`) и применяет только к профилям
   `Discord_TLS` и `Discord_Media_TLS`. YouTube, Telegram и общий профиль не затронуты.

2. **Адреса Discord прибиты к рабочему узлу Cloudflare через `hosts`.**
   Блок в файле `C:\Windows\System32\drivers\etc\hosts` между метками
   `# === ZAPRET X discord ip pin begin/end ===`.
   Список имён лежит в `config\discord-pin-names.txt` (20 имён): сам Discord,
   шлюзы, `cdn.discordapp.com`, `media.discordapp.net` и **image-хосты**
   `images-ext-1.discordapp.net`, `images-ext-2.discordapp.net`,
   `images.discordapp.net`. Бэкап исходного файла — `config\hosts.backup.txt`.

   Image-хосты — именно то, из-за чего «некоторые картинки не загружались»:
   они не были прибиты и резолвились на задушенные адреса
   (`162.159.128.232` и соседние), поэтому большие вложения обрывались на ~16 КБ.
   Теперь все запросы Discord на 443 идут на рабочий узел.

3. **Почищен кэш клиента** (Cache, Code Cache, GPUCache, Dawn*, ShaderCache, Session Storage).
   Бэкап: `%APPDATA%\discord-cache-backup-<дата>`.

## Когда снова сломается

Адрес, который работает сегодня, завтра может попасть в список. Признак тот же:
заставка «Starting…» или обрывы шлюза.

Лечение — переподобрать адрес:

```
zapret.cmd discordip
```

(или меню → `11`). Скрипт `tools\discord-ipfix.ps1`:

1. ставит рабочий desync для Discord;
2. перебирает адреса Cloudflare и качает с каждого файл 13 МБ;
3. первый, который отдал всё целиком, прописывает в `hosts`;
4. сбрасывает DNS-кэш, перезапускает Discord и 3 минуты считает ошибки загрузки;
5. пишет отчёт в `logs\discord-ipfix.log`.

## Чем проверять

| Инструмент | Что делает |
|---|---|
| `tools\discord-verify.ps1` | Замеры: 13 МБ с discord.com, шлюз, YouTube, состояние клиента |
| `tools\gw-hold.ps1` | Держит WebSocket шлюза 90 с — видно, рвёт ли его провайдер |
| `tools\longconn.ps1` | Долгое TLS-соединение к discord.com и youtube.com |
| `tools\discord-ab.ps1`, `discord-ab2.ps1` | Перебор вариантов desync с замерами (нужен админ) |

## Ограничения

- `hosts` не умеет wildcard. Адреса вида `c-*.discord.media` (голос) остаются на DNS.
  Image-хосты (`images-ext-*`, `images.discordapp.net`) уже в списке, поэтому картинки
  и превью ссылок больше не режутся.
- Если провайдер задушит вообще все адреса Cloudflare, останется только туннель
  (VPN или свой реле на Cloudflare Worker, как у Telegram-прокси).
