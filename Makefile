ODIN  ?= odin
VET   := -vet -strict-style
BUILD := build

.PHONY: all check test counter play clean

all: check test

check:
	$(ODIN) check skald -no-entry-point $(VET)
	$(ODIN) check examples/counter $(VET)

test:
	$(ODIN) test tests $(VET) -define:ODIN_TEST_FANCY=false

counter:
	@mkdir -p $(BUILD)
	$(ODIN) build examples/counter -out:$(BUILD)/counter $(VET) -debug

# Runs the example playbooks without a window; PNGs and layout JSON land in snaps/.
play: counter
	$(BUILD)/counter play examples/counter/smoke.play

clean:
	rm -rf $(BUILD) snaps
