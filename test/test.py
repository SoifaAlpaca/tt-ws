# SPDX-FileCopyrightText: © 2026 Sofia Inácio
# SPDX-License-Identifier: Apache-2.0

import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

# Gate-level (GATES=yes): only the short lock test runs, since the netlist has the full
# 8192-clock REF period and no internal signal names.
GL = os.environ.get("GATES") == "yes"

CLK_NS = 122                          # ~8.192 MHz
REF_BITS = 13 if GL else int(os.environ.get("TB_REF_BITS", "8"))  # tb.v: REF_BITS=8 for fast RTL
REF_DIV = 1 << REF_BITS

FOUT, FB, REF, LOCK, SLIP, UP, DAC_F, DAC_E = range(8)


def cfg(n, kp=0, ki=0):
    """DIP switch byte: N (16 -> 0), KP_SEL, KI_SEL."""
    return (n & 0xF) | (kp << 4) | (ki << 6)


def bit(dut, b):
    return (int(dut.uo_out.value) >> b) & 1


async def setup(dut, switches):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = switches
    dut.ref_ext.value = 0
    dut.ref_sel.value = 0
    dut.kick.value = 0
    dut.kdco2.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1


async def ref_periods(dut, n, period=REF_DIV):
    await ClockCycles(dut.clk, n * period)


async def count_edges(dut, b, cycles):
    """Rising edges of uo_out[b] within `cycles` clocks."""
    n, last = 0, bit(dut, b)
    for _ in range(cycles):
        await RisingEdge(dut.clk)
        v = bit(dut, b)
        n += v and not last
        last = v
    return n


async def wait_lock(dut, max_periods=400, period=REF_DIV):
    for i in range(max_periods):
        await ClockCycles(dut.clk, period)
        if bit(dut, LOCK):
            return i
    assert False, "PLL did not lock"


def fcw(dut):
    return int(dut.user_project.fcw.value)


@cocotb.test()
async def test_lock_and_multiply(dut):
    """Internal 1 kHz-style reference, N = 5: locks and FOUT = 5 x REF, FB = REF."""
    await setup(dut, cfg(5))
    t = await wait_lock(dut)
    dut._log.info(f"locked after ~{t} REF periods")
    periods = 4 if GL else 32       # gate-level runs at the full 8192-clock REF period: keep it short
    assert abs(await count_edges(dut, FOUT, periods * REF_DIV) - 5 * periods) <= 1
    assert abs(await count_edges(dut, FB, periods * REF_DIV) - periods) <= 1
    # sigma-delta DAC_F density = FCW/256 codes = 8*N/256; DAC_E ~ mid-scale (zero phase error)
    ones_f = ones_e = 0
    for _ in range(2048):
        await RisingEdge(dut.clk)
        ones_f += bit(dut, DAC_F)
        ones_e += bit(dut, DAC_E)
    assert abs(ones_f - 2048 * 40 // 256) <= 16
    assert abs(ones_e - 1024) <= 64
    assert int(dut.uio_oe.value) == 0b0011_0000
    assert bit(dut, SLIP) == 0


@cocotb.test(skip=GL)
async def test_n_step_and_all_n(dut):
    """Change N on the fly (frequency step) and check several multipliers, incl. N=16 (switches 0)."""
    await setup(dut, cfg(4))
    await wait_lock(dut)
    for n in (12, 1, 16, 7):
        dut.ui_in.value = cfg(n)
        await ref_periods(dut, 2)
        assert bit(dut, LOCK) == 0, f"LOCK should drop after step to N={n}"
        await wait_lock(dut)
        got = await count_edges(dut, FOUT, 16 * REF_DIV)
        dut._log.info(f"N={n}: {got} FOUT edges in 16 REF periods")
        assert abs(got - 16 * n) <= 1


async def step_overshoot(dut, kp, ki):
    await setup(dut, cfg(4, kp, ki))
    await wait_lock(dut, max_periods=2000)
    await ref_periods(dut, 50)
    f0 = fcw(dut)
    dut.ui_in.value = cfg(8, kp, ki)
    peak = f0
    for _ in range(400):
        await ref_periods(dut, 1)
        peak = max(peak, fcw(dut))
    f1 = fcw(dut)
    return 100.0 * (peak - f1) / (f1 - f0), f0, f1


@cocotb.test(skip=GL)
async def test_damping_switches(dut):
    """Frequency step 4->8: critically damped (default) vs low-damping setting shows peaking."""
    os_def, f0, f1 = await step_overshoot(dut, 0, 0)       # zeta ~ 1
    os_low, _, _ = await step_overshoot(dut, 3, 0)         # zeta ~ 0.125
    dut._log.info(f"FCW {f0} -> {f1}; overshoot default {os_def:.1f}%, low damping {os_low:.1f}%")
    assert f1 == 2 * f0 or abs(f1 - 2 * f0) <= 4
    assert os_low > 40 and os_low > os_def + 20


@cocotb.test(skip=GL)
async def test_external_reference(dut):
    """REF_SEL=1: tracks an external reference (period 300 clocks), N=3."""
    await setup(dut, cfg(3))
    dut.ref_sel.value = 1
    period = REF_DIV * 300 // 256         # a bit slower than the internal reference

    async def drive_ref():
        while True:
            dut.ref_ext.value = 1
            await ClockCycles(dut.clk, period // 2)
            dut.ref_ext.value = 0
            await ClockCycles(dut.clk, period - period // 2)

    cocotb.start_soon(drive_ref())
    await wait_lock(dut, period=period)
    got = await count_edges(dut, FOUT, 40 * period)
    assert abs(got - 120) <= 1


@cocotb.test(skip=GL)
async def test_kick_and_kdco(dut):
    """KICK (half-cycle phase jump) unlocks and the loop recovers; KDCO_X2 halves the tuning word."""
    await setup(dut, cfg(6))
    await wait_lock(dut)
    if not GL:
        f_x1 = fcw(dut)
    dut.kick.value = 1
    await ref_periods(dut, 3)
    assert bit(dut, LOCK) == 0, "KICK should unlock"
    dut.kick.value = 0
    await wait_lock(dut)
    # a short pulse between REF updates must still be applied
    await ClockCycles(dut.clk, REF_DIV // 3)
    dut.kick.value = 1
    await ClockCycles(dut.clk, 4)
    dut.kick.value = 0
    await ref_periods(dut, 2)
    assert bit(dut, LOCK) == 0, "short KICK pulse was missed"
    await wait_lock(dut)

    dut.kdco2.value = 1
    await ref_periods(dut, 5)
    await wait_lock(dut)
    assert abs(await count_edges(dut, FOUT, 16 * REF_DIV) - 96) <= 1
    if not GL:
        assert abs(fcw(dut) * 2 - f_x1) <= 12


@cocotb.test(skip=GL)
async def test_down_step_and_flags(dut):
    """Downward frequency step (negative phase error): no runaway, UP toggles both ways, SLIP during big steps."""
    await setup(dut, cfg(12, 3, 0))                   # low damping: phase error swings both signs
    await wait_lock(dut)
    dut.ui_in.value = cfg(3, 3, 0)
    seen_up = {0: 0, 1: 0}
    seen_slip = False
    fmax = 0
    for _ in range(300):
        await ref_periods(dut, 1)
        seen_up[bit(dut, UP)] += 1
        seen_slip |= bool(bit(dut, SLIP))
        if not GL:
            fmax = max(fmax, fcw(dut))
    dut._log.info(f"UP high {seen_up[1]} / low {seen_up[0]} periods, slip seen {seen_slip}, peak FCW {fmax}")
    assert seen_up[0] > 5 and seen_up[1] > 5
    if not GL:
        assert fmax <= 12 * 2048 * 2, "tuning word ran away during a downward step"
    await wait_lock(dut)
    assert abs(await count_edges(dut, FOUT, 16 * REF_DIV) - 48) <= 1
    # uio direction and constant-zero outputs
    assert int(dut.uio_oe.value) == 0b0011_0000
    assert (int(dut.uio_out.value) & 0b1100_1111) == 0
