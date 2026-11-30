![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# All-Digital PLL (ADPLL) for Tiny Tapeout

Module `tt_um_sofiainacio_adpll`, 1 tile (1x1), digital logic only.

The chip takes a 1 kHz reference and generates a clock at **N times** that frequency (N = 1 to 16), held in
phase with the reference by a feedback loop. The 8 DIP switches choose N and the two loop gains, so the same
chip can show a clean lock or a lock that rings and has peaking.

The official datasheet (the one Tiny Tapeout publishes) is in [`docs/info.md`](docs/info.md).
This README is the guide to understanding and testing the project.

## 1. What is in each file

| File | What it is |
|---|---|
| `src/project.v` | The whole circuit (about 215 lines of Verilog) |
| `src/config.json` | Configuration of the fabrication flow, unchanged from the template |
| `info.yaml` | Title, author, clock and the name of every pin |
| `docs/info.md` | Datasheet: how it works, how to test, external hardware |
| `docs/block_diagram.svg`, `.png` | Block diagram |
| `docs/demo_wiring.svg`, `.png` | Wiring for the demonstration |
| `test/tb.v` | Testbench that connects the chip to the simulator |
| `test/test.py` | The 6 automatic tests (cocotb) |
| `test/demo.py` | Demonstration with disturbances, for looking at waveforms |
| `test/Makefile` | Runs the tests with `make` |
| `.github/workflows/` | GitHub actions: `test`, `gds` (layout, precheck, gate-level test) and `docs` |

## 2. How it works

![Block diagram](docs/block_diagram.svg)

The loop is updated once per reference period (1 ms):

1. **Reference.** The system clock divided by 8192. With an 8.192 MHz clock that is exactly 1 kHz.
   With `REF_SEL` = 1 an external reference on `REF_EXT` is used instead.
2. **Phase detector.** On every reference edge the desired phase R advances by N cycles. A counter keeps
   track of how many cycles the oscillator has already completed (phase φ). The error is `e = R − φ`, in
   cycles of FOUT, with a resolution of 1/256 of a cycle. It saturates at ±128 cycles, which makes it behave
   like a phase-frequency detector, so the loop always acquires lock, even from zero after reset.
3. **PI filter.** A proportional path (reacts immediately) and an integrator (remembers the frequency):
   `I = I + Ki·e` and `FCW = I + Kp·e`. The integrator is clamped so it cannot wind up.
4. **NCO (the "DCO").** A 24-bit accumulator that adds FCW (the frequency control word) on every clock
   cycle. FOUT is its most significant bit. A ring oscillator is not reliable when built from standard cells
   and cannot be simulated, so an NCO is used instead; its gain is known exactly. The price is that FOUT edges
   are aligned to the system clock, so FOUT has up to one clock period (122 ns) of deterministic jitter.
5. **Observation.** `FB` is FOUT divided by N. `LOCK` goes high after 15 consecutive reference periods with
   an error below 1/4 of a cycle, and drops on the first larger error. Two sigma-delta DACs show the
   frequency and the phase error on an oscilloscope.

### The equations

Everything happens once per reference period, numbered k. Phase is measured in cycles of FOUT.

```
phase detector:   e[k]   = R[k] − φ[k]            R[k] = R[k−1] + N
PI filter:        I[k]   = I[k−1] + Ki·e[k]       FCW[k] = I[k] + Kp·e[k]
NCO:              φ[k+1] = φ[k] + KDCO·FCW[k]     KDCO = 8192 / 2^24 = 2^−11 cycles per LSB per period
```

With the normalised gains `kp = Kp·KDCO` and `ki = Ki·KDCO`:

```
characteristic equation:   z² − (2 − kp − ki)·z + (1 − kp) = 0
natural frequency:         ωn ≈ √ki · fREF          (rad/s)
damping:                   ζ  ≈ kp / (2·√ki)
```

- **N does not appear in the equations.** Because the error is measured in output cycles, the dynamics are
  the same for every N. In a classic PLL with a feedback divider the loop gain drops as 1/N.
- **KDCO multiplies both gains.** The `KDCO_X2` jumper doubles kp and ki, so ωn and ζ both rise by √2. This
  is the "the oscillator gain has drifted" experiment.
- **The integrator holds the frequency.** In lock e is zero and FCW = I = N × 2048.

### What the DIP switches select

| Switches | Signal | Values (00, 01, 10, 11) |
|---|---|---|
| 1 to 4 | N | multiplier in binary, 0000 = 16 |
| 5 and 6 | KP_SEL | kp = 1/2, 1/4, 1/8, 1/16 |
| 7 and 8 | KI_SEL | ki = 1/16, 1/64, 1/256, 1/1024 (ωn ≈ 40, 20, 10, 5 Hz) |

Damping ζ and frequency overshoot measured in simulation (step from N = 4 to N = 8):

| | KI 00 | KI 01 | KI 10 | KI 11 |
|---|---|---|---|---|
| **KP 00** | ζ 1, 15 % | ζ 2, 5 % | ζ 4, 1 % | ζ 8, 0 % |
| **KP 01** | ζ 0.5, 32 % | ζ 1, 14 % | ζ 2, 5 % | ζ 4, 1 % |
| **KP 10** | ζ 0.25, 54 % | ζ 0.5, 31 % | ζ 1, 14 % | ζ 2, 5 % |
| **KP 11** | ζ 0.125, 72 % | ζ 0.25, 52 % | ζ 0.5, 30 % | ζ 1, 14 % |

All gain switches off (KP 00, KI 00) is the fast, well-damped setting. Moving down the table lowers the
damping (more overshoot, ringing and closed-loop peaking); moving right makes the loop slower and better
damped. The diagonal has the same ζ at four different speeds. Every setting is stable. Even ζ = 1 overshoots
by about 15 % because a type-II loop has a zero.

## 3. Pins

| Pin | Name | Direction | Function |
|---|---|---|---|
| `ui[3:0]` | N | input | Multiplier (1 to 15, 0 means 16) |
| `ui[5:4]` | KP_SEL | input | Proportional gain |
| `ui[7:6]` | KI_SEL | input | Integral gain |
| `uo[0]` | FOUT | output | Synthesized clock, N × REF |
| `uo[1]` | FB | output | FOUT ÷ N |
| `uo[2]` | REF | output | Reference in use |
| `uo[3]` | LOCK | output | 1 when locked |
| `uo[4]` | SLIP | output | Phase detector saturated (far from lock) |
| `uo[5]` | UP | output | Positive error: the oscillator is behind and speeding up |
| `uo[6]` | DAC_F | output | Sigma-delta of the frequency word (needs an RC filter); 8 codes of 256 per step of N |
| `uo[7]` | DAC_E | output | Sigma-delta of the phase error (needs an RC filter); mid-scale is zero, ±4 cycles full scale |
| `uio[0]` | REF_EXT | input | External reference |
| `uio[1]` | REF_SEL | input | 0 = internal reference, 1 = external |
| `uio[2]` | KICK | input | Rising edge: half-cycle jump of the oscillator phase |
| `uio[3]` | KDCO_X2 | input | Doubles the oscillator gain |
| `uio[4]` | FOUT_N | output | Inverted FOUT (for a piezo between FOUT and FOUT_N) |
| `uio[5]` | TICK | output | One pulse per loop update |

`uio[1]` and `uio[3]` must be tied to GND when not used, because the board has no pull-downs on these pins.

On the demo board the 7-segment display is driven by `uo[7:0]`, so with nothing else attached: segment D
steadily on means locked, segment E means slipping, and segments A, B and C glow from FOUT, FB and REF.

## 4. How to test

### 4.1 Simulation on your computer

You need Linux, macOS or WSL on Windows, with Python 3, Icarus Verilog and `make`.

```bash
# macOS:          brew install icarus-verilog python@3.12
# Ubuntu / WSL:   sudo apt install iverilog make python3-pip python3-venv
cd test
python3 -m venv venv && source venv/bin/activate    # on macOS use python3.12
pip install -r requirements.txt

make                               # the 6 tests, about 30 seconds
make TB_REF_BITS=13                # the same tests at the real chip size, about 15 minutes
make COCOTB_TEST_MODULES=demo      # demonstration with disturbances (see 4.3)
```

At the end a table shows `PASS` or `FAIL` for each test, and the line `TESTS=6 PASS=6 FAIL=0`.

The plain `make` uses a smaller reference divider (256 instead of 8192) so that it runs quickly. The NCO is
scaled with it, so the loop dynamics per reference period are the same. Before submitting, always run
`make TB_REF_BITS=13` as well: a sign bug (already fixed) only showed up at that size.

What each test checks:

| Test | Checks |
|---|---|
| `test_lock_and_multiply` | Locks, FOUT = 5 × REF, FB = REF, density of the two DACs, direction of the uio pins |
| `test_n_step_and_all_n` | Changing N while running: 12, 1, 16 and 7, with LOCK dropping and coming back |
| `test_damping_switches` | Small overshoot with the default gains and large overshoot with KP 11 |
| `test_external_reference` | Tracks an external reference with N = 3 |
| `test_kick_and_kdco` | KICK (long and short pulse) breaks lock and the loop recovers; KDCO_X2 halves the frequency word |
| `test_down_step_and_flags` | Downward step (negative error), UP in both directions, uio pins |

To run a single test: `make COCOTB_TEST_FILTER=test_lock_and_multiply`.

### 4.2 Looking at the waveforms

Every simulation writes `test/tb.fst`. Open it with GTKWave (`sudo apt install gtkwave`, then
`gtkwave tb.fst`) or with Surfer at https://app.surfer-project.org (drag the file into the page; nothing to
install).

Signals worth looking at, inside `tb.user_project`:

| Signal | Format | What it shows |
|---|---|---|
| `fcw` | Unsigned, analog (step) | Frequency control word, N × 2048 in lock |
| `e` | Signed, analog (step) | Phase error, 256 = 1 cycle; zero in lock |
| `integ` | Unsigned, analog (step) | Integrator, `fcw` × 128 in lock; smoother than `fcw` |
| `dint` | Signed | Whole-cycle difference inside the phase detector |
| `acc` | Unsigned | NCO phase: a sawtooth, one turn per FOUT cycle (needs a lot of zoom) |
| `locked` | 1 bit | Lock indicator |

The chip outputs are one level up, in `tb`: `uo_out[0]` is FOUT, `uo_out[1]` is FB, `uo_out[2]` is REF.

In Surfer, right-click the signal name, choose the format under **Format**, then **Analog → Step**, and make
the row taller under **Height**. With `fcw` shown this way you see the step response directly: clean in the
first half of `test_damping_switches`, ringing in the second half.

### 4.3 Demonstration with disturbances

`test/demo.py` is not an automatic test: it is a scenario to look at in the waveform viewer. It starts up,
waits for lock, stays locked for a while, applies a disturbance (a phase KICK or a step of N), waits for lock
again, and so on: first with the well-damped loop, then with low damping, and finally with the oscillator gain
doubled. The terminal prints how many reference periods each lock took.

```bash
make COCOTB_TEST_MODULES=demo
```

Lock times with the scenario as shipped, in reference periods:

| Disturbance | Well damped | Low damping (KP 11) | Low damping, KDCO ×2 |
|---|---|---|---|
| Start-up from zero, N = 8 | 44 | | |
| Phase KICK | 16 | 30 | 25 |
| Step N 8 → 12 | 40 | 145 | 72 |
| Step N 12 → 8 | 39 | 136 | |

To change the experiment, edit the `CENARIO` list at the top of the file: one step per line
(`("kick",)`, `("n", 12)`, `("ganhos", kp, ki)`, `("kdco", 1)`), plus `ESPERA`, the time spent locked between
disturbances.

### 4.4 On GitHub

On every push GitHub runs three actions by itself: `test` (these tests), `gds` (builds the layout, checks that
it fits in the tile and meets timing, runs the Tiny Tapeout precheck and a short test on the final gate-level
netlist) and `docs`. The results are in the repository's Actions tab.

### 4.5 With the chip on the bench

![Wiring](docs/demo_wiring.svg)

External parts: two RC filters (10 kΩ in series, 47 nF to GND) on DAC_F and DAC_E, jumpers to GND on
`uio[1]` and `uio[3]`, a push button to 3.3 V with a 10 kΩ pull-down and 100 nF on `uio[2]`, and optionally a
piezo between FOUT and FOUT_N.

1. Clock at 8.192 MHz, `uio[1]` and `uio[3]` to GND, reset.
2. Choose N. In about 40 ms `LOCK` goes high and FOUT measures N kHz.
3. Oscilloscope: trigger on REF, and FB stands still on top of it.
4. RC filter on DAC_F. Flip one N switch: you see the frequency step (about 0.1 V per step of N).
5. Set KP_SEL = 11 and repeat: the response rings with about 70 % overshoot. With a piezo you can hear it.
6. Press KICK and watch the phase error on DAC_E jump (about 0.2 V) and recover.
7. Set KDCO_X2 and repeat step 5: it rings faster and dies out sooner.

## 5. Status

- Verilator `-Wall` and Yosys report no warnings, no latches and no combinational loops.
- 6 of 6 tests pass at the fast size and at the real chip size.
- The Tiny Tapeout GDS build, precheck and gate-level test pass on GitHub.
- A trial synthesis gives about 8,600 µm² of cells, roughly half of the tile.
- The longest path is about 5 ns, for a clock period of 122 ns.
