#!/usr/bin/env python3
"""检查待发布的原生库；打包后再核对实际进入 HAP 的 ELF 构建标识。"""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[2]
READELF = Path(os.environ['OHOS_SDK']) / 'native/llvm/bin/llvm-readelf'
ABI = os.environ['ABI']
IMPL = os.environ.get('CORE_IMPL', 'go')
MACHINE, STATIC_TLS = {
    'arm64-v8a': ('AArch64', b'R_AARCH64_TLS_TPREL'),
    'x86_64': ('Advanced Micro Devices X86-64', b'R_X86_64_(?:TPOFF|GOTTPOFF)'),
}[ABI]
LIBRARIES = ('libclash.so', 'libarkstore_impl.so')


def build_id(notes):
    match = re.search(r'Build ID: ([0-9a-f]+)', notes)
    if not match:
        sys.exit('ELF 缺少 GNU Build ID，请重新运行 make core')
    return match[1]


def check_identity(path, elf):
    if not re.search(r'Class:\s+ELF64\b', elf) or not re.search(r'Machine:\s+' + re.escape(MACHINE) + r'\s', elf):
        sys.exit(f'{path} 不是 {ABI} ELF64 库')
    if not re.search(r'\(SONAME\).*\[' + re.escape(path.name) + r'\]', elf):
        sys.exit(f'{path} 的 SONAME 不符')
    if path.name == 'libclash.so':
        markers = {'go': '.go.buildinfo', 'mahoro': '.arkclash.mahoro'}
        actual = {name for name, section in markers.items() if f' {section} ' in elf}
        if actual != {IMPL}:
            sys.exit(f'{path} 内核与 CORE_IMPL={IMPL} 不符，请运行 make core CORE_IMPL={IMPL} ABI={ABI}')


def check_library(path, packaging):
    if not path.is_file():
        sys.exit(f'缺少 {path}，请运行 make core CORE_IMPL={IMPL} ABI={ABI}')
    args = [] if packaging else ['--dyn-syms']
    elf = subprocess.check_output([READELF, '-W', '-h', '-d', '-S', '-n', *args, path], text=True)
    check_identity(path, elf)
    if not packaging and path.name == 'libclash.so':
        check_exports(path, elf)
    # musl 在 dlopen 时可解析 TLSDESC，但不能为 initial-exec TLS 预留空间。
    if not packaging and re.search(STATIC_TLS, subprocess.check_output([READELF, '-Wr', path])):
        sys.exit(f'{path} 使用了 initial-exec TLS')
    return build_id(elf)


def check_exports(path, elf):
    header = (ROOT / 'core/arkclash.h').read_text(encoding='utf-8')
    expected = re.findall(r'^(?:char \*|int |void )(ArkClash\w+)\(', header, re.M)
    actual = []
    for line in elf.splitlines():
        fields = line.split()
        if len(fields) >= 8 and fields[7].startswith('ArkClash') and fields[6] != 'UND':
            if fields[3:6] != ['FUNC', 'GLOBAL', 'DEFAULT']:
                sys.exit(f'{path} 导出符号类型或可见性不符：{line}')
            actual.append(fields[7])
    if len(set(expected)) != 16 or sorted(actual) != sorted(expected):
        sys.exit(f'{path} C ABI 与 core/arkclash.h 不符：声明 {sorted(expected)}，导出 {sorted(actual)}')


def check_packages(expected, packages):
    # Hvigor 可以剥离符号，不能用整个文件的哈希判断它是否误用了增量缓存中的旧内核。
    for package in packages:
        with zipfile.ZipFile(package) as hap:
            names = [name for name in hap.namelist() if name.startswith('libs/') and Path(name).name in LIBRARIES]
            if sorted(names) != sorted(expected):
                sys.exit(f'{package} 所含内核或备份库的 ABI 或数量不符：{names}')
            for name in names:
                flags = ['-W', '-h', '-d', '-S'] if expected[name] is None else []
                with hap.open(name) as library, subprocess.Popen(
                    [READELF, *flags, '-n', '-'], stdin=subprocess.PIPE, stdout=subprocess.PIPE
                ) as reader:
                    with reader.stdin:
                        shutil.copyfileobj(library, reader.stdin)
                    notes = reader.stdout.read().decode()
                    if reader.wait() != 0:
                        sys.exit(f'无法读取 {package} 内的 {name}')
                    if expected[name] is None:
                        check_identity(Path(name), notes)
                    elif build_id(notes) != expected[name]:
                        sys.exit(f'{package} 内的 {name} 与本次构建不符，请清理 Hvigor 缓存')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--install', action='store_true')
    parser.add_argument('directory', type=Path)
    parser.add_argument('packages', nargs='*')
    args = parser.parse_args()
    # 直接安装自行签名的发布包时，同版本源码里没有编译产物。只要有一份本地库，就必须成对核对。
    prebuilt = args.install and args.packages and not any((args.directory / name).exists() for name in LIBRARIES)
    expected = {
        f'libs/{ABI}/{name}': None if prebuilt else check_library(args.directory / name, bool(args.packages))
        for name in LIBRARIES
    }
    check_packages(expected, args.packages)
