# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  cmake_language(DEFER CALL target_compile_options FEXCore_object PRIVATE -mtune=apple-m1)
  function(gladios_optimize_translator)
    set_property(SOURCE
      "${CMAKE_SOURCE_DIR}/FEXCore/Source/Interface/Core/Frontend.cpp"
      "${CMAKE_SOURCE_DIR}/FEXCore/Source/Interface/IR/Passes/RegisterAllocationPass.cpp"
      "${CMAKE_SOURCE_DIR}/FEXCore/Source/Interface/IR/Passes/RedundantFlagCalculationElimination.cpp"
      "${CMAKE_SOURCE_DIR}/FEXCore/Source/Interface/Core/OpcodeDispatcher.cpp"
      "${CMAKE_SOURCE_DIR}/FEXCore/Source/Interface/Core/JIT/JIT.cpp"
      TARGET_DIRECTORY FEXCore_object APPEND PROPERTY COMPILE_OPTIONS
      "-fprofile-instr-use=${CMAKE_BINARY_DIR}/cold.profdata"
      -Werror=profile-instr-out-of-date -Werror=profile-instr-unprofiled)
  endfunction()
  cmake_language(DEFER CALL gladios_optimize_translator)
endif()
