# Внешние сервисы и инструменты — подготовлено, но ВЫКЛЮЧЕНО

Всё ниже лежит в репо, но игра ведёт себя как раньше, пока сервис явно не включён.
Настройки: `godot/scripts/core/services.gd` (DEFAULTS → BUILT_IN → `user://services.json`).

Пример `user://services.json` (на Windows: `%APPDATA%\Godot\app_userdata\<имя проекта>\services.json`) — для проверки на одном ПК без пересборки:

```json
{
  "turn": {"enabled": true, "urls": ["turn:1.2.3.4:3478?transport=udp", "turn:1.2.3.4:3478?transport=tcp"],
           "username": "kozyr", "credential": "пароль"},
  "crash_report": {"enabled": true, "dsn": "https://KEY@o0.ingest.sentry.io/123456"}
}
```

Чтобы включить для всех игроков — те же значения вписать в `BUILT_IN` в services.gd и выпустить версию.

| Что | Где | Как включить | Что уже сделано в коде |
|---|---|---|---|
| **TURN (coturn)** — онлайн через строгий NAT/мобильный интернет | `server/coturn/` | VPS → заполнить turnserver.conf → `docker compose up -d` → секция `turn` | `Net._new_conn` берёт `Services.ice_servers(ICE_SERVERS)`; без TURN — те же STUN Google |
| **Отчёты об ошибках (Sentry / GlitchTip)** | `scripts/core/crash_report.gd` | создать проект в Sentry (или свой GlitchTip) → DSN → секция `crash_report` | Logger (Godot 4.5+) ловит ошибки, отправляет envelope; без DSN файл даже не загружается. Не шлёт имя игрока и IP |
| **Nakama** (подбор, рейтинги) | `server/nakama/` | поднять сервер; клиент: аддон nakama-godot (github.com/heroiclabs/nakama-godot) | только адрес в секции `nakama`; клиентский код не написан |
| **GUT / Phantom Camera / Beehave / LimboAI** | `godot/tools/addons/fetch_addons.sh` | `bash godot/tools/addons/fetch_addons.sh gut` → включить плагин в настройках проекта | ничего не скачано |
| **ComfyUI, Upscayl, Material Maker, Krita** | `godot/tools/art/` | см. README.md там | промпты, в т.ч. Ледяной король |
| **itch.io (butler)** | `.github/workflows/itch.yml` | секрет `BUTLER_API_KEY` + переменная `ITCH_GAME` → запустить вручную | запускается только кнопкой |

## Не проверено
- Код services.gd / crash_report.gd не запускался в Godot (во время подготовки параллельно шла другая работа).
  Перед слиянием: `godot --headless --path godot --check-only` по обоим файлам + обычный прогон тестов (suite.sh).
- Отправку в Sentry проверить с тестовым DSN: в user://services.json включить, вызвать `push_error("test")`.
- TURN проверить из двух разных сетей (например, ПК + телефон по мобильному интернету).
