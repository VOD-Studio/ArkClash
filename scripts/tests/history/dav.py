"""61bb0df2 是静态工具告警，不应当把旧版当成协议失败。两版都要兼容。"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from process_group import capture


FIX = '61bb0df2'
PACKAGE = 'internal/backup'
CASE = 'TestHistoryDAVWire'


def check(root, revision, reason=''):
    trial = capture(['go', 'test', '-mod=readonly', '-count=1', '-v', '-run', '^' + CASE + '$', './' + PACKAGE],
                    cwd=root, env=dict(os.environ, GOWORK='off', GOFLAGS='', GOTOOLCHAIN='local'),
                    text=True, timeout=90)
    if reason:
        ok = trial.returncode == 1 and '--- FAIL: ' + CASE + ' (' in trial.stdout and reason in trial.stdout
    else:
        ok = trial.returncode == 0 and '--- PASS: ' + CASE + ' (' in trial.stdout
    if not ok:
        raise RuntimeError(f'{revision}：未命中指定结果\n{trial.stdout}')
    print('DAV', revision, '捕获：' + reason if reason else '11 个长度、24 组协议输入一致')


for revision in (FIX + '^', FIX):
    with tempfile.TemporaryDirectory(prefix='dav-wire-') as work:
        root = Path(work) / 'core'
        archive = subprocess.check_output(['git', 'archive', revision, 'core/go.mod', 'core/go.sum', 'core/' + PACKAGE])
        subprocess.run(['tar', 'xf', '-'], input=archive, cwd=work, check=True)
        shutil.copy(Path(__file__).with_name('dav_wire_test.go'), root / PACKAGE)
        check(root, revision)
        file = root / PACKAGE / 'dav.go'
        text = file.read_text()
        # 只变异协议序列化：一处丢失查询串，另一处把规定的小写十六进制改成大写。
        encoded = 'hex.EncodeToString(hash[:])' if revision.endswith('^') else 'hex.EncodeToString(out[:])'
        for target, change, reason in [
            ('digestMD5(method+":"+uri)', 'digestMD5(method+":"+strings.SplitN(uri, "?", 2)[0])',
             'DAV 响应字节不兼容：OPTIONS /%E5%BD%92%E6%A1%A3/name?part=2&sub=a%2Fb'),
            (encoded, 'strings.ToUpper(' + encoded + ')', 'RFC 2617 H 格式错误，输入 0 字节'),
        ]:
            if text.count(target) != 1:
                raise ValueError('未能唯一定位协议字段')
            file.write_text(text.replace(target, change))
            check(root, revision, reason)
