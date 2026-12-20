"""P1, P2: the services as Compose resolves them, without starting them (needs the docker CLI)."""
import json
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PINNED = re.compile(r"^[a-z0-9./_-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$")


def compose():
    out = subprocess.run(["docker", "compose", "config", "--format", "json"], cwd=ROOT, capture_output=True, text=True)
    if out.returncode != 0:
        raise AssertionError(out.stderr)
    return out.stdout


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

    def test_P1_3(self):
        # P1.1, P1.2: web alone publishes ports, 80 and 443; db, api and the one-shot services sit on the internal network
        published = {name: sorted(p["published"] for p in s.get("ports", [])) for name, s in self.services.items()}
        self.assertEqual({n: p for n, p in published.items() if p}, {"web": ["443", "80"]})
        self.assertTrue(self.config["networks"]["internal"].get("internal"))
        for name in ("db", "api", "migrate"):
            self.assertEqual(list(self.services[name]["networks"]), ["internal"], name)
        self.assertEqual(sorted(self.services["web"]["networks"]), ["edge", "internal"])

    def test_P1_5(self):
        caddyfile = (ROOT / "caddy/Caddyfile").read_text()
        csp = re.findall(r'Content-Security-Policy "([^"]*)"', caddyfile)
        self.assertEqual(len(csp), 1)
        self.assertNotIn("'unsafe-inline'", csp[0])
        self.assertNotIn("'unsafe-eval'", csp[0])

    def test_P2_1(self):
        secrets = ROOT / "secrets"
        files = [f for f in secrets.iterdir() if f.is_file()] if secrets.is_dir() else []
        if not files:
            self.skipTest("no secrets yet: run make secrets")
        for f in files:
            value = f.read_text().strip()
            # the connection string holds the authenticator's password: neither may show
            self.assertNotIn(value, self.text, f.name)
            for part in re.findall(r"[0-9a-f]{32,}", value):
                self.assertNotIn(part, self.text, f.name)

    def test_P2_3(self):
        images = [s["image"] for s in self.services.values() if "image" in s and "build" not in s]
        for f in tracked("*Dockerfile"):
            images += re.findall(r"^FROM\s+(\S+)", f.read_text(), re.M)
        # the end-to-end tests' own containers
        for f in tracked("web/e2e/*.ts"):
            images += re.findall(r"'([a-z0-9./_-]+:[A-Za-z0-9._-]+@sha256:[^']*)'", f.read_text())
        self.assertTrue(images)
        stack = (ROOT / "docs/build/STACK.md").read_text()
        for image in images:
            self.assertRegex(image, PINNED)
            self.assertIn(f"`{image}`", stack, f"{image} is not the one STACK.md pins")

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
