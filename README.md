# Qwen4-35B-A3B on an RX 6800 XT

Vulkan-only llama.cpp results for a 35B MoE on a 16 GB RDNA2 card, with the
desktop running. No ROCm, no CUDA, no matrix-core path.

## Headline

A **129,001-token prompt at 964 t/s**, decoding at **73.5 t/s**, peaking at
**15.34 GiB VRAM** and costing **10.35 Wh** of GPU energy.

The long-context benchmark fills the 128K window with a repeated filler
sentence. It exists to measure throughput at depth, which is what the
configuration is for: a model whose weights and engram table together exceed
the card's memory. It was one cold run with no prefix cache.

The **current live unit** is a different point: ISTA-DASLab GSQ-RCO IQ3_XXS
with the Q8 engram. It is higher-bit and much slower, at **822 t/s prefill and
28.3 t/s decode** on the same 129K prompt. The IQ2_S rows below remain the
fastest measured configuration.

<img src="docs/qwen4_rx6800xt_llama.cpp_80token_per_second.png" alt="llm-visuals dashboard: Qwen4 decode speed vs context on real sessions" width="633">

Live dashboard from [llm-visuals](https://github.com/DingoOz/llm-visuals),
captured during real agentic sessions on the same server: decode speed holds
within 13% from short context to 251k tokens, at 15.3/16.0 GiB VRAM and 187 W.
Those numbers are consistent with the benchmark rows below.

The 15.34 GiB peak left about 0.6 GiB free for the compositor and several
browser windows open. The card is close to its limit, but it holds.

## The memory problem

Qwen4-35B-A3B is 35B total parameters with 3B active per token, plus a 20B
n-gram/engram table. The weights and the engram table together are about
25.5 GB. A 16 GB card cannot hold both resident.

The setup that works:

- All transformer layers on the GPU (`-ngl 999`, `-fit off`).
- The engram/PLE table stays on CPU and disk, loaded with `--ple` and pinned off
  the GPU with `-ot per_layer_token_embd=CPU`.
- q4_0 KV at 131,072 context on Vulkan.

Peak use was 15.34 GiB of 15.98 GiB, 96% of the card, with 0.64 GiB free and
the compositor running. The card is at its limit and still holds.

## Results

| workload | quant | prefill | generation | energy |
|---|---|---:|---:|---:|
| **129,001 in / 128 out, cold** | IQ2_S | **964 t/s** | **73.5 t/s** | 0.080 Wh/1k prompt |
| 63,501 in / 1 out, cold | IQ2_S | 1,183 t/s | — | 0.066 Wh/1k prompt |
| 4,091 in / 1 out, warmed | IQ2_S | 1,938 t/s | — | 0.041 Wh/1k prompt |
| 481 in / 128 out, median of 3 | IQ2_XXS | 1,588 t/s | 101.5 t/s | 0.648 Wh/1k generated |

Prefill drops 2.0x from 4K to 129K. Generation holds. The long rows are single
cold runs; the 481 row is a median of three warm runs on a different quant.
Every prompt is repeated filler sentences, so these are depth measurements, not
quality measurements.

A five-task SWE-bench Pro V2 HARD-51 pilot scored **4/5** on this configuration.
See [RESULTS.md](RESULTS.md) for the raw runs, the energy method, and the
caveats.

## Current live: ISTA IQ3_XXS

The active unit is `llama-server-qwen4-ista`: ISTA-DASLab GSQ-RCO IQ3_XXS,
15.54 GB of experts plus the shared 21.76 GB Q8 engram, 128K q4 KV, one slot.
It runs, but decode is far below IQ2_S at every depth:

| workload | prefill | generation | mean GPU power | gross energy | peak VRAM |
|---|---:|---:|---:|---:|---:|
| **129,001 in / 128 out, cold** | **822 t/s** | **28.3 t/s** | 255.4 W | 11.25 Wh | 15.60 GiB |
| 63,501 in / 128 out, cold | 942 t/s | 30.5 t/s | 251.9 W | 4.93 Wh | 15.43 GiB |
| 32,001 in / 128 out, cold | 1,098 t/s | 30.0 t/s | 241.8 W | 2.20 Wh | 15.44 GiB |
| 4,091 in / 128 out, one run | 1,447 t/s | 31.6 t/s | 177.9 W | 0.34 Wh | 15.36 GiB |
| 481 in / 128 out | 1,084 t/s | 32.3 t/s | 126.8 W | 0.17 Wh | 15.34 GiB |

The Q8 engram is 21.76 GB against 11.52 GB for IQ2_S, and the experts are
3-bit instead of 2.5-bit. That combination costs far more decode time than the
extra bits recover in quality. Quality was not measured, so this is a
memory and speed result, not a recommendation for the higher-bit build.

## Setup

**Fastest measured model:** `unsloth/Qwen4-35B-A3B-GGUF`, UD-IQ2_S. Weights
14.02 GB, separate PLE/engram shard 11.52 GB, both from the same repo revision.

**Current live model:** ISTA-DASLab GSQ-RCO IQ3_XXS. Weights 15.54 GB, shared
Q8 engram 21.76 GB. The unit is
`systemd/llama-server-qwen4-ista.service`.

**Engine:** llama.cpp `1.1.0-dev`, commit `59b7165` (tag `b12973`), Vulkan
backend, RADV Mesa 26.3.1.

**Hardware:** Ryzen 5 5600X, 31 GiB RAM, Radeon RX 6800 XT 16 GB (`gfx1030`).
Vulkan/RADV only. ROCm 10.1 segfaults on `hipStreamCreate` on this machine, so
HIP is not an option here and was not attempted.

**Server flags:**

```sh
llama-server \
  -m Qwen4-35B-A3B-UD-IQ2_S-00001-of-00002.gguf \
  --ple Qwen4-35B-A3B-UD-IQ2_S-00002-of-00002.gguf \
  -ngl 999 -fit off -ot 'per_layer_token_embd=CPU' \
  -c 196608 -ctk q4_0 -ctv q4_0 -np 2 -ub 512 \
  --jinja -fa on --metrics \
  --chat-template-kwargs '{"reasoning_effort":"low"}' \
  --alias qwen4-35b-a3b \
  --host 127.0.0.1 --port 8882 --timeout 600
```

The systemd units in [systemd/](systemd/) are the shipped variants. The IQ2_S
text unit runs two 96K slots (`-c 196608 -np 2`); the ISTA unit runs one 128K
slot; the vision unit adds the F16 projector at 64K. They carry `Conflicts=`
against every other served unit, because only one model can hold its weights
at a time on one card.

## Reproduce

Build the engine:

```sh
bench/build-llama-vulkan.sh b12973 ~/.local/share/llama.cpp-qwen4
```

The script clones Vulkan and SPIRV headers into `/tmp` when the distro has no
SDK package, and installs into the given prefix. CMake strips RUNPATH on
install, so every invocation needs
`LD_LIBRARY_PATH=~/.local/share/llama.cpp-qwen4/lib`. That is a property of the
install, not a broken build.

Start the service:

```sh
cp systemd/llama-server-qwen4.service ~/.config/systemd/user/
cp systemd/llama-server-qwen4-ista.service ~/.config/systemd/user/
systemctl --user daemon-reload
# choose one; the other stops through Conflicts=
systemctl --user start llama-server-qwen4-ista
# or the fastest measured configuration:
# systemctl --user start llama-server-qwen4
curl -sf http://127.0.0.1:8882/health   # ~5 s to load
```

`llama-bench` cannot measure this model. It does not load the PLE shard, so the
`--ple` option is not registered for it. The numbers above come from server
requests through `/completion`; the exact request, prompt and sampling are in
[RESULTS.md](RESULTS.md).

For a containerized agent run, `bench/swebench-docker-setup.sh 8882` prepares
the host so a Docker task network can reach the server.

## Limits

One GPU, one machine, one cold 128K run. UD-IQ2_S, UD-IQ2_XXS and ISTA
IQ3_XXS are aggressive quants; output quality was not benchmarked here.

The IQ2_S 129K row was measured on a single-slot 128K service. The current ISTA
unit is also single-slot 128K and peaked at 15.60 GiB. The shipped IQ2_S text
unit uses two 96K slots, so the 129K row does not apply to that unit.

The long-context prompts are repeated filler sentences, so the numbers measure
throughput at depth, not response quality. The shallow rate table used a
synthetic 481-token prompt. Run-to-run spread on this box is a few percent, and
the desktop compositor was active throughout.

A single tool-call probe returned a valid call, so tool calling is not broken in
this configuration, but it was not benchmarked.

The units in `systemd/` bind `0.0.0.0` for the container benchmark path. llama-server has
**no authentication**, so keep a firewall rule in front of that bind and do not
widen it further.

## License

[MIT](LICENSE)