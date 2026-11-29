#!/usr/bin/python3
"""在仓库内准备并启动简体中文版 GTA IV。"""
import argparse
import ctypes
import fcntl
import hashlib
import mmap
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
LOCAL = ROOT / "debug/macIV"
BUILD = LOCAL / "build"
STATE = LOCAL / "state"
APP = LOCAL / "Grand Theft Auto IV.app"
MOD = STATE / "data/gtaiv/drive_c/mods/Chinese"
STEAM_GAME = Path("steamapps/common/Grand Theft Auto IV")
FONT = Path("/System/Library/Fonts/STHeiti Medium.ttc")
BUILDER = "Liberty.Pro.Max.Builder.zip"
KIT_URL = "https://github.com/Awis13/liberty-pro-max/releases/download/v0.4.1-beta/"
TRANSLATIONS = {
    "GTAIV": ("ad6b97dfcb22bc1815b69c42631a53a74b4d50aa", "9ba6c6735b12e48d5ac226a603046f8009231773da377c81559c852739cbdd53"),
    "TLAD": ("b08a3978447aefd9675d6073210a6f61ade9ea83", "6913aae7d4eb963cbdea6e9ba526a33bc8685cb94c92b28ea16dd44da1bf0cd2"),
    "TBoGT": ("7994032593be009b4c3624d9f523b6a1438874ff", "7f352b898d22a4e98d6e2c8fce2a74eabacb5c9ea00d97ba20abc3a96ce95d9f"),
}
# Pillow 11.3.0 macOS arm64 wheels, selected for the Command Line Tools Python.
WHEELS = {
    "cp39": "7aee118e30a4cf54fdd873bd3a29de51e29105ab11f9aad8c32123f58c8f8081",
    "cp310": "65dc69160114cdd0ca0f35cb434633c75e8e7fad4cf855177a05bf38678f73ad",
    "cp311": "9c412fddd1b77a75aa904615ebaa6001f169b26fd467b4be93aded278266b288",
    "cp312": "921bd305b10e82b4d1f5e802b6850677f965d8394203d182f078873851dada69",
    "cp313": "7db51d222548ccfd274e4572fdbf3e810a5e66b00608862f947b163e613b67dd",
    "cp314": "0b275ff9b04df7b640c59ec5a3cb113eefd3795a8df80bac69646ef699c6981a",
}


def download(url, path, digest):
    if path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest:
        return
    print("下载", path.name, flush=True)
    partial = path.with_suffix(".part")
    for proxy in (["--noproxy", "*"], ["--noproxy", "", "--proxy", "socks5h://127.0.0.1:1080"]):
        result = subprocess.run(["/usr/bin/curl", "-q", "-fsSL", "--connect-timeout", "8",
                                 "--max-time", "180", *proxy, "-o", partial, url])
        if result.returncode == 0 and hashlib.sha256(partial.read_bytes()).hexdigest() == digest:
            partial.replace(path)
            return
    raise RuntimeError(f"{path.name} 下载或 SHA-256 校验失败，请检查网络和本地代理。")


def portable_app(app):
    macos = app / "Contents/MacOS"
    if not (app / "Contents/Resources/GameData/GTAIV.exe").is_file():
        return False
    # Also recognize the original, manually installed portable bundle.
    for name, marker in (("macIV", b"CFFIXED_USER_HOME"), ("gtaiv", b"Chinese font atlas loaded")):
        file = macos / name
        if not os.access(file, os.X_OK) or not file.stat().st_size:
            return False
        with file.open("rb") as src, mmap.mmap(src.fileno(), 0, access=mmap.ACCESS_READ) as exe:
            if exe.find(marker) < 0:
                return False
    return True


def publish(staged, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    if not dest.exists():
        staged.rename(dest)
        return
    # macOS can atomically exchange two populated directories on one volume.
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renamex_np(os.fsencode(staged), os.fsencode(dest), 2) != 0:
        raise OSError(ctypes.get_errno(), f"无法替换 {dest}")
    shutil.rmtree(staged)


def build_app(game):
    sources = [game] if game else [ROOT / "debug/Steam" / STEAM_GAME,
                                   Path.home() / "Library/Application Support/Steam" / STEAM_GAME]
    for source in sources:
        if any((p / "GTAIV.exe").is_file() for p in (source, source / "GTAIV")):
            break
    else:
        raise RuntimeError(f"找不到 GTAIV.exe。请将 Steam 游戏目录作为参数传入，例如 ./run.command '{sources[0]}'")
    download(KIT_URL + BUILDER, BUILD / BUILDER, "80cd1bfddc1b899cff6030ab511dca01a05cd736882322cb46ce7ee816d64bb4")
    env = dict(os.environ, PATH="/usr/bin:/bin:/usr/sbin:/sbin", MACIV_LOCAL_ROOT=str(LOCAL),
               TMPDIR=str(STATE/"tmp"), CFFIXED_USER_HOME=str(STATE), XDG_DATA_HOME=str(STATE/"data"),
               XDG_CONFIG_HOME=str(STATE/"config"), XDG_CACHE_HOME=str(STATE/"cache"),
               CLANG_MODULE_CACHE_PATH=str(BUILD/"clang-cache"), SWIFT_MODULECACHE_PATH=str(BUILD/"swift-cache"),
               PYTHONDONTWRITEBYTECODE="1")
    subprocess.run(["/bin/bash", ROOT/"quick-install.sh", source.resolve()], env=env, check=True)


def prepare_mod(app):
    game = app / "Contents/Resources/GameData"
    games = [Path()] + [Path(e) for e in ("TLAD", "TBoGT") if (game/e/"setup2.xml").is_file()]
    if all((MOD/g/file).is_file() and (MOD/g/file).stat().st_size > 0
           for g in games for file in ("common/text/american.gxt", "pc/textures/fonts.wtd")):
        return
    if not FONT.is_file():
        raise RuntimeError(f"缺少用于生成简体中文字库的系统字体 {FONT}")
    for name, (commit, digest) in TRANSLATIONS.items():
        url = f"https://codeload.github.com/GTAIV-Complete-Edition-text/{name}/zip/{commit}"
        download(url, BUILD/(name+".zip"), digest)
    tag = f"cp{sys.version_info.major}{sys.version_info.minor}"
    if tag not in WHEELS:
        raise RuntimeError(f"当前 Python {tag} 缺少对应的 Pillow wheel")
    wheel = BUILD / f"pillow-11.3.0-{tag}-{tag}-macosx_11_0_arm64.whl"
    download(f"https://files.pythonhosted.org/packages/{tag}/p/pillow/{wheel.name}", wheel, WHEELS[tag])
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        with zipfile.ZipFile(wheel) as archive:
            archive.extractall(Path(tmp)/"python")
        staged = Path(tmp)/"Chinese"
        subprocess.run([sys.executable, ROOT/"tools/build_chinese.py", game, BUILD, staged,
                        FONT, "--font-index", "1"], check=True,
                       env=dict(os.environ, PYTHONPATH=str(Path(tmp)/"python"), PYTHONDONTWRITEBYTECODE="1",
                                TMPDIR=str(STATE/"tmp")))
        publish(staged, MOD)


def running_process(name):
    lib = ctypes.CDLL("/usr/lib/libproc.dylib")
    buf = ctypes.create_string_buffer(4096)
    exe = os.fsencode(APP/"Contents/MacOS"/name)
    pids = subprocess.run(["/usr/bin/pgrep", "-x", name], stdout=subprocess.PIPE).stdout.split()
    for pid in pids:
        if lib.proc_pidpath(int(pid), buf, len(buf)) > 0 and buf.value == exe:
            return int(pid)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game", type=Path, nargs="?", help="首次安装使用的 Steam 游戏目录")
    parser.add_argument("--prepare-only", action="store_true", help="仅完成安装和汉化")
    args = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64" or int(platform.mac_ver()[0].split(".")[0]) < 14:
        raise RuntimeError("需要搭载 Apple Silicon 的 Mac 和 macOS 14 或更新版本")
    for path in (BUILD, *(STATE/s for s in ("tmp","data","config","cache","logs","Library/Preferences"))):
        path.mkdir(parents=True, exist_ok=True)
    with (BUILD/"setup.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if portable_app(APP):
            prepare_mod(APP)
        else:
            staged = BUILD/"staging"/APP.name
            if not portable_app(staged):
                if staged.exists():
                    shutil.rmtree(staged)
                build_app(args.game)
                if not portable_app(staged):
                    raise RuntimeError("构建未生成带中文字库支持的本地应用")
            prepare_mod(staged)
            publish(staged, APP)
        if args.prepare_only:
            print("中文版已就绪", APP)
            return
        pid = running_process("gtaiv")
        if pid:
            print(f"游戏已在运行（PID {pid}）")
            return
        if not running_process("macIV"):
            subprocess.run(["/usr/bin/open", "-n", "--env", "GTAIV_LANG_ID=0x0409",
                            "--env", "GTAIV_MODS=1", "--env", "GTAIV_CONTINUE=1", APP], check=True)
        print("正在启动游戏…", flush=True)
        # First launch can spend tens of seconds in macOS bundle verification.
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            if running_process("gtaiv"):
                print("已启动", APP)
                return
            time.sleep(0.5)
        raise RuntimeError(f"游戏进程未启动，请查看 {STATE/'logs/gtaiv.log'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
