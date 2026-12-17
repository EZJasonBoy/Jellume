"""Generate synthetic artwork and video, without accessing real media/accounts."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter
import math
import random
import subprocess

root = Path(__file__).resolve().parents[1] / '.tmp' / 'fixture'
root.mkdir(parents=True, exist_ok=True)
for index in range(6):
    random.seed(index)
    w, h = 1200, 800
    image = Image.new('RGB', (w, h))
    pixels = image.load()
    palettes = [(22, 45, 84), (70, 44, 80), (25, 80, 85), (84, 55, 35), (35, 38, 72), (70, 28, 51)]
    r, g, b = palettes[index]
    for y in range(h):
        for x in range(w):
            glow = max(0, 1 - math.hypot((x-w*.65)/w, (y-h*.35)/h))
            pixels[x, y] = (int(r+glow*50), int(g+glow*65), int(b+glow*75))
    draw = ImageDraw.Draw(image)
    for _ in range(150):
        x, y = random.randrange(w), random.randrange(h)
        draw.ellipse((x, y, x+2, y+2), fill=(200, 215, 230))
    draw.ellipse((620, 120, 1000, 500), fill=(115+index*10, 155-index*10, 175))
    draw.polygon([(0,h),(0,650),(300,420),(550,700),(800,510),(1200,750),(1200,h)], fill=(20,34,51))
    image.save(root / f'art-{index}.jpg', quality=90)
logo = Image.new('RGBA', (85, 20))
draw = ImageDraw.Draw(logo)
draw.ellipse((3, 6, 21, 14), outline='#9edfff', width=2)
draw.ellipse((8, 3, 17, 16), outline='white', width=1)
draw.text((26, 2), 'O R B I T', fill='white')
logo.resize((340, 80), Image.Resampling.NEAREST).save(root / 'orbit-logo.png')
if not (root / 'sample.mp4').exists():
    subprocess.run(['ffmpeg', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=24', '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000', '-t', '60', '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '30', '-c:a', 'aac', '-movflags', '+faststart', str(root / 'sample.mp4')], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
if not (root / 'embedded-subtitle.mkv').exists():
    cues = ''.join(
        f'{i+1}\n00:00:{i:02},000 --> 00:00:{i:02},999\nSYNTHETIC EMBEDDED CAPTION {i+1}\n\n'
        for i in range(60)
    )
    subprocess.run([
        'ffmpeg', '-loglevel', 'error', '-i', str(root / 'sample.mp4'),
        '-f', 'srt', '-i', 'pipe:0', '-map', '0:v:0', '-map', '0:a:0',
        '-map', '1:s:0', '-c', 'copy', '-metadata:s:s:0', 'language=eng',
        str(root / 'embedded-subtitle.mkv'),
    ], input=cues.encode(), check=True)
# Vary each synthetic utterance so seeking to the wrong window fails alignment.
if not (root / 'sync-audio.mp4').exists():
    intervals = []
    for i in range(60):
        start = i * 2000 + 100 + (i * i * 73 % 700)
        end = start + 440 + (i * 137 % 620)
        intervals.append(f'between(t,{start/1000},{end/1000})')
    voice = '0.2*(sin(2*PI*165*t)+0.5*sin(2*PI*660*t))'
    subprocess.run([
        'ffmpeg', '-loglevel', 'error', '-f', 'lavfi', '-i', 'color=size=160x90:rate=5',
        '-f', 'lavfi', '-i', f"aevalsrc='{voice}*({'+'.join(intervals)})':s=48000",
        '-t', '120', '-c:v', 'libx264', '-g', '10', '-c:a', 'aac', '-ac', '2',
        '-movflags', '+faststart', str(root / 'sync-audio.mp4'),
    ], check=True)

hls = root / 'hls'
hls.mkdir(exist_ok=True)
subprocess.run([
    'ffmpeg', '-y', '-loglevel', 'error', '-i', str(root / 'sample.mp4'),
    '-t', '30', '-vf', 'scale=320:180', '-c:v', 'libx264', '-preset', 'ultrafast',
    '-g', '48', '-c:a', 'aac', '-f', 'hls', '-hls_time', '2', '-hls_list_size', '0',
    '-master_pl_name', 'master.m3u8', '-hls_segment_filename', 'seg%d.ts', 'video.m3u8',
], cwd=hls, check=True)
print('Synthetic fixture artwork and video prepared.')
