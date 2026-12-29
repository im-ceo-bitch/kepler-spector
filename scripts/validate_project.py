#!/usr/bin/env python3
"""Structural verification only; requires no Apple SDK. Never claims compilation."""
from pathlib import Path
import json, re, plistlib, struct, hashlib, xml.etree.ElementTree as ET
root=Path(__file__).resolve().parents[1]
project=(root/'Spector.xcodeproj/project.pbxproj').read_text()
# Every referenced 24-character PBX object has one and only one definition.
ids=re.findall(r'^\s+([0-9A-F]{24}) = \{isa =',project,re.M)
assert len(ids)==len(set(ids)) and len(ids)>30
refs=set(re.findall(r'\b[0-9A-F]{24}\b',project))
assert refs==set(ids),f'Unresolved PBX identifiers: {refs-set(ids)}'
for path in re.findall(r'path = "(Spector[^\"]+)";',project):
    if path not in ('Spector.app','SpectorTests.xctest','SpectorUITests.xctest','SpectorRideWidget.appex'):
        assert (root/path).exists(),f'Missing project reference {path}'
for swift in root.glob('Spector/**/*.swift'):
    rel=swift.relative_to(root).as_posix(); assert rel in project, f'Unlinked source {rel}'
for swift in root.glob('SpectorTests/**/*.swift'):
    rel=swift.relative_to(root).as_posix(); assert rel in project,f'Unlinked test {rel}'
for swift in root.glob('SpectorUITests/**/*.swift'):
    assert swift.relative_to(root).as_posix() in project, f'Unlinked UI test {swift}'
for scheme_path in (root/'Spector.xcodeproj/xcshareddata/xcschemes').glob('*.xcscheme'):
    scheme=ET.parse(scheme_path)
    assert all(n.attrib['BlueprintIdentifier'] in ids for n in scheme.iter('BuildableReference'))
def obj(name):
    key=hashlib.sha256(name.encode()).hexdigest()[:24].upper()
    return key,next(line for line in project.splitlines() if line.strip().startswith(key+' = '))
def edge(parent,child,expected=True):
    assert (obj(child)[0] in obj(parent)[1]) == expected,(parent,child,expected)
for target in ['app','widget']:
    edge('target:'+target,'phase:'+target+':sources')
    edge('target:'+target,'phase:'+target+':resources')
    edge('phase:'+target+':sources','build:'+target+':attributes')
    edge('build:'+target+':attributes','file:RideActivityAttributes.swift')
    for cfg in ('Debug','Release'):
        settings=obj('cfg:'+target+':'+cfg)[1]
        assert 'MARKETING_VERSION = "0.9.0"' in settings and 'CURRENT_PROJECT_VERSION = "6"' in settings
        if target=='widget':
            assert 'APPLICATION_EXTENSION_API_ONLY = "YES"' in settings
            assert 'app.spector.passenger.RideActivity' in settings
for swift in root.glob('SpectorRideWidget/*.swift'):
    ref='build:widget:'+swift.relative_to(root).as_posix()
    edge('phase:widget:sources',ref)
    edge('phase:app:sources',ref,False)
edge('target:app','phase:app:maps')
edge('target:widget','phase:app:maps',False)
stager=obj('phase:app:maps')[1]
for name in ('SpectorAtlas','SpectorRouting'):
    assert '$(SRCROOT)/Spector/Resources/'+name in stager
    assert '$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/'+name in stager
    assert not any('isa = PBXBuildFile;' in line and obj('file:'+name)[0] in line for line in project.splitlines())
assert 'stage_maps11.py' in stager and 'road_pack11.py' in stager
for direction, assets in (
    ('Inputs', ('SpectorAtlas/uz-tashkent/map.mbtiles', 'SpectorRouting/sa-riyadh-ruh.sgr')),
    ('Outputs', ('SpectorAtlas/uz-tashkent/map.sdz', 'SpectorRouting/sa-riyadh-ruh.sgrz')),
):
    filename=f'Spector.xcodeproj/MapStaging{direction}.xcfilelist'
    assert '$(SRCROOT)/'+filename in stager
    staged_paths=(root/filename).read_text().splitlines()
    assert all(any(line.endswith('/'+asset) for line in staged_paths) for asset in assets)
assert project.count('$(inherited) SPECTOR_COMPACT_ASSETS') == 2
assert 'SpectorRoadUnpack.h' in (root/'Spector/Features/DriveBridge.h').read_text()
for name in ('stage_maps11.py','road_pack11.py'): assert (root/'scripts'/name).is_file()
# Local DB files are Xcode resources, not localization keys. Check every byte
# before packaging and reject extra hidden payloads or a different map release.
atlas=root/'Spector/Resources/SpectorAtlas'
sums=atlas/'SHA256SUMS'
assert sums.is_file() and not sums.is_symlink()
members={}
for line in sums.read_text().splitlines():
    sha,name=line.split('  ',1)
    assert re.fullmatch(r'[0-9a-f]{64}',sha) and name not in members
    path=atlas/name
    assert path.resolve().is_relative_to(atlas.resolve()) and path.is_file() and not path.is_symlink(), name
    with path.open('rb') as stream:
        digest=hashlib.sha256()
        for chunk in iter(lambda:stream.read(1024*1024),b''):
            digest.update(chunk)
    assert digest.hexdigest()==sha, name
    members[name]=sha
assert set(members)=={f.relative_to(atlas).as_posix() for f in atlas.rglob('*') if f.is_file() and f!=sums and f.name!='.DS_Store'}
catalog=json.loads((atlas/'atlas.json').read_text())
assert catalog['schema']==1 and len(catalog['regions'])==3
assert {region['id'] for region in catalog['regions']}=={'uz-tashkent','sa-riyadh-ruh','sa-national'}
for region in catalog['regions']:
    assert region['mbtiles_sha256']==members[region['id']+'/map.mbtiles']
    for code in region['locales']:
        for suffix in ('','-dark'):
            assert f"{region['id']}/style-{code}{suffix}.json" in members
print(f'PASS: verified {len(members)} immutable Spector atlas resources in the app target.')
# MAPS-07/08. The field archive can never be part of the navigation bundle.
edge('phase:app:resources','build:navigation')
edge('build:navigation','file:SpectorNavigation')
edge('phase:widget:resources','build:navigation',False)
# Offline point-to-point planning belongs solely to the passenger app.
# Graphs enter via the lossless app-only stage, verified above.
routing=root/'Spector/Resources/SpectorRouting'
cities={r['id']:r for r in json.loads((root/'Spector/Resources/SpectorAtlas/atlas.json').read_text())['regions'] if r.get('graph_sha256')}
assert set(cities)=={'uz-tashkent','sa-riyadh-ruh'}
assert {f.name for f in routing.iterdir() if f.name!='.DS_Store'}=={'SHA256SUMS',*(city+'.sgr' for city in cities)}
assert all(f.is_file() and not f.is_symlink() for f in routing.iterdir())
route_hashes=[]
for city,row in sorted(cities.items()):
    graph=(routing/(city+'.sgr')).read_bytes()
    assert 128<len(graph)<90*1024*1024 and graph[:8]==b'SPCTRT01'
    assert graph[8:40].hex()==row['graph_sha256'] and graph[40:72].hex()==row['archive_sha256']
    assert graph[72:88].rstrip(bytes(1)).decode()==city
    digest=hashlib.sha256(graph).hexdigest()
    assert f'"{city}": "{digest}"' in (root/'Spector/Core/AtlasRouting.swift').read_text()
    route_hashes.append(digest+'  '+city+'.sgr')
assert (routing/'SHA256SUMS').read_text().splitlines()==route_hashes
del graph
print('PASS: two offline route graphs bound to the app, city releases, and pinned digests.')
edge('phase:app:resources','build:drive')
edge('phase:widget:resources','build:drive',False)
edge('build:drive','file:DrivePacked')
assert 'path = "Spector/Resources/SpectorDrive"' not in project
from pack_drive11 import check as checked_drive, inputs as drive_inputs
checked_drive(drive_inputs(), root/'Spector/Resources/DrivePacked', pins=True)
edge('phase:app:sources','build:driveShader')
edge('phase:widget:sources','build:driveShader',False)
edge('build:driveShader','file:SpectorDrive.metal')
drive_demo = root/'Spector.xcodeproj/xcshareddata/xcschemes/SpectorDriveDemo.xcscheme'
launch=ET.parse(drive_demo).getroot().find('LaunchAction')
assert launch is not None and launch.attrib['buildConfiguration']=='Debug'
assert [a.get('argument') for a in launch.iter('CommandLineArgument') if a.get('isEnabled')=='YES']==['-isolatedUITest']
for name in ('Spector','SpectorVisualQA'):
    xml=(drive_demo.parent/(name+'.xcscheme')).read_text()
    assert '-isolatedUITest' not in xml
entry=(root/'Spector/App/SpectorApp.swift').read_text()
assert any('"-isolatedUITest"' in block and 'DemoRideService()' in block for block in re.findall(r'#if DEBUG(.*?)#endif',entry,re.S))
for swift in (root/'Spector/Features').glob('*Drive*.swift'):
    ref='build:'+swift.relative_to(root).as_posix()
    edge('phase:app:sources',ref)
    edge('phase:widget:sources',ref,False)
for suite,directory in [('tests','SpectorTests'),('ui','SpectorUITests')]:
    for swift in (root/directory).glob('*Drive*Tests.swift'):
        ref='build:'+swift.relative_to(root).as_posix()
        edge('phase:'+suite+':sources',ref)
        edge('phase:app:sources',ref,False)
assert (root/'Spector/Features/SpectorDrive.metal').read_bytes()==(root/'scripts/spector-drive/SpectorDrive.metal').read_bytes()
print('PASS: separate Debug demo, target membership, shader source consistency.')
drive=root/'Spector/Resources/SpectorDrive'
import sys
sys.path.insert(0, str(root/'scripts/spector-drive'))
from asset_layout import unpack as drive_unpack
sys.path.pop(0)
edge('phase:app:sources','build:driveAudio')
edge('phase:widget:sources','build:driveAudio',False)
edge('build:driveAudio','file:DriveAudio.c')
assert project.count('SWIFT_OBJC_BRIDGING_HEADER = "Spector/Features/DriveBridge.h"') == 2
drive_hashes=(drive/'SHA256SUMS').read_text().splitlines()
expected={'car.bin','road.bin','canyon.bin','oasis.bin','noise.rgba','shade.rg','logo.rgba','sign.rgba','reflection.rgba','stone.rgba','horn.wav','comfort.sdb','fleet.sdf','traffic.bin','canyon.runs','road.runs','oasis.runs'}
assert len(drive_hashes)==len(expected)
assert {p.name for p in drive.iterdir() if p.name!='.DS_Store'}==expected|{'SHA256SUMS'}
assert all(p.is_file() and not p.is_symlink() for p in drive.iterdir())
for row in drive_hashes:
    digest,name=row.split('  ')
    expected.remove(name)
    data=(drive/name).read_bytes()
    assert hashlib.sha256(data).hexdigest()==digest,name
    if name.endswith('.bin') and name!='traffic.bin':
        data=drive_unpack(name,data)
    if name=='fleet.sdf':
        assert data[:4]==b'SDF1'
        end=28
        for slot in range(3):
            vertices,indices=struct.unpack_from('<II',data,4+8*slot)
            assert vertices>=3 and indices>0 and indices%3==0
            assert 8+48*vertices+4*indices<=32*1024*1024
            end+=18*vertices+4*indices
        assert len(data)==end
    if name in ('noise.rgba','stone.rgba'):
        assert len(data)==640*640*4
    if name=='comfort.sdb':
        assert len(data)==245252 and data[:4]==b'SD01'
    if name=='shade.rg':
        assert len(data)==1024*8192
    if name=='traffic.bin':
        pos=0
        for idx in range(8):
            v,i=struct.unpack_from('<II',data,pos)
            assert v>0 and i>0 and i%3==0
            pos+=8+48*v
            assert max(n[0] for n in struct.iter_unpack('<I',data[pos:pos+4*i]))<v
            pos+=4*i
        assert len(data)==pos
    if name.endswith('.bin') and name!='traffic.bin':
        v,i=struct.unpack_from('<II',data)
        assert i%3==0 and v>0 and i>0 and len(data)==8+v*48+i*4
        assert max(j[0] for j in struct.iter_unpack('<I',data[8+v*48:]))<v
        if name!='car.bin':
            sections=(drive/(name[:-4]+'.runs')).read_bytes()
            assert len(sections)==4+12*struct.unpack_from('<I',sections)[0]
            runs=list(struct.iter_unpack('<ffI',sections[4:]))
            assert 0<len(runs)<=128 and sum(run[2] for run in runs)==i
            assert all(lo<=hi and count>0 and count%3==0 for lo,hi,count in runs)
assert not expected
assert (drive/'reflection.rgba').stat().st_size==512*4096*4
print('PASS: drive resource hashes, mesh indices and Metal source membership.')
nav=root/'Spector/Resources/SpectorNavigation'
assert {f.name for f in nav.iterdir() if f.name!='.DS_Store'}=={'SHA256SUMS','scenarios.json'}
assert all(f.is_file() and not f.is_symlink() for f in nav.iterdir())
payload=(nav/'scenarios.json').read_bytes()
assert 0 < len(payload) <= 16_777_216
assert (nav/'SHA256SUMS').read_text()==hashlib.sha256(payload).hexdigest()+'  scenarios.json\n'
package=json.loads(payload)
assert package['schema']==1 and len(package['scenarios'])==6
pilots={r['id']:r['graph_sha256'] for r in catalog['regions'] if r['id']!='sa-national'}
assert {(s['region'],s['id']) for s in package['scenarios']}=={(region,kind) for region in pilots for kind in ('city','airport','detour')}
for trip in package['scenarios']:
    assert trip['graph_sha256']==pilots[trip['region']]
    assert trip['frames'][-1]['state']=='arrived' and trip['frames'][0]['route']==0
    assert bool([f for f in trip['frames'] if f['state']=='rerouted'])==(trip['id']=='detour')
    for plan in trip['routes']:
        assert plan['time_model']=='static'
        assert not plan['pickup']['stopping_verified'] and not plan['dropoff']['stopping_verified']
    for frame in trip['frames']:
        assert 0<=frame['route']<len(trip['routes'])
        assert not frame['cue'] or frame['state']=='tracking' and frame['matched'] is not None
print('PASS: six bundled Rust simulations, graph pins, restricted guidance and application-only resources.')
edge('phase:widget:resources','build:widget:strings')
edge('phase:widget:resources','build:widget:assets')
edge('build:widget:strings','variant:Localizable.strings')
edge('target:app','widget-dependency')
edge('widget-dependency','target:widget')
edge('target:app','phase:embed-widget')
edge('phase:embed-widget','build:embed-widget')
edge('build:embed-widget','file:SpectorRideWidget.appex')
assert 'dstSubfolderSpec = 13' in obj('phase:embed-widget')[1]
info=plistlib.loads((root/'Spector/Resources/Spector-Info.plist').read_bytes())
assert info['NSSupportsLiveActivities'] and 'spector' in info['CFBundleURLTypes'][0]['CFBundleURLSchemes']
widget_info=plistlib.loads((root/'SpectorRideWidget/Info.plist').read_bytes())
assert widget_info['NSExtension']['NSExtensionPointIdentifier']=='com.apple.widgetkit-extension'
for catalog in (root/'SpectorRideWidget/Assets.xcassets').rglob('Contents.json'):
    for item in json.loads(catalog.read_text()).get('images',[]):
        assert (catalog.parent/item['filename']).stat().st_size>0
widget=(root/'SpectorRideWidget/SpectorRideWidget.swift').read_text()
assert all(t in widget for t in ('ActivityConfiguration(', 'compactLeading:', 'compactTrailing:', 'minimal:', 'DynamicIslandExpandedRegion(', 'context.isStale'))
assert 'driverName' not in widget and 'plate:' not in widget and 'rideURL' in widget
resources=root/'Spector/Resources'
for catalog in (resources/'Assets.xcassets').rglob('Contents.json'):
    data=json.loads(catalog.read_text()); assert data['info']['version']==1
    for im in data.get('images',[]):
        if 'filename' in im: assert (catalog.parent/im['filename']).stat().st_size>0
icon=(resources/'Assets.xcassets/AppIcon.appiconset/AppIcon.png').read_bytes()
assert icon[:8]==b'\x89PNG\r\n\x1a\n' and struct.unpack('>II',icon[16:24])==(1024,1024)
assert icon[25] in (0,2), 'App icon should not have alpha'
# Block 02 artwork must be proper, tightly cropped transparent PNG assets.
for kind,filename,size in [
    ('SpectorSplashMarkLight','mark.png',(760,800)),
    ('SpectorSplashMarkDark','mark.png',(760,800)),
    ('SpectorWordmarkLight','wordmark.png',(1640,244)),
    ('SpectorWordmarkDark','wordmark.png',(1640,244))
]:
    data=(resources/'Assets.xcassets'/f'{kind}.imageset'/filename).read_bytes()
    assert data[:8]==b'\x89PNG\r\n\x1a\n', kind
    assert struct.unpack('>II',data[16:24])==size, kind
    assert data[25]==6, f'{kind} must be RGBA'
for name in ['SpectorMark','SpectorMarkDark']:
    assert (resources/'Assets.xcassets'/f'{name}.imageset/mark.png').stat().st_size>0
for name in ['03-white-wordmark.png','04-black-wordmark.png']:
    assert (root/'docs/brand-sources'/name).stat().st_size>0
assert 'MARKETING_VERSION = "0.9.0"' in project and 'CURRENT_PROJECT_VERSION = "6"' in project
assert 'SpectorRootView(store: trip, location: location)' in (root/'Spector/App/SpectorApp.swift').read_text()
assert 'ProgressiveMapBlur()' in (root/'Spector/Features/RideHomeView.swift').read_text()
native=(root/'Spector/Design/NativeRidePresentation.swift').read_text()
assert '.presentationDetents(RidePanelPosition.detents' in native
assert '.presentationBackground(Color.spectorSurface)' in native
assert '.presentationBackgroundInteraction(.enabled(upThrough:' in native
assert '.presentationContentInteraction(.resizes)' in native
assert '.interactiveDismissDisabled(true)' in native
assert 'DragGesture' not in (root/'Spector/Features/RidePanel.swift').read_text()
assert 'panelExpanded' not in (root/'Spector/Core/TripStore.swift').read_text()
home=(root/'Spector/Features/RideHomeView.swift').read_text()
assert 'ConnectedPassengerMap(' in home and 'NativeRidePresentation(' in home
for path in root.glob('Spector/**/*.swift'):
    src = path.read_text()
    assert not re.search(r'import GoogleMaps|\bGMSMapView|comgooglemaps:|maps\.google\.',src),path
    if path == root/'Spector/Features/AppleRideMap.swift':
        assert 'MKMapView(frame:' in src and 'SpectorRoadGeometry.accepts(points)' in src
        assert not any(token in src for token in ['MKDirections','MKLocalSearch','TripStore','CLLocationManager','openURL','showsUserLocation','PassengerConnection'])
    elif path != root/'Spector/Features/AppleMapPreview.swift':
        assert not re.search(r'import MapKit|\b(?:MKMapView|MKDirections|MKLocalSearch|MapReader|Map)\s*\(',src),path
    else:
        assert 'import MapKit' in src and 'MapPolyline(route.polyline)' in src
        assert 'MapPolyline(coordinates:' not in src and 'MapPolyline(points:' not in src
        assert 'case let .directions(start?, end)' in src
        assert not any(t in src for t in ['TripStore','SpectorPinMonitor','CLLocationManager','UserAnnotation','UserDefaults','@EnvironmentObject'])
    if 'AppleRideMap(' in src:
        assert path.name in ('SpectorNativeMap.swift','PassengerWelcome.swift') and 'provider == .apple' in src
    if 'AppleMapPreview(' in src:
        assert path == root/'Spector/Features/MapHandoffButton.swift',path
edge('phase:app:resources','build:vision')
edge('phase:widget:resources','build:vision',False)
edge('build:vision','file:SpectorVision')
vision=root/'Spector/Resources/SpectorVision'
display=json.loads((vision/'display.json').read_bytes())
assert display['base_atlas_sha256']==members['atlas.json']
assert hashlib.sha256((vision/'display.json').read_bytes()).hexdigest() in (root/'Spector/Core/AtlasCatalog.swift').read_text()
assert len(display['files'])==28
for path,digest in display['files'].items():
    assert hashlib.sha256((vision/path).read_bytes()).hexdigest()==digest
detail=vision/'extension'
manifest=(detail/'extension.json').read_bytes()
assert hashlib.sha256(manifest).hexdigest() in (root/'Spector/Core/AtlasCatalog.swift').read_text()
extension=json.loads(manifest)
assert extension['schema']=='spector.maps.extension.v1'
assert extension['display_sha256']==hashlib.sha256((vision/'display.json').read_bytes()).hexdigest()
assert extension['catalog_sha256'] in (root/'Spector/Core/AtlasCatalog.swift').read_text()
assert extension['regions']=={key:key+'.json' for key in ['sa-riyadh-ruh','uz-tashkent']}
assert set(extension['files'])==set(extension['regions'].values())|{
    'icons/sprite.json','icons/sprite.png','icons/sprite@2x.json','icons/sprite@2x.png'}
for path,digest in extension['files'].items():
    assert not (detail/path).is_symlink() and hashlib.sha256((detail/path).read_bytes()).hexdigest()==digest
allowed=set(display['files'])|{'display.json','extension/extension.json'}|{'extension/'+p for p in extension['files']}
for city in ("sa-riyadh-ruh","uz-tashkent"):
    filename = "road-labels/" + city + ".json"
    labels = (vision/filename).read_bytes()
    assert hashlib.sha256(labels).hexdigest() in (root/"Spector/Core/AtlasRoadLabels.swift").read_text()
    assert json.loads(labels)["graph_sha256"] == cities[city]["graph_sha256"]
    allowed.add(filename)
    filename = "motorcar/" + city + ".json"
    rules = (vision/filename).read_bytes()
    assert not (vision/filename).is_symlink()
    assert hashlib.sha256(rules).hexdigest() in (root/"Spector/Core/AtlasMotorcarPolicy.swift").read_text()
    assert json.loads(rules)["graph_sha256"] == cities[city]["graph_sha256"]
    assert json.loads(rules)["archive_sha256"] == cities[city]["archive_sha256"]
    allowed.add(filename)
assert {p.relative_to(vision).as_posix() for p in vision.rglob('*') if p.is_file() and p.name!='.DS_Store'}==allowed
edge('phase:app:resources','build:places')
edge('build:places','file:SpectorPlaces')
edge('phase:widget:resources','build:places',False)
places = resources/'SpectorPlaces'
assert {f.name for f in places.iterdir() if f.name != '.DS_Store'} == {'footprints.json'}
assert not (places/'footprints.json').is_symlink()
hints = (places/'footprints.json').read_bytes()
assert hashlib.sha256(hints).hexdigest() in (root/'Spector/Core/AtlasCards.swift').read_text()
links = json.loads(hints)
assert links['schema'] == 1 and links['atlas'] == members['atlas.json']
assert set(links['regions']) == set(cities)
for region, area in links['regions'].items():
    assert area['archive'] == cities[region]['archive_sha256']
    children = [child for group in area['groups'].values() for child in group]
    assert len(set(children)) == len(children) and not set(children).intersection(area['groups'])
print('PASS: place links and release hashes, main target only.')
print('PASS: 28 Vision styles, verified display and city extension. Apple Maps is isolated from the main renderer.')
design=(root/'Spector/Design/DesignSystem.swift').read_text()
assert '#available(iOS 26.0, *)' in design and '.glassEffect(.regular.interactive(), in: Circle())' in design
for source in ['HomePanel.swift','RidePanel.swift','ActiveRidePanel.swift','BookingReviewView.swift','BookingOptions.swift']:
    assert 'glassEffect' not in (root/'Spector/Features'/source).read_text()
settings=(root/'Spector/Features/ProfileView.swift').read_text()
assert 'SettingsCanvas {' in settings and 'NavigationStack(path:' in settings
assert '.searchable(text:' in settings and 'PhotosPicker(' in settings
assert 'SettingsNotice.current' in settings and 'notices.count' in settings


privacy=plistlib.loads((resources/'PrivacyInfo.xcprivacy').read_bytes()); assert privacy['NSPrivacyTracking'] is False
rows=[line.split('\t') for line in (root/'scripts/localizations.tsv').read_text().splitlines() if line]
keys={x[0] for x in rows}; assert len(keys)==len(rows)
# Optional regional storage stays in the application target. Never ship the stand.
for name in ('Core/AtlasOfflineVault', 'Core/AtlasOfflineModel', 'Core/AtlasPackPolicy',
             'Core/AtlasPackArchive', 'Core/AtlasPackClient', 'Features/AtlasOfflineView'):
    ref='build:Spector/'+name+'.swift'
    edge('phase:app:sources',ref)
    edge('phase:widget:sources',ref,False)
for cfg in ('Debug','Release'):
    assert '$(inherited) -lz' in obj('cfg:app:'+cfg)[1]
reasons={item['NSPrivacyAccessedAPIType']:set(item['NSPrivacyAccessedAPITypeReasons']) for item in privacy['NSPrivacyAccessedAPITypes']}
assert {'E174.1','85F4.1'} <= reasons['NSPrivacyAccessedAPICategoryDiskSpace']
assert {'C617.1','3B52.1'} <= reasons['NSPrivacyAccessedAPICategoryFileTimestamp']
assert not (resources/'SpectorVision/stand.json').exists()
assert not list(resources.rglob('offline.zip'))
offline={row[0] for row in rows if row[0].startswith('offline.')}
for key,*translations in rows:
    if key in offline:
        assert len(translations)==3 and all(t and t!=key for t in translations)
        assert len({tuple(sorted(re.findall(r'\{\w+\}',t))) for t in translations})==1, key
for symbol in ['offline.source','offline.title','offline.explore','offline.saved','offline.import','offline.remove',
               'offline.error.catalog','offline.error.integrity','offline.error.storage','offline.error.network',
               'offline.error.list','offline.error.space']:
    assert symbol in offline,symbol
print('PASS: offline map components, privacy entries and', len(offline), 'localized strings.')
for n,lang in enumerate(('en','ru','ar'),1):
    path=resources/f'{lang}.lproj/Localizable.strings'; text=path.read_text(); found=dict(re.findall(r'^"([^"\n]+)" = "(.*)";$',text,re.M)); assert set(found)==keys,(lang,keys-set(found))
    assert all(found[r[0]]==r[n] for r in rows),lang
# Explicit Swift fallback must exactly mirror the native resources, not silently drift.
fallback=(root/'Spector/Core/SpectorCopy.swift').read_text()
for n,lang in enumerate(('en','ru','ar'),1):
    entries=re.search(r'        "'+lang+r'": \[\n(.*?)\n        \],',fallback,re.S)
    assert entries,lang
    pairs={}
    for line in entries.group(1).splitlines():
        key,value=line.strip().removesuffix(',').split(': ',1)
        pairs[json.loads(key)]=json.loads(value)
    assert pairs=={r[0]:r[n] for r in rows},f'Explicit catalog drift: {lang}'
assert 'SpectorCopy.text(key, language: language.rawValue)' in (root/'Spector/App/Preferences.swift').read_text()
assert 'SpectorDestructiveButton(title: "ride.cancel"' in (root/'Spector/Features/ActiveRidePanel.swift').read_text()
active=(root/'Spector/Features/ActiveRidePanel.swift').read_text()
assert active.count('SpectorDestructiveButton(title: "ride.cancel"') == 2
assert 'RideCancellationSheet(store: store, intent: intent)' in active
assert '.accessibilityIdentifier("active.confirmCancel")' in active
assert '.accessibilityIdentifier("active.keepRide")' in active
assert 'await store.cancel(intent)' in active
assert 'actionLabel(preferences.localized(' not in (root/'Spector/Features/ActiveRidePanel.swift').read_text()
assert 'case .compact:' in native and 'SpectorDesign.Radius.sheet' in native
assert all(f'{k}: CGFloat = {v}' in design for k,v in [('compact',28),('card',36),('hero',42),('primary',56)])

# Carefully limit matching to localization families to avoid SF Symbols/product IDs.
pattern=re.compile(r'"((?:home|plan|pin|activity|active|common|map|panel|address|location|fare|route|payment|preferences|preference|order|ride\.phase|safety|profile|settings|appearance|language|history|privacy|support|backend|demo|error|booking)\.[A-Za-z][\w.]*)"')
ignore={'map.fill','map.mbtiles','home.category.','map.layers.3d','location.fill','location.slash','location.circle.fill','fare.','address.','fare.standard','fare.comfort','fare.business','preference.','ride.phase.','appearance.','ride.map','ride.book','settings.root','settings.open','booking.panel','booking.destination','booking.reverse','booking.addStop','booking.fareDetails','booking.payment','booking.wishes','booking.search','booking.addressError','booking.reviewScreen','booking.submissionError','booking.confirm','booking.refreshOffer','booking.activeStatus','booking.checkoutAction'}
# These are identifiers passed through the shared taxi tool button.
ignore.update({'address.atlas.nearby','address.atlas.favorites'})
missing=set()
for path in root.glob('Spector/Features/*.swift'):
    for key in re.findall(r'"((?:near|favorites|passengerDiscovery)\.[a-zA-Z][\w.]*)"',path.read_text()):
        if key not in keys: missing.add(key)
for kind in ('all','coffee','food','hotel','fuel','pharmacy','worship','airport','shopping','health','transport','bank','park'):
    assert 'near.' + kind in keys
for name in ('AtlasSpelling','AtlasDiscovery','AtlasDiscoveryView','AtlasFavorites','AtlasFavoritesView','PassengerDiscovery'):
    assert '/' + name + '.swift' in project, name

for phase in ['searching','assigned','arrived','inProgress','completed','cancelled']:
    assert 'ride.phase.'+phase in keys
    if phase not in ('searching','cancelled'): assert 'active.next.'+phase in keys
for path in [*root.glob('Spector/**/*.swift'),*root.glob('SpectorRideWidget/*.swift')]:
    source=re.sub(r'\.accessibilityIdentifier\("[^"]*"\)','',path.read_text())
    # Only literal SF Symbols used in the icon parameter are exempt. Keep
    # checking location.* in titles, error messages and accessibility copy.
    source = re.sub(r'\b(?:systemImage|systemName):\s*"location\.north(?:\.line\.fill)?"', '', source)
    for k in pattern.findall(source):
        if k not in keys and k not in ignore: missing.add(k)
review=(root/'Spector/Features/BookingReviewView.swift').read_text()
store=(root/'Spector/Core/TripStore.swift').read_text()
assert 'let submitted = review' in review and 'store.confirmBooking(submitted)' in review and 'store.makeReview()' in home
assert 'guard reviewStatus(review) == .ready' in store
assert 'store.book()' not in ''.join(p.read_text() for p in root.glob('Spector/**/*.swift'))
for asset in ['SpectorStandard','SpectorComfortCard','SpectorBusinessCard','SpectorHomeAtlas','SpectorXL','SpectorElectric']:
    data=json.loads((resources/'Assets.xcassets'/f'{asset}.imageset/Contents.json').read_text())
    assert len(data['images'])==1 and (resources/'Assets.xcassets'/f'{asset}.imageset'/data['images'][0]['filename']).stat().st_size>1000
catalog=(root/'Spector/Features/HomePanel.swift').read_text()
assert 'HomePanel(' in home and 'onDismiss: applyChoice' in home
assert 'matchedTransitionSource(' in (root/'Spector/Design/HomeArtwork.swift').read_text()
assert 'HomeCardPressStyle()' in catalog and 'DragGesture(' not in catalog
assert 'home.navigator' in keys and 'home.card.navigator' in catalog and 'home.card.airport' in catalog
nav_asset=resources/'Assets.xcassets/SpectorNavigator.imageset'
nav_images=json.loads((nav_asset/'Contents.json').read_text())['images']
assert len(nav_images)==1 and nav_images[0]['idiom']=='universal'
nav_picture=nav_asset/nav_images[0]['filename']
assert nav_picture.parent==nav_asset and not nav_picture.is_symlink()
assert nav_picture.stat().st_size>1000 and nav_picture.read_bytes()[:3]==bytes((255,216,255))

assert 'HomeChoice' in store and 'TripDraft(destination: nil)' in store
assert 'home.home' in keys and 'home.work' in keys
for category in ['comfort','business','xl','airport','standard','electric']:
    assert 'home.category.' + category in keys
atlas=resources/'Assets.xcassets/SpectorHomeAtlas.imageset/art.png'
assert struct.unpack('>II',atlas.read_bytes()[16:24])==(1122,1402)
for model in ['HomeCatalog','TripPlan']:
    assert 'Spector/Core/'+model+'.swift' in project
for path in root.glob('Spector/**/*.swift'):
    for key in re.findall(r'"((?:nav|field)\.[a-zA-Z][\w.]*)"',path.read_text()):
        if not key.endswith('.') and key not in keys and key not in {'nav.scenario','nav.close','nav.state','field.launch','nav.launch'}:
            missing.add(key)
for trip in package['scenarios']:
    for frame in trip['frames']:
        assert 'nav.state.'+frame['state'] in keys
    for plan in trip['routes']:
        for event in plan['maneuvers']:
            assert 'nav.move.'+event['kind'] in keys
for lang in ('en','ru','ar'):
    assert 'NSLocationWhenInUseUsageDescription' in (resources/(lang+'.lproj')/'InfoPlist.strings').read_text()
assert 'UIBackgroundModes' not in info and 'NSLocationAlways' not in project
for name in ("AtlasRoadDetails","AtlasJourneyPanel","SpectorAtlasBrowser"):
    path=root/"Spector/Features"/(name+".swift")
    for k in re.findall(r'"(road\.[a-zA-Z]+)"',path.read_text()):
        if k != 'road.lanes':  # SF Symbol
            assert k in keys,(path,k)
for problem in ("tooClose","unavailable","outsideCoverage","noRoad","noRoute","budget","testFailed"):
    assert "journey.error."+problem in keys
preview=(root/"Spector/Core/AtlasMotorcarPreview.swift").read_text()
assert preview.startswith("#if DEBUG") and preview.strip().endswith("#endif")
assert not any(x in preview for x in ("/v1/mobile/", "PassengerConnection", "Authorization", "https://"))
assert "regional-motorcar-mapped-v2" in preview and "geometry_complete" in preview
guide=(root/"Spector/Features/AtlasGuideController.swift").read_text()
assert "requestWhenInUseAuthorization()" in guide and "stopUpdatingLocation()" in guide
assert not any(token in guide for token in ("requestAlwaysAuthorization", "URLSession", "PassengerConnection", "FieldRecorder"))
for path in (root/"Spector").glob("*/*.swift"):
    for key in re.findall(r'"(guide\.[a-zA-Z][\w.]*)"',path.read_text()):
        assert key.endswith(".") or key in keys,(path,key)
for state in "locating calculating tracking uncertain deviating recalculating arrived outside noRoad noRoute unavailable denied paused".split():
    assert "guide.state."+state in keys
for turn in "depart straight slight_left left sharp_left slight_right right sharp_right roundabout exit_roundabout arrive".split():
    assert "guide.turn."+turn in keys
for row in rows:
    if row[0].startswith("guide."):
        import string
        fields=[sorted(name for _, name, _, _ in string.Formatter().parse(t) if name) for t in row[1:]]
        assert fields[0]==fields[1]==fields[2],row
# External navigation is isolated from the Spector rendering and booking pipeline.
for path in root.glob('Spector/**/*.swift'):
    src = path.read_text()
    for key in re.findall(r'"((?:storage|handoff|passenger|guide)\.[a-zA-Z][\w.]*)"', re.sub(r'\.accessibilityIdentifier\("[^"]*"\)', '', src)):
        if key not in keys and not key.endswith('.') and key != 'passenger.json': missing.add(key)
    assert 'www.google.com' not in src.replace('host != "www.google.com"', ''),path
    if 'maps.apple.com' in src:
        assert path == root/'Spector/Core/MapHandoff.swift',path
prompt=(root/'Spector/Features/MapHandoffButton.swift').read_text()
assert 'openURL(link)' in prompt and 'Button(copy("handoff.preview"))' in prompt
assert '.sheet(item: $preview)' in prompt and 'preview = ApplePreviewRequest(snapshot: snapshot)' in prompt
assert '.mapHandoff($appleRequest)' in home and 'handoff: $appleRequest' in home
assert 'request.host = "maps.apple.com"' in (root/'Spector/Core/MapHandoff.swift').read_text()
assert 'atlas.unpack' in keys
# Product 10. Verify copy and the map disclosure are in the app target.
assert '/AtlasCoverageView.swift' in project
assert 'AtlasCoverageView(' in (root/'Spector/Features/SpectorAtlasBrowser.swift').read_text()
for path in (root/'Spector').rglob('*.swift'):
    source = re.sub(r'\.accessibilityIdentifier\("[^"]*"\)', '', path.read_text())
    for key in re.findall(r'"(coverage\.[a-zA-Z][\w.]*)"', source):
        if key not in keys: missing.add(key)
for code in ["en", "ar", "ru", "uz-Latn", "uz-Cyrl"]:
    assert "atlas.lang." + code in keys
for region_id in ["sa-national", "sa-riyadh-ruh", "uz-tashkent"]:
    assert "atlas." + region_id in keys
# Product 08. The anonymous regional feed belongs to opted-in Debug sessions.
for name in ("AtlasArrivalClock", "AtlasTraffic", "AtlasTrafficStore", "AtlasArrivalPreview", "SpectorTrafficOverlay"):
    assert "/" + name + ".swift" in project, name
for path in (root/'Spector').rglob('*.swift'):
    for key in re.findall(r'"((?:traffic|flowPaint)\.[A-Za-z][\w.]*)"', path.read_text()):
        if key not in keys and key not in ('traffic.bin',): missing.add(key)
for kind in ('flowing', 'slow', 'heavy', 'closed'):
    assert 'flowPaint.' + kind in keys
traffic_client = (root/'Spector/Core/AtlasTrafficStore.swift').read_text()
assert '#if DEBUG' in traffic_client.split('struct AtlasTrafficPreview')[0]
assert 'SPECTOR_TRAFFIC_ORIGIN' in traffic_client and 'PassengerNoRedirect()' in traffic_client
assert '.ephemeral' in traffic_client and 'httpShouldHandleCookies = false' in traffic_client
for forbidden in ('/v1/traffic/', 'Authorization', 'PassengerConnection', 'GeoPoint', 'UserDefaults'):
    assert forbidden not in traffic_client, forbidden
assert project.count('INFOPLIST_KEY_NSLocalNetworkUsageDescription') == 1
# Product 07. Check localized taxi copy separately from UI automation IDs.
for path in (root/'Spector').rglob('*.swift'):
    source = re.sub(r'\.accessibilityIdentifier\("taxi\.[^"]*"', '', path.read_text())
    for k in re.findall(r'"(taxi\.[a-zA-Z][\w.]*)"', source):
        if k not in keys: missing.add(k)
for name in ("AtlasTaxiTransfer", "AtlasTaxiReview"):
    assert "/" + name + ".swift" in project, name
assert 'store.applyTaxiTransfer(transfer)' in (root/'Spector/Features/AtlasTaxiReview.swift').read_text()
assert 'store.confirmBooking(' not in (root/'Spector/Features/AtlasTaxiReview.swift').read_text()
assert 'guard canRead, acceptsTaxiTransfer(transfer)' in store
assert not missing,f'Missing or ambiguous localization keys: {missing}'
# Stage 02: one explicit copy catalog in both app and Live Activity.
edge('phase:widget:sources','build:widget:copy')
edge('build:widget:copy','file:SpectorCopy.swift')
assert 'SpectorCopy.text(key, language: language)' in widget
address=(root/'Spector/Features/AddressSearchView.swift').read_text()
assert 'SpectorSurfaceCard {' in address and 'SpectorPlaceRow(' in address
assert 'address.query.clear' in address and 'address.search.status' in address
assert 'try Task.checkCancellation()' in address and 'guard key == searchKey, !committed' in address
assert '.init(input: trimmedQuery, fields: fields, scope: passengerScope, point: startPoint' in address
assert 'case .results(let key, let results, let correction) where key == searchKey' in address
assert 'scope.accepts(stop)' in address and 'scope.current(store.connection' in address
assert 'if let onPick { error = onPick(place) }' in address
assert 'searchFocused = false' in address and 'store.clearDestination()' in address
assert 'Capsule()' in catalog and 'SpectorSurfaceCard {' in catalog
# UI APIs should not rely on SwiftUI implicit lookup for Spector-managed keys.
native_ui=[*root.glob('Spector/Features/*.swift'),*root.glob('Spector/Design/*.swift'),*root.glob('SpectorRideWidget/*.swift')]
ui_calls=re.compile(r'(?<![\w])(?:Text|Button|Label|Section|ContentUnavailableView|navigationTitle|confirmationDialog|alert|TextField|Toggle|LabeledContent|Picker|DatePicker|GroupBox|accessibilityLabel|accessibilityHint|ProgressView|Annotation)\("([^"\n]+)"')
for path in native_ui:
    source=path.read_text()
    assert 'LocalizedStringKey' not in source and 'String(localized:' not in source, path
    raw=[key for key in ui_calls.findall(source) if key in keys]
    assert not raw,(path,raw)
    direct=re.findall(r'SpectorCopy\.text\("([^"\n]+)"\s*,',source)
    assert all(key in keys for key in direct),(path,direct)
for fare in ["standard","comfort","business","xl","electric","premium"]:
    assert "home.category."+fare in keys
assert 'SpectorCopy.text("home.category." + classID, language: code)' in widget
# Native UI runtime still requires Xcode; these shape calculations verify model
# constraints against known compact portrait scenarios.
from math import ceil
grid=(root/'Spector/Core/HomeCatalog.swift').read_text()
gap=float(re.search(r'static let gap: CGFloat = (\d+)',grid)[1])
inset=float(re.search(r'static let inset: CGFloat = (\d+)',grid)[1])
for w,h,header in [(375,380,144),(393,475,144),(402,487,153),(430,533,144)]:
    half=(w-2*inset-gap)/2
    height=ceil(min(half/1.04,max(half/1.64,(h-header-gap-6)/2)))
    bottom=header+2*height+gap
    assert bottom <= h <= bottom+gap,(w,h,bottom)

# No credential-bearing production API, no forced unwrap in native client.
for path in root.glob('Spector/**/*.swift'):
    text=path.read_text()
    assert 'try!' not in text and 'fatalError(' not in text, path
    assert not re.search(r'\b(?:sk_live_|pk_live_|ghp_)[A-Za-z0-9]{12,}',text),path
print(f'PASS: {len(ids)} Xcode references, {len(list(root.glob("Spector/**/*.swift")))} linked Swift source files, {len(keys)} localization keys × 3, asset catalog, icon dimensions, privacy manifest, scheme, credential checks.')
print('LIMITATION: This does not compile or execute Swift; run xcodebuild test on macOS.')

edge('project','package:maplibre')
edge('target:app','product:maplibre')
edge('phase:app:frameworks','build:maplibre')
edge('build:maplibre','product:maplibre')
assert 'exactVersion' in obj('package:maplibre')[1] and '6.31.0' in obj('package:maplibre')[1]
assert 'import MapLibre' in (root/'Spector/Features/SpectorNativeMap.swift').read_text()
