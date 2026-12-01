"""Finish the session film using the native AU frames and its synchronized sound."""
import argparse
import json
import subprocess
from fractions import Fraction
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent
WIDTH, HEIGHT = 1600, 900
PANEL = (36, 85, 1088, 772)
BAR = Fraction(15, 7)
PAPER, SOFT, AMBER, MINT = '#f5f0df', '#c0cac0', '#ffad5c', '#99cfb9'
LINE, STEEL = '#41504c', '#2b3734'
REG = '/System/Library/Fonts/Avenir Next.ttc'
DIN = '/System/Library/Fonts/Supplemental/DIN Alternate Bold.ttf'
MONO = '/System/Library/Fonts/Menlo.ttc'
SCENES = [
    ('One bar\nof bass', 'Listen for the low figure. It starts again every bar under the higher, ringing Glass part.'),
    ('One more\nkick', 'Step 15 adds a kick halfway between beat four and the next downbeat. Listen for the pair of close drum hits.'),
    ('Three bars\nof Glass', 'The bass repeats three times before the Glass melody comes back around. Watch the step pages follow its phrase.'),
    ('Back in\nphase', 'At bar 13 all eight rows return to step 1 together. The extra kick stays in for the last four bars.'),
]

def font(size, kind='regular'):
    if kind == 'display': return ImageFont.truetype(DIN, size)
    if kind == 'mono': return ImageFont.truetype(MONO, size)
    return ImageFont.truetype(REG, size, index=2 if kind=='demi' else 7)

def label(d, xy, text, size=19, fill=SOFT, kind='regular'):
    d.text(xy, text, fill=fill, font=font(size, kind), anchor='lt')

def paragraph(d, xy, content, width, size=26, leading=38):
    f = font(size)
    words = content.split()
    line, y = '', xy[1]
    for word in words:
        joined = (line + ' ' + word).strip()
        if line and d.textlength(joined, font=f) > width:
            label(d,(xy[0],y),line,size,PAPER)
            y += leading
            line = word
        else: line = joined
    if line: label(d,(xy[0],y),line,size,PAPER)
    return y

def background(bar):
    scene = min(3, (bar-1)//4)
    im = Image.new('RGB', (WIDTH, HEIGHT), '#17211f')
    d = ImageDraw.Draw(im)
    d.rectangle((0,0,WIDTH,68),fill='#111a19')
    d.line((36,68,1564,68),fill=LINE,width=1)
    label(d,(36,18),'Night Service',36,PAPER,'display')
    label(d,(267,26),'Taktwerft W8 Studio',21,SOFT)
    label(d,(1312,24),'112 BPM    •    4/4',21,SOFT,'mono')
    px,py,pw,ph=PANEL
    d.rounded_rectangle((px-3,py-3,px+pw+3,py+ph+3),5,fill='#0b1110',outline='#53605c',width=1)
    x, w = 1165, 398
    label(d,(x,124),f'BARS  {scene*4+1:02d}—{scene*4+4:02d}',22,MINT,'mono')
    d.line((x,166,x+w,166),fill=LINE)
    for i, ln in enumerate(SCENES[scene][0].splitlines()):
        label(d,(x,203+68*i),ln,72,PAPER,'display')
    y = paragraph(d,(x,385),SCENES[scene][1],w,26,37)
    assert y < 548, (scene,y)
    if scene<2:
        title = '01 BASS' if scene==0 else '05 KICK'
        label(d,(x,581),title,19,SOFT,'mono')
        active = {1,4,6,8,10,13,16} if scene==0 else {1,5,9,13,15}
        for i in range(16):
            xx=x+i*24
            col = AMBER if i+1 in active else STEEL
            if i+1==15 and scene==1: col = '#ffe2b6'
            d.rounded_rectangle((xx,621,xx+18,646),3,fill=col)
            if i in (0,4,8,12) or (i==14 and scene==1):
                label(d,(xx,658),str(i+1),15,SOFT if i!=14 else AMBER,'mono')
    elif scene == 2:
        label(d,(x,581),'03 GLASS   /   STEP PAGE',19,SOFT,'mono')
        for i, txt in enumerate(['1–16','17–32','33–48']):
            xx=x+i*129
            current=(bar-1)%3==i
            d.rounded_rectangle((xx,620,xx+116,665),4,fill='#d0dccf' if current else STEEL)
            d.text((xx+58,643),txt,font=font(22,'mono'),anchor='mm',fill='#15211c' if current else PAPER)
    else:
        label(d,(x,581),'ROW LENGTHS IN STEPS',19,SOFT,'mono')
        for i,num in enumerate([16,32,48,64]):
            xx=x+i*97
            label(d,(xx,620),str(num),36,AMBER,'display')
            d.line((xx,669,xx+16+12*i,669),fill=AMBER,width=3)
    d.line((x,754,x+w,754), fill=LINE)
    label(d,(x,780),f'BAR  {bar:02d} / 16',20,SOFT,'mono')
    for i in range(16):
        xx=x+24*i
        d.rounded_rectangle((xx,822,xx+18,830),2,fill=AMBER if i+1==bar else ('#77847b' if i+1<bar else STEEL))
    return im

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--video', type=Path)
    parser.add_argument('--audio', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--proof',type=Path)
    args = parser.parse_args()
    if args.proof:
        plate=Image.open(args.proof).convert('RGB').resize((PANEL[2],PANEL[3]),Image.Resampling.LANCZOS)
        for bar in (1,5,9,13):
            im=background(bar)
            im.paste(plate,PANEL[:2])
            im.thumbnail((960,540))
            im.save(ROOT/f'layout-{bar:02d}.jpg',quality=82)
        return
    stream=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',str(args.video)]))['streams'][0]
    fps=Fraction(stream['avg_frame_rate'])
    durations = [round(float(fps * BAR*i)) for i in range(17)]
    seq=ROOT/'background.ffconcat'
    with seq.open('w') as f:
        f.write('ffconcat version 1.0\n')
        for i in range(16):
            name=f'bar-{i+1:02d}.png'
            background(i+1).save(ROOT/name)
            seconds=float(Fraction(durations[i+1]-durations[i],1)/fps)
            f.write(f"file '{name}'\noption framerate {fps}\nduration {seconds:.9f}\n")
        f.write(f"file 'bar-16.png'\noption framerate {fps}\n")
    chapters=ROOT/'chapters.ffmeta'
    with chapters.open('w') as f:
        f.write(';FFMETADATA1\ntitle=Night Service\nartist=Taktwerft W8 Studio\n')
        for i,(title,_) in enumerate(SCENES):
            a,b=(round(1000*float(BAR)*n) for n in (i*4,(i+1)*4))
            f.write(f'[CHAPTER]\nTIMEBASE=1/1000\nSTART={a}\nEND={b}\ntitle={title.replace(chr(10)," ")}\n')
    x,y,w,h=PANEL
    filt=(f'[0:v]fps={fps},tpad=stop_mode=clone:stop_duration=4,scale=out_color_matrix=bt709:out_range=tv,format=yuv444p[mat];'
          f'[1:v]scale={w}:{h}:flags=lanczos:in_range=pc:out_range=tv:in_color_matrix=bt709:out_color_matrix=bt709,setsar=1[device];'
          f'[mat][device]overlay=x={x}:y={y}:shortest=1:format=yuv444,format=yuv420p[v]')
    subprocess.run(['ffmpeg','-nostdin','-y','-hide_banner','-loglevel','error','-filter_complex_threads','2',
        '-f','concat','-safe','0','-i',str(seq),'-i',str(args.video),'-i',str(args.audio),'-i',str(chapters),
        '-filter_complex',filt,'-map','[v]','-map','2:a:0','-map_metadata','3','-map_chapters','3',
        '-c:v','libx264','-threads','3','-preset','fast','-crf','16','-colorspace','bt709','-color_primaries','bt709',
        '-color_trc','bt709','-color_range','tv','-c:a','aac','-b:a','256k','-movflags','+faststart',str(args.output)],check=True)

if __name__ == '__main__': main()
