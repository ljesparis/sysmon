# sysmon

An Omarchy bar widget: an icon that, when clicked, shows CPU, memory and the
programs using the most memory or CPU, with a field to search all of them by name. The ✕ on a program, red when hovered, closes it after asking;
a lock takes its place when the program can't be closed.
Clicking a program lists its processes: command line, memory, pid, user, state and how long each has run.
The memory bar splits into used, cache the kernel can reclaim, and free.
Clicking the CPU row shows or hides the use of each CPU. Next to it, the CPU
temperature, when there is a known sensor (`k10temp` or `coretemp`). Under it,
the load average over 1, 5 and 15 minutes and the number of CPUs.
Right click opens `btop`.

The UI is QML; a Zig binary collects the data (requires 0.17.1).

| File | What it does |
|---|---|
| `src/root.zig` | Module root: re-exports what `main.zig` uses |
| `src/cpu.zig` | Reads CPU use from `/proc/stat` |
| `src/loadavg.zig` | Reads the load average from `/proc/loadavg` |
| `src/memory.zig` | Reads system memory from `/proc/meminfo` |
| `src/process.zig` | Groups memory and CPU by program, largest first |
| `src/temperature.zig` | Reads the CPU temperature from `/sys/class/hwmon` |
| `src/users.zig` | Reads user names from `/etc/passwd` |
| `src/utils.zig` | Shared parsing functions |
| `src/main.zig` | Prints a JSON line every 2 s |
| `ui/BarWidget.qml` | Icon and card; runs `bin/sysmon` only while the card is open |
| `ui/CardText.qml` | Text in the card's font and color |
| `ui/CpuSection.qml` | Total CPU and the list of each one |
| `ui/Meter.qml` | Label, value and progress bar |
| `ui/ProgramDetails.qml` | A program's processes, under its row when expanded |
| `ui/ProgramRow.qml` | A program's row (name, memory and CPU) and its close button |
| `i18n/` | English and Spanish text |
| `manifest.json` | Plugin metadata for Omarchy |
| `install.sh` | Builds and installs the plugin |
| `.github/workflows/ci.yml` | Checks the format and runs the tests on GitHub |
| `LICENSE` | MIT license |

## Trying it locally

None of steps 1 to 3 touch the bar you are using.

### 1. The tests

```bash
zig build test --summary all
```

### 2. The data

```bash
zig build run                       # Ctrl+C to quit
zig build run | head -1 | jq        # a single sample
```

A sample has three parts: `cpu`, `memory` and `programs`. `cpu.total`, each `busy` in `cpu.cpus` and each program's `cpu` go from 0 to 1, `pids` are the processes the ✕ closes, `processes` how many the program groups, `details` each of them (pid, user, state, command line and `age` in seconds), `cpu.temp` is in °C (`null` without a known sensor), `cpu.loadavg` is the load average over 1, 5 and 15 minutes; everything else is KiB, and in `memory` `used + cache + free` adds up to `total`.

### 3. The QML, without installing

```bash
omarchy agent look plugin .
```

Draws the icon with your theme, saves a capture and lists QML errors with file
and line, including those in the card. There is no need to build first. The
capture only shows the icon: to see the card you have to install.

### 4. On the real bar

```bash
./install.sh
```

Builds, validates and copies the plugin to `~/.config/omarchy/plugins/<id>/`,
with the `id` from `manifest.json`, and puts the icon in the center of the bar if
it isn't there yet. It overwrites the installed version.

Click the icon and check that:

- The card opens, and closes when you click outside it.
- The numbers change every 2 seconds.
- Clicking anywhere on the CPU row shows and hides each CPU.
- The CPU row shows the temperature in °C, or nothing on machines without a `k10temp` or `coretemp` sensor.
- Under the CPU row, the load average over 1, 5 and 15 minutes and the number of CPUs to compare it with.
- Programs show in columns: name (processes), memory and CPU. They start largest by memory; clicking the Memory or CPU header sorts by it.
- Clicking a program shows its first 5 processes under it, each with its command line, memory, pid, user, state and how long it has run; a button shows 5 more each time. Clicking it again, or another one, collapses it.
- Typing filters the programs by name. Escape clears the search, and pressed again closes the card.
- ↑ / ↓ highlight a program and scroll to it; the highlight follows it when the list reorders. Delete asks to close it, Enter confirms, and Escape cancels before clearing the search.
- The ✕ on a program turns red when hovered, asks first, and a double click on it closes nothing.
- Session programs (`quickshell`, `Hyprland`…) show a lock with a tooltip instead of the ✕.
- Right click opens `btop`.
- With the card closed, `pgrep -af bin/sysmon` returns nothing.

### Adjusting the design

1. Edit the QML in this folder.
2. Run `./install.sh`, then `omarchy restart shell`: the bar keeps the old QML in
   memory until it restarts.
3. Open the card and repeat.

Edits here don't affect the bar until you install. To have the card open by
itself after each reload, set `popupOpen: true` in `ui/BarWidget.qml`. Set it back
to `false` when you finish: while it is open, it samples continuously.

## Changing the id

The id follows the Omarchy convention, `<username>.<name>`. To change it, edit
both `manifest.json` and `moduleName` in `ui/BarWidget.qml`, and remove the old
one from the bar.

## If something fails

```bash
journalctl --user -f | grep -i sysmon        # live QML errors
pgrep -af bin/sysmon                         # must only match while the card is open
omarchy-shell shell reloadPlugins            # force a reload
omarchy restart shell                        # load changed QML; reloadPlugins keeps the old version cached
```

To remove the icon, delete the `ljesparis.sysmon` entry from
`~/.config/omarchy/shell.json`.

## License

[MIT](LICENSE)
