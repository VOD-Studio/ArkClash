"""历史构建与夹具错误；只有目标诊断和修复后同名用例都出现才通过。"""
import re, subprocess
import replay

repo = 'third_party/mahoro'
old, new = (subprocess.check_output(['git','rev-parse',rev+':'+repo], text=True).strip() for rev in ['8b5fae7b^','8b5fae7b'])
refs = subprocess.check_output(['git','-C',repo,'rev-list','--remotes=origin','--tags'],text=True).splitlines()
assert refs and new in refs and old not in refs, '发布引用已经变化；请重新判定，不得把工作树里的悬空对象当作可取得版本'
print('Native-001',old[:10],'unpublished →',new[:10],'reachable',flush=True)

probes = [
    dict(key='Native-002',ids='4acaa6df',suite='ark-engine',binary='lib',file='core/rust/ark-engine/src/tun/tests.rs',expect='independent_poll_watch_does_not_starve_concurrent_async_fd_reader',before='let reader_copy = owner.try_clone().unwrap();',after='let reader_copy = owner.as_fd().try_clone_to_owned().unwrap();'),
    dict(key='Native-003',ids='7809a396',suite='ark-api',binary='mahoro',file='core/rust/ark-api/tests/mahoro.rs',expect='disabling_fake_aaaa_preserves_fake_a_and_rule_lookback',before='config.raw.dns.fake_ip_range6 = "fc00::1/64".into();',after='',reject='index out of bounds: the len is 0 but the index is 0'),
]
replay.RUNS.mkdir(parents=True, exist_ok=True)
pairs = []
for c in probes:
    good = dict(c,key=c['key']+'.restored',rev='HEAD',positive=True)
    pairs += [c,good]
results = replay.run_rust(pairs)
for i,c in enumerate(probes):
    bad, good = results[2*i:2*i+2]
    out = (replay.RUNS / (c['key']+'.log')).read_text()
    assert bad['rc'] and good['status']=='passed-test', (bad,good)
    if i == 0:
        assert re.search(r'error\[E(?:0599|0277)\][^\n]*read',out,re.I) and 'OwnedFd' in out and 'ark-engine/src/tun/tests.rs' in out, '非预期编译失败'
    else:
        assert bad['status']=='failed-test', '需要没有公网 IPv6 的 Linux 环境'
    print(c['key'], 'targeted red and green')
