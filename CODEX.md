# CODEX.md

This file provides guidance to OpenAI Codex for feature development in this repository. Codex is responsible for **concrete feature implementation** — reading existing patterns, writing new code, and ensuring tests pass.

## Quick Start

```bash
# Build
cmake -S . -B build-linux -DCMAKE_BUILD_TYPE=Debug && cmake --build build-linux -j

# Run all tests
cd build-linux && ctest --output-on-failure

# Run single test
ctest --test-dir build-linux -R "test_name" --output-on-failure
```

## File Map for Feature Development

### Where to Add Things

| If you need to... | Touch these files |
|-------------------|-------------------|
| Add a new transport (e.g., SPI, UART, BLE, ESP-NOW) | Implement `ITransport` interface (src/interconnect/transport.hpp), add `.hpp/.cpp` in src/interconnect/, register in CMakeLists.txt |
| Add a new protocol codec | src/interconnect/message_protocol_adapter.hpp/.cpp (EncodeXxx/DecodeXxx + wire marker) |
| Add a new policy rule or SLA field | src/interconnect/bridge_policy.hpp (structs), src/interconnect/policy_manager.cpp (normalize/lint) |
| Add a new diagnostic command | src/interconnect/diagnostics_manager.cpp (command dispatch table) |
| Add a new metric counter | src/interconnect/bridge_metrics.hpp (struct), interconnect_bridge.hpp (atomic member), interconnect_bridge.cpp (increment point) |
| Add a new config field | BridgeConfig struct in interconnect_bridge.hpp, normalize in policy_manager.cpp |
| Add a new error code | src/core/error_code.hpp (enum + domain allocation) |
| Add a new test | tests/interconnect/ for bridge/transport tests, tests/platform/ for adapter tests, tests/core/ for thread_pool/retry |
| Add a new platform (ESP32, etc.) | platform/<name>/, cmake/toolchains/<name>.cmake, CMakeLists.txt option |

### Source Tree

```
src/
├── core/          error_code, thread_pool, retry_policy, process_guardian
├── interconnect/  InterconnectBridge + 4 managers + transports + codec + router
├── ipc/           PosixMessageQueue (Linux mqueue.h wrapper)
├── log/           Logger (cout/ofstream, level filter)
└── osal/          osal_mutex, osal_event, osal_time (thin stdlib wrappers)

platform/
└── stm32f429/     Bare-metal firmware: startup, system_init, HAL, UART, linker script

tests/
├── core/          retry_policy_test
├── interconnect/  13 test targets covering codec, TTL, backpressure, fault injection, etc.
├── platform/      rtos_adapter_stub_test, ros2_adapter_stub_test, f429_bridge_diag_adapter_test
├── ipc/           posix_message_queue_test
└── log/           logger_format_test
```

## Implementation Patterns

### Adding a New ITransport Implementation

```cpp
// new_transport.hpp
#include "interconnect/transport.hpp"
class NewTransport : public vr::interconnect::ITransport {
public:
    const char* Name() const noexcept override { return "NewTransport"; }
    TransportCapabilities Caps() const noexcept override { /* set flags */ }
    vr::core::ErrorCode Create(const TransportEndpointConfig& config) noexcept override;
    vr::core::ErrorCode SendWithTimeout(const std::string& message, std::uint32_t priority,
                                         std::int64_t timeout_ms) noexcept override;
    vr::core::ErrorCode ReceiveWithTimeout(std::string* message, std::uint32_t* priority,
                                            std::int64_t timeout_ms) noexcept override;
    vr::core::ErrorCode DiscardOldest() noexcept override;
    void Close() noexcept override;
    void Unlink() noexcept override;
};
```

The transport is injected into `InterconnectBridge` at construction time. The bridge does not care about the concrete type — it only calls through the `ITransport*` pointer.

### Adding a New Metric

1. Add member to `BridgeMetrics` struct (bridge_metrics.hpp)
2. Add `std::atomic<std::uint64_t>` member to `InterconnectBridge` private section (interconnect_bridge.hpp)
3. Add increment at the right code path in interconnect_bridge.cpp
4. Wire the atomic into `BridgeMetrics` in `GetBridgeMetrics()`
5. Wire into `MetricsSnapshot` / `MetricsDelta` in the aggregator (system_metrics_aggregator.hpp)

### Adding a New Config Field

1. Add field to `BridgeConfig` struct (interconnect_bridge.hpp:41-68)
2. Add normalization in `PolicyManager::NormalizePolicyDefaults()` (policy_manager.cpp)
3. If field affects reload: add comparison in `ReloadConfigIfChanged()`
4. Add test config in relevant test fixture

## Platform Build Guards

- `NOT WIN32` — POSIX-only code (posix_message_queue, posix_mq_transport, process_guardian)
- `UNIX AND NOT APPLE` — links `rt` and `pthread`
- `#ifdef _WIN32` (in tcp_transport.cpp) — Windows vs POSIX socket implementation
- `#if defined(__linux__) || defined(__APPLE__)` — pthread realtime priority
- `ENABLE_STM32F429_TARGET` — standalone STM32 bare-metal firmware target

When adding ESP32-S3 support, follow this pattern: add `ENABLE_ESP32S3_TARGET` option in CMakeLists.txt and a toolchain file in cmake/toolchains/.

## Test Conventions

- Test files are named `interconnect_<feature>_test.cpp` and go in tests/interconnect/
- Test targets use the same name, registered in CMakeLists.txt with LABELS "interconnect"
- Each test target is a standalone executable linked against `vr_base_framework`
- Test timeout is 10 seconds by default
- Use GoogleTest (gtest) for all new tests
- Tests are only built when `ENABLE_TESTS=ON` (default)

## Development Workflow for a Feature

1. Read the existing pattern in a similar file (e.g., if adding a transport, read posix_mq_transport.cpp)
2. Write the header with interface implementation
3. Write the .cpp with actual logic
4. Add source to `VR_BASE_SOURCES` in CMakeLists.txt (or under platform if platform-specific)
5. Write test in tests/interconnect/ or tests/platform/
6. Register test target in CMakeLists.txt under `if(ENABLE_TESTS)`
7. Build and run the specific test: `ctest --test-dir build-linux -R "new_test" --output-on-failure`
8. Run full interconnect test suite: `ctest --test-dir build-linux -L interconnect --output-on-failure`

## Current v0.9 M1 TODO (Unfinished)

These are the remaining tasks from the v0.9 M1 plan that need code-level implementation:

1. **Real protobuf library integration** (src/interconnect/message_protocol_adapter.cpp)
   - Replace `ProtobufReserved` fallback path with real nanopb/protobuf-lite encoding
   - Add schema version negotiation in EncodeProtobuf/DecodeProtobuf
   - Keep compact fallback on decode failure

2. **Real CBOR library integration** (src/interconnect/message_protocol_adapter.cpp)
   - Replace `CborReserved` fallback path with real tinycbor/qcbor encoding
   - Add topic-level canary gating and auto-fallback to compact

3. **Bridge internal method convergence** (src/interconnect/interconnect_bridge.cpp)
   - Continue migrating remaining internal methods to delegate through PolicyManager/ProtocolManager/DiagnosticsManager/TransportOrchestrator
   - Goal: no "half-decoupled" paths remaining

4. **ESP32-S3 platform support** (new platform/esp32s3/ directory)
   - Create `ITransport` implementation (WiFi UDP or ESP-NOW)
   - Create OSAL FreeRTOS variants for mutex/event/thread/queue
   - Create cmake/toolchains/esp32s3.cmake and CMakeLists.txt option
   - Create FreeRTOS-backed ThreadPool replacement
