<!---
This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

This is a complete all-digital phase-locked loop (ADPLL) used as a frequency synthesizer: it produces
**FOUT = N x REF** and keeps FOUT phase-locked to the reference. The loop gains are set with DIP switches,
so the same chip can show a well-damped lock, a loop that overshoots and rings, and how the loop reacts to a
change in DCO gain. It is meant as a hands-on demonstrator of PLL sizing, stability and peaking.

```
            +-------------------+     e      +----------------+   FCW   +-----------------+
 REF ------>| phase detector    |----------->| PI loop filter |-------->| NCO ("DCO")     |----> FOUT
 (1 kHz)    | R += N per REF    |            | kp, ki on DIPs |         | acc += FCW @clk |
            | e = R - NCO phase |            +----------------+         +-----------------+
            +-------------------+                                               |
                     ^                       NCO phase (cycles + fraction)      |
                     +----------------------------------------------------------+
```

![Block diagram](block_diagram.png)

**Reference.** By default the reference is the system clock divided by 8192. With the recommended
8.192 MHz clock that is exactly 1 kHz, so FOUT is simply N kHz. An external reference can be used instead
(`REF_SEL` = 1, signal on `REF_EXT`).

**Oscillator (the "DCO").** A ring oscillator is hard to build reliably from standard cells inside one tile
and would be impossible to verify in simulation, so the controlled oscillator is a numerically controlled
oscillator: a 24-bit phase accumulator that adds the frequency control word (FCW) every clock. FOUT is the
accumulator MSB. Its gain is exactly known (one FCW LSB = 2^-11 cycles per reference period), which is what
makes the loop gains below exact. FOUT edges are quantized to the system clock, so FOUT carries up to one
clock period (122 ns) of deterministic jitter: a nice talking point about DDS/NCO spurs. The DCO gain can be
doubled with `KDCO_X2`, which models a VCO/DCO whose gain has drifted.

**Phase detector.** Instead of dividing FOUT and comparing edges, it works in the phase domain (as in
commercial ADPLLs): on every reference edge the expected phase advances by N cycles, the NCO counts completed
cycles, and the difference plus the NCO fractional phase gives a linear phase error with 1/256 cycle
resolution and a range of +-128 cycles. When the error is larger it saturates (`SLIP` lights), which makes
the detector behave like a phase-frequency detector, so the loop always acquires, even from FCW = 0 at reset.

**Loop filter.** A proportional-integral filter, updated once per reference period:
FCW = integral + kp·e, integral += ki·e (with anti-windup clamping). This makes a type-II, second-order loop.
With the DCO gain folded in, the per-update gains are:

| switch      | 00   | 01   | 10    | 11     |
|-------------|------|------|-------|--------|
| KP_SEL → kp | 1/2  | 1/4  | 1/8   | 1/16   |
| KI_SEL → ki | 1/16 | 1/64 | 1/256 | 1/1024 |

Continuous-time approximation: natural frequency ωn ≈ √ki rad per reference period
(40, 20, 10, 5 Hz at a 1 kHz reference) and damping ζ ≈ kp / (2·√ki).
Measured in RTL simulation, overshoot of FOUT's frequency after a step from N = 4 to N = 8:

| overshoot   | KI 00 | KI 01 | KI 10 | KI 11 |
|-------------|-------|-------|-------|-------|
| **KP 00**   | 15 %  | 5 %   | 1 %   | 0 %   |
| **KP 01**   | 32 %  | 14 %  | 5 %   | 1 %   |
| **KP 10**   | 54 %  | 31 %  | 14 %  | 5 %   |
| **KP 11**   | 72 %  | 52 %  | 30 %  | 14 %  |

All switches off (KP 00, KI 00) is ζ ≈ 1, the fast default. Moving down the table lowers the damping (more
overshoot, ringing, and closed-loop peaking); moving right makes the loop slower and better damped. The
diagonal has equal ζ, so the same overshoot at different bandwidths. Every setting is stable; the type-II
zero is why even ζ = 1 overshoots by ~15 %.

**Lock detector.** `LOCK` goes high after 15 consecutive reference periods with |phase error| < 1/4 cycle,
and drops on the first larger error. `FB` is FOUT divided by N, aligned to REF while locked, for the classic
"REF and FB on top of each other" scope picture.

**Debug DACs.** `DAC_F` and `DAC_E` are first-order sigma-delta outputs. Through a simple RC filter they give
analog voltages of the frequency word (8 codes per step of N, so N = 16 is mid-scale; 4 codes per step with
`KDCO_X2`, because the tuning word halves) and of the phase error
(mid-scale = zero error, 32 codes per cycle, clipped at +-4 cycles). This lets a plain oscilloscope show the
loop's step response directly.

## How to test

1. Set the clock to 8.192 MHz (any clock works; REF = clock/8192 and FOUT = N x REF). Tie `REF_SEL`,
   `KICK` and `KDCO_X2` (uio[1..3]) low. Reset.
2. Set N with ui[3:0] (0 means 16) and leave the gain switches off. Within a few tens of milliseconds `LOCK`
   goes high and FOUT is N kHz. Check FOUT with a scope or frequency counter.
3. Trigger the scope on REF (uo[2]) and look at FB (uo[1]): when locked they line up and stand still.
4. Put the RC filters on DAC_F and DAC_E and flip one N switch (a frequency step). Watch the step response.
   Then set KP_SEL = 11 and flip the same switch again: the response now rings with ~70 % overshoot.
5. Pulse `KICK` (uio[2]) to jump the oscillator phase by half a cycle and watch the phase-step response on
   DAC_E. Set `KDCO_X2` to double the DCO gain and repeat: the loop gets faster and better damped
   (ωn and ζ both scale with √2), which is why PLL designs must be sized for the whole DCO/VCO gain range.
   KICK takes effect at the next reference update, so even a short pulse works.
6. External reference: set `REF_SEL` = 1 and feed a 3.3 V square wave on `REF_EXT`. The loop gains above
   assume a reference period of 8192 clocks, and both kp and ki scale with the actual period. A faster
   reference makes the loop slower (lower ωn) and *less* damped (ζ scales with the square root); a much slower
   reference raises the gains and can make the loop unstable, so stay within about 0.5x to 2x of clock/8192
   or compensate with the gain switches. FOUT is limited to clock/8 (1 MHz at 8.192 MHz).

The 7-segment display on the demo board is driven by uo[7:0], so with nothing else attached:
segment D steady on = locked, segment E = slipping, segments A/B/C glow from FOUT/FB/REF.

### Demo story (about 5 minutes)

- **"This chip makes frequencies."** Show REF at 1 kHz and FOUT at N kHz; change N and the counter follows.
  With a piezo on FOUT/FOUT_N you can hear it.
- **"It is a feedback loop."** Scope REF and FB, show them locking. Kick the phase and watch it recover.
- **"Stability is a design choice."** DAC_F on the scope, step N, then turn the damping down: the ringing on the
  scope (and the audible pitch "bwoing" on the piezo) is the time-domain face of closed-loop peaking, the same
  peaking that amplifies noise and jitter in a real PLL.
- **"Components drift."** KDCO_X2 shows how the same filter behaves differently when the oscillator gain
  changes, which is why loops are sized with margin.

## External hardware

Minimum: an oscilloscope (two channels is enough) or a frequency counter.

Recommended extras (all on 3.3 V, a breadboard is fine):

- 2 x RC low-pass for the sigma-delta DACs: 10 kΩ in series from DAC_F (uo[6]) / DAC_E (uo[7]), 47 nF to
  ground, measure across the capacitor.
- Piezo buzzer between FOUT (uo[0]) and FOUT_N (uio[4]), or FOUT through 1 kΩ into a small amplified speaker.
- Pull-down resistors (10 kΩ) or jumpers to ground on uio[1] (REF_SEL) and uio[3] (KDCO_X2).
- Push button with a 10 kΩ pull-down and 100 nF debounce capacitor on uio[2] (KICK).
- Optional: function generator or another board for an external reference on uio[0].

![Demo wiring](demo_wiring.png)

## Notes and open points

- Area and timing: a trial synthesis with the sky130 HD library gives about 8,600 µm² of cells (about
  1,100 cells, 136 flip-flops), roughly half of the tile, and a longest path of about 5 ns (the clock period
  is 122 ns). It has not been through the Tiny Tapeout GDS flow yet.
- If the external reference disappears, the loop holds its last frequency and LOCK stays at its last value.
- The 8.192 MHz clock is a convenience so FOUT reads as N kHz; the demo board's exact clock may differ
  slightly, and everything scales with it.
- The uio inputs have no pull-downs on the board, so unused inputs must be tied low.
