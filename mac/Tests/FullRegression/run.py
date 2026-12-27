#!/usr/bin/env python3
"""Local-only functional regression. Uses isolated fixtures, not user API keys or microphones.
Pass checkout source directory and signed work helper explicitly. Runs sequentially to
avoid voice/Chromium contention; creates a log for every fixture, never suppresses failures.
"""
import argparse, json, os, pathlib, shutil, subprocess, tempfile, time, wave
P=pathlib.Path
ap=argparse.ArgumentParser()
ap.add_argument('--source',type=P,required=True)
ap.add_argument('--helper',type=P,required=True)
ap.add_argument('--logs',type=P,required=True)
ap.add_argument('--rounds',type=int,default=2)
ap.add_argument('--only',nargs='*',default=[])
ap.add_argument('--mode',choices=['all','scripts','standalone'],default='all')
a=ap.parse_args()
root=a.source.resolve(); logs=a.logs.resolve(); logs.mkdir(parents=True,exist_ok=True)
helper=a.helper.resolve()
scripts=[
'API/run.py','APICredentialFiles/run.sh','APIExtras/run.py','Attachments/run.py',
'CallAudio/run.sh','CallComputerTools/run.sh','CallContinuity/run.sh','CallFloatingBall/run.sh',
'CallStreaming/run.py','CallLatency/run_warm_pipeline.py','CallVoiceSession/run.sh','CallVoiceSession/actual_mixed.sh',
'ContextPreview/run.sh','ConversationMemory/run.py','Conversations/run.sh','CustomVoice/run.sh',
'LocalASRIntegration/run.sh','LocalASRIntegration/vad_switch.sh','LocalASRIntegration/duplex_route.sh','LocalASRDuplex/run.sh','LocalASRBilingual/run.sh','ASRNumberFormatter/run.sh','LongSpeech/run.sh',
'MarkSettings/run.sh','MessageInteraction/run.py','ModelControl/run.py','ModelEfforts/run.sh','CallModelSelection/run.py',
'StudioNotifications/run.sh','UserMemory/run.py','VoiceCall/run.py','VoiceCall/automatic_fixture.sh',
'VoiceCall/modern_fixture.sh','VoiceCall/streaming_turns.sh','VoiceCall/natural_pieces.sh','VoiceCall/natural_long_turn.sh','DuplexModel/watchdog.sh','DuplexModel/run_cooperative.sh','DuplexModel/run_drain.sh','DuplexModel/prefetch.sh','VoiceLibrary/run.sh','WorkChrome/run.py',
'WorkComputer/run.sh','WorkFiles/run.sh','WorkGitFiles/run.sh','WorkMCP/run.sh','WorkPersona/run.sh',
'WorkPluginManager/run.sh','WorkSandbox/run.sh']
# Compiled against the actual source module instead of re-compiling it for every
# single fixture. Individual tests that have their own types use original path.
standalone = {
'TokenUsage/Smoke.swift':[], 'Composer/Smoke.swift':[], 'APIProfiles/main.swift':[], 'AppLanguage/Smoke.swift':[],
'Appearance/ClockTests.swift':[], 'AttachmentControls/Smoke.swift':[],
'CallLatency/Smoke.swift':[], 'CustomMark/Smoke.swift':[], 'DefaultWorkspace/Smoke.swift':[],
'FirstRunGate/Smoke.swift':[], 'LocalDraftCache/main.swift':[],
'MessageAudio/Smoke.swift':['fixture'], 'ProviderPresets/Smoke.swift':[],
'ResourceEfficiency/Backdrop.swift':['fixture'], 'ResourceEfficiency/Playback.swift':['wav'],
'StudioShortcuts/Smoke.swift':[], 'StudioTone/Smoke.swift':[],
'VoiceCallTyped/Smoke.swift':[], 'VoiceCallCaption/Smoke.swift':[], 'VoiceCall/FailureStages.swift':[], 'VoiceCallUI/Preview.swift':['fixture'], 'VoiceDiscovery/Smoke.swift':[], 'VoiceInput/Smoke.swift':[],
'VoiceSetup/Smoke.swift':['kits'],
'WorkBlenderRunner/main.swift':[], 'WorkBrowserPanel/main.swift':[],
'WorkCommandRunner/Checks.swift':[], 'WorkEditorIntegration/Smoke.swift':['fixture','monaco'],
'WorkMode/Smoke.swift':['fixture','helper'], 'WorkSessionExtras/Smoke.swift':[], 'WorkProjectExplorer/main.swift':[],
'WorkProtocol/Smoke.swift':[]}
# Targeted voice regression may compile these same native fixtures against the
# shared source module, avoiding three repeated full-module compilations.
for rel in ['CallComputerTools/Smoke.swift','CallContinuity/Smoke.swift','CallFloatingBall/Smoke.swift','VoiceCall/StreamingTurns.swift','GoogleTTSRouting/Smoke.swift']:
    if rel in a.only or (not a.only and rel=='GoogleTTSRouting/Smoke.swift'): standalone[rel]=[]
# These voice-call regressions are part of ordinary full validation as well.
for rel in ['DuplexModel/run_real_cooperative.sh','DuplexModel/run_takeover.sh','DuplexModel/playback_lane.sh','CallVolume/run.sh','ASRReliability/run.sh','ASRInputDSP/run.sh','ASRRefinement/run.sh','GoogleTTSBackend/run.sh','GoogleTTSSettings/run.sh','CallASREndpoint/run.sh','CallASREndpoint/preroll_check.py']:
    if not a.only or rel in a.only: scripts.append(rel)
results=[]
def run(name,cmd,round_,timeout=240,cwd=root,env=None):
    path=logs/f'round-{round_}'/(name.replace('/','_')+'.log');path.parent.mkdir(exist_ok=True)
    started=time.monotonic()
    try:
        with path.open('w') as f:
            f.write('fixture: '+name+'\n');f.flush()
            p=subprocess.run([str(v) for v in cmd],stdout=f,stderr=subprocess.STDOUT,cwd=cwd,env=env,timeout=timeout)
        code=p.returncode
    except subprocess.TimeoutExpired: code=124
    except OSError as e:
        with path.open('a') as f:f.write(str(e))
        code=125
    item=dict(round=round_,test=name,exit=code,seconds=round(time.monotonic()-started,2))
    results.append(item); (logs/'results.json').write_text(json.dumps(results,indent=2))
    print(('PASS' if code==0 else 'FAIL'),name,'round',round_,item['seconds'],flush=True)
    return code
with tempfile.TemporaryDirectory(prefix='virtualchat-full-regression-') as d:
    temp=P(d)
    module=temp/'module';module.mkdir()
    tests=[]
    if a.mode!='scripts':
        src=sorted(str(p) for p in (root/'Sources').glob('*.swift') if p.name!='App.swift')
        code=run('compile-source-module',['xcrun','swiftc','-swift-version','5','-parse-as-library','-enable-testing','-emit-library','-emit-module','-module-name','VirtualChatCore','-emit-module-path',module/'VirtualChatCore.swiftmodule','-o',module/'libVirtualChatCore.dylib',*src],0,timeout=360)
        if code==0:
            for rel,args in standalone.items():
                if a.only and rel not in a.only: continue
                fixture=root/'Tests'/rel
                if not fixture.exists():continue
                if rel=='VoiceSetup/Smoke.swift' and not (root.parent.parent.parent.parent/'build/VoiceInstallKitPortable').exists() and not (P.home()/'VirtualChatVoice/companion-app/build/VoiceInstallKitPortable').exists():
                    print('SKIP missing offline voice kit',flush=True);continue
                case=temp/rel.replace('/','_');case.mkdir()
                # Swift's Bundle.main must resolve the original seven language
                # bundles for the localization smoke, so use a local test app.
                bundle=case/'Fixture.app/Contents'
                binary=bundle/'MacOS/fixture'
                binary.parent.mkdir(parents=True)
                (bundle/'Resources').mkdir()
                (bundle/'Info.plist').write_text('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.virtualchat.RegressionFixture</string><key>CFBundleExecutable</key><string>fixture</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>')
                if rel in ('AppLanguage/Smoke.swift','Composer/Smoke.swift'):
                    for lang in (root/'Resources').glob('*.lproj'):
                        shutil.copytree(lang,bundle/'Resources'/lang.name)
                copied=case/fixture.name
                fixture_text=fixture.read_text()
                if rel=='WorkSessionExtras/Smoke.swift':
                    # Historical fixture used simplified stubs before reply support.
                    fixture_text='\n'.join(x for x in fixture_text.splitlines() if not x.startswith(('struct ChatAttachment ','struct ChatMessage ')))
                    fixture_text=fixture_text.replace('displayName:"/SECRET/a.txt",text:"PRIVATE"','displayName:"/SECRET/a.txt",kind:.text,mimeType:"text/plain",text:"PRIVATE",imageData:nil')
                copied.write_text('@testable import VirtualChatCore\n'+fixture_text)
                cmd=['xcrun','swiftc','-swift-version','5','-I',module,'-L',module,'-lVirtualChatCore','-Xlinker','-rpath','-Xlinker',module]
                if '@main' in fixture.read_text():cmd.append('-parse-as-library')
                cmd.extend([copied,'-o',binary])
                if run('compile-'+rel,cmd,0)==0:tests.append((rel,binary,args))
    silent=temp/'silent.wav'
    with wave.open(str(silent),'wb') as w:
        w.setnchannels(1);w.setsampwidth(2);w.setframerate(32000);w.writeframes(b'\0\0'*6400)
    for round_ in range(1,a.rounds+1):
        if a.mode!='standalone':
            all_scripts=scripts+(['HistoryWindow/run.sh'] if (root/'Tests/HistoryWindow/run.sh').exists() else [])
            for rel in all_scripts:
                path=root/'Tests'/rel
                if path.exists() and (not a.only or rel in a.only):run(rel,['python3' if path.suffix=='.py' else ('/bin/zsh' if path.read_text().startswith('#!/bin/zsh') else '/bin/bash'),path],round_,timeout=360)
        if a.mode!='scripts':
            for rel,binary,args in tests:
                with tempfile.TemporaryDirectory(prefix='virtualchat-fixture-', dir=logs if rel=='WorkMode/Smoke.swift' else None) as f:
                    f=P(f).resolve()
                    if rel=='WorkEditorIntegration/Smoke.swift':shutil.copy2(helper,f/'helper')
                    mapping={'fixture':f,'helper':helper,'resources':root/'Resources','monaco':root/'Resources/MonacoOffline','kits':P.home()/'VirtualChatVoice/companion-app/build','wav':silent}
                    run(rel,[binary,*[mapping[i] for i in args]],round_,timeout=240)
            if (root/'Sources/ResourceGovernor.swift').exists():
                b=temp/'resource-governor'
                if round_==1:run('compile-ResourceGovernor',['xcrun','swiftc','-swift-version','5','-parse-as-library',root/'Sources/ResourceGovernor.swift',root/'Tests/ResourceGovernor/Smoke.swift','-o',b],0)
                if b.exists():run('ResourceGovernor', [b], round_)
print(json.dumps({'passes':sum(x['exit']==0 for x in results),'fails':sum(x['exit']!=0 for x in results)},indent=2),flush=True)
raise SystemExit(any(x['exit'] for x in results))
