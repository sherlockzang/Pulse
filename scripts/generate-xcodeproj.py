#!/usr/bin/env python3
"""Generates a clean, valid Pulse.xcodeproj/project.pbxproj (macOS 26.0, Swift 6.0)."""
import os, hashlib, glob, json

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
with open(os.path.join(ROOT, "Config", "version.json"), encoding="utf-8") as f:
    version = json.load(f)
PROJ_DIR = os.path.join(ROOT, "Pulse.xcodeproj")
os.makedirs(PROJ_DIR, exist_ok=True)

def uid(seed: str) -> str:
    return hashlib.sha256(seed.encode("utf-8")).hexdigest()[:24].upper()

def collect_swift(rel):
    base = os.path.join(ROOT, rel)
    out = []
    for p in sorted(glob.glob(os.path.join(base, "**", "*.swift"), recursive=True)):
        out.append(os.path.relpath(p, ROOT).replace("\\", "/"))
    return out

core_files = collect_swift("Sources/PulseCore")
mac_files = collect_swift("Sources/PulseMacServices")
widget_files = collect_swift("Sources/PulseWidgetShared")
app_files = collect_swift("Sources/PulseApp")
test_files = collect_swift("Tests/PulseCoreTests")
resource_files = [
    "Contracts/schema.sql",
    "Contracts/pricing-overrides.json",
    "Config/version.json",
    "Resources/AppIcon.icns",
    "Resources/Localization/en.lproj",
    "Resources/Localization/zh-Hans.lproj",
]

all_sources = core_files + mac_files + widget_files + app_files + test_files

lines = []
lines.append("// !$*UTF8*$!")
lines.append("{")
lines.append("\tarchiveVersion = 1;")
lines.append("\tclasses = {")
lines.append("\t};")
lines.append("\tobjectVersion = 56;")
lines.append("\tobjects = {")

# Build files
lines.append("\n/* Begin PBXBuildFile section */")
build_ids = {}
for target_name, files in [("PulseApp", all_sources[:-len(test_files)] + resource_files), ("PulseCoreTests", core_files + test_files)]:
    for f in files:
        bid = uid(f"bf:{target_name}:{f}")
        fid = uid(f"fr:{f}")
        build_ids[(target_name, f)] = bid
        lines.append(f"\t\t{bid} /* {os.path.basename(f)} */ = {{isa = PBXBuildFile; fileRef = {fid} /* {os.path.basename(f)} */; }};")
lines.append("/* End PBXBuildFile section */")

# File references
lines.append("\n/* Begin PBXFileReference section */")
app_prod_id = uid("prod:Pulse.app")
test_prod_id = uid("prod:PulseCoreTests.xctest")
lines.append(f"\t\t{app_prod_id} /* Pulse.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Pulse.app; sourceTree = BUILT_PRODUCTS_DIR; }};")
lines.append(f"\t\t{test_prod_id} /* PulseCoreTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = PulseCoreTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};")

for f in all_sources + resource_files:
    fid = uid(f"fr:{f}")
    ext = os.path.splitext(f)[1]
    ftype = {
        ".swift": "sourcecode.swift",
        ".sql": "text",
        ".json": "text.json",
        ".icns": "image.icns",
        ".lproj": "folder",
    }.get(ext, "text")
    lines.append(f"\t\t{fid} /* {os.path.basename(f)} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; path = \"{f}\"; sourceTree = SOURCE_ROOT; }};")
lines.append("/* End PBXFileReference section */")

# Groups
root_grp = uid("grp:root")
src_grp = uid("grp:sources")
res_grp = uid("grp:resources")
prod_grp = uid("grp:products")
tst_grp = uid("grp:tests")

lines.append("\n/* Begin PBXGroup section */")
lines.append(f"\t\t{root_grp} = {{ isa = PBXGroup; children = ( {src_grp}, {tst_grp}, {res_grp}, {prod_grp} ); sourceTree = \"<group>\"; }};")
src_children = ", ".join(uid(f"fr:{f}") for f in core_files + mac_files + widget_files + app_files)
tst_children = ", ".join(uid(f"fr:{f}") for f in test_files)
res_children = ", ".join(uid(f"fr:{f}") for f in resource_files)
lines.append(f"\t\t{src_grp} /* Sources */ = {{ isa = PBXGroup; children = ( {src_children} ); name = Sources; sourceTree = \"<group>\"; }};")
lines.append(f"\t\t{tst_grp} /* Tests */ = {{ isa = PBXGroup; children = ( {tst_children} ); name = Tests; sourceTree = \"<group>\"; }};")
lines.append(f"\t\t{res_grp} /* Resources */ = {{ isa = PBXGroup; children = ( {res_children} ); name = Resources; sourceTree = \"<group>\"; }};")
lines.append(f"\t\t{prod_grp} /* Products */ = {{ isa = PBXGroup; children = ( {app_prod_id}, {test_prod_id} ); name = Products; sourceTree = \"<group>\"; }};")
lines.append("/* End PBXGroup section */")

# Build phases
app_src_phase = uid("phase:app:sources")
app_res_phase = uid("phase:app:resources")
app_fw_phase = uid("phase:app:frameworks")
tst_src_phase = uid("phase:tst:sources")
tst_fw_phase = uid("phase:tst:frameworks")

lines.append("\n/* Begin PBXSourcesBuildPhase section */")
app_src_list = ", ".join(build_ids[("PulseApp", f)] for f in core_files + mac_files + widget_files + app_files)
tst_src_list = ", ".join(build_ids[("PulseCoreTests", f)] for f in core_files + test_files)
lines.append(f"\t\t{app_src_phase} = {{ isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ( {app_src_list} ); runOnlyForDeploymentPostprocessing = 0; }};")
lines.append(f"\t\t{tst_src_phase} = {{ isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ( {tst_src_list} ); runOnlyForDeploymentPostprocessing = 0; }};")
lines.append("/* End PBXSourcesBuildPhase section */")

lines.append("\n/* Begin PBXResourcesBuildPhase section */")
app_res_list = ", ".join(build_ids[("PulseApp", f)] for f in resource_files)
lines.append(f"\t\t{app_res_phase} = {{ isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ( {app_res_list} ); runOnlyForDeploymentPostprocessing = 0; }};")
lines.append("/* End PBXResourcesBuildPhase section */")

lines.append("\n/* Begin PBXFrameworksBuildPhase section */")
lines.append(f"\t\t{app_fw_phase} = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};")
lines.append(f"\t\t{tst_fw_phase} = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};")
lines.append("/* End PBXFrameworksBuildPhase section */")

# Targets
app_tgt = uid("tgt:PulseApp")
tst_tgt = uid("tgt:PulseCoreTests")
app_cfg_list = uid("cfglist:PulseApp")
tst_cfg_list = uid("cfglist:PulseCoreTests")
proj_cfg_list = uid("cfglist:proj")
proj_id = uid("proj:Pulse")

lines.append("\n/* Begin PBXNativeTarget section */")
lines.append(f"\t\t{app_tgt} /* Pulse */ = {{ isa = PBXNativeTarget; buildConfigurationList = {app_cfg_list}; buildPhases = ( {app_src_phase}, {app_fw_phase}, {app_res_phase} ); buildRules = (); dependencies = (); name = Pulse; productName = Pulse; productReference = {app_prod_id}; productType = \"com.apple.product-type.application\"; }};")
lines.append(f"\t\t{tst_tgt} /* PulseCoreTests */ = {{ isa = PBXNativeTarget; buildConfigurationList = {tst_cfg_list}; buildPhases = ( {tst_src_phase}, {tst_fw_phase} ); buildRules = (); dependencies = (); name = PulseCoreTests; productName = PulseCoreTests; productReference = {test_prod_id}; productType = \"com.apple.product-type.bundle.unit-test\"; }};")
lines.append("/* End PBXNativeTarget section */")

# Project
lines.append("\n/* Begin PBXProject section */")
lines.append(f"\t\t{proj_id} /* Project object */ = {{ isa = PBXProject; attributes = {{ BuildIndependentTargetsInParallel = 1; LastSwiftUpdateCheck = 2600; LastUpgradeCheck = 2600; }}; buildConfigurationList = {proj_cfg_list}; compatibilityVersion = \"Xcode 14.0\"; developmentRegion = \"zh-Hans\"; hasScannedForEncodings = 0; knownRegions = ( en, \"zh-Hans\", Base ); mainGroup = {root_grp}; productRefGroup = {prod_grp}; projectDirPath = \"\"; projectRoot = \"\"; targets = ( {app_tgt}, {tst_tgt} ); }};")
lines.append("/* End PBXProject section */")

# Configurations
lines.append("\n/* Begin XCBuildConfiguration section */")
def add_cfg(cid, name, settings):
    s = " ".join(f'{k} = "{v}";' for k, v in settings.items())
    lines.append(f"\t\t{cid} /* {name} */ = {{ isa = XCBuildConfiguration; buildSettings = {{ {s} }}; name = {name}; }};")

base_settings = {
    "MACOSX_DEPLOYMENT_TARGET": "26.0",
    "SDKROOT": "macosx",
    "SWIFT_VERSION": "6.0",
    "ARCHS": "arm64",
}
for mode in ["Debug", "Release"]:
    add_cfg(uid(f"cfg:proj:{mode}"), mode, base_settings)
    app_s = dict(base_settings, PRODUCT_BUNDLE_IDENTIFIER="com.pulse.menubar", PRODUCT_NAME="Pulse", MARKETING_VERSION=version["marketingVersion"], CURRENT_PROJECT_VERSION=str(version["buildNumber"]), OTHER_LDFLAGS="-lsqlite3 -framework CoreServices", FRAMEWORK_SEARCH_PATHS="$(PROJECT_DIR)/Vendor/Sparkle/Sparkle.xcframework/macos-arm64_x86_64", LD_RUNPATH_SEARCH_PATHS="@executable_path/../Frameworks")
    add_cfg(uid(f"cfg:app:{mode}"), mode, app_s)
    tst_s = dict(base_settings, PRODUCT_BUNDLE_IDENTIFIER="com.pulse.tests", PRODUCT_NAME="PulseCoreTests", OTHER_LDFLAGS="-lsqlite3")
    add_cfg(uid(f"cfg:tst:{mode}"), mode, tst_s)
lines.append("/* End XCBuildConfiguration section */")

lines.append("\n/* Begin XCConfigurationList section */")
for cid, base_name in [(proj_cfg_list, "proj"), (app_cfg_list, "app"), (tst_cfg_list, "tst")]:
    d = uid(f"cfg:{base_name}:Debug")
    r = uid(f"cfg:{base_name}:Release")
    lines.append(f"\t\t{cid} = {{ isa = XCConfigurationList; buildConfigurations = ( {d}, {r} ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};")
lines.append("/* End XCConfigurationList section */")

lines.append("\t};")
lines.append(f"\trootObject = {proj_id};")
lines.append("}")

pbx_path = os.path.join(PROJ_DIR, "project.pbxproj")
with open(pbx_path, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
print(f"Wrote {pbx_path} ({len(all_sources)} Swift files, {len(resource_files)} resources)")
