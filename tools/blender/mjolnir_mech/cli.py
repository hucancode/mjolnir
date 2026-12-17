"""The engine's mech command line: unit meshes, joints and checks, asked of the engine and never worked out here."""
import json
import os
import subprocess

import bpy


def path():
    return os.environ.get("MECH_CLI") or bpy.context.preferences.addons[__package__].preferences.cli_path


def run(args, stdin=None, allow_failure=False):
    done = subprocess.run([path(), *args], input=stdin, capture_output=True, text=True)
    if done.returncode != 0 and not allow_failure:
        raise RuntimeError(f"mech {' '.join(args)} failed: {done.stderr or done.stdout}")
    return json.loads(done.stdout) if done.stdout.strip() else None
