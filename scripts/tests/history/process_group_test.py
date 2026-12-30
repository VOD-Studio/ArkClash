"""以孙进程持有的管道写端为证；最外层进程退出不代表回放资源已释放。"""
import os
import select
import subprocess
import sys
import unittest

from process_group import capture


class ReplayLifetime(unittest.TestCase):
    def test_timeout_releases_grandchild(self):
        if os.name != 'posix':
            self.skipTest('回放进程组使用 POSIX 信号')
        reader, writer = os.pipe()
        self.addCleanup(os.close, reader)
        command = [sys.executable, '-c', '''
import os, signal, sys
for _ in range(2):
    if os.fork():
        os.close(int(sys.argv[1]))
        os.wait()
        os._exit(0)
signal.alarm(6)
print('holding', flush=True)
signal.pause()
''', str(writer)]
        try:
            with self.assertRaises(subprocess.TimeoutExpired) as failure:
                capture(command, pass_fds=(writer,), timeout=1)
        finally:
            os.close(writer)
        self.assertEqual(failure.exception.output, b'holding\n')
        self.assertTrue(select.select([reader], [], [], 1)[0], '超时后孙进程仍持有写端')
        self.assertEqual(os.read(reader, 1), b'')


if __name__ == '__main__':
    unittest.main()
