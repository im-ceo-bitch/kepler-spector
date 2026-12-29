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
        assert 'MARKETING_VERSION = "0.8.0"' in settings and 'CURRENT_PROJECT_VERSION = "8"' in settings
        if target=='widget':
            assert 'APPLICATION_EXTENSION_API_ONLY = "YES"' in settings
            assert 'app.spector.passenger.RideActivity' in settings
for swift in root.glob('SpectorRideWidget/*.swift'):
    ref='build:widget:'+swift.relative_to(root).as_posix()
    edge('phase:widget:sources',ref)
    edge('phase:app:sources',ref,False)
edge('phase:app:resources','build:atlas')
edge('build:atlas','file:SpectorAtlas')
edge('phase:widget:resources','build:atlas',False)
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
edge('phase:app:resources','build:routing')
edge('build:routing','file:SpectorRouting')
edge('phase:widget:resources','build:routing',False)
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
edge('build:drive','file:SpectorDrive')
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
assert 'MARKETING_VERSION = "0.8.0"' in project and 'CURRENT_PROJECT_VERSION = "8"' in project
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
assert home.count('Map(position:')==1 and 'NativeRidePresentation(' in home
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
ignore={'map.mbtiles','home.category.','map.layers.3d','location.fill','location.slash','location.circle.fill','fare.','address.','fare.standard','fare.comfort','fare.business','preference.','ride.phase.','appearance.','ride.map','ride.book','settings.root','settings.open','booking.panel','booking.destination','booking.reverse','booking.addStop','booking.fareDetails','booking.payment','booking.wishes','booking.search','booking.addressError','booking.reviewScreen','booking.submissionError','booking.confirm','booking.refreshOffer','booking.activeStatus','booking.checkoutAction'}
missing=set()
for phase in ['searching','assigned','arrived','inProgress','completed','cancelled']:
    assert 'ride.phase.'+phase in keys
    if phase not in ('searching','cancelled'): assert 'active.next.'+phase in keys
for path in [*root.glob('Spector/**/*.swift'),*root.glob('SpectorRideWidget/*.swift')]:
    source=re.sub(r'\.accessibilityIdentifier\("[^"]*"\)','',path.read_text())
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
assert not missing,f'Missing or ambiguous localization keys: {missing}'
# Stage 02: one explicit copy catalog in both app and Live Activity.
edge('phase:widget:sources','build:widget:copy')
edge('build:widget:copy','file:SpectorCopy.swift')
assert 'SpectorCopy.text(key, language: language)' in widget
address=(root/'Spector/Features/AddressSearchView.swift').read_text()
assert 'SpectorSurfaceCard {' in address and 'SpectorPlaceRow(' in address
assert 'address.query.clear' in address and 'address.search.status' in address
assert 'try Task.checkCancellation()' in address and 'guard trimmedQuery == input' in address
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
