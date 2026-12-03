"""Set subject-specific muscle Fmax on scaled .osim from optional MRI manifest.

Formula (docs/architect.md):
    Fmax_m = sigma_0 * (V_m * cos(theta_m) / L_opt_m) * (1 - FF_m)

Without an MRI manifest, copies the scaled model unchanged to *_personal.osim.
"""
import argparse
import json
import math
from pathlib import Path
import opensim

from _log import redirect_c_logs

RESEARCH_DIR = Path(__file__).resolve().parents[2]
MAP_PATH = RESEARCH_DIR / "config" / "muscle_map.json"


def find_scaled_osim(kinematics_dir: Path) -> Path:
    """Return the scaled .osim produced by scale.py (excluding *_personal.osim)."""
    candidates = sorted(
        p for p in kinematics_dir.glob("*.osim") if not p.stem.endswith("_personal")
    )
    if not candidates:
        raise FileNotFoundError(f"No scaled .osim found in {kinematics_dir}")
    return candidates[0]


def apply_mri_fmax(model: opensim.Model, manifest: dict, muscle_map: dict) -> list[dict]:
    """Update max_isometric_force from MRI volumes and fat fractions."""
    sigma0 = float(
        manifest.get("specific_tension_n_per_cm2", muscle_map["default_specific_tension_n_per_cm2"])
    )
    label_map = muscle_map["muscles"]
    muscles = model.getMuscles()
    records = []

    for label, entry in manifest.get("muscles", {}).items():
        vol_cm3 = float(entry["volume_cm3"])
        ff = float(entry.get("fat_fraction", 0.0))
        if not 0.0 <= ff < 1.0:
            raise ValueError(f"{label}: fat_fraction must be in [0, 1), got {ff}")

        osim_names = label_map.get(label, [label])
        heads = [muscles.get(name) for name in osim_names if muscles.contains(name)]
        if not heads:
            continue

        # Split MRI volume across multi-head OpenSim muscles by generic volume share.
        generic_vols = [
            h.getMaxIsometricForce()
            * (h.getOptimalFiberLength() * 100.0)
            / math.cos(h.getPennationAngleAtOptimalFiberLength())
            for h in heads
        ]
        total_gen_vol = sum(generic_vols)

        for head, gen_vol in zip(heads, generic_vols):
            head_vol = vol_cm3 * (gen_vol / total_gen_vol)
            lopt_cm = head.getOptimalFiberLength() * 100.0
            penn_rad = head.getPennationAngleAtOptimalFiberLength()
            generic_fmax = head.getMaxIsometricForce()
            personal_fmax = sigma0 * (head_vol * math.cos(penn_rad) / lopt_cm) * (1.0 - ff)
            head.setMaxIsometricForce(personal_fmax)

            records.append({
                "mri_label": label,
                "opensim_muscle": head.getName(),
                "generic_fmax_n": round(generic_fmax, 2),
                "personal_fmax_n": round(personal_fmax, 2),
                "ratio": round(personal_fmax / generic_fmax, 3),
                "volume_cm3": round(head_vol, 2),
                "fat_fraction": ff,
            })

    return records


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", type=Path, default=RESEARCH_DIR / "target")
    parser.add_argument("--manifest", type=Path, default=None, help="optional MRI manifest JSON")
    args = parser.parse_args()

    target_dir = args.target.resolve()
    kinematics_dir = target_dir / "kinematics"
    scaled_osim = find_scaled_osim(kinematics_dir)
    personal_osim = kinematics_dir / f"{scaled_osim.stem}_personal.osim"
    summary_path = kinematics_dir / "fmax_summary.json"
    log_path = target_dir / "logs.txt"

    manifest_path = args.manifest
    if manifest_path is None:
        default_manifest = RESEARCH_DIR / "data" / "mri_manifest.json"
        if default_manifest.is_file():
            manifest_path = default_manifest

    opensim.Logger.removeFileSink()
    if manifest_path is None:
        print("[skip] fmax (no MRI manifest -> keeping generic Fmax)", flush=True)
        with redirect_c_logs(log_path):
            model = opensim.Model(str(scaled_osim))
            model.printToXML(str(personal_osim))
        (Path.cwd() / "opensim.log").unlink(missing_ok=True)
        summary = {"mode": "generic", "source_osim": scaled_osim.name, "muscles": []}
        summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print(f"[done] {personal_osim}")
        return

    print(f"[run]  fmax ({manifest_path.name})...", flush=True)
    manifest = json.loads(manifest_path.resolve().read_text(encoding="utf-8"))
    muscle_map = json.loads(MAP_PATH.read_text(encoding="utf-8"))
    with redirect_c_logs(log_path):
        model = opensim.Model(str(scaled_osim))
        records = apply_mri_fmax(model, manifest, muscle_map)
        model.printToXML(str(personal_osim))
    (Path.cwd() / "opensim.log").unlink(missing_ok=True)

    summary = {
        "mode": "mri",
        "manifest": str(manifest_path),
        "specific_tension_n_per_cm2": manifest.get(
            "specific_tension_n_per_cm2", muscle_map["default_specific_tension_n_per_cm2"]
        ),
        "source_osim": scaled_osim.name,
        "muscles": records,
    }
    summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"[done] {personal_osim} ({len(records)} muscles updated)")


if __name__ == "__main__":
    main()
