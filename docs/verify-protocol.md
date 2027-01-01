# Virtual-Vehicle-OS 统一验证协议

本协议用于构建、测试、静态检查和验收报告。所有命令在仓库根目录执行，构建产物只写入指定的 `<build-dir>`。
不得用未执行的测试、历史日志或手工挑选的测试子集冒充全量结果。

## 1. 基线与边界

- 默认构建测试：`ENABLE_TESTS=ON`，`ENABLE_STRICT_WARNINGS=ON`。
- `ENABLE_STM32F429_TARGET` 默认 `OFF`；本协议不启用 STM32F429 门禁。
- 测试注册宏：`vvos_register_test`。清单由 CMake 在配置时生成到 `<build-dir>/vvos_declared_tests.txt`。
- `CMakeLists.txt` 共注册 23 项，其中 3 项位于 `if(NOT WIN32)`，所以 Windows 为 20 项，UNIX 为 23 项。
- 当前 Windows 已知失败为 `interconnect_fault_injection_test`；它是 backlog 中的待决策项，不得擅自修改、隐藏或宣称为通过。`f429_bridge_diag_adapter_test` 已于 `4c260a3` 修复，BL-05 关闭。
- `文件解析目录/` 是用户个人资料，不属于验证输入，不得修改。

## 2. 统一构建命令

```bash
cmake -S . -B <build-dir> -G Ninja
cmake --build <build-dir>
```

需要显式指定工具链时，在配置命令追加：

```bash
-DCMAKE_C_COMPILER=<c-compiler> -DCMAKE_CXX_COMPILER=<cxx-compiler>
```

本机 GCC 13 示例：

```powershell
$CCompiler = "D:/Qt/Tools/mingw1310_64/bin/gcc.exe"
$CXXCompiler = "D:/Qt/Tools/mingw1310_64/bin/g++.exe"
cmake -S . -B build/verify -G Ninja -DCMAKE_C_COMPILER=$CCompiler -DCMAKE_CXX_COMPILER=$CXXCompiler
cmake --build build/verify
```

若编译器连 CMake 的最小探针都不能执行，先修正工具链选择；此时没有 ctest 结果，不得填写通过数。

## 3. 完整测试与计数

```bash
ctest --test-dir <build-dir> --output-on-failure
```

同时获取注册清单：

```bash
ctest --test-dir <build-dir> -N
```

报告必须分别记录：

1. `declared`：清单文件中的名称数。
2. `registered`：`ctest -N` 中的名称数。
3. `executed`：完整 ctest 汇总中的 `out of N`。
4. `passed`：N 减去实际失败数；同时逐项列出失败名称。

Windows 当前基线的原文为：

```text
95% tests passed, 1 tests failed out of 20
```

对应口径：注册 23（其中 3 项仅 UNIX）/ 本平台执行 20 / 通过 19。失败名称必须与基线一致；若不一致，停止验收并报告，不自行解释。

## 4. 自动化注册与可执行性门禁

统一入口：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify.ps1 `
  -BuildDir <build-dir> `
  -CCompiler <c-compiler> `
  -CXXCompiler <cxx-compiler>
```

入口会配置、构建，然后调用 `tools/run_quality_gate.ps1 -RegistrationOnly`。该模式检查：

- 声明清单与 `ctest -N` 数量相等；
- 两个方向的名称都一一对应；
- 每个注册测试都有可解析的 exe；
- 源代码中的禁用 `thread_local` 形式检查通过。

`RegistrationOnly` 不执行完整测试套件，因此其 JSON 中 `tests_executed=0` 是模式语义，不代表完整 ctest 已通过。完整套件结果只能由第 3 节的命令得出。

### 4.1 负向变异（必须先红）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify.ps1 `
  -BuildDir <build-dir> `
  -CCompiler <c-compiler> `
  -CXXCompiler <cxx-compiler> `
  -MutationCheck
```

`-MutationCheck` 在临时构建目录中同时声明并注册 `registered_but_not_executed`，但不提供 exe。必须出现：

```text
[quality-gate][assert] test executable missing: registered_but_not_executed
[quality-gate] release_gate=fail
[verify] mutation_exit=1
```

随后入口删除临时变异目录并运行正常门禁，必须出现：

```text
[quality-gate] release_gate=pass
[verify] registration_gate_exit=0
```

若变异也能通过，则门禁失效，禁止交付。临时目录不得进入提交。

## 5. 静态检查

```bash
git diff --check
git status --short
```

- `git diff --check` 必须无新增空白错误。
- `git status --short` 用于核对改动边界，不得夹带构建产物或个人笔记。
- PowerShell 5.1 脚本保持 ASCII-only，避免无 BOM 的编码解析问题。

完整质量门（会执行完整 ctest）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools/run_quality_gate.ps1 `
  -BuildDir <build-dir> -SourceRoot .
```

它要求所有测试通过；当前一条已知失败会使其返回失败。不得用 `-RegistrationOnly` 的结果替代完整质量门结论。

## 6. 通过判据

| 项目 | 通过条件 |
|---|---|
| 配置与构建 | CMake 和编译命令退出码均为 0 |
| 注册一致性 | `declared == registered`，名称双向无差异 |
| 可执行性 | 无缺失 exe，无 `Not Run` |
| 完整测试 | 执行数等于注册数；失败名称逐项列出并符合当前基线 |
| 负向门禁 | 无 exe 的注册测试必红，恢复后必绿 |
| 静态检查 | `git diff --check` 通过，改动范围符合任务边界 |
| 双跑 | 同一输入连续两次的退出码、注册数、执行数、通过数和失败名称一致 |

当前 Windows 完整 ctest 的“符合基线”是 20 执行、19 通过、上述 1 条已知失败；这不等于全量绿灯，也不等于可以发布。

## 7. 统一报告格式

每项改动按以下顺序报告：

```markdown
## <任务与提交主题>

- 改动前：原有行为、原命令输出或缺陷。
- 改动后：具体文件与行为变化；索引清理需注明磁盘文件是否保留。
- 证据命令：实际执行的完整命令，不得只写“已测试”。
- 原始结果：构建末行、ctest 汇总、失败名称、门禁关键行。
- 双跑结论：两次退出码及计数是否一致；时间耗时允许不同。
- 未通过/未验证：明确列出，不以局部通过代替整体通过。
- Commit：提交哈希；不同主题分开提交。
```

报告中的数字必须来自当次输出。不得由测试文件数量、`add_test` 出现次数或历史 README 推断执行数。
