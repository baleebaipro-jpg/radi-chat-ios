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
    print("RADI iOS patches: stage 1 (no changes)")


if __name__ == "__main__":
    main()
