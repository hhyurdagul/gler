package skald_tests

import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import sk "../skald"

// UAX #9 conformance: the levels bidi_resolve gives (as Skald shapes and
// reorders lines) against the Unicode Character Database's test files.
// Always against the cases with explicit embedding, override and isolate
// controls sampled in tests/data; with SKALD_UCD_DIR naming a directory
// that holds Unicode 16's BidiTest.txt and BidiCharacterTest.txt
// (https://www.unicode.org/Public/16.0.0/ucd/), against every case of both.
@(test)
bidi_resolves_as_the_unicode_conformance_tests :: proc(t: ^testing.T) {
	failed := 0
	cases := bidi_test(t, #load("data/bidi_test_sample.txt", string), &failed)
	cases += bidi_character_test(t, #load("data/bidi_character_test_sample.txt", string), &failed)
	testing.expectf(t, cases > 1000, "the samples hold their cases: %d", cases)
	dir := os.get_env("SKALD_UCD_DIR", context.temp_allocator)
	if dir == "" {
		log.warn("SKALD_UCD_DIR is not set: ran the sampled cases only (set it to a directory holding Unicode 16's BidiTest.txt and BidiCharacterTest.txt for all of them)")
	} else {
		all := 0
		for name in ([]string{"BidiTest.txt", "BidiCharacterTest.txt"}) {
			data, err := os.read_entire_file(fmt.tprintf("%s/%s", dir, name), context.allocator)
			if err != nil {
				testing.expectf(t, false, "SKALD_UCD_DIR: cannot read %s: %v", name, err)
				continue
			}
			defer delete(data)
			all += bidi_test(t, string(data), &failed) if name == "BidiTest.txt" else bidi_character_test(t, string(data), &failed)
		}
		log.infof("bidi conformance: %d cases of the UCD's files", all)
	}
	testing.expect_value(t, failed, 0)
}

// A character of each class BidiTest.txt names.
@(private = "file")
class_char :: proc(name: string) -> rune {
	switch name {
	case "L":   return 'a'
	case "R":   return 0x05D0
	case "AL":  return 0x0627
	case "EN":  return '1'
	case "ES":  return '+'
	case "ET":  return '#'
	case "AN":  return 0x0660
	case "CS":  return ','
	case "NSM": return 0x0300
	case "BN":  return 0x00AD
	case "B":   return 0x2029
	case "S":   return '\t'
	case "WS":  return ' '
	case "ON":  return '!'
	case "LRE": return 0x202A
	case "RLE": return 0x202B
	case "PDF": return 0x202C
	case "LRO": return 0x202D
	case "RLO": return 0x202E
	case "LRI": return 0x2066
	case "RLI": return 0x2067
	case "FSI": return 0x2068
	case "PDI": return 0x2069
	}
	return 0
}

// Levels as the files write them ("x": removed).
@(private = "file")
parse_levels :: proc(s: string) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	rest := s
	for f in strings.fields_iterator(&rest) {
		v, _ := strconv.parse_uint(f)
		append(&out, sk.BIDI_REMOVED if f == "x" else u8(v))
	}
	return out[:]
}

// Checks one case, counting (and reporting the first few) failures.
@(private = "file")
bidi_check :: proc(t: ^testing.T, text: string, paragraph: int, want: []u8, want_para: int, what: string, failed: ^int) {
	got, para := sk.bidi_resolve(text, paragraph, context.temp_allocator)
	same := len(got) == len(want) && (want_para < 0 || para == want_para)
	for g, k in got do same &&= k < len(want) && g == want[k]
	if same do return
	failed^ += 1
	if failed^ <= 20 do testing.expectf(t, false, "%s (paragraph %d): levels %v (paragraph %d), want %v", what, paragraph, got, para, want)
}

// BidiTest.txt's cases in `data`: classes, each with the paragraph
// directions it is run in.
@(private = "file")
bidi_test :: proc(t: ^testing.T, data: string, failed: ^int) -> (cases: int) {
	levels: []u8
	rest := data
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "@Levels:") {
			levels = parse_levels(line[len("@Levels:"):])
			continue
		}
		if line == "" || line[0] == '#' || line[0] == '@' do continue
		semi := strings.index_byte(line, ';')
		b := strings.builder_make(context.temp_allocator)
		classes := line[:semi]
		for f in strings.fields_iterator(&classes) do strings.write_rune(&b, class_char(f))
		bits, _ := strconv.parse_uint(strings.trim_space(line[semi + 1:]), 16)
		for dir in 0 ..< 3 do if bits & (1 << uint(dir)) != 0 {
			bidi_check(t, strings.to_string(b), -1 if dir == 0 else dir - 1, levels, -1, line, failed)
			cases += 1
		}
	}
	return
}

// BidiCharacterTest.txt's cases in `data`: codepoints, the paragraph's
// direction (2: auto), its level, the characters' levels.
@(private = "file")
bidi_character_test :: proc(t: ^testing.T, data: string, failed: ^int) -> (cases: int) {
	rest := data
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' do continue
		fields := strings.split(line, ";", context.temp_allocator)
		if len(fields) < 4 do continue
		b := strings.builder_make(context.temp_allocator)
		cps := fields[0]
		for f in strings.fields_iterator(&cps) {
			v, _ := strconv.parse_uint(f, 16)
			strings.write_rune(&b, rune(v))
		}
		dir, _ := strconv.parse_int(fields[1])
		para, _ := strconv.parse_int(fields[2])
		bidi_check(t, strings.to_string(b), -1 if dir == 2 else int(dir), parse_levels(fields[3]), int(para), line, failed)
		cases += 1
	}
	return
}
