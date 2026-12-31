"""用合成目录回放 dc4f2b42 的打包、还原和三件约束，不执行签名流程。"""
import base64
import os
from pathlib import Path
import struct
import subprocess
import tempfile

FIX = 'dc4f2b4204b38a90c9f51f3e40e378fdbd1dee20'
FD = Path('material/fd')
FILES = {'alpha': b'first\0', 'beta': b'second', 'gamma': b'third'}


def fragment(rev, script, first, last=None):
    # 只取固定提交中归档和解包的行段，不执行这两段之外的配置读写。
    blob = f'{rev}:scripts/ci/{script}.sh'
    source = subprocess.check_output(['git', 'cat-file', 'blob', blob], text=True)
    return ''.join(source.splitlines(keepends=True)[first - 1:last])


def apple_double(index):
    # AppleDouble v2，大端序。两个描述符之后是 32 字节的 Finder 信息和空资源叉。
    finder = b'TEXT' + f'TST{index}'.encode()
    return struct.pack('>II16sH6I32s', 0x51607, 0x20000, b'Mac OS X        ', 2,
                       9, 50, 32, 2, 82, 0, finder)


def unpack(work, env, command, bundle, expected):
    with tempfile.TemporaryDirectory(dir=work) as dest:
        subprocess.run(['bash', '-euo', 'pipefail', '-c', command], cwd=work, check=True,
                       env=dict(env, DIR=dest, HARMONYOS_SIGNING_BUNDLE=bundle))
        files = {file.name: file.read_bytes() for file in (Path(dest) / FD).iterdir()}
        if files != expected:
            raise AssertionError(f'{FD} 名称或内容不符：实得 {files!r}，期望 {expected!r}')
        return len(files)


def replay(work, env, adapter, rev, parent):
    export = fragment(rev, 'export-signing-bundle', 40)
    restore = fragment(rev, 'setup-signing', 11, 13)
    for attributes, extra in [(0, False), (1, False), (3, False), (3, True)]:
        with tempfile.TemporaryDirectory(dir=work) as source:
            directory = Path(source) / FD
            directory.mkdir(parents=True)
            originals = dict(FILES)
            if extra:
                originals['extra'] = b'real fourth file'
            companions = {}
            for index, (name, data) in enumerate(originals.items()):
                path = directory / name
                path.write_bytes(data)
                if index < attributes:
                    metadata = apple_double(index)
                    os.setxattr(path, 'user.AppleDouble', metadata)
                    companions['._' + name] = metadata

            # 两版面对相同的目录和环境。Linux 上只转换归档实际留下的属性，
            # 不把伴随文件直接塞给任一版；也检查未经转换的原始归档。
            options = dict(env, TMP=source, TAR_OPTIONS='--xattrs --xattrs-include=user.AppleDouble')
            bundle = subprocess.check_output(['bash', '-euo', 'pipefail', '-c', export],
                                             env=options, cwd=work)
            plain = unpack(work, env, restore, bundle, originals)
            archive = subprocess.check_output([adapter], cwd=work, env=env,
                                              input=base64.b64decode(bundle, validate=True))
            expected = originals | companions if parent else originals
            count = unpack(work, env, restore, base64.b64encode(archive), expected)
            print('Attributes-001', rev[:8] + ('^' if parent else ''), f'属性={attributes}',
                  f'原件={plain}', f'AppleDouble={count}', '符合三件约束' if count == 3 else '违反三件约束')


with tempfile.TemporaryDirectory(prefix='attrs-') as temp:
    work = Path(temp)
    env = dict(PATH=os.defpath, HOME=temp, TMPDIR=temp)
    adapter = work / 'pax'
    source = Path(__file__).resolve().with_name('attributes_pax.c')
    subprocess.run(['cc', '-std=c11', source, '-larchive', '-o', adapter], cwd=work, env=env, check=True)
    replay(work, env, adapter, FIX + '^', True)
    replay(work, env, adapter, FIX, False)
