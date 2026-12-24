# Make your own hot-swap FPGA module for the PlutoSky R2

This is how you put your own logic in the PlutoSky R2's FPGA and swap it in and out while Linux, the network and the
AD9361 keep running. A swap takes around 30-60 ms.

There are two halves:

* The **shell** is a normal full bitstream: AD9361 interface, DMAs, Ethernet, plus one empty slot. Your **module** is a
  partial bitstream that fills the slot.
* [`plmgrd`](https://github.com/MUSTARDTIGERFPV/tezuka_fw/tree/main/app/plmgrd) runs on the board and does the loading.
  Programs ask it for a module by name and hold a *lease* while they use it.

You write one Verilog module with a fixed port list, run one script, and copy one directory to the SD card.

## What you need

* A **PlutoSky R2** (Zynq 7020) booting from SD card. No other board has a shell yet.
* **Vivado 2023.2** on Linux, WSL included, with your own license. That exact version: the shell is a 2023.2 checkpoint.
  The builds here never asked for a license beyond regular synthesis and implementation. `bootgen` ships with it.
* Around 16 GB of RAM. That's what the build machine here has.

## 1. Get the board ready

Build and flash the firmware from [`MUSTARDTIGERFPV/tezuka_fw`](https://github.com/MUSTARDTIGERFPV/tezuka_fw). Use this
fork, not F5OEO's: `plmgrd` and the shell are only in this one. There's no prebuilt image, so it's a full Buildroot build.

```bash
git clone https://github.com/MUSTARDTIGERFPV/tezuka_fw.git && cd tezuka_fw
./getbuildroot.sh
./build.sh -j8 plutoskyr2        # -> build/plutoskyr2.zip
```

Copy everything in the zip's `sdimg` folder to a FAT32 SD card and boot from it. The repo README covers host packages and
the WSL `PATH` problem. `plmgrd` is on by default. Log in as root and check it:

```
# plctl list
# plctl hold sdr
```

`list` should show `stock`, `slot`, `slot_blank`, `slot_lte` and `slot_docsis`. `hold sdr` loads the shell with an empty
slot and holds it until Ctrl-C. While it's held, check from a second shell that it's the shell this kit targets:

```
# devmem 0x7C49001C
0x6B1356F1
```

**If that number is different, stop.** A partial bitstream only fits the exact routed shell it was built against, and
nothing else on the board will catch a mismatch for you.

## 2. Get the kit

```bash
git clone --depth 1 -b slot-shell-v1 https://github.com/MUSTARDTIGERFPV/maia-sdr.git
cd maia-sdr/maia-hdl/projects/tezuka_slot/kit
./fetch_shell.sh                 # the routed shell, about 35 MB, checksummed
```

You don't need the submodules for this. If Vivado isn't in `/tools/Xilinx/Vivado/2023.2`, set `VIVADO_DIR`.

## 3. Copy the example

```bash
cp -r example ~/my_module
```

| file | what to do with it |
|---|---|
| `module.conf` | Pick a `NAME`, a `PROVIDES` (the name programs ask for) and a unique non-zero `ID` |
| `rm_example.v` | Your logic. The top module has to be called `slot_rm` |
| `tb_example.v` | Your testbench, top module `tb`. Optional, but you want one |

Every other `.v` or `.sv` in the directory gets compiled too, and `tb*` files are left out of the build. For Xilinx cores,
add an `ips.tcl` with your `create_ip -dir $ipdir ...` and `set_property` calls. `../slot_ips.tcl` has real ones to crib from.

The example is a digital gain block on RX: a register enables it, and it shifts every ADC sample left with saturation. It
doesn't touch TX.

## 4. Simulate, then build

```bash
./sim_module.sh ~/my_module      # around 15 s
./build_module.sh ~/my_module    # around 5 minutes on 12 threads
```

The simulation runs your module inside the *real* shell RTL and then runs your own testbench. Get it to `PASS` first.

The build synthesizes your module, routes it inside the locked shell, and runs `pr_verify` against the shell. If timing
fails or `pr_verify` complains, you get an error and no output. When it works, everything the board needs is in
`~/my_module/build/slot_<name>/`: the bitstream, its manifest, and a `PROVENANCE` file.

## 5. Load it

```bash
scp -O -r ~/my_module/build/slot_example root@<board>:/boot/plmods/
```

On the board (`plctl list` rescans the library, no restart needed):

```
# plctl list
# plctl hold example
```

In a second shell, with the example module:

```
# devmem 0x7C480004                # your ID
0x45584D31
# devmem 0x7C480104 32 4           # gain: shift left by 4
# devmem 0x7C480100 32 1           # take over the RX DMA
# devmem 0x7C480100 32 0           # and give it back
```

With the example enabled, the RX DMA gets full 4-channel beats, so open all four RX channels in your client.

`plmgrd` reads the ID after each load. If it doesn't match the manifest, it fences the slot off and loads `slot_blank`.

**To get back to stock:** `plctl stock`, or reboot. The board always boots the stock bitstream, so a bad module can't brick
it.

## What your module can use

The full contract is [SOCKET.md](SOCKET.md). The short version, all in one 100 MHz clock domain:

| you get | details |
|---|---|
| ADC samples | `s_adc`: 64 bits per sample, `{Q1,I1,Q0,I0}`, no back-pressure. Keep up or lose samples |
| Path to the host | `m_rx` into the RX DMA. Raise `rx_active` to claim it |
| Path from the host | `s_tx` from the TX DMA. Raise `tx_active` to claim it |
| Path to the DAC | `m_dac`, same sample layout |
| Registers | AXI4-Lite at `0x7C480000`, 64 KB, plus `0x43C00000`, 256 KB |
| Fabric | 30,800 LUT, 80 BRAM tiles, 120 DSP. LTE uses 39% / 61% / 40% of that |

Rules that will bite you:

* **Come out of reset idle.** `tx_active` and `rx_active` both 0. The shell bypasses you and the board acts like a plain SDR.
* **Answer every register read**, even for addresses you don't use. The shell gives up after 10 us and returns 0, so nothing
  hangs, but every one of those costs you 10 us.
* **Keep the ID block** at `0x7C480000`. `plmgrd` depends on it.
* **No MMCM, PLL or BUFG** in a module. The build checks and refuses.
* **Drive the unused outputs.** ``` `include "slot_tieoff_optional.vh" ``` does that.

*Not wired up in this shell:* the DDR masters, `irq`, `ctrl_in`, `m_iq` and `aux_clk`. The ports exist so modules won't have
to change later, but nothing is connected to them. All your data goes through the two DMAs.

## Using it from your own program

Don't call `plctl load` from a program. Take a lease, and keep the connection open for as long as you need the module.
It's one JSON object per line on `/run/plmgrd.sock` or TCP 5700:

```python
import json, socket

s = socket.create_connection(("pluto.local", 5700))
f = s.makefile("rw")
f.write(json.dumps({"op": "acquire", "module": "example", "client": "my-app", "revocable": False}) + "\n")
f.flush()
r = json.loads(f.readline())
assert r["ok"], r          # e.g. {"ok": false, "error": "busy", "holders": ...}
# ... stream, poke registers ...
s.close()                  # lease gone, even if you crash instead
```

For a program you can't change: `plctl run -m example -- ./program`. The `plmgrd` README has the rest of the protocol.

* `busy` means somebody else holds something that isn't revocable. `plctl status` says who.
* Loading the shell from stock is a full swap: it takes around 3 s, and it revokes leases and drops open IIO streams. Swapping
  modules while the shell is loaded doesn't disturb IIO.
* TCP 5700 has *no authentication*. Trusted LAN only, or set `plmgrd_args` to `-p 0` with `fw_setenv` to turn it off.

To get samples to your PC fast, use [piiod's UDP mode](https://github.com/MUSTARDTIGERFPV/pluto-iiod/blob/c7e2fe77b2fc2617fbccd309eb43e4f9e8e4f308/docs/UDP-STREAMING.md).

## What's been tested

* `slot_lte` and `slot_docsis` run on real hardware, swapped with a 30.72 MS/s RX stream running and no samples lost.
  They're the ones to read when the example gets too simple: `../../common/slot/modules/`.
* The example passes simulation and builds with this kit (WNS +0.084 ns, `pr_verify` clean). It has *not* been loaded on
  a board yet.

## Changing the shell itself

`../run_slot.sh all` rebuilds the shell and all three stock modules. It needs the submodules and ADI's IP cores built, and
takes around 40 minutes on 12 threads. A rebuilt shell is a *different* shell even from identical source, so every module
has to be rebuilt with it and shipped as a set. You probably don't want to.
