# 网页包同步脚本（批H5）：主仓库 → Steam 4.7.2 Godot web 导出 → 哔哩哔哩 Toy 白名单适配 → H5 工程。
# 用法：python package_web.py
# 产物：FictForecastH5/site/（散文件，可直接文件夹上传）+ FictForecastH5/幻想气象局 H5.zip（Toy 上传）
# 规则：见 FictForecastH5/移植规则/基本移植规则.md（index.html 入口、相对路径、扩展名白名单）。
import io
import os
import re
import shutil
import subprocess
import sys
import zipfile

REPO = os.path.dirname(os.path.abspath(__file__))
H5 = r"D:\Hyomumoene\game\FictForecastH5"
STEAM_GODOT = r"D:\SteamLibrary\steamapps\common\Godot Engine\godot.windows.opt.tools.64.exe"
PRESET = "Web"
STAGE = os.path.join(REPO, "..", "_snapshots", "web")
SITE = os.path.join(H5, "site")
ZIP_PATH = os.path.join(H5, "幻想气象局 FictForecast H5.zip")
# 哔哩哔哩 Toy 扩展名白名单（规则文档摘录）
WHITELIST = {".html", ".htm", ".css", ".js", ".json", ".wasm", ".data", ".md", ".csv",
             ".tsv", ".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp", ".ico",
             ".woff2", ".woff", ".ttf", ".eot", ".mp3", ".wav", ".ogg", ".m4a",
             ".mp4", ".webm", ".atlas", ".ani", ".part", ".nani", ".unityweb"}


def fail(msg):
    print("ABORT:", msg)
    sys.exit(1)


def main():
    os.makedirs(STAGE, exist_ok=True)
    out_html = os.path.join(STAGE, "index.html")
    cmd = [STEAM_GODOT, "--headless", "--path", REPO, "--export-release", PRESET, out_html]
    print("export:", " ".join(cmd))
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 or not os.path.exists(out_html):
        print(r.stdout[-3000:])
        print(r.stderr[-3000:])
        fail("web export failed")
    # pck → data（哔哩哔哩白名单无 .pck；引用只在 index.html 的 GODOT_CONFIG）
    pck = os.path.join(STAGE, "index.pck")
    data = os.path.join(STAGE, "index.data")
    if os.path.exists(pck):
        shutil.move(pck, data)
    html_path = out_html
    with io.open(html_path, "r", encoding="utf-8") as f:
        html = f.read()
    html = html.replace("index.pck", "index.data")
    html = html.replace('"ensureCrossOriginIsolationHeaders":true',
                        '"ensureCrossOriginIsolationHeaders":false')
    with io.open(html_path, "w", encoding="utf-8", newline="\n") as f:
        f.write(html)
    # 白名单校验
    for name in sorted(os.listdir(STAGE)):
        ext = os.path.splitext(name)[1].lower()
        if ext not in WHITELIST:
            fail(f"非白名单文件：{name}")
    # 同步散文件到 H5/site/
    os.makedirs(SITE, exist_ok=True)
    for name in os.listdir(SITE):
        p = os.path.join(SITE, name)
        if os.path.isfile(p):
            os.remove(p)
        else:
            shutil.rmtree(p)
    for name in sorted(os.listdir(STAGE)):
        shutil.copy2(os.path.join(STAGE, name), os.path.join(SITE, name))
    # 组装 zip（index.html 在根目录，禁文件夹嵌套）
    if os.path.exists(ZIP_PATH):
        os.remove(ZIP_PATH)
    with zipfile.ZipFile(ZIP_PATH, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name in sorted(os.listdir(SITE)):
            z.write(os.path.join(SITE, name), name)
    total = sum(os.path.getsize(os.path.join(SITE, n)) for n in os.listdir(SITE))
    wasm = os.path.getsize(os.path.join(SITE, "index.wasm"))
    # wasm 无 pthread 符号（线程版才需要 COOP/COEP 隔离头）
    with open(os.path.join(SITE, "index.wasm"), "rb") as f:
        head = f.read(2 * 1024 * 1024)
    if b"pthread" in head:
        fail("wasm 含 pthread 符号——似乎是线程版，哔哩哔哩无隔离头会失败")
    print("site files:", len(os.listdir(SITE)), f" raw {total/1048576:.1f} MB  wasm {wasm/1048576:.1f} MB")
    print("zip:", f"{os.path.getsize(ZIP_PATH)/1048576:.2f} MB ->", ZIP_PATH)
    print("OK — 上传方式见 FictForecastH5/移植规则/基本移植规则.md")


if __name__ == "__main__":
    main()
