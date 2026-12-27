# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.

# FEX checks global flags before selecting -mcpu. Schedule only the core
# after that selection, leaving both targets' original CPU and ISA intact.
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  cmake_language(DEFER CALL target_compile_options FEXCore_object PRIVATE -mtune=apple-m1)
endif()
