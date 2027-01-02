#!/usr/bin/env bash
# 一条命令完成发布：升版本 → 两道门禁 → 构建 → 打包 → 上传 ipa 与源码门禁 ZIP
#
# 版本规则见 tools/bump_version.py：0.0.1 → 0.0.2 … 0.0.9 → 0.1.0 → 0.1.1 …
# 上传目标固定为飞书「豆包对话文件」资料库。
set -euo pipefail
cd "$(dirname "$0")"

export PATH="$HOME/.local/bin:$PATH"

FOLDER_TOKEN="N3AofdQFqlkBgLdY0fscuVwZ6ly"
PROJECT_DIR="$(cd .. && pwd)"

echo "── 1/4 升版本 ──"
python3 tools/bump_version.py --write

VERSION=$(python3 -c "import plistlib;print(plistlib.load(open('Info.plist','rb'))['CFBundleShortVersionString'])")

echo "── 2/4 构建（含质量门禁与行为门禁）──"
./build_unsigned_ipa.sh

echo "── 3/4 打包源码与门禁 ──"
cp MOM-unsigned.ipa "$PROJECT_DIR/MOM-unsigned.ipa"
rm -f "$PROJECT_DIR/MOM-src.zip"
zip -qr "$PROJECT_DIR/MOM-src.zip" \
  Sources Vendor gates tools Resources \
  Package.swift Info.plist xtool.yml build_unsigned_ipa.sh release.sh \
  README.md SUBSCRIPTION_MODULE_AUDIT.md HUANGGUO_MODULE_AUDIT.md .last_release_version

echo "── 4/4 上传到豆包对话文件 ──"
IPA_OUT=$(lark-cli drive +upload --file "$PROJECT_DIR/MOM-unsigned.ipa" --folder-token "$FOLDER_TOKEN")
ZIP_OUT=$(lark-cli drive +upload --file "$PROJECT_DIR/MOM-src.zip" \
  --folder-token "$FOLDER_TOKEN" --name "MOM ${VERSION} 源码.zip")

echo "$IPA_OUT" | grep -E '"(file_name|file_token|url)"' || true
echo "$ZIP_OUT" | grep -E '"(file_name|file_token|url)"' || true

echo
echo "发布完成：MOM ${VERSION}"
echo "  本地 ipa: $PROJECT_DIR/MOM-unsigned.ipa"
echo "  本地 zip: $PROJECT_DIR/MOM-src.zip"