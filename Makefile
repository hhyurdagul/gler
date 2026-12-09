ODIN  ?= odin
VET   := -vet -strict-style
BUILD := build

.PHONY: all check test counter shots clean

all: check test

check:
	$(ODIN) check skald -no-entry-point $(VET)
	$(ODIN) check examples/counter $(VET)

test:
	$(ODIN) test tests $(VET) -define:ODIN_TEST_FANCY=false

counter:
	@mkdir -p $(BUILD)
	$(ODIN) build examples/counter -out:$(BUILD)/counter $(VET) -debug

# Plays the example scripts headless; PNGs and layout JSON land in shots/.
shots: counter
	$(BUILD)/counter shot examples/counter/smoke.txt

clean:
	rm -rf $(BUILD) shots
