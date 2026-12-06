#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 QuakeGlass.xcodeproj（工程文件）和共享的 Scheme。

增删源文件后重新运行一次即可：
    python3 tools/gen_xcodeproj.py

工程使用最传统、兼容性最好的格式：每个文件在工程里各有一条引用。
"""

import hashlib
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = "QuakeGlass"
SOURCE_DIR = os.path.join(ROOT, APP)
PROJECT_DIR = os.path.join(ROOT, f"{APP}.xcodeproj")

BUNDLE_ID = "local.zhenji.QuakeGlass"
DEPLOYMENT_TARGET = "26.0"
MARKETING_VERSION = "1.0"
BUILD_NUMBER = "1"


def uid(*parts):
    """由名字算出稳定的 24 位十六进制标识。"""
    return hashlib.md5("/".join(parts).encode("utf-8")).hexdigest()[:24].upper()


def quote(text):
    """按工程文件的规则给字符串加引号。"""
    safe = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./")
    if text and all(ch in safe for ch in text):
        return text
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


FILE_TYPES = {
    ".swift": "sourcecode.swift",
    ".xcassets": "folder.assetcatalog",
    ".tsv": "text",
    ".plist": "text.plist.xml",
    ".entitlements": "text.plist.entitlements",
}


def collect():
    """扫描源目录，返回 (分组树, 源文件列表, 资源文件列表)。路径都相对于 QuakeGlass/。"""
    sources, resources, others = [], [], []
    for directory, subdirs, files in os.walk(SOURCE_DIR):
        subdirs.sort()
        relative_dir = os.path.relpath(directory, SOURCE_DIR)
        # 资源目录（.xcassets）整体作为一个条目，不再往里走。
        for sub in list(subdirs):
            if sub.endswith(".xcassets"):
                path = os.path.normpath(os.path.join(relative_dir, sub))
                resources.append(path)
                subdirs.remove(sub)
        for name in sorted(files):
            if name.startswith("."):
                continue
            path = os.path.normpath(os.path.join(relative_dir, name))
            extension = os.path.splitext(name)[1]
            if extension == ".swift":
                sources.append(path)
            elif extension == ".tsv":
                resources.append(path)
            elif extension in (".plist", ".entitlements"):
                others.append(path)
    return sorted(sources), sorted(resources), sorted(others)


def build():
    sources, resources, others = collect()
    all_files = sources + resources + others

    target_id = uid("target")
    project_id = uid("project")
    main_group_id = uid("group", "main")
    app_group_id = uid("group", APP)
    products_group_id = uid("group", "Products")
    product_ref_id = uid("product")
    sources_phase_id = uid("phase", "sources")
    frameworks_phase_id = uid("phase", "frameworks")
    resources_phase_id = uid("phase", "resources")
    project_config_list_id = uid("configlist", "project")
    target_config_list_id = uid("configlist", "target")
    project_debug_id = uid("config", "project", "Debug")
    project_release_id = uid("config", "project", "Release")
    target_debug_id = uid("config", "target", "Debug")
    target_release_id = uid("config", "target", "Release")

    file_ref = {path: uid("fileref", path) for path in all_files}
    build_file = {path: uid("buildfile", path) for path in sources + resources}

    # 分组树：目录 -> 子目录与文件
    groups = {"": {"dirs": set(), "files": []}}
    for path in all_files:
        directory = os.path.dirname(path)
        parts = directory.split(os.sep) if directory else []
        current = ""
        for part in parts:
            child = os.path.join(current, part) if current else part
            groups.setdefault(current, {"dirs": set(), "files": []})["dirs"].add(child)
            groups.setdefault(child, {"dirs": set(), "files": []})
            current = child
        groups[directory]["files"].append(path)

    def group_id(directory):
        return app_group_id if directory == "" else uid("group", APP, directory)

    out = []
    w = out.append
    w("// !$*UTF8*$!")
    w("{")
    w("\tarchiveVersion = 1;")
    w("\tclasses = {")
    w("\t};")
    w("\tobjectVersion = 56;")
    w("\tobjects = {")
    w("")

    w("/* Begin PBXBuildFile section */")
    for path in sources:
        w(f"\t\t{build_file[path]} /* {os.path.basename(path)} in Sources */ = {{isa = PBXBuildFile; fileRef = {file_ref[path]} /* {os.path.basename(path)} */; }};")
    for path in resources:
        w(f"\t\t{build_file[path]} /* {os.path.basename(path)} in Resources */ = {{isa = PBXBuildFile; fileRef = {file_ref[path]} /* {os.path.basename(path)} */; }};")
    w("/* End PBXBuildFile section */")
    w("")

    w("/* Begin PBXFileReference section */")
    w(f"\t\t{product_ref_id} /* {APP}.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = {APP}.app; sourceTree = BUILT_PRODUCTS_DIR; }};")
    for path in all_files:
        name = os.path.basename(path)
        extension = os.path.splitext(name)[1]
        file_type = FILE_TYPES.get(extension, "text")
        w(f"\t\t{file_ref[path]} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {file_type}; path = {quote(name)}; sourceTree = \"<group>\"; }};")
    w("/* End PBXFileReference section */")
    w("")

    w("/* Begin PBXFrameworksBuildPhase section */")
    w(f"\t\t{frameworks_phase_id} /* Frameworks */ = {{")
    w("\t\t\tisa = PBXFrameworksBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tfiles = (")
    w("\t\t\t);")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t};")
    w("/* End PBXFrameworksBuildPhase section */")
    w("")

    w("/* Begin PBXGroup section */")
    w(f"\t\t{main_group_id} = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    w(f"\t\t\t\t{app_group_id} /* {APP} */,")
    w(f"\t\t\t\t{products_group_id} /* Products */,")
    w("\t\t\t);")
    w("\t\t\tsourceTree = \"<group>\";")
    w("\t\t};")
    w(f"\t\t{products_group_id} /* Products */ = {{")
    w("\t\t\tisa = PBXGroup;")
    w("\t\t\tchildren = (")
    w(f"\t\t\t\t{product_ref_id} /* {APP}.app */,")
    w("\t\t\t);")
    w("\t\t\tname = Products;")
    w("\t\t\tsourceTree = \"<group>\";")
    w("\t\t};")
    for directory in sorted(groups):
        info = groups[directory]
        name = APP if directory == "" else os.path.basename(directory)
        w(f"\t\t{group_id(directory)} /* {name} */ = {{")
        w("\t\t\tisa = PBXGroup;")
        w("\t\t\tchildren = (")
        for child in sorted(info["dirs"]):
            w(f"\t\t\t\t{group_id(child)} /* {os.path.basename(child)} */,")
        for path in sorted(info["files"]):
            w(f"\t\t\t\t{file_ref[path]} /* {os.path.basename(path)} */,")
        w("\t\t\t);")
        w(f"\t\t\tpath = {quote(name)};")
        w("\t\t\tsourceTree = \"<group>\";")
        w("\t\t};")
    w("/* End PBXGroup section */")
    w("")

    w("/* Begin PBXNativeTarget section */")
    w(f"\t\t{target_id} /* {APP} */ = {{")
    w("\t\t\tisa = PBXNativeTarget;")
    w(f"\t\t\tbuildConfigurationList = {target_config_list_id} /* Build configuration list for PBXNativeTarget \"{APP}\" */;")
    w("\t\t\tbuildPhases = (")
    w(f"\t\t\t\t{sources_phase_id} /* Sources */,")
    w(f"\t\t\t\t{frameworks_phase_id} /* Frameworks */,")
    w(f"\t\t\t\t{resources_phase_id} /* Resources */,")
    w("\t\t\t);")
    w("\t\t\tbuildRules = (")
    w("\t\t\t);")
    w("\t\t\tdependencies = (")
    w("\t\t\t);")
    w(f"\t\t\tname = {APP};")
    w(f"\t\t\tproductName = {APP};")
    w(f"\t\t\tproductReference = {product_ref_id} /* {APP}.app */;")
    w("\t\t\tproductType = \"com.apple.product-type.application\";")
    w("\t\t};")
    w("/* End PBXNativeTarget section */")
    w("")

    w("/* Begin PBXProject section */")
    w(f"\t\t{project_id} /* Project object */ = {{")
    w("\t\t\tisa = PBXProject;")
    w("\t\t\tattributes = {")
    w("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
    w("\t\t\t\tLastSwiftUpdateCheck = 2600;")
    w("\t\t\t\tLastUpgradeCheck = 2600;")
    w("\t\t\t\tTargetAttributes = {")
    w(f"\t\t\t\t\t{target_id} = {{")
    w("\t\t\t\t\t\tCreatedOnToolsVersion = 26.0;")
    w("\t\t\t\t\t};")
    w("\t\t\t\t};")
    w("\t\t\t};")
    w(f"\t\t\tbuildConfigurationList = {project_config_list_id} /* Build configuration list for PBXProject \"{APP}\" */;")
    w("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
    w("\t\t\tdevelopmentRegion = \"zh-Hans\";")
    w("\t\t\thasScannedForEncodings = 0;")
    w("\t\t\tknownRegions = (")
    w("\t\t\t\t\"zh-Hans\",")
    w("\t\t\t\tBase,")
    w("\t\t\t);")
    w(f"\t\t\tmainGroup = {main_group_id};")
    w(f"\t\t\tproductRefGroup = {products_group_id} /* Products */;")
    w("\t\t\tprojectDirPath = \"\";")
    w("\t\t\tprojectRoot = \"\";")
    w("\t\t\ttargets = (")
    w(f"\t\t\t\t{target_id} /* {APP} */,")
    w("\t\t\t);")
    w("\t\t};")
    w("/* End PBXProject section */")
    w("")

    w("/* Begin PBXResourcesBuildPhase section */")
    w(f"\t\t{resources_phase_id} /* Resources */ = {{")
    w("\t\t\tisa = PBXResourcesBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tfiles = (")
    for path in resources:
        w(f"\t\t\t\t{build_file[path]} /* {os.path.basename(path)} in Resources */,")
    w("\t\t\t);")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t};")
    w("/* End PBXResourcesBuildPhase section */")
    w("")

    w("/* Begin PBXSourcesBuildPhase section */")
    w(f"\t\t{sources_phase_id} /* Sources */ = {{")
    w("\t\t\tisa = PBXSourcesBuildPhase;")
    w("\t\t\tbuildActionMask = 2147483647;")
    w("\t\t\tfiles = (")
    for path in sources:
        w(f"\t\t\t\t{build_file[path]} /* {os.path.basename(path)} in Sources */,")
    w("\t\t\t);")
    w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    w("\t\t};")
    w("/* End PBXSourcesBuildPhase section */")
    w("")

    def settings_block(config_id, name, settings):
        w(f"\t\t{config_id} /* {name} */ = {{")
        w("\t\t\tisa = XCBuildConfiguration;")
        w("\t\t\tbuildSettings = {")
        for key in sorted(settings):
            value = settings[key]
            key_text = quote(key)
            if isinstance(value, list):
                w(f"\t\t\t\t{key_text} = (")
                for item in value:
                    w(f"\t\t\t\t\t{quote(item)},")
                w("\t\t\t\t);")
            else:
                w(f"\t\t\t\t{key_text} = {quote(value)};")
        w("\t\t\t};")
        w(f"\t\t\tname = {name};")
        w("\t\t};")

    project_common = {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "COPY_PHASE_STRIP": "NO",
        "ENABLE_STRICT_OBJC_MSGSEND": "YES",
        "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
        "GCC_NO_COMMON_BLOCKS": "YES",
        "LOCALIZATION_PREFERS_STRING_CATALOGS": "YES",
        "MACOSX_DEPLOYMENT_TARGET": DEPLOYMENT_TARGET,
        "SDKROOT": "macosx",
        "SWIFT_VERSION": "5.0",
    }
    project_debug = dict(project_common)
    project_debug.update({
        "DEBUG_INFORMATION_FORMAT": "dwarf",
        "ENABLE_TESTABILITY": "YES",
        "GCC_OPTIMIZATION_LEVEL": "0",
        "ONLY_ACTIVE_ARCH": "YES",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
        "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
    })
    project_release = dict(project_common)
    project_release.update({
        "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
        "ENABLE_NS_ASSERTIONS": "NO",
        "SWIFT_COMPILATION_MODE": "wholemodule",
        "SWIFT_OPTIMIZATION_LEVEL": "-O",
    })

    target_common = {
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        # 同时编译 Apple 芯片和 Intel 两种架构，两类 Mac 都能运行。
        "ARCHS": "arm64 x86_64",
        "CODE_SIGN_ENTITLEMENTS": f"{APP}/{APP}.entitlements",
        # “Sign to Run Locally”：不需要开发者账号的本地签名。
        "CODE_SIGN_IDENTITY": "-",
        "CODE_SIGN_STYLE": "Manual",
        "COMBINE_HIDPI_IMAGES": "YES",
        "CURRENT_PROJECT_VERSION": BUILD_NUMBER,
        "DEVELOPMENT_TEAM": "",
        "ENABLE_HARDENED_RUNTIME": "YES",
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": f"{APP}/Info.plist",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/../Frameworks"],
        "MARKETING_VERSION": MARKETING_VERSION,
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "PROVISIONING_PROFILE_SPECIFIER": "",
        "SWIFT_EMIT_LOC_STRINGS": "YES",
        "SWIFT_VERSION": "5.0",
    }

    w("/* Begin XCBuildConfiguration section */")
    settings_block(project_debug_id, "Debug", project_debug)
    settings_block(project_release_id, "Release", project_release)
    settings_block(target_debug_id, "Debug", dict(target_common))
    settings_block(target_release_id, "Release", dict(target_common))
    w("/* End XCBuildConfiguration section */")
    w("")

    w("/* Begin XCConfigurationList section */")
    w(f"\t\t{project_config_list_id} /* Build configuration list for PBXProject \"{APP}\" */ = {{")
    w("\t\t\tisa = XCConfigurationList;")
    w("\t\t\tbuildConfigurations = (")
    w(f"\t\t\t\t{project_debug_id} /* Debug */,")
    w(f"\t\t\t\t{project_release_id} /* Release */,")
    w("\t\t\t);")
    w("\t\t\tdefaultConfigurationIsVisible = 0;")
    w("\t\t\tdefaultConfigurationName = Release;")
    w("\t\t};")
    w(f"\t\t{target_config_list_id} /* Build configuration list for PBXNativeTarget \"{APP}\" */ = {{")
    w("\t\t\tisa = XCConfigurationList;")
    w("\t\t\tbuildConfigurations = (")
    w(f"\t\t\t\t{target_debug_id} /* Debug */,")
    w(f"\t\t\t\t{target_release_id} /* Release */,")
    w("\t\t\t);")
    w("\t\t\tdefaultConfigurationIsVisible = 0;")
    w("\t\t\tdefaultConfigurationName = Release;")
    w("\t\t};")
    w("/* End XCConfigurationList section */")
    w("\t};")
    w(f"\trootObject = {project_id} /* Project object */;")
    w("}")

    os.makedirs(PROJECT_DIR, exist_ok=True)
    with open(os.path.join(PROJECT_DIR, "project.pbxproj"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(out) + "\n")

    scheme_dir = os.path.join(PROJECT_DIR, "xcshareddata", "xcschemes")
    os.makedirs(scheme_dir, exist_ok=True)
    reference = f"""<BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "{APP}.app"
               BlueprintName = "{APP}"
               ReferencedContainer = "container:{APP}.xcodeproj">
            </BuildableReference>"""
    scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "2600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            {reference}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         {reference}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         {reference}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    with open(os.path.join(scheme_dir, f"{APP}.xcscheme"), "w", encoding="utf-8", newline="\n") as f:
        f.write(scheme)

    print(f"已生成 {os.path.relpath(PROJECT_DIR, ROOT)}：{len(sources)} 个源文件，{len(resources)} 个资源")
    for path in sources + resources + others:
        print("   ", path)


if __name__ == "__main__":
    build()
