# tezuka_slot: plutoskyr2 slot shell + modules (DFX). The build is run_slot.sh; outputs in slot_out/.
PBLOCK ?= rpb

all:
	./run_slot.sh all $(PBLOCK)

synth modules impl bins:
	./run_slot.sh $@ $(PBLOCK)

clean:
	rm -rf slot_out plutoskyr2.* .Xil *.log *.jou

.PHONY: all synth modules impl bins clean
