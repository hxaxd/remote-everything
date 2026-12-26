#!/usr/bin/env python3
"""Check project wiring on hosts without the HarmonyOS SDK."""

import json
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parent
MODULE = ROOT / "entry/src/main"
SOURCE = MODULE / "ets"
TESTS = ROOT / "entry/src/ohosTest"
BEHAVIOR = ROOT.parent / "behavior/fixtures"
failures: list[str] = []


def load(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        raise SystemExit(f"{path}: {error}") from error


def resource_names(directory: Path, kind: str) -> set[str]:
    return {item["name"] for item in load(directory / f"element/{kind}.json")[kind]}


def check_media(base: Path, manifest: dict) -> None:
    media = {file.stem for file in (base / "media").iterdir()}
    names = set(re.findall(r"\$media:(\w+)", json.dumps(manifest)))
    for file in (base / "media").glob("*.json"):
        names.update(re.findall(r"\$media:(\w+)", json.dumps(load(file))))
    for name in sorted(names - media):
        failures.append(f"{base.relative_to(ROOT)}: missing media {name}")


for relative in ("build-profile.json5", "entry/build-profile.json5", "oh-package.json5",
                 "entry/oh-package.json5", "hvigor/hvigor-config.json5", "entry/src/ohosTest/module.json5"):
    if re.search(r"signingConfigs|storePassword|keyPassword|\.p12|\.cer\b|\.p7b", json.dumps(load(ROOT / relative))):
        failures.append(f"{relative}: signing material belongs in the environment")

app = load(ROOT / "AppScope/app.json5")["app"]
module = load(MODULE / "module.json5")["module"]
if re.search(r'"(storePassword|keyPassword|password)"\s*:', json.dumps(module)):
    failures.append("module.json5: a password is written into the manifest")

permissions = {item["name"] for item in module["requestPermissions"]}
for permission in ("ohos.permission.ACCESS_CERT_MANAGER", "ohos.permission.INTERNET"):
    if permission not in permissions:
        failures.append(f"module.json5: missing {permission}")

abilities = {ability["name"]: ability for ability in module["abilities"]}
main = abilities[module["mainElement"]]
if not main["exported"] or not any(
    uri.get("scheme") == "remote-everything" and uri.get("host") == "setup"
    for skill in main["skills"] if "ohos.want.action.viewData" in skill["actions"]
    for uri in skill.get("uris", [])
):
    failures.append("module.json5: the main ability cannot open invitation links")

for entry in [module, *abilities.values()]:
    if not (MODULE / entry["srcEntry"]).is_file():
        failures.append(f"module.json5: missing entry {entry['srcEntry']}")

base = MODULE / "resources/base"
scope = ROOT / "AppScope/resources/base"
check_media(scope, app)
check_media(base, module)
if app["label"].removeprefix("$string:") not in resource_names(scope, "string"):
    failures.append("AppScope: missing app label")
for color in set(re.findall(r"\$color:(\w+)", json.dumps(module))) - resource_names(base, "color"):
    failures.append(f"module.json5: missing color {color}")

profile = module["pages"].removeprefix("$profile:")
pages = load(base / f"profile/{profile}.json")["src"]
if not pages:
    failures.append(f"{profile}: no pages registered")
for page in pages:
    if not (SOURCE / f"{page}.ets").is_file():
        failures.append(f"{profile}: missing page {page}")

forbidden = {
    r"\bpinSet\b": "nonexistent Network Kit pinSet option",
    r"\bassetStore\.": "nonexistent Asset Store API",
    r"MixedMode\.Compatibility": "insecure mixed-content compatibility mode",
    r"forceDarkAccess\s*\(\s*true": "web content must preserve its colors",
    r"clearClientAuthenticationCache": "clearing the client-auth cache can time out a challenge",
    r"as\s+any\b": "ArkTS any escape",
    r"(?i)//\s*(stub|todo|placeholder)\b": "unfinished implementation marker",
}
owners = {
    "cookie replacement": r"WebCookieManager\.(setCookie|configCookie|clearAllCookies)|WebStorage\.deleteAllData",
    "screen rotation": r"setPreferredOrientation",
}
holders = {name: set() for name in owners}
strings = set(re.findall(r"\$string:(\w+)", json.dumps(module)))
for directory in (SOURCE, TESTS / "ets"):
    for path in sorted(directory.rglob("*.ets")):
        text = path.read_text(encoding="utf-8")
        for specifier in re.findall(r"""from\s+['"](\.[^'"]+)['"]""", text):
            candidate = path.parent / specifier
            if not candidate.is_file() and not Path(f"{candidate}.ets").is_file():
                failures.append(f"{path.relative_to(ROOT)}: unresolved import {specifier}")
        if directory != SOURCE:
            continue
        for pattern, reason in forbidden.items():
            if re.search(pattern, text):
                failures.append(f"{path.relative_to(ROOT)}: {reason}")
        for name, pattern in owners.items():
            if re.search(pattern, text):
                holders[name].add(str(path.relative_to(ROOT)))
        for page in re.findall(r"""loadContent\(\s*['"]([^'"]+)['"]""", text):
            if page not in pages:
                failures.append(f"{path.relative_to(ROOT)}: page {page} is not registered")
        strings.update(re.findall(r"""(?:Strings\.(?:text|text1|text2|byName)|showToast)\(\s*['"]([^'"]+)['"]""", text))

for name, paths in holders.items():
    if len(paths) > 1:
        failures.append(f"{name} has multiple owners: {sorted(paths)}")

keys = set(load(BEHAVIOR / "message-keys.json"))
for case in load(BEHAVIOR / "errors.json")["cases"]:
    if case["key"] not in keys:
        failures.append(f"errors.json: unknown message key {case['key']}")
for language in ("base", "zh_CN"):
    available = resource_names(MODULE / "resources" / language, "string")
    required = {name.replace(".", "_") for name in strings | keys}
    for missing in sorted(required - available):
        failures.append(f"resources/{language}: missing string {missing}")

if not (TESTS / "ets/test/List.test.ets").is_file():
    failures.append("ohosTest: missing test suite entry")
for fixture in sorted(BEHAVIOR.glob("*.json")):
    copy = TESTS / "resources/rawfile/behavior" / fixture.name
    if not copy.is_file() or load(copy) != load(fixture):
        failures.append(f"ohosTest: missing or outdated {fixture.name}")

if failures:
    raise SystemExit("\n".join(failures))
print("HarmonyOS source audit passed.")
