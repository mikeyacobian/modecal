#!/usr/bin/env python3
"""One-time project bootstrap used when XcodeNewProject is unavailable.

Creates an Xcode 27 watch-only SwiftUI app and embedded WidgetKit extension.
Refuses to overwrite an existing project. No third-party generator is required.
"""
from pathlib import Path
import hashlib
import plistlib

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / 'ModeCal.xcodeproj'
if PROJECT.exists():
    raise SystemExit('Project already exists; use Xcode to change project configuration.')

objects = {}
def ident(name):
    return hashlib.sha1(name.encode()).hexdigest()[:24].upper()

def add(object_name, isa, **values):
    key = ident(object_name)
    objects[key] = dict(isa=isa, **values)
    return key

def plist(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(value, sort_keys=False))

usage = 'ModeCal reads your selected calendars to show a time-of-day timeline. It never creates or changes calendars or events.'
info_base = {
    'CFBundleDevelopmentRegion': 'en', 'CFBundleDisplayName': 'ModeCal',
    'CFBundleExecutable': '$(EXECUTABLE_NAME)', 'CFBundleIdentifier': '$(PRODUCT_BUNDLE_IDENTIFIER)',
    'CFBundleInfoDictionaryVersion': '6.0', 'CFBundleName': '$(PRODUCT_NAME)',
    'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '1',
    'NSCalendarsFullAccessUsageDescription': usage,
}
plist(ROOT/'Config/ModeCal-Info.plist', dict(info_base, CFBundlePackageType='APPL',
    WKApplication=True, WKWatchOnly=True,
    CFBundleURLTypes=[{'CFBundleURLName':'com.mikeyacobian.modecal.codex','CFBundleURLSchemes':['modecal']}]))
plist(ROOT/'Config/Widget-Info.plist', dict(info_base, CFBundlePackageType='XPC!',
    NSExtension={'NSExtensionPointIdentifier':'com.apple.widgetkit-extension'}))
for name in ['ModeCal', 'ModeCalWidget']:
    plist(ROOT/f'Config/{name}.entitlements', {
        'com.apple.security.application-groups':['group.com.mikeyacobian.modecal.codex']})

groups = []
source_refs = {}
for folder in ['ModeCal', 'Shared', 'ModeCalWidget', 'Config']:
    children = []
    for path in sorted((ROOT/folder).iterdir()):
        if not path.is_file(): continue
        kind = 'sourcecode.swift' if path.suffix == '.swift' else 'text.plist.xml'
        ref = add(str(path.relative_to(ROOT)), 'PBXFileReference', lastKnownFileType=kind,
                  path=path.name, sourceTree='<group>')
        children.append(ref)
        source_refs[str(path.relative_to(ROOT))] = ref
    groups.append(add('group/'+folder, 'PBXGroup', children=children, path=folder, sourceTree='<group>'))

app_product = add('product/app', 'PBXFileReference', explicitFileType='wrapper.application',
    includeInIndex='0', path='ModeCal.app', sourceTree='BUILT_PRODUCTS_DIR')
widget_product = add('product/widget', 'PBXFileReference', explicitFileType='wrapper.app-extension',
    includeInIndex='0', path='ModeCalWidget.appex', sourceTree='BUILT_PRODUCTS_DIR')
products = add('products', 'PBXGroup', children=[app_product,widget_product], name='Products', sourceTree='<group>')
main_group = add('main', 'PBXGroup', children=groups+[products], sourceTree='<group>')

project_settings = {
    'SDKROOT':'watchos', 'SUPPORTED_PLATFORMS':'watchos watchsimulator',
    'WATCHOS_DEPLOYMENT_TARGET':'10.0', 'SWIFT_VERSION':'6.0',
    'CLANG_ENABLE_MODULES':'YES', 'CLANG_ENABLE_OBJC_ARC':'YES',
    'SWIFT_STRICT_CONCURRENCY':'complete', 'SWIFT_EMIT_LOC_STRINGS':'YES',
}

def configurations(name, settings):
    configs = []
    for mode in ['Debug','Release']:
        values = dict(settings)
        values['SWIFT_OPTIMIZATION_LEVEL'] = '-Onone' if mode == 'Debug' else '-O'
        values['DEBUG_INFORMATION_FORMAT'] = 'dwarf' if mode == 'Debug' else 'dwarf-with-dsym'
        if mode == 'Debug':
            values['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'DEBUG $(inherited)'
        configs.append(add(f'{name}/{mode}', 'XCBuildConfiguration', name=mode, buildSettings=values))
    return add(name+'/configs', 'XCConfigurationList', buildConfigurations=configs,
               defaultConfigurationIsVisible='0', defaultConfigurationName='Release')

project_configs = configurations('project',project_settings)

def target(name, product, source_folders, bundle, info, extension=False):
    sources = []
    for path, ref in source_refs.items():
        if path.endswith('.swift') and path.split('/')[0] in source_folders:
            sources.append(add(f'{name}/build/{path}', 'PBXBuildFile', fileRef=ref))
    phases = [
        add(name+'/sources','PBXSourcesBuildPhase',buildActionMask='2147483647',files=sources,runOnlyForDeploymentPostprocessing='0'),
        add(name+'/frameworks','PBXFrameworksBuildPhase',buildActionMask='2147483647',files=[],runOnlyForDeploymentPostprocessing='0'),
        add(name+'/resources','PBXResourcesBuildPhase',buildActionMask='2147483647',files=[],runOnlyForDeploymentPostprocessing='0')]
    settings = {
        'PRODUCT_BUNDLE_IDENTIFIER':bundle,'PRODUCT_NAME':'$(TARGET_NAME)',
        'TARGETED_DEVICE_FAMILY':'4','CODE_SIGN_STYLE':'Automatic',
        'CODE_SIGN_ENTITLEMENTS':f'Config/{name}.entitlements',
        'GENERATE_INFOPLIST_FILE':'NO','INFOPLIST_FILE':info,
        'ENABLE_PREVIEWS':'YES','SKIP_INSTALL':'YES',
        'LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks',
    }
    if extension: settings['APPLICATION_EXTENSION_API_ONLY']='YES'
    return add('target/'+name,'PBXNativeTarget',name=name,productName=name,
        productReference=product,productType='com.apple.product-type.app-extension' if extension else 'com.apple.product-type.application',
        buildConfigurationList=configurations(name,settings),buildPhases=phases,buildRules=[],dependencies=[])

app = target('ModeCal',app_product,['ModeCal','Shared'],'com.mikeyacobian.modecal.codex','Config/ModeCal-Info.plist')
widget = target('ModeCalWidget',widget_product,['ModeCalWidget','Shared'],'com.mikeyacobian.modecal.codex.widget','Config/Widget-Info.plist',True)
embed_file = add('embed/widget','PBXBuildFile',fileRef=widget_product,settings={'ATTRIBUTES':['RemoveHeadersOnCopy']})
embed = add('embed','PBXCopyFilesBuildPhase',buildActionMask='2147483647',dstPath='',dstSubfolderSpec='13',
    files=[embed_file],name='Embed App Extensions',runOnlyForDeploymentPostprocessing='0')
objects[app]['buildPhases'].append(embed)
proxy = add('dependency/proxy','PBXContainerItemProxy',containerPortal=ident('project'),proxyType='1',remoteGlobalIDString=widget,remoteInfo='ModeCalWidget')
dependency = add('dependency','PBXTargetDependency',target=widget,targetProxy=proxy)
objects[app]['dependencies']=[dependency]
project = add('project','PBXProject',attributes={'BuildIndependentTargetsInParallel':'YES',
    'LastSwiftUpdateCheck':'2720','LastUpgradeCheck':'2720','TargetAttributes':{
        app:{'CreatedOnToolsVersion':'27.2','ProvisioningStyle':'Automatic','SystemCapabilities':{'com.apple.ApplicationGroups.iOS':{'enabled':1}}},
        widget:{'CreatedOnToolsVersion':'27.2','ProvisioningStyle':'Automatic','SystemCapabilities':{'com.apple.ApplicationGroups.iOS':{'enabled':1}}}}},
    buildConfigurationList=project_configs,compatibilityVersion='Xcode 16.0',developmentRegion='en',
    hasScannedForEncodings='0',knownRegions=['en','Base'],mainGroup=main_group,productRefGroup=products,
    projectDirPath='',projectRoot='',targets=[app,widget])
plist(PROJECT/'project.pbxproj',{'archiveVersion':'1','classes':{},'objectVersion':'77','objects':objects,'rootObject':project})

scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2720" version="1.3">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
        <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app}" BuildableName="ModeCal.app" BlueprintName="ModeCal" ReferencedContainer="container:ModeCal.xcodeproj"/>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES"/>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
    <BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app}" BuildableName="ModeCal.app" BlueprintName="ModeCal" ReferencedContainer="container:ModeCal.xcodeproj"/></BuildableProductRunnable>
  </LaunchAction>
  <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"/>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>'''
scheme_path=PROJECT/'xcshareddata/xcschemes/ModeCal.xcscheme'
scheme_path.parent.mkdir(parents=True,exist_ok=True)
scheme_path.write_text(scheme)
print(f'Created {PROJECT}')
