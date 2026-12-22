#!/usr/bin/env python3
"""Deterministic Xcode project generator, no external dependency."""
from pathlib import Path
import hashlib, json
ROOT=Path(__file__).resolve().parents[1]
objs={}
def uid(name): return hashlib.sha256(name.encode()).hexdigest()[:24].upper()
def add(name,content):
 id=uid(name); assert id not in objs; objs[id]=content; return id
def q(x): return json.dumps(str(x),ensure_ascii=False)
def lst(ids):return '( '+', '.join(ids)+(' , ' if ids else '')+')'
def file(name,path,type,tree='"<group>"',explicit=False):
 return add('file:'+name,'{isa = PBXFileReference; '+('explicitFileType' if explicit else 'lastKnownFileType')+' = '+type+'; name = '+q(name)+'; path = '+q(path)+'; sourceTree = '+tree+'; }')
def build(name,ref): return add('build:'+name,'{isa = PBXBuildFile; fileRef = '+ref+'; }')
def group(name,children): return add('group:'+name,'{isa = PBXGroup; children = '+lst(children)+'; name = '+q(name)+'; sourceTree = "<group>"; }')
def phase(name,kind,files): return add('phase:'+name,'{isa = '+kind+'; buildActionMask = 2147483647; files = '+lst(files)+'; runOnlyForDeploymentPostprocessing = 0; }')
def cfg(name,settings):
 content='{isa = XCBuildConfiguration; buildSettings = { '+' '.join(k+' = '+q(v)+';' for k,v in settings.items())+' }; name = '+q(name.split(':')[-1])+'; }'
 return add('cfg:'+name,content)
def configs(name,debug,release):return add('configs:'+name,'{isa = XCConfigurationList; buildConfigurations = '+lst([cfg(name+':Debug',debug),cfg(name+':Release',release)])+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }')
appfiles=[];appbuild=[];testfiles=[];testbuild=[];groups=[]
for kind in ['App','Core','Design','Features']:
 refs=[]
 for p in sorted((ROOT/'Spector'/kind).glob('*.swift')):
  rel=p.relative_to(ROOT).as_posix();r=file(p.name,rel,'sourcecode.swift');refs.append(r);appbuild.append(build(rel,r))
 groups.append(group(kind,refs));appfiles.extend(refs)
for p in sorted((ROOT/'SpectorTests').glob('*.swift')):
 rel=p.relative_to(ROOT).as_posix();r=file(p.name,rel,'sourcecode.swift');testfiles.append(r);testbuild.append(build(rel,r))
asset=file('Assets.xcassets','Spector/Resources/Assets.xcassets','folder.assetcatalog')
privacy=file('PrivacyInfo.xcprivacy','Spector/Resources/PrivacyInfo.xcprivacy','text.xml')
resources=[asset,privacy];resbuild=[build('assets',asset),build('privacy',privacy)]
for name in ['Localizable.strings','InfoPlist.strings']:
 children=[file(f'{lang}:{name}',f'Spector/Resources/{lang}.lproj/{name}','text.plist.strings') for lang in ['en','ru','ar']]
 # Variant group child name must be the language identifier.
 for lang,r in zip(['en','ru','ar'],children): objs[r]=objs[r].replace(q(f'{lang}:{name}'),q(lang))
 variant=add('variant:'+name,'{isa = PBXVariantGroup; children = '+lst(children)+'; name = '+q(name)+'; sourceTree = "<group>"; }')
 resources.append(variant);resbuild.append(build(name,variant))
resgroup=group('Resources',resources);appgroup=group('Spector',groups+[resgroup]);testgroup=group('SpectorTests',testfiles)
app_product=file('Spector.app','Spector.app','wrapper.application','BUILT_PRODUCTS_DIR',True)
test_product=file('SpectorTests.xctest','SpectorTests.xctest','wrapper.cfbundle','BUILT_PRODUCTS_DIR',True)
products=group('Products',[app_product,test_product]);main=group('Main',[appgroup,testgroup,products])
project_id=uid('project');app_id=uid('target:app');test_id=uid('target:tests')
base={'ALWAYS_SEARCH_USER_PATHS':'NO','CLANG_ENABLE_MODULES':'YES','SDKROOT':'iphoneos','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SWIFT_VERSION':'5.0','GCC_C_LANGUAGE_STANDARD':'gnu17','ENABLE_USER_SCRIPT_SANDBOXING':'YES','COMPILER_INDEX_STORE_ENABLE':'YES'}
project_config=configs('project',base|{'DEBUG_INFORMATION_FORMAT':'dwarf','ENABLE_TESTABILITY':'YES','SWIFT_OPTIMIZATION_LEVEL':'-Onone','SWIFT_ACTIVE_COMPILATION_CONDITIONS':'DEBUG'},base|{'DEBUG_INFORMATION_FORMAT':'dwarf-with-dsym','SWIFT_COMPILATION_MODE':'wholemodule','SWIFT_OPTIMIZATION_LEVEL':'-O','VALIDATE_PRODUCT':'YES'})
app_settings={'ASSETCATALOG_COMPILER_APPICON_NAME':'AppIcon','CODE_SIGN_STYLE':'Automatic','CURRENT_PROJECT_VERSION':'1','MARKETING_VERSION':'0.1.0','GENERATE_INFOPLIST_FILE':'YES','INFOPLIST_KEY_CFBundleDisplayName':'Spector','INFOPLIST_KEY_LSApplicationCategoryType':'public.app-category.travel','INFOPLIST_KEY_NSLocationWhenInUseUsageDescription':'Spector uses your location only when requested for a pickup point or to center the map.','INFOPLIST_KEY_UIApplicationSceneManifest_Generation':'YES','INFOPLIST_KEY_UILaunchScreen_Generation':'YES','INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone':'UIInterfaceOrientationPortrait','PRODUCT_BUNDLE_IDENTIFIER':'app.spector.passenger','PRODUCT_NAME':'$(TARGET_NAME)','TARGETED_DEVICE_FAMILY':'1','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','SUPPORTS_MACCATALYST':'NO','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks','SWIFT_EMIT_LOC_STRINGS':'NO'}
app_config=configs('app',app_settings,app_settings)
test_settings={'BUNDLE_LOADER':'$(TEST_HOST)','TEST_HOST':'$(BUILT_PRODUCTS_DIR)/Spector.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Spector','PRODUCT_BUNDLE_IDENTIFIER':'app.spector.passenger.tests','PRODUCT_NAME':'$(TARGET_NAME)','GENERATE_INFOPLIST_FILE':'YES','CODE_SIGN_STYLE':'Automatic','TARGETED_DEVICE_FAMILY':'1','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks @loader_path/Frameworks','SKIP_INSTALL':'YES'}
test_config=configs('tests',test_settings,test_settings)
app_phases=[phase('app:sources','PBXSourcesBuildPhase',appbuild),phase('app:frameworks','PBXFrameworksBuildPhase',[]),phase('app:resources','PBXResourcesBuildPhase',resbuild)]
test_phases=[phase('tests:sources','PBXSourcesBuildPhase',testbuild),phase('tests:frameworks','PBXFrameworksBuildPhase',[]),phase('tests:resources','PBXResourcesBuildPhase',[])]
proxy=add('proxy','{isa = PBXContainerItemProxy; containerPortal = '+project_id+'; proxyType = 1; remoteGlobalIDString = '+app_id+'; remoteInfo = Spector; }')
dep=add('dependency','{isa = PBXTargetDependency; target = '+app_id+'; targetProxy = '+proxy+'; }')
add('target:app','{isa = PBXNativeTarget; buildConfigurationList = '+app_config+'; buildPhases = '+lst(app_phases)+'; buildRules = (); dependencies = (); name = Spector; productName = Spector; productReference = '+app_product+'; productType = "com.apple.product-type.application"; }')
add('target:tests','{isa = PBXNativeTarget; buildConfigurationList = '+test_config+'; buildPhases = '+lst(test_phases)+'; buildRules = (); dependencies = '+lst([dep])+'; name = SpectorTests; productName = SpectorTests; productReference = '+test_product+'; productType = "com.apple.product-type.bundle.unit-test"; }')
add('project','{isa = PBXProject; attributes = { BuildIndependentTargetsInParallel = YES; LastSwiftUpdateCheck = 1600; LastUpgradeCheck = 1600; TargetAttributes = { '+app_id+' = { CreatedOnToolsVersion = 16.0; }; '+test_id+' = { CreatedOnToolsVersion = 16.0; TestTargetID = '+app_id+'; }; }; }; buildConfigurationList = '+project_config+'; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, ru, ar, Base); mainGroup = '+main+'; productRefGroup = '+products+'; projectDirPath = ""; projectRoot = ""; targets = '+lst([app_id,test_id])+'; }')
project='// !$*UTF8*$!\n{\n archiveVersion = 1;\n classes = {};\n objectVersion = 56;\n objects = {\n'+''.join('  '+i+' = '+s+';\n' for i,s in sorted(objs.items()))+' };\n rootObject = '+project_id+';\n}\n'
(ROOT/'Spector.xcodeproj/project.pbxproj').write_text(project)
scheme=f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
 <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="Spector.app" BlueprintName="Spector" ReferencedContainer="container:Spector.xcodeproj"/></BuildActionEntry></BuildActionEntries></BuildAction>
 <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO" parallelizable="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_id}" BuildableName="SpectorTests.xctest" BlueprintName="SpectorTests" ReferencedContainer="container:Spector.xcodeproj"/></TestableReference></Testables></TestAction>
 <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="Spector.app" BlueprintName="Spector" ReferencedContainer="container:Spector.xcodeproj"/></BuildableProductRunnable></LaunchAction>
 <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_id}" BuildableName="Spector.app" BlueprintName="Spector" ReferencedContainer="container:Spector.xcodeproj"/></BuildableProductRunnable></ProfileAction>
 <AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
'''
(ROOT/'Spector.xcodeproj/xcshareddata/xcschemes/Spector.xcscheme').write_text(scheme)
print('Generated', len(appbuild),'application sources,',len(testbuild),'test sources,',len(resbuild),'resource groups')
