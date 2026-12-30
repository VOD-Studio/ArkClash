"""仅执行历史库的 ARM64 助手；静态 TLS，不模拟 musl 动态链接、系统 DNS 或真机。"""
import os
from pathlib import Path
import subprocess
import tempfile

from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM
from unicorn.arm64_const import (UC_ARM64_REG_SP as SP, UC_ARM64_REG_PC as PC,
    UC_ARM64_REG_X0 as X0, UC_ARM64_REG_X1 as X1, UC_ARM64_REG_X28 as G,
    UC_ARM64_REG_X29 as FP, UC_ARM64_REG_X30 as LR, UC_ARM64_REG_TPIDR_EL0 as TP)

tools = Path(os.environ['OHOS_SDK'])/'native/llvm/bin'
base = 0x100000
ret = 0x100980
memory = 0x200000
sp = memory + 0x8000

def build(rev, temp):
    path = 'scripts/core/patches/go/ohos-arm64.patch'
    patch = subprocess.check_output(['git','show',rev+':'+path],text=True)
    assembly = patch.split('+++ b/src/runtime/cgo/gcc_tls_linux_arm64.S',1)[1].split('\ndiff ',1)[0]
    code = '\n'.join(s[1:] for s in assembly.splitlines() if s.startswith('+'))+'\n'
    obj, raw = temp/'helpers',temp/'code'
    subprocess.run([tools/'clang','--target=aarch64-linux-gnu','-fuse-ld=lld','-nostdlib','-static','-fPIC','-x','assembler-with-cpp','-','-Wl,-Ttext=0x100000,-e,x_cgo_load_g','-o',obj],check=True,text=True,input=code)
    subprocess.run([tools/'llvm-objcopy','--only-section=.text','-O','binary',obj,raw],check=True)
    symbols = subprocess.check_output([tools/'llvm-nm',obj],text=True)
    starts = {name:int(addr,16) for addr,_,name in (s.split() for s in symbols.splitlines() if len(s.split())==3) if name in ('x_cgo_save_g','x_cgo_load_g')}
    return raw.read_bytes(),starts

def run(rev):
    with tempfile.TemporaryDirectory() as name:
        text, starts = build(rev,Path(name))
    cpu = Uc(UC_ARCH_ARM64,UC_MODE_ARM)
    cpu.mem_map(base,4096)
    cpu.mem_map(memory,0x10000)
    cpu.mem_write(base,text)
    def call(which, slot, number):
        frame = sp+0x60+slot
        values = {SP:sp,TP:memory+slot*0x2000,X1:0x131313,FP:frame,LR:ret,G:number}
        for reg,value in values.items(): cpu.reg_write(reg,value)
        cpu.mem_write(sp-8,frame.to_bytes(8,'little'))
        cpu.emu_start(starts['x_cgo_'+which+'_g'],ret,count=40)
        assert cpu.reg_read(PC) == ret
        assert all(cpu.reg_read(r)==v for r,v in values.items())
        recovered = int.from_bytes(cpu.mem_read(sp-8,8),'little')
        assert recovered in (frame,ret)
        return recovered == frame, cpu.reg_read(X0)
    calls = []
    current = [0,0]
    for i,token in enumerate([1,0x7fff12340000,0,0x1234abcd,0xffffffffffffffff]):
        slot = i%2
        preserved,_ = call('save',slot,token)
        calls.append(preserved)
        current[slot] = token
        for j,expected in enumerate(current):
            preserved,found = call('load',j,0xcafe)
            assert found == expected, 'TLS 线程槽串值'
            calls.append(preserved)
    print(rev, '保留调用者帧指针',sum(calls),'/',len(calls))
    return calls

assert run('9600aee5^') == [False]*15
assert run('9600aee5') == [True]*15
