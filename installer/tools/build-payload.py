#!/usr/bin/env python3
"""Сборка payload из вытянутого с планшета staging-дерева.

Что делает:
  * выкидывает мусор (*.bak*, *.orig*, __pycache__, *.pyc, *.swp, *~, *.part);
  * выкидывает каталоги *.wants (включение юнитов делает install.sh);
  * переносит /etc/os-release и /etc/fstab в reference/ (не перезаписываются);
  * заменяет зашитые имя пользователя, домашний каталог и UID на плейсхолдеры
    @ZBUSER@, @ZBHOME@, @ZBUID@ — install.sh подставляет значения цели;
  * пишет manifest.json (путь, режим, sha256) для проверки после установки.

Использование: build-payload.py <staging> <payload> [пользователь] [uid]
Пользователь по умолчанию — единственный каталог в <staging>/home, uid — 1001.
"""
import hashlib
import json
import os
import re
import shutil
import sys

SKIP_DIR_PARTS = {"__pycache__"}
SKIP_DIR_SUFFIX = (".bak", ".wants")
SKIP_FILE_SUFFIX = (".pyc", ".swp", "~", ".part", ".orig15")
REFERENCE = {"etc/os-release", "etc/fstab"}


def skip_dir(name):
    return name in SKIP_DIR_PARTS or name.endswith(SKIP_DIR_SUFFIX)


def skip_file(name):
    if name.endswith(SKIP_FILE_SUFFIX):
        return True
    if ".bak" in name or ".orig" in name:
        return True
    return False


def is_text(path):
    try:
        with open(path, "rb") as f:
            head = f.read(8192)
    except OSError:
        return False
    return b"\x00" not in head


def detect_user(stage):
    home = os.path.join(stage, "home")
    if os.path.isdir(home):
        names = [n for n in os.listdir(home)
                 if os.path.isdir(os.path.join(home, n))]
        if len(names) == 1:
            return names[0]
    return None


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    stage, payload = sys.argv[1], sys.argv[2]
    user = sys.argv[3] if len(sys.argv) > 3 else detect_user(stage)
    uid = sys.argv[4] if len(sys.argv) > 4 else "1001"
    if not user:
        raise SystemExit("не удалось определить пользователя — укажите его третьим аргументом")

    replacements = [
        ("/home/" + user, "@ZBHOME@"),
        ("/run/user/" + uid, "/run/user/@ZBUID@"),
        ("reuid=" + uid, "reuid=@ZBUID@"),
        ("regid=" + uid, "regid=@ZBUID@"),
    ]
    re_user = re.compile(r"\b" + re.escape(user) + r"\b")
    re_uid = re.compile(r"\b" + re.escape(uid) + r"\b")
    home_prefix = "home/" + user + "/"

    def templated(data):
        for old, new in replacements:
            data = data.replace(old, new)
        data = re_user.sub("@ZBUSER@", data)
        data = re_uid.sub("@ZBUID@", data)
        return data

    tree = os.path.join(payload, "tree")
    ref = os.path.join(payload, "reference")
    if os.path.isdir(tree):
        shutil.rmtree(tree)
    os.makedirs(tree, exist_ok=True)
    os.makedirs(ref, exist_ok=True)

    manifest = []
    changed = 0
    for root, dirs, files in os.walk(stage):
        dirs[:] = [d for d in dirs if not skip_dir(d)]
        for name in files:
            if skip_file(name):
                continue
            src = os.path.join(root, name)
            if os.path.islink(src):
                continue
            rel = os.path.relpath(src, stage)
            if rel in REFERENCE:
                shutil.copy2(src, os.path.join(ref, os.path.basename(rel)))
                continue
            if rel.startswith(home_prefix):
                rel = "home/USER/" + rel[len(home_prefix):]
            dst = os.path.join(tree, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if is_text(src):
                with open(src, "rb") as f:
                    raw = f.read()
                try:
                    text = raw.decode("utf-8")
                except UnicodeDecodeError:
                    shutil.copy2(src, dst)
                else:
                    new = templated(text)
                    if new != text:
                        changed += 1
                    with open(dst, "w", encoding="utf-8") as f:
                        f.write(new)
                    shutil.copystat(src, dst)
            else:
                shutil.copy2(src, dst)
            manifest.append({
                "path": rel,
                "mode": oct(os.stat(dst).st_mode & 0o7777),
                "sha256": sha256(dst),
            })

    manifest.sort(key=lambda m: m["path"])
    with open(os.path.join(payload, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump({"files": manifest,
                   "template_placeholders": ["@ZBUSER@", "@ZBHOME@", "@ZBUID@"]},
                  f, indent=1, ensure_ascii=False)
    print("файлов в дереве: %d, шаблонизировано: %d" % (len(manifest), changed))


if __name__ == "__main__":
    main()
