# QWEN.md

This file provides guidance to Qwen Code for code-level work in this repository. Qwen Code is responsible for **understanding context, navigating cross-platform code, and maintaining architectural integrity** when making changes.

## Project Identity

**Virtual-Vehicle-OS** is a vehicle-to-robot bidirectional messaging middleware framework in C++17.

- **Target:** Linux/Windows userspace middleware layer; FreeRTOS/STM32/ESP32 via adapter layers
- **Build:** CMake 3.16+, C++17, optional Ninja generator
- **Test:** GoogleTest via CTest, labels: `core`, `interconnect`, `platform`, `ipc`, `log`
- **Namespace:** `vr::interconnect` (bridge layer), `vr::core` (infrastructure), `vr::platform` (adapters)

## Architecture by Reading Order

To understand the codebase, read in this order:

1. `src/core/error_code.hpp` — domain-encoded error type used everywhere
2. `src/interconnect/transport.hpp` — the `ITransport` pure virtual interface (7 methods)
3. `src/interconnect/message_envelope.hpp` — the `MessageEnvelope` struct (source/target/topic/trace_id/ttl/payload/idempotency_key)
4. `src/interconnect/interconnect_bridge.hpp` — the central `InterconnectBridge` class (~325 lines, head of all message flow)
5. `src/interconnect/interconnect_bridge.cpp` — implementation (~1700+ lines), understand the publish path, inbound loop, and backpressure logic
6. `src/interconnect/policy_manager.cpp` — policy normalization, lint, conflict resolution
7. `src/interconnect/protocol_manager.cpp` — protocol dispatch (legacy/compact/protobuf/cbor)
8. `src/interconnect/transport_orchestrator.cpp` — failover logic (primary/secondary/tertiary)
9. `src/interconnect/diagnostics_manager.cpp` — diagnostic command execution and snapshot recording

## Key Design Decisions

### 1. Transport is Injected, Not Created
`InterconnectBridge` takes `unique_ptr<ITransport>` at construction time. It never creates transports internally. This means:
- You can swap transports without touching bridge code
- New platforms (ESP32, RTOS, etc.) only need a new `ITransport` implementation
- Transport creation is the caller's responsibility (demo/main.cpp shows the pattern)

### 2. Manager Delegation (v0.9 M1)
The four managers (Policy, Protocol, Diagnostics, TransportOrchestrator) are **value members** of InterconnectBridge, not injected. They are constructed in-place and the bridge delegates to them for specific concerns. This is an internal refactor — the public API did not change.

### 3. All Public Methods are noexcept
Every public method on InterconnectBridge and ITransport is marked `noexcept`. Internal errors are communicated via `vr::core::ErrorCode` return values, not exceptions. The `fno-exceptions` flag is used for STM32 bare-metal builds.

### 4. Metrics use std::atomic
All counters in InterconnectBridge are `std::atomic<std::uint64_t>`. No mutex needed for reads. The `metric_map_mutex_` only guards the unordered_map accumulators (topic/channel/qos breakdowns), not the flat counters.

### 5. Platform Code Uses `#ifdef` Blocks, Not Separate Files
The project uses `#ifdef _WIN32` blocks within single .cpp files (notably tcp_transport.cpp at 630 lines). This keeps the interface unified but the implementation forked. When adding ESP32-S3, consider whether to add `#ifdef ESP_PLATFORM` blocks or create separate `_esp32.cpp` files — the existing convention favors blocks, but tcp_transport.cpp is already too large at 630 lines.

## Platform Awareness

### What is Portable (no platform dependencies)
- All header files in src/interconnect/ (structs, enums, pure virtuals)
- message_codec, message_router, policy_manager, protocol_manager, diagnostics_manager, transport_orchestrator
- bridge_metrics.hpp, bridge_policy.hpp, config_provider.hpp
- retry_policy
- OSAL headers (but implementations are stdlib-dependent)

### What is Platform-Bound
| Component | Bound To | Notes |
|-----------|----------|-------|
| posix_message_queue.cpp | Linux `mqueue.h` | Replace with FreeRTOS queue for embedded |
| posix_mq_transport.cpp | Depends on above | Replace with platform-specific ITransport |
| process_guardian.cpp | POSIX `fork()`/`waitpid()` | Irrelevant for bare-metal/RTOS |
| thread_pool.cpp | `std::thread` | Needs `xTaskCreate` variant for FreeRTOS |
| tcp_transport.cpp | Berkeley sockets / WinSock | LwIP sockets work on ESP32 but need WiFi init |
| logger.cpp | `std::cout`/`std::ofstream` vs `localtime_s` | Needs UART backend for embedded |

### Platform Macros to Know
- `_WIN32` — Windows (MSVC or MinGW)
- `__linux__` — Linux
- `__APPLE__` — macOS
- `ESP_PLATFORM` — ESP-IDF (not yet used, add for ESP32-S3)
- `__xtensa__` — Xtensa architecture (ESP32 family, not yet used)
- `__ARM_ARCH_7M__` or similar — ARM Cortex-M (STM32, not yet used in C++ code)

## Cross-Platform Code Patterns

When writing platform-conditional code, follow the existing convention:

```cpp
// In .cpp files, use #ifdef blocks:
#ifdef _WIN32
    // Windows implementation
#else
    // POSIX implementation
#endif

// In CMakeLists.txt, conditionally add sources:
if(NOT WIN32)
    list(APPEND VR_BASE_SOURCES src/ipc/posix_message_queue.cpp)
endif()

// For new platforms, add an option:
option(ENABLE_ESP32S3_TARGET "Build ESP32-S3 target" OFF)
```

## Manager Interaction Diagram

```
InterconnectBridge
├── PolicyManager::NormalizePolicyDefaults(config)    // called in Start/Reload
├── ProtocolManager::EncodeForTransport(envelope)     // called in Publish
├── ProtocolManager::DecodeFromTransport(raw)         // called in ProcessInbound
├── DiagnosticsManager::RecordSnapshot(event)          // called on anomalies
├── DiagnosticsManager::ExecuteCommand(cmd)            // called from diagnostic API
├── TransportOrchestrator::SelectFailoverTarget(...)   // called when SendWithTimeout fails
└── TransportOrchestrator::UpdateHealth(...)           // called periodically
```

## STM32F429 Bare-Metal Firmware

The STM32 target at `platform/stm32f429/` is architecturally separate from the C++ framework:

- It is a standalone executable (`stm32f429_min_fw`), NOT linked to `vr_base_framework`
- Written in C (startup, system init, HAL, UART) with one C++ file (main_min.cpp) for the diag adapter
- Uses register-level peripheral programming — no STM32 HAL library dependency
- Boot flow: Reset_Handler → SystemInit (PLL) → main() → FMC SRAM self-test → heartbeat loop
- PLL: 8MHz HSE → 168MHz SYSCLK (PLLM=8, PLLN=336, PLLP=2)
- UART: USART1, TX-only, 115200 baud polling mode
- External SRAM: 8MB at 0x68000000 via FMC

## ESP32-S3 Integration Notes

For the planned ESP32-S3 adaptation:

### Hardware Comparison
| | STM32F429 | ESP32-S3 |
|---|---|---|
| Core | Cortex-M4 180MHz | Xtensa LX7 dual-core 240MHz |
| RAM | 256KB internal + 8MB FMC external | 512KB internal + up to 16MB PSRAM |
| Wireless | None | WiFi 2.4GHz + BLE 5.0 |
| OS | Bare-metal (current) | FreeRTOS (ESP-IDF native) |
| Build | arm-none-eabi-gcc | xtensa-esp32s3-elf-gcc (ESP-IDF) |

### ESP32-S3 Key Advantages for This Project
1. **Native FreeRTOS** via ESP-IDF — makes OSAL abstraction real, not just a stdlib wrapper
2. **WiFi/BLE** enables wireless vehicle-robot transport (the project's core goal)
3. **More RAM** — can actually run the full vr_base_framework (STM32 cannot)
4. **Dual-core** — can dedicate one core to inbound loop, one to outbound

### STM32 + ESP32-S3 Coexistence Model
```
STM32F429: Hard real-time CAN/sensor gateway, bare-metal, FMC SRAM
    ↓ SPI/UART
ESP32-S3:  Wireless bridge node, runs vr_base_framework + FreeRTOS
    ↓ WiFi/BLE
Robot Domain (ROS2/another ESP32-S3)
```

### Adaptation Checkpoints
| Checkpoint | What to Verify |
|------------|----------------|
| C1: OSAL FreeRTOS variants | mutex → xSemaphoreCreateMutex, event → xEventGroup, time → xTaskGetTickCount, thread → xTaskCreate |
| C2: ThreadPool FreeRTOS | Replace std::thread workers with FreeRTOS tasks, keep the same Enqueue/Stop API |
| C3: ESP32 WiFi Transport | New ITransport using UDP sockets over LwIP (ESP-IDF provides Berkeley socket layer) |
| C4: ESP-NOW Transport | Low-latency broadcast ITransport for vehicle telemetry (no pairing, < 10ms latency) |
| C5: Logger UART backend | Map to ESP-IDF esp_log or direct UART TX |
| C6: Build system | cmake/toolchains/esp32s3.cmake + ENABLE_ESP32S3_TARGET option |

### File Planning for ESP32-S3
```
platform/esp32s3/
├── esp32s3_wifi_transport.hpp/.cpp    # ITransport via UDP over WiFi
├── esp32s3_espnow_transport.hpp/.cpp  # ITransport via ESP-NOW broadcast
├── osal_freertos_mutex.hpp            # xSemaphoreCreateMutex variant
├── osal_freertos_event.hpp            # xEventGroup variant
├── osal_freertos_time.hpp             # xTaskGetTickCount variant
├── freertos_thread_pool.hpp/.cpp      # ThreadPool with xTaskCreate
├── uart_log_backend.cpp               # Logger UART output
└── CMakeLists.txt                     # ESP-IDF component registration

cmake/toolchains/
└── esp32s3.cmake                      # Xtensa toolchain + ESP-IDF integration
```

## Common Pitfalls

1. **Don't add mutex locks inside metrics paths.** Counters use atomics for a reason. Only lock `metric_map_mutex_` when touching unordered_maps.
2. **Don't throw exceptions.** The codebase uses ErrorCode returns, and STM32 builds use `-fno-exceptions`.
3. **Don't let BridgeConfig fields diverge.** If a field is added to BridgeConfig, it must be normalized in PolicyManager::NormalizePolicyDefaults and compared in ReloadConfigIfChanged.
4. **Don't break the ITransport contract.** All 7 methods must be implemented. If a transport doesn't support DiscardOldest, return Caps().supports_discard_oldest=false and make DiscardOldest() return kUnknown.
5. **Don't add non-POSIX code without guards.** The project builds on Windows too. Use `#ifdef _WIN32` or cmake `if(NOT WIN32)` for platform-specific additions.
