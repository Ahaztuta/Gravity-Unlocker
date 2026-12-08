# Gravity Unlocker 1.0.8

Приложение для macOS: проверяет Google Antigravity, показывает состояние и аккуратно применяет патч — с резервной копией и возвратом в один клик. Плюс консольный патчер для Antigravity CLI (`agy`).

## Скачать

| Файл | Для чего |
|---|---|
| [GravityUnlocker-1.0.8.dmg](https://github.com/Ahaztuta/Gravity-Unlocker/releases/download/v1.0.8/GravityUnlocker-1.0.8.dmg) | Обычная установка: открыть, перетащить в «Программы» |
| [GravityUnlocker-1.0.8-macOS.zip](https://github.com/Ahaztuta/Gravity-Unlocker/releases/download/v1.0.8/GravityUnlocker-1.0.8-macOS.zip) | Архив с приложением и установщиком |
| [GravityUnlocker-1.0.8-macOS.tar.gz](https://github.com/Ahaztuta/Gravity-Unlocker/releases/download/v1.0.8/GravityUnlocker-1.0.8-macOS.tar.gz) | То же в tar — для почты и мессенджеров |
| [GravityUnlocker-Windows.zip](https://github.com/Ahaztuta/Gravity-Unlocker/releases/download/v1.0.8/GravityUnlocker-Windows.zip) | Windows 10/11: распаковать и запустить `start-panel.bat` |
| [SHA256SUMS](https://github.com/Ahaztuta/Gravity-Unlocker/releases/download/v1.0.8/SHA256SUMS) | Контрольные суммы |

**Требования:** macOS 14+, Apple Silicon или Intel. Для Windows — Windows 10/11, 64-бит. Интернет не нужен.

Windows-сборка распаковывается в любую папку и запускается через `start-panel.bat`; права администратора нужны, только если Antigravity установлен в `Program Files`.

## Установка

1. Откройте `.dmg`.
2. Двойной клик по **«Установить Gravity Unlocker.command»**.
3. Если macOS не даёт открыть: **правой кнопкой → Открыть → Открыть**.

Сборка подписана локально, поэтому предупреждение при первом запуске ожидаемо. Приложению нужно разрешение **«Управление приложениями»** — оно спросится само при нажатии «Пропатчить».

## Что нового в 1.0.8

- **`antipatch`** — консольный патчер Antigravity CLI (`agy`). Отдельный бинарник: находит установку, читает версию и архитектуру, собирает профиль по вашему файлу, делает проверенную копию, патчит один файл атомарной заменой, переподписывает локально и прогоняет `agy --version` как дымовой тест. Умеет вернуть оригинал.
- 10 новых тестов на движок патчера; всего 102.
- `antipatch` входит в DMG, ZIP и TAR вместе с `gravity`.

## Что нового в 1.0.7

- Лицензия изменена с MIT на проприетарную; текст входит в поставку.

## Что нового в 1.0.6

- Проверка готовности перед изменением и понятные причины вместо «не удалось».
- macOS спрашивает разрешение вовремя, отказ ведёт прямо в нужную панель настроек.
- `gravity selftest` и `GravityUnlocker --self-check` проверяют движок и запуск.
- Полная QA-матрица `Scripts/qa.sh` с отчётом.

## Чего программа не делает

Не поднимает VPN, прокси и DNS, не меняет систему и не отключает защиту macOS. **Региональное ограничение Google этим не снимается** — отказ приходит с сервера.

Подробности, скриншоты шагов и разбор ошибок — в [README](https://github.com/Ahaztuta/Gravity-Unlocker#readme).
