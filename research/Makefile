PYTHON ?= $(if $(wildcard .venv/pose/bin/python),.venv/pose/bin/python,python)
DATA ?= data
TARGET ?= target
CAMS ?= 2
HEIGHT ?= 1.72
MASS ?= 70
MANIFEST ?=
MESH ?= 0.04

FMAX_ARGS := $(if $(MANIFEST),--manifest $(MANIFEST),)

.PHONY: all demo pose scale ik fmax dynamics docs clean help

all: pose scale ik fmax dynamics

demo:
	bash scripts/setup_demo.sh $(CAMS)

pose:
	$(PYTHON) src/pose/pose2sim.py $(DATA) --target $(TARGET) --height $(HEIGHT) --mass $(MASS)

scale:
	$(PYTHON) src/opensim/scale.py --target $(TARGET) --height $(HEIGHT) --mass $(MASS)

ik:
	$(PYTHON) src/opensim/ik.py --target $(TARGET)

fmax:
	$(PYTHON) src/opensim/fmax.py --target $(TARGET) $(FMAX_ARGS)

dynamics:
	$(PYTHON) src/muscle/dynamics.py --target $(TARGET) --mesh-interval $(MESH)

docs:
	plantuml -tpng diagrams/*.puml
	typst compile pipeline.typ

clean:
	bash scripts/clean.sh

help:
	@echo "Targets: all, demo, pose, scale, ik, fmax, dynamics, docs, clean"
	@echo "Examples:"
	@echo "  make all"
	@echo "  make demo CAMS=4 && make all"
	@echo "  make all HEIGHT=1.68 MASS=65 MANIFEST=config/mri_manifest.example.json MESH=0.04"
