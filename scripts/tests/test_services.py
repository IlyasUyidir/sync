"""P1, P2: the services as Compose resolves them, without starting them (needs the docker CLI)."""
import json
import re
import secrets
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PINNED = re.compile(r"^[a-z0-9./_-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$")
# An image in a test's string, pinned or not: name:tag, then @digest if any. Not a module specifier (from 'node:fs'), a
# time ('09:30': the name has a letter) or an IPv6 address (one colon only before the end or the @). Of these, images_in
# keeps those with an @ and those named like an image STACK.md pins (`node:26-alpine` yes; `display:none` no).
IMAGE = re.compile(r"""(?<!from )(?<!import\()(?<!require\()['"`]((?=[^:'"`]*[a-z])[a-z0-9][a-z0-9./_-]*:[A-Za-z0-9._-]+(?:@[^'"`]*)?)['"`]""")


def compose(*args):
    """The configuration as Compose resolves it, every profile included (the `test` service is in one)."""
    out = subprocess.run(["docker", "compose", "--profile", "*", *args, "config", "--format", "json"], cwd=ROOT,
                         capture_output=True, text=True)
    if out.returncode != 0:
        raise AssertionError(out.stderr)
    return out.stdout


def image_names():
    stack = (ROOT / "docs/build/STACK.md").read_text()
    return set(re.findall(r"`([a-z0-9./_-]+):[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}`", stack))


def images_in(text, names):
    return [m for m in IMAGE.findall(text) if "@" in m or m.split(":")[0] in names]


def tracked(pattern):
    out = subprocess.run(["git", "ls-files", pattern], cwd=ROOT, capture_output=True, text=True, check=True)
    return [ROOT / f for f in out.stdout.split()]


class Services(unittest.TestCase):
    """P1.1, P1.2, P1.8, P2.1 to P2.4, P2.6, P2.14, P2.15."""

    @classmethod
    def setUpClass(cls):
        cls.text = compose()
        cls.config = json.loads(cls.text)
        cls.services = cls.config["services"]

    def test_P1_12(self):
        # P1.1, P1.2: web alone publishes ports, 80 and 443; every other service, `test` too, on the internal network only
        for one in ("jobs", "restore", "test", "test-jobs"):
            self.assertIn(one, self.services)
        published = {name: sorted(p["published"] for p in s.get("ports", [])) for name, s in self.services.items()}
        self.assertEqual({n: p for n, p in published.items() if p}, {"web": ["443", "80"]})
        self.assertTrue(self.config["networks"]["internal"].get("internal"))
        for name, service in self.services.items():
            if name != "web":
                self.assertEqual(list(service["networks"]), ["internal"], name)
        self.assertEqual(sorted(self.services["web"]["networks"]), ["edge", "internal"])
        # P5.7: the superuser's password never reaches the scheduled jobs
        self.assertEqual(sorted(x["source"] for x in self.services["jobs"]["secrets"]), ["backup_age_pub", "sync_backup_password", "sync_ops_password"])

    def test_P1_5(self):
        caddyfile = (ROOT / "caddy/Caddyfile").read_text()
        csp = re.findall(r'Content-Security-Policy "([^"]*)"', caddyfile)
        self.assertEqual(len(csp), 1)
        self.assertNotIn("'unsafe-inline'", csp[0])
        self.assertNotIn("'unsafe-eval'", csp[0])

    def test_P2_1(self):
        # every secret of compose.yaml read from a file of known value: none of the values shows
        with tempfile.TemporaryDirectory() as tmp:
            values = {name: secrets.token_hex(32) for name in self.config["secrets"]}
            for name, value in values.items():
                (Path(tmp) / name).write_text(value)
            override = Path(tmp) / "override.json"
            override.write_text(json.dumps({"secrets": {n: {"file": str(Path(tmp) / n)} for n in values}}))
            text = compose("-f", "compose.yaml", "-f", str(override))
            resolved = json.loads(text)["secrets"]
            for name, value in values.items():
                self.assertEqual(resolved[name]["file"], str(Path(tmp) / name))
                self.assertNotIn(value, text, name)
        # and this checkout's own files, when make secrets wrote them
        folder = ROOT / "secrets"
        for f in [f for f in folder.iterdir() if f.is_file()] if folder.is_dir() else []:
            value = f.read_text().strip()
            if not value:  # backup_age.pub, until make backup-key
                continue
            # the connection string holds the authenticator's password: neither may show
            self.assertNotIn(value, self.text, f.name)
            for part in re.findall(r"[0-9a-f]{32,}", value):
                self.assertNotIn(part, self.text, f.name)

    def test_P2_3(self):
        images = [s["image"] for s in self.services.values() if "image" in s and "build" not in s]
        for f in tracked("*Dockerfile"):
            images += re.findall(r"^FROM\s+(\S+)", f.read_text(), re.M)
        # the end-to-end tests' own containers, found whether pinned or not
        for f in tracked("web/e2e/*.ts") + tracked("web/e2e/*.mts") + tracked("web/e2e/**/*.ts") + tracked("web/e2e/**/*.mts"):
            images += images_in(f.read_text(), image_names())
        self.assertTrue(images)
        stack = (ROOT / "docs/build/STACK.md").read_text()
        for image in images:
            self.assertRegex(image, PINNED)
            self.assertIn(f"`{image}`", stack, f"{image} is not the one STACK.md pins")

    def test_P2_3_finds_unpinned(self):
        # the search above sees an image without a digest, and PINNED refuses it; module specifiers, times and IPv6 are no images
        text = """import { a } from 'node:fs'; await import('node:path');
const NODE = 'node:26.12.1-alpine'; const PG = "postgres:16@sha256:abc"; const at = '09:30'; const ip = 'fd00:5c:77::a1';
const css = '<div style="display:none">';"""
        found = images_in(text, image_names())
        self.assertEqual(found, ["node:26.12.1-alpine", "postgres:16@sha256:abc"])
        for image in found:
            self.assertNotRegex(image, PINNED)

    def test_P2_4(self):
        self.assertEqual(int(self.services["db"]["shm_size"]), 256 * 1024 * 1024)
        env = self.services["api"]["environment"]
        self.assertEqual({k: env.get(k) for k in ("PGRST_DB_POOL", "PGRST_DB_POOL_ACQUISITION_TIMEOUT")},
                         {"PGRST_DB_POOL": "10", "PGRST_DB_POOL_ACQUISITION_TIMEOUT": "10"})
        # P2.6
        self.assertEqual({k: env.get(k) for k in ("PGRST_DB_SCHEMAS", "PGRST_DB_ANON_ROLE", "PGRST_DB_PRE_REQUEST",
                                                  "PGRST_DB_MAX_ROWS", "PGRST_OPENAPI_MODE", "PGRST_DB_PLAN_ENABLED",
                                                  "PGRST_JWT_SECRET", "PGRST_DB_URI")},
                         {"PGRST_DB_SCHEMAS": "core,inbox,inv,bank,tva,rep,close,home,cmd,ops", "PGRST_DB_ANON_ROLE": "anon",
                          "PGRST_DB_PRE_REQUEST": "core.check_request", "PGRST_DB_MAX_ROWS": "5000",
                          "PGRST_OPENAPI_MODE": "follow-privileges", "PGRST_DB_PLAN_ENABLED": "false",
                          "PGRST_JWT_SECRET": "@/run/secrets/jwt_secret", "PGRST_DB_URI": "@/run/secrets/api_db_uri"})


if __name__ == "__main__":
    unittest.main()
