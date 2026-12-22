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
    if path not in ('Spector.app','SpectorTests.xctest'):
        assert (root/path).exists(),f'Missing project reference {path}'
for swift in root.glob('Spector/**/*.swift'):
    rel=swift.relative_to(root).as_posix(); assert rel in project, f'Unlinked source {rel}'
for swift in root.glob('SpectorTests/**/*.swift'):
    rel=swift.relative_to(root).as_posix(); assert rel in project,f'Unlinked test {rel}'
scheme=ET.parse(root/'Spector.xcodeproj/xcshareddata/xcschemes/Spector.xcscheme')
assert all(n.attrib['BlueprintIdentifier'] in ids for n in scheme.iter('BuildableReference'))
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
assert 'MARKETING_VERSION = "0.2.0"' in project and 'CURRENT_PROJECT_VERSION = "2"' in project
assert 'SpectorRootView(store: trip, location: location)' in (root/'Spector/App/SpectorApp.swift').read_text()
assert 'ProgressiveMapBlur()' in (root/'Spector/Features/RideHomeView.swift').read_text()

privacy=plistlib.loads((resources/'PrivacyInfo.xcprivacy').read_bytes()); assert privacy['NSPrivacyTracking'] is False
rows=[line.split('\t') for line in (root/'scripts/localizations.tsv').read_text().splitlines() if line]
keys={x[0] for x in rows}; assert len(keys)==len(rows)
for n,lang in enumerate(('en','ru','ar'),1):
    path=resources/f'{lang}.lproj/Localizable.strings'; text=path.read_text(); found=dict(re.findall(r'^"([^"\n]+)" = "(.*)";$',text,re.M)); assert set(found)==keys,(lang,keys-set(found))
    assert all(found[r[0]]==r[n] for r in rows),lang
# Carefully limit matching to localization families to avoid SF Symbols/product IDs.
pattern=re.compile(r'"((?:common|map|panel|address|location|fare|route|payment|preferences|preference|order|ride\.phase|safety|profile|appearance|language|history|privacy|support|backend|demo|error)\.[A-Za-z][\w.]*)"')
ignore={'map.layers.3d','location.fill','location.circle.fill','fare.','address.','fare.standard','fare.comfort','fare.business','preference.','ride.phase.','appearance.','ride.map','ride.book'}
missing=set()
for path in root.glob('Spector/**/*.swift'):
    for k in pattern.findall(path.read_text()):
        if k not in keys and k not in ignore: missing.add(k)
assert not missing,f'Missing or ambiguous localization keys: {missing}'
# No credential-bearing production API, no forced unwrap in native client.
for path in root.glob('Spector/**/*.swift'):
    text=path.read_text()
    assert 'try!' not in text and 'fatalError(' not in text, path
    assert not re.search(r'\b(?:sk_live_|pk_live_|ghp_)[A-Za-z0-9]{12,}',text),path
print(f'PASS: {len(ids)} Xcode references, {len(list(root.glob("Spector/**/*.swift")))} linked Swift source files, {len(keys)} localization keys × 3, asset catalog, icon dimensions, privacy manifest, scheme, credential checks.')
print('LIMITATION: This does not compile or execute Swift; run xcodebuild test on macOS.')
