# RADI Chat — iPhone

Рабочий мессенджер RADI для iPhone: сборка на основе открытого исходного кода
[Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) (лицензия GPL v2 —
поэтому этот репозиторий открытый) с ограничениями RADI для рабочих аккаунтов.
Неофициальное приложение, не связано с Telegram.

- `ios/UPSTREAM` — коммит Telegram-iOS, на котором собираем (13.0 — последняя версия, которая собирается на Xcode 26.6 с серверов GitHub).
- `ios/apply_ios.py` — изменения RADI поверх исходников.
- `.github/workflows/ios-build.yml` — сборка на macOS-сервере GitHub.

Этапы: 1) рабочая сборка; 2) название / иконка / подпись / TestFlight; 3) ограничения RADI.

Ключи (Telegram api_id/hash, Apple) хранятся только в GitHub → Settings → Secrets.
