"""Exercise the released cache API from a temporary Mooncakes consumer."""

import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", default="js,wasm-gc")
    args = parser.parse_args()
    tools = Path(__file__).resolve().parent
    manifest = (tools.parent / "moon.mod").read_text(encoding="utf-8")
    version = re.search(r'^version = "([^"]+)"$', manifest, re.MULTILINE)[1]
    module = "GPT-7-Bel/moongraphcache"
    with tempfile.TemporaryDirectory(prefix="moongraphcache-consumer-") as tmp:
        root = Path(tmp).resolve()
        if any((parent / "moon.work").exists() for parent in root.parents):
            raise RuntimeError("Choose a temporary directory outside a Moon workspace")
        (root / "moon.mod").write_text(
            'name = "example/cache_consumer"\nversion = "0.0.1"\n', encoding="utf-8"
        )
        (root / "moon.pkg").write_text(
            f'import {{ "{module}" @cache }} for "test"\n', encoding="utf-8"
        )
        shutil.copyfile(tools / "registry_smoke.mbt.txt", root / "consumer_test.mbt")
        subprocess.run(["moon", "update"], cwd=root, check=True)
        subprocess.run(["moon", "add", f"{module}@{version}"], cwd=root, check=True)
        tree = json.loads(subprocess.check_output(["moon", "tree", "--json"], cwd=root))
        dependency = next(item for item in tree["modules"] if item["name"] == module)
        if (dependency["version"] != version or dependency["source"]["kind"] != "registry"
                or dependency["workspace_member"]):
            raise RuntimeError(f"Unexpected dependency resolution: {dependency}")
        print(f"Resolved {module}@{version} from Mooncakes", flush=True)
        subprocess.run(["moon", "test", "--target", args.target], cwd=root, check=True)


if __name__ == "__main__":
    main()
