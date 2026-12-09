# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build Commands

```bash
# Linux/Windows (WSL) — first time configure
cmake -S . -B build-linux -DCMAKE_BUILD_TYPE=Debug
cmake --build build-linux -j

# With sanitizers
cmake -S . -B build-linux -DCMAKE_BUILD_TYPE=Debug -DENABLE_SANITIZER=ON
cmake --build build-linux -j

# STM32F429 bare-metal firmware —— ⚠️ 该目标已显式下架，下面命令现在会 FATAL_ERROR
# 原因见 CMakeLists.txt:131：缺 f429_bridge_diag_adapter.cpp 与 diagnostics_manager.cpp，
# 且 C++ 运行库配置未定型（当前链接选项只有 -nostartfiles）。
# 恢复条件：补齐上述 TU，并在装有 arm-none-eabi-gcc 的环境完成一次真实链接。
# cmake -S . -B build-stm32f429 -G Ninja \
#   -DENABLE_STM32F429_TARGET=ON \
#   -DCMAKE_TOOLCHAIN_FILE=cmake/toolchains/stm32f429.cmake
# cmake --build build-stm32f429 --target stm32f429_min_fw
```

## Test Commands

```bash
# Build and run all tests
cmake --build build-linux -j
cd build-linux && ctest --output-on-failure

# Single test
ctest --test-dir build-linux -R "interconnect_codec_test" --output-on-failure

# Run tests by label
ctest --test-dir build-linux -L "interconnect" --output-on-failure
ctest --test-dir build-linux -L "platform" --output-on-failure
ctest --test-dir build-linux -L "core" --output-on-failure
```

## Quality Gates

```powershell
# Full quality gate
powershell -ExecutionPolicy Bypass -File tools/run_quality_gate.ps1

# With STM32F429 artifact check —— ⚠️ 该目标已下架（见上方说明），此开关当前无有效产物可检
powershell -ExecutionPolicy Bypass -File tools/run_quality_gate.ps1 -EnableSTM32F429Check

# Release gate (v1.0)
powershell -ExecutionPolicy Bypass -File tools/release_gate_v09.ps1
```

## Architecture Overview

The project is a **MCU ↔ PC messaging middleware** in C++17 (11-field wire contract, codec, transport failover). Core namespace: `vr::interconnect`.

### Central Hub: `InterconnectBridge`

All message flow passes through `InterconnectBridge` (src/interconnect/interconnect_bridge.hpp). It owns four managers that were extracted from the original monolith:

| Manager | File | Responsibility |
|---------|------|----------------|
| `PolicyManager` | src/interconnect/policy_manager.* | SLA/backpressure policy normalization, lint, conflicts |
| `ProtocolManager` | src/interconnect/protocol_manager.* | Protocol selection (legacy/compact/protobuf/cbor), encode/decode dispatch |
| `DiagnosticsManager` | src/interconnect/diagnostics_manager.* | Diagnostic snapshots, runtime state dump, canary/idempotency event recording |
| `TransportOrchestrator` | src/interconnect/transport_orchestrator.* | Multi-transport failover, primary/secondary/tertiary health tracking |

The bridge is constructed with two `ITransport` unique_ptrs (vehicle→robot and robot→vehicle), injected at construction time. This is the extension point for new transports.

### Transport Abstraction

`ITransport` (src/interconnect/transport.hpp) is a pure virtual interface with 8 methods: `Name`, `Caps`, `Create`, `SendWithTimeout`, `ReceiveWithTimeout`, `DiscardOldest`, `Close`, `Unlink`. Two concrete implementations exist:

- `PosixMqTransport` — wraps `PosixMessageQueue` (src/ipc/), uses Linux `mqueue.h`; non-portable
- `TcpTransport` — ~630 lines with `#ifdef _WIN32` / `#else` split; POSIX path uses Berkeley sockets

### Message Flow

```
PublishFromVehicle/FromRobot → encode (ProtocolManager) → SendWithTimeout (ITransport)
                                                              ↓ (on failure)
                                                    TransportOrchestrator failover

VehicleInboundLoop/RobotInboundLoop (thread pool workers):
  ReceiveWithTimeout → decode → TTL check → MessageRouter dispatch → metrics
```

### OSAL Layer (src/osal/)

Currently thin typedefs over C++ stdlib (`std::mutex`, `std::condition_variable`, `std::chrono`). **Not a real RTOS abstraction yet.** For FreeRTOS/ESP32, this layer needs `#ifdef` variants using `xSemaphore`, `xEventGroup`, `xTaskGetTickCount`.

### Platform-Specific Code

| What | Where | Guard |
|------|-------|-------|
| TCP socket type | tcp_transport.hpp:35 | `#ifdef _WIN32` |
| TCP implementation | tcp_transport.cpp | `#ifdef _WIN32` block split |
| POSIX MQ transport | posix_mq_transport.cpp, posix_message_queue.cpp | Excluded from `NOT WIN32` build |
| Process guardian | process_guardian.cpp | `fork()`/`waitpid()`, excluded from `NOT WIN32` build |
| Thread realtime prio | thread_pool.cpp:157 | `#if defined(__linux__) \|\| defined(__APPLE__)` |
| localtime | logger.cpp:145 | `#if defined(_WIN32)` for `localtime_s` vs `localtime_r` |

### STM32F429 Target

The STM32F429 target (platform/stm32f429/) is a **standalone bare-metal firmware** — it does NOT link `vr_base_framework`. It runs register-level PLL/FMC/UART init with a minimal heartbeat + SRAM self-test loop. Built only when `ENABLE_STM32F429_TARGET=ON`.

### Error Codes

`vr::core::ErrorCode` is a single enum with domain-encoded values: upper 16 bits = ErrorDomain, lower 16 bits = detail code. Helper: `MakeErrorCode(domain, detail)`. See src/core/error_code.hpp.

### Current Version: v1.0.0

The project is on v1.0.0 (`project(... VERSION 1.0.0)` in CMakeLists.txt). Key active work:
- R01: InterconnectBridge decoupling (managers extracted, still converging historical internal methods)
- R02: Protocol wire hardening (PBV2/CBV2 + length frame validation, real protobuf/cbor library integration pending)

## Adding a New Feature

1. Tests go in `tests/interconnect/` for bridge-related, `tests/platform/` for platform adapter tests
2. New transports implement `ITransport` (src/interconnect/transport.hpp)
3. New protocols extend `MessageProtocolAdapter` (src/interconnect/message_protocol_adapter.hpp)
4. Configuration fields go in `BridgeConfig` (interconnect_bridge.hpp)
5. Metrics counters go in `BridgeMetrics` (bridge_metrics.hpp) and `InterconnectBridge` private atomics
6. After implementation, run: `ctest --test-dir build-linux -L interconnect --output-on-failure`
7. **Before using `thread_local`, read `docs/toolchain-notes.md`**: on this toolchain
   (MinGW-w64 / GCC 15.1) a `thread_local` object with a non-trivial destructor crashes the
   process with `0xC0000374` when the thread exits. Only trivially-destructible types
   (`bool`/integers/`char`/fixed arrays) are allowed; the quality gate enforces this.
