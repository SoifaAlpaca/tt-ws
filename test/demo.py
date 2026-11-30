# SPDX-FileCopyrightText: © 2026 Sofia Inácio
# SPDX-License-Identifier: Apache-2.0
#
# Demonstração para ver no visualizador de formas de onda (não faz parte dos testes automáticos).
#
#   make COCOTB_TEST_MODULES=demo
#
# Sequência: arranque -> lock -> espera -> perturbação -> lock -> espera -> ... (ver CENARIO em baixo).
# Depois abre tb.fst e junta e, fcw, integ e locked de tb.user_project.

import cocotb
from cocotb.triggers import ClockCycles

from test import LOCK, REF_DIV, bit, cfg, setup

# ----------------------------------------------------------------------------------------------
# Muda aqui para experimentar. Cada linha é um passo:
#   ("ganhos", kp, ki)  escolhe KP_SEL e KI_SEL (0 a 3)
#   ("n", valor)        degrau de frequência: muda o multiplicador N (1 a 16)
#   ("kick",)           degrau de fase: salto de meio ciclo no oscilador
#   ("kdco", 0 ou 1)    liga/desliga o ganho x2 do oscilador
# Depois de cada passo o teste espera pelo lock e fica ESPERA períodos da referência parado em lock.
# ----------------------------------------------------------------------------------------------
N_INICIAL = 8
ESPERA = 150

CENARIO = [
    # --- malha bem amortecida (ganhos por defeito, zeta ~ 1)
    ("ganhos", 0, 0),
    ("kick",),            # perturbação de fase
    ("n", 12),            # perturbação de frequência para cima
    ("n", 8),             # e para baixo
    # --- a mesma malha com pouco amortecimento (zeta ~ 0,125): oscila antes de assentar
    ("ganhos", 3, 0),
    ("kick",),
    ("n", 12),
    ("n", 8),
    # --- ganho do oscilador a dobrar: oscila mais depressa e amortece mais cedo
    ("kdco", 1),
    ("kick",),
    ("n", 12),
]


async def espera_lock(dut, limite=3000):
    """Espera pelo LOCK. Devolve quantos períodos da referência demorou."""
    for i in range(limite):
        await ClockCycles(dut.clk, REF_DIV)
        if bit(dut, LOCK):
            return i + 1
    raise AssertionError("a malha nao fez lock")


@cocotb.test()
async def demo_perturbacoes(dut):
    n, kp, ki = N_INICIAL, 0, 0
    await setup(dut, cfg(n, kp, ki))
    t = await espera_lock(dut)
    dut._log.info(f"arranque com N={n}: lock ao fim de {t} periodos")
    await ClockCycles(dut.clk, ESPERA * REF_DIV)

    for passo in CENARIO:
        tipo = passo[0]
        if tipo == "ganhos":
            kp, ki = passo[1], passo[2]
            dut.ui_in.value = cfg(n, kp, ki)
            dut._log.info(f"--- ganhos: KP_SEL={kp} KI_SEL={ki}")
            await ClockCycles(dut.clk, 20 * REF_DIV)
            continue
        if tipo == "kdco":
            dut.kdco2.value = passo[1]
            nome = f"KDCO_X2={passo[1]}"
        elif tipo == "n":
            n = passo[1]
            dut.ui_in.value = cfg(n, kp, ki)
            nome = f"degrau de frequencia para N={n}"
        elif tipo == "kick":
            dut.kick.value = 1
            await ClockCycles(dut.clk, 8)
            dut.kick.value = 0
            nome = "KICK (meio ciclo de fase)"
        else:
            raise ValueError(f"passo desconhecido: {passo}")

        await ClockCycles(dut.clk, 2 * REF_DIV)      # dá tempo ao LOCK para cair
        t = 2 + await espera_lock(dut)
        dut._log.info(f"{nome}: volta ao lock ao fim de {t} periodos")
        await ClockCycles(dut.clk, ESPERA * REF_DIV)
