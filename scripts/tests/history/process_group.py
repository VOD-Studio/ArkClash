"""只用于可整体终止的宿主回放，不用于 HDC 等共享服务。"""
import os
import signal
import subprocess
from contextlib import suppress


def capture(command, *, timeout, **options):
    # make、bwrap 和测试运行器会逐层派生进程。只结束最外层会让内层继续占用临时挂载。
    with subprocess.Popen(command, start_new_session=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, **options) as child:
        try:
            output, _ = child.communicate(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            with suppress(ProcessLookupError):
                os.killpg(child.pid, signal.SIGKILL)
            raise
        return subprocess.CompletedProcess(command, child.returncode, output)
