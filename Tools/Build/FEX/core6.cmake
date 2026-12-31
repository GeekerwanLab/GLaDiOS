# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  function(gladios_core_feedback)
    if(NOT TARGET arm64ecfex)
      message(FATAL_ERROR "Core feedback requires the ARM64EC translator")
    endif()
    set_property(SOURCE "${CMAKE_SOURCE_DIR}/FEXCore/Source/Interface/Core/Core.cpp"
      TARGET_DIRECTORY FEXCore_object APPEND PROPERTY COMPILE_OPTIONS
      "-fprofile-instr-use=${CMAKE_BINARY_DIR}/core6.profdata"
      -Werror=profile-instr-out-of-date -Werror=profile-instr-unprofiled)
  endfunction()
  cmake_language(DEFER CALL gladios_core_feedback)
endif()
