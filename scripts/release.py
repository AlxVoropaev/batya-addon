"""Pack the Chrome extension with its persistent signing key and write its update feed."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from urllib.parse import urlsplit
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--key", type=Path, required=True)
    parser.add_argument("--repository-url", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--chrome", default=os.environ.get("CHROME_BIN", "google-chrome"))
    args = parser.parse_args()
    repository = args.repository_url.rstrip("/")
    url = urlsplit(repository)
    if (url.scheme != "https" or url.netloc != "github.com" or url.query or url.fragment
            or not re.fullmatch(r"/[A-Za-z0-9-]+/[A-Za-z0-9_.-]+", url.path)):
        parser.error("--repository-url must be a GitHub repository HTTPS URL")
    releases = f"{repository}/releases"
    source = ROOT / "extension"
    manifest = json.loads((source / "manifest.json").read_text())
    version = manifest["version"]
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,3}", version) or args.tag != f"v{version}":
        parser.error("tag must be v followed by the exact extension version")

    public_key = subprocess.check_output(
        ["openssl", "pkey", "-in", args.key, "-pubout", "-outform", "DER"]
    )
    digest = hashlib.sha256(public_key).hexdigest()[:32]
    extension_id = digest.translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))
    filename = f"batya-{version}.crx"
    with tempfile.TemporaryDirectory() as temp:
        stage = Path(temp) / "extension"
        shutil.copytree(source, stage, ignore=shutil.ignore_patterns(".DS_Store", "__pycache__"))
        manifest["update_url"] = f"{releases}/latest/download/updates.xml"
        (stage / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2))
        subprocess.run([args.chrome, "--headless", "--disable-gpu", "--disable-crash-reporter",
                        f"--user-data-dir={temp}/profile", f"--pack-extension={stage}",
                        f"--pack-extension-key={args.key.resolve()}"], check=True, timeout=60)
        crx = stage.with_suffix(".crx")
        with crx.open("rb") as package:
            if package.read(8) != b"Cr24\x03\0\0\0":
                raise ValueError("Chrome did not produce a CRX3 package")
        args.out.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(crx, args.out / filename)
    feed = ET.Element("gupdate", xmlns="http://www.google.com/update2/response", protocol="2.0")
    app = ET.SubElement(feed, "app", appid=extension_id)
    ET.SubElement(app, "updatecheck", codebase=f"{releases}/download/{args.tag}/{filename}", version=version)
    ET.ElementTree(feed).write(args.out / "updates.xml", encoding="utf-8", xml_declaration=True)
    print(f"{filename} • extension ID {extension_id}")


if __name__ == "__main__":
    main()
