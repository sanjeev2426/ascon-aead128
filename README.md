# Ascon-AEAD128 Hardware Accelerator with APB Interface

A Verilog implementation of **Ascon-AEAD128**, the NIST lightweight
authenticated-encryption standard (SP 800-232), with an AMBA APB register
interface. It supports associated data and messages of any length, encryption
and decryption with tag verification, and 1, 2 or 4 permutation rounds per
clock cycle, set by one parameter.

## Verification

Every vector of the official Ascon-AEAD128 known-answer test file
(`vectors/LWC_AEAD_KAT_128_128.txt`, 1089 cases, associated data and plaintext
from 0 to 32 bytes) is run three times:

1. **Encrypt**: ciphertext and tag must match the KAT.
2. **Decrypt**: plaintext must match and authentication must pass.
3. **Tampered tag**: decryption with one tag bit flipped must be rejected.

| Check | UNROLL = 1 | UNROLL = 2 | UNROLL = 4 |
|---|---|---|---|
| Core, official KAT (3 × 1089) | 3267/3267 | 3267/3267 | 3267/3267 |
| APB interface, all 1089 vectors, encrypt + decrypt | pass | – | – |
| `verilator --lint-only -Wall` | clean | clean | clean |

The APB bench also checks the PSLVERR responses (unmapped address, START while
busy, input push when the core is not ready).

## Implementation results

Yosys synthesis of the full APB design to the SkyWater SKY130 HD standard-cell
library (typical corner, 25 °C, 1.8 V):

| | UNROLL = 1 | UNROLL = 2 | UNROLL = 4 |
|---|---:|---:|---:|
| Cell area (µm²) | 90,664 | 106,084 | 137,350 |
| Flip-flops | 1,639 | 1,638 | 1,637 |
| Logic-path delay estimate (ABC, no wires) | 2.33 ns | 2.84 ns | 5.03 ns |
| Cycles per 16-byte message block | 10 | 6 | 4 |
| Average cycles per KAT encryption | 48 | 28 | 18 |

The delay is a pre-layout logic-only estimate from ABC with buffering and gate
sizing. Final timing needs place-and-route static timing analysis.

## Architecture

```
ascon_apb            APB register file, sticky status, PSLVERR
 └─ ascon_aead128    control FSM: init, AD absorb, message encrypt/decrypt, finalize
     └─ ascon_permutation  #(UNROLL)  the only 320-bit state register; load or run p12/p8
         └─ ascon_round × UNROLL      constant addition, S-box, linear layer
```

- The state lives only in the permutation. The core applies key, data, padding
  and domain-separation XORs as it starts each permutation, or with a load-only
  update, so no second 320-bit register is needed.
- Byte order follows SP 800-232: data buses carry byte 0 in the most significant
  position, and the core converts to the little-endian 64-bit state words.
- Padding, the final-block mask for decryption, and the empty-message and
  full-last-block cases follow the reference algorithm.

## Core interface (`ascon_aead128`)

1. Pulse `start_i` with `key_i`, `nonce_i`, `decrypt_i`, `ad_empty_i` and, for
   decryption, the expected `tag_i`.
2. Send associated-data blocks (`in_bytes_i` = 1..16), with `in_last_i` on the last one.
3. Send message blocks. All but the last are full; the last holds 0..16 bytes.
   A block is accepted when `in_valid_i && in_ready_o`.
4. Each message block returns `out_valid_o`, `out_data_o` and `out_bytes_o`.
   `done_o` returns `tag_o` and, for decryption, `auth_ok_o`. Discard decrypted
   output unless `auth_ok_o = 1`.

## APB register map (`ascon_apb`)

| Offset | Register | Access | Fields |
|---|---|---|---|
| 0x00 | CTRL | W | [0] START (self-clearing), [1] DECRYPT, [2] AD_EMPTY |
| 0x04 | STATUS | R / W1C | [0] BUSY, [1] IN_READY, [2] OUT_VALID, [3] DONE, [4] AUTH_OK |
| 0x10–0x1C | KEY0–3 | W | key, word 0 = bytes 0–3 |
| 0x20–0x2C | NONCE0–3 | W | nonce |
| 0x30–0x3C | TAGIN0–3 | W | expected tag (decryption) |
| 0x40–0x4C | DIN0–3 | W | input block |
| 0x50 | DIN_CTRL | W | [4:0] BYTES, [8] LAST; the write pushes DIN to the core |
| 0x60–0x6C | DOUT0–3 | R | output block |
| 0x70 | DOUT_BYTES | R | [4:0] valid bytes in DOUT |
| 0x80–0x8C | TAG0–3 | R | computed tag |

OUT_VALID and DONE are sticky; write 1 to clear. `irq_o` follows DONE.

## Run

Needs Icarus Verilog 12 and Python 3. Lint needs Verilator; synthesis needs
Yosys and the SKY130 HD liberty file (`PDK_ROOT` set).

```bash
make test        # official KAT (3 unroll factors), APB bench, throughput
make lint
make synth
```

## Files

```
rtl/ascon_round.v          one Ascon round
rtl/ascon_permutation.v    p12/p8 with UNROLL rounds per cycle
rtl/ascon_aead128.v        AEAD core
rtl/ascon_apb.v            APB wrapper
tb/tb_ascon_kat.sv         official-KAT bench for the core
tb/tb_ascon_apb.sv         official-KAT bench through APB
tb/tb_ascon_throughput.sv  cycles per block
scripts/kat_to_vectors.py  KAT file to testbench vector format
vectors/                   official KAT (from the Ascon team, CC0) and converted vectors
```

The KAT file comes from the Ascon designers' reference repository
(github.com/ascon/ascon-c), released under CC0.
