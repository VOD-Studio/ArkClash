import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

// 只替换设备命令返回的记录，不启动 HDC、浏览器或 VPN。
function measure(program) {
  return JSON.parse(execFileSync('python3', ['-B', '-c', `
import json, re, shlex
import bench

def attempt(operation):
    try:
        return operation()
    except bench.BenchError as error:
        return str(error)

${program}`], { cwd: fileURLToPath(new URL('../bench/', import.meta.url)), encoding: 'utf8', timeout: 5000 }));
}

test('API 26 冷启动只用系统时钟，跨秒的乱序日志按本轮首次有效事件计时', () => {
  const rows = measure(`
class Device(bench.Device):
    def __init__(self):
        self.output = '1800000000950\\nStartMode: Cold\\nTotalTime: 84 ms'

    def shell(self, command, description, timeout=20):
        args = shlex.split(command)
        if args[:2] == ['aa', 'force-stop']:
            return 'force stop process successfully'
        if args[0] == 'date':
            if args[1] != '+%s%3N' or args.index('-W') < args.index('-a'):
                return 'error: implicit start'
            return self.output
        if args[0] != 'hilog':
            raise bench.BenchError('unavailable_command')
        # hilog 的表达式作用于带标签、时间戳的整行，并非只过滤正文。
        pattern = args[args.index('-e') + 1]
        lines = [
            '1800000000.949 100 I A/ArkClashBench: dashboard_interactive',
            '1800000000.951 100 I A/Other: dashboard_interactive',
            '1800000000.952 100 I A/ArkClashBench: dashboard_interactive late',
            '1800000000.953 100 I A/ClashVpnAbility: not core started without VPN',
            '1800000001.450 100 I A/ClashVpnAbility: core started without VPN',
            '1800000001.119 100 I A/ArkClashBench: dashboard_interactive',
            '1800000001.057999 100 I A/ArkClashBench: dashboard_interactive',
            '1800000001.341000001 100 I A/ClashVpnAbility: core started without VPN',
        ]
        return '\\n'.join(line for line in lines if re.search(pattern, line))

device = Device()
# 设备丢事件时立即超时，不能让测试依赖真实的等待间隔。
ticks = iter(range(0, 1000, 10))
bench.time.monotonic = lambda: next(ticks)
bench.time.sleep = lambda _: None
results = []
for output in [device.output, device.output.replace('84 ms', '150'), device.output.replace('Cold', 'Warm'),
               'StartMode: Cold\\nTotalTime: 10 ms', '1800000000950\\nStartMode: Cold']:
    device.output = output
    row = {}
    results.append(attempt(lambda: bench.startup(device, row)) or row)
print(json.dumps(results))`);
  assert.deepEqual(rows, [
    { first_frame_ms: 84, interactive_ms: 107, launch_to_core_ms: 391 },
    { first_frame_ms: 150, interactive_ms: 150, launch_to_core_ms: 391 },
    'cold_launch_unconfirmed', 'cold_launch_unconfirmed', 'cold_launch_unconfirmed',
  ]);
});

test('基准仅定位唯一可操作的原生连接按钮，拒绝重复、空边界和其他应用', () => {
  const result = measure(`
button = dict(type='Button', id='arkclash_vpn_toggle', bounds='[20,35][51,90]', enabled=True)
by_key = dict(button, id='12', key=button['id'], enabled='true')
ignored = [dict(button, **override) for override in [dict(type='Row'), dict(enabled='false'),
    dict(bundleName='invalid.other'), dict(id='another'), dict(bounds='[1,1][1,3]')]]
def center(extra):
    tree = {'children': [{'children': [{'attributes': node} for node in ignored + extra]}]}
    return bench.button_center(tree)
print(json.dumps([attempt(lambda: center(nodes)) for nodes in [[button], [by_key], [], [button, by_key]]]))`);
  assert.deepEqual(result.slice(0, 2), [[35, 62], [35, 62]]);
  for (const failure of result.slice(2)) assert.match(failure, /VPN 连接按钮/);
});

test('冷暖接入按内核就绪时间分组，不把乱序 TUN、错误出口或过早探测算作成功', () => {
  const result = measure(`
class Trial:
    def launch(self):
        return 1000, 65
    def wait_markers(self, since, *required):
        return dict(zip(['vpn_connect_click', 'core started without VPN', 'vpn_tun_confirmed'], [1100, core, tun]))
    def shell(self, command, description):
        if command != 'uitest uiInput click 35 62':
            raise bench.BenchError('wrong_button')
    def measure(self, count):
        yield dict(status=status, started_ms=probe, complete_ms=64.5, http_status=200)
trial = Trial()
rows = []
for warm, core, tun, probe, status in [(False, 1180, 1200, 1210, 'ok'), (True, 1080, 1200, 1210, 'ok'),
        (False, 1100, 1200, 1210, 'ok'), (True, 1180, 1200, 1210, 'ok'), (False, 1180, 1179, 1210, 'ok'),
        (True, 1080, 1099, 1210, 'ok'), (True, 1080, 1200, 1199, 'ok'), (True, 1080, 1200, 1210, 'other_exit')]:
    row = {}
    rows.append(attempt(lambda: bench.connect(trial, row, (35, 62), warm, trial)) or row)
print(json.dumps(rows))`);
  const timings = { click_to_tun_ms: 100, tun_to_probe_ms: 10, click_to_https_ms: 174.5, http_status: 200 };
  assert.deepEqual(result, [
    { ...timings, launch_to_core_ms: 180, click_to_core_ms: 80 },
    { ...timings, launch_to_core_ms: 80, click_to_core_ms: 0 },
    'core_phase_unconfirmed', 'core_phase_unconfirmed', 'invalid_vpn_marker_order', 'invalid_vpn_marker_order',
    'invalid_probe_marker_order', 'other_exit',
  ]);
});
