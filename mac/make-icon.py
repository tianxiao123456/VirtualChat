from PIL import Image, ImageDraw
from pathlib import Path
import math
root=Path(__file__).resolve().parent
d=root/'build'/'VirtualChat.iconset'
d.mkdir(parents=True,exist_ok=True)
n=1024
img=Image.new('RGBA',(n,n))
mask=Image.new('L',(n,n))
ImageDraw.Draw(mask).rounded_rectangle((48,48,976,976), radius=216, fill=255)
bg=Image.new('RGBA',(n,n))
p=bg.load()
for y in range(n):
    for x in range(n):
        t=max(0,min(1,(x+y)/(2*n)))
        glow=max(0,1-math.hypot((x-300)/800,(y-200)/800))
        p[x,y]=(int(144-37*t+15*glow),int(184-31*t+23*glow),int(145-29*t+15*glow),255)
img.paste(bg,(0,0),mask)
dr=ImageDraw.Draw(img)
# speech bubble and leaf
dr.rounded_rectangle((214,250,810,696),radius=150,fill=(249,249,237,255))
dr.polygon([(303,648),(291,780),(442,680)],fill=(249,249,237,255))
dr.ellipse((405,356,640,588),fill=(80,136,93,255))
dr.polygon([(515,593),(477,440),(641,357),(634,481)],fill=(80,136,93,255))
dr.line([(502,605),(547,495),(610,399)],fill=(249,249,237,255),width=16)
for k in range(5):
    a=(k*72-90)*math.pi/180
    cx=725+41*math.cos(a); cy=300+41*math.sin(a)
    dr.ellipse((cx-38,cy-38,cx+38,cy+38),fill=(255,216,103,255))
dr.ellipse((709,284,741,316),fill=(246,162,66,255))
for size in (16,32,128,256,512):
    img.resize((size,size),Image.Resampling.LANCZOS).save(d/f'icon_{size}x{size}.png')
    img.resize((2*size,2*size),Image.Resampling.LANCZOS).save(d/f'icon_{size}x{size}@2x.png')
