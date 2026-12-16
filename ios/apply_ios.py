#!/usr/bin/env python3
"""RADI Chat (iOS): патчи поверх Telegram-iOS.

Этап 1 — ничего не меняет, только проверяет, что передан исходник Telegram-iOS.
Этап 2 — название, иконка, bundle id, подпись.
Этап 3 — ограничения RADI (как в Android: вход по логину/паролю, запрет удаления и т.д.).
"""
import os
import sys

for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: apply_ios.py <path-to-Telegram-iOS>")
    src = sys.argv[1]
    if not os.path.isfile(os.path.join(src, "build-system", "Make", "Make.py")):
        sys.exit("not a Telegram-iOS checkout: " + src)
    # Пробная сборка с тестовой подписью Telegram (RADI_FAKE_SIGN=1): её профили просрочены —
    # отключаем проверку срока в rules_apple. Для настоящей подписи (TestFlight) не используется.
    if os.environ.get("RADI_FAKE_SIGN") == "1":
        tool = os.path.join(src, "build-system", "bazel-rules", "rules_apple", "tools", "plisttool", "plisttool.py")
        text = open(tool, encoding="utf-8").read()
        anchor = "    if expire and expire < datetime.datetime.now():"
        if text.count(anchor) != 1:
            sys.exit("plisttool.py: anchor not found (upstream changed?)")
        text = text.replace(anchor, "    if False and expire and expire < datetime.datetime.now():")
        open(tool, "w", encoding="utf-8").write(text)
        print("RADI: fake-signing test build (profile expiry check disabled)")
    print("RADI iOS patches: stage 1")


if __name__ == "__main__":
    main()
