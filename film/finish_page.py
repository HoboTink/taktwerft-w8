"""Embed a still from the self-contained session film as the offline preview."""
from pathlib import Path
from tempfile import TemporaryDirectory
import base64
import subprocess
import sys

def main(folder):
    with TemporaryDirectory(dir=folder) as scratch:
        poster = Path(scratch) / 'poster.jpg'
        subprocess.run(['ffmpeg','-nostdin','-v','error','-ss','1','-i',str(folder/'Night Service.mp4'),
                        '-frames:v','1','-vf','scale=1200:-2','-q:v','4',str(poster)],check=True)
        inline = 'data:image/jpeg;base64,'+base64.b64encode(poster.read_bytes()).decode('ascii')
        content=(folder/'Start Here.template').read_text().replace('__POSTER__',inline)
        (folder/'Start Here.html').write_text(content)
if __name__=='__main__':
    main(Path(sys.argv[1]) if len(sys.argv)>1 else Path(__file__).resolve().parent)
