#!/usr/bin/env bash
set -euo pipefail

pub_cache_base="${PUB_CACHE:-$HOME/.pub-cache}"
hosted_root="$pub_cache_base/hosted/pub.dev"

python3 - "$hosted_root" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])


def replace_once(path: Path, old: str, new: str) -> None:
    source = path.read_text()
    if new in source:
        return
    if old not in source:
        raise SystemExit(f"Expected text not found in {path}: {old!r}")
    path.write_text(source.replace(old, new, 1))


file_picker = root / "file_picker-10.2.4/android/build.gradle"
replace_once(file_picker, "compileSdk 34", "compileSdk 36")
replace_once(file_picker, "jvmTarget = '1.8'", "jvmTarget = '11'")

for package in ("super_native_extensions-0.9.1", "irondash_engine_context-0.5.5"):
    gradle_file = root / package / "android/build.gradle"
    replace_once(gradle_file, "compileSdkVersion 31", "compileSdkVersion 36")

    plugin_file = root / package / "cargokit/gradle/plugin.gradle"
    source = plugin_file.read_text()

    import_anchor = "import org.apache.tools.ant.taskdefs.condition.Os"
    imports = (
        import_anchor
        + "\nimport org.gradle.process.ExecOperations"
        + "\nimport javax.inject.Inject"
    )
    if "import org.gradle.process.ExecOperations" not in source:
        if import_anchor not in source:
            raise SystemExit(f"Import anchor not found in {plugin_file}")
        source = source.replace(import_anchor, imports, 1)

    class_anchor = "abstract class CargoKitBuildTask extends DefaultTask {"
    accessor = (
        class_anchor
        + "\n\n    @Inject"
        + "\n    abstract ExecOperations getExecOperations()"
    )
    if "abstract ExecOperations getExecOperations()" not in source:
        if class_anchor not in source:
            raise SystemExit(f"Class anchor not found in {plugin_file}")
        source = source.replace(class_anchor, accessor, 1)

    source = source.replace("project.exec {", "execOperations.exec {")
    if source.count("execOperations.exec {") != 2 or "project.exec {" in source:
        raise SystemExit(f"Unexpected CargoKit exec calls in {plugin_file}")
    plugin_file.write_text(source)
PY
