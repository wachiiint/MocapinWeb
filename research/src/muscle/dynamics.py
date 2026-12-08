"""Step 5: Estimate ground reaction forces (CoM Newton-Euler) and muscle forces (MocoInverse)."""
import argparse
import math
import os
from pathlib import Path
import sys
import numpy as np
import opensim

RESEARCH_DIR = Path(__file__).resolve().parents[2]
sys.path.append(str(RESEARCH_DIR / "src" / "opensim"))
from _log import redirect_c_logs

LOWER_LIMB_PREFIXES = (
    "add", "bf", "edl", "ehl", "fdl", "fhl", "gas", "gl", "grac", "iliac", "pect",
    "per", "piri", "psoas", "quadfem", "recfem", "sart", "semi", "soleus", "tfl", "tib", "vas",
)
WELD_JOINTS = [
    "mtp_r", "mtp_l", "L4_L5_IVDjnt", "L3_L4_IVDjnt", "L2_L3_IVD_jnt", "L1_L2_IVD_jnt",
    "L1_T12_IVD_jnt", "Abdjnt", "head_torso", "radius_hand_r", "radius_hand_l",
]
TORQUE_PREFIXES = ("L5_S1_", "arm_", "elbow_", "pro_sup_")
GRF_COLS = [
    "ground_force_r_vx", "ground_force_r_vy", "ground_force_r_vz",
    "ground_force_r_px", "ground_force_r_py", "ground_force_r_pz",
    "ground_force_l_vx", "ground_force_l_vy", "ground_force_l_vz",
    "ground_force_l_px", "ground_force_l_py", "ground_force_l_pz",
    "ground_torque_r_x", "ground_torque_r_y", "ground_torque_r_z",
    "ground_torque_l_x", "ground_torque_l_y", "ground_torque_l_z",
]


def find_inputs(target_dir: Path) -> tuple[Path, Path]:
    """Locate .osim (preferring *_personal.osim) and *_LSTM.mot in target/kinematics."""
    kin_dir = target_dir / "kinematics"
    mots = sorted(kin_dir.glob("*_LSTM.mot"))
    if not mots:
        raise FileNotFoundError(f"No *_LSTM.mot found in {kin_dir}")
    personal = sorted(kin_dir.glob("*_personal.osim"))
    osims = personal or sorted(p for p in kin_dir.glob("*.osim") if not p.stem.endswith("_personal"))
    if not osims:
        raise FileNotFoundError(f"No .osim model found in {kin_dir}")
    return osims[0], mots[0]


def _save_filtered_sto(table: opensim.TimeSeriesTable, suffix: str, out_path: Path) -> None:
    for lbl in list(table.getColumnLabels()):
        if not lbl.endswith(suffix):
            table.removeColumn(lbl)
    opensim.STOFileAdapter.write(table, str(out_path))


def _foot_contact_state(spheres: list, state: opensim.State) -> tuple[float, np.ndarray]:
    """Return lowest sphere bottom y and soft-min weighted contact point in ground."""
    pts = np.array([
        [
            (p := s.getFrame().findStationLocationInGround(state, s.get_location())).get(0),
            p.get(1) - s.getRadius(),
            p.get(2),
        ]
        for s in spheres
    ])
    min_y = float(pts[:, 1].min())
    w = np.exp(-(pts[:, 1] - min_y) / 0.015)
    w /= w.sum()
    cop = (w[:, None] * pts).sum(axis=0)
    return min_y, cop


def estimate_grf(osim_path: Path, mot_path: Path, muscle_dir: Path) -> Path:
    """Stage 5a: CoM Newton-Euler net force split smoothly across stance feet -> grf.mot."""
    model = opensim.Model(str(osim_path))
    state = model.initSystem()
    kp = opensim.TableProcessor(str(mot_path))
    kp.append(opensim.TabOpLowPassFilter(6.0))
    kin_tab = kp.process(model)

    in_deg = not kin_tab.hasTableMetaDataKey("inDegrees") or kin_tab.getTableMetaDataString("inDegrees").lower() == "yes"
    coords = model.getCoordinateSet()
    cmap = [
        (i, coords.get(lbl), math.pi / 180.0 if in_deg and coords.get(lbl).getMotionType() == opensim.Coordinate.Rotational else 1.0)
        for i, lbl in enumerate(kin_tab.getColumnLabels()) if coords.contains(lbl)
    ]
    cgeom = model.getContactGeometrySet()
    r_spheres = [opensim.ContactSphere.safeDownCast(cgeom.get(f"s{k}_r")) for k in range(1, 7)]
    l_spheres = [opensim.ContactSphere.safeDownCast(cgeom.get(f"s{k}_l")) for k in range(1, 7)]

    times = np.array(list(kin_tab.getIndependentColumn()), dtype=float)
    n = len(times)
    com = np.zeros((n, 3))
    ry, ly = np.zeros(n), np.zeros(n)
    rcop, lcop = np.zeros((n, 3)), np.zeros((n, 3))

    for r in range(n):
        row = kin_tab.getRowAtIndex(r)
        for idx, c, sc in cmap:
            c.setValue(state, float(row.getElt(0, idx)) * sc, False)
        model.realizePosition(state)
        cpos = model.calcMassCenterPosition(state)
        com[r] = (cpos.get(0), cpos.get(1), cpos.get(2))
        ry[r], rcop[r] = _foot_contact_state(r_spheres, state)
        ly[r], lcop[r] = _foot_contact_state(l_spheres, state)

    a_com = np.gradient(np.gradient(com, times, axis=0), times, axis=0)
    g = model.getGravity()
    f_net = model.getTotalMass(state) * (a_com - np.array([g.get(0), g.get(1), g.get(2)]))
    f_net[:, 1] = np.maximum(f_net[:, 1], 0.0)

    wr = 1.0 / (1.0 + np.exp((ry - ly) / 0.025))
    wl = 1.0 - wr
    fr = wr[:, None] * f_net
    fl = wl[:, None] * f_net

    table = opensim.TimeSeriesTable()
    table.setColumnLabels(GRF_COLS)
    zeros = np.zeros((n, 3))
    mat = np.hstack([fr, rcop, fl, lcop, zeros, zeros])
    for r in range(n):
        rv = opensim.RowVector(len(GRF_COLS))
        for j, val in enumerate(mat[r]):
            rv[j] = float(val)
        table.appendRow(float(times[r]), rv)
    table.addTableMetaDataString("nRows", str(n))
    table.addTableMetaDataString("nColumns", str(len(GRF_COLS) + 1))
    table.addTableMetaDataString("inDegrees", "no")

    grf_path = muscle_dir / "grf.mot"
    opensim.STOFileAdapter.write(table, str(grf_path))
    return grf_path


def run_muscle_solve(osim_path: Path, mot_path: Path, grf_path: Path, muscle_dir: Path, mesh_interval: float) -> None:
    """Stage 5b: MocoInverse over 80 lower-limb muscles -> muscle_forces.sto & muscle_activations.sto."""
    ext_xml = muscle_dir / "_external_loads_tmp.xml"
    ext = opensim.ExternalLoads()
    ext.setDataFileName(str(grf_path.resolve()))
    for name, body, s in (("right_grf", "calcn_r", "r"), ("left_grf", "calcn_l", "l")):
        ef = opensim.ExternalForce()
        ef.setName(name)
        ef.setAppliedToBodyName(body)
        ef.setForceExpressedInBodyName("ground")
        ef.setPointExpressedInBodyName("ground")
        ef.setForceIdentifier(f"ground_force_{s}_v")
        ef.setPointIdentifier(f"ground_force_{s}_p")
        ef.setTorqueIdentifier(f"ground_torque_{s}_")
        ext.cloneAndAppend(ef)
    ext.printToXML(str(ext_xml))

    model = opensim.Model(str(osim_path))
    model.updConstraintSet().clearAndDestroy()
    fset = model.updForceSet()
    for idx in range(fset.getSize() - 1, -1, -1):
        f = fset.get(idx)
        cls = f.getConcreteClassName()
        if cls == "SmoothSphereHalfSpaceForce" or ("Muscle" in cls and not f.getName().lower().startswith(LOWER_LIMB_PREFIXES)):
            fset.remove(idx)

    welds = opensim.StdVectorString()
    for j in WELD_JOINTS:
        welds.append(j)
    proc = opensim.ModelProcessor(model)
    proc.append(opensim.ModOpReplaceJointsWithWelds(welds))
    proc.append(opensim.ModOpAddExternalLoads(str(ext_xml)))
    proc.append(opensim.ModOpIgnoreTendonCompliance())
    proc.append(opensim.ModOpFiberDampingDGF(0.01))
    proc.append(opensim.ModOpAddReserves(25.0))
    inv_model = proc.process()
    for i in range(inv_model.updForceSet().getSize()):
        act = opensim.CoordinateActuator.safeDownCast(inv_model.updForceSet().get(i))
        if act is not None and act.get_coordinate().startswith(TORQUE_PREFIXES):
            act.setOptimalForce(250.0)
    inv_model.finalizeConnections()
    inv_model.initSystem()

    kp = opensim.TableProcessor(str(mot_path))
    kp.append(opensim.TabOpLowPassFilter(6.0))
    kin_tab = kp.process(inv_model)
    times = list(kin_tab.getIndependentColumn())

    inv = opensim.MocoInverse()
    inv.setName("muscle_inverse")
    inv.setModel(opensim.ModelProcessor(inv_model))
    inv.setKinematics(opensim.TableProcessor(kin_tab))
    inv.set_kinematics_allow_extra_columns(True)
    inv.set_initial_time(times[0])
    inv.set_final_time(times[-1])
    inv.set_mesh_interval(mesh_interval)
    inv.set_minimize_sum_squared_activations(True)
    inv.set_reserves_weight(5.0)
    inv.set_convergence_tolerance(1e-2)
    inv.set_constraint_tolerance(1e-2)
    inv.set_max_iterations(300)
    inv.append_output_paths(".*tendon_force")

    inv_sol = inv.solve()
    moco_sol = inv_sol.getMocoSolution()
    if not moco_sol.success():
        print(f"[warn] stage 5b did not fully converge: {moco_sol.getStatus()}", flush=True)
        moco_sol.unseal()
    _save_filtered_sto(inv_sol.getOutputs(), "|tendon_force", muscle_dir / "muscle_forces.sto")
    _save_filtered_sto(moco_sol.exportToStatesTable(), "/activation", muscle_dir / "muscle_activations.sto")
    ext_xml.unlink(missing_ok=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", type=Path, default=RESEARCH_DIR / "target")
    parser.add_argument("--mesh-interval", type=float, default=0.04, help="MocoInverse mesh interval (s)")
    args = parser.parse_args()

    target_dir = args.target.resolve()
    muscle_dir = target_dir / "muscle"
    muscle_dir.mkdir(parents=True, exist_ok=True)
    log_path = target_dir / "logs.txt"
    osim_path, mot_path = find_inputs(target_dir)
    os.chdir(muscle_dir)

    opensim.Logger.removeFileSink()
    opensim.Logger.setLevelString("Info")
    print(f"[run]  stage 5a CoM GRF ({osim_path.name})...", flush=True)
    with redirect_c_logs(log_path):
        grf_path = estimate_grf(osim_path, mot_path, muscle_dir)
    print("[run]  stage 5b MocoInverse (80 lower-limb muscles)...", flush=True)
    with redirect_c_logs(log_path):
        run_muscle_solve(osim_path, mot_path, grf_path, muscle_dir, args.mesh_interval)
    for pat in ("opensim.log", "delete_this_to_stop_optimization__*.txt"):
        for tmp in muscle_dir.glob(pat):
            tmp.unlink(missing_ok=True)
    print(f"[done] {muscle_dir}")


if __name__ == "__main__":
    main()
