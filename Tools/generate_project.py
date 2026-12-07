#!/usr/bin/env python3
"""Deterministic Xcode project generator for ERideKitDashBoard (ERideDash).

Usage:
  python3 Tools/generate_project.py          # Generate / update ERideKitDashBoard.xcodeproj
  python3 Tools/generate_project.py --check  # Verify project.pbxproj & scheme are up to date (exit 0/1)
"""
import argparse
import hashlib
import json
import pathlib
import sys
from typing import Dict, List, Sequence, Tuple

ROOT = pathlib.Path(__file__).resolve().parents[1]
PROJECT_NAME = "ERideKitDashBoard"
PROJECT_DIR = ROOT / f"{PROJECT_NAME}.xcodeproj"
SCHEME_FILENAME = f"{PROJECT_NAME}.xcscheme"

LOCAL_PACKAGE_PATH = "Packages/ERideKit"
ERIDEKIT_PRODUCTS = [
    "CKCP",
    "ERideDomain",
    "ERideRadio",
    "ERideCore",
    "ERideRendering",
    "ERideNavigation",
    "ERidePreviewServer",
    "PluginBatteryANTBMS",
    "PluginBatteryDalyBMS",
    "PluginBatteryJKBMS",
    "PluginControllerFarDriver",
    "PluginControllerLingbo",
    "PluginVehicleNinebot",
    "PluginVehicleM365",
    "PluginVehicleOpenCAN",
    "PluginDisplayNinebot",
    "PluginDisplayZeeho",
    "PluginDisplayOpenCast",
]


def uid(name: str) -> str:
    return hashlib.sha1(name.encode("utf-8")).hexdigest()[:24].upper()


def q(value: str) -> str:
    return json.dumps(str(value))


def collect_app_sources(exclude_prefixes: Sequence[str]) -> List[pathlib.Path]:
    base = ROOT / "App"
    norm_excludes = [p.strip("/") for p in exclude_prefixes if p.strip("/")]
    results: List[pathlib.Path] = []
    for path in base.rglob("*"):
        if not path.is_file() or path.name.startswith("."):
            continue
        if path.suffix not in {".swift", ".c", ".m"}:
            continue
        rel = str(path.relative_to(ROOT)).replace("\\", "/")
        if any(rel == ex or rel.startswith(ex + "/") for ex in norm_excludes):
            continue
        results.append(path)
    return sorted(results)


def render_project_files(exclude_prefixes: Sequence[str] = ()) -> Tuple[str, str, int]:
    objects: List[str] = []

    def add(key: str, value: str) -> str:
        ident = uid(key)
        objects.append(f"\t\t{ident} = {{ {value} }};")
        return ident

    app_sources = collect_app_sources(exclude_prefixes)

    app_refs: List[str] = []
    app_builds: List[str] = []
    for path in app_sources:
        rel = str(path.relative_to(ROOT)).replace("\\", "/")
        ftype = {".swift": "sourcecode.swift", ".c": "sourcecode.c.c", ".m": "sourcecode.c.objc"}[path.suffix]
        ref = add("ref:" + rel, f'isa = PBXFileReference; lastKnownFileType = {ftype}; path = {q(rel)}; sourceTree = "<group>";')
        app_refs.append(ref)
        app_builds.append(add("build:" + rel, f"isa = PBXBuildFile; fileRef = {ref};"))

    # Support & Configuration files
    extra_app_refs: List[str] = []
    for rel, ftype in [
        ("App/Info.plist", "text.plist.xml"),
        ("App/ERideKitDashBoard.entitlements", "text.plist.entitlements"),
    ]:
        if (ROOT / rel).exists():
            extra_app_refs.append(
                add("ref:" + rel, f'isa = PBXFileReference; lastKnownFileType = {ftype}; path = {q(rel)}; sourceTree = "<group>";')
            )

    resource_builds: List[str] = []
    assets_ref = add(
        "ref:App/Assets.xcassets",
        'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = "App/Assets.xcassets"; sourceTree = "<group>";',
    )
    extra_app_refs.append(assets_ref)
    resource_builds.append(add("build:App/Assets.xcassets", f"isa = PBXBuildFile; fileRef = {assets_ref};"))

    base_xcconfig_ref = add(
        "ref:Config/Base.xcconfig",
        'isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = "Config/Base.xcconfig"; sourceTree = "<group>";',
    )
    config_children = [base_xcconfig_ref]
    if (ROOT / "Config/Local.xcconfig.example").exists():
        config_children.append(
            add(
                "ref:Config/Local.xcconfig.example",
                'isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = "Config/Local.xcconfig.example"; sourceTree = "<group>";',
            )
        )

    # Local SwiftPM package reference & product dependencies
    local_pkg_ref = add(
        f"pkg:{LOCAL_PACKAGE_PATH}",
        f'isa = XCLocalSwiftPackageReference; relativePath = {q(LOCAL_PACKAGE_PATH)};',
    )

    pkg_product_deps: List[str] = []
    framework_builds: List[str] = []
    for product in ERIDEKIT_PRODUCTS:
        dep_id = add(
            f"pkgdep:{product}",
            f'isa = XCSwiftPackageProductDependency; package = {local_pkg_ref}; productName = {q(product)};',
        )
        pkg_product_deps.append(dep_id)
        framework_builds.append(
            add(f"pkgbuild:{product}", f"isa = PBXBuildFile; productRef = {dep_id};")
        )

    app_product = add(
        "product:app",
        f'isa = PBXFileReference; explicitFileType = wrapper.application; path = "{PROJECT_NAME}.app"; sourceTree = BUILT_PRODUCTS_DIR;',
    )

    products_group = add("group:products", f'isa = PBXGroup; name = Products; children = ({app_product}); sourceTree = "<group>";')
    app_group = add("group:app", f'isa = PBXGroup; name = App; children = ({", ".join(app_refs + extra_app_refs)}); sourceTree = "<group>";')
    config_group = add("group:config", f'isa = PBXGroup; name = Config; children = ({", ".join(config_children)}); sourceTree = "<group>";')
    main_group = add("group:main", f'isa = PBXGroup; children = ({app_group}, {config_group}, {products_group}); sourceTree = "<group>";')

    # Build phases
    app_sources_phase = add(
        "phase:app:sources",
        f"isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({', '.join(app_builds)}); runOnlyForDeploymentPostprocessing = 0;",
    )
    app_frameworks_phase = add(
        "phase:app:frameworks",
        f"isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({', '.join(framework_builds)}); runOnlyForDeploymentPostprocessing = 0;",
    )
    app_resources_phase = add(
        "phase:app:resources",
        f"isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({', '.join(resource_builds)}); runOnlyForDeploymentPostprocessing = 0;",
    )

    # Build settings (NEVER write DEVELOPMENT_TEAM into project.pbxproj; Config/Base.xcconfig supplies PRODUCT_BUNDLE_IDENTIFIER and includes optional Local.xcconfig)
    app_common: Dict[str, str] = {
        "ASSETCATALOG_COMPILER_ACCENT_COLOR_NAME": "AccentColor",
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CODE_SIGN_ENTITLEMENTS": "App/ERideKitDashBoard.entitlements",
        "CURRENT_PROJECT_VERSION": "1",
        "ENABLE_APP_SANDBOX": "NO",
        "ENABLE_DEBUG_DYLIB": "NO",
        "ENABLE_PREVIEWS": "YES",
        "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": "App/Info.plist",
        "IPHONEOS_DEPLOYMENT_TARGET": "16.0",
        "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/Frameworks",
        "MARKETING_VERSION": "1.0.0",
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "SDKROOT": "iphoneos",
        "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
        "SWIFT_EMIT_LOC_STRINGS": "NO",
        "SWIFT_VERSION": "5.0",
        "TARGETED_DEVICE_FAMILY": "1,2",
    }

    def build_config_list(prefix: str, base_settings: Dict[str, str], is_app: bool = False) -> str:
        cfgs: List[str] = []
        for name in ["Debug", "Release"]:
            s = dict(base_settings)
            if is_app:
                s["ENABLE_TESTABILITY"] = "YES" if name == "Debug" else "NO"
                s["SWIFT_OPTIMIZATION_LEVEL"] = "-Onone" if name == "Debug" else "-O"
                s["DEBUG_INFORMATION_FORMAT"] = "dwarf" if name == "Debug" else "dwarf-with-dsym"
                s["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUG" if name == "Debug" else ""
            body = " ".join(f"{k} = {q(v)};" for k, v in sorted(s.items()))
            base_cfg_clause = f"baseConfigurationReference = {base_xcconfig_ref}; " if is_app else ""
            cfgs.append(
                add(
                    f"cfg:{prefix}:{name}",
                    f"isa = XCBuildConfiguration; {base_cfg_clause}buildSettings = {{ {body} }}; name = {name};",
                )
            )
        return add(
            f"cfglist:{prefix}",
            f"isa = XCConfigurationList; buildConfigurations = ({', '.join(cfgs)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;",
        )

    project_cfglist = build_config_list("project", {"CLANG_ENABLE_MODULES": "YES", "SDKROOT": "iphoneos"}, is_app=False)
    app_cfglist = build_config_list("app", app_common, is_app=True)

    app_target = add(
        "target:app",
        (
            f'isa = PBXNativeTarget; buildConfigurationList = {app_cfglist}; '
            f'buildPhases = ({app_sources_phase}, {app_frameworks_phase}, {app_resources_phase}); '
            f'buildRules = (); dependencies = (); name = {PROJECT_NAME}; '
            f'packageProductDependencies = ({", ".join(pkg_product_deps)}); '
            f'productName = {PROJECT_NAME}; productReference = {app_product}; '
            f'productType = "com.apple.product-type.application";'
        ),
    )

    project_id = add(
        "project:root",
        (
            f'isa = PBXProject; attributes = {{ LastUpgradeCheck = 2720; TargetAttributes = {{ {app_target} = {{ CreatedOnToolsVersion = 27.2; }}; }}; }}; '
            f'buildConfigurationList = {project_cfglist}; compatibilityVersion = "Xcode 14.0"; '
            f'developmentRegion = zh_CN; knownRegions = (zh_CN, en, Base); '
            f'mainGroup = {main_group}; packageReferences = ({local_pkg_ref}); '
            f'productRefGroup = {products_group}; projectDirPath = ""; projectRoot = ""; '
            f'targets = ({app_target});'
        ),
    )

    pbxproj = (
        "// !$*UTF8*$!\n"
        "{\n"
        "\tarchiveVersion = 1;\n"
        "\tclasses = {\n"
        "\t};\n"
        "\tobjectVersion = 56;\n"
        "\tobjects = {\n"
        + "\n".join(objects)
        + "\n\t};\n"
        f"\trootObject = {project_id};\n"
        "}\n"
    )

    app_ref_xml = (
        f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_target}" '
        f'BuildableName="{PROJECT_NAME}.app" BlueprintName="{PROJECT_NAME}" '
        f'ReferencedContainer="container:{PROJECT_NAME}.xcodeproj"/>'
    )

    scheme_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2720" version="1.3">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            {app_ref_xml}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {app_ref_xml}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {app_ref_xml}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration="Debug"/>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
"""
    return pbxproj, scheme_xml, len(app_sources)


def check_project(expected_pbx: str, expected_scheme: str) -> int:
    pbx_path = PROJECT_DIR / "project.pbxproj"
    schemes_dir = PROJECT_DIR / "xcshareddata" / "xcschemes"
    scheme_path = schemes_dir / SCHEME_FILENAME

    drifts: List[str] = []
    if not pbx_path.exists():
        drifts.append(f"Missing {pbx_path.relative_to(ROOT)}")
    elif pbx_path.read_text(encoding="utf-8") != expected_pbx:
        drifts.append(f"Out of sync: {pbx_path.relative_to(ROOT)}")

    if not scheme_path.exists():
        drifts.append(f"Missing {scheme_path.relative_to(ROOT)}")
    elif scheme_path.read_text(encoding="utf-8") != expected_scheme:
        drifts.append(f"Out of sync: {scheme_path.relative_to(ROOT)}")

    if schemes_dir.exists():
        extra = [p.name for p in schemes_dir.glob("*.xcscheme") if p.name != SCHEME_FILENAME]
        if extra:
            drifts.append(f"Unexpected schemes in {schemes_dir.relative_to(ROOT)}: {', '.join(sorted(extra))}")

    if drifts:
        for d in drifts:
            print(f"[generate_project --check] FAIL: {d}", file=sys.stderr)
        return 1

    print(f"[generate_project --check] OK: {PROJECT_DIR.name} is synchronized.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or verify ERideKitDashBoard.xcodeproj.")
    parser.add_argument("--check", action="store_true", help="Exit 0 if generated output matches disk, 1 otherwise.")
    parser.add_argument(
        "--exclude-prefix",
        action="append",
        default=[],
        help="Optional relative directory prefix under App/ to exclude (for staged verification only).",
    )
    args = parser.parse_args()

    pbx, scheme, count = render_project_files(args.exclude_prefix)

    if args.check:
        return check_project(pbx, scheme)

    PROJECT_DIR.mkdir(exist_ok=True)
    schemes_dir = PROJECT_DIR / "xcshareddata" / "xcschemes"
    schemes_dir.mkdir(parents=True, exist_ok=True)
    for stale in schemes_dir.glob("*.xcscheme"):
        if stale.name != SCHEME_FILENAME:
            stale.unlink()

    (PROJECT_DIR / "project.pbxproj").write_text(pbx, encoding="utf-8")
    (schemes_dir / SCHEME_FILENAME).write_text(scheme, encoding="utf-8")
    print(f"Generated {PROJECT_DIR.name} ({count} app source files, {len(ERIDEKIT_PRODUCTS)} ERideKit products)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
