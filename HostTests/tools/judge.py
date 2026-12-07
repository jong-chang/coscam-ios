#!/usr/bin/env python3
"""ホストテストの合否判定。結果 JSON を読み、合格数が期待値と一致するかまで確かめる。
使い方: judge.py KIND PATH EXPECTED
  checks    {"passed": bool, "checks": [{"passed": bool}, ...]}   EXPECTED = 検査数
  passfail  {"pass": n, "fail": m}                                EXPECTED = 合格数
  journal   {"passed": n, "failed": m または一覧}                 EXPECTED = 合格数
  menu      {"passed": bool, "count": n, "results": [...]}        EXPECTED = 検査数
  policy    checks と同じ形。失敗してよい検査名の一覧ファイルを EXPECTED の後ろに渡す
  wiring    PATH = wiring.json、EXPECTED = ソースフォルダ（文字列の出現行数を期待値と比べる）
1 行だけ出力する（"OK ..." または "NG ..."）。合格なら終了コード 0。
検査数を固定しているのは、検査が黙って減ったときに気づくため。"""
import json
import sys
from pathlib import Path


def main() -> int:
    kind, path = sys.argv[1], Path(sys.argv[2])
    if kind == "wiring":
        src = Path(sys.argv[3])
        bad, rows = [], json.loads(path.read_text())
        for row in rows:
            lines = (src / row["file"]).read_text().splitlines()
            got = sum(1 for line in lines if row["needle"] in line)
            if got != row["expected"]:
                bad.append(f'{row["name"]}={got}(期待 {row["expected"]})')
        print(("NG " + ", ".join(bad)) if bad else f"OK {len(rows)}/{len(rows)}")
        return 1 if bad else 0

    expected = int(sys.argv[3])
    data = json.loads(path.read_text())
    if kind == "passfail":
        ok_n, ng_n = data["pass"], data["fail"]
        good = ng_n == 0 and ok_n == expected
        print(f'{"OK" if good else "NG"} {ok_n}/{ok_n + ng_n}（期待 {expected}）')
        return 0 if good else 1
    if kind == "journal":
        failed = data["failed"]
        ng_n = failed if isinstance(failed, int) else len(failed)
        ok_n = data["passed"]
        good = ng_n == 0 and ok_n == expected
        print(f'{"OK" if good else "NG"} {ok_n}/{ok_n + ng_n}（期待 {expected}）')
        return 0 if good else 1
    if kind == "menu":
        results = data["results"]
        ok_n = sum(1 for r in results if r.get("passed") is True)
        good = data.get("passed") is True and ok_n == len(results) == expected and data.get("count") == expected
        print(f'{"OK" if good else "NG"} {ok_n}/{len(results)}（期待 {expected}）')
        return 0 if good else 1

    checks = data["checks"]
    failing = sorted(c["check"] for c in checks if c.get("passed") is not True)
    if kind == "checks":
        good = data.get("passed") is True and not failing and len(checks) == expected
        detail = "" if not failing else " 失敗: " + "; ".join(failing[:3])
        print(f'{"OK" if good else "NG"} {len(checks) - len(failing)}/{len(checks)}（期待 {expected}）{detail}')
        return 0 if good else 1
    if kind == "policy":
        allowed = sorted(line.strip() for line in Path(sys.argv[4]).read_text().splitlines()
                         if line.strip() and not line.startswith("#"))
        good = failing == allowed and len(checks) == expected
        extra = sorted(set(failing) - set(allowed))
        gone = sorted(set(allowed) - set(failing))
        detail = ""
        if extra:
            detail += " 新しい失敗: " + "; ".join(extra[:3])
        if gone:
            detail += " 一覧にあるのに失敗しなくなった: " + "; ".join(gone[:3])
        print(f'{"OK" if good else "NG"} {len(checks) - len(failing)}/{len(checks)}'
              f'（期待 {expected}、既知の失効 {len(allowed)} 件を除く）{detail}')
        return 0 if good else 1
    print(f"NG 不明な種類 {kind}")
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:  # 結果ファイルが無い・壊れている場合も不合格として扱う
        print(f"NG 判定できません: {type(error).__name__}: {error}")
        sys.exit(1)
