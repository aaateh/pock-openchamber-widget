# OpenChamber widget for Pock

> **EN:** Touch Bar widget for [Pock](https://pock.app) that mirrors OpenChamber session notifications: a blinking `?` / `!` when sessions wait for you, a dice-shaped button, and a `✓N` counter of finished main sessions. Quiet while the Mac sleeps.

Виджет Touch Bar для [Pock](https://pock.app), который показывает статус сессий OpenChamber — не открывая приложение.

## Что показывает

| Элемент | Значение |
|---|---|
| мигающий `?` | есть сессии, ожидающие ответа (вопрос или форма) |
| мигающий `!` | есть сессии, ожидающие только подтверждения разрешений |
| `✓N` | завершилось N основных сессий; подсессии (субагенты) фильтруются по `parentID` |
| кубик | кнопка-иконка виджета |

## Клики

- **тап по `✓N`** — сбросить счётчик завершённых сессий;
- **тап по любой другой части** (мигающий знак, отступ, кубик) — активировать десктопный OpenChamber.

## Тихий режим

Пока экраны Mac спят (screens sleep) или окно полностью перекрыто (occlusion), виджет молчит: таймеры сняты, панель скрыта. После пробуждения — мгновенный опрос и восстановление состояния.

## Откуда данные

Локальный API десктопного OpenChamber:

- `GET http://127.0.0.1:<desktopLocalPort>/api/sessions/status` — сводка «что ждёт вас»;
- `GET /api/session` — список сессий для фильтрации подсессий по непустому `parentID`.

## Установка

### Готовый бандл

1. Скачайте `OpenChamber.pock.zip` со страницы [Releases](../../releases).
2. Распакуйте и дважды кликните `OpenChamber.pock` — виджет появится в Pock.
3. Включите его в настройках Pock (панель Widgets).

### Из исходников

```bash
./install.sh
```

Скрипт собирает виджет `swiftc`'ом (достаточно Command Line Tools), подписывает ад-хок подписью, ставит бандл в `~/Library/Application Support/Pock/Widgets/` и добавляет виджет в панель (левее штатного Status). Рантайм-фреймворки (PockKit, TinyConstraints) берутся из установленного `Dock.pock`, поэтому Pock должен быть уже установлен. В конце скрипт перезапускает Pock.

## Требования

- macOS с Touch Bar;
- [Pock 0.9+](https://pock.app);
- запущенный десктопный OpenChamber (без него виджет молчит).

## Лицензия

[MIT](LICENSE) © 2025 aaateh
