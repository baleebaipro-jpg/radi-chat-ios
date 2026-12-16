#!/usr/bin/env python3
"""RADI Chat (iOS): изменения RADI поверх исходников Telegram-iOS (коммит из ios/UPSTREAM).

Запуск:  python3 ios/apply_ios.py <путь к Telegram-iOS>
Переменные окружения:
  RADI_FAKE_SIGN=1   — пробная сборка с тестовой подписью Telegram (их профили просрочены —
                       отключаем проверку срока). Для TestFlight не используется.
  TG_API_ID, TG_API_HASH, APPLE_TEAM_ID — для настоящей сборки: пишется
                       build-system/radi-configuration.json (без них — пропускается).
  RADI_APP_VERSION   — версия приложения (по умолчанию 1.0).

Применять к свежему checkout (скрипт не идемпотентен).
"""
import json
import os
import re
import sys
from pathlib import Path

for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

BUNDLE_ID = "uz.radi.chat"
APP_NAME = "RADI Chat"
APPSTORE_ID = "6848164875"      # App Store Connect → RADI Chat (Apple ID приложения)
URL_SCHEME = "radichat"


def die(msg):
    sys.exit("apply_ios: " + msg)


def edit(path: Path, pairs, count=1):
    """Заменить точные фрагменты; каждый должен встретиться ровно count раз (None — хотя бы раз)."""
    text = path.read_text(encoding="utf-8")
    for old, new in pairs:
        n = text.count(old)
        if (count is None and n == 0) or (count is not None and n != count):
            die(f"{path}: expected {count} of {old!r}, found {n} (upstream changed?)")
        text = text.replace(old, new)
    path.write_text(text, encoding="utf-8")


def main():
    if len(sys.argv) != 2:
        die("usage: apply_ios.py <path-to-Telegram-iOS>")
    src = Path(sys.argv[1])
    if not (src / "build-system" / "Make" / "Make.py").is_file():
        die(f"not a Telegram-iOS checkout: {src}")

    # 0. Пробная сборка с тестовой подписью Telegram.
    if os.environ.get("RADI_FAKE_SIGN") == "1":
        edit(src / "build-system/bazel-rules/rules_apple/tools/plisttool/plisttool.py", [(
            "    if expire and expire < datetime.datetime.now():",
            "    if False and expire and expire < datetime.datetime.now():")])
        print("RADI: fake-signing test build (profile expiry check disabled)")

    # 1. Конфигурация сборки: свой bundle id, ключи Telegram API, команда Apple.
    api_id, api_hash, team = (os.environ.get(k, "") for k in ("TG_API_ID", "TG_API_HASH", "APPLE_TEAM_ID"))
    if api_id and api_hash and team:
        conf = {
            "bundle_id": BUNDLE_ID,
            "api_id": api_id,
            "api_hash": api_hash,
            "team_id": team,
            "app_center_id": "0",
            "is_internal_build": "false",
            "is_appstore_build": "true",
            "appstore_id": APPSTORE_ID,
            "app_specific_url_scheme": URL_SCHEME,
            "premium_iap_product_id": "",
            "enable_siri": False,
            "enable_icloud": False,
        }
        (src / "build-system" / "radi-configuration.json").write_text(json.dumps(conf, indent=2), encoding="utf-8")
        print("RADI: build-system/radi-configuration.json written")
    else:
        print("RADI: TG_API_ID / TG_API_HASH / APPLE_TEAM_ID not set — configuration skipped")

    # 2. Версия приложения RADI Chat (не версия Telegram).
    vpath = src / "versions.json"
    versions = json.loads(vpath.read_text(encoding="utf-8"))
    versions["app"] = os.environ.get("RADI_APP_VERSION", "1.0")
    vpath.write_text(json.dumps(versions, indent=4) + "\n", encoding="utf-8")

    # 3. Без расширений (виджет, «Поделиться», Siri, уведомления, трансляция экрана):
    #    одно приложение — один профиль подписи. Флаг //Telegram:disableExtensions уже есть в BUILD.
    edit(src / "build-system/Make/Make.py", [(
        "        if self.disable_provisioning_profiles:\n"
        "            combined_arguments += ['--//Telegram:disableProvisioningProfiles']\n",
        "        if self.disable_provisioning_profiles:\n"
        "            combined_arguments += ['--//Telegram:disableProvisioningProfiles']\n"
        "        combined_arguments += ['--//Telegram:disableExtensions']  # RADI\n")], count=None)

    # 4. Название: RADI Chat вместо Telegram (под иконкой и в системе).
    build = src / "Telegram" / "BUILD"
    text = build.read_text(encoding="utf-8")
    text, n1 = re.subn(r"(<key>CFBundleDisplayName</key>\s*<string>)Telegram(</string>)", r"\g<1>" + APP_NAME + r"\2", text)
    text, n2 = re.subn(r"(<key>CFBundleName</key>\s*<string>)Telegram(</string>)", r"\g<1>" + APP_NAME + r"\2", text)
    if n1 < 2 or n2 < 1:
        die(f"Telegram/BUILD: app name not found (display={n1}, name={n2})")
    build.write_text(text, encoding="utf-8")

    for strings in sorted((src / "Telegram" / "Telegram-iOS").glob("*.lproj/InfoPlist.strings")):
        t = strings.read_text(encoding="utf-8")
        t = re.sub(r'"(CFBundleDisplayName|CFBundleName)" = "[^"]*";', r'"\1" = "' + APP_NAME + '";', t)
        if strings.parent.name in ("en.lproj", "ru.lproj"):
            t = t.replace("Telegram", APP_NAME)
        strings.write_text(t, encoding="utf-8")

    print("RADI iOS patches: applied")


if __name__ == "__main__":
    main()
