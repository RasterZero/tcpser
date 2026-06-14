# tcpser — Rift64 fork: origin, fixes, and VICE impact

This document explains where this fork came from, the bugs it fixes, and —
importantly — how those bugs manifested when running under **VICE** with a
**SwiftLink / Turbo232** cartridge over the `ip232` transport.

---

## 1. Origin

`tcpser` turns a serial port (real or emulated) into a Hayes‑compatible modem
that bridges to TCP/IP, so retro machines (C64, etc.) can "dial" Telnet/BBS/IP
hosts. It is the work of **Jim Brain (go4retro)** and contributors:

- Upstream repository: <https://github.com/go4retro/tcpser>
- `ip232` support: **Anthony Tolle**
- Telnet fixes: **Gene Buckle (geneb)**
- Automatic parity detection and numerous fixes: **Chris Osborn (fozztexx)**

**This fork** is based on upstream **v1.1.6_beta**. It does **not** preserve
upstream git history (it starts from a fresh initial commit), but it is a fork
in every other sense and all original credit belongs to the authors above. It
is maintained for use with the **Rift64** Commodore 64 project, where the C64
runs under **VICE** talking to tcpser through `ip232` with a SwiftLink/Turbo232
ACIA at **38,400 baud**.

GPL‑2.0‑or‑later, same as upstream.

---

## 2. How tcpser, VICE, and ip232 fit together

```
   Rift64 server  ──TCP──▶  tcpser  ──TCP (localhost:25232, ip232)──▶  VICE  ──38.4k ACIA──▶  emulated C64
   (remote peer)            (modem)        DTE / "serial" link               SwiftLink/Turbo232
```

- The **remote peer** (a Rift64 server) is a normal TCP connection.
- The **DTE side** (what would be the RS‑232 cable to the C64) is *not* a real
  serial port here. It is the **ip232** protocol: a TCP connection between
  VICE's emulated SwiftLink and tcpser (port 25232 in the Rift64 setup).
- VICE owns the actual **baud‑rate emulation** (38,400). tcpser just shovels
  bytes into the ip232 socket.

That last point is the crux of the main bug.

---

## 3. The problems this fork fixes

### Fix #1 — `mdm_read` only read a pointer's worth of bytes (upstream/keystroke path)

`src/modem_core.c`, in data mode:

```c
/* before */
res = dce_read(&cfg->dce_data, data, sizeof(data));   /* sizeof(ptr) = 8! */
/* after  */
res = dce_read(&cfg->dce_data, data, len);
```

`data` is a pointer parameter, so `sizeof(data)` is the size of a pointer
(8 bytes on 64‑bit Cygwin), **not** the 256‑byte buffer the caller passed. In
data mode this capped every C64→remote read at 8 bytes per wakeup, throttling
the **upstream / keystroke** direction. Now it honors `len`.

### Fix #2 — no flow control / baud pacing on the ip232 output (the VICE "flood")

This is the big one and the reason data appeared to keep flowing after a
disconnect.

**On a real serial port**, tcpser's `write()` to the UART is paced by hardware
at the configured baud. That back‑pressure propagates all the way up: the tty
buffer fills → tcpser's socket read blocks → the **remote's TCP send window
fills → the remote slows down**. Everything stays in lockstep with the line.

**On `ip232`**, that pacing is gone. `ip232_write()` does a plain `write()` into
a **localhost TCP socket** to VICE, which has a large buffer and accepts data
almost instantly. With no pacing:

1. tcpser drains a fast remote **at full network speed**.
2. It dumps everything into VICE's socket + VICE's internal RS‑232 buffer.
3. The only real bottleneck — the **38.4k ACIA inside VICE** — is *downstream*
   of tcpser, so megabytes pile up **inside VICE**, not in tcpser.

Consequences observed in the Rift64 setup:

- **"Data keeps flowing after I disconnect."** When you close the session,
  tcpser sees EOF almost immediately (it had already drained the remote) and
  correctly emits `NO CARRIER`. But the backlog already queued **inside VICE**
  keeps feeding the emulated C64 at 38.4k for a long time — and nothing can
  recall it. It looks like tcpser is still sending data with no connection; in
  reality it is VICE's buffer draining.
- **Keystrokes seem to stall.** With the output path saturated (and Fix #1's
  8‑byte cap on the input path), the interactive feel breaks down.

**The fix** adds baud pacing to `ip232_write()` (`src/ip232.c`): after writing,
it sleeps for the wire‑time of the bytes just sent, modeled at 10 bits/byte
(8N1) against the configured `port_speed`:

```c
nsec = (long long)len * 10 * 1000000000LL / cfg->port_speed;   /* then nanosleep */
```

This re‑creates the back‑pressure a real UART gives for free: tcpser stalls,
the remote's TCP window fills, and the remote can no longer run megabytes ahead
of the emulated line. On disconnect, only a small, bounded amount is in flight.

**Required config:** set tcpser's DTE speed (`-s`) to match VICE's SwiftLink/
Turbo232 baud. For Rift64 that is `-s 38400` (already the case), and VICE's
`rsdev…baud` / Turbo232 rate should also be 38400. Pacing then matches the
emulated line exactly.

---

## 4. Build note (Windows / Cygwin): a stray `cygwin1.dll` will hang the build

Not a code bug, but it cost real time, so it's documented here.

The build folder ships its own `cygwin1.dll` for running `tcpser.exe`. Windows
searches the **current directory before PATH**, so when `cc1.exe` (which has no
Cygwin DLL next to it in `lib/gcc/...`) is spawned during a build, it can load
that **stray** `cygwin1.dll`. If it isn't the *exact* version of the toolchain's
DLL, Cygwin derives the **wrong root** (e.g. `D:\…\tcpser` instead of the Cygwin
install), fails to find `/usr/include`, and `cc1` then **blocks forever on
`read(stdin)` at 0% CPU**. It looks exactly like a `fork()`/antivirus deadlock —
it is not.

`build.bat` handles this automatically: it moves any `cygwin1.dll` out of the
way during the build, then drops the matching toolchain DLL back next to the
finished `tcpser.exe`.

---

## 5. Files changed in this fork

| File              | Change                                                            |
|-------------------|-------------------------------------------------------------------|
| `src/modem_core.c`| `mdm_read` uses `len` instead of `sizeof(data)` (Fix #1)          |
| `src/ip232.c`     | `ip232_write` paces DTE output to `port_speed` (Fix #2)           |
| `build.bat`       | New — Windows/Cygwin build wrapper that avoids the stray‑DLL trap |
| `RIFT64-FORK.md`  | This document                                                     |

---

## 6. Building

- **Windows:** run `build.bat` (uses the Cygwin toolchain; finishes in seconds).
- **Linux / macOS:** `make`.

See the original project README (below this fork's notice) for full usage,
Hayes command support, cabling, and phonebook details.
