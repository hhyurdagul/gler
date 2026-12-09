ODIN  ?= odin
VET   := -vet -strict-style
BUILD := build
# Set by the Nix dev shell: lets built apps find SDL3 and Vulkan without it.
comma := ,
RPATH := $(if $(SKALD_RPATH),-extra-linker-flags:"-Wl$(comma)-rpath$(comma)$(SKALD_RPATH)")

.PHONY: all check test counter todo smoke clean

all: check test

check:
	$(ODIN) check skald -no-entry-point $(VET)
	$(ODIN) check examples/counter $(VET)
	$(ODIN) check examples/todo $(VET)

test:
	$(ODIN) test tests $(VET) -define:ODIN_TEST_FANCY=false

counter:
	@mkdir -p $(BUILD)
	$(ODIN) build examples/counter -out:$(BUILD)/counter $(VET) -debug $(RPATH)

todo:
	@mkdir -p $(BUILD)
	$(ODIN) build examples/todo -out:$(BUILD)/todo $(VET) -debug $(RPATH)

# Runs each example's commands file without a window; PNGs and layout JSON land
# in screenshots/. Replies go to stdout (hidden here); failures to stderr.
smoke: counter todo
	$(BUILD)/counter run examples/counter/smoke.txt --out screenshots/counter >/dev/null
	$(BUILD)/todo run examples/todo/smoke.txt --out screenshots/todo >/dev/null

clean:
	rm -rf $(BUILD) screenshots
