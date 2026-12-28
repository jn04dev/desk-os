#!/usr/bin/env python3
"""
Deterministic Xcode project generator for Desk (`Desk.xcodeproj`).
Produces a clean, diffable Xcode project with two apps and the iPhone widget sharing `Packages/DeskCore` + `SwiftTerm`:
  - `Desk` (iOS 18+, Free Apple ID signing via `Config/Base.xcconfig` -> `Config/Local.xcconfig`)
    (plus the SwiftUI views in `DeskShared`, which both apps compile)
  - `DeskWidget` (the WidgetKit extension inside `Desk`; it links only `DeskCore`)
  - `DeskMac` (Universal macOS `arm64` + `x86_64`, macOS 15.0 Sequoia+, `Config/Mac.xcconfig` -> `Config/LocalMac.xcconfig`)
"""

from __future__ import annotations

import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJ_DIR = ROOT / "Desk.xcodeproj"
SCHEMES_DIR = PROJ_DIR / "xcshareddata" / "xcschemes"


def uid(seed: str) -> str:
    return hashlib.sha256(seed.encode("utf-8")).hexdigest()[:24].upper()


def collect_swift_files(folder_name: str) -> list[str]:
    files: list[str] = []
    app_dir = ROOT / folder_name
    if not app_dir.exists():
        return files
    for path in sorted(app_dir.rglob("*.swift")):
        rel = path.relative_to(ROOT).as_posix()
        files.append(rel)
    return files


def build_group_tree(
    root_folder: str,
    swift_files: list[str],
    extra_children: list[str],
    file_ref_lines: list[str],
    build_file_lines: list[str],
    source_build_entries: list[str],
    subgroup_blocks: list[str],
    build_seed_prefix: str = "",
) -> list[str]:
    subgroups: dict[str, list[tuple[str, str]]] = {}

    for rel in swift_files:
        f_id = uid(f"file:{rel}")
        b_id = uid(f"build:{build_seed_prefix}{rel}")
        name = Path(rel).name
        folder = Path(rel).parent.as_posix()
        file_ref_lines.append(
            f'\t\t{f_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = "<group>"; }};'
        )
        build_file_lines.append(
            f'\t\t{b_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {f_id} /* {name} */; }};'
        )
        source_build_entries.append(f"\t\t\t\t{b_id} /* {name} in Sources */,")
        subgroups.setdefault(folder, []).append((f_id, name))

    group_children = list(extra_children)
    for folder in sorted(subgroups.keys()):
        if folder == root_folder:
            for f_id, name in subgroups[folder]:
                group_children.append(f"\t\t\t\t{f_id} /* {name} */,")
            continue
        g_id = uid(f"group:{folder}")
        short_name = Path(folder).name
        group_children.append(f"\t\t\t\t{g_id} /* {short_name} */,")
        children_str = "\n".join(f"\t\t\t\t{f_id} /* {name} */," for f_id, name in subgroups[folder])
        subgroup_blocks.append(
            f"""\t\t{g_id} /* {short_name} */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{children_str}
\t\t\t);
\t\t\tname = "{short_name}";
\t\t\tsourceTree = "<group>";
\t\t}};"""
        )
    return group_children


def generate_pbxproj() -> tuple[str, int, int]:
    ios_swift_files = collect_swift_files("DeskApp")
    mac_swift_files = collect_swift_files("DeskMacApp")
    shared_swift_files = collect_swift_files("DeskShared")
    widget_swift_files = collect_swift_files("DeskWidget")

    # Shared project & group IDs (preserving exact iOS IDs from initial generator)
    project_id = uid("project:Desk")
    main_group_id = uid("group:main")
    deskapp_group_id = uid("group:DeskApp")
    deskmac_group_id = uid("group:DeskMacApp")
    deskshared_group_id = uid("group:DeskShared")
    config_group_id = uid("group:Config")
    products_group_id = uid("group:Products")

    # iOS Target IDs
    ios_target_id = uid("target:Desk")
    ios_product_ref_id = uid("product:Desk.app")
    ios_sources_phase_id = uid("phase:sources")
    ios_frameworks_phase_id = uid("phase:frameworks")
    ios_resources_phase_id = uid("phase:resources")

    # macOS Target IDs
    mac_target_id = uid("target:DeskMac")
    mac_product_ref_id = uid("product:DeskMac.app")
    mac_sources_phase_id = uid("phase:mac:sources")
    mac_frameworks_phase_id = uid("phase:mac:frameworks")
    mac_resources_phase_id = uid("phase:mac:resources")

    # Widget extension, embedded in the iOS app
    widget = {
        name: uid(f"widget:{name}")
        for name in (
            "target", "product", "sources", "frameworks", "group", "cfglist", "Debug", "Release",
            "plist", "entitlements", "coredep", "corebuild", "embed", "embedbuild", "proxy", "dependency",
        )
    }

    # Configuration lists & build configurations
    proj_cfg_list_id = uid("cfglist:project")
    proj_debug_cfg_id = uid("cfg:project:Debug")
    proj_release_cfg_id = uid("cfg:project:Release")

    ios_target_cfg_list_id = uid("cfglist:target")
    ios_target_debug_cfg_id = uid("cfg:target:Debug")
    ios_target_release_cfg_id = uid("cfg:target:Release")

    mac_target_cfg_list_id = uid("cfglist:target:DeskMac")
    mac_target_debug_cfg_id = uid("cfg:target:DeskMac:Debug")
    mac_target_release_cfg_id = uid("cfg:target:DeskMac:Release")

    # Config & resource file references
    base_xcconfig_ref_id = uid("file:Config/Base.xcconfig")
    local_example_xcconfig_ref_id = uid("file:Config/Local.xcconfig.example")
    mac_xcconfig_ref_id = uid("file:Config/Mac.xcconfig")

    ios_info_plist_ref_id = uid("file:DeskApp/Info.plist")
    ios_assets_ref_id = uid("file:DeskApp/Assets.xcassets")
    ios_assets_build_id = uid("build:DeskApp/Assets.xcassets")

    mac_info_plist_ref_id = uid("file:DeskMacApp/Info.plist")
    mac_entitlements_ref_id = uid("file:DeskMacApp/DeskMac.entitlements")
    mac_assets_ref_id = uid("file:DeskMacApp/Assets.xcassets")
    mac_assets_build_id = uid("build:DeskMacApp/Assets.xcassets")

    # SwiftPM packages (shared package refs, per-target product dependencies)
    deskcore_pkg_ref_id = uid("pkg:local:Packages/DeskCore")
    swiftterm_pkg_ref_id = uid("pkg:remote:SwiftTerm")

    ios_deskcore_prod_dep_id = uid("pkgdep:DeskCore")
    ios_deskcore_fw_build_id = uid("build:fw:DeskCore")
    ios_swiftterm_prod_dep_id = uid("pkgdep:SwiftTerm")
    ios_swiftterm_fw_build_id = uid("build:fw:SwiftTerm")

    mac_deskcore_prod_dep_id = uid("pkgdep:mac:DeskCore")
    mac_deskcore_fw_build_id = uid("build:mac:fw:DeskCore")
    mac_swiftterm_prod_dep_id = uid("pkgdep:mac:SwiftTerm")
    mac_swiftterm_fw_build_id = uid("build:mac:fw:SwiftTerm")

    file_ref_lines: list[str] = [
        f'\t\t{ios_product_ref_id} /* Desk.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Desk.app; sourceTree = BUILT_PRODUCTS_DIR; }};',
        f'\t\t{mac_product_ref_id} /* Desk.app (macOS) */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; name = DeskMac.app; path = Desk.app; sourceTree = BUILT_PRODUCTS_DIR; }};',
        f'\t\t{base_xcconfig_ref_id} /* Base.xcconfig */ = {{isa = PBXFileReference; lastKnownFileType = text.xcconfig; name = Base.xcconfig; path = Config/Base.xcconfig; sourceTree = "<group>"; }};',
        f'\t\t{mac_xcconfig_ref_id} /* Mac.xcconfig */ = {{isa = PBXFileReference; lastKnownFileType = text.xcconfig; name = Mac.xcconfig; path = Config/Mac.xcconfig; sourceTree = "<group>"; }};',
        f'\t\t{local_example_xcconfig_ref_id} /* Local.xcconfig.example */ = {{isa = PBXFileReference; lastKnownFileType = text.xcconfig; name = Local.xcconfig.example; path = Config/Local.xcconfig.example; sourceTree = "<group>"; }};',
        f'\t\t{ios_info_plist_ref_id} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = DeskApp/Info.plist; sourceTree = "<group>"; }};',
        f'\t\t{ios_assets_ref_id} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = DeskApp/Assets.xcassets; sourceTree = "<group>"; }};',
        f'\t\t{mac_info_plist_ref_id} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = DeskMacApp/Info.plist; sourceTree = "<group>"; }};',
        f'\t\t{mac_entitlements_ref_id} /* DeskMac.entitlements */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; name = DeskMac.entitlements; path = DeskMacApp/DeskMac.entitlements; sourceTree = "<group>"; }};',
        f'\t\t{mac_assets_ref_id} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = DeskMacApp/Assets.xcassets; sourceTree = "<group>"; }};',
    ]

    file_ref_lines += [
        f'\t\t{widget["product"]} /* DeskWidget.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = DeskWidget.appex; sourceTree = BUILT_PRODUCTS_DIR; }};',
        f'\t\t{widget["plist"]} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = DeskWidget/Info.plist; sourceTree = "<group>"; }};',
        f'\t\t{widget["entitlements"]} /* DeskAppGroup.entitlements */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; name = DeskAppGroup.entitlements; path = Config/DeskAppGroup.entitlements; sourceTree = "<group>"; }};',
    ]

    build_file_lines: list[str] = [
        f'\t\t{widget["corebuild"]} /* DeskCore in Frameworks (DeskWidget) */ = {{isa = PBXBuildFile; productRef = {widget["coredep"]} /* DeskCore */; }};',
        f'\t\t{widget["embedbuild"]} /* DeskWidget.appex in Embed Foundation Extensions */ = {{isa = PBXBuildFile; fileRef = {widget["product"]} /* DeskWidget.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};',
        f'\t\t{ios_assets_build_id} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {ios_assets_ref_id} /* Assets.xcassets */; }};',
        f'\t\t{ios_deskcore_fw_build_id} /* DeskCore in Frameworks */ = {{isa = PBXBuildFile; productRef = {ios_deskcore_prod_dep_id} /* DeskCore */; }};',
        f'\t\t{ios_swiftterm_fw_build_id} /* SwiftTerm in Frameworks */ = {{isa = PBXBuildFile; productRef = {ios_swiftterm_prod_dep_id} /* SwiftTerm */; }};',
        f'\t\t{mac_assets_build_id} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {mac_assets_ref_id} /* Assets.xcassets */; }};',
        f'\t\t{mac_deskcore_fw_build_id} /* DeskCore in Frameworks (macOS) */ = {{isa = PBXBuildFile; productRef = {mac_deskcore_prod_dep_id} /* DeskCore */; }};',
        f'\t\t{mac_swiftterm_fw_build_id} /* SwiftTerm in Frameworks (macOS) */ = {{isa = PBXBuildFile; productRef = {mac_swiftterm_prod_dep_id} /* SwiftTerm */; }};',
    ]

    ios_source_build_entries: list[str] = []
    mac_source_build_entries: list[str] = []
    subgroup_blocks: list[str] = []

    deskapp_children = build_group_tree(
        root_folder="DeskApp",
        swift_files=ios_swift_files,
        extra_children=[
            f"\t\t\t\t{ios_info_plist_ref_id} /* Info.plist */,",
            f"\t\t\t\t{ios_assets_ref_id} /* Assets.xcassets */,",
        ],
        file_ref_lines=file_ref_lines,
        build_file_lines=build_file_lines,
        source_build_entries=ios_source_build_entries,
        subgroup_blocks=subgroup_blocks,
    )

    deskmac_children = build_group_tree(
        root_folder="DeskMacApp",
        swift_files=mac_swift_files,
        extra_children=[
            f"\t\t\t\t{mac_info_plist_ref_id} /* Info.plist */,",
            f"\t\t\t\t{mac_entitlements_ref_id} /* DeskMac.entitlements */,",
            f"\t\t\t\t{mac_assets_ref_id} /* Assets.xcassets */,",
        ],
        file_ref_lines=file_ref_lines,
        build_file_lines=build_file_lines,
        source_build_entries=mac_source_build_entries,
        subgroup_blocks=subgroup_blocks,
        build_seed_prefix="mac:",
    )

    widget_source_build_entries: list[str] = []
    widget_children = build_group_tree(
        root_folder="DeskWidget",
        swift_files=widget_swift_files,
        extra_children=[f"\t\t\t\t{widget['plist']} /* Info.plist */,"],
        file_ref_lines=file_ref_lines,
        build_file_lines=build_file_lines,
        source_build_entries=widget_source_build_entries,
        subgroup_blocks=subgroup_blocks,
    )

    # One file reference per shared view, and one build entry in each target.
    deskshared_children: list[str] = []
    for prefix, entries in (("", ios_source_build_entries), ("mac:", mac_source_build_entries)):
        is_first = prefix == ""
        children = build_group_tree(
            root_folder="DeskShared",
            swift_files=shared_swift_files,
            extra_children=[],
            file_ref_lines=file_ref_lines if is_first else [],
            build_file_lines=build_file_lines,
            source_build_entries=entries,
            subgroup_blocks=subgroup_blocks if is_first else [],
            build_seed_prefix=prefix,
        )
        if is_first:
            deskshared_children = children

    widget_settings = f"""\t\t\t\tAPPLICATION_EXTENSION_API_ONLY = YES;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = Config/DeskAppGroup.entitlements;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = DeskWidget/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t\t"@executable_path/../../Frameworks",
\t\t\t\t);
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = "$(BUNDLE_ID_PREFIX).ios.widget";
\t\t\t\tPRODUCT_NAME = DeskWidget;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";"""
    widget_configurations = "\n".join(
        f"""\t\t{widget[name]} /* {name} */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {base_xcconfig_ref_id} /* Base.xcconfig */;
\t\t\tbuildSettings = {{
{widget_settings}
\t\t\t}};
\t\t\tname = {name};
\t\t}};"""
        for name in ("Debug", "Release")
    )

    pbx = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(build_file_lines)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
\t\t{widget["proxy"]} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {project_id} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {widget["target"]};
\t\t\tremoteInfo = DeskWidget;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXCopyFilesBuildPhase section */
\t\t{widget["embed"]} /* Embed Foundation Extensions */ = {{
\t\t\tisa = PBXCopyFilesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tdstPath = "";
\t\t\tdstSubfolderSpec = 13;
\t\t\tfiles = (
\t\t\t\t{widget["embedbuild"]} /* DeskWidget.appex in Embed Foundation Extensions */,
\t\t\t);
\t\t\tname = "Embed Foundation Extensions";
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFileReference section */
{chr(10).join(file_ref_lines)}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{ios_frameworks_phase_id} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{ios_deskcore_fw_build_id} /* DeskCore in Frameworks */,
\t\t\t\t{ios_swiftterm_fw_build_id} /* SwiftTerm in Frameworks */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{mac_frameworks_phase_id} /* Frameworks (DeskMac) */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{mac_deskcore_fw_build_id} /* DeskCore in Frameworks (macOS) */,
\t\t\t\t{mac_swiftterm_fw_build_id} /* SwiftTerm in Frameworks (macOS) */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{widget["frameworks"]} /* Frameworks (DeskWidget) */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{widget["corebuild"]} /* DeskCore in Frameworks (DeskWidget) */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{main_group_id} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{deskapp_group_id} /* DeskApp */,
\t\t\t\t{deskmac_group_id} /* DeskMacApp */,
\t\t\t\t{deskshared_group_id} /* DeskShared */,
\t\t\t\t{widget["group"]} /* DeskWidget */,
\t\t\t\t{config_group_id} /* Config */,
\t\t\t\t{products_group_id} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{deskapp_group_id} /* DeskApp */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(deskapp_children)}
\t\t\t);
\t\t\tname = DeskApp;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{deskmac_group_id} /* DeskMacApp */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(deskmac_children)}
\t\t\t);
\t\t\tname = DeskMacApp;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{deskshared_group_id} /* DeskShared */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(deskshared_children)}
\t\t\t);
\t\t\tname = DeskShared;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{widget["group"]} /* DeskWidget */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(widget_children)}
\t\t\t);
\t\t\tname = DeskWidget;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{config_group_id} /* Config */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{base_xcconfig_ref_id} /* Base.xcconfig */,
\t\t\t\t{widget["entitlements"]} /* DeskAppGroup.entitlements */,
\t\t\t\t{mac_xcconfig_ref_id} /* Mac.xcconfig */,
\t\t\t\t{local_example_xcconfig_ref_id} /* Local.xcconfig.example */,
\t\t\t);
\t\t\tname = Config;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{products_group_id} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ios_product_ref_id} /* Desk.app */,
\t\t\t\t{mac_product_ref_id} /* Desk.app (macOS) */,
\t\t\t\t{widget["product"]} /* DeskWidget.appex */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
{chr(10).join(subgroup_blocks)}
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{ios_target_id} /* Desk */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ios_target_cfg_list_id} /* Build configuration list for PBXNativeTarget "Desk" */;
\t\t\tbuildPhases = (
\t\t\t\t{ios_sources_phase_id} /* Sources */,
\t\t\t\t{ios_frameworks_phase_id} /* Frameworks */,
\t\t\t\t{ios_resources_phase_id} /* Resources */,
\t\t\t\t{widget["embed"]} /* Embed Foundation Extensions */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{widget["dependency"]} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = Desk;
\t\t\tpackageProductDependencies = (
\t\t\t\t{ios_deskcore_prod_dep_id} /* DeskCore */,
\t\t\t\t{ios_swiftterm_prod_dep_id} /* SwiftTerm */,
\t\t\t);
\t\t\tproductName = Desk;
\t\t\tproductReference = {ios_product_ref_id} /* Desk.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{mac_target_id} /* DeskMac */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {mac_target_cfg_list_id} /* Build configuration list for PBXNativeTarget "DeskMac" */;
\t\t\tbuildPhases = (
\t\t\t\t{mac_sources_phase_id} /* Sources */,
\t\t\t\t{mac_frameworks_phase_id} /* Frameworks */,
\t\t\t\t{mac_resources_phase_id} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = DeskMac;
\t\t\tpackageProductDependencies = (
\t\t\t\t{mac_deskcore_prod_dep_id} /* DeskCore */,
\t\t\t\t{mac_swiftterm_prod_dep_id} /* SwiftTerm */,
\t\t\t);
\t\t\tproductName = Desk;
\t\t\tproductReference = {mac_product_ref_id} /* Desk.app (macOS) */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{widget["target"]} /* DeskWidget */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {widget["cfglist"]} /* Build configuration list for PBXNativeTarget "DeskWidget" */;
\t\t\tbuildPhases = (
\t\t\t\t{widget["sources"]} /* Sources */,
\t\t\t\t{widget["frameworks"]} /* Frameworks */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = DeskWidget;
\t\t\tpackageProductDependencies = (
\t\t\t\t{widget["coredep"]} /* DeskCore */,
\t\t\t);
\t\t\tproductName = DeskWidget;
\t\t\tproductReference = {widget["product"]} /* DeskWidget.appex */;
\t\t\tproductType = "com.apple.product-type.app-extension";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{project_id} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1600;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t}};
\t\t\tbuildConfigurationList = {proj_cfg_list_id} /* Build configuration list for PBXProject "Desk" */;
\t\t\tcompatibilityVersion = "Xcode 15.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {main_group_id};
\t\t\tpackageReferences = (
\t\t\t\t{deskcore_pkg_ref_id} /* XCLocalSwiftPackageReference "Packages/DeskCore" */,
\t\t\t\t{swiftterm_pkg_ref_id} /* XCRemoteSwiftPackageReference "SwiftTerm" */,
\t\t\t);
\t\t\tproductRefGroup = {products_group_id} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{ios_target_id} /* Desk */,
\t\t\t\t{mac_target_id} /* DeskMac */,
\t\t\t\t{widget["target"]} /* DeskWidget */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{ios_resources_phase_id} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{ios_assets_build_id} /* Assets.xcassets in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{mac_resources_phase_id} /* Resources (DeskMac) */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{mac_assets_build_id} /* Assets.xcassets in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{ios_sources_phase_id} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(ios_source_build_entries)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{mac_sources_phase_id} /* Sources (DeskMac) */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(mac_source_build_entries)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{widget["sources"]} /* Sources (DeskWidget) */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(widget_source_build_entries)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{widget["dependency"]} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {widget["target"]} /* DeskWidget */;
\t\t\ttargetProxy = {widget["proxy"]} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{proj_debug_cfg_id} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {base_xcconfig_ref_id} /* Base.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 18.0;
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 15.0;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{proj_release_cfg_id} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {base_xcconfig_ref_id} /* Base.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
\t\t\t\tENABLE_NS_ASSERTIONS = NO;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 18.0;
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 15.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t\tVALIDATE_PRODUCT = YES;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ios_target_debug_cfg_id} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {base_xcconfig_ref_id} /* Base.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = Config/DeskAppGroup.entitlements;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = DeskApp/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ios_target_release_cfg_id} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {base_xcconfig_ref_id} /* Base.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = Config/DeskAppGroup.entitlements;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = DeskApp/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
\t\t\t\tSUPPORTS_MACCATALYST = NO;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{mac_target_debug_cfg_id} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {mac_xcconfig_ref_id} /* Mac.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tARCHS = "arm64 x86_64";
\t\t\t\tASSETCATALOG_COMPILER_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = DeskMacApp/DeskMac.entitlements;
\t\t\t\tCOMBINE_HIDPI_IMAGES = YES;
\t\t\t\tENABLE_HARDENED_RUNTIME = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = DeskMacApp/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/../Frameworks",
\t\t\t\t);
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 15.0;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSDKROOT = macosx;
\t\t\t\tSUPPORTED_PLATFORMS = macosx;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{mac_target_release_cfg_id} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {mac_xcconfig_ref_id} /* Mac.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tARCHS = "arm64 x86_64";
\t\t\t\tASSETCATALOG_COMPILER_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = DeskMacApp/DeskMac.entitlements;
\t\t\t\tCOMBINE_HIDPI_IMAGES = YES;
\t\t\t\tENABLE_HARDENED_RUNTIME = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = DeskMacApp/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/../Frameworks",
\t\t\t\t);
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 15.0;
\t\t\t\tONLY_ACTIVE_ARCH = NO;
\t\t\t\tSDKROOT = macosx;
\t\t\t\tSUPPORTED_PLATFORMS = macosx;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
{widget_configurations}
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{proj_cfg_list_id} /* Build configuration list for PBXProject "Desk" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{proj_debug_cfg_id} /* Debug */,
\t\t\t\t{proj_release_cfg_id} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{ios_target_cfg_list_id} /* Build configuration list for PBXNativeTarget "Desk" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ios_target_debug_cfg_id} /* Debug */,
\t\t\t\t{ios_target_release_cfg_id} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{mac_target_cfg_list_id} /* Build configuration list for PBXNativeTarget "DeskMac" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{mac_target_debug_cfg_id} /* Debug */,
\t\t\t\t{mac_target_release_cfg_id} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{widget["cfglist"]} /* Build configuration list for PBXNativeTarget "DeskWidget" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{widget["Debug"]} /* Debug */,
\t\t\t\t{widget["Release"]} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */

/* Begin XCLocalSwiftPackageReference section */
\t\t{deskcore_pkg_ref_id} /* XCLocalSwiftPackageReference "Packages/DeskCore" */ = {{
\t\t\tisa = XCLocalSwiftPackageReference;
\t\t\trelativePath = Packages/DeskCore;
\t\t}};
/* End XCLocalSwiftPackageReference section */

/* Begin XCRemoteSwiftPackageReference section */
\t\t{swiftterm_pkg_ref_id} /* XCRemoteSwiftPackageReference "SwiftTerm" */ = {{
\t\t\tisa = XCRemoteSwiftPackageReference;
\t\t\trepositoryURL = "https://github.com/migueldeicaza/SwiftTerm.git";
\t\t\trequirement = {{
\t\t\t\tkind = upToNextMajorVersion;
\t\t\t\tminimumVersion = 1.99.4;
\t\t\t}};
\t\t}};
/* End XCRemoteSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
\t\t{ios_deskcore_prod_dep_id} /* DeskCore */ = {{
\t\t\tisa = XCSwiftPackageProductDependency;
\t\t\tpackage = {deskcore_pkg_ref_id} /* XCLocalSwiftPackageReference "Packages/DeskCore" */;
\t\t\tproductName = DeskCore;
\t\t}};
\t\t{ios_swiftterm_prod_dep_id} /* SwiftTerm */ = {{
\t\t\tisa = XCSwiftPackageProductDependency;
\t\t\tpackage = {swiftterm_pkg_ref_id} /* XCRemoteSwiftPackageReference "SwiftTerm" */;
\t\t\tproductName = SwiftTerm;
\t\t}};
\t\t{mac_deskcore_prod_dep_id} /* DeskCore */ = {{
\t\t\tisa = XCSwiftPackageProductDependency;
\t\t\tpackage = {deskcore_pkg_ref_id} /* XCLocalSwiftPackageReference "Packages/DeskCore" */;
\t\t\tproductName = DeskCore;
\t\t}};
\t\t{mac_swiftterm_prod_dep_id} /* SwiftTerm */ = {{
\t\t\tisa = XCSwiftPackageProductDependency;
\t\t\tpackage = {swiftterm_pkg_ref_id} /* XCRemoteSwiftPackageReference "SwiftTerm" */;
\t\t\tproductName = SwiftTerm;
\t\t}};
\t\t{widget["coredep"]} /* DeskCore */ = {{
\t\t\tisa = XCSwiftPackageProductDependency;
\t\t\tpackage = {deskcore_pkg_ref_id} /* XCLocalSwiftPackageReference "Packages/DeskCore" */;
\t\t\tproductName = DeskCore;
\t\t}};
/* End XCSwiftPackageProductDependency section */
\t}};
\trootObject = {project_id} /* Project object */;
}}
"""
    return pbx, len(ios_swift_files), len(mac_swift_files)


def generate_xcscheme(target_name: str, target_seed: str, buildable_name: str = "Desk.app") -> str:
    target_id = uid(target_seed)
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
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
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "{buildable_name}"
               BlueprintName = "{target_name}"
               ReferencedContainer = "container:Desk.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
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
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{buildable_name}"
            BlueprintName = "{target_name}"
            ReferencedContainer = "container:Desk.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
</Scheme>
"""


def main() -> None:
    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    SCHEMES_DIR.mkdir(parents=True, exist_ok=True)

    pbx, ios_count, mac_count = generate_pbxproj()
    pbx_path = PROJ_DIR / "project.pbxproj"
    pbx_path.write_text(pbx, encoding="utf-8")

    ios_scheme_path = SCHEMES_DIR / "Desk.xcscheme"
    ios_scheme_path.write_text(generate_xcscheme("Desk", "target:Desk", "Desk.app"), encoding="utf-8")

    mac_scheme_path = SCHEMES_DIR / "DeskMac.xcscheme"
    mac_scheme_path.write_text(generate_xcscheme("DeskMac", "target:DeskMac", "Desk.app"), encoding="utf-8")

    print(
        f"Generated {pbx_path}, {ios_scheme_path}, and {mac_scheme_path} "
        f"({ios_count} iOS Swift files, {mac_count} macOS Swift files)"
    )


if __name__ == "__main__":
    main()
