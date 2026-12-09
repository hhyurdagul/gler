ODIN  ?= odin
VET   := -vet -strict-style
BUILD := build

.PHONY: all check test counter smoke clean

all: check test

check:
	$(ODIN) check skald -no-entry-point $(VET)
	$(ODIN) check examples/counter $(VET)

test:
	$(ODIN) test tests $(VET) -define:ODIN_TEST_FANCY=false

counter:
	@mkdir -p $(BUILD)
	$(ODIN) build examples/counter -out:$(BUILD)/counter $(VET) -debug

# Runs the example's commands file without a window; PNGs and layout JSON land in screenshots/.
smoke: counter
	$(BUILD)/counter run examples/counter/smoke.txt

clean:
	rm -rf $(BUILD) screenshots
