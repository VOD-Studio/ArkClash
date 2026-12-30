"""这里检验的是历史测试工具自身，不拿夹具异常充当产品反例。"""
from pathlib import Path
import os, re, subprocess, tempfile

root = Path.cwd()
checks = [
    ('d72e9022', 'profiles.test', '配置批量失败在后台保留', r'ReferenceError: (?:PageLoad|ObservedV2|Trace) is not defined'),
    ('d72e9022', 'profiles.test', '配置卡随窗口切换列数', r'ReferenceError: (?:PageLoad|ObservedV2|Trace) is not defined'),
    ('a03b8516', 'profiles.test', '配置批量失败在后台保留', r'ReferenceError: uiResourceText is not defined'),
    ('587a6e9d', 'tools.test', '应用访问控制草稿支持目录搜索', r'TypeError: draft.rows is not a function'),
    ('587a6e9d', 'runtime.test', 'TUN和内核同时就绪才返回成功', r'AssertionError \[ERR_ASSERTION\][\s\S]*\+ undefined\s+- .fixture\.boot.'),
    ('37c477a5', 'resources.test', 'refreshAllRemote 点击后', r'ReferenceError: withDir is not defined'),
    ('37c477a5', 'proxies.test', '实际Controller首页摘要按运行顺序', r'AssertionError \[ERR_ASSERTION\][\s\S]*nodeId:'),
    ('37c477a5', 'vpn-lifecycle-cases', 'VPN宿主预热不创建系统VPN', r'(?:Error|import)[^\n]*BuildProfile'),
    ('6e3e2ead', 'theme.test', '(?:color|config)Epoch only advances', r'AssertionError \[ERR_ASSERTION\][\s\S]*NaN'),
    ('6e3e2ead', 'run-keepalive.test', 'WindowInsets 在自由多窗', r'AssertionError \[ERR_ASSERTION\][\s\S]*keyboard'),
]

def archive_inputs(directory, revision, file):
    extras = ['core/go.mod'] if file == 'profiles.test' else []
    archive = subprocess.check_output(['git','archive',revision,'scripts/tests','entry/src/main/ets',*extras])
    subprocess.run(['tar','xf','-'],cwd=directory,check=True,input=archive)
    (directory/'entry/oh_modules').symlink_to(root/'entry/oh_modules',target_is_directory=True)
    (directory/'oh_modules').symlink_to(root/'oh_modules',target_is_directory=True)

def exercise(directory, revision, file, query):
    archive_inputs(directory, revision, file)
    result = subprocess.run(['node','--test','--test-reporter=spec','--test-name-pattern='+query,'scripts/tests/'+file+'.mjs'],cwd=directory,env=dict(os.environ, NO_COLOR='1'),stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,timeout=30)
    return result.returncode, result.stdout

failed = False
for number, (sha,file,pattern,cause) in enumerate(checks,1):
    for rev in (sha+'^',sha):
        with tempfile.TemporaryDirectory() as temp:
            code, out = exercise(Path(temp),rev,file,pattern)
        ok = (code == 0 and re.search('^✔ '+pattern,out,re.M)) if rev == sha else (code != 0 and re.search('^✖ '+pattern,out,re.M) and re.search(cause,out))
        if ok:
            print('Harness-%03d' % number,rev,'green' if rev==sha else 'red',pattern)
        else:
            failed = True
            print('unexpected',rev,pattern, out[:660],flush=True)
if failed: raise SystemExit(1)

# 保持旧夹具和产品源码配套，只让缓存清理跨过原来的计次等待上限。
for revision in ('eeb7373a^', 'eeb7373a'):
    with tempfile.TemporaryDirectory() as temp:
        archive_inputs(Path(temp), revision, 'dashboard.test')
        preload = Path(__file__).resolve().with_name('delayed-unlink.mjs')
        p = subprocess.run(['node', '--import', str(preload), 'scripts/tests/dashboard.test.mjs'],
                           cwd=temp, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
        assert 'delayed-cache-removal' in p.stdout, p.stdout[:420]
        if revision.endswith('^'):
            assert p.returncode != 0 and 'AssertionError [ERR_ASSERTION]: 预期文件下载已开始' in p.stdout, p.stdout[:500]
        else:
            assert p.returncode == 0 and 'route isolation passed' in p.stdout, p.stdout[:500]
        print('Harness-011', revision, 'red' if p.returncode else 'green', '缓存清理延后 160 轮')
