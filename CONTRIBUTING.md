# Contributing

Bug reports and fixes are welcome.

**A bug:** the smallest app or stylesheet that shows it, and what the app says when
it is driven: `printf 'click #ok\ntree\nscreenshot /tmp/bug\n' | ./app run` prints the
tree and writes a picture without a window. For something only a window shows, the
system, the GPU and its driver.

**A change:**

- [README.md](README.md) has the quick start, with and without Nix;
  [docs/DESIGN.md](docs/DESIGN.md) how Gler works, [AGENTS.md](AGENTS.md) the layout of
  the code and its conventions (for people too, whatever the name).
- `make check` and `make test` pass before every commit; what a change does to
  behavior has a test in `tests/`, and the docs change in the same commit.
- CSS follows the specification, and Chromium where it leaves room.
- Ask first, in an issue, about a new widget, property or public procedure: what the
  core takes in stays supported. Finished components (pickers, toasts, trays) live
  outside it.

By contributing you agree that your work is under the [Apache License 2.0](LICENSE).
