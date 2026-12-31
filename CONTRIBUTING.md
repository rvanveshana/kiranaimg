# Contributing to KiranaIMG

Thank you for contributing to **KiranaIMG** and the **KiranaLang** ecosystem. Every contribution — bug fixes, camera format support, SIMD/performance improvements, tests, or documentation updates — is welcome.

## Ways You Can Contribute

- **Native Engine & Formats (`src/`, `include/`)**: Improve RAW/EXIF parsing, color science, hashing, or C-ABI safety while keeping `include/kiranaimg.h` 1:1 aligned with `src/c_api.zig`.
- **KiranaLang Bindings (`lib/`)**: Maintain ergonomic APIs, deterministic resource safety, and complete `##` KDoc annotations (KEP-002).
- **Tests (`tests/`)**: Add unit tests in `tests/engine_test.zig` (Zig + C-ABI) and end-to-end integration tests in `tests/kiranaimg_test.krn`.
- **Documentation (`docs/`, `README.md`)**: Keep guides accurate, runnable, and synchronized with actual JSON keys, C-ABI signatures, and presets.

## Development Workflow

1. **Fork & Clone** the repository and create a descriptive branch (`feat/...`, `fix/...`, `docs/...`).
2. **Follow Kirana Standards**:
   - **KEP-001**: 4-space indentation, `snake_case` functions/variables, `PascalCase` classes, modular files (`<= 450` lines for `.krn`/`.ps1`, `<= 800` lines for `.zig`).
   - **KEP-002**: Document all public classes, methods, and functions with `##` KDoc (`@param`, `@returns`, `@raises`, `@example`).
3. **Build & Verify Locally** before opening a Pull Request:
   ```powershell
   zig build -Doptimize=ReleaseSafe -Dcpu=baseline
   zig build test
   kirana test
   ./tools/check_src_sizes.ps1
   ```
4. **Open a Pull Request** summarizing what changed, why, and the test commands you ran.

---

- **Author**: Ravikirana Byadarahalli
- **Sponsored by**: **[RV Anveshana](https://rvanveshana.com)** ([https://rvanveshana.com](https://rvanveshana.com))
- **License**: All contributions are licensed under the [MIT License](LICENSE).
