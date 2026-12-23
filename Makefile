.DEFAULT_GOAL := all
.DELETE_ON_ERROR:
NVCC ?= nvcc
PYTHON ?= python3
ARCH ?= native
CB := third_party/cubiomes
OBJ := $(addprefix build/,biomenoise.o biomes.o noise.o layers.o climate.o)
HEADERS := $(wildcard src/*.cuh src/*.h)
FLAGS := -O3 -fwrapv -ffp-contract=off -I$(CB)

.PHONY: all test test-gpu FORCE
all: build/tannery build/phase.bin build/phase95.bin

build:
	mkdir -p $@

build/phase: tools/make_phase.cpp src/phase309.h | build
	$(CXX) -O3 -std=c++17 -fopenmp $< -o $@

build/phase.bin: build/phase
	$< 62 $@
build/phase95.bin: build/phase
	$< 95 $@

build/arch: FORCE | build
	@printf '%s\n' "$(ARCH)" | cmp -s - $@ || printf '%s\n' "$(ARCH)" > $@

build/tannery: src/tannery.cu $(HEADERS) $(OBJ) build/arch
	$(NVCC) -O3 -std=c++17 -arch=$(ARCH) -Xcompiler=-fopenmp $(NVFLAGS) $< $(OBJ) -lm -o $@

build/climate.o: src/climate.cpp src/climate.h $(wildcard $(CB)/*.h) | build
	$(CXX) -std=c++17 $(FLAGS) -c $< -o $@
build/%.o: $(CB)/%.c $(wildcard $(CB)/*.h $(CB)/tables/*.h) | build
	$(CC) -std=gnu11 $(FLAGS) -c $< -o $@

build/testcore: tests/core.cpp $(HEADERS) $(OBJ) | build
	$(CXX) -std=c++17 $(FLAGS) $< $(OBJ) -lm -o $@

test: build/testcore build/phase95.bin
	./build/testcore
	$(PYTHON) -B -m unittest discover -s tests
test-gpu: all test
	$(PYTHON) -B tests/check.py
