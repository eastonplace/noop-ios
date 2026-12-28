"""Offline negative controls for guard.py. Source and resource mutations stay in memory."""
import io
import json
import plistlib
import sys
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import guard

ACTIVITY_FACE = "Shared/ActivityFace.swift"


class SourceContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.original = guard.Audit()
        cls.original.check_contracts()

    def test_current_sources(self):
        self.assertEqual(self.original.errors, [])

    def test_removed_or_weakened_safeguards(self):
        cases = [
            (guard.package("Bluetooth") + "Radio.swift", "if inherited && notifying", "if notifying"),
            (guard.package("Bluetooth") + "Radio.swift", "guard !notifying else { return .ignore }", ""),
            (guard.package("Bluetooth") + "Radio.swift", "peripheral.delegate === self", "true"),
            (guard.package("Bluetooth") + "Transactions.swift", "a.att && a.matched", "a.att"),
            ("App/Services/Alerts.swift", "alarms.isSubset(of: ids)", "!ids.isEmpty"),
            (guard.package("Bluetooth") + "Offload.swift", "try await save(batch)", "try? await save(batch)"),
            (guard.package("Storage") + "HealthStore.swift", "currentToken() == token", "currentToken() != nil"),
            (guard.package("Storage") + "Summaries.swift", "value.model == summary.model", "true"),
            (guard.package("Pipeline") + "ScoringFrontier.swift", "resume.reversed().filter { $0 >= options.modelStart && ",
             "resume.reversed().filter { "),
            (guard.package("Pipeline") + "ScoringFrontier.swift", "batch.editedDays.filter { $0 >= options.modelStart && ",
             "batch.editedDays.filter { "),
            (guard.package("Pipeline") + "Readings.swift", "strain.map { $0 * 0.21 }", "strain"),
            (guard.package("Logic") + "Preferences.swift", "strain100 ? value * 100 / 21 : value", "value * 100 / 21"),
            (guard.package("Logic") + "Preferences.swift", "case .strain, .trainingLoad:", "case .strain:"),
            (guard.package("Storage") + "LiveReceiptCleanup.swift", "raw IS NULL AND cursor IS NULL", "raw IS NULL"),
            (guard.package("Storage") + "LiveReceiptCleanup.swift", "AND scanned=1", ""),
            (guard.package("Storage") + "LiveReceiptCleanup.swift", "id GLOB 'live.*'", "id GLOB '*'"),
            ("App/Core/NOOPApp.swift", "guard pending, ready, !switching", "guard ready"),
            ("App/Core/NOOPApp.swift", "self.hub.source?.token == owner", "true"),
            ("App/Core/NOOPApp.swift", "where !existing.contains(job.rawValue)", ""),
            ("App/Core/Hub.swift", "!ending && training.controllableLive != nil", "training.isActive"),
            ("App/Core/NOOPApp.swift", "job != .history || hub.training.controllableLive == nil",
             "job != .history || !hub.training.isActive"),
            ("App/Services/LiveCoordinator.swift", "expected == active.controlToken", "true"),
            (guard.package("Health") + "Exporter.swift", "authorized.contains(.workout)", "true"),
            ("App/Intents/ExportSyncIntent.swift", ".requiresLocalDeviceAuthentication", ".alwaysAllowed"),
            (ACTIVITY_FACE, "context.hasReading, let bpm = context.state.bpm", "true, let bpm = context.state.bpm"),
            (ACTIVITY_FACE, "!isStale && state.bpm != nil", "state.bpm != nil"),
            (ACTIVITY_FACE, "isStale || now >= expiry", "isStale"),
            (ACTIVITY_FACE, "state.checkingPulse(at: now, for: kind)", "state.checkingPulse(at: now)"),
            ("App/Services/LiveCoordinator.swift", "state.pulseDeadline(for: kind)", "state.pulseDeadline"),
            ("App/Services/LiveCoordinator.swift", "previous.pulseDeadline(for: kind) == deadline", "true"),
            ("App/Services/LiveCoordinator.swift", "previous.checkingPulse(at: Date(), for: kind)", "previous"),
            ("App/Services/LiveCoordinator.swift", "candidate.checkingPulse(at: Date(), for: attributes.kind)", "candidate"),
            ("App/Core/AppContent.swift", "old.view.accessibilityElementsHidden = true",
             "old.view.accessibilityElementsHidden = false"),
        ]
        for path, old, new in cases:
            with self.subTest(source=path, condition=old):
                audit = guard.Audit()
                audit.cache.update(self.original.cache)
                self.assertIn(old, audit.cache[path])
                audit.cache[path] = audit.cache[path].replace(old, new)
                audit.check_contracts()
                self.assertTrue(any(path in error for error in audit.errors), audit.errors)

    def test_unrelated_matching_token_does_not_hide_missing_privacy_check(self):
        for path, start, token in (
            (ACTIVITY_FACE, "if context.hasReading, let bpm = context.state.bpm", ".privacySensitive()"),
            ("App/Intents/ExportSyncIntent.swift", "try await context.verify()", "try await context.verify()"),
        ):
            with self.subTest(path=path):
                audit = guard.Audit()
                audit.cache.update(self.original.cache)
                source = audit.cache[path]
                offset = source.index(start) + len(start)
                self.assertIn(token, source[offset:])
                # Delete only the heart-rate modifier or the final pre-export verification.
                audit.cache[path] = source[:offset] + source[offset:].replace(token, "", 1)
                audit.check_contracts()
                self.assertTrue(any(path in failure for failure in audit.errors), audit.errors)

    def test_ack_before_save_fails_even_when_both_calls_remain(self):
        audit = guard.Audit()
        audit.cache.update(self.original.cache)
        source = guard.package("Bluetooth") + "Offload.swift"
        save, ack = "try await save(batch)", "self.enqueue(c, [.acknowledge(token)]"
        before, after = audit.cache[source].split(save)
        middle, end = after.split(ack)
        audit.cache[source] = before + ack + middle + save + end
        audit.check_contracts()
        self.assertTrue(any(source in failure for failure in audit.errors))

    def test_missing_journey_and_diagnostics_export_are_independent(self):
        audit = guard.Audit()
        audit.cache.update(self.original.cache)
        journey = "Tests/UI/TrainingJourneyTests.swift"
        method = "testLogSetThenRestorePausedLift"
        audit.cache[journey] = audit.cache[journey].replace(method, "helper")
        audit.cache["App/Services/Diagnostics.swift"] += " URLSession.shared"
        audit.check_contracts()
        self.assertTrue(any(method in e for e in audit.errors))
        self.assertTrue(any("diagnostics only" in e for e in audit.errors))

    def test_missing_redirected_and_commented_code_cannot_pass(self):
        audit = guard.Audit()
        audit.ordered("nonexistent.fixture", "required")
        with patch.object(Path, "is_symlink", return_value=True):
            self.assertEqual(audit.read("project.yml"), "")
        with patch.object(Path, "read_text", return_value="// @Test func example() {}\n/* @Test func example() {} */"):
            audit.tests("Tests/Native/AppTests", "example")
        self.assertEqual(sum("missing or redirected" in error for error in audit.errors), 2)
        self.assertTrue(any("missing example" in error for error in audit.errors))


class FileContracts(unittest.TestCase):
    def test_mutated_plists_and_demo_boundary_fail_the_command(self):
        original = Path.read_bytes

        def read(path):
            raw = original(path)
            if path.name == "NOOPWidgets.entitlements":
                return plistlib.dumps({**plistlib.loads(raw), "com.apple.developer.healthkit": True})
            if path.name == "PrivacyInfo.xcprivacy":
                return plistlib.dumps({**plistlib.loads(raw), "NSPrivacyTracking": True})
            if path == guard.ROOT / "App/Resources/Info.plist":
                return plistlib.dumps({**plistlib.loads(raw), "UIBackgroundModes": []})
            return raw

        audit = guard.Audit()
        audit.cache["App/Core/SampleData.swift"] = "struct UngatedDemo {}"
        errors = io.StringIO()
        with patch.object(Path, "read_bytes", read), patch.object(guard, "Audit", return_value=audit), redirect_stderr(errors):
            self.assertEqual(guard.main(), 1)
        for message in ("tracking enabled", "Health entitlement boundary", "lost BLE background", "simulator-only"):
            self.assertIn(message, errors.getvalue())

    def test_duplicate_exercise_and_missing_catalog_row(self):
        original = Path.read_text
        library = guard.ROOT / guard.package("Training") / "Resources/library.json"
        entries = json.loads(library.read_text())
        entries[1]["id"] = entries[0]["id"]
        entries.pop()

        def read(path, *args, **kwargs):
            return json.dumps(entries) if path == library else original(path, *args, **kwargs)

        audit = guard.Audit()
        with patch.object(Path, "read_text", read):
            audit.check_files()
        self.assertTrue(any("exercise inventory" in error for error in audit.errors))
        self.assertTrue(any("orphaned Lift art" in error for error in audit.errors))

    def test_indexed_art_needs_an_alpha_table_before_image_data(self):
        folder = guard.ROOT / guard.package("Training") / "Resources" / "Moves"
        path = next(file for file in folder.glob("*.png") if file.read_bytes()[25] == 3)
        raw = path.read_bytes()
        self.assertTrue(guard.transparent_png(path))
        start = raw.index(b"tRNS")
        length = int.from_bytes(raw[start - 4:start], "big")
        for damaged in (raw[:24], raw[:start + 4], raw[:start] + b"IDAT" + raw[start + 4:],
                        raw[:start + 4] + b"\xff" * length + raw[start + 4 + length:]):
            with self.subTest(size=len(damaged)), patch.object(Path, "read_bytes", return_value=damaged):
                self.assertFalse(guard.transparent_png(path))


if __name__ == "__main__":
    unittest.main()
