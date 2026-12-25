# AGENTS.md: sysmon

Working protocol for coding agents. Scope: entire repository.

## 1) Project snapshot

sysmon is an Omarchy bar widget: an icon whose card shows CPU, memory and the
top 10 programs by memory, each with a button to close it. The UI is QML (Quickshell); a Zig 0.17.1 binary
collects the data from `/proc`.

Constraints that drive every design decision:

- **The closed widget costs nothing**: no process, timer or sampling unless the card is open.
- **No dependencies** beyond the Zig standard library and what Omarchy ships.
- **A failed read of one process never breaks a sample**: skip that process.

### Commands

```bash
zig build test --summary all                             # all tests
zig test src/root.zig --test-filter "used memory"        # one test, by name substring (build.zig has no filter option)
zig fmt src build.zig                                    # format
zig build run | head -1 | jq                             # one data sample
omarchy agent look plugin .                              # render the icon and list QML errors, without installing or building
./install.sh                                             # release build, validate, install into the live bar
```

`install.sh` overwrites the installed plugin in `~/.config/omarchy/plugins/<id>/` and reloads the user's running bar; the other commands don't touch it. `omarchy agent look` only captures the icon: seeing the card requires installing.

Debugging an installed copy:

```bash
journalctl --user -f | grep -i sysmon    # live QML errors
pgrep -af bin/sysmon                     # must only match while the card is open
omarchy-shell shell reloadPlugins        # force a reload
omarchy restart shell                    # load changed QML; reloadPlugins keeps the old version cached
```

## 2) Architecture realities

1. **Sampling follows the card**
   - `ui/BarWidget.qml` runs `bin/sysmon` only while `popupOpen` is true. The binary prints one JSON line every 2 s, parsed into `root.stats`.
   - It is launched through `setpriv --pdeathsig TERM` so it dies with the shell, and exits quietly on a broken pipe. Keep both: without them it can outlive the card.

2. **The JSON contract is unchecked**
   - Shape: `{cpu, total, used, top: [{name, kib, pids}]}`. `cpu` is a 0–1 fraction, `pids` lists the processes the card's close button sends SIGTERM to (empty: button disabled), everything else is KiB.
   - It comes from the `Stats` struct in `src/main.zig` and the fields of `Program` in `src/process.zig`. Renaming either breaks the QML with no compile error: change both sides together.
   - The row count comes from `TOP_COUNT` in `src/process.zig`: the `Repeater` in `ui/BarWidget.qml` follows the length of `top`. Only its placeholder count before the first sample, 10, is set by hand.

3. **`/proc` is not a snapshot**
   - Processes vanish mid-read and pids get reused. Per-process read errors skip that process, and walks up the parent chain must be bounded.
   - Process names are arbitrary bytes: make them valid UTF-8 before they reach the JSON.

4. **Memory is counted per program, not per process**
   - PSS, so shared pages aren't counted repeatedly; RSS only for other users' processes, whose PSS is unreadable.
   - A process running the same executable as its parent counts under the parent's name (e.g. Firefox's helpers).

5. **Files are registered by hand**
   - `build.zig` lists every QML, i18n and manifest file. One that isn't listed is not installed.
   - Tests only run in Zig files referenced from the `test` block in `src/root.zig`.

`qs.Commons` and `qs.Ui` come from the Omarchy shell, not this repo.

## 3) Engineering rules

- **Keep it small.** No settings, flags or abstractions without a concrete use today. Extract a helper on the third repetition, not the second.
- **Collect in Zig, present in QML.** The binary emits raw numbers; units, rounding, locale and translated text belong to the widget.
- **Separate parsing from reading.** `parse` takes text and `read` does the I/O, as in `src/cpu.zig` and `src/memory.zig`, so tests never depend on the machine's `/proc`.
- **Fail at the right level.** A malformed `/proc/stat` or `/proc/meminfo` is an error; one unreadable process is skipped. Never print an invented value.
- **One sample, one arena.** Per-sample allocations go in the arena that `src/main.zig` resets; nothing in it may outlive the sample.
- **Test what you change.** New parsing or ranking logic needs a test, and a bug fix needs one that fails without the fix. QML has no tests: check it with `omarchy agent look plugin .`, and ask the user to install when the card itself needs a look.

## 4) Repository map and risk

```
src/main.zig        sampling loop, prints the JSON
src/root.zig        module exports and test registration
src/cpu.zig         CPU use, from /proc/stat
src/memory.zig      system memory, from /proc/meminfo
src/process.zig     memory per program, from /proc/<pid>
src/utils.zig       shared parsing helpers
ui/BarWidget.qml    icon, card and the process that feeds it
ui/Meter.qml        label, value and progress bar
i18n/               UI strings, en and es
manifest.json       plugin metadata for Omarchy
build.zig           build, tests and the list of installed files
install.sh          builds and installs into the live bar
.github/workflows/ci.yml  format check and tests on GitHub
LICENSE             MIT license
```

- **Low risk**: docs, translations, tests, visual tweaks in `ui/Meter.qml`.
- **Medium risk**: parsing and ranking in `src/`. A mistake shows wrong numbers without any error.
- **High risk**: the JSON contract, the `Process` block in `ui/BarWidget.qml`, the plugin id and `install.sh`. A mistake breaks the user's bar or leaves processes running.

When unsure, assume the higher tier. Never run `install.sh` unless the user asked for it: it changes their running bar.

## 5) Change playbooks

### Add a metric
1. Read and parse it in its own `src/<name>.zig`, with tests on sample text.
2. Export it from `src/root.zig` and reference the file in its `test` block.
3. Add the field to the sample in `src/main.zig`.
4. Show it in `ui/BarWidget.qml`, handling `root.stats` being null until the first sample.
5. Add its label to the i18n files, and update the JSON shape in section 2.

### Add or change a UI string
- Use `strings.t(key)`, with the key in both `i18n/en.json` and `i18n/es.json`.

### Add a file
- QML, i18n or other plugin files: add them to the list in `build.zig`.
- Any file: add it to the README table and the map in section 4.

### Work on the card
- `popupOpen: true` in `ui/BarWidget.qml` keeps the card open across reloads. Set it back to `false` before finishing: while open it samples continuously.

### Change the number of rows
- Change `TOP_COUNT` in `src/process.zig` and the placeholder count in the `Repeater` model together, then the texts that say 10 (README and section 1).

### Change the plugin id
- Change `id` in `manifest.json` and `moduleName` in `ui/BarWidget.qml`; `install.sh` refuses to run if they differ.
- Ask the user to remove the old entry from `~/.config/omarchy/shell.json`.

### Change the Zig version
- Update `minimum_zig_version` in `build.zig.zon`, `README.md` and section 1 together, then run the tests with that version.

## 6) Validation

| Change | Run before finishing |
|---|---|
| `src/`, `build.zig` | `zig fmt --check src build.zig` and `zig build test --summary all` |
| JSON or sampling | the above, plus `zig build run \| head -1 \| jq` |
| `ui/` | `omarchy agent look plugin .` |
| `i18n/` | `diff <(jq -r 'keys[]' i18n/en.json) <(jq -r 'keys[]' i18n/es.json)`, which must print nothing |
| Docs only | check that the paths, names and commands mentioned exist |

When finishing, say what was run, with its result, and what was not checked. The card counts as unchecked unless someone saw it installed.

## 7) Do not

- Sample, poll or run timers while the card is closed.
- Edit the installed copy in `~/.config/omarchy/plugins/`: `install.sh` overwrites it.
- Edit `zig-out/`: it is generated.
- Fix or refactor unrelated code along the way: mention it instead.
