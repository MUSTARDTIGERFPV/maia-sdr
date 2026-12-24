# Slot socket, interface version 1

The contract between the PlutoSky R2 slot shell and the modules that go in it. To build a module, start with the
[guide](README.md); this is the reference. The port list itself is `../common/slot/slot_socket_ports.vh`, and every module
includes it verbatim.

## 1. Module ports

The module is `slot_rm`; its port list is `slot_socket_ports.vh`, which every module includes verbatim. Directions
are as the module sees them. "Shell v1" says what this shell connects; a later shell may connect a tied-off port
without any change to what a module sees.

### 1.1 Basic ports (all modules)

| port | dir | width | clock | meaning | shell v1 |
|---|---|---|---|---|---|
| `clk` | in | 1 | | FCLK0, 100 MHz | connected |
| `rstn` | in | 1 | clk | active low; low while CTRL bit 1 (slot reset) is set, and from power-up until the PS reset ends | connected |
| `s_tx_tdata/tvalid/tready` | AXIS in | 64 | clk | TX DMA beats, back-pressured. Commands or samples; the module decides. Only presented while the module claims TX | connected |
| `m_dac_tdata/tvalid/tready` | AXIS out | 64 | clk | samples towards the DAC, `{Q1,I1,Q0,I0}` int16, through the shell's TX crossing FIFO (16 beats) into upack | connected |
| `tx_active` | out | 1 | clk | 1 = the module owns the TX path. 0 = the shell connects the DMA straight to the DAC path (bypass) | connected |
| `s_adc_tdata/tvalid` | AXIS in | 64 | clk | one beat per ADC sample, `{Q1,I1,Q0,I0}` as the ADC FIFO delivers them (12 bits sign-extended), **before** the x8 decimator. No back-pressure (`tready` does not exist) | connected |
| `s_adc_tuser` | in | 48 | clk | `adc_cnt`: index of this sample since the last `tb_sync` (from power-up if never) | connected |
| `m_rx_tdata/tvalid/tready` | AXIS out | 64 | clk | records towards the RX DMA through the shell's 1024-beat crossing FIFO. The FIFO is always drained; beats written while `rx_active` = 0 are dropped | connected |
| `m_rx_room` | in | 16 | clk | beats the module may still write into that FIFO (1023 minus the write-side count, registered) | connected |
| `rx_active` | out | 1 | clk | 1 = the RX DMA gets `m_rx`; 0 = it gets the shell's packed samples (decimator, cs12/cs8, cpack) | connected |
| `dac_cnt` | in | 48 | clk | samples the DAC path has taken (upack reads) since the last `tb_sync`; a coherent snapshot carried over with a handshake, a few cycles old | connected |
| `tb_sync` | out | 1 | clk | one-cycle pulse: zero `adc_cnt` and `dac_cnt` in the same sample-clock cycle | connected |
| `gpio_dac`, `gpio_adc` | in | 32 each | clk | read-only copies of axi_ad9361 DAC and ADC GPIO out (`0x790240BC`, `0x790200BC`), registered once | connected |
| `id` | out | 32 | clk | module ID. Shown in ADC register 0xB8 and in shell register ID while the slot is coupled and the ID is non-zero | connected |
| `s_axil_*` | AXI4-Lite in | 32-bit address, 32-bit data | clk | register access with the **full** PS address; no `prot`. One transaction at a time (the shell's guard issues `aw` and `w` together and waits for `b`/`r`) | connected: windows 0x7C480000-0x7C48FFFF and 0x43C00000-0x43C3FFFF |

While `tx_active` or `rx_active` is 0, the shell bypasses the module on that side. So a module never passes data through
when it's idle, and a plain SDR client sees stock behavior with any module loaded but idle.

### 1.2 Optional ports (maia)

| port | dir | width | clock | meaning | shell v1 |
|---|---|---|---|---|---|
| `samp_clk`, `samp_rstn` | in | 1 each | | `util_ad9361_divclk`, the sample-rate clock, and its synchronous reset | **connected** (free: the clock is already global) |
| `adc_raw_data/valid` | in | 64 + 1 | samp_clk | ADC FIFO output before the decimator | **connected** (wires) |
| `m_iq_data/valid` | out | 32 + 1 | samp_clk | `{Q,I}` int16 replacement for the IIO RX1 path (maia's DDC), used when the GPIO0 target is "module" | tied off: not selectable, the decimator always feeds the IIO path |
| `aux_clk[2:0]` | in | 3 | | 62.5, 125, 187.5 MHz from a shell clock generator (maia's MMCM moved to the shell) | tied to 0: no clock generator |
| `aux_rstn[2:0]` | in | 3 | aux_clk[i] | synchronous resets for them | tied to 0 |
| `m_axi0_*` | AXI3 master | 32-bit address, 64-bit data, 6-bit IDs, all five channels incl. `awqos/arqos` | aux_clk[0] | to HP1 (maia's spectrometer) | inputs tied idle (`*ready` = 0, `bvalid`/`rvalid` = 0); `awvalid/wvalid/arvalid` watched (STATUS bit 8) |
| `m_axi1_*` | AXI3 master | same | clk | to the HP2 interconnect (maia's recorder) | same; STATUS bit 9 |
| `irq` | out | 1 | clk | IRQ_F2P[11] (the stock maia UIO interrupt, SPI 55) | not connected to the PS (In11 stays GND); visible in STATUS bit 2 |
| `ctrl_in` | out | 3 | clk | ORed into the AD9361 CTRL_IN1-3 lines (PS GPIO 9-11), as the sweeper does today | not ORed in; visible in STATUS bits 5:3 |

What wiring them up later takes (a shell rebuild, no module change):

- `aux_clk`/`aux_rstn`: a clk_wiz MMCM on FCLK0 (maia.tcl's settings) and three `proc_sys_reset`s, in the static
  region. Its BUFGs drive into the partition; 7-series DFX allows global clocks across the boundary.
- `m_iq`: a samp_clk mux in front of cs12_cs8 (rxdec.tcl's outputs vs `m_iq`), selected by a new shell CTRL bit
  ("GPIO0 target = module") that plmgrd sets from the manifest's `gpio0` capability.
- `irq`: In11 of `sys_concat_intc` from the shell, gated by "coupled".
- `ctrl_in`: the `logic_orgpio` OR from sweeper.tcl, gated by "coupled".
- `m_axi0`/`m_axi1`: HP1 (with `S_AXI_HP1_ACLK` = aux_clk[0], i.e. HP1 enabled again) and one more slave on the HP2
  interconnect, each behind an **AXI master guard in the static region**. How a master is decoupled is the one part
  that needs care in 7-series DFX: during a partial load the partition's outputs are undefined, so the guard must
  (a) refuse new `aw`/`ar` once decouple is requested and report idle only after every outstanding burst has seen its
  `b`/`r` (a counter per channel), (b) if a module disappears in the middle of a write burst (W data still owed), finish
  the burst itself with `wstrb` = 0 beats up to the `awlen` it recorded, because the HP port and the interconnect cannot
  abandon a burst, and (c) drop any `aw`/`ar` outside 0x06000000-0x15FFFFFF / 0x16000000-0x1603FFFF and count it. All
  of that is static logic on the ports as defined; it does not need extra socket signals. plmgrd's partial-load
  sequence then has to wait for the guard's idle flag before decoupling.

### 1.3 Rules

- Out of `rstn` a module is idle: `tx_active` = `rx_active` = 0, `m_dac`/`m_rx` quiet, masters idle, `irq` = 0,
  `ctrl_in` = 0.
- No MMCM, PLL or BUFG inside a module; only the socket's clocks.
- Every module carries `slot_id_rom.v` or an equivalent on `s_axil` (section 2.3), and answers every address it is given,
  so reads of an undecoded register return 0 instead of timing out.
- A module never passes data through when idle; the shell does.
- In-band configuration (commands inside the TX DMA stream) is fine.

## 2. The shell

### 2.1 Contents

Kept as stock, at the stock addresses and interrupts (the stock device tree and drivers bind unchanged):
axi_ad9361 (LVDS 2R2T, DDS on) at 0x79020000/0x79024000, RX DMA 0x7C400000 (ps-13), TX DMA 0x7C420000 (ps-12), both on
HP2, cpack/upack, ADC/DAC FIFOs, cs12/cs8 packing, the TX x8 interpolator (`txfir.tcl`, DAC GPIO bit 0), `tx_cs8`
(DAC GPIO bit 8), PS7, `gmii_to_rgmii`, the ADF4001 reference logic.

Changed: the RX /8 path is ADI's fixed x8 decimator (`rxdec.tcl`: `ad_add_decimation_filter "rx_fir_decimator" 8 2 1`,
ADI's `coefile_int.coe`) on RX1, ADC GPIO bit 0. RX2 gets every 8th sample unfiltered in /8 mode, as with maia's DDC.

Removed: maia_sdr and its MMCM, the sweeper (PS GPIO goes straight out), the DVB-S2 chain and its switches, HP1.

Added (`slot_shell.v`): TX bypass/module mux and the 16-beat TX crossing FIFO (100 MHz to sample clock, the old
`interclk`), the 16-beat RX crossing FIFO (sample clock to 100 MHz, with `adc_cnt` in tuser; the old
`ul_in_fifo`/`docsis_in_fifo`), the 1024-beat record FIFO with its write count (the old `ul_out_fifo`/`docsis_out_fifo`),
the RX mux in front of the RX DMA (the old `lte_rx_mux`/`docsis_rx_mux`), the timebase, the control registers and the
AXI-Lite guard. All crossings are XPM macros (`xpm_fifo_axis`, `xpm_cdc_single/pulse/handshake`) with their own
constraints.

### 2.2 Address map

| address | size | what |
|---|---|---|
| 0x7C480000 | 64 KB | module window (forwarded to `s_axil` with the full address) |
| 0x7C490000 | 64 KB | shell registers (below) |
| 0x43C00000 | 256 KB | module window at the stock DVB addresses (forwarded) |
| 0x7C460000 | | maia's window: **not decoded** in shell v1 (a read is a bus error, as an unmapped address) |

Both module windows are answered by the guard: while decoupled or in reset with OKAY and data 0 (counted in DECCNT),
and when the module does not answer within 1023 clk cycles (10.2 us) with OKAY and data 0 (counted in TOCNT). CTRL
bit 2 turns both into SLVERR for debugging.

### 2.3 Registers (0x7C490000)

| offset | name | access | meaning |
|---|---|---|---|
| 0x00 | CTRL | rw | bit 0 decouple, bit 1 slot reset (also holds `rstn` low), bit 2 error mode (SLVERR for cut accesses), bit 3 force TX bypass, bit 4 force RX bypass. Reset value 0. plmgrd writes 3, then 1, then 0 around a partial load |
| 0x04 | MAGIC | r | 0x534C4F54 ("SLOT") |
| 0x08 | DECCNT | r | module-window accesses answered while decoupled or in reset |
| 0x0C | TOCNT | r | module-window accesses that timed out |
| 0x10 | ID | r | the module's `id` port, 0 while decoupled |
| 0x14 | VERSION | r | bits 31:16 socket interface version (1), bits 15:0 shell version (1) |
| 0x18 | STATUS | r, w1c 9:8 | bit 0 TX path in the module, bit 1 RX path in the module, bit 2 module `irq`, bits 5:3 module `ctrl_in`, bit 6 decoupled or in reset, bit 8 `m_axi0` request seen, bit 9 `m_axi1` request seen (sticky; write 1 to clear) |
| 0x1C | BUILD | r | static synthesis time (unix seconds) |
| 0x20, 0x24 | ADC_CNT | r | `adc_cnt` of the last sample handed to the module (low 32, high 16 bits) |
| 0x28, 0x2C | DAC_CNT | r | `dac_cnt` as the module sees it (low 32, high 16 bits) |

ADC register 0xB8 (`up_adc_gpio_in`, iiod-readable) = the module's `id` while the slot is coupled and the ID is
non-zero, else MAGIC. Stock tezuka reads 0 there, so "0 = stock, 0x534C4F54 = shell with blank or decoupled, anything
else = that module".

Module identity ROM (`slot_id_rom.v`, in every non-blank module), at 0x7C480000: 0x00 MAGIC 0x4D4F444C ("MODL"),
0x04 ID, 0x08 VERSION, 0x0C socket interface version, 0x10 CAPS (bit 0 masters, 1 irq, 2 m_iq, 3 gpio0), 0x14 BEAT
(clk cycles since the module left reset). Any other address in either window reads 0.

### 2.4 Modules

| module | ID | blocks | enables (DAC GPIO) | `tx_active` / `rx_active` |
|---|---|---|---|---|
| blank | 0 | none, every output idle | | 0 / 0 |
| lte | 0x4C544501 | `ofdm_mod` + 4096-point inverse xfft, `lte_ul` + 2048-point forward xfft, `lte_cos_rom`, ID ROM | bit 9 ofdm_mod, bit 10 lte_ul | bit 9 / bit 10 |
| docsis | 0xD0C51501 (the CMTS bitstream ID) | `j83b_mod`, `j83b_rom`, `us_capture`, ID ROM | bit 11 | bit 11 / bit 11 |

The module RTL (`ofdm_mod.v`, `lte_ul.v`, `j83b_mod.v`, `us_capture.v`) is unchanged from the `lte` and `docsis`
branches; only the wiring moved from block-design Tcl into the module tops. The enables keep their bits and their
two-flop synchronizers; the active flags follow the same bits after the same two flops. `ofifo_count` for `lte_ul`
and `us_capture` is 1024 minus `m_rx_room`, which is what the flat images' 1024-beat FIFOs reported. `s_adc_tuser`,
`dac_cnt` and `tb_sync` are unused by both: each keeps its own timebase from RUN, as before.
