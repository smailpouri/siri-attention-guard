"""Signing policy tests for the public project.

The repository must never carry, discover, or default to a personal code
signing identity. Ad-hoc signing is the default; a contributor who wants a
stable identity (so macOS TCC grants survive rebuilds) opts in explicitly
with SIRI_GUARD_SIGN_IDENTITY.
"""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
GUARD_SH = ROOT / "guard.sh"
LICENSE = ROOT / "LICENSE"
PUBLISHED_TEXT_FILES = [GUARD_SH, ROOT / "README.md", LICENSE]


class SigningPolicyTests(unittest.TestCase):
    def test_build_defaults_to_ad_hoc_signing(self):
        script = GUARD_SH.read_text()
        self.assertIn("SIGN_ID=${SIRI_GUARD_SIGN_IDENTITY:-}", script)
        self.assertIn("--sign -", script)

    def test_build_never_discovers_an_identity_automatically(self):
        script = GUARD_SH.read_text()
        self.assertNotIn(
            "find-identity",
            script,
            "the build must not pick up whatever certificate happens to be "
            "in a contributor's keychain; signing is opt-in",
        )
        self.assertNotIn("Apple Development", script)

    def test_opt_in_identity_is_used_when_provided(self):
        script = GUARD_SH.read_text()
        self.assertIn('--sign "$SIGN_ID"', script)

    def test_published_files_do_not_reference_a_developer_identity(self):
        # Generic guidance ("Apple Development: Your Name (TEAMID)") is fine;
        # a real identity always carries an email address, which must never
        # appear in the published project.
        identity_with_email = re.compile(r"Apple Development:[^\n\"']*@", re.IGNORECASE)
        for path in PUBLISHED_TEXT_FILES:
            with self.subTest(path=path.name):
                text = path.read_text()
                self.assertIsNone(identity_with_email.search(text))
                self.assertNotIn("find-identity", text)

    def test_release_build_uses_a_separate_output_directory(self):
        script = GUARD_SH.read_text()
        self.assertIn("release)", script)
        self.assertIn('.build/release', script)
        self.assertIn("SIRI_GUARD_APP", script)

    def test_release_build_ignores_the_local_signing_identity(self):
        script = GUARD_SH.read_text()
        self.assertIn("SIRI_GUARD_SKIP_SIGNING_ENV", script)
        self.assertIn("env -u SIRI_GUARD_SIGN_IDENTITY", script)

    def test_release_build_rejects_a_certificate_signature(self):
        script = GUARD_SH.read_text()
        self.assertIn("codesign -dv", script)
        self.assertIn("^Authority=", script)

    def test_release_build_rejects_absolute_user_paths(self):
        script = GUARD_SH.read_text()
        self.assertIn('grep -rq "/Users/"', script)

    def test_bundle_metadata_matches_the_package_minimum_macos(self):
        script = GUARD_SH.read_text()
        package = (ROOT / "Package.swift").read_text()
        self.assertIn("'LSMinimumSystemVersion': '27.0'", script)
        self.assertIn(".macOS(.v15)", package)  # SwiftPM has no v27 target

    def test_release_build_produces_a_zip_for_github_releases(self):
        script = GUARD_SH.read_text()
        self.assertIn("ditto -c -k --keepParent", script)

    def test_usage_mentions_release(self):
        script = GUARD_SH.read_text()
        self.assertIn("release", script.split("Usage: ./guard.sh", 1)[1])

    def test_project_is_mit_licensed(self):
        text = LICENSE.read_text()
        self.assertIn("MIT License", text)
        self.assertIn("Siri Attention Guard contributors", text)

    def test_internal_handoff_notes_are_not_published(self):
        # HANDOFF.md records diagnosis and local machine details; it is an
        # internal document and must stay out of the public repo.
        ignored = (ROOT / ".gitignore").read_text().splitlines()
        self.assertIn("HANDOFF.md", ignored)

    def test_published_files_contain_no_email_address(self):
        email = re.compile(
            r"\b[\w.+-]+@[A-Za-z][\w-]*(?:\.[A-Za-z][\w-]*)*\.[A-Za-z]{2,}\b"
        )
        paths = list(PUBLISHED_TEXT_FILES) + sorted((ROOT / "Sources").rglob("*.swift"))
        for path in paths:
            with self.subTest(path=path.name):
                self.assertIsNone(email.search(path.read_text()))


if __name__ == "__main__":
    unittest.main()
