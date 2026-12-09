IVERILOG ?= iverilog
VVP      ?= vvp
RTL      := rtl/ascon_round.v rtl/ascon_permutation.v rtl/ascon_aead128.v rtl/ascon_apb.v
LIB      ?= $(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib

.PHONY: test kat apb throughput lint synth clean
test: kat apb throughput

vectors/kat_vectors.txt: vectors/LWC_AEAD_KAT_128_128.txt scripts/kat_to_vectors.py
	python3 scripts/kat_to_vectors.py $< $@

kat: vectors/kat_vectors.txt
	@mkdir -p build
	@for u in 1 2 4; do \
	  $(IVERILOG) -g2012 -DUNROLL=$$u -o build/kat_u$$u.vvp $(RTL) tb/tb_ascon_kat.sv && \
	  $(VVP) -n build/kat_u$$u.vvp | grep -E "UNROLL|PASS|FAIL"; done

apb: vectors/kat_vectors.txt
	@mkdir -p build
	@$(IVERILOG) -g2012 -o build/apb.vvp $(RTL) tb/tb_ascon_apb.sv && $(VVP) -n build/apb.vvp | grep -E "APB"

throughput:
	@mkdir -p build
	@for u in 1 2 4; do \
	  $(IVERILOG) -g2012 -DUNROLL=$$u -o build/tp.vvp $(RTL) tb/tb_ascon_throughput.sv && \
	  $(VVP) -n build/tp.vvp | grep UNROLL; done

lint:
	@for u in 1 2 4; do verilator --lint-only -Wall -GUNROLL=$$u --top-module ascon_apb $(RTL) && echo "UNROLL=$$u lint clean"; done

synth:
	@mkdir -p build
	@for u in 1 2 4; do \
	  yosys -q -l build/synth_u$$u.log -p "read_verilog $(RTL); chparam -set UNROLL $$u ascon_apb; \
	    synth -flatten -top ascon_apb; dfflibmap -liberty $(LIB); \
	    abc -liberty $(LIB) -script scripts/abc_timing.script; stat -liberty $(LIB)" > /dev/null; \
	  echo "UNROLL=$$u $$(grep -oE 'Delay = *[0-9.]+ ps' build/synth_u$$u.log | tail -1) \
	    $$(grep 'Chip area' build/synth_u$$u.log | tail -1)"; done

clean:
	rm -rf build
