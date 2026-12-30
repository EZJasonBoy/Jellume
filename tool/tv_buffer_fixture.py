"""Serve a synthetic HEVC file with reproducible rate and interruption profiles."""

import argparse
import json
import re
import subprocess
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1] / '.tmp' / 'tv_buffer'
RATE = 8_200_000  # bytes/s, above the 50 Mbps stream rate
GAP_AT = 23_000_000
GAPS = {
    'steady': 0, 'short': 1.8, 'long': 5.8, 'stuck': 12.0, 'outage': 5.8,
    'repeat': 5.8, 'slow': 0, 'ui': 0, 'raw': 0,
    'headers': 0, 'resume': 0, 'negotiation': 0, 'body': 0,
    'lateshort': 1.8, 'latelong': 5.8, 'latelow': 0,
}


def generate(clip, size):
    clip.parent.mkdir(exist_ok=True, parents=True)
    subprocess.run([
        'ffmpeg', '-loglevel', 'error', '-f', 'lavfi', '-i',
        f'testsrc2=size={size}:rate=24', '-f', 'lavfi', '-i',
        'anullsrc=channel_layout=stereo:sample_rate=48000',
        '-t', '24', '-vf', 'noise=alls=36:allf=t', '-c:v', 'libx265',
        '-preset', 'ultrafast', '-x265-params',
        'log-level=error:pools=4:frame-threads=2:keyint=48:min-keyint=48:'
        'bframes=2:vbv-bufsize=50000:vbv-maxrate=50000:strict-cbr=1',
        '-b:v', '50000k', '-c:a', 'aac', '-cluster_time_limit', '500',
        '-f', 'matroska', '-y', str(clip.with_suffix('.tmp')),
    ], check=True)
    clip.with_suffix('.tmp').replace(clip)


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass  # never log request URLs or headers

    def handle(self):
        try:
            super().handle()
        except (ConnectionError, TimeoutError):
            pass  # mpv closes probes and superseded reads

    def reply(self, value):
        body = json.dumps(value).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length', '0')))
        path = urlsplit(self.path).path
        if path.endswith('/PlaybackInfo'):
            case = path.split('/')[-2]
            if case not in GAPS:
                return self.send_error(404)
            if case == 'negotiation':
                time.sleep(9)
            self.server.resume_at = 0
            source = {
                'Id': case, 'Container': 'mkv', 'SupportsDirectPlay': True,
                'RunTimeTicks': 240000000, 'Bitrate': 50000000,
                'MediaStreams': [
                    {'Type': 'Video', 'Index': 0, 'Codec': 'hevc',
                     'Width': self.server.width, 'Height': self.server.height},
                    {'Type': 'Audio', 'Index': 1, 'Codec': 'aac', 'Channels': 2},
                ],
            }
            return self.reply({'MediaSources': [source], 'PlaySessionId': case})
        self.reply({})

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        match = re.fullmatch(r'/Videos/([a-z]+)/stream', urlsplit(self.path).path)
        if not match or match[1] not in GAPS:
            return self.send_error(404)
        case = match[1]
        size = self.server.clip.stat().st_size
        requested = re.fullmatch(r'bytes=(\d+)-(\d*)', self.headers.get('Range', ''))
        start = int(requested[1]) if requested else 0
        end = min(size, int(requested[2]) + 1) if requested and requested[2] else size
        if start >= end:
            return self.send_error(416)
        if case in ('headers', 'resume'):
            time.sleep(2.5)
        self.send_response(206 if requested else 200)
        self.send_header('Content-Type', 'video/x-matroska')
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Length', str(end - start))
        if requested:
            self.send_header('Content-Range', f'bytes {start}-{end - 1}/{size}')
        self.end_headers()
        if self.command == 'HEAD':
            return
        print(case, start, end, flush=True)
        if (case == 'body' or case.startswith('late')) and start == 0:
            time.sleep(7)
        pos = start
        rate = 5_000_000 if case in ('slow', 'latelow') else RATE
        next_gap = ((start // GAP_AT + 1) * GAP_AT if case == 'repeat'
                    else GAP_AT if start < GAP_AT else end)
        clock = time.monotonic()
        with self.server.clip.open('rb') as stream:
            stream.seek(start)
            if case == 'raw':
                self.connection.sendfile(stream, start, end - start)
                return
            while pos < end:
                # Only the interrupted socket stalls, except in the 'outage'
                # case where even a fresh Range must wait for the origin.
                if pos == next_gap:
                    if case == 'outage':
                        self.server.resume_at = time.monotonic() + GAPS[case]
                    time.sleep(GAPS[case])
                    next_gap = pos + GAP_AT if case == 'repeat' else end
                elif case == 'outage' and pos == start:
                    time.sleep(max(0, self.server.resume_at - time.monotonic()))
                stop = min(pos + 131072, end, next_gap)
                self.wfile.write(stream.read(stop - pos))
                pos = stop
                time.sleep(max(0, (pos - start) / rate + clock - time.monotonic()))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--size', choices=['3840x2160', '1280x720'], default='3840x2160')
    parser.add_argument('--port', type=int, default=5277)
    options = parser.parse_args()
    target = ROOT / (options.size + '.mkv')
    if not target.exists():
        generate(target, options.size)
    with ThreadingHTTPServer(('127.0.0.1', options.port), Handler) as server:
        server.clip = target
        server.width, server.height = map(int, options.size.split('x'))
        server.resume_at = 0
        print('Ready', options.size, target.stat().st_size, flush=True)
        server.serve_forever()
