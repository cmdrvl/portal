"""Render the release formula from the four archive checksums."""
import hashlib
from pathlib import Path
import sys

version, directory = sys.argv[1:]
print(f'''class Portal < Formula
  desc "Compile boundary policies and replay decisions offline"
  homepage "https://github.com/cmdrvl/portal"
  version "{version}"
  license "MIT"
  depends_on "gmp"
''')
for system, triple in (("macos", "apple-darwin"), ("linux", "unknown-linux-gnu")):
    print(f"  on_{system} do\n    if Hardware::CPU.arm?")
    for arch in ("aarch64", "x86_64"):
        if arch == "x86_64":
            print("    else")
        name = f"portal-{version}-{arch}-{triple}.tar.gz"
        digest = hashlib.sha256((Path(directory) / name).read_bytes()).hexdigest()
        print(f'      url "https://github.com/cmdrvl/portal/releases/download/v{version}/{name}"')
        print(f'      sha256 "{digest}"')
    print("    end\n  end\n")
print('''  def install
    bin.install "portal"
    bin.install "portal-compiler"
    bin.install "portal-gate"
    bin.install "covenant"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/portal --version")
  end
end''')
