# Research pipeline
[Anti-Slop: 60% - @wachi - frustration, will append later]
Offline Python version of the Data pipeline in [docs/architect.md](../docs/architect.md). Never imported by the backend.

## Workspace

### Directory
```txt
.
├── Makefile                    # shortcuts to run individual stages or full pipeline
├── src
│   ├── pose/pose2sim.py        # 1. video + calib -> augmented .trc
│   ├── opensim/
│   │   ├── scale.py            # 2. .trc + height/mass -> scaled .osim
│   │   ├── ik.py               # 3. .osim + .trc -> joint angles .mot
│   │   └── fmax.py             # 4. .osim + optional MRI -> personal .osim
│   └── muscle/
│       └── dynamics.py         # 5. .osim + .mot -> GRF + muscle forces
├── config                      # muscle_map.json, mri_manifest.example.json
├── scripts                     # setup_demo.sh, clean.sh
├── data                        # input: videos/, calibration/, optional Config.toml, mri_manifest.json
├── target                      # output: pose-3d/*.trc, kinematics/*, muscle/*, logs.txt
├── models                      # .osim, setup XMLs
└── viewer                      # trc.html, mot.html, fmax.html, dynamics.html
```

### Environments
```txt
research/.venv/     # git-ignored
├── pose            # step 1–5: Pose2Sim + OpenSim Moco
└── wham            # [planned] 1-camera path: WHAM
```

## Usage

### Installation
```bash
cd research
uv venv .venv/pose --python 3.12          # new env
source .venv/pose/bin/activate
uv pip install pose2sim                   # pulls opensim, rtmlib, onnxruntime
uv pip install onnxruntime-gpu            # [OPTIONAL] for GPU with CUDA
```

### Demo data
```bash
bash scripts/setup_demo.sh                # 2 cameras (default)
bash scripts/setup_demo.sh 4              # 4 cameras
```
- Copies `Demo_SinglePerson` videos and `Config.toml` from `Pose2Sim` into `data/`
- Converts `Calib.qca.txt` into `Calib_qualisys.toml`
- Keeps only the first 2 cameras by default, or all 4 if passed `4`

### Run
[Anti-Slop: 80% - @wachi @duckin - already tried]

- Main pipeline
```bash
# 1. Video -> 3D markers
python src/pose/pose2sim.py --height 1.72 --mass 70   # -> target/pose-3d/*_LSTM.trc
xdg-open viewer/trc.html                              # [OPTIONAL] pick *_LSTM.trc (orange = keypoint, blue = augmented)

# 2. Scale model + Inverse Kinematics + Personal Fmax
python src/opensim/scale.py --height 1.72 --mass 70   # -> target/kinematics/*.osim
python src/opensim/ik.py                              # -> target/kinematics/*.mot
xdg-open viewer/mot.html                              # [OPTIONAL] pick *.mot (joint angles + ROM)
python src/opensim/fmax.py                            # -> target/kinematics/*_personal.osim (generic if no MRI)
python src/opensim/fmax.py --manifest config/mri_manifest.example.json  # [OPTIONAL] test MRI mode
xdg-open viewer/fmax.html                             # [OPTIONAL] pick fmax_summary.json (Generic vs Personal Fmax)

# 3. Dynamics (GRF + muscle forces via OpenSim Moco)
python src/muscle/dynamics.py                           # -> target/muscle/grf.mot, muscle_forces.sto, muscle_activations.sto
xdg-open viewer/dynamics.html                         # [OPTIONAL] pick grf.mot, muscle_forces.sto, or muscle_activations.sto

# 4. Clean generated files
bash scripts/clean.sh                                 # remove target/ (pass --all to also remove data/)
```

- Make shortcuts (run all stages at once, override any variable)
```bash
make all                                                      # stages 1-5 (default height=1.72, mass=70)
make demo CAMS=4 && make all                                  # switch to 4-camera demo and run stages 1-5
make all HEIGHT=1.68 MASS=65 MANIFEST=config/mri_manifest.example.json MESH=0.04
```

- Pipeline Doc
```bash
# Render pipeline doc
plantuml -tpng diagrams/*.puml                        # [OPTIONAL] re-render diagrams if .puml changed
typst compile pipeline.typ                            # -> pipeline.pdf
```

> (Optional) To visualize 3D skeleton and muscles (`.osim` + `.mot`): use [OpenSim GUI](https://github.com/opensim-org/opensim-gui).

## Workflow

### Inputs (`data/`)
- `videos/*.mp4`: at least 2 camera views, e.g. `cam01.mp4`, `cam02.mp4`
- `calibration/*.toml`: camera intrinsics and extrinsics matching camera count
- `Config.toml`: optional Pose2Sim overrides; defaults to Pose2Sim's built-in config if omitted
- `mri_manifest.json`: optional per-muscle volume (`cm3`) and fat fraction (`0..1`); if omitted, generic `Fmax` is kept

### Pipeline

| Stage | Script | Output | Description | Viewer |
|---|---|---|---|---|
| 1. Pose + Triangulation | `src/pose/pose2sim.py` | `target/pose-3d/*_LSTM.trc` | Detects 2D keypoints per camera, triangulates 3D trajectories, and augments 43 anatomical markers | [viewer/trc.html](viewer/trc.html) |
| 2. Model Scaling | `src/opensim/scale.py` | `target/kinematics/*.osim` | Scales the generic 318-muscle skeleton to the subject's height, mass, and marker distances | OpenSim GUI |
| 3. Inverse Kinematics | `src/opensim/ik.py` | `target/kinematics/*.mot` | Fits the scaled skeleton to the 3D markers at each frame to compute joint angles | [viewer/mot.html](viewer/mot.html) |
| 4. Muscle Capacity | `src/opensim/fmax.py` | `target/kinematics/*_personal.osim`, `fmax_summary.json` | Updates maximum isometric muscle force from MRI volume and fat fraction, or keeps generic capacity | [viewer/fmax.html](viewer/fmax.html) |
| 5. Dynamics | `src/muscle/dynamics.py` | `target/muscle/grf.mot`, `muscle_forces.sto`, `muscle_activations.sto` | Estimates foot-ground reaction forces from center-of-mass dynamics and lower-limb muscle forces and activations via `MocoInverse` | [viewer/dynamics.html](viewer/dynamics.html) |

### Arguments

| Argument | Make Variable | Stage | Description |
|---|---|---|---|
| `data` (optional) | `DATA=data` | `pose2sim.py` | Input directory containing `videos/` and `calibration/` |
| `--target` (optional) | `TARGET=target` | All stages | Output directory for generated artifacts and `logs.txt` |
| `--height` (required) | `HEIGHT=1.72` | `pose2sim.py`, `scale.py` | Subject height in metres |
| `--mass` (required) | `MASS=70` | `pose2sim.py`, `scale.py` | Subject body mass in kilograms |
| `--manifest` (optional) | `MANIFEST=` | `fmax.py` | MRI manifest JSON with muscle volumes and fat fractions; defaults to `data/mri_manifest.json` if present |
| `--mesh-interval` (optional) | `MESH=0.04` | `dynamics.py` | OpenSim Moco collocation grid spacing in seconds |
| — | `CAMS=2` (optional) | `make demo` | Number of demo cameras to copy into `data/`, either `2` or `4` |

### Outputs (`target/`)

| File | Format / Units | Description |
|---|---|---|
| `pose-3d/*_LSTM.trc` | TRC, metres | 65 3D marker trajectories: 22 detected keypoints and 43 LSTM-augmented markers |
| `kinematics/*.osim` | OpenSim XML | Subject-scaled musculoskeletal model with 318 muscles and fitted bone lengths |
| `kinematics/*_personal.osim` | OpenSim XML | Scaled model with MRI-personalized `max_isometric_force`, or a generic copy without MRI |
| `kinematics/fmax_summary.json` | JSON, N | Per-muscle generic vs. personalized `Fmax` and fat fraction |
| `kinematics/*.mot` | MOT, degrees & m | Frame-by-frame joint angles and pelvis translations for OpenSim GUI or dynamics |
| `muscle/grf.mot` | MOT, N & N·m | Estimated 3D right and left ground reaction forces, center of pressure, and free torques |
| `muscle/muscle_forces.sto` | STO, N | Tendon pulling forces for the 80 lower-limb muscles |
| `muscle/muscle_activations.sto` | STO, `0..1` | Normalized neural activation levels from relaxed to maximal drive for the 80 lower-limb muscles |
| `logs.txt` | Text | Combined Pose2Sim, OpenSim, and IPOPT solver log |


How Pose2Sim calibrates, syncs, triangulates: [pose2sim-triangulation.md](pose2sim-triangulation.md)
