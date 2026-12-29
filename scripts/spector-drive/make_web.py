"""Embed the exact GPU inputs in one offline HTML file. Requires Pillow."""
from pathlib import Path
import base64, gzip, json, struct, re
from PIL import Image
ROOT=Path(__file__).resolve().parent

def pack():
    data={}
    def include(name,raw,w=0,h=0):
        item=base64.b64encode(gzip.compress(raw,compresslevel=5,mtime=0)).decode('ascii')
        data[name]=[len(raw),w,h,item]
    for name in ['car','road','oasis','canyon']:
        raw=(ROOT/(name+'.bin')).read_bytes()
        n,i=struct.unpack_from('<II',raw)
        assert n*48+i*4+8==len(raw) and i%3==0
        include(name,raw)
    sky=struct.pack('<2I',3,3)+b''.join(struct.pack('<12f',x,y,0,0,0,1,0,0,0,30,0,0) for x,y in ((-1,-1),(3,-1),(-1,3)))+struct.pack('<3I',0,1,2)
    include('sky',sky)
    for name,file,w,h,c in [('field','noise.rgba',1024,1024,4),('shade','shade.rg',2048,4096,2),('stone','stone.rgba',1024,1024,4)]:
        raw=(ROOT/file).read_bytes()
        assert len(raw)==w*h*c
        include(name,raw,w,h)
    for name,file in [('logo','logo.png'),('signTex','sign.png'),('env','reflection.png')]:
        with Image.open(ROOT/file) as im:
            include(name,im.convert('RGBA').tobytes(),*im.size)
    html=(ROOT/'play.html').read_text('utf-8')
    for key,value in [('VERT',json.dumps((ROOT/'scene.vert').read_text())),('FRAG',json.dumps((ROOT/'scene.frag').read_text())),('WORDMARK',base64.b64encode((ROOT/'logo.png').read_bytes()).decode('ascii')),('ASSETS',json.dumps(data,separators=(',',':')))]:
        assert '@@'+key+'@@' in html, key
        html=html.replace('@@'+key+'@@',value)
    assert not re.search('@@[A-Z]+@@',html)
    dst=ROOT/'Spector-Comfort.html'
    dst.write_text(html,encoding='utf-8')
    print(dst.name, dst.stat().st_size, 'bytes,',len(data),'binary resources')
if __name__=='__main__':
    pack()
