# sysmon

An Omarchy bar widget that shows your CPU, your memory and the programs using
them. It runs nothing while its card is closed.

<img src="docs/images/card.png" width="32%" alt="The sysmon card: CPU use with temperature and load average, memory split into used, cache and free, and a searchable list of programs with their memory and CPU"> <img src="docs/images/card-busy.png" width="32%" alt="The same card with the CPU at 84%, its bar in orange"> <img src="docs/images/card-memory.png" width="32%" alt="The same card with 5.6 of 7.7 GiB of memory used, its bar in orange">

## Install

You need [Omarchy](https://omarchy.org) and [Zig](https://ziglang.org/download/) 0.17.1.

```bash
git clone https://github.com/ljesparis/sysmon.git
cd sysmon
./install.sh
```

This builds the plugin and puts its icon on your bar.

## Shortcuts

| Action | What it does |
|---|---|
| Click the icon | Opens or closes the card |
| Right click the icon | Opens `btop` |
| Click the CPU row | Shows or hides each CPU |
| Click **Memory** or **CPU** in the list | Sorts by it |
| Click a program | Shows or hides its processes |
| Type | Searches the programs |
| <kbd>↑</kbd> <kbd>↓</kbd> | Select a program |
| <kbd>Delete</kbd>, then <kbd>Enter</kbd> | Closes the selected program |
| <kbd>Esc</kbd> | Cancels, clears the search, then closes the card |

Programs with a lock can't be closed from the card.

## Uninstall

```bash
omarchy plugin remove ljesparis.sysmon
```

## License

[MIT](LICENSE)
