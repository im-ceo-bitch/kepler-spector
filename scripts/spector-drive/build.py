"""Compatibility entry for those rebuilding the previous Drive sample."""
from pathlib import Path
import subprocess
subprocess.run(['bash',str(Path(__file__).with_name('rebuild.sh'))],check=True)
