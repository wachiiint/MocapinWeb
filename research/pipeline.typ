// Technical reference for the offline research pipeline.
// Compile: typst compile research/pipeline.typ

#set page(paper: "a4", margin: 2.2cm, numbering: "1")
#set text(font: "New Computer Modern", size: 10.5pt, lang: "en")
#set par(justify: true, leading: 0.62em, spacing: 0.9em)
#set heading(numbering: (..nums) => {
  let arr = nums.pos()
  if arr.len() == 1 { str(arr.first()) + "." } else { arr.map(str).join(".") }
})
#show heading.where(level: 1): it => {
  v(1.3em, weak: true)
  block(text(size: 12.5pt, weight: "bold", it))
  v(0.5em, weak: true)
}
#show heading.where(level: 2): it => {
  v(1.0em, weak: true)
  block(text(size: 11pt, weight: "bold", it))
  v(0.4em, weak: true)
}
#show raw: set text(font: "DejaVu Sans Mono", size: 8.8pt)
#show figure.caption: set text(size: 9.5pt)
#show figure.where(kind: table): set figure.caption(position: top)

// Booktabs-style table (top, header, and bottom rules only)
#let booktabs(columns: (auto, 1fr), header, ..rows) = table(
  columns: columns,
  inset: (x: 6pt, y: 4.5pt),
  stroke: none,
  align: left,
  table.hline(stroke: 0.9pt),
  table.header(..header.map(h => strong(h))),
  table.hline(stroke: 0.5pt),
  ..rows.pos().flatten(),
  table.hline(stroke: 0.9pt),
)

// Title block (LaTeX article style)
#align(center)[
  #text(size: 15.5pt, weight: "bold")[Markerless Motion Analysis: Research Pipeline]
  #v(0.5em)
  #text(size: 10pt, fill: luma(80))[Technical Documentation · Stages 1–5]
]
#v(1.0em)

#align(center)[#text(size: 10pt, weight: "bold")[Abstract]]
#v(-0.4em)
#block(inset: (x: 1.4em))[
  #set text(size: 9.8pt)
  This document describes the offline Python pipeline used to estimate 3D human motion and musculoskeletal loading from multi-camera video. Each stage runs as an independent script reading from `data/` and writing to `target/`. The sections below cover the full dataflow and the five implemented stages: Pose2Sim, Scaling, Inverse Kinematics, Fmax, and Musculoskeletal Dynamics.
]
#v(0.6em)

= Pipeline Overview

The pipeline converts ordinary video of a person moving into 3D kinematics and muscle load estimates without optical lab markers or force plates. @fig-pipeline shows how data moves from raw recordings to clinical metrics.

#figure(
  image("diagrams/pipeline.png", width: 64%),
  caption: [Full pipeline dataflow. Solid boxes are implemented; dashed boxes are planned. Inverse Kinematics requires both `.trc` and `scaled .osim`. If no MRI scan is provided, Fmax is skipped and Dynamics uses the generic muscle strengths from the scaled model.],
) <fig-pipeline>

Videos and camera calibration enter Pose2Sim to produce 3D anatomical markers. Those markers scale a generic OpenSim skeleton to the subject's height and mass. From the scaled model, two paths run in parallel: Inverse Kinematics solves joint angles over time, while an optional MRI stage updates muscle strength. Both paths later meet in a contact-sphere dynamics simulation to estimate ground reaction forces, muscle forces, and strain.

All raw inputs stay untouched in `data/`. Every script writes its outputs and appends diagnostic logs inside `target/`.

= Multi-View Video to 3D Markers (Pose2Sim)

A single video frame only gives 2D pixel locations, not depth in the room. To recover 3D marker positions in metres, `pose2sim.py` combines two or more camera views using each camera's calibration parameters. @fig-pose2sim shows the internal stages wrapped by the script.

#figure(
  image("diagrams/pose2sim.png", width: 82%),
  caption: [Dataflow inside `pose2sim.py`, from multi-view video to 65 augmented 3D markers.],
) <fig-pose2sim>

The script runs six processing steps in sequence and stops before Pose2Sim's built-in kinematics:

+ *2D pose detection.* RTMPose (`HALPE_26`) locates 26 body and foot keypoints on every frame of each video, along with a confidence score.
+ *Time synchronization.* Because cameras do not share a hardware clock, the vertical velocity of the keypoints is smoothed at 6 Hz and cross-correlated across views to find the integer frame lag.
+ *Person matching.* If multiple people appear in view, candidate pairs across cameras are triangulated at the neck keypoint and the person with the lowest reprojection error is kept.
+ *Triangulation.* For each frame and keypoint, 2D observations with confidence at least 0.3 are triangulated via weighted Direct Linear Transform. With three or more cameras, an outlier view exceeding 15 px reprojection error can be dropped; with two cameras, poor detections become gaps that are linearly interpolated when shorter than 20 frames.
+ *Filtering.* A Hampel filter removes single-frame spikes, and a zero-phase 4th-order Butterworth low-pass filter at 6 Hz smooths the trajectories.
+ *Marker augmentation.* Twenty-two keypoints are not enough to constrain limb twist or pelvic tilt in OpenSim. An OpenCap LSTM model predicts 43 additional anatomical surface markers from those 22 keypoints together with the subject's height and mass, producing 65 markers in a `.trc` file.

All six steps in @fig-pose2sim run on every execution. This stage assumes camera calibration is already saved as a `.toml` file; if no `.toml` file is found in `data/calibration/`, `pose2sim.py` first runs Pose2Sim's calibration converter to generate one from raw calibration data before starting Step 1.

== Interface and Demo Result

@tab-pose2sim summarizes the script interface. Both `--height` and `--mass` are required because the LSTM augmenter takes them as input features alongside the 22 keypoints. If `data/Config.toml` is omitted, Pose2Sim's built-in default configuration is used automatically.

#figure(
  booktabs(
    ([Field], [Details]),
    ([Script], [`src/pose/pose2sim.py`]),
    ([Inputs], [`videos/*.mp4` (2+ views), `calibration/*.toml`, optional `Config.toml`]),
    ([Outputs], [`target/pose-3d/*_LSTM.trc` (65 markers), `target/logs.txt`]),
    ([Arguments], [`data` (default `data/`), `--target` (default `target/`), `--height` (required, m), `--mass` (required, kg)]),
  ),
  caption: [Interface summary for the Pose2Sim stage.],
) <tab-pose2sim>

Cameras are matched strictly by sorted order: the $n$-th `[camXX]` block in the calibration file must correspond to the $n$-th video file. Intermediate JSON folders, `.c3d` exports, and plots are deleted on completion so `target/` keeps only the `.trc` files and `logs.txt`.

On the two-camera demo trial (`cam01.mp4` and `cam02.mp4`, height 1.72 m, mass 70 kg), this stage outputs 96 frames at 60 Hz with 0 frames of sync offset (correlation 0.86) and a mean reprojection error of 5.0 px, about 9.1 mm in 3D space.

= Scaling

An OpenSim `.osim` file defines a rigid-body skeleton with anatomical joints, muscle actuators, and foot contact spheres. The generic model bundled with Pose2Sim represents an average adult, so its bone lengths and segment masses must be resized to match the recorded subject before solving joint angles or muscle forces. @fig-scale shows how `scale.py` builds a scaled model directly from the motion trial without requiring a separate static standing pose.

#figure(
  image("diagrams/scale.png", width: 96%),
  caption: [Dataflow inside `scale.py`, resizing the generic OpenSim model from the augmented `.trc` file.],
) <fig-scale>

The script calls `perform_scaling` from `Pose2Sim.kinematics` in three steps:

+ *Frame filter.* Pose estimates lose accuracy when hips or knees flex deeply, so frames with hip or knee flexion above 90° are excluded before measuring bone lengths.
+ *Segment scale ratios.* For each body segment (foot, shank, thigh, pelvis, torso, upper arm, and forearm), distances between paired markers in the `.trc` file are divided by the matching distances on the generic model. The outer 50% of frame-wise distances are trimmed before averaging to suppress outliers, and left and right limbs are scaled symmetrically.
+ *OpenSim ScaleTool.* The generic full-body muscle model (`Model_Pose2Sim_muscles_flex.osim`) is loaded with its 56 LSTM marker definitions, scaled along the X, Y, and Z axes per segment, and assigned the subject's total mass across body segments.

== Interface and Demo Result

@tab-scale summarizes the script interface. Both `--height` and `--mass` are required; mass scales segment inertias for downstream dynamics, while height is stored in the scaling setup.

#figure(
  booktabs(
    ([Field], [Details]),
    ([Script], [`src/opensim/scale.py`]),
    ([Inputs], [`target/pose-3d/*_LSTM.trc`, Pose2Sim bundled generic `.osim` and LSTM scaling XML]),
    ([Outputs], [`target/kinematics/*_LSTM.osim`, logs appended to `target/logs.txt`]),
    ([Arguments], [`--target` (default `target/`), `--height` (required, m), `--mass` (required, kg)]),
  ),
  caption: [Interface summary for the Scaling stage.],
) <tab-scale>

Temporary scaling setup XML files are deleted on completion, and OpenSim console output is redirected into `target/logs.txt`. On the demo trial (1.72 m, 70 kg), the resulting model contains 30 bodies, 30 joints, 62 coordinates, 318 `DeGrooteFregly2016Muscle` actuators, and 12 `SmoothSphereHalfSpaceForce` foot contact spheres.

= Inverse Kinematics

The 65 markers in `*_LSTM.trc` move independently in 3D space. Because camera and LSTM errors cause small frame-to-frame fluctuations in marker distances, raw 3D points cannot directly yield physically consistent joint angles. Inverse Kinematics fits the scaled `.osim` skeleton to the measured markers at every frame while respecting every joint constraint (@fig-ik).

#figure(
  image("diagrams/ik.png", width: 78%),
  caption: [Dataflow inside `ik.py`, fitting the scaled `.osim` model to `.trc` markers frame by frame.],
) <fig-ik>

At each frame $t$, OpenSim's `InverseKinematicsTool` minimizes the weighted squared distance between experimental markers $bold(x)_i (t)$ and virtual model markers $bold(x)_i^"model" (bold(q))$ over the 62 generalized coordinates $bold(q)$:

$ min_(bold(q)) sum_i w_i norm(bold(x)_i (t) - bold(x)_i^"model" (bold(q)))^2 $

Marker weights come from Pose2Sim's bundled LSTM IK configuration. Lower-limb markers (knees, ankles, feet) carry weight 30 and pelvis markers carry weight 25, compared with weight 5 on shoulders, prioritizing lower-body accuracy for gait and chair-stand tasks.

== Interface and Demo Result

@tab-ik summarizes the script interface. Both `*_LSTM.trc` and the scaled `*_LSTM.osim` must already exist in `target/` before running `ik.py`.

#figure(
  booktabs(
    ([Field], [Details]),
    ([Script], [`src/opensim/ik.py`]),
    ([Inputs], [`target/pose-3d/*_LSTM.trc` and `target/kinematics/*_LSTM.osim`]),
    ([Outputs], [`target/kinematics/*_LSTM.mot` (62 coordinates), logs appended to `target/logs.txt`]),
    ([Arguments], [`--target` (default `target/`)]),
  ),
  caption: [Interface summary for the Inverse Kinematics stage.],
) <tab-ik>

Temporary IK setup XMLs, `_ik_marker_errors.sto`, and stray `opensim.log` files are removed after execution. Joint rotations in `.mot` are stored in degrees and pelvis translations in metres. Curves and range-of-motion summaries can be inspected in `viewer/mot.html`, or replayed on the 3D skeleton in OpenSim GUI by loading `.osim` followed by `.mot`.

On the 96-frame two-camera demo trial, Inverse Kinematics completes in roughly 5 to 9 seconds with per-frame marker RMS error between 2.3 cm and 8.7 cm. The largest single-marker residuals occur at upper-arm markers during fast arm motion, while lower-limb tracking stays tight.

= Subject-Specific Muscle Capacity (Fmax)

The scaled model from `scale.py` matches a subject's bone lengths and total mass, but every muscle still carries the generic maximum isometric force of a healthy young adult. In older or sarcopenic patients, reduced muscle volume and intramuscular fat lower true muscle strength. When MRI measurements are available, `fmax.py` replaces generic strength values in the `.osim` model so downstream dynamics and demand-to-capacity ratios reflect the patient's real capacity (@fig-fmax).

#figure(
  image("diagrams/fmax.png", width: 98%),
  caption: [Dataflow inside `fmax.py`. When an MRI manifest is present, per-muscle volumes and fat fractions update `max_isometric_force`; otherwise the scaled model passes through unchanged.],
) <fig-fmax>

For each muscle $m$ reported in the MRI manifest, the script computes maximum isometric force from fat-corrected physiological cross-sectional area:

$ F_m^max = sigma_0 dot (V_m cos theta_m) / L_m^"opt" dot (1 - "FF"_m) $

Here $sigma_0$ is specific tension (default $60 "N/cm"^2$), $V_m$ is muscle volume in $"cm"^3$, $"FF"_m in [0, 1)$ is fat fraction, and $L_m^"opt"$ (in cm) and $theta_m$ (in radians) are read from the scaled OpenSim model. Because one MRI label can correspond to several OpenSim muscle heads (for example, `gluteus_maximus_r` maps to `glmax1_r`, `glmax2_r`, and `glmax3_r` in `config/muscle_map.json`), total MRI volume is divided across heads in proportion to each head's generic volume share so total volume is conserved.

When no MRI manifest is provided, `fmax.py` skips the update, keeps the model's generic muscle strengths, and writes an identical `*_personal.osim` copy. Skipping MRI does not affect joint kinematics, but downstream muscle load sharing becomes generic and demand-to-capacity ratios can underestimate strain in weak patients.

== Interface and Demo Result

@tab-fmax summarizes the script interface. If `--manifest` is omitted, the script automatically checks `data/mri_manifest.json` and falls back to generic pass-through when absent.

#figure(
  booktabs(
    ([Field], [Details]),
    ([Script], [`src/opensim/fmax.py`]),
    ([Inputs], [`target/kinematics/*_LSTM.osim`, `config/muscle_map.json`, optional MRI manifest JSON]),
    ([Outputs], [`target/kinematics/*_personal.osim`, `target/kinematics/fmax_summary.json`, logs in `target/logs.txt`]),
    ([Arguments], [`--target` (default `target/`), `--manifest` (optional, default `data/mri_manifest.json` if present)]),
  ),
  caption: [Interface summary for the Fmax stage.],
) <tab-fmax>

On the example manifest in `config/mri_manifest.example.json` (12 bilateral MRI muscles mapped to 16 OpenSim heads), `recfem_r` drops from 2191.7 N generic to 1052.3 N (48%, fat fraction 16%), and `gluteus_maximus_r` conserves its 660 $"cm"^3$ total volume across `glmax1_r`, `glmax2_r`, and `glmax3_r` at 52% of generic strength. Generic versus personalized muscle strengths and fat fractions can be inspected in `viewer/fmax.html`.

= Musculoskeletal Dynamics (GRF and Muscle Forces)

Inverse Kinematics recovers joint angles without knowing the forces under the feet or inside each muscle. Because the camera setup has no force plates, `dynamics.py` runs two steps in sequence: first estimating 3D ground reaction forces (GRFs) from whole-body center-of-mass (CoM) acceleration and stance-foot heights, then solving muscle redundancy across the 80 lower-limb muscles using OpenSim `MocoInverse` and the subject's personalized `Fmax` values (@fig-dynamics).

#figure(
  image("diagrams/dynamics.png", width: 98%),
  caption: [Dataflow inside `dynamics.py`, estimating GRFs from CoM Newton--Euler dynamics followed by lower-limb muscle forces (`MocoInverse`) into native OpenSim `.mot` and `.sto` files.],
) <fig-dynamics>

The script runs two steps inside the `.venv/pose` environment:

+ *Stage 5a: CoM Newton--Euler GRF (`estimate_grf`).* From the 6 Hz-filtered IK trajectory on the scaled/personalized model, the script computes whole-body CoM acceleration $bold(a)_"CoM" (t)$ and the net external force required by Newton's second law, $bold(F)_"net" (t) = m (bold(a)_"CoM" (t) - bold(g))$ (clamping vertical force at zero). At each frame, the lowest foot contact sphere height ($y_r$, $y_l$) splits $bold(F)_"net"$ smoothly across the right and left stance feet (`calcn_r`, `calcn_l`) with soft-min center-of-pressure coordinates into `grf.mot`.
+ *Stage 5b: Muscle force solve (`MocoInverse`).* Using `grf.mot` as `ExternalLoads` on `calcn_r` and `calcn_l`, `MocoInverse` prescribes the filtered IK kinematics on the personalized model (80 lower-limb `DeGrooteFregly2016Muscle` actuators with rigid tendons and fiber damping `0.01`, keeping `patellofemoral_r/l` intact for quadriceps wrapping, plus lumbar/arm torque actuators and 25 N·m lower-limb reserves) and minimizes squared muscle activations plus reserve effort:
  $ min quad sum_(m=1)^(80) integral a_m (t)^2 d t + w_"res" sum_r integral u_r (t)^2 d t $

== Interface and Demo Result

@tab-dynamics summarizes the script interface. If `*_personal.osim` is absent (for example, if Stage 4 was skipped), `dynamics.py` automatically falls back to the scaled `*_LSTM.osim` with generic `Fmax`.

#figure(
  booktabs(
    ([Field], [Details]),
    ([Script], [`src/muscle/dynamics.py`]),
    ([Inputs], [`target/kinematics/*_personal.osim` (or `*_LSTM.osim`) and `*_LSTM.mot`]),
    ([Outputs], [`target/muscle/grf.mot`, `muscle_forces.sto`, `muscle_activations.sto`]),
    ([Arguments], [`--target` (default `target/`), `--mesh-interval` (default `0.04` s)]),
  ),
  caption: [Interface summary for the Musculoskeletal Dynamics stage.],
) <tab-dynamics>

Temporary `ExternalLoads` XMLs and stray `opensim.log` files are deleted after execution, and OpenSim/IPOPT logs append to `target/logs.txt`. On the 96-frame (1.58 s) four-camera MRI demo trial (`--mesh-interval 0.04`), Stage 5a completes in under 1 s with total vertical GRF between 478.0 N and 876.6 N (mean 689.8 N, active across all 96 frames), and Stage 5b `MocoInverse` converges in 20 IPOPT iterations (~46 s) with peak lower-limb muscle forces up to 1821.4 N (`semimem_l`) and 1532.2 N (`vaslat_l`). Curves for GRFs, muscle forces, and activations can be inspected directly in `viewer/dynamics.html` or OpenSim GUI.
