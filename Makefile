ODIN  ?= odin
VET   := -vet -strict-style
BUILD := build

.PHONY: all check test counter cli clean

all: check test

check:
	$(ODIN) check skald -no-entry-point $(VET)
	$(ODIN) check examples/counter $(VET)
	$(ODIN) check cmd/skald $(VET)

test:
	$(ODIN) test tests $(VET) -define:ODIN_TEST_FANCY=false

counter:
	@mkdir -p $(BUILD)
	$(ODIN) build examples/counter -out:$(BUILD)/counter $(VET) -debug

cli:
	@mkdir -p $(BUILD)
	$(ODIN) build cmd/skald -out:$(BUILD)/skald $(VET)

clean:
	rm -rf $(BUILD)
