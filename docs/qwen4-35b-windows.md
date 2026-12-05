# Qwen4-35B-A3B on a Windows laptop with 16 GB VRAM

This PowerShell 7 profile targets an RTX 5080 Laptop GPU with 16 GB VRAM, a Ryzen 9 9955HX3D, and 64 GB system RAM. It uses CUDA and serves one coding session at a time.

## Set up the shared runtime and model

Use the central `llama` executable on PATH. The launcher checks for build b12973 or newer, which includes upstream Qwen4 support. Run `llama serve --version` and `llama serve --list-devices` to check the build and confirm it lists `CUDA0`. Update an existing llama.app installation with `llama update`. [llama.cpp v1.1.1 release notes](https://github.com/ggml-org/llama.cpp/releases/tag/v1.1.1)

```powershell
.\run_qwen4_35b_optimized.ps1 -DownloadOnly
.\run_qwen4_35b_optimized.ps1
```

The regular launch also fetches missing files with the Hugging Face `hf` CLI. The launcher uses `D:\Shared\Models\HuggingFace\hub` when present. Override it with `-CacheDir`, `HF_HUB_CACHE`, `HUGGINGFACE_HUB_CACHE`, or `HF_HOME`. On other machines it falls back to the standard Hugging Face cache. Use `-ServerPath` for an explicit `llama.exe` or `llama-server.exe`, or set `LLAMA_CPP_HOME` to a central source checkout with binaries in `build/bin`.

The default `UD-IQ4_NL` profile downloads 43.34 GB for text, including the 21.58 GB main shard and 21.76 GB Q8_0 engram. Select a different main shard with `-Quantization`. All five supported quants share the Q8_0 engram in the cache, which replaces the stock second shard via `--ple`. Vision adds a 0.90 GB BF16 projector and runs it on the CPU to conserve VRAM. [Pinned GGUF files](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/tree/85a51187d937d87d799be9a10fa30732ee31432c) · [Unsloth engram guide](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/blob/85a51187d937d87d799be9a10fa30732ee31432c/engram/README.md)

## Profile

| Setting | Default |
|---|---|
| Quantization | `UD-IQ4_NL` with Q8_0 engram |
| Context and slots | 225,280 tokens (220K), 1 slot |
| Batch and microbatch | 2,048 / 2,048 |
| Attention and KV | Flash Attention, FP16 for both keys and values |
| Placement | CUDA for model layers, routed experts of the first 33 layers in host memory |
| MoE cache | 2,048 MiB on the GPU |
| Weight loading | Resident CPU weights and engram via `--load-mode none --lazy-mode off` |
| MTP | Off |
| Chat | Jinja template, Qwen4 `high` reasoning, official thinking-mode sampling |
| API | `http://127.0.0.1:8080/v1`, model `unsloth/Qwen4-35B-A3B` |

```powershell
# Lower VRAM use at 220K
.\run_qwen4_35b_optimized.ps1 -KvCacheType q8_0

# Lower system RAM use with memory-mapped weights
.\run_qwen4_35b_optimized.ps1 -MemoryMapped

# Tested 128K Q4_K_XL profile with the CPU vision projector
.\run_qwen4_35b_optimized.ps1 -Quantization UD-Q4_K_XL -ContextSize 131072 -KvCacheType q8_0 -CpuMoeLayers 29 -Vision
```

Increase `-CpuMoeLayers` to move more routed expert weights to RAM. `-MemoryMapped` enables on-demand reads of the engram. Resident loading also lets CUDA use page-locked host buffers for CPU experts. It trades a longer startup and higher RAM usage for faster prompt processing and generation. [llama.cpp MoE cache](https://github.com/ggml-org/llama.cpp/blob/a105b1924/docs/moe-cache.md) · [Unsloth Qwen4 guide](https://unsloth.ai/docs/models/qwen4)

Once `/health` responds with `ok`, select `unsloth/Qwen4-35B-A3B` from the `llama-cpp` provider in Pi. With `pi-llama`, the default port is 8080. For a different `-Port`, set `LLAMA_BASE_URL` to the corresponding `/v1` endpoint before starting Pi.

## Default IQ4_NL profile at 220K

With build 13004, both KV formats retrieved a verification code placed about 10% into the same 221,184-token input. The comparison used 33 CPU MoE layers, one text slot, resident weights, Flash Attention, 2,048 / 2,048 batches, and MTP off. Each run generated 128 tokens.

| KV cache | KV allocation | Prefill tokens/s | Decode tokens/s | Minimum free VRAM |
|---|---:|---:|---:|---:|
| F16 | 5,500 MiB | 1,783 | 53 | 486 MiB |
| Q8_0 | 2,922 MiB | 1,776 | 28 | 2,582 MiB |

Build 13004 uses the sparse CUDA attention kernel for F16 decode. The Q8_0 kernel reads the full occupied cache even when Qwen4's attention indexer selects a much smaller subset. Upstream PR #33682 adds the sparse CUDA path for Q8_0. [Upstream CUDA comparison](https://github.com/ggml-org/llama.cpp/pull/33682)

The fixed context and measured VRAM target follow the approach used in the Qwen3.8 96K profile. This profile also keeps the single slot, Flash Attention, and resident loading used by the earlier launchers. With IQ4_NL at 220K, a 4,096-token probe reached 1,649 prompt tokens/s with 2,048 / 2,048 batches. The 1,024 / 512 fitting profile below reached 850 prompt tokens/s and about the same decode throughput. [Qwen3.8 Windows profile](qwen3.8-27b-pi-windows.md)

For the same 4,096-token probe, an automatically fitted MTP run with one draft token reached 37 generated tokens/s and left 818 MiB free. The fitter moved more experts to host memory to fit the MTP context. The fixed profile above reached 68 generated tokens/s in that probe and was used for the full-length comparison.

## IQ4_XS for long text sessions

`UD-IQ4_XS` saves 4.20 GB on the main shard compared with Q4_K_XL. Switching from an existing Q4_K_XL install downloads the 20.52 GB main shard and reuses the Q8 engram. The context is shared by the prompt, conversation history, and generated tokens.

```powershell
# IQ4_XS at 220K with FP16 KV
.\run_qwen4_35b_optimized.ps1 -Quantization UD-IQ4_XS -ContextSize 225280 -KvCacheType f16 -CpuMoeLayers 35

# 192 Ki tokens with Q8 KV and 30 CPU MoE layers
.\run_qwen4_35b_optimized.ps1 -Quantization UD-IQ4_XS -ContextSize 196608 -KvCacheType q8_0 -CpuMoeLayers 30

# 220 Ki tokens with Q8 KV
.\run_qwen4_35b_optimized.ps1 -Quantization UD-IQ4_XS -ContextSize 225280 -KvCacheType q8_0 -CpuMoeLayers 30
```

On the RTX 5080 Laptop GPU with build 13004, all three runs retrieved a verification code placed about 10% into the prompt. The benchmark used text, one slot, 128 generated tokens with greedy sampling, and MTP off.

| Allocated context | KV cache | CPU MoE layers | Input tokens | Prefill tokens/s | Decode tokens/s | Minimum free VRAM |
|---:|---|---:|---:|---:|---:|---:|
| 196,608 | Q8_0 | 30 | 192,512 | 1,862 | 31 | 2,604 MiB |
| 225,280 | Q8_0 | 30 | 221,184 | 1,837 | 29 | 1,980 MiB |
| 225,280 | F16 | 35 | 221,184 | 1,795 | 51 | 1,964 MiB |

F16 uses the sparse CUDA decode kernel in this build. Moving five additional layers of routed experts to host memory kept the measured VRAM use close to the Q8 profile. [Q8 sparse CUDA decode PR](https://github.com/ggml-org/llama.cpp/pull/33682)

### Automatic fitting

`-FitTargetMiB` enables llama.cpp's fitter for expert placement while holding the requested `-ContextSize` fixed. The fitter can place part of one expert layer on the GPU. Its target applies to projected CUDA memory at startup. Check actual free VRAM after a request, once generation has allocated its CUDA graph buffers.

```powershell
# 220K with a 512 MiB fit target and the Qwen3.8 batch sizes
.\run_qwen4_35b_optimized.ps1 -FitTargetMiB 512 -BatchSize 1024 -MicroBatchSize 512
```

In the 4,096-token smoke test, this profile processed about 850 prompt tokens/s, generated 69 tokens/s, and left 1,226 MiB of measured free VRAM. The fixed placement option `-CpuMoeLayers` gives direct control over how much of the model stays on the GPU. Use either `-FitTargetMiB` or `-CpuMoeLayers` on a given launch. [llama.cpp fit parameters](https://github.com/ggml-org/llama.cpp/blob/a105b1924/tools/fit-params/README.md)

## Q4_K_XL laptop measurements

Measured on the RTX 5080 Laptop GPU with llama.cpp build 13004, AC power, 131,072 tokens allocated, and one slot. Each request generated 128 tokens at temperature 0. Prompt caching was disabled.

```powershell
.\run_qwen4_35b_optimized.ps1 -Quantization UD-Q4_K_XL -ContextSize 131072 -KvCacheType q8_0 -CpuMoeLayers 29
```

| Profile | Prompt tokens | Prompt tokens/s | Generated tokens/s | Peak VRAM |
|---|---:|---:|---:|---:|
| Reddit-style mmap, 34 CPU MoE layers | 49,152 | 1,404 | 35 | 11,524 MiB |
| Resident, 29 CPU MoE layers | 4,096 | 1,942–1,968 | 64–70 | 14,332 MiB |
| Resident, 29 CPU MoE layers | 49,152 | 1,983 | 50 | 14,332 MiB |
| Resident, 29 CPU MoE layers | 114,688 | 1,966 | 39 | 14,332 MiB |

The resident profile reached `/health` in roughly 42 seconds and had at least 16 GiB system memory available across these requests. During the long-prompt test, `nvidia-smi` reported 1,672 MiB free VRAM.

### Weight placement and smaller quants

The Q4_K_XL main shard is 23.02 GiB. With MTP disabled, llama.cpp reports 8.31 GiB of model weights in the CUDA0 buffer and 34.42 GiB in host buffers. The latter includes 20.27 GiB for the Q8 engram and 13.88 GiB for the routed experts of the first 29 layers. The first shard includes a 0.55 GiB MTP layer. In addition to its model buffer, CUDA allocates about 2.00 GiB for the expert cache, 1.66 GiB for the KV caches, and 1.50 GiB for the compute buffer at startup.

| Unsloth Dynamic quant | Main shard | Fit on this 16 GB GPU |
|---|---:|---|
| `UD-Q4_K_XL` | 23.02 GiB | Measured hybrid CPU/GPU profile |
| `UD-Q4_K_M` | 22.04 GiB | Smaller K-quant option |
| `UD-Q4_K_S` | 21.10 GiB | Smaller K-quant option |
| `UD-IQ4_NL` | 20.10 GiB | Measured hybrid profile at 220K |
| `UD-IQ4_XS` | 19.11 GiB | Measured hybrid profile for long text sessions |
| `UD-Q3_K_XL` | 18.03 GiB | Hybrid with room for more GPU experts |
| `UD-IQ3_XXS` | 16.03 GiB | Hybrid once KV and compute buffers are included |
| `UD-IQ2_S` | 13.06 GiB | Candidate for all routed experts on the GPU at shorter context |
| `UD-IQ2_XS` | 12.06 GiB | Candidate for all routed experts on the GPU with more headroom |

These are main-shard file sizes, including the built-in MTP weights. Add the separate engram to estimate disk usage and host memory. The stock IQ4_NL engram is 10.73 GiB and the Q8 engram used here is 20.27 GiB. The Q4_K_XL, IQ4_NL and IQ4_XS profiles were measured locally. Other fit estimates use file sizes and the measured runtime buffers. [GGUF files](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/tree/main) · [Unsloth quantization benchmarks](https://unsloth.ai/docs/models/qwen4#quantization-benchmarks)

## Q4_K_XL speculative decoding at 64K

The following comparisons used the same two 4,096-token prompts, 128 generated tokens per prompt, and the same resident weight placement and GPU expert cache. The allocated context was 65,536 tokens.

| Drafting | Generated tokens/s | Peak VRAM |
|---|---:|---:|
| Off | 69–70 | 12,906 MiB |
| Built-in MTP, one draft token, Q8 draft KV | 76–82 | 14,572 MiB |
| RadixArk DFlash2 Q8 GGUF, three draft tokens, Q8 draft KV | 57–59 | 15,494 MiB |

The 64K MTP profile also reached 1,942 prompt tokens/s and 64 generated tokens/s with a 49,152-token prompt. MTP uses the head embedded in Unsloth's GGUF. [Unsloth MTP guide](https://unsloth.ai/docs/models/qwen4#mtp-speculative-decoding)

```powershell
.\run_qwen4_35b_optimized.ps1 -Quantization UD-Q4_K_XL -ContextSize 65536 -KvCacheType q8_0 -CpuMoeLayers 29 -MtpDraftTokens 1
```

DFlash2 initialized on build 13004, with 24–30% of draft tokens accepted on the two comparison prompts. The open Qwen4-specific llama.cpp change switches to the target activations expected by the RadixArk draft. The DFlash2 figures here are from the installed build, before that change. [Qwen4 DFlash2 upstream PR](https://github.com/ggml-org/llama.cpp/pull/33695) · [Tested Q8 draft](https://huggingface.co/foobarbif/Qwen4-35B-A3B-DFlash2-GGUF/tree/968bfc9877f4b31a46abe753342e83eb85fb830d)
