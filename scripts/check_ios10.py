#!/usr/bin/env python3
"""Inspect unsigned iOS products and optional Xcode device estimates locally."""
import argparse
from decimal import Decimal
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

from measure_product01 import thinning

ROOT = Path(__file__).resolve().parents[1]
APP_ID = "app.spector.passenger"
MAP_GROUPS = ("SpectorAtlas", "SpectorRouting")
COPIED_GROUPS = ("SpectorPlaces", "SpectorVision", "SpectorNavigation", "DrivePacked")
GROUPS = MAP_GROUPS + COPIED_GROUPS
SMOKE = "SpectorUITests/HomeVisualTests/testUnpairedLaunchDoesNotEnterDemo"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(1 << 20), b""):
            digest.update(part)
    return digest.hexdigest()


def amount(text):
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*(B|bytes?|KB|MB|GB|KiB|MiB|GiB)", text, re.I)
    require(m, f"Unknown Xcode size or unit: {text}")
    unit = m[2].lower()
    n = Decimal(m[1]) * (1024 if "ib" in unit else 1000) ** "bkmg".index(unit[0])
    require(n > 0, "Zero app size")
    return int(n.to_integral_value(rounding="ROUND_CEILING"))


def sizes(path):
    # Only device-specific App size lines. Universal and ODR totals are separate.
    variants = thinning(path)
    # Refuse competing sizes for one variant. A repeated field must not
    # mask a larger download earlier in the same report.
    fields = [line.partition(":")[0].strip().lower()
              for line in path.read_text(encoding="utf-8-sig").splitlines()]
    require(fields.count("app size") == fields.count("supported variant descriptors") == len(variants),
            "Duplicate or incomplete device measurements")
    phones = []
    seen = set()
    for row in variants:
        name, device = row["variant"], row.get("supported", "")
        require(name and name not in seen and device, "Incomplete or duplicate variant")
        seen.add(name)
        if not re.search("iPhone", device, re.I):
            continue
        require(not re.search("universal", device, re.I) and re.search(r"\biPhone\d+,\d+\b", device, re.I),
                f"Unrecognized iPhone variant {name}")
        part = row["app"]
        compressed = amount(part["compressed"])
        expanded = amount(part["uncompressed"])
        require(compressed <= expanded, f"Inconsistent sizes for {name}")
        phones.append(dict(row, download_bytes_from_rounded_value=compressed,
                           installed_bytes_from_rounded_value=expanded))
    require(phones, "No supported iPhone descriptor in the App Thinning Size Report")
    worst = max(p["download_bytes_from_rounded_value"] for p in phones)
    return dict(sha256=sha(path), source="provided_xcode_report_only",
                build_identity_confirmed=False, variants=phones,
                excluded_variant_count=len(variants)-len(phones),
                download_budget=("above_maximum" if worst > 200_000_000 else
                                 "above_target" if worst > 150_000_000 else "within_target"),
                rounded_xcode_estimates=True)


def plist(path):
    data = path.read_bytes()
    if path.suffix == ".strings" and not data.startswith((b"bplist", b"<?xml")):
        data = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", str(path)])
    result = plistlib.loads(data)
    require(isinstance(result, dict), f"Bad plist in {path}")
    return result


def file_tree(folder):
    require(folder.is_dir() and not folder.is_symlink(), f"Expected folder {folder}")
    entries = {}
    for path in folder.rglob("*"):
        require(not path.is_symlink(), f"Unexpected link {path}")
        if path.is_file() and path.name != ".DS_Store":
            entries[str(path.relative_to(folder))] = sha(path)
    require(entries, f"Empty {folder}")
    return entries


def verify_maps(resources, app):
    # Keep standalone --thinning usable independently of Xcode build phases.
    from stage_maps11 import verify
    return verify(resources, app)


def inspect_product(app, expected_platform, resources):
    """Check a full Release app. Device and simulator are inspected separately."""
    require(expected_platform in ("iPhoneOS", "iPhoneSimulator"), "Wrong platform")
    widget = app / "PlugIns/SpectorRideWidget.appex"
    require(app.name == "Spector.app" and not app.is_symlink(), "Wrong application directory")
    require(list(app.rglob("*.appex")) == [widget], "Missing widget or extra extension")
    host, extension = plist(app/"Info.plist"), plist(widget/"Info.plist")
    for bundle, metadata, identity, kind in [(app, host, APP_ID, "APPL"),
                                               (widget, extension, APP_ID+".RideActivity", "XPC!")]:
        require(metadata.get("CFBundleIdentifier") == identity and
                metadata.get("CFBundlePackageType") == kind and
                metadata.get("CFBundleSupportedPlatforms") == [expected_platform],
                f"Unexpected {bundle.name} identity or platform")
        exe = bundle/bundle.stem
        require(metadata.get("CFBundleExecutable") == exe.name and os.access(exe, os.X_OK) and
                exe.is_file() and exe.stat().st_size > 0, f"Missing {exe}")
        require((bundle/"Assets.car").stat().st_size > 0, f"Missing asset catalog in {bundle}")
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        value = host.get(key)
        require(value and value == extension.get(key) and re.fullmatch(r"\d+(?:\.\d+){0,2}", value),
                f"Unresolved or mismatched {key}")
    require(host.get("NSSupportsLiveActivities") is True and
            extension["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension",
            "Live Activity configuration missing")
    require(host.get("NSLocationWhenInUseUsageDescription") and
            "NSLocalNetworkUsageDescription" not in host and
            not host.get("NSAppTransportSecurity", {}).get("NSAllowsArbitraryLoads"),
            "Release permissions differ from the intended configuration")
    require(plist(app/"PrivacyInfo.xcprivacy") == plist(resources/"PrivacyInfo.xcprivacy"),
            "Privacy manifest changed or absent")
    require((app/"default.metallib").stat().st_size > 0, "No compiled Drive shader library")

    logical = widget_size = 0
    for path in app.rglob("*"):
        require(not path.is_symlink(), f"Link in Release bundle: {path}")
        require(path.name not in {"stand.json", "origin.txt", "offline.zip", "offline.sha256", "SpectorDrive"} and
                path.suffix.lower() not in {".xctest", ".xcresult", ".p8", ".p12", ".zip"},
                f"Unexpected test or private artifact {path}")
        if widget in path.parents:
            require(path.name not in GROUPS and path.name != "MapLibre.framework" and
                    path.suffix.lower() not in {".mbtiles", ".sgr", ".sgrz", ".sdz", ".pbf", ".metallib"},
                    f"Main app resource inside widget: {path}")
        if path.is_file():
            logical += path.stat().st_size
            if widget in path.parents:
                widget_size += path.stat().st_size
    counts = verify_maps(resources, app)
    require(set(counts) == set(MAP_GROUPS) and all(n > 0 for n in counts.values()),
            "Incomplete staged maps")
    for name in COPIED_GROUPS:
        assets = file_tree(resources/name)
        if name == "DrivePacked":
            require(set(assets) == {"SHA256SUMS", "drive.sdz"}, "Incorrect Drive archive layout")
        require(assets == file_tree(app/name), f"Packaged files differ from source in {name}")
        counts[name] = len(assets)
    for locale in ("en.lproj", "ar.lproj", "ru.lproj"):
        labels = plist(resources/locale/"Localizable.strings")
        require(labels and labels == plist(app/locale/"Localizable.strings") ==
                plist(widget/locale/"Localizable.strings"), f"Translations differ for {locale}")
        require(plist(app/locale/"InfoPlist.strings").get("NSLocationWhenInUseUsageDescription"),
                f"Missing location message for {locale}")
    return dict(platform=expected_platform, version=host["CFBundleShortVersionString"],
                build=host["CFBundleVersion"], resource_file_counts=counts,
                logical_app_bundle_bytes_including_widget=logical,
                logical_widget_bundle_bytes=widget_size, download_bytes=None, installed_bytes=None)


def select_device(inventory):
    candidates = []
    for runtime in inventory["runtimes"]:
        identifier = runtime["identifier"]
        if not runtime.get("isAvailable") or ".iOS-" not in identifier:
            continue
        version = tuple(int(v) for v in runtime["version"].split("."))
        if version < (17,):
            continue
        types = {d["identifier"] if isinstance(d, dict) else d
                 for d in runtime.get("supportedDeviceTypes", [])}
        if not types:
            types = {d.get("deviceTypeIdentifier", "") for d in inventory["devices"].get(identifier, [])
                     if d.get("isAvailable")}
        for kind in types:
            if ".iPhone-" in kind:
                candidates.append((version, tuple(map(int, re.findall(r"\d+", kind))),
                                   "Pro" in kind, identifier, kind))
    require(candidates, "No supported iPhone simulator runtime and device type")
    return max(candidates)[-2:]


def summarize(summary, smoke=False):
    fields = ("totalTestCount", "passedTests", "failedTests", "skippedTests")
    totals = {k: summary[k] for k in fields}
    require(all(type(n) is int and n >= 0 for n in totals.values()) and
            summary.get("result") == "Passed" and totals["passedTests"] == totals["totalTestCount"] > 0 and
            totals["failedTests"] == totals["skippedTests"] == 0 and
            not summary.get("expectedFailures") and (not smoke or totals["passedTests"] == 1),
            f"Tests failed, skipped or incomplete: {totals}")
    return totals


def verify(out, report):
    require(sys.platform == "darwin", "macOS and Xcode are required. No iOS build was attempted.")
    require(sys.version_info >= (3, 9), "Use Python 3.9+")
    steps = report["steps"]

    def run(name, args, cwd=ROOT, capture=False):
        print(f"Checking {name}", flush=True)
        steps[name] = "running"
        log = out/(name+".log")
        with log.open("wb") as f:
            result = subprocess.run(args, cwd=cwd, stdout=f, stderr=subprocess.PIPE if capture else subprocess.STDOUT)
        if result.stderr:
            (out/(name+".stderr")).write_bytes(result.stderr)
        require(result.returncode == 0, f"{name} failed, see {log}")
        steps[name] = "completed"
        if capture:
            return log.read_text()

    details = run("xcode", ["xcodebuild", "-version"], capture=True).strip()
    report["xcode"] = details
    match = re.match(r"Xcode (\d+)", details)
    require(match and int(match[1]) >= 26, "Select Xcode 26+ to match the repository's archive workflow")
    run("preflight", ["bash", "scripts/preflight_macos.sh"])
    run("project", [sys.executable, "-E", "-B", "scripts/validate_project.py"])
    run("drive_pack", [sys.executable, "-E", "-B", "scripts/pack_drive11.py"])
    inventory = json.loads(run("simulators", ["xcrun", "simctl", "list", "--json"], capture=True))
    runtime, phone = select_device(inventory)
    report["simulator"] = dict(runtime=runtime, device=phone)

    # Xcode writes workspace state and Package.resolved. Use a fresh project
    # copy, isolated DerivedData and a newly created simulator for each run.
    with tempfile.TemporaryDirectory(dir=out) as work:
        project = Path(work)
        for folder in ("Shared", "Spector", "SpectorTests", "SpectorUITests", "SpectorRideWidget", "Spector.xcodeproj"):
            shutil.copytree(ROOT/folder, project/folder, ignore=shutil.ignore_patterns("xcuserdata", ".DS_Store"))
        (project/"scripts").mkdir()
        for name in ("stage_maps11.py", "road_pack11.py"):
            shutil.copy2(ROOT/"scripts"/name, project/"scripts"/name)
        args = ["-project", "Spector.xcodeproj", "-derivedDataPath", str(project/"DerivedData"),
                "-clonedSourcePackagesDirPath", str(project/"Packages")]
        run("dependencies", ["xcodebuild", "-resolvePackageDependencies", "-scheme", "Spector", *args], project)
        common = [*args, "-disableAutomaticPackageResolution", "CODE_SIGNING_ALLOWED=NO",
                  "CODE_SIGNING_REQUIRED=NO", "COMPILER_INDEX_STORE_ENABLE=NO"]

        def build(key, destination, platform_name, directory):
            run(key, ["xcodebuild", "build", "-scheme", "Spector", "-configuration", "Release",
                      "-destination", destination, *common], project)
            app = project/"DerivedData/Build/Products"/directory/"Spector.app"
            report["products"][key] = inspect_product(app, platform_name, ROOT/"Spector/Resources")

        build("release_device", "generic/platform=iOS", "iPhoneOS", "Release-iphoneos")
        identifier = run("create", ["xcrun", "simctl", "create", "Spector-"+uuid.uuid4().hex,
                                    phone, runtime], capture=True).strip()
        require(str(uuid.UUID(identifier)) == identifier.lower(), "Simulator creation returned no UUID")
        try:
            destination = "platform=iOS Simulator,id="+identifier
            build("release_simulator", destination, "iPhoneSimulator", "Release-iphonesimulator")
            # Only the unpaired launch smoke works without Debug hooks. The
            # complete suites require @testable and isolated demo services.
            for name, scheme, config in (("release_launch", "SpectorVisualQA", "Release"),
                                         ("debug_tests", "Spector", "Debug"),
                                         ("debug_ui", "SpectorVisualQA", "Debug")):
                bundle = out/(name+".xcresult")
                smoke = name == "release_launch"
                selection = ["-only-testing:"+SMOKE] if smoke else []
                run(name, ["xcodebuild", "test", "-scheme", scheme, "-configuration", config,
                           "-destination", destination, "-parallel-testing-enabled", "NO",
                           "-resultBundlePath", str(bundle), *selection, *common], project)
                raw = run(name+"_summary", ["xcrun", "xcresulttool", "get", "test-results", "summary",
                                            "--path", str(bundle)], capture=True)
                report["tests"][name] = summarize(json.loads(raw), smoke)
        finally:
            subprocess.run(["xcrun", "simctl", "shutdown", identifier], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL)
            run("delete_temporary_simulator", ["xcrun", "simctl", "delete", identifier])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", action="store_true", help="Build and test locally on macOS")
    parser.add_argument("--out", type=Path, help="New output directory outside the repository")
    parser.add_argument("--thinning", type=Path, help="Optional Xcode App Thinning Size Report.txt")
    args = parser.parse_args()
    if not args.verify:
        if args.out or not args.thinning:
            parser.error("Use --thinning PATH, or run bash scripts/verify_ios10.sh")
        try:
            result = sizes(args.thinning)
        except (ValueError, OSError) as error:
            parser.error(str(error))
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 3 if result["download_budget"] == "above_maximum" else 0

    if args.out:
        out = args.out.expanduser().resolve()
        if ROOT in out.parents or out.exists():
            parser.error("Use a new --out directory outside the repository")
        out.mkdir(mode=0o700, parents=True)
    else:
        out = Path(tempfile.mkdtemp(prefix="Spector-iOS10-")).resolve()
    print("Local report:", out/"report.json", flush=True)
    report = dict(status="incomplete", host=platform.system(), steps={}, products={}, tests={},
                  thinning_estimates=None, physical_iphone_checked=False, distribution_verified=False,
                  signed=False, uploaded=False)
    try:
        verify(out, report)
        if args.thinning:
            report["thinning_estimates"] = sizes(args.thinning)
            if report["thinning_estimates"]["download_budget"] == "above_maximum":
                report["status"] = "above_download_limit"
                return 3
        report["status"] = "local_build_and_tests_passed"
        return 0
    except Exception as error:
        for stage, state in report["steps"].items():
            if state == "running":
                report["steps"][stage] = "failed"
        report["status"] = "blocked" if sys.platform != "darwin" else "failed"
        report["error"] = str(error)
        print(str(error), file=sys.stderr)
        return 2 if report["status"] == "blocked" else 1
    finally:
        (out/"report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n")
        print("Result:", report["status"], flush=True)


if __name__ == "__main__":
    sys.exit(main())
