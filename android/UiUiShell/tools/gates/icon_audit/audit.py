#!/usr/bin/env python3
"""宿主机图标审计：桩编译 SettingsIcons.cpp / FlashIcons.cpp，逐枚举渲染 72x72 检查 alpha 覆盖率。"""
import json, os, re, subprocess, sys, tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[3]
cpp = root / 'app/src/main/cpp'

def enum_names(path):
    text = path.read_text(encoding='utf-8')
    m = re.search(r'enum class IconName\s*\{(.*?)\};', text, re.S)
    names = []
    for line in m.group(1).splitlines():
        line = re.sub(r'//.*', '', line).strip().rstrip(',')
        if line and re.match(r'^[A-Za-z_][A-Za-z0-9_]*$', line):
            names.append(line)
    return names

def main():
    settings = enum_names(cpp / 'SettingsIcons.h')
    flash = enum_names(cpp / 'FlashIcons.h')
    tmp = Path(tempfile.mkdtemp(prefix='icon_audit_'))
    (tmp / 'Path').mkdir(); (tmp / 'Scene').mkdir(); (tmp / 'UiUi/Images').mkdir(parents=True)
    (tmp / 'Path/Path.h').write_text('''#pragma once
namespace ipr { namespace path { struct Vec2 { double x; double y; }; } }
''')
    (tmp / 'Scene/ImageContent.h').write_text('''#pragma once
#include <cstddef>
#include <cstdint>
#include <vector>
namespace ipr {
struct Size { double width = 0; double height = 0; };
class ImageSource {
public:
    virtual ~ImageSource() = default;
    virtual Size pixelSize() const = 0;
    virtual bool rasterize(std::size_t width, std::size_t height, Size contentSize, std::vector<std::uint8_t> &pixels) const = 0;
};
}
''')
    (tmp / 'UiUi/Images/Image.h').write_text('''#pragma once
#include "Scene/ImageContent.h"
#include <memory>
namespace uiui {
enum class ImageRenderingMode { AlwaysTemplate };
class Image {
public:
    static std::shared_ptr<Image> fromSource(std::shared_ptr<ipr::ImageSource> source, double) {
        auto image = std::make_shared<Image>(); image->source_ = std::move(source); return image;
    }
    std::shared_ptr<const Image> withRenderingMode(ImageRenderingMode) const { return std::make_shared<Image>(*this); }
    std::shared_ptr<ipr::ImageSource> source_;
};
}
''')
    def gen_main(ns, header, names, fn):
        entries = ','.join(f'{{"{n}", {ns}::IconName::{n}}}' for n in names)
        return f'''#include "{header}"
#include "UiUi/Images/Image.h"
#include <cstdio>
#include <vector>
int main() {{
  struct Item {{ const char *name; {ns}::IconName value; }};
  Item items[] = {{{entries}}};
  std::printf("[");
  bool first = true;
  for (auto &it : items) {{
    auto image = {ns}::{fn}(it.value);
    bool ok = false; long nonzero = 0; int minx = 99, miny = 99, maxx = -1, maxy = -1;
    if (image && image->source_) {{
      std::vector<unsigned char> pixels;
      auto size = image->source_->pixelSize();
      if (image->source_->rasterize(72, 72, size, pixels) && pixels.size() == 72 * 72 * 4) {{
        for (int y = 0; y < 72; ++y) for (int x = 0; x < 72; ++x) {{
          unsigned char alpha = pixels[(y * 72 + x) * 4 + 3];
          if (alpha > 8) {{ ++nonzero; if (x < minx) minx = x; if (y < miny) miny = y; if (x > maxx) maxx = x; if (y > maxy) maxy = y; }}
        }}
        ok = nonzero > 12;
      }}
    }}
    if (!first) std::printf(",");
    first = false;
    std::printf("{{\\"name\\":\\"%s\\",\\"ok\\":%s,\\"nonzero\\":%ld,\\"bbox\\":[%d,%d,%d,%d]}}", it.name, ok ? "true" : "false", nonzero, minx, miny, maxx, maxy);
  }}
  std::printf("]\\n");
  return 0;
}}
'''
    files = []
    for ns, header, names, fn, src in [
        ('settingsui', 'SettingsIcons.h', settings, 'iconImage', 'SettingsIcons.cpp'),
        ('flashui', 'FlashIcons.h', flash, 'iconImage', 'FlashIcons.cpp'),
    ]:
        hdr = tmp / f'{ns}_test.cpp'
        hdr.write_text(gen_main(ns, header, names, fn))
        exe = tmp / f'{ns}_audit'
        cmd = ['g++', '-std=c++17', '-O1', '-I', str(tmp), '-I', str(cpp), str(hdr), str(cpp / src), '-o', str(exe)]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            print(r.stderr[:2000], file=sys.stderr); return 2
        out = subprocess.run([str(exe)], capture_output=True, text=True, check=True)
        data = json.loads(out.stdout)
        files.append({'group': ns, 'count': len(data), 'ok': sum(1 for x in data if x['ok']), 'icons': data})
    # 资源图标审计：Manifest 启动图标 + 5 个密度 mipmap + 发现模块品牌图（PNG 签名/宽高有效）。
    asset_issues = []
    def png_size(p):
        if not p.is_file():
            return None
        data = p.read_bytes()
        if len(data) < 24 or data[:8] != b'\x89PNG\r\n\x1a\n':
            return None
        w = int.from_bytes(data[16:20], 'big'); h = int.from_bytes(data[20:24], 'big')
        return (w, h) if w > 0 and h > 0 else None
    manifest = (root / 'app/src/main/AndroidManifest.xml').read_text(encoding='utf-8')
    if 'android:icon="@mipmap/ic_launcher"' not in manifest:
        asset_issues.append('AndroidManifest 缺少 android:icon="@mipmap/ic_launcher"')
    for d, expected in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)]:
        f = root / f'app/src/main/res/mipmap-{d}/ic_launcher.png'
        size = png_size(f)
        if size != (expected, expected):
            asset_issues.append(f'启动图标 {d} 期望 {expected}x{expected}，实际 {size}')
    marks = sorted((root / 'app/src/main/assets/discover_marks').glob('*.png'))
    if len(marks) < 6:
        asset_issues.append(f'发现模块品牌图数量不足：{len(marks)}')
    mark_info = []
    for f in marks:
        size = png_size(f)
        if not size:
            asset_issues.append(f'品牌图损坏：{f.name}')
        else:
            mark_info.append({'name': f.name, 'size': list(size)})
    tab_cpp = (cpp / 'ShellTabTemplates.cpp').read_text(encoding='utf-8')
    tab_icons = ['makeMediaLibraryIcon', 'makeFlashIcon', 'makeDiscoverIcon', 'makeSubscriptionsIcon', 'makeSettingsIcon']
    missing_tabs = [n for n in tab_icons if n not in tab_cpp]
    if missing_tabs:
        asset_issues.append('底栏模板图标缺失：' + ','.join(missing_tabs))
    all_ok = all(x['ok'] for g in files for x in g['icons']) and not asset_issues
    report = {'ok': all_ok, 'groups': files, 'assets': {'ok': not asset_issues, 'issues': asset_issues,
              'marks': mark_info, 'launcher': 5, 'tabTemplates': len(tab_icons)}}
    out_path = root / 'tools/gates/icon_audit/last_report.json'
    out_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    bad = [f"{g['group']}:{x['name']}" for g in files for x in g['icons'] if not x['ok']]
    print(json.dumps({'ok': all_ok, 'settings': files[0]['ok'], 'settingsTotal': files[0]['count'],
                      'flash': files[1]['ok'], 'flashTotal': files[1]['count'], 'bad': bad,
                      'assetIssues': asset_issues, 'marks': len(mark_info), 'tabTemplates': len(tab_icons)}, ensure_ascii=False))
    return 0 if all_ok else 1

if __name__ == '__main__':
    sys.exit(main())
