# Qwen4-35B-A3B on an RX 6800 XT

Raw runs behind the [README](README.md). Machine and method are described in
[docs/SETUP.md](docs/SETUP.md). Every number here is a measurement on this one
box, not a claim about other hardware.

## Headline: 129K tokens of filler, one cold run

One cold request against the live service, no prefix cache, server already loaded:

| workload | prefill | generation | GPU energy | peak VRAM |
|---|---:|---:|---:|---:|
| **129,001 input / 128 output** | **964 t/s** | **73.5 t/s** | 10.35 Wh total, **0.080 Wh per 1k prompt tokens** | **15.34 GiB** |

The prompt is 12,900 copies of `The quick brown fox jumps over the lazy dog.`,
which the server tokenized to 129,001 tokens. It is filler, not real text. The
measurement is still valid: it fills the 128K context and measures throughput at
depth, which is the point of this configuration.

Mean GPU power over the request was 280.0 W. Net energy, after subtracting the
31.1 W idle floor, was 0.071 Wh per 1k prompt tokens.

## Throughput ladder

Same service, same quant, same request shape. Each row is one cold run except
the 4K row, which had a warmup. Every prompt is repeated filler sentences.

| input | output | prefill t/s | mean GPU power | energy per 1k prompt | peak VRAM |
|---:|---:|---:|---:|---:|---:|
| 481 | 128 | 1,588 | 186.5 W | 0.648 Wh per 1k generated | 14.69 GiB |
| 4,091 | 1 | 1,938 | 276.4 W | 0.041 Wh | 14.69 GiB |
| 63,501 | 1 | 1,183 | 285.6 W | 0.066 Wh | 14.91 GiB |
| 129,001 | 128 | 964 | 280.0 W | 0.080 Wh | 15.34 GiB |

Prefill falls from 1,938 to 964 t/s as the prompt grows from 4K to 129K, a 2.0x
drop. Generation is the part that holds up.

The short rows are per generated token because 128 output tokens is the only
sample large enough to time. The long rows are per prompt token because one
output token cannot measure a rate.

## Current serving config

The service now runs two slots of 98,304 tokens (`-c 196608 -np 2`, q4_0 KV),
about 15.5 GiB of VRAM idle with browsers open. The rows above were measured on
the earlier single-slot 131,072-token service.

## MTP drafter: measured, not adopted

The model card recommends `--spec-type draft-mtp` for 1.3x speed. On b12973 the
MTP head loads from nextn tensors already in the main GGUF, so no extra file is
needed. Same 481-token filler request, greedy, on the current 2 x 96K config:

| config | prefill t/s | decode t/s | draft acceptance |
|---|---:|---:|---:|
| no MTP | 1,550.8 | 98.4 | — |
| `--spec-type draft-mtp --spec-draft-n-max 2` | 284.8 | 94.0 | 84/84, mean len 3.0 |

Acceptance was perfect because the filler prompt is repetitive. Real text will
accept less, so decode would fall further. The draft loop costs more than it
saves on this card and is not enabled.

The card also suggests a Q8_0 engram for about 6% lower KL divergence at zero
VRAM. The served IQ2_S pack's second shard is already the 11.52 GB engram table,
the same size as the repo's IQ4_NL engram. The Q8_0 engram is 21.76 GB, doubling
the streamed bytes and RAM pressure, so it was not adopted.

## Shallow benchmark: the fixed 481-token request

A separate measurement, made with a fixed synthetic prompt and greedy decoding.
It is shallow: the 128K context was allocated but not filled.

Prompt: 48 copies of `The quick brown fox jumps over the lazy dog.`, which the
server tokenized to 481 tokens. Request: `n_predict: 128`, `ignore_eos: true`,
`cache_prompt: false`, temperature 0, top-k 1, top-p 1, min-p 0, seed 42.
Three runs after one discarded warmup, every run reporting `cache_n = 0`.

| quant | KV | prefill t/s | generation t/s | wall | peak VRAM |
|---|---|---:|---:|---:|---:|
| UD-IQ2_XXS | q8_0 | 1,662.81 | 101.47 | 1.560 s | 13.79 GiB |
| UD-IQ2_S | q4_0 | 1,509.77 | 97.23 | 1.652 s | 15.11 GiB |

Ranges across the three runs: 1,654.25-1,689.12 t/s prefill and 101.35-101.81
t/s generation for IQ2_XXS; 1,480.62-1,511.51 t/s and 97.21-97.57 t/s for
IQ2_S. Medians are reported above.

Reproduce with:

```sh
prompt=$(for i in $(seq 1 48); do
  printf 'The quick brown fox jumps over the lazy dog. '
done)

jq -n --arg prompt "$prompt" '{
  prompt: $prompt,
  n_predict: 128,
  ignore_eos: true,
  cache_prompt: false,
  temperature: 0,
  top_k: 1,
  top_p: 1,
  min_p: 0,
  seed: 42,
  stream: false
}' > request.json

curl -sS http://127.0.0.1:8882/completion \
  -H 'Content-Type: application/json' \
  --data-binary @request.json
```

## Why these are not `llama-bench` rows

Qwen4 needs a separate PLE/engram shard. `llama-bench` in llama.cpp b12973 does
not load that shard, so it cannot run this model at all.

`--ple` and its alias `--shard` are registered in `common/arg.cpp` for
`COMMON`, `EXPORT_LORA`, `DOWNLOAD` and `TOKENIZE`, but not for `BENCH`.
`llama-bench` also loads one `-m` path through `llama_model_load_from_file` and
does not thread a shard list into that call.

This is not a reduced build and not a Vulkan limitation. The same b12973 build
exposes `--ple` in `llama-server`, which is how the service runs. Adding `--ple`
to `llama-bench` would require exposing the option for `LLAMA_EXAMPLE_BENCH` and
passing the shard list to the model loader. A rebuild alone cannot add it.

Every Qwen4 number here is therefore a server request through `/completion`,
with the caveats above: shallow prompts for the rate table, one cold run for the
129K row.

## Energy method

GPU power comes from `power1_average`, sampled every 100 ms. The 31.1 W idle
floor is included in the gross figure and subtracted from the net figure.
Energy covers the whole request, including prompt processing and any idle time
inside it.

## Real-world task: SWE-bench Pro V2

Same locked mini-swe-agent scaffold, high reasoning effort, public-network task
copy, 128K context.

### One task, head to head

| model | wall | patch | required tests | reward |
|---|---:|---:|---:|---:|
| Bonsai 2.5 Q2_0-mtp | 24m18s | 6.4 KiB | 310 / 311 | 0.0 |
| **Qwen4-35B-A3B UD-IQ2_XXS** | **8m38s** | **7.4 KiB** | **310 / 311** | **0.0** |

Qwen4 used 2.48M input tokens, 2.44M cached, and 29,342 output tokens. Both
models missed the same test:
`test/user.js | User socket methods should clean profile images after account
deletion`. The all-or-nothing reward hides that both produced a near-complete
patch. Qwen4 was 2.8x faster in wall time on this one task.

### Five-task pilot, IQ2_S at 96K

| task | reward | wall |
|---|---:|---:|
| NodeBB-8168c6c4 | **1.0** | 9m23s |
| Ansible-40ade1 | **1.0** | 17m15s |
| Ansible-b748ed | 0.0 | 5m57s |
| Ansible-c1f2df | **1.0** | 8m40s |
| Ansible-d33bed | **1.0** | 15m45s |

Score 4/5, mean 0.8. Total tokens were about 10.3M input, 10.1M cached and
177.7k output.

NodeBB went from 0.0 on IQ2_XXS at 128K to **1.0** on IQ2_S at 96K. That is
consistent with the missing cleanup being a quantization-sensitive detail rather
than a context or harness problem, though one task cannot prove the cause.

This is a five-task pilot, not a HARD-51 solve rate. The failed Ansible task is
the next one to inspect for a repeatable failure mode.

## Current live: ISTA-DASLab GSQ-RCO IQ3_XXS

The live unit is `llama-server-qwen4-ista`: 15.54 GB of experts plus the shared
21.76 GB Q8 engram, 128K q4 KV, one slot.

These reruns had no other process on `/dev/dri/renderD128` and no prefix cache.
They use raw `/completion`, seed 42, 128 output tokens and one run each. The
`high` chat reasoning default does not affect raw completion.

| workload | prefill | generation | wall |
|---|---:|---:|---:|
| 129,001 in / 128 out, cold | 943.8 t/s | 72.75 t/s | 138.5 s |
| 63,501 in / 128 out, cold | 1,171.1 t/s | 82.67 t/s | 55.8 s |
| 32,001 in / 128 out, cold | 1,380.7 t/s | 82.66 t/s | 25.5 s |
| 4,091 in / 128 out | 1,907.1 t/s | 92.10 t/s | — |
| 481 in / 128 out | 1,494.3 t/s | 96.56 t/s | — |

An earlier ISTA table reported 28-32 t/s decode while another process was using
the card. Those numbers were contention, not model behavior, and are removed.
The clean 129K result is 72.75 t/s, within about 1-2% of IQ2_S at 73.5 t/s.
Clean ISTA power, energy and peak VRAM were not measured, so none are claimed.

Quality was not measured. The higher-bit experts and larger Q8 engram may be a
quality upgrade, but that is unproven.

## Caveats

- One GPU, one machine, desktop compositor active.
- UD-IQ2_S, UD-IQ2_XXS and ISTA IQ3_XXS are aggressive quantizations. Quality
  was not benchmarked here.
- Run-to-run spread on this box is a few percent. Compare numbers from one
  session.
- The IQ2_S and ISTA 129K rows are single cold runs of repeated filler text.
  They were not repeated, and the ISTA row has no clean energy or peak VRAM
  measurement.

## Model files

`unsloth/Qwen4-35B-A3B-GGUF`.

| file | size | role |
|---|---:|---|
| `Qwen4-35B-A3B-UD-IQ2_S-00001-of-00002.gguf` | 14.02 GB | weights |
| `Qwen4-35B-A3B-UD-IQ2_S-00002-of-00002.gguf` | 11.52 GB | PLE/engram table, kept on CPU/disk |
| `mmproj-F16.gguf` | 899 MB | vision projector, vision unit only |
| `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` | 15.54 GB | current live ISTA experts |
| `Qwen4-35B-A3B-engram-Q8_0.gguf_file` | 21.76 GB | current live Q8 engram |

Revision `85a51187d937d87d799be9a10fa30732ee31432c` for the IQ2_S pack.
Revision `7912e0a28be23d641d95c0fafb9ffaf423312395` for the IQ2_XXS pack and its
`Qwen4-35B-A3B-engram-IQ4_NL.gguf` companion.