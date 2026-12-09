ODIN  ?= odin
VET   := -vet -strict-style
BUILD := build

.PHONY: all check test clean

all: check test

check:
	$(ODIN) check skald/css -no-entry-point $(VET)

test:
	$(ODIN) test tests $(VET) -define:ODIN_TEST_FANCY=false

clean:
	rm -rf $(BUILD)
