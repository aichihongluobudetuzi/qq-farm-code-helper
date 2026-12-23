#!/usr/bin/env bash
# 在设备上（或任何有 ldid 的机器）把未签名的 FarmHelper.app 做成白巨魔 / 越狱可安装的 README
# 假签名 IPA。package-trollstore.py 需要 macOS 的 /usr/bin/codesign，这里改用 ldid -S，
# entitlements 直接复用 ios/Config/ 下的模板，只把 $(AppIdentifierPrefix) 换成 TROLLTROLL.。
#
# 用法: trollstore-sign.sh <FarmHelper.app> <out.ipa>
# 依赖: ldid、zip、python3（设备上均自带；不要用 /usr/libexec/PlistBuddy，设备上没有）
set -euo pipefail

APP="${1:?需要 FarmHelper.app 路径}"
OUT="${2:?需要输出 .ipa 路径}"
TEAM="TROLLTROLL"
APP_ID="io.github.ccpopy.farmhelper"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

[ -d "$APP" ] || { echo "app bundle 不存在: $APP" >&2; exit 1; }
[ -d "$APP/PlugIns/FarmHelperTunnel.appex" ] \
  || { echo "缺少 PlugIns/FarmHelperTunnel.appex: $APP" >&2; exit 1; }
command -v ldid >/dev/null || { echo "找不到 ldid" >&2; exit 1; }
command -v zip >/dev/null || { echo "找不到 zip" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
mkdir -p "$(dirname "$OUT")"
OUT="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
PAYLOAD="$TMP/Payload"
mkdir -p "$PAYLOAD"
cp -R "$APP" "$PAYLOAD/FarmHelper.app"
STAGED="$PAYLOAD/FarmHelper.app"
APPEX="$STAGED/PlugIns/FarmHelperTunnel.appex"

# 生成两份 entitlements，并在 Info.plist 写入 package-trollstore.py 同样的两个键。
python3 - "$ROOT" "$STAGED" "$APPEX" "$TMP" "$TEAM" "$APP_ID" <<'PY'
import plistlib, sys
from pathlib import Path

root, app, appex, tmp, team, app_id = sys.argv[1:7]
root, app, appex, tmp = map(Path, (root, app, appex, tmp))
KEYCHAIN = team + "." + app_id


def expand(value):
    if isinstance(value, str):
        return value.replace("$(AppIdentifierPrefix)", team + ".")
    if isinstance(value, list):
        return [expand(item) for item in value]
    if isinstance(value, dict):
        return {key: expand(item) for key, item in value.items()}
    return value


def build(bundle, identifier, template, out_name):
    info_path = bundle / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    if info["CFBundleIdentifier"] != identifier:
        raise SystemExit(f"{bundle}: CFBundleIdentifier 是 {info['CFBundleIdentifier']}，应为 {identifier}")
    info["SharedKeychainAccessGroup"] = KEYCHAIN
    info["FarmHelperTrollStoreBuild"] = True
    info_path.write_bytes(plistlib.dumps(info))

    ent = expand(plistlib.loads((root / "Config" / template).read_bytes()))
    ent["application-identifier"] = team + "." + identifier
    ent["com.apple.developer.team-identifier"] = team
    expected = {
        "application-identifier": team + "." + identifier,
        "com.apple.developer.team-identifier": team,
        "com.apple.developer.networking.networkextension": ["packet-tunnel-provider"],
        "com.apple.security.application-groups": [KEYCHAIN.replace(team + ".", "group.")],
        "keychain-access-groups": [KEYCHAIN],
    }
    for key, value in expected.items():
        if ent.get(key) != value:
            raise SystemExit(f"{identifier}: {key} 是 {ent.get(key)!r}，应为 {value!r}")
    if "$(" in str(ent):
        raise SystemExit(f"{identifier}: entitlements 里还有未展开的变量")
    out = tmp / (identifier + ".entitlements.plist")
    out.write_bytes(plistlib.dumps(ent))
    print(out)


build(appex, app_id + ".tunnel", "FarmHelperTunnel.entitlements", "tunnel")
build(app, app_id, "FarmHelper.entitlements", "app")
PY

APP_ENT="$TMP/$APP_ID.entitlements.plist"
TUNNEL_ENT="$TMP/$APP_ID.tunnel.entitlements.plist"

# 先签内嵌扩展与库，再签外层主应用。
find "$STAGED" -type d -name '*.framework' | while read -r fw; do
  ldid -S "$fw/$(basename "$fw" .framework)"
done
ldid -S"$TUNNEL_ENT" "$APPEX/FarmHelperTunnel"
ldid -S"$APP_ENT" "$STAGED/FarmHelper"

# 校验签进去的东西，而不是只看输入文件。
ldid -e "$STAGED/FarmHelper" | grep -q "TROLLTROLL\.$APP_ID<" \
  || { echo "主应用 application-identifier 校验失败" >&2; exit 1; }
ldid -e "$APPEX/FarmHelperTunnel" | grep -q "TROLLTROLL\.$APP_ID\.tunnel<" \
  || { echo "扩展 application-identifier 校验失败" >&2; exit 1; }
ldid -e "$APPEX/FarmHelperTunnel" | grep -q "packet-tunnel-provider" \
  || { echo "扩展缺少 Network Extension 权限" >&2; exit 1; }

rm -f "$OUT"
(cd "$TMP" && zip -qry "$OUT" Payload)
echo "白巨魔包: $OUT"
echo "安装: icli url open \"apple-magnifier://install?url=<percent-encoded 下载地址>\""