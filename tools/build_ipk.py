#!/usr/bin/env python3
# =============================================================================
# SCRIPT: build_ipk.py
# VERSION: 1.1.0 (2026-12-29)
# DESCRIPTION: Builds dist/cbus-sysmon_<version>_all.ipk from ipk/ for the Application Controller / LogicMachine app installer.
#              FORMAT (from the two forum packages, report section 4): the outer file is a GZIP-COMPRESSED TAR holding exactly
#                  control.tar.gz   (control, and optional postinst / prerm)
#                  data.tar.gz      (./store/data/<app>/, ./store/daemon/<app>/, ./store/libs/<dir>/)
#              It is NOT an ar archive and has no debian-binary. Members have no "./" prefix at the outer level; the data
#              members do ("./store/..."). uid/gid 0, mode 0644 files and 0755 dirs and scripts, fixed mtime, sorted, so the
#              build is reproducible (same input = same bytes). Python tarfile is used so macOS adds no ._ files.
#              Before packing: every .lua is syntax checked with luajit -bl (or luac -p), every .svg with xmllint, the
#              control file is validated, and a scan refuses to pack anything that looks like a password or a private key.
#              --ar also writes dist/cbus-sysmon_<version>_all.ar.ipk (debian-binary + control.tar.gz + data.tar.gz in an ar
#              archive) in case a firmware turns out to want the opkg form. The default file is the verified one.
#              --test runs test/run_tests.lua first and stops if it fails.
# USAGE:       python3 tools/build_ipk.py [--test] [--ar] [--reproducible] [--version X.Y.Z]
# CHANGELOG:
#   v1.1.0 (2026-12-29): File times are the build time, not a fixed date. After the 1.1.1 reinstall the controller served the old index.lp and
#                        api.lp but the new style.css; the likely cause is a page cache keyed on modification time. --reproducible keeps
#                        the old fixed time (same input = same bytes).
#   v1.0.0 (2026-12-29): Initial release.
# =============================================================================
import argparse, gzip, hashlib, io, os, re, shutil, subprocess, sys, tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
SRC = os.path.join(ROOT, "ipk")
DIST = os.path.join(ROOT, "dist")
MTIME = int(__import__("time").time())   # build time: the controller seems to cache compiled .lp pages by modification time (1.1.1 kept its
                                         # old pages because every file carried the same fixed time). --reproducible restores a fixed time.
CONTROL_FIELDS = ("Package", "Version", "Architecture", "Title", "Type", "Brand", "Verified", "Developer", "Description")
SECRET_PATTERNS = [
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"), "private key"),
    (re.compile(r"(?i)password\s*=\s*[\"'][^\"']{4,}[\"']"), "password literal"),
    (re.compile(r"AKIA[0-9A-Z]{16}"), "AWS key id"),
]
# The Sonos docs sample key is public and intentionally present in lanapi.lua (and mentioned in docs); anything else that looks like a
# UUID key assigned to an api_key is flagged.
SAMPLE_KEY = "123e4567-e89b-12d3-a456-426655440000"


def die(msg):
    sys.exit("build_ipk: " + msg)


def read_control(path, version):
    text = open(path, encoding="utf-8").read()
    fields = {}
    for line in text.splitlines():
        if not line.strip():
            continue
        if ":" not in line:
            die("control: bad line %r" % line)
        k, v = line.split(":", 1)
        fields[k.strip()] = v.strip()
    for k in CONTROL_FIELDS:
        if not fields.get(k):
            die("control: missing field " + k)
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", fields["Package"]):
        die("control: Package must be letters, digits, - and _ (max 64)")
    if fields["Architecture"] != "all":
        die("control: Architecture must be all")
    if version:
        fields["Version"] = version
    return fields


def control_text(fields, installed_size):
    order = list(CONTROL_FIELDS) + [k for k in fields if k not in CONTROL_FIELDS and k != "Installed-Size"]
    lines = ["%s: %s" % (k, fields[k]) for k in order if k in fields]
    lines.append("Installed-Size: %d" % installed_size)
    return "\n".join(lines) + "\n"


def lua_check(path):
    for tool in (["luajit", "-bl"], ["luac", "-p"]):
        if shutil.which(tool[0]):
            r = subprocess.run(tool + [path], capture_output=True)        # -bl prints a bytecode listing (not UTF-8)
            if r.returncode != 0:
                die("syntax error in %s:\n%s" % (path, r.stderr.decode("utf-8", "replace").strip()))
            return tool[0]
    die("neither luajit nor luac is installed, cannot check %s" % path)


def svg_check(path):
    if shutil.which("xmllint"):
        r = subprocess.run(["xmllint", "--noout", path], capture_output=True, text=True)
        if r.returncode != 0:
            die("bad SVG %s:\n%s" % (path, r.stderr.strip()))


def scan_secrets(path, data):
    text = data.decode("utf-8", "replace")
    for rx, what in SECRET_PATTERNS:
        if rx.search(text):
            die("%s looks like it contains a %s" % (path, what))
    for m in re.finditer(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", text):
        if m.group(0) != SAMPLE_KEY:
            die("%s contains a UUID that is not the public sample key: %s" % (path, m.group(0)))
    pw = os.environ.get("CBUS_ADMIN_PASSWORD")           # if set in this shell, make sure it is not in any packed file
    if pw and pw in text:
        die("%s contains the admin password" % path)


def collect(root):
    out = []
    for base, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        for f in sorted(files):
            if f.startswith(".") or f.startswith("._") or f.endswith("~"):
                continue
            full = os.path.join(base, f)
            out.append((os.path.relpath(full, root).replace(os.sep, "/"), full))
    return out


def tarinfo(name, size, mode, is_dir=False):
    ti = tarfile.TarInfo(name)
    ti.size = 0 if is_dir else size
    ti.mode = mode
    ti.uid = ti.gid = 0
    ti.uname = ti.gname = "root"
    ti.mtime = MTIME
    ti.type = tarfile.DIRTYPE if is_dir else tarfile.REGTYPE
    return ti


def make_tar_gz(entries, dirs=()):
    """entries: list of (arcname, bytes, mode). dirs: arcnames of directories to record first. Returns gzip bytes."""
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.GNU_FORMAT) as tf:
        for d in dirs:
            tf.addfile(tarinfo(d, 0, 0o755, True))
        for arc, data, mode in entries:
            tf.addfile(tarinfo(arc, len(data), mode), io.BytesIO(data))
    gz = io.BytesIO()
    with gzip.GzipFile(filename="", fileobj=gz, mode="wb", mtime=0, compresslevel=9) as g:
        g.write(raw.getvalue())
    return gz.getvalue()


def ar_archive(members):
    out = b"!<arch>\n"
    for name, data in members:
        hdr = "%-16s%-12d%-6d%-6d%-8o%-10d`\n" % (name + "/", MTIME, 0, 0, 0o100644, len(data))
        out += hdr.encode() + data
        if len(data) % 2:
            out += b"\n"
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--test", action="store_true", help="run the offline tests first")
    ap.add_argument("--ar", action="store_true", help="also write an ar-format variant")
    ap.add_argument("--reproducible", action="store_true", help="use the fixed 2026-12-29 file time (same input = same bytes)")
    ap.add_argument("--version", default="", help="override the control Version")
    ap.add_argument("--no-scripts", action="store_true", help="leave postinst and prerm out of control.tar.gz")
    a = ap.parse_args()
    global MTIME
    if a.reproducible:
        MTIME = 1798502400

    if a.test:
        r = subprocess.run(["luajit", os.path.join(ROOT, "test", "run_tests.lua")], cwd=ROOT)
        if r.returncode != 0:
            die("offline tests failed")

    fields = read_control(os.path.join(SRC, "control", "control"), a.version)
    pkg, ver = fields["Package"], fields["Version"]

    # ---- data tree ----------------------------------------------------------------------------------------------------
    data_root = os.path.join(SRC, "data")
    files = collect(data_root)
    if not any(n.endswith("daemon/%s/daemon.lua" % pkg) for n, _ in files):
        die("store/daemon/%s/daemon.lua is missing" % pkg)
    if not any(n.endswith("data/%s/index.lp" % pkg) for n, _ in files):
        die("store/data/%s/index.lp is missing (apps need an index page)" % pkg)
    if not any(re.search(r"data/%s/icon\.(svg|png)$" % re.escape(pkg), n) for n, _ in files):
        die("store/data/%s/icon.svg is missing" % pkg)
    checkers = set()
    entries, dirs, total = [], set(), 0
    for rel, full in files:
        raw = open(full, "rb").read()
        if rel.endswith(".lua"):
            checkers.add(lua_check(full))
        if rel.endswith(".svg"):
            svg_check(full)
        scan_secrets(rel, raw)
        arc = "./" + rel
        parts = arc.split("/")
        for i in range(2, len(parts)):
            dirs.add("/".join(parts[:i]))
        mode = 0o755 if rel.endswith("/daemon.lua") else 0o644
        entries.append((arc, raw, mode))
        total += len(raw)
    dirs = ["./"] + sorted(dirs)
    entries.sort(key=lambda e: e[0])
    data_gz = make_tar_gz(entries, dirs)

    # ---- control tree ---------------------------------------------------------------------------------------------------
    ctl = [("control", control_text(fields, (total + 1023) // 1024).encode("utf-8"), 0o644)]
    if not a.no_scripts:
        for n in ("postinst", "prerm"):
            p = os.path.join(SRC, "control", n)
            if os.path.exists(p):
                raw = open(p, "rb").read()
                scan_secrets(n, raw)
                ctl.append((n, raw, 0o755))
    ctl_gz = make_tar_gz(ctl)

    # ---- outer file: a gzip-compressed tar with the two members ------------------------------------------------------------
    outer_raw = io.BytesIO()
    with tarfile.open(fileobj=outer_raw, mode="w", format=tarfile.GNU_FORMAT) as tf:
        for name, data in (("control.tar.gz", ctl_gz), ("data.tar.gz", data_gz)):
            tf.addfile(tarinfo(name, len(data), 0o644), io.BytesIO(data))
    outer = io.BytesIO()
    with gzip.GzipFile(filename="", fileobj=outer, mode="wb", mtime=0, compresslevel=9) as g:
        g.write(outer_raw.getvalue())

    os.makedirs(DIST, exist_ok=True)
    target = os.path.join(DIST, "%s_%s_all.ipk" % (pkg, ver))
    open(target, "wb").write(outer.getvalue())
    print("wrote %s  %d bytes  sha256 %s" % (os.path.relpath(target, ROOT), len(outer.getvalue()), hashlib.sha256(outer.getvalue()).hexdigest()[:16]))
    print("  %d files, %s KB installed, syntax checked with %s" % (len(files), (total + 1023) // 1024, "/".join(sorted(checkers))))
    if a.ar:
        t2 = os.path.join(DIST, "%s_%s_all.ar.ipk" % (pkg, ver))
        open(t2, "wb").write(ar_archive([("debian-binary", b"2.0\n"), ("control.tar.gz", ctl_gz), ("data.tar.gz", data_gz)]))
        print("wrote %s (ar variant, not the verified format)" % os.path.relpath(t2, ROOT))
    verify(target, pkg)


def verify(path, pkg):
    """Re-open the finished file the way an installer would and check structure."""
    with tarfile.open(path, "r:gz") as tf:
        names = tf.getnames()
        if names != ["control.tar.gz", "data.tar.gz"]:
            die("outer members wrong: %r" % names)
        for m in tf.getmembers():
            if m.uid or m.gid or m.name.startswith("._"):
                die("bad member " + m.name)
        ctl = tarfile.open(fileobj=io.BytesIO(tf.extractfile("control.tar.gz").read()), mode="r:gz")
        dat = tarfile.open(fileobj=io.BytesIO(tf.extractfile("data.tar.gz").read()), mode="r:gz")
        if "control" not in ctl.getnames():
            die("control file missing inside control.tar.gz")
        bad = [n for n in dat.getnames() if "/._" in n or n.startswith("._")]
        if bad:
            die("AppleDouble files in data: %r" % bad)
        if not any(n == "./store/daemon/%s/daemon.lua" % pkg for n in dat.getnames()):
            die("daemon missing from data.tar.gz")
    print("verified: gzip tar, members control.tar.gz + data.tar.gz, no debian-binary, no ._ files, uid/gid 0")


if __name__ == "__main__":
    main()
