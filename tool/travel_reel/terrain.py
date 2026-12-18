"""Generate a Swiss atlas background for the portrait travel reel.

    python terrain.py output_dir --download
Requires Pillow, numpy, scipy and pyshp. Re-run without --download to restyle.
A 7168x8192 image in EPSG:3857 anchored at tile x=260, y=172, z=9
with 512 px tiles. Use point(longitude, latitude) for pixel coordinates.
Mapzen Terrain Tiles, accessed 15 December 2026 via https://registry.opendata.aws/terrain-tiles/
Produced using Copernicus data and information funded by the European Union - EU-DEM layers.
Austria terrain data © offene Daten Österreichs – Digitales Geländemodell (DGM) Österreich.
Global terrain data courtesy of the U.S. Geological Survey and NOAA.
Vector hydrography and country boundaries courtesy of Natural Earth, public domain.
"""

import concurrent.futures as cf
import math
from pathlib import Path
import subprocess
import sys

ROOT = Path(sys.argv[1]).resolve()
ROOT.mkdir(parents=True, exist_ok=True)
L, T, R, B = 260, 172, 274, 188
N = 512
W, H = (R-L)*N, (B-T)*N
NAMES = {"lakes_europe":"physical", "rivers_europe":"physical", "lakes":"physical", "rivers_lake_centerlines":"physical",
         "ocean":"physical", "admin_0_boundary_lines_land":"cultural"}

def cache(entry):
    url, path = entry
    if path.exists() and path.stat().st_size > 1000: return
    temp = path.with_suffix(".part")
    subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "2",
                    "--connect-timeout", "10", "--max-time", "40", "-D", str(path)+".headers",
                    "-o", str(temp), url], check=True)
    temp.rename(path)

def fetch():
    work = [(f"https://naturalearth.s3.amazonaws.com/10m_{kind}/ne_10m_{name}.zip", ROOT/(name+".zip"))
            for name, kind in NAMES.items()]
    work += [(f"https://elevation-tiles-prod.s3.amazonaws.com/geotiff/9/{x}/{y}.tif", ROOT/f"{x}-{y}.tif")
             for x in range(L,R) for y in range(T,B)]
    with cf.ThreadPoolExecutor(max_workers=8) as pool:
        for i, _ in enumerate(pool.map(cache, work)):
            if i%30==0: print(f"downloaded {i+1}/{len(work)}", flush=True)

if "--download" in sys.argv: fetch()

import numpy as np
from PIL import Image,ImageDraw,ImageFilter
from scipy.ndimage import gaussian_filter as smooth
import shapefile

def point(lon,lat):
    return (((lon+180)/360*N-L)*N,
            ((1-math.asinh(math.tan(math.radians(lat)))/math.pi)*256-T)*N)

def paths(name):
    source=shapefile.Reader(str(ROOT/(name+".zip")))
    for record in source.iterShapeRecords(bbox=(2.7,43,12.7,50.8)):
        s=record.shape
        for i,j in zip(s.parts,list(s.parts[1:])+[len(s.points)]):
            poly=s.points[i:j]
            if len(poly)<2: continue
            if not any(2 < x < 13 and 42.7<y<51 for x,y in poly):continue
            yield [point(x,max(-80,min(80,y))) for x,y in poly],record.record.as_dict()

def smooth_line(path, closed=False):
    # Relax the angular atlas-scale polygons without overshooting corners.
    pts=np.array(path,np.float32)
    if closed and np.array_equal(pts[-1],pts[0]): pts=pts[:-1]
    for _ in range(3):
        if closed:
            p=pts
            q=np.roll(pts,-1,axis=0)
        else:
            p=pts[:-1]
            q=pts[1:]
        pts=np.stack((.825*p+.175*q,.175*p+.825*q),axis=1).reshape(-1,2)
        if not closed: pts=np.concatenate([p[:1],pts,q[-1:]])
    if closed: pts=np.concatenate([pts,pts[:1]])
    return [tuple(x) for x in pts.tolist()]

def draw_geo(canvas):
    rivers=Image.new("L",canvas.size)
    d=ImageDraw.Draw(rivers)
    for name in ("rivers_lake_centerlines","rivers_europe"):
        for path,rec in paths(name):
            d.line(smooth_line(path),fill=158,width=3 if int(rec.get('scalerank',10))<=5 else 2,joint="curve")
    canvas.paste("#68b6c3",mask=rivers.filter(ImageFilter.GaussianBlur(.8)))
    del rivers
    lakes=Image.new("L",canvas.size)
    d=ImageDraw.Draw(lakes)
    # The Mediterranean coastline near the southern frame.
    for path,rec in paths("ocean"):
        d.polygon(path,fill=0 if shapefile.signed_area(path)<0 else 255)
    for name in ("lakes","lakes_europe"):
        for path,rec in paths(name):
            d.polygon(smooth_line(path,True),fill=255)
    shore=lakes.filter(ImageFilter.GaussianBlur(2.3)).point(lambda x:min(255,x*2.4))
    canvas.paste("#fdf7de",mask=shore)
    canvas.paste("#7acfd3",mask=lakes.filter(ImageFilter.GaussianBlur(.68)))
    canvas.paste("#55b1c4",mask=lakes.filter(ImageFilter.GaussianBlur(9)).point(lambda x:max(0,x*2-260)))
    del lakes,shore
    edges=Image.new("L",canvas.size)
    d=ImageDraw.Draw(edges)
    for path,rec in paths("admin_0_boundary_lines_land"):
        d.line(smooth_line(path),fill=205,width=4,joint="curve")
    canvas.paste("#7e7b72",mask=edges.filter(ImageFilter.GaussianBlur(3.3)))
    canvas.paste("#fff9de",mask=edges.filter(ImageFilter.GaussianBlur(.72)))

def relief(terrain):
    # Northwest sunlight at three scales. Cast shadows lean blue-green and
    # snowfields stay warm. Work stripe-by-stripe to cap peak working memory.
    canvas=Image.new("RGB",(W,H))
    ramp=np.array([
        [0,220,222,191],[180,216,222,185],[400,200,218,175],[700,177,206,164],
        [1100,166,198,164],[1500,192,207,174],[1900,219,219,186],
        [2350,227,219,194],[2700,242,232,211],[3100,251,247,231],[4500,255,252,245]
    ],np.int32)
    gradient=np.stack([np.interp(np.arange(5100),ramp[:,0],channel)
                    for channel in ramp[:,1:].T],axis=1).astype('float32')
    rng=np.random.default_rng(24225)
    for top in range(0,H,384):
        bottom=min(top+384,H)
        pad=max(0,top-40)
        stripe=slice(top-pad,bottom-pad)
        area=terrain[pad:bottom+40].astype(np.float32)
        height=smooth(area,.76)
        day=np.zeros_like(height)
        for sigma,weight in ((0,.32),(2.2,.3),(8,.38)):
            z=height if not sigma else smooth(area,sigma)
            dy,dx=np.gradient(z)
            p=dx*(.0087+sigma*.0006)
            q=dy*(.0087+sigma*.0006)
            luminosity=(.72 + p*.53 + q*.45)/np.sqrt(1+p*p+q*q)
            day+=weight*luminosity
        shade=(day[stripe]-.68)
        shade=np.tanh(shade*2.75)
        color=gradient[np.clip(height[stripe].astype(np.int32),0,5099)]
        lift=np.maximum(0,shade)
        dip=np.minimum(0,shade)
        weather=rng.normal(0,1.35,shade.shape).astype('float32')
        for channel,bright,dark in zip(range(3),(64,54,47),(81,67,42)):
            color[:,:,channel]+=dip*dark+lift*bright+weather
        canvas.paste(Image.fromarray(np.clip(color,0,255).astype('uint8')),(0,top))
        del color,day,dy,dx,p,q,area
    return canvas

def main():
    print("assembling terrain",flush=True)
    heights=np.zeros((H,W),dtype='int16')
    for y in range(T,B):
        for x in range(L,R):
            with Image.open(ROOT/f"{x}-{y}.tif") as tile:
                heights[(y-T)*N:(y-T+1)*N,(x-L)*N:(x-L+1)*N]=np.asarray(tile)
    print("relighting terrain",flush=True)
    canvas=relief(heights)
    del heights
    print("drawing water and borders",flush=True)
    draw_geo(canvas)
    canvas.save(ROOT/'alps.jpg',quality=96,subsampling=0)
    canvas.resize((896,1024),Image.Resampling.LANCZOS).save(ROOT/'preview.jpg',quality=92)
    x,y=point(7.79,46.65)
    canvas.crop((int(x-495),int(y-485),int(x+495),int(y+485))).save(ROOT/'detail.jpg',quality=92)
    print("finished",flush=True)

if __name__=="__main__": main()
