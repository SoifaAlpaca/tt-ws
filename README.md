![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# PLL totalmente digital (ADPLL) para Tiny Tapeout

Módulo `tt_um_sofiainacio_adpll`, 1 tile (1x1), só lógica digital.

O chip recebe uma referência de 1 kHz e gera um relógio com **N vezes** essa frequência (N = 1 a 16),
mantido em fase com a referência por uma malha de realimentação. Os 8 DIP switches escolhem N e os dois
ganhos da malha, por isso o mesmo chip mostra um lock limpo ou um lock que oscila e tem peaking.

A datasheet oficial (em inglês, a que o Tiny Tapeout publica) está em [`docs/info.md`](docs/info.md).
Este README é o guia para perceber e testar o projeto.

## 1. O que está em cada ficheiro

| Ficheiro | O que é |
|---|---|
| `src/project.v` | O circuito todo (cerca de 215 linhas de Verilog) |
| `src/config.json` | Configuração do fluxo de fabrico, igual ao template |
| `info.yaml` | Título, autora, relógio e nome de cada pino |
| `docs/info.md` | Datasheet: como funciona, como testar, hardware externo |
| `docs/block_diagram.svg` | Diagrama de blocos |
| `docs/demo_wiring.svg` | Ligações para a demonstração |
| `test/tb.v` | Testbench que liga o chip ao simulador |
| `test/test.py` | Os 6 testes automáticos (cocotb) |
| `test/demo.py` | Demonstração com perturbações, para ver as formas de onda |
| `test/Makefile` | Corre os testes com `make` |

## 2. Como funciona

![Diagrama de blocos](docs/block_diagram.svg)

A malha é atualizada uma vez por período da referência (1 ms):

1. **Referência.** O relógio do sistema dividido por 8192. Com 8,192 MHz dá exatamente 1 kHz.
   Com `REF_SEL` = 1 usa-se uma referência externa em `REF_EXT`.
2. **Detetor de fase.** Em cada flanco da referência, a fase desejada R avança N ciclos. Um contador sabe
   quantos ciclos o oscilador já completou (fase φ). O erro é `e = R − φ`, em ciclos de FOUT, com resolução
   de 1/256 de ciclo. Satura em ±128 ciclos, por isso a malha apanha sempre o lock.
3. **Filtro PI.** Um caminho proporcional (reage logo) e um integrador (guarda a frequência):
   `I = I + Ki·e` e `FCW = I + Kp·e`.
4. **NCO (o "DCO").** Um acumulador de 24 bits que soma FCW em cada ciclo de relógio. FOUT é o bit mais
   significativo. Um oscilador em anel não é fiável com células standard e não se consegue simular, por isso
   usei um NCO, cujo ganho é conhecido exatamente.
5. **Observação.** `FB` é FOUT a dividir por N, `LOCK` acende após 15 períodos seguidos com erro menor que
   1/4 de ciclo, e dois DACs sigma-delta mostram a frequência e o erro de fase num osciloscópio.

### As equações

Com os ganhos normalizados `kp = Kp·KDCO` e `ki = Ki·KDCO` (KDCO = 2⁻¹¹ ciclos por LSB e por período):

```
equação característica:   z² − (2 − kp − ki)·z + (1 − kp) = 0
frequência natural:       ωn ≈ √ki · fREF          (rad/s)
amortecimento:            ζ  ≈ kp / (2·√ki)
```

N não aparece nas equações: a dinâmica é igual para qualquer N. O jumper `KDCO_X2` duplica kp e ki, e por
isso ωn e ζ sobem os dois √2. É a experiência do "ganho do oscilador variou".

### O que os DIP switches escolhem

| Switches | Sinal | Valores (00, 01, 10, 11) |
|---|---|---|
| 1 a 4 | N | multiplicador em binário, 0000 = 16 |
| 5 e 6 | KP_SEL | kp = 1/2, 1/4, 1/8, 1/16 |
| 7 e 8 | KI_SEL | ki = 1/16, 1/64, 1/256, 1/1024 (ωn ≈ 40, 20, 10, 5 Hz) |

Amortecimento ζ e overshoot da frequência medido em simulação (degrau de N = 4 para N = 8):

| | KI 00 | KI 01 | KI 10 | KI 11 |
|---|---|---|---|---|
| **KP 00** | ζ 1, 15 % | ζ 2, 5 % | ζ 4, 1 % | ζ 8, 0 % |
| **KP 01** | ζ 0,5, 32 % | ζ 1, 14 % | ζ 2, 5 % | ζ 4, 1 % |
| **KP 10** | ζ 0,25, 54 % | ζ 0,5, 31 % | ζ 1, 14 % | ζ 2, 5 % |
| **KP 11** | ζ 0,125, 72 % | ζ 0,25, 52 % | ζ 0,5, 30 % | ζ 1, 14 % |

Todos os switches de ganho desligados (KP 00, KI 00) é o ponto rápido e bem amortecido.

## 3. Pinos

| Pino | Nome | Sentido | Função |
|---|---|---|---|
| `ui[3:0]` | N | entrada | Multiplicador |
| `ui[5:4]` | KP_SEL | entrada | Ganho proporcional |
| `ui[7:6]` | KI_SEL | entrada | Ganho integral |
| `uo[0]` | FOUT | saída | Relógio sintetizado, N × REF |
| `uo[1]` | FB | saída | FOUT ÷ N |
| `uo[2]` | REF | saída | Referência em uso |
| `uo[3]` | LOCK | saída | 1 quando está em lock |
| `uo[4]` | SLIP | saída | Detetor de fase saturado (longe do lock) |
| `uo[5]` | UP | saída | Erro positivo: o oscilador está atrasado e a acelerar |
| `uo[6]` | DAC_F | saída | Sigma-delta da frequência (precisa de filtro RC) |
| `uo[7]` | DAC_E | saída | Sigma-delta do erro de fase (precisa de filtro RC) |
| `uio[0]` | REF_EXT | entrada | Referência externa |
| `uio[1]` | REF_SEL | entrada | 0 = referência interna, 1 = externa |
| `uio[2]` | KICK | entrada | Flanco ascendente: salto de meio ciclo na fase |
| `uio[3]` | KDCO_X2 | entrada | Duplica o ganho do oscilador |
| `uio[4]` | FOUT_N | saída | FOUT invertido (para um piezo entre FOUT e FOUT_N) |
| `uio[5]` | TICK | saída | Um impulso por atualização da malha |

`uio[1]` e `uio[3]` têm de ficar ligados a GND quando não são usados, porque a placa não tem pull-downs.

## 4. Como testar

### 4.1 Simulação no teu computador

Precisas de Linux, macOS ou WSL no Windows, com Python 3, Icarus Verilog e `make`.

```bash
# macOS:          brew install icarus-verilog python@3.12
# Ubuntu / WSL:   sudo apt install iverilog make python3-pip python3-venv
cd test
python3 -m venv venv && source venv/bin/activate    # no macOS usa python3.12
pip install -r requirements.txt

make                               # os 6 testes, cerca de 30 segundos
make TB_REF_BITS=13                # os mesmos testes ao tamanho real do chip, cerca de 15 minutos
make COCOTB_TEST_MODULES=demo      # demonstração com perturbações (ver 4.3)
```

No fim aparece uma tabela com `PASS` ou `FAIL` por teste e a linha `TESTS=6 PASS=6 FAIL=0`.

O `make` normal usa um divisor de referência mais pequeno (256 em vez de 8192) para ser rápido.
A dinâmica da malha é a mesma. Antes de submeter corre sempre também `make TB_REF_BITS=13`, porque foi
só nesse tamanho que apareceu um erro de sinal que já está corrigido.

O que cada teste verifica:

| Teste | Verifica |
|---|---|
| `test_lock_and_multiply` | Faz lock, FOUT = 5 × REF, FB = REF, densidade dos dois DACs, direção dos pinos uio |
| `test_n_step_and_all_n` | Mudar N em funcionamento: 12, 1, 16 e 7, com LOCK a cair e a voltar |
| `test_damping_switches` | Overshoot pequeno com os ganhos por defeito e grande com KP 11 |
| `test_external_reference` | Segue uma referência externa com N = 3 |
| `test_kick_and_kdco` | KICK (longo e curto) tira o lock e a malha recupera; KDCO_X2 reduz a palavra de frequência a metade |
| `test_down_step_and_flags` | Degrau para baixo (erro negativo), UP nos dois sentidos, pinos uio |

Para correr só um teste: `make COCOTB_TEST_FILTER=test_lock_and_multiply`.

### 4.2 Ver as formas de onda

Cada simulação grava `test/tb.fst`. Abre com o GTKWave (`sudo apt install gtkwave`, depois
`gtkwave tb.fst`) ou com o Surfer em https://app.surfer-project.org (arrastar o ficheiro).

Sinais que vale a pena ver, dentro de `tb.user_project`:

- `e`: erro de fase (com sinal, 256 = 1 ciclo)
- `fcw`: palavra de frequência (N × 2048 em lock)
- `integ`: integrador
- `locked`, e `uo_out[0]` (FOUT), `uo_out[1]` (FB), `uo_out[2]` (REF)

Põe `fcw` em formato analógico: vês a resposta ao degrau, a oscilar no teste `test_damping_switches`.

### 4.3 Demonstração com perturbações

`test/demo.py` não é um teste automático: é um cenário para ver no visualizador. Arranca, espera pelo lock,
fica parado em lock, aplica uma perturbação (KICK de fase ou degrau de N), espera outra vez pelo lock, e assim
sucessivamente, primeiro com a malha bem amortecida, depois com pouco amortecimento e por fim com o ganho do
oscilador a dobrar. O terminal mostra quantos períodos demorou cada lock.

```bash
make COCOTB_TEST_MODULES=demo
```

Para mudar a experiência edita a lista `CENARIO` no topo do ficheiro.

### 4.4 No GitHub

Em cada push o GitHub corre sozinho três ações: `test` (estes testes), `gds` (gera o layout, confirma que
cabe no tile e cumpre os tempos, e corre um teste curto sobre a netlist final) e `docs`. A síntese de ensaio
dá cerca de 8600 µm², mais ou menos metade do tile.

### 4.5 Com o chip na bancada

![Ligações](docs/demo_wiring.svg)

1. Relógio a 8,192 MHz, `uio[1]` e `uio[3]` a GND, reset.
2. Escolhe N. Em cerca de 40 ms `LOCK` acende e FOUT mede N kHz.
3. Osciloscópio: trigger em REF, FB fica parado por cima.
4. Filtro RC (10 kΩ em série, 47 nF a GND) em DAC_F. Muda um switch de N: vês o degrau de frequência.
5. Põe KP_SEL = 11 e repete: a resposta oscila com cerca de 70 % de overshoot. Com um piezo ouve-se.
6. Carrega em KICK e vê o erro de fase em DAC_E a saltar e a recuperar.
7. Liga KDCO_X2 e repete o passo 5: oscila mais depressa e amortece mais cedo.

## 5. Estado

- Verilator `-Wall` e Yosys sem avisos, sem latches e sem malhas combinatórias.
- 6 de 6 testes passam no tamanho rápido e no tamanho real do chip.
- A netlist sintetizada também passa em simulação.
- Caminho mais longo de cerca de 5 ns, para um período de relógio de 122 ns.
- O fluxo GDS do Tiny Tapeout corre no GitHub (passo 4.4); ver o resultado no separador Actions.
