#!/usr/bin/env python3
"""Unit tests for the local iOS verifier. Never start Xcode, Apple services or a simulator."""
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import check_ios10 as checks


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else plistlib.dumps(data, fmt=plistlib.FMT_BINARY))


class ProductFixtures(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.sources = self.tmp/"sources"
        self.app = self.tmp/"Spector.app"
        self.widget = self.app/"PlugIns/SpectorRideWidget.appex"
        for name in checks.GROUPS:
            for location in (self.app, self.sources):
                if name == "DrivePacked":
                    write(location/name/"SHA256SUMS", b"manifest")
                    write(location/name/"drive.sdz", b"archive")
                else:
                    write(location/name/"city/example", b"fixture")
        # The real staging verifier consumes the original maps. Substitute
        # just this function for a tiny synthetic source tree.
        def check_fixture_maps(resources, app):
            for key in checks.MAP_GROUPS:
                if checks.file_tree(resources/key) != checks.file_tree(app/key):
                    raise ValueError("Fixture maps changed")
            return {key: 1 for key in checks.MAP_GROUPS}
        maps = patch.object(checks, "verify_maps", side_effect=check_fixture_maps)
        self.maps = maps.start()
        self.addCleanup(maps.stop)
        for where in (self.app, self.sources, self.widget):
            for language in ("en.lproj", "ar.lproj", "ru.lproj"):
                write(where/language/"Localizable.strings", {"map": language})
                if where == self.app:
                    write(where/language/"InfoPlist.strings", {"NSLocationWhenInUseUsageDescription": language})
            if where != self.widget:
                write(where/"PrivacyInfo.xcprivacy", {"NSPrivacyTracking": False})
        write(self.app/"default.metallib", b"fixture")
        for path in (self.widget, self.app):
            extension = path == self.widget
            info = dict(CFBundleIdentifier=checks.APP_ID+(".RideActivity" if extension else ""),
                        CFBundleExecutable=path.stem, CFBundlePackageType="XPC!" if extension else "APPL",
                        CFBundleVersion="12", CFBundleShortVersionString="3.1.4",
                        CFBundleSupportedPlatforms=["iPhoneOS"])
            if extension:
                info["NSExtension"] = dict(NSExtensionPointIdentifier="com.apple.widgetkit-extension")
            else:
                info.update(NSSupportsLiveActivities=True, NSLocationWhenInUseUsageDescription="fixture")
            write(path/"Info.plist", info)
            write(path/"Assets.car", b"fixture")
            write(path/path.stem, b"fixture")
            (path/path.stem).chmod(0o700)

    def inspect(self):
        return checks.inspect_product(self.app, "iPhoneOS", self.sources)

    def test_layout_only_is_not_a_device_measurement(self):
        result = self.inspect()
        self.maps.assert_called_once_with(self.sources, self.app)
        self.assertEqual(result["resource_file_counts"]["DrivePacked"], 2)
        self.assertIsNone(result["download_bytes"])
        self.assertIsNone(result["installed_bytes"])
        self.assertGreater(result["logical_app_bundle_bytes_including_widget"], result["logical_widget_bundle_bytes"])

    def test_no_preview_or_widget_leak(self):
        for path in (self.app/"SpectorVision/stand.json", self.app/"origin.txt", self.app/"offline.zip",
                     self.widget/"SpectorAtlas/x", self.widget/"local.sgr", self.widget/"MapLibre.framework/x",
                     self.widget/"data.sdz", self.widget/"data.sgrz", self.widget/"DrivePacked/x",
                     self.app/"DrivePacked/origin.txt", self.app/"DrivePacked/car.bin",
                     self.app/"SpectorDrive/unused", self.app/"Spector.xctest/example"):
            with self.subTest(path=path):
                write(path, b"fixture")
                with self.assertRaises(ValueError):
                    self.inspect()
                path.unlink()
                if path.parent not in (self.app, self.widget) and not any(path.parent.iterdir()):
                    path.parent.rmdir()

    def test_resource_corruption(self):
        write(self.app/"SpectorRouting/city/example", b"fixturE")
        with self.assertRaises(ValueError):
            self.inspect()

    def test_no_unpacked_game_even_if_source_also_contains_it(self):
        for folder in (self.sources, self.app):
            write(folder/"DrivePacked/road.bin", b"unexpected")
        with self.assertRaises(ValueError):
            self.inspect()

    def test_drive_corruption(self):
        write(self.app/"DrivePacked/drive.sdz", b"archive?")
        with self.assertRaises(ValueError):
            self.inspect()

    def test_incomplete_map_check(self):
        self.maps.side_effect = None
        self.maps.return_value = {"SpectorAtlas": 1}
        with self.assertRaises(ValueError):
            self.inspect()

    def test_wrong_localization(self):
        write(self.widget/"ar.lproj/Localizable.strings", {"map": "en"})
        with self.assertRaises(ValueError):
            self.inspect()

    def test_release_permissions(self):
        path = self.app/"Info.plist"
        info = checks.plist(path)
        write(path, dict(info, NSLocalNetworkUsageDescription="Debug"))
        with self.assertRaises(ValueError):
            self.inspect()

    def test_extension_and_platform(self):
        path = self.widget/"Info.plist"
        info = checks.plist(path)
        for wrong in (dict(CFBundleVersion="11"), dict(CFBundleIdentifier="wrong"),
                      dict(CFBundleSupportedPlatforms=["iPhoneSimulator"]), dict(NSExtension={})):
            with self.subTest(wrong=wrong):
                write(path, dict(info, **wrong))
                with self.assertRaises((KeyError, ValueError)):
                    self.inspect()

    def test_missing_widget(self):
        self.widget.rename(self.widget.with_suffix(".broken"))
        with self.assertRaises(ValueError):
            self.inspect()


class Scenarios(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.sample = self.tmp/"App Thinning Size Report.txt"

    def variant(self, size, name="Spector-iPhone.ipa", devices="[device: iPhone16,2, os-version: 18.0]"):
        return (f"Variant: {name}\nSupported variant descriptors: {devices}\n"
                "App + On Demand Resources size: 500 MB compressed, 1 GB uncompressed\n"
                f"App size: {size} compressed, 400 MB uncompressed\n"
                "On Demand Resources size: 0 KB compressed, 0 KB uncompressed\n")

    def test_device_sizes(self):
        universal = self.variant("300 MB", "Spector.ipa", "Universal")
        self.sample.write_text(universal + self.variant("150 MB"))
        outcome = checks.sizes(self.sample)
        self.assertEqual(outcome["excluded_variant_count"], 1)
        self.assertEqual(outcome["download_budget"], "within_target")
        self.assertEqual(outcome["variants"][0]["installed_bytes_from_rounded_value"], 400_000_000)
        self.assertFalse(outcome["build_identity_confirmed"])

    def test_worst_variant_and_limits(self):
        for size, status in [("149.9 MB", "within_target"), ("150.1 MB", "above_target"),
                             ("200 MB", "above_target"), ("200.01 MB", "above_maximum"),
                             ("196 MiB", "above_maximum"), ("0.21 GB", "above_maximum")]:
            with self.subTest(size=size):
                self.sample.write_text(self.variant("140 MB") + self.variant(size, "Spector-alt.ipa"))
                self.assertEqual(checks.sizes(self.sample)["download_budget"], status)

    def test_unknown_size_is_never_green(self):
        for content in ("", self.variant("1 MB", devices="Universal"), self.variant("0 MB"),
                        self.variant("invalid"), self.variant("1 MB")+self.variant("2 MB"),
                        self.variant("invalid")+self.variant("2 MB", "other.ipa"),
                        self.variant("300 MB")+"App size: 9 MB compressed, 12 MB uncompressed",
                        self.variant("300 MB", devices="iPhone unknown")+self.variant("2 MB","other.ipa"),
                        self.variant("2 GB"), self.variant("300 MB", devices="")):
            self.sample.write_text(content)
            with self.assertRaises(ValueError):
                checks.sizes(self.sample)

    def test_only_completed_runs_count(self):
        summary = dict(result="Passed", totalTestCount=1, passedTests=1, failedTests=0, skippedTests=0)
        self.assertEqual(checks.summarize(summary, True)["passedTests"], 1)
        for wrong in (dict(result="Failed"), dict(totalTestCount=0, passedTests=0), dict(failedTests=1),
                      dict(expectedFailures=1), dict(totalTestCount=2, passedTests=2), dict(skippedTests=1)):
            with self.subTest(wrong=wrong):
                with self.assertRaises(ValueError):
                    checks.summarize(dict(summary, **wrong), True)

    def test_select_fresh_phone(self):
        def runtime(version, kind, available=True):
            return dict(identifier="com.apple.CoreSimulator.SimRuntime.iOS-"+str(version), version=str(version),
                        supportedDeviceTypes=[dict(identifier="device."+kind)], isAvailable=available)
        entries = [runtime(26, "iPhone-17-Pro"), runtime(18, "iPhone-16"), runtime(26, "iPad"),
                   runtime(27, "iPhone-18", False)]
        self.assertEqual(checks.select_device(dict(runtimes=entries))[1], "device.iPhone-17-Pro")
        with self.assertRaises(ValueError):
            checks.select_device(dict(runtimes=entries[2:]))

    @unittest.skipIf(sys.platform == "darwin", "The verifier starts Xcode on macOS")
    def test_without_xcode(self):
        out = self.tmp/"results"
        attempt = subprocess.run(["bash", str(checks.ROOT/"scripts/verify_ios10.sh"), "--out", str(out)],
                                 capture_output=True)
        self.assertEqual(attempt.returncode, 2)
        report = json.loads((out/"report.json").read_bytes())
        self.assertEqual(report["status"], "blocked")
        self.assertFalse(report["distribution_verified"] or report["products"] or report["tests"])


if __name__ == "__main__":
    unittest.main()
