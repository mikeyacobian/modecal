#!/usr/bin/env python3
"""Capture simulated concrete Focus payload vs default on authorized Watch simulator only."""
import os
import json,subprocess,time
from pathlib import Path
out=Path('/tmp/modecal-r23'); device=os.environ.get('MODECAL_SIM_49MM', ''); bundle='com.mikeyacobian.modecal.codex'
def sim(*args):
    return subprocess.check_output(['xcrun','simctl',*map(str,args)],text=True,stderr=subprocess.DEVNULL).strip()
stamp=time.time()-978307200+1000
catalog=[dict(id='modecal.demo.calendar.work',title='Work',source='Sample · Work',demoSet='work',color=dict(red=.05,green=.65,blue=.68)),
         dict(id='modecal.demo.calendar.meetings',title='Team Meetings',source='Sample · Work',demoSet='work',color=dict(red=.30,green=.45,blue=.92))]
selection=dict(selection=dict(workIDs=[],familyIDs=[],demoEnabled=False,demoEverythingIDs=['modecal.demo.calendar.personal','modecal.demo.calendar.family']),calendars=catalog,updatedAt=stamp)
focus=dict(selection=dict(calendars=catalog,label='Work'),updatedAt=stamp+1)
base=['--demo-data','--debug-clock-off','--debug-date','2026-11-23T23:15:00Z','--agenda-top',
      '--debug-default-ids',','.join(selection['selection']['demoEverythingIDs'])]
report={}
for name,flags in [('applied',['--debug-focus-payload',json.dumps(focus)]),('default',['--debug-focus-clear'])]:
    for widget in [False,True]:
        filename=f'r23-focus-filter-{"widget-preview" if widget else "watch"}-{name}.png'
        sim('launch','--terminate-running-process',device,bundle,*base,*flags,*(['--widget-preview'] if widget else []))
        time.sleep(2)
        sim('io',device,'screenshot',out/filename)
        report[filename]=dict(simulated=True,device=device,focus=focus if name=='applied' else None,defaultIDs=selection['selection']['demoEverythingIDs'],widgetPreview=widget)
(out/'r23b-focus-captures.json').write_text(json.dumps(report,indent=2)+'\n')
print('Captured',len(report),'Focus/default Watch and widget-renderer results.')
