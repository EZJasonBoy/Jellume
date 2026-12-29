"""Run isolated system-volume tests with real hardware keys and system drawers.

Start tool/fixture_server.cjs and reverse tcp:5277 first. Only this runner's
tcp:5280 forward is removed; the original media volume is restored by the test.
"""
import argparse
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import time
from urllib.error import URLError
from urllib.request import Request, urlopen


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    os.chdir(root)
    properties = dict(line.split('=', 1) for line in
                      (root / 'android/local.properties').read_text().splitlines() if '=' in line)
    adb = str(Path(properties['sdk.dir']) / 'platform-tools/adb')

    def device(*values):
        return subprocess.check_output([adb, '-s', args.device, *values], text=True)

    original = re.search(r'volume is (\d+) in range', device('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get')).group(1)
    device('forward', '--no-rebind', 'tcp:5280', 'tcp:5280')
    process = None
    try:
        output_path = root / '.tmp/system-volume-android-driver.log'
        output_path.parent.mkdir(exist_ok=True)
        with output_path.open('w') as output:
            process = subprocess.Popen([
                sys.executable, 'tool/run_android_test.py', args.device,
                '--target', 'integration_test/system_volume_native_test.dart', '--mode', 'debug',
                '--output', '.tmp/system-volume-native-response.json',
            ], stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
            handled = set()
            deadline = time.monotonic() + 600
            while process.poll() is None and time.monotonic() < deadline:
                try:
                    with urlopen('http://127.0.0.1:5280/', timeout=.5) as response:
                        stage = json.load(response).get('stage')
                except (URLError, TimeoutError, socket.timeout, ConnectionError):
                    time.sleep(.2)
                    continue
                if stage and stage not in handled:
                    if stage == 'hardware-volume-down':
                        print('Before key: ' + device('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get').strip(), flush=True)
                        device('shell', 'input', 'keyevent', '25')
                        time.sleep(.4)
                        print('After key: ' + device('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get').strip(), flush=True)
                    elif stage in ('notification-drawer', 'control-drawer'):
                        dimensions = device('shell', 'wm', 'size')
                        width, height = map(int, re.findall(r'(\d+)x(\d+)', dimensions)[-1])
                        x = int(width * (.2 if stage == 'notification-drawer' else .8))
                        device('shell', 'input', 'swipe', str(x), '2', str(x), str(int(height * .8)), '500')
                        time.sleep(1)
                        windows = device('shell', 'dumpsys', 'window')
                        focus = next((line for line in windows.splitlines() if 'mCurrentFocus=' in line), '')
                        if not any(marker in focus.lower() for marker in ('systemui', 'notificationshade', 'controlcenter')):
                            raise RuntimeError('System drawer did not acquire focus')
                        device('shell', 'cmd', 'statusbar', 'collapse')
                        time.sleep(.5)
                    else:
                        raise RuntimeError('Unexpected native test stage')
                    print(f'Native action passed: {stage}', flush=True)
                    with urlopen(Request('http://127.0.0.1:5280/done', data=b'', method='POST'), timeout=2) as response:
                        response.read()
                    handled.add(stage)
                time.sleep(.1)
            if process.poll() is None:
                raise TimeoutError('Native system volume test timed out')
            if process.wait() != 0:
                raise RuntimeError(f'Native test failed; inspect {output_path}')
            if len(handled) != 3:
                raise RuntimeError('Native action coverage is incomplete')
            print('System media volume, hardware keys and both drawers passed', flush=True)
    finally:
        device('shell', 'cmd', 'statusbar', 'collapse')
        if process and process.poll() is None:
            # Let an outstanding Dart-stage timeout run its volume teardown.
            try:
                process.wait(timeout=30)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGTERM)
                process.wait()
                device('shell', 'am', 'force-stop', 'app.altriayu.jellume.performance')
        device('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--set', original)
        device('forward', '--remove', 'tcp:5280')


if __name__ == '__main__':
    main()
