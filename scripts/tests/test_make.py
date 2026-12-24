"""P2.4, P1.3, P2.11: the Makefile's own logic, run for real with `docker` and `npx` replaced by stubs that log their calls.
Needs make, openssl and the docker CLI (for `docker compose config` only: no daemon)."""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REAL_DOCKER = shutil.which("docker")

# Logs each call; answers `compose config` with the real CLI (so .env and the shell are read as Compose reads them),
# `compose ps` with a running api and jobs when STUB_API is set, `age-keygen` with a pair, and the demo loader, the restore
# and the key's change with STUB_LOAD's status.
DOCKER = """#!/bin/sh
echo "docker $*" >> "$STUB_LOG"
case "$*" in
  "compose config"*) exec "$REAL_DOCKER" "$@" ;;
  "compose ps"*api*) [ -z "${STUB_API:-}" ] || printf 'api\njobs\n' ;;
  *age-keygen*) printf '# created: now\n# public key: age1public\nAGE-SECRET-KEY-1PRIVATE\n' ;;
  *"run --rm -T -e FORCE="*) echo "key $(cat)" >> "$STUB_LOG"; exit "${STUB_LOAD:-0}" ;;
  *db/rotate_jwt.sh*) echo "new $(cat)" >> "$STUB_LOG"; exit "${STUB_LOAD:-0}" ;;
  *demo/load.sh* | *demo/switch.sh*) exit "${STUB_LOAD:-0}" ;;
esac
exit 0
"""
NPX = """#!/bin/sh
echo "npx SYNC_URL=$SYNC_URL SYNC_HOST=$SYNC_HOST" >> "$STUB_LOG"
"""


@unittest.skipUnless(REAL_DOCKER and shutil.which("make") and shutil.which("openssl"), "needs make, openssl and docker")
class Make(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)
        for f in ("Makefile", "compose.yaml"):
            shutil.copy(ROOT / f, self.dir / f)
        (self.dir / "web").mkdir()
        bin_ = self.dir / "bin"
        bin_.mkdir()
        for name, text in (("docker", DOCKER), ("npx", NPX)):
            (bin_ / name).write_text(text)
            (bin_ / name).chmod(0o755)
        self.log = self.dir / "calls.log"
        self.env = {k: v for k, v in os.environ.items() if k != "SYNC_HOST"}
        self.env.update(PATH=f"{bin_}:{os.environ['PATH']}", STUB_LOG=str(self.log), REAL_DOCKER=REAL_DOCKER)

    def make(self, *args, **env):
        return subprocess.run(["make", "--no-print-directory", *args], cwd=self.dir, env={**self.env, **env},
                              capture_output=True, text=True)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def secret(self, name):
        return (self.dir / "secrets" / name).read_text()

    def test_P2_5(self):
        # P2.4: fresh files: a JWT secret of 32 random bytes as 64 hex characters, PostgREST's URI from the password
        self.assertEqual(self.make("secrets").returncode, 0)
        jwt = self.secret("jwt_secret")
        self.assertRegex(jwt, r"^[0-9a-f]{64}$")
        self.assertEqual(self.secret("api_db_uri"),
                         f"postgres://authenticator:{self.secret('authenticator_password')}@db:5432/sync")
        # a new authenticator password: the URI follows it, since migrate gives the role the new one
        (self.dir / "secrets/authenticator_password").write_text("b" * 64)
        self.assertEqual(self.make("secrets").returncode, 0)
        self.assertEqual(self.secret("api_db_uri"), f"postgres://authenticator:{'b' * 64}@db:5432/sync")
        self.assertEqual(self.secret("jwt_secret"), jwt)
        self.assertFalse(list((self.dir / "secrets").glob("*.new")))
        # an existing JWT secret is kept when valid, refused when short or not one line of hex
        for bad in ("short", "a" * 63, "a" * 64 + "\n", "A" * 64, "g" * 64):
            (self.dir / "secrets/jwt_secret").write_text(bad)
            r = self.make("secrets")
            self.assertNotEqual(r.returncode, 0, repr(bad))
            self.assertIn("jwt_secret", r.stdout + r.stderr)
            self.assertEqual(self.secret("jwt_secret"), bad)
        (self.dir / "secrets/jwt_secret").write_text("c" * 96)
        self.assertEqual(self.make("secrets").returncode, 0)
        self.assertEqual(self.secret("jwt_secret"), "c" * 96)

    def test_P2_6(self):
        # P1.3: SYNC_HOST set in .env reaches Make's message and the tests, as it reaches Compose
        (self.dir / ".env").write_text("SYNC_HOST=sync.example.test\n")
        r = self.make("up")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("https://sync.example.test", r.stdout)
        self.assertEqual(self.make("e2e").returncode, 0)
        self.assertIn("npx SYNC_URL=https://sync.example.test SYNC_HOST=sync.example.test", self.calls())
        # the shell's value comes first, as in Compose
        r = self.make("up", SYNC_HOST="shell.example.test")
        self.assertIn("https://shell.example.test", r.stdout)
        # neither: localhost
        (self.dir / ".env").unlink()
        self.assertIn("https://localhost", self.make("up").stdout)

    def demo_calls(self):
        return [c for c in self.calls() if c.startswith("docker compose") and "config" not in c]

    def test_P2_7(self):
        # P2.11: a fresh volume has no tables until migrate ran: demo migrates first, then loads
        self.assertEqual(self.make("demo", STUB_API="1").returncode, 0)
        calls = self.demo_calls()
        migrate = calls.index("docker compose run --rm -T migrate")
        load = next(i for i, c in enumerate(calls) if "demo/load.sh" in c)
        stop = calls.index("docker compose stop api jobs")
        self.assertLess(migrate, stop)
        self.assertLess(stop, load)
        self.assertIn("docker compose up --detach --build --wait api web jobs", calls[load:])
        # the loader fails (a demo already loaded does): make fails with its status, and the API that ran runs again
        self.log.unlink()
        r = self.make("demo", STUB_API="1", STUB_LOAD="3")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("Error 3", r.stderr)
        calls = self.demo_calls()
        self.assertEqual(calls[-1], "docker compose start api jobs")
        self.assertNotIn("docker compose up --detach --build --wait api web jobs", calls)
        # an API that was stopped before stays stopped
        self.log.unlink()
        self.assertNotEqual(self.make("demo", STUB_LOAD="3").returncode, 0)
        self.assertNotIn("docker compose start api jobs", self.demo_calls())

    def test_C14_5(self):
        # C14.20: no scenario: refused before anything stops
        r = self.make("switch", STUB_API="1")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("make switch SCENARIO=yearend", r.stdout)
        self.assertEqual(self.demo_calls(), [])
        self.assertEqual(self.make("switch", "SCENARIO=yearend", STUB_API="1").returncode, 0)
        calls = self.demo_calls()
        stop = calls.index("docker compose stop api jobs")
        switch = calls.index("docker compose run --rm -T --entrypoint sh migrate /db/demo/switch.sh yearend")
        self.assertLess(stop, switch)
        self.assertIn("docker compose up --detach --build --wait api web jobs", calls[switch:])
        # the switch fails (no demo data): the API that ran runs again
        self.log.unlink()
        self.assertNotEqual(self.make("switch", "SCENARIO=june", STUB_API="1", STUB_LOAD="1").returncode, 0)
        self.assertEqual(self.demo_calls()[-1], "docker compose start api jobs")

    def test_backup_key(self):
        # P5.10: the private key goes to KEY alone, the public one to secrets/; neither is ever replaced by itself
        self.assertEqual(self.make("secrets").returncode, 0)
        self.assertEqual(self.secret("backup_age.pub"), "")
        key = self.dir / "key.txt"
        r = self.make("backup-key", f"KEY={key}")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.secret("backup_age.pub"), "age1public\n")
        self.assertIn("AGE-SECRET-KEY-1PRIVATE", key.read_text())
        self.assertEqual(key.stat().st_mode & 0o777, 0o600)
        self.assertNotIn("AGE-SECRET", r.stdout + r.stderr)
        for f in (self.dir / "secrets").iterdir():
            self.assertNotIn("AGE-SECRET", f.read_text(), f.name)
        self.assertIn("docker compose exec -T -e SYNC_WAIT=1 jobs sh /jobs/backup.sh test", self.calls())
        self.assertNotEqual(self.make("backup-key", f"KEY={self.dir / 'other.txt'}").returncode, 0)
        r = self.make("backup-key", f"KEY={key}", "FORCE=1")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("nothing was changed", r.stdout)

    def test_restore(self):
        # P5.7, P5.2: migrate for the roles, api and jobs stopped, the restore with the key on its standard input, then up
        file, key = self.dir / "sync-1.dump.age", self.dir / "key.txt"
        self.assertIn("Usage", self.make("restore").stdout)
        file.write_text("x")
        key.write_text("AGE-SECRET-KEY-1")
        self.assertNotEqual(self.make("restore", f"FILE={file}", f"KEY={self.dir / 'none'}").returncode, 0)
        self.assertNotIn("docker compose stop api jobs", self.calls())
        self.assertEqual(self.make("restore", f"FILE={file}", f"KEY={key}", "FORCE=1", STUB_API="1").returncode, 0)
        calls = self.calls()
        run = calls.index(f"docker compose run --rm -T -e FORCE=1 -v {self.dir.resolve()}:/from:ro restore /from/sync-1.dump.age")
        self.assertLess(calls.index("docker compose stop api jobs"), run)
        self.assertEqual(calls[run + 1], "key AGE-SECRET-KEY-1")
        self.assertIn("docker compose up --detach --build --wait api web jobs", calls[run:])
        # refused: what ran runs again
        self.log.unlink()
        self.assertNotEqual(self.make("restore", f"FILE={file}", f"KEY={key}", STUB_API="1", STUB_LOAD="1").returncode, 0)
        self.assertEqual(self.demo_calls()[-1], "docker compose start api jobs")

    def test_rotate_jwt(self):
        # C1.52: the database first; the file changes only once it took the new key, then the API starts again
        self.assertEqual(self.make("secrets").returncode, 0)
        old = self.secret("jwt_secret")
        self.assertNotEqual(self.make("rotate-jwt", STUB_LOAD="1").returncode, 0)
        self.assertEqual(self.secret("jwt_secret"), old)
        self.log.unlink()
        self.assertEqual(self.make("rotate-jwt").returncode, 0)
        new = self.secret("jwt_secret")
        self.assertRegex(new, r"^[0-9a-f]{64}$")
        self.assertNotEqual(new, old)
        self.assertEqual([c for c in self.calls() if c.startswith("new ")], [f"new {new}"])
        self.assertEqual(self.demo_calls()[-1], "docker compose up --detach --no-deps --force-recreate --wait api")
        self.assertFalse(list((self.dir / "secrets").glob("*.new")))


if __name__ == "__main__":
    unittest.main()
