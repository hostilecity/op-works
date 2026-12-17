"""Writes a VM whose services file was edited by hand since the console wrote it, in the tenant root given (Infra CI's
check that such a file fails the run, R116-4): main's own VMs may be none, so the check doesn't depend on them."""
import hashlib
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import inventory  # noqa: E402

root = Path(sys.argv[1])
root.mkdir(parents=True)
(root / "instance_ci-edited.tf").write_text('module "ci-edited" {}\n')
body = "docker: {}\n"
checksum = hashlib.sha256(body.encode()).hexdigest()
(root / "instance_ci-edited.services.yml").write_text(f"{inventory.FIRST_LINE}{inventory.SECOND_LINES[0]}\n# checksum: sha256:{checksum}\n\n{body}# edited\n")
