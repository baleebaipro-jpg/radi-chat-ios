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
    # Пробная сборка без подписи (RADI_UNSIGNED=1): тестовые профили Telegram просрочены.
    if os.environ.get("RADI_UNSIGNED") == "1":
        make = os.path.join(src, "build-system", "Make", "Make.py")
        text = open(make, encoding="utf-8").read()
        anchor = "    bazel_command_line.set_configuration(arguments.configuration)\n    if arguments.embedWatchApp:"
        if text.count(anchor) != 1:
            sys.exit("Make.py: anchor not found (upstream changed?)")
        text = text.replace(anchor, "    bazel_command_line.set_configuration(arguments.configuration)\n"
                            "    bazel_command_line.set_disable_provisioning_profiles()\n"
                            "    if arguments.embedWatchApp:")
        open(make, "w", encoding="utf-8").write(text)
        print("RADI: unsigned build (provisioning profiles disabled)")
    print("RADI iOS patches: stage 1")


if __name__ == "__main__":
    main()
