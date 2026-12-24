#!/usr/bin/env python3
"""Headless R23B captures and native geometry checks, only authorized simulator IDs."""
import os
import argparse,json,subprocess,time
from pathlib import Path
from PIL import Image
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('app',type=Path)
p.add_argument('--output',type=Path,default=Path('/tmp/modecal-r23'))
a=p.parse_args(); a.output.mkdir(parents=True,exist_ok=True)
def sim(*args):
    return subprocess.check_output(['xcrun','simctl',*map(str,args)],text=True,stderr=subprocess.DEVNULL).strip()
checks=0; scenarios=[]
bundle='com.mikeyacobian.modecal.codex'
for size,device in [('49mm',os.environ.get('MODECAL_SIM_49MM', '')),('42mm',os.environ.get('MODECAL_SIM_42MM', ''))]:
    sim('install',device,a.app.resolve())
    container=Path(sim('get_app_container',device,bundle,'data'))
    base=['--demo-data','--debug-clock-off','--debug-date','2026-11-23T23:15:00Z','--debug-focus-clear','--agenda-top','--debug-default-ids','*']
    rows=[('branding-main',[]),
          ('notes-sanitized',['--debug-notes','--open-event-detail']),
          ('no-demo-toggle',['--open-mode-picker']),
          ('sticky-header-before-boundary',['--debug-boundary','before']),
          ('sticky-header-mid-boundary',['--debug-boundary','mid']),
          ('sticky-header-after-boundary',['--debug-boundary','after']),
          ('branding-large-type',['--debug-large-type']),
          ('branding-aod',['--debug-aod','--debug-system-privacy'])]
    for stem,flags in rows:
        name=f'r23-{stem}-{size}'
        if stem.startswith('sticky-header-'):
            name=f'r23-sticky-header-{size}-{stem.removeprefix("sticky-header-")}'
        frame=container/'Documents'/f'{name}.json'; frame.unlink(missing_ok=True)
        sim('launch','--terminate-running-process',device,bundle,*base,*flags,'--debug-frame-report',frame.name)
        time.sleep(2)
        data=json.loads(frame.read_text()) if frame.exists() else {}
        shot=a.output/f'{name}.png'; sim('io',device,'screenshot',shot)
        with Image.open(shot) as im:
            width,height=im.width/2,im.height/2
            if stem not in ['notes-sanitized','no-demo-toggle']:
                clock=im.convert('RGB').crop((im.width-140,32,im.width-12,76))
                assert sum(min(rgb)>100 for rgb in clock.getdata())>60,(name,'system clock hidden')
                checks+=1
        if stem in ['branding-main','branding-large-type','branding-aod'] or stem.startswith('sticky-header'):
            headers={k:v for k,v in data.items() if k.startswith('sticky-')}
            assert headers,(name,data); checks+=1
            for key,f in headers.items():
                assert f['x']+f['width']<=width-94+0.5,(name,key,f,width); checks+=1
            if stem in ['branding-main','branding-large-type','branding-aod']:
                for key in ['mode','plot','browse-controls']:
                    assert key in data,(name,key,data); checks+=1
                assert data['mode']['y']+data['mode']['height'] <= data['plot']['y'],(name,data); checks+=1
                assert data['plot']['y']+data['plot']['height'] <= data['browse-controls']['y'],(name,data); checks+=1
        if stem.startswith('sticky-header'):
            ordered=sorted((int(k.removeprefix('sticky-')),v) for k,v in data.items() if k.startswith('sticky-'))
            assert all(x[1]['y']<y[1]['y'] for x,y in zip(ordered,ordered[1:])),(name,ordered)
            checks+=1
            if stem.endswith('mid-boundary'):
                assert ordered[0][1]['y']<19 and 19<ordered[1][1]['y']<63,(name,ordered)
                checks+=1
        (a.output/frame.name).write_text(json.dumps(data,indent=2)+'\n')
        scenarios.append(dict(name=name,device=device,frames=data,screenshot=str(shot.resolve())))
        print('PASS:',name,flush=True)
(a.output/'r23b-native-layout-checks.json').write_text(json.dumps(dict(checks=checks,scenarios=scenarios),indent=2)+'\n')
print(f'All {checks} native layout assertions passed across {len(scenarios)} scenarios.',flush=True)
