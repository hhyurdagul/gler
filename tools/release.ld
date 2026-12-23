/* Added to the linker's own script for release apps (Makefile, RELEASE_LINK):
   drops the stack unwinding tables, about 0.3 MB. Nothing unwinds in one:
   Odin has no exceptions, wgpu-native aborts on a panic, and the symbols a
   debugger would need are stripped as well. */
SECTIONS { /DISCARD/ : { *(.eh_frame) *(.eh_frame.*) } } INSERT BEFORE .text;
