"""生成 Windows x64 自包含目录和 ZIP。可在 macOS 或 Windows 上运行。"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.request import urlopen
from zipfile import ZipFile, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "app/VRun.Windows"
DIST = ROOT / "dist"
PYTHON = "python-3.12.10-embed-amd64.zip"
SHA256 = "4acbed6dd1c744b0376e3b1cf57ce906f9dc9e95e68824584c8099a63025a3c3"
OUTPUT = "VRun-Windows-x64.zip"


def run(*args):
    subprocess.run([str(a) for a in args], cwd=ROOT, check=True)


def python_runtime(runtime: Path, cached: Path | None, offline: bool):
    source = cached or runtime.parent / PYTHON
    if cached is None:
        with urlopen("https://www.python.org/ftp/python/3.12.10/" + PYTHON, timeout=120) as response:
            source.write_bytes(response.read())
    if hashlib.sha256(source.read_bytes()).hexdigest() != SHA256:
        raise ValueError("Python 官方嵌入包哈希校验失败")
    with ZipFile(source) as package:
        package.extractall(runtime)
    if cached is None:
        source.unlink()
    # 嵌入版忽略外部 PYTHONPATH。site 负责处理 pywin32.pth 及其 DLL 搜索路径。
    (runtime / "python312._pth").write_text(
        "python312.zip\n.\n..\\src\nLib\\site-packages\nimport site\n", encoding="ascii")
    target = runtime / "Lib/site-packages"
    run("uv", "pip", "install", *(["--offline"] if offline else []),
        "--target", target, "--python-version", "3.12", "--python-platform", "x86_64-pc-windows-msvc",
        "--only-binary", ":all:", "--link-mode", "copy", "-r", PROJECT / "requirements-win-x64.txt")
    # 控制台入口使用构建机的解释器路径，不属于应用的运行依赖。
    for name in ("bin", "Scripts"):
        if (target / name).is_dir():
            shutil.rmtree(target / name)
    for name in ("win32/win32security.pyd", "win32/win32service.pyd", "pywin32_system32/pywintypes312.dll",
                 "numpy/__init__.py", "pymobiledevice3/remote/userspace_tunnel.py"):
        if not (target / name).is_file():
            raise FileNotFoundError(name)


def publish(app: Path, offline: bool):
    if not offline:
        run("dotnet", "restore", PROJECT, "-r", "win-x64")
    run("dotnet", "publish", PROJECT, "-c", "Release", "-r", "win-x64",
        "--no-restore", "--self-contained", "true", "-o", app)
    # 使用还原得到的精确版本路径，保留运行时和 WebView2 的许可文件。
    assets = json.loads((PROJECT / "obj/project.assets.json").read_text(encoding="utf-8-sig"))
    notices = app / "licenses"
    notices.mkdir()
    for name, metadata in assets["libraries"].items():
        if not name.startswith("Microsoft.Web.WebView2/"):
            continue
        for directory in assets["packageFolders"]:
            folder = Path(directory) / metadata["path"]
            if folder.is_dir():
                for notice in ("LICENSE.txt", "NOTICE.txt"):
                    shutil.copyfile(folder / notice, notices / ("WebView2-" + notice))
                break
    if not (notices / "WebView2-LICENSE.txt").is_file():
        raise FileNotFoundError("WebView2 许可文件")
    for pack in ("microsoft.netcore.app.runtime.win-x64","microsoft.windowsdesktop.app.runtime.win-x64"):
        settings = json.loads((app / "VRun.runtimeconfig.json").read_text())["runtimeOptions"]
        for framework in settings["includedFrameworks"]:
            if not pack.startswith(framework["name"].lower()+".runtime"):
                continue
            for directory in assets["packageFolders"]:
                folder = Path(directory) / pack / framework["version"]
                for name in ("LICENSE.TXT", "LICENSE", "THIRD-PARTY-NOTICES.TXT"):
                    if (folder / name).is_file():
                        shutil.copyfile(folder / name, notices / (pack+"-"+name))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--python-zip", type=Path, help="已下载的 CPython 3.12.10 Windows x64 嵌入包")
    parser.add_argument("--offline", action="store_true", help="已执行 dotnet restore 且 uv 缓存完整")
    args = parser.parse_args()
    if args.offline and not args.python_zip:
        parser.error("离线构建需指定 --python-zip")
    apk = DIST / "VRunHelper.apk"
    if not apk.is_file():
        parser.error("请先构建或提供 dist/VRunHelper.apk")
    # 临时目录保证重复打包不混入旧版本、日志或个人配置。
    with tempfile.TemporaryDirectory(prefix="vrun-win-") as tmp:
        stage = Path(tmp) / "stage"
        app = stage / "VRun"
        app.mkdir(parents=True)
        publish(app, args.offline)
        python_runtime(app / "runtime", args.python_zip, args.offline)
        sources = app / "src/vrun"
        sources.mkdir(parents=True)
        for file in (ROOT / "src/vrun").glob("*.py"):
            shutil.copyfile(file, sources / file.name)
        (app / "dist").mkdir()
        shutil.copyfile(apk, app / "dist" / apk.name)
        shutil.copyfile(ROOT / "LICENSE", app / "LICENSE.txt")
        shutil.copyfile(PROJECT / "selftest.py", app / "selftest.py")
        shutil.copyfile(PROJECT / "iphone_setup.py", app / "iphone_setup.py")
        shutil.copyfile(ROOT / "docs/windows.md", stage / "README.md")
        for script in PROJECT.glob("*.cmd"):
            dest = stage if script.stem in ("Install", "Start-iPhone") else app
            (dest / script.name).write_bytes(script.read_text(encoding="ascii").replace("\n","\r\n").encode("ascii"))
        archive = Path(tmp) / OUTPUT
        with ZipFile(archive, "w", ZIP_DEFLATED, compresslevel=6) as bundle:
            for path in sorted(stage.rglob("*")):
                if not path.is_file() or path.name == ".DS_Store" or "__pycache__" in path.parts:
                    continue
                bundle.write(path, path.relative_to(stage).as_posix())
        with ZipFile(archive) as bundle:
            if bundle.testzip() is not None:
                raise RuntimeError("ZIP 校验未通过")
        shutil.copyfile(archive, DIST / OUTPUT)
        with archive.open("rb") as f:
            digest = hashlib.file_digest(f,"sha256").hexdigest()
        (DIST / (OUTPUT+".sha256")).write_text(digest+"  "+OUTPUT+"\n",encoding="ascii")
        print(DIST / OUTPUT, digest)


if __name__ == "__main__":
    main()
