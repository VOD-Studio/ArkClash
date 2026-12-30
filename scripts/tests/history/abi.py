"""只回放历史 Go 入口指令与共享 TLS 约定，不启动应用、系统加载器或 Go 运行时。
需要本地保留两套历史 Go 1.26.5 缓存（可设 ARKCLASH_GO_CACHE）和 OHOS NDK。
"""
import os
from pathlib import Path
import re
import subprocess
import tempfile

from unicorn import Uc, UC_ARCH_ARM64, UC_ARCH_X86, UC_MODE_ARM, UC_MODE_64
from unicorn import arm64_const as arm, x86_const as x86

TOOLS = Path(os.environ['OHOS_SDK']) / 'native/llvm/bin'
ARM, AMD = '6a2110ae', '0a5af897'


def show(rev, path):
    return subprocess.check_output(['git', 'show', rev + ':' + path], text=True)


VERSION = show(AMD, '.go-version').strip()
CACHE = Path(os.environ.get('ARKCLASH_GO_CACHE', '.toolchain')).resolve()
ARM_GO = CACHE / f'go{VERSION}-ohos-arm64-v8a'
AMD_GO = CACHE / f'go{VERSION}-ohos-x86_64'


def select(rev, abi, tmp):
    # 只执行历史脚本的选择阶段；不复制工具链、不下载依赖、不进入内核构建。
    path = 'scripts/build-core.sh'
    script = show(rev, path)
    script = script[:re.search(r'^if \[\[ ! -f "\$STAMP"|^cd "\$ROOT/core"', script, re.M).start()]
    (tmp/'scripts').mkdir()
    if rev.startswith(AMD):
        (tmp/'.go-version').write_text(show(rev, '.go-version'))
    env = dict(os.environ, ABI=abi, PATH=str(ARM_GO/'bin') + ':' + os.environ['PATH'],
               GOENV='off', GOPROXY='off', GOSUMDB='off', GOTOOLCHAIN='local', GOROOT=str(ARM_GO))
    env.pop('PATCH', None)
    result = subprocess.check_output(['bash', '-c', script + '\nprintf "%s\\n" "${PATCH:-}" "$OUT"', tmp/path],
                                     text=True, env=env)
    patch, out = result.splitlines()
    target = Path(out).name
    print(rev, '请求', abi, '脚本选择', target)
    assert target == ('arm64-v8a' if rev == AMD + '^' else abi)
    return show(rev, str(Path(patch).relative_to(tmp))) if patch else ''


def patched(tmp, patch, path, source=''):
    section = patch.partition('--- a/' + path)[2]
    if not section:
        return source
    diff = '--- a/' + path + section.split('\n--- a/', 1)[0].split('\ndiff ', 1)[0] + '\n'
    unit = tmp/Path(path).name
    if source:
        unit.write_text(source)
    subprocess.run(['patch', '-s', '-F0', unit], text=True, input=diff, check=True)
    return unit.read_text()


def startup(arch, patch, tmp):
    # 两套缓存各自只修改了一个架构，取另一套同版本中未修改的对应入口作为基线。
    go = AMD_GO if arch == 'arm64' else ARM_GO
    path = f'src/runtime/asm_{arch}.s'
    source = patched(tmp, patch, path, (go/path).read_text())
    name = f'_rt0_{arch}_lib'
    # 取保存参数的构造函数前缀及其数据，不调用 libpreinit 或创建系统线程。
    prefix = source[source.index('TEXT ' + name + '(SB)'):source.index('// Synchronous initialization.')]
    data = '\n'.join(line for line in source.splitlines() if line.startswith(('DATA ' + name, 'GLOBL ' + name)))
    restore = source[source.index('restore:'):source.index('TEXT ' + name + '_go(SB)')]
    # 另取新线程入口恢复参数的两条指令，在移交给 rt0_go 之前停止。
    load = '\n'.join(source[source.index('TEXT ' + name + '_go(SB)'):].splitlines()[:3])
    return f'#include "textflag.h"\n#include "cgo/abi_{arch}.h"\n{prefix}\n{restore}\n{load}\n\tRET\n{data}\n'


def assemble(go, arch, source, tmp):
    unit = tmp/'probe.s'
    unit.write_text(source)
    asm, = (go/'pkg/tool').glob('*/asm')
    return subprocess.check_output([asm, '-shared', '-S', '-D', 'GOOS_linux', '-I', go/'pkg/include',
                                    '-I', go/'src/runtime', '-o', tmp/'probe.o', unit], text=True,
                                   env=dict(os.environ, GOROOT=str(go), GOOS='linux', GOARCH=arch))


REGS = ['ax', 'cx', 'dx', 'bx', 'bp', 'si', 'di'] + [f'r{i}' for i in range(8, 16)]


def tls_source():
    for reg in REGS:
        dst = reg.upper()
        src = 'CX' if reg == 'ax' else 'AX'
        slot = f'0({dst})(TLS*1)'
        for op, args in [('save', f'{src}, {slot}'), ('load', f'{slot}, {dst}')]:
            yield f'TEXT {op}_{reg}(SB),NOSPLIT|NOFRAME,$0\n\tMOVQ TLS, {dst}\n\tMOVQ {args}\n\tRET\n'


def check_preemption(name, size, block, fixed):
    # PCDATA 的第 0 表描述 Go 异步抢占点。检测生成的元数据而非补丁文字；
    # 最后一个字节是 RET，之前是 TLS 偏移获取和读或写操作。
    transitions = [(int(pc, 16), int(state)) for pc, state in
                   re.findall(r'0x(\w+) .*?\tPCDATA\t\$0, \$(-?\d+)', block)]
    if fixed:
        expected = [(0, -2), (size-1, -1)]
    elif name.startswith('load_'):
        expected = [(7, -2), (size-1, -1)]
    else:
        expected = []
    assert transitions == expected, (name, transitions, expected)
    return transitions == [(0, -2), (size-1, -1)]


def elf_source(listing, fixed):
    # 保留 Go 汇编器生成的指令字节，仅把这几个 Go 对象重定位翻译成 NDK 链接器接受的 ELF 形式。
    parts = re.split(r'(?m)^(\w+) (STEXT|SNOPTRDATA) .*?size=(\d+).*?\n', listing)
    output = []
    protected = 0
    for i in range(1, len(parts), 4):
        name, kind, size, block = parts[i:i+4]
        rows = re.findall(r'(?m)^\s*0x[0-9a-f]+ ((?:[0-9a-f]{2} )+)', block)
        data = bytes.fromhex(''.join(rows))
        assert len(data) == int(size), name
        if name.startswith(('save_', 'load_')):
            protected += check_preemption(name, len(data), block, fixed)
        output.extend(['.text' if kind == 'STEXT' else '.data', '.p2align 3', name + ':',
                       '.byte ' + ','.join(map(str, data))])
        for line in block.splitlines():
            if not line.startswith('\trel '):
                continue
            match = re.fullmatch(r'\trel (\d+)\+(\d+) t=(\w+) (\w*)\+(-?\d+)', line)
            off, width, typ, sym, add = match.groups()
            where = f'{name}+{off}'
            if typ in ('R_ARM64_PCREL_LDST64', 'R_ADDRARM64'):
                assert (width, add) == ('8', '0')
                lo = 'ADD_ABS_LO12_NC' if typ == 'R_ADDRARM64' else 'LDST64_ABS_LO12_NC'
                output.append(f'.reloc {where}, R_AARCH64_ADR_PREL_PG_HI21, {sym}')
                output.append(f'.reloc {where}+4, R_AARCH64_{lo}, {sym}')
            elif typ == 'R_TLS_IE':
                assert not fixed and (width, add) == ('4', '-4')
                output.append(f'.reloc {where}, R_X86_64_GOTTPOFF, runtime_tls_g-4')
            else:
                assert width == '4' and typ in ('R_CALL', 'R_PCREL'), line
                output.append(f'.reloc {where}, R_X86_64_PC32, {sym}{int(add)-4:+}')
    return '\n'.join(output) + '\n', protected


def link(tmp, arch, source):
    triple = 'aarch64' if arch == 'arm64' else 'x86_64'
    lib, raw = tmp/'probe.so', tmp/'raw'
    subprocess.run([TOOLS/f'{triple}-unknown-linux-ohos-clang', '-shared', '-nostdlib', '-fPIC',
                    '-x', 'assembler-with-cpp', '-', '-o', lib], check=True, input=source, text=True)
    subprocess.run([TOOLS/'llvm-objcopy', '-O', 'binary', '-j', '.text', '-j', '.data', lib, raw], check=True)
    symbols = subprocess.check_output([TOOLS/'llvm-nm', lib], text=True)
    addresses = {sym: int(addr, 16) for addr, kind, sym in
                 (s.split() for s in symbols.splitlines() if len(s.split()) == 3) if kind.lower() in ('t', 'd')}
    relocs = subprocess.check_output([TOOLS/'llvm-readelf', '-rW', lib], text=True)
    cpu = Uc(UC_ARCH_ARM64, UC_MODE_ARM) if arch == 'arm64' else Uc(UC_ARCH_X86, UC_MODE_64)
    cpu.mem_map(0, 0x100000)
    cpu.mem_write(addresses[f'_rt0_{arch}_lib'], raw.read_bytes())
    return cpu, addresses, relocs


def word(n):
    return n.to_bytes(8, 'little', signed=n < 0)


STOP = 0x80000
SP = 0x90000


def call(cpu, addr, is_arm, sp=SP):
    if is_arm:
        cpu.reg_write(arm.UC_ARM64_REG_SP, sp)
        cpu.reg_write(arm.UC_ARM64_REG_LR, STOP)
    else:
        cpu.reg_write(x86.UC_X86_REG_RSP, sp-8)
        cpu.mem_write(sp-8, word(STOP))
    cpu.emu_start(addr, STOP, count=100)
    assert cpu.reg_read(arm.UC_ARM64_REG_PC if is_arm else x86.UC_X86_REG_RIP) == STOP
    assert cpu.reg_read(arm.UC_ARM64_REG_SP if is_arm else x86.UC_X86_REG_RSP) == sp


def check_args(cpu, addresses, arch, fixed):
    name = f'_rt0_{arch}_lib'
    is_arm = arch == 'arm64'
    a, b = ((arm.UC_ARM64_REG_X0, arm.UC_ARM64_REG_X1) if is_arm else
            (x86.UC_X86_REG_RDI, x86.UC_X86_REG_RSI))
    for argc, argv in [(7, 0x200000), (0, 0x312345), (0x7fffffff, 0)]:
        for key in ['argc', 'argv']:
            cpu.mem_write(addresses[name + '_' + key], b'\xff'*8)
        cpu.reg_write(a, argc)
        cpu.reg_write(b, argv)
        call(cpu, addresses[name], is_arm)
        cpu.reg_write(a, 123)
        cpu.reg_write(b, 456)
        call(cpu, addresses[name + '_go'], is_arm)
        saved = cpu.reg_read(a), cpu.reg_read(b)
        if fixed:
            assert saved == (0, addresses[name + '_emptyargv'])
            assert cpu.mem_read(saved[1], 32) == bytes(32)
        else:
            assert saved == (argc, argv)
    print('  3 组无参调用寄存器：', '空参数及四个零字' if fixed else '原样传递残值')


def check_tls(cpu, addresses, relocs, fixed):
    matches = re.findall(r'(?m)^([0-9a-f]+)\s+\w+\s+(R_X86_64_\w+)', relocs)
    (addr, kind), = matches
    assert kind == ('R_X86_64_TLSDESC' if fixed else 'R_X86_64_TPOFF64')
    address = int(addr, 16)
    cpu.mem_write(address, word(addresses['resolve'] if fixed else -0x100))
    registers = {r: getattr(x86, 'UC_X86_REG_' + (r if r.startswith('r') else 'r' + r).upper()) for r in REGS}
    # 相同的两个合成线程上下文：FS+0x80 提供待解析偏移。固定偏移只能命中第一槽。
    # 这只是地址计算对照，不能据此推断 musl 会允许加载带 TPOFF64 的对象。
    hits = 0
    for i, reg in enumerate(REGS):
        values = [0x130000 + i, 0x240000 + i]
        for op in ['save', 'load']:
            for thread, requested in enumerate((-0x100, 0x300)):
                base = 0xa0000 + thread*0x10000
                delta = requested if fixed else -0x100
                cpu.reg_write(x86.UC_X86_REG_FS_BASE, base)
                cpu.mem_write(base+0x80, word(requested))
                # 独立给读用例装载正确的线程值，不让同一个错误地址上的写后读相互抵消。
                for offset in (-0x100, 0x300):
                    cpu.mem_write(base+offset, word(0))
                if op == 'load':
                    cpu.mem_write(base+requested, word(values[thread]))
                flags = [0x8d7, 0x202][thread]
                cpu.reg_write(x86.UC_X86_REG_EFLAGS, flags)
                expected = {r: 0x11110000 + j for j, r in enumerate(REGS)}
                if op == 'save':
                    expected['cx' if reg == 'ax' else 'ax'] = values[thread]
                for key, value in expected.items():
                    cpu.reg_write(registers[key], value)
                call(cpu, addresses[op + '_' + reg], False, SP + 8*thread)
                if op == 'save':
                    expected[reg] = delta % (1 << 64)
                    assert cpu.mem_read(base + delta, 8) == word(values[thread])
                    hits += cpu.mem_read(base + requested, 8) == word(values[thread])
                else:
                    expected[reg] = values[thread] if requested == delta else 0
                    hits += cpu.reg_read(registers[reg]) == values[thread]
                assert cpu.reg_read(x86.UC_X86_REG_EFLAGS) == flags
                assert all(cpu.reg_read(registers[k]) == v for k, v in expected.items()), (op, reg)
    assert hits == (60 if fixed else 30)
    print('  共享库重定位', kind, '；15 个目标寄存器 × 2 个线程槽 × 读写，寄存器与标志位保留')
    print('  合成动态槽命中', hits, '/ 60')


def run(rev, arch, abi, tmp, fixed):
    patch = select(rev, abi, tmp)
    source = startup(arch, patch, tmp)
    go = ARM_GO
    if arch == 'amd64':
        # 旧脚本并不产出 x86 库。这里强制同一 amd64 汇编输入，比较两个版本实际选用的工具链。
        go, = [root for root in (ARM_GO, AMD_GO) if patch == (root/'.arkclash-patch').read_text()]
        source += ''.join(tls_source())
    listing = assemble(go, arch, source, tmp)
    code, protected = elf_source(listing, fixed)
    if arch == 'amd64':
        # 只为旧汇编器的未定义 TLS 符号提供八字节槽；新工具链使用原补丁内的定义与助手。
        helper = patched(tmp, patch, 'src/runtime/cgo/gcc_tls_linux_amd64.S')
        if helper:
            code += helper
            # 合成 TLSDESC 回调按当前 FS 取偏移并改写标志位；要求调用前栈对齐。
            code += '''
.text
resolve:
    mov %rsp, %rax
    and $15, %rax
    cmp $8, %rax
    jne misaligned
    movq %fs:0x80, %rax
    test %rax, %rax
    ret
misaligned:
    ud2
'''
        else:
            code += '.section .tbss,"awT",@nobits\n.p2align 3\nruntime_tls_g: .zero 8\n'
    cpu, addresses, relocs = link(tmp, arch, code)
    check_args(cpu, addresses, arch, fixed)
    if arch == 'amd64':
        check_tls(cpu, addresses, relocs, fixed)
        assert protected == (30 if fixed else 0)
        print('  PCDATA 覆盖偏移解析及后续访问', protected, '/ 30')


for arch, abi, fix in [('arm64', 'arm64-v8a', ARM), ('amd64', 'x86_64', AMD)]:
    for rev in [fix + '^', fix]:
        with tempfile.TemporaryDirectory() as directory:
            run(rev, arch, abi, Path(directory), rev == fix)
