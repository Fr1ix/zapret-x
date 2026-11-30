# Что здесь чьё

В этом репозитории лежит **обвязка**, а не сам движок обхода DPI.

## Сторонние компоненты (права у их авторов)

| Компонент | Автор / источник | Что это |
|---|---|---|
| `winws2.exe`, `lua/*.lua`, `fake/*.bin`, `docs_ref/manual.md` | [bol-van/zapret2](https://github.com/bol-van/zapret2) | движок обхода, Lua-функции desync, блобы поддельных пакетов |
| `WinDivert64.sys`, `WinDivert.dll` | [basil00/WinDivert](https://github.com/basil00/WinDivert) | драйвер перехвата пакетов |
| `cygwin1.dll` | [cygwin.com](https://cygwin.com) | runtime, без него не стартует `winws2.exe` |
| идея и часть проверенных методов | [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) (MIT) | наборы стратегий и списки |
| `TgWsProxy` | сторонняя утилита | мост для Telegram, права её автора; в репозиторий не входит |

Движок и блобы здесь не модифицированы — они взяты как есть из релиза zapret2.

## Что написано здесь

`zapret.cmd`, `zapret.ps1`, `lib/*.ps1`, `tools/*.ps1`, `lists/*`, `README.md`,
`docs_ref/discord.md` — лаунчер, генератор конфигов, автоподбор стратегий,
диагностика, интеграция Telegram-прокси, инструменты для замеров.

Эту часть можно брать и менять свободно.
