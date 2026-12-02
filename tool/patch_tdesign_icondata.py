#!/usr/bin/env python3
"""让 tdesign_flutter 0.2.x 能在 IconData 变为 final 的 Flutter 上编译。

Flutter 3.32 起 IconData 是 final class，tdesign_flutter 0.2.x 的
`_TDIconsData extends IconData` 会直接导致 kernel 编译失败。该类多出来的
name 字段在库内没有被读取。把常量改成 IconData 即可，对外仍是 IconData。

脚本是幂等的，供 macOS / iOS 的 Xcode 构建阶段在每次编译前调用。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path


def _package_root(config_path: Path, root_uri: str) -> Path:
    if root_uri.startswith("file://"):
        return Path(root_uri[len("file://") :])
    return (config_path.parent / root_uri).resolve()


def main() -> int:
    app_root = Path(__file__).resolve().parents[1]
    config_path = app_root / ".dart_tool" / "package_config.json"
    if not config_path.exists():
        print("skip tdesign patch: package_config.json not found", file=sys.stderr)
        return 0

    config = json.loads(config_path.read_text())
    package = next(
        (item for item in config.get("packages", []) if item.get("name") == "tdesign_flutter"),
        None,
    )
    if package is None:
        return 0

    icon_file = (
        _package_root(config_path, package["rootUri"])
        / "lib"
        / "src"
        / "components"
        / "icon"
        / "td_icons.dart"
    )
    if not icon_file.exists():
        # 1.x 已把图标拆到 tdesign_flutter_icons，不再有这个文件。
        return 0

    text = icon_file.read_text()
    if "class _TDIconsData extends IconData" not in text:
        return 0

    patched, class_count = re.subn(
        r"@immutable\nclass _TDIconsData extends IconData \{\n.*?\n\}\n\n",
        "",
        text,
        count=1,
        flags=re.S,
    )
    if class_count != 1:
        print(f"tdesign patch failed: unexpected _TDIconsData class in {icon_file}", file=sys.stderr)
        return 1

    patched, const_count = re.subn(
        r"_TDIconsData\((0x[0-9A-Fa-f]+),\s*'[^']*'\)",
        r"IconData(\1, fontFamily: 'TDIcons', fontPackage: 'tdesign_flutter')",
        patched,
    )
    patched = patched.replace("<String, _TDIconsData>", "<String, IconData>")
    if const_count == 0 or "_TDIconsData" in patched:
        print(f"tdesign patch failed: leftover _TDIconsData in {icon_file}", file=sys.stderr)
        return 1

    icon_file.write_text(patched)
    print(f"Patched {icon_file} ({const_count} icons)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
