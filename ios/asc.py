#!/usr/bin/env python3
"""Подпись для сборки RADI Chat через App Store Connect API (ключ из секретов GitHub).

  asc.py prepare <out_dir>   — удаляет сертификаты/профили прошлых сборок (по имени профиля
                               «RADI Chat CI <cert id>»), создаёт новый сертификат Apple Distribution
                               и профиль App Store для uz.radi.chat:
                               <out_dir>/certs/Distribution.p12 (пароль radi-ci), <out_dir>/profiles/Telegram.mobileprovision.
  Сертификат текущей сборки не отзывается сразу: Apple ещё обрабатывает загруженную сборку —
  его уберёт следующая сборка.

Переменные: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (файл .p8), GITHUB_RUN_NUMBER.
"""
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt  # PyJWT (+ cryptography)

API = "https://api.appstoreconnect.apple.com/v1"
BUNDLE_ID = "uz.radi.chat"
PROFILE_PREFIX = "RADI Chat CI "
P12_PASSWORD = "radi-ci"


def token():
    key = open(os.environ["ASC_KEY_PATH"], encoding="utf-8").read()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 15 * 60, "aud": "appstoreconnect-v1"},
        key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def call(method, path, body=None):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        if method == "DELETE" and e.code == 404:
            return {}
        sys.exit(f"ASC API {method} {path}: HTTP {e.code}\n{detail}")


def cleanup_old():
    res = call("GET", "/profiles?" + urllib.parse.urlencode({"limit": 200, "fields[profiles]": "name"}))
    for p in res.get("data", []):
        name = p["attributes"].get("name") or ""
        if not name.startswith(PROFILE_PREFIX):
            continue
        cert_id = name[len(PROFILE_PREFIX):].split()[0]
        print(f"cleanup: profile {p['id']} ({name}), certificate {cert_id}")
        call("DELETE", f"/profiles/{p['id']}")
        call("DELETE", f"/certificates/{cert_id}")


def bundle_id_resource():
    res = call("GET", "/bundleIds?" + urllib.parse.urlencode({"filter[identifier]": BUNDLE_ID, "limit": 50}))
    for b in res.get("data", []):
        if b["attributes"]["identifier"] == BUNDLE_ID:
            return b["id"]
    sys.exit(f"App ID {BUNDLE_ID} не найден в developer.apple.com → Identifiers")


def sh(*args):
    subprocess.run(args, check=True)


def prepare(out_dir):
    os.makedirs(out_dir + "/certs", exist_ok=True)
    os.makedirs(out_dir + "/profiles", exist_ok=True)
    cleanup_old()

    tmp = tempfile.mkdtemp()
    key_pem, csr_pem, cer, crt_pem = (os.path.join(tmp, n) for n in ("key.pem", "csr.pem", "cert.cer", "cert.pem"))
    sh("/usr/bin/openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key_pem, "-out", csr_pem,
       "-subj", "/CN=RADI Chat CI/O=RADI/C=UZ")
    csr = open(csr_pem, encoding="utf-8").read()
    cert = call("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
        "csrContent": csr, "certificateType": "DISTRIBUTION"}}})["data"]
    cert_id = cert["id"]
    print(f"certificate {cert_id} created")
    with open(cer, "wb") as f:
        f.write(base64.b64decode(cert["attributes"]["certificateContent"]))
    sh("/usr/bin/openssl", "x509", "-inform", "DER", "-in", cer, "-out", crt_pem)
    # LibreSSL (/usr/bin/openssl на macOS) делает .p12, который понимает `security import`.
    # Пустой пароль macOS не принимает — временный пароль P12_PASSWORD (файл живёт только в сборке).
    sh("/usr/bin/openssl", "pkcs12", "-export", "-inkey", key_pem, "-in", crt_pem,
       "-out", out_dir + "/certs/Distribution.p12", "-passout", "pass:" + P12_PASSWORD)

    run = os.environ.get("GITHUB_RUN_NUMBER", "0")
    prof = call("POST", "/profiles", {"data": {
        "type": "profiles",
        "attributes": {"name": f"{PROFILE_PREFIX}{cert_id} #{run}", "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": bundle_id_resource()}},
            "certificates": {"data": [{"type": "certificates", "id": cert_id}]},
        }}})["data"]
    print(f"profile {prof['id']} created")
    with open(out_dir + "/profiles/Telegram.mobileprovision", "wb") as f:
        f.write(base64.b64decode(prof["attributes"]["profileContent"]))


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "prepare":
        prepare(os.path.abspath(sys.argv[2]))
    else:
        sys.exit(__doc__)
