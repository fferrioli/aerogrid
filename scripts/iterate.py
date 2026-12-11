#!/usr/bin/env python3
"""Reinstall already-built products on an approved development Mac, or fail closed."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time

import install

APP = "AeroGrid.app"
SERVICE = "AeroGrid Backend.app"


def check_signatures(staged):
    for bundle in staged:
        before = install.designated_requirement(install.APPS / bundle.name)
        after = install.designated_requirement(bundle)
        if not before or "certificate leaf" not in before or before != after:
            raise RuntimeError(f"{bundle.name}: la firma cambió o no es estable. No se cerró AeroGrid.")


def ready(health, paused):
    return (health.get("accessibilityGranted") is True and health.get("backendReady") is True
            and health.get("paused") is paused and health.get("pauseChanging") is False
            and health.get("managementEnabled") is (not paused)
            and (paused or health.get("gestureInputReady") is True)
            and health.get("reconciliationGate") == "open")


def service_ready(cli, paused):
    result = subprocess.run([str(cli), "grid-layout", "management-status"],
                            capture_output=True, text=True, timeout=5, check=True)
    status = json.loads(result.stdout)
    return status.get("ready") is True and status.get("enabled") is (not paused)


def quit_controller():
    # Use the controller's normal shutdown path. Never force-quit or target standalone AeroSpace.
    subprocess.run(["/usr/bin/swift", "-e", '''
        import AppKit
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "local.AeroGrid")
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              apps.count == 1, let app = apps.first,
              app.executableURL?.path == CommandLine.arguments.last, app.terminate() else { exit(1) }
    ''', str(install.APPS / APP / "Contents/MacOS/AeroGrid")], check=True, timeout=45)
    deadline = time.monotonic() + 25
    while True:
        try:
            install.ensure_apps_stopped()
            return
        except RuntimeError:
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.25)


def iterate(check_only):
    identity = install.signing_identity()
    if not identity:
        raise RuntimeError("Falta la identidad local estable. Revisá scripts/setup-signing.py --status.")
    cli = install.APPS / SERVICE / "Contents/Resources/aerospace"
    config_path = install.SUPPORT / "config.json"
    health_path = install.SUPPORT / "health.json"
    with tempfile.TemporaryDirectory(prefix=".aerogrid-iteration-", dir=install.APPS) as temporary:
        staged = install.stage_bundles(Path(temporary), identity)
        check_signatures(staged)
        config = json.loads(config_path.read_text())
        if config.get("backendPath") != str(cli):
            raise RuntimeError("La configuración no usa el motor incluido.")
        install.validate_configuration(config)
        health = json.loads(health_path.read_text())
        paused = health.get("paused") is True
        if not ready(health, paused) or not service_ready(cli, paused):
            raise RuntimeError("Revisá la sesión, los permisos y el estado del motor antes de instalar.")
        print("Firmas, configuración, permisos y motor verificados.")
        if check_only:
            return
        try:
            quit_controller()
            if json.loads(config_path.read_text()) != config:
                raise RuntimeError("La configuración cambió durante el cierre.")
            previous = health_path.stat().st_mtime_ns
            install.ensure_apps_stopped()
            install.commit_install(staged, config, None, None, None, bundles_only=True)
            print(f"Respaldo: {install.BACKUPS}")
        finally:
            subprocess.run(["/usr/bin/open", str(install.APPS / APP)], check=True, timeout=15)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            try:
                if (health_path.stat().st_mtime_ns > previous and ready(json.loads(health_path.read_text()), paused)
                        and service_ready(cli, paused)):
                    print("AeroGrid y su motor volvieron a responder con el estado anterior.")
                    return
            except (OSError, ValueError, subprocess.SubprocessError):
                pass
            time.sleep(0.4)
        raise RuntimeError("No se pudo confirmar la recuperación. Revisá AeroGrid y el respaldo indicado.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verificar sin cerrar ni instalar.")
    try:
        iterate(parser.parse_args().check)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        raise SystemExit(str(error))
