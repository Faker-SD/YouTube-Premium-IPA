#!/usr/bin/env python3
"""Actualiza source.json (formato AltStore/Feather) con el build nuevo.

Uso: update_source.py <ipa> <yt_version> <build_number> <download_url> <bundle_id> <name> <repo>
"""
import json
import os
import sys
from datetime import datetime, timezone

ipa, yt_version, build, url, bundle_id, name, repo = sys.argv[1:8]
path = "source.json"
raw = f"https://raw.githubusercontent.com/{repo}/main"

if os.path.exists(path):
    with open(path) as f:
        source = json.load(f)
else:
    source = {}

source.update({
    "name": "YouTube Plus (Faker-SD)",
    "identifier": f"io.github.{repo.split('/')[0].lower()}.ytplus",
    "sourceURL": f"{raw}/source.json",
    "iconURL": f"{raw}/Resources/icon.png",
    "tintColor": "#FF0033",
})

apps = source.setdefault("apps", [])
app = next((a for a in apps if a.get("bundleIdentifier") == bundle_id), None)
if app is None:
    app = {"bundleIdentifier": bundle_id, "versions": []}
    apps.insert(0, app)

app.update({
    "name": name,
    "bundleIdentifier": bundle_id,
    "developerName": "Faker-SD",
    "subtitle": "YouTube Plus + 2x al mantener presionado en Shorts",
    "localizedDescription": "YouTube con YouTube Plus y mantener presionado en Shorts para ver a 2x.",
    "iconURL": f"{raw}/Resources/icon.png",
    "tintColor": "#FF0033",
    "category": "entertainment",
})

# version = versión de YouTube; buildVersion = número de build.
# El workflow pone ese mismo número como CFBundleVersion dentro de la IPA,
# así Feather/AltStore ven un build nuevo como update y no marcan update falso
# después de instalarlo.
version = yt_version
date = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
entry = {
    "version": version,
    "buildVersion": build,
    "date": date,
    "localizedDescription": f"Build #{build} (YouTube {yt_version})",
    "downloadURL": url,
    "size": os.path.getsize(ipa),
}

versions = [v for v in app.get("versions", []) if str(v.get("buildVersion")) != build]
app["versions"] = ([entry] + versions)[:10]

# Campos "legacy" que leen versiones viejas de Feather/AltStore
app.update({
    "version": version,
    "versionDate": date,
    "downloadURL": url,
    "size": entry["size"],
})

source.setdefault("news", [])

with open(path, "w") as f:
    json.dump(source, f, indent=2, ensure_ascii=False)
    f.write("\n")

print(f"source.json actualizado: {name} {version} -> {url}")
